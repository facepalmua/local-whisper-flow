import AppKit
import ApplicationServices

/// Inserts text at the cursor of the frontmost app:
/// pasteboard swap + synthesized Cmd+V via CGEvent, then clipboard restore.
/// Requires the Accessibility permission (System Settings → Privacy & Security).
enum TextInjector {
    /// Clipboard waiting to be put back; a second paste within 0.8 s must reuse
    /// it instead of saving our own dictated text as "the user's clipboard".
    private static var pendingRestore: (items: [[NSPasteboard.PasteboardType: Data]], work: DispatchWorkItem)?

    static var hasAccessibilityPermission: Bool {
        AXIsProcessTrusted()
    }

    /// Prompts the system dialog that sends the user to System Settings.
    static func requestAccessibilityPermission() {
        let opts = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        AXIsProcessTrustedWithOptions(opts)
    }

    /// Copy the current selection of the frontmost app via synthesized Cmd+C.
    /// Returns nil when nothing is selected (pasteboard didn't change).
    static func copySelection() -> String? {
        guard hasAccessibilityPermission else { return nil }
        let pb = NSPasteboard.general
        let before = pb.changeCount
        guard let src = CGEventSource(stateID: .combinedSessionState),
              let cDown = CGEvent(keyboardEventSource: src, virtualKey: 8, keyDown: true),
              let cUp = CGEvent(keyboardEventSource: src, virtualKey: 8, keyDown: false) else {
            return nil
        }
        cDown.flags = .maskCommand
        cUp.flags = .maskCommand
        cDown.post(tap: .cghidEventTap)
        cUp.post(tap: .cghidEventTap)
        // Wait up to 0.6s for the app to write the pasteboard.
        for _ in 0..<12 {
            if pb.changeCount != before { break }
            usleep(50_000)
        }
        guard pb.changeCount != before else { return nil }
        return pb.string(forType: .string)
    }

    /// Marks our own key events, so they aren't mistaken for the user typing.
    static let eventMark: Int64 = 0x4C5746

    /// What has to change to turn the text already typed into the final text.
    static func edit(from typed: String, to final: String) -> (delete: Int, insert: String) {
        let same = zip(typed, final).prefix { $0 == $1 }.count
        return (typed.count - same, String(final.dropFirst(same)))
    }

