import AppKit
import ApplicationServices

/// Inserts text at the cursor of the frontmost app:
/// pasteboard swap + synthesized Cmd+V via CGEvent, then clipboard restore.
/// Requires the Accessibility permission (System Settings → Privacy & Security).
enum TextInjector {
    private static let clipboard = ClipboardLoan(.general)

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
        clipboard.borrow()      // Cmd+C overwrites it: remember what the user had there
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
        clipboard.markOurs()
        return pb.string(forType: .string)
    }

    /// A command failed after `copySelection`: give the user's clipboard back.
    static func returnClipboard() { clipboard.giveBack() }

    /// The text has no safe place to go: leave it for the user to paste.
    static func leaveOnClipboard(_ text: String) { clipboard.keep(text) }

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

    enum Applied: Equatable { case done, interrupted, failed(String) }

    /// Backspaces over what changed and types the new ending. Off the main thread:
    /// a long correction takes a moment and must not freeze the app. `allowed` is asked
    /// all the way through, because the user may click or switch apps meanwhile and
    /// the remaining backspaces would then delete something else.
    @MainActor
    static func apply(_ e: (delete: Int, insert: String), allowed: @MainActor () -> Bool) async -> Applied {
        guard hasAccessibilityPermission else { return .failed(permissionMessage) }
        guard let src = CGEventSource(stateID: .privateState) else { return .failed("Failed to create CGEvent") }
        src.userData = eventMark
        let erased = await erase(e.delete, allowed: allowed) {
            for down in [true, false] {
                let key = CGEvent(keyboardEventSource: src, virtualKey: 51, keyDown: down)
                key?.flags = []
                key?.post(tap: .cghidEventTap)
            }
            usleep(1500)
        }
        guard erased else { return .interrupted }
        guard !e.insert.isEmpty else { return .done }
        let problem = e.insert.count > 60 ? inject(e.insert) : type(e.insert)
        return problem.map(Applied.failed) ?? .done
    }

    /// Presses backspace `count` times in short bursts; false when it had to stop.
    @MainActor
    static func erase(_ count: Int, burst: Int = 8, allowed: @MainActor () -> Bool, press: @escaping () -> Void) async -> Bool {
        var left = count
        while left > 0 {
            guard allowed() else { return false }
            let now = min(burst, left)
            await Task.detached { for _ in 0..<now { press() } }.value
            left -= now
        }
        return allowed()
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

        clipboard.borrow()
        clipboard.put(safe)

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
        clipboard.giveBack(after: 0.8)
        return nil
    }
}

/// The user's clipboard while the app needs it for a paste or a copy. It keeps every
/// flavor, so a copied image or file survives, and never overwrites a newer copy.
final class ClipboardLoan {
    private let pb: NSPasteboard
    private var saved: [[NSPasteboard.PasteboardType: Data]]?
    private var ours = 0            // changeCount of what we put there
    private var pending: DispatchWorkItem?

    init(_ pb: NSPasteboard) { self.pb = pb }

    /// Remember the user's content, unless it is already remembered and ours is still there.
    func borrow() {
        pending?.cancel()
        pending = nil
        if saved != nil, pb.changeCount == ours { return }
        saved = (pb.pasteboardItems ?? []).map { item in
            Dictionary(uniqueKeysWithValues: item.types.compactMap { t in item.data(forType: t).map { (t, $0) } })
        }
        markOurs()
    }

    func markOurs() { ours = pb.changeCount }

    func put(_ text: String) {
        pb.clearContents()
        pb.setString(text, forType: .string)
        markOurs()
    }

    /// Our text stays: the user is told to paste it.
    func keep(_ text: String) {
        pending?.cancel()
        pending = nil
        saved = nil
        put(text)
    }

    func giveBack(after seconds: Double) {
        let work = DispatchWorkItem { [weak self] in self?.giveBack() }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    func giveBack() {
        pending?.cancel()
        pending = nil
        defer { saved = nil }
        // The user copied something new, or had nothing: leave it.
        guard let saved, !saved.isEmpty, pb.changeCount == ours else { return }
        pb.clearContents()
        pb.writeObjects(saved.map { flavors in
            let item = NSPasteboardItem()
            for (type, data) in flavors { item.setData(data, forType: type) }
            return item
        })
    }
}

/// Where finished text goes. Pure, because a wrong answer types into the wrong window.
enum Delivery: Equatable {
    case paste(String)      // nothing typed yet
    case revise             // replace the live words with the final text
    case append(String)     // the cursor moved inside the same app: only add what is missing
    case hold(String)       // another app is in front: offer it on the clipboard
    case nothing

    /// - typed: words already at the cursor; spoken: all live words; final: the cleaned text.
    static func plan(typed: String, spoken: String, final: String, sameApp: Bool, canRevise: Bool) -> Delivery {
        if typed.isEmpty { return sameApp ? .paste(final) : .hold(final) }
        if sameApp, canRevise { return .revise }
        let rest = String(spoken.dropFirst(typed.count))
        if rest.isEmpty { return .nothing }
        return sameApp ? .append(rest) : .hold(rest)
    }
}