    /// Is `typed` really what stands before the cursor? nil when the app doesn't tell.
    static func isBeforeCursor(_ typed: String) -> Bool? {
        var ref: CFTypeRef?
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.3)
        guard AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &ref) == .success, let ref,
              CFGetTypeID(ref) == AXUIElementGetTypeID() else { return nil }
        let field = ref as! AXUIElement
        var value: CFTypeRef?, selection: CFTypeRef?
        guard AXUIElementCopyAttributeValue(field, kAXValueAttribute as CFString, &value) == .success, let all = value as? String, !all.isEmpty,
              AXUIElementCopyAttributeValue(field, kAXSelectedTextRangeAttribute as CFString, &selection) == .success, let selection,
              CFGetTypeID(selection) == AXValueGetTypeID() else { return nil }
        var range = CFRange()
        guard AXValueGetValue(selection as! AXValue, .cfRange, &range), range.location >= 0 else { return nil }
        return matches(typed, field: all, cursor: range.location, selected: range.length)
    }

    static func matches(_ typed: String, field: String, cursor: Int, selected: Int) -> Bool {
        func plain(_ s: String) -> String {
            s.replacingOccurrences(of: "\u{00A0}", with: " ").replacingOccurrences(of: "’", with: "'").replacingOccurrences(of: "‘", with: "'")
        }
        let units = field.utf16
        guard selected == 0, cursor <= units.count else { return false }
        return plain(String(decoding: units.prefix(cursor), as: UTF16.self)).hasSuffix(plain(typed))
    }

    /// Backspaces over what changed and types the new ending. Off the main thread:
    /// a long correction takes a moment and must not freeze the app.
    static func apply(_ e: (delete: Int, insert: String)) async -> String? {
        guard hasAccessibilityPermission else { return permissionMessage }
        await Task.detached {
            guard let src = CGEventSource(stateID: .privateState) else { return }
            src.userData = eventMark
            for _ in 0..<e.delete {
                for down in [true, false] {
                    let key = CGEvent(keyboardEventSource: src, virtualKey: 51, keyDown: down)
                    key?.flags = []
                    key?.post(tap: .cghidEventTap)
                }
                usleep(1500)
            }
        }.value
        guard !e.insert.isEmpty else { return nil }
        return e.insert.count > 60 ? inject(e.insert) : type(e.insert)
    }

    /// Types text straight into the focused field without touching the clipboard.
    /// Flags are cleared on every event, so the held dictation key (⌥/⌃) can't
    /// turn letters into shortcuts. Text with line breaks is pasted instead:
    /// a typed Return would send the message in most chat apps.
    @discardableResult
    static func type(_ text: String, toPid pid: pid_t? = nil) -> String? {
        if text.contains("\n") { return inject(text) }
        guard pid != nil || hasAccessibilityPermission else { return permissionMessage }
        guard let src = CGEventSource(stateID: .privateState) else { return "Failed to create CGEvent" }
        src.userData = eventMark
        for unit in chunks(text) {
            for down in [true, false] {
                guard let e = CGEvent(keyboardEventSource: src, virtualKey: 0, keyDown: down) else { return "Failed to create CGEvent" }
                e.flags = []
                e.keyboardSetUnicodeString(stringLength: unit.count, unicodeString: unit)
                if let pid { e.postToPid(pid) } else { e.post(tap: .cghidEventTap) }
            }
            usleep(2500) // some Electron apps drop events that arrive back to back
        }
        return nil
    }

    /// At most 16 UTF-16 units per event, never splitting an emoji.
    static func chunks(_ text: String) -> [[UniChar]] {
        var out: [[UniChar]] = [], cur: [UniChar] = []
        for ch in text where !ch.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 }) {
            let u = Array(String(ch).utf16)
            if cur.count + u.count > 16 { out.append(cur); cur = [] }
            cur += u
        }
        if !cur.isEmpty { out.append(cur) }
        return out
    }

    private static let permissionMessage =
        "Accessibility permission missing — grant it in System Settings → Privacy & Security → Accessibility"

    /// Returns nil on success, error text on failure.
    @discardableResult
    static func inject(_ text: String) -> String? {
        guard hasAccessibilityPermission else {
            return permissionMessage
        }
        // Strip control characters except newline/tab (defensive, per handsfree).
        let safe = String(text.unicodeScalars.filter {
            !CharacterSet.controlCharacters.contains($0) || $0 == "\n" || $0 == "\t"
        })

        let pb = NSPasteboard.general
        // Save every flavor, so a copied image or file survives a dictation too.
        let saved = pendingRestore?.items ?? (pb.pasteboardItems ?? []).map { item in
            Dictionary(uniqueKeysWithValues: item.types.compactMap { t in item.data(forType: t).map { (t, $0) } })
        }
        pendingRestore?.work.cancel()
        pendingRestore = nil

        pb.clearContents()
        pb.setString(safe, forType: .string)
        let ours = pb.changeCount

        guard let src = CGEventSource(stateID: .combinedSessionState),
              let vDown = CGEvent(keyboardEventSource: src, virtualKey: 9, keyDown: true),
              let vUp = CGEvent(keyboardEventSource: src, virtualKey: 9, keyDown: false) else {
            return "Failed to create CGEvent"
        }
        vDown.flags = .maskCommand
        vUp.flags = .maskCommand
        vDown.post(tap: .cghidEventTap)
        vUp.post(tap: .cghidEventTap)

        // Restore the user's clipboard after the target app has processed
        // the paste. Paste readers don't bump changeCount, so a short delay
        // is the practical heuristic (same tradeoff as the reference apps).
        guard !saved.isEmpty else { return nil }
        let work = DispatchWorkItem {
            pendingRestore = nil
            guard pb.changeCount == ours else { return } // the user copied something new: keep it
            pb.clearContents()
            pb.writeObjects(saved.map { flavors in
                let item = NSPasteboardItem()
                for (type, data) in flavors { item.setData(data, forType: type) }
                return item
            })
        }
        pendingRestore = (saved, work)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: work)
        return nil
    }
}
