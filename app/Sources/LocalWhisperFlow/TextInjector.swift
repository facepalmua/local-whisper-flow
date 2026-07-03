import AppKit
import ApplicationServices

/// Inserts text at the cursor of the frontmost app:
/// pasteboard swap + synthesized Cmd+V via CGEvent, then clipboard restore.
/// Requires the Accessibility permission (System Settings → Privacy & Security).
enum TextInjector {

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

    /// Returns nil on success, error text on failure.
    @discardableResult
    static func inject(_ text: String) -> String? {
        guard hasAccessibilityPermission else {
            return "Accessibility permission missing — grant it in System Settings → Privacy & Security → Accessibility"
        }
        // Strip control characters except newline/tab (defensive, per handsfree).
        let safe = String(text.unicodeScalars.filter {
            !CharacterSet.controlCharacters.contains($0) || $0 == "\n" || $0 == "\t"
        })

        let pb = NSPasteboard.general
        let saved = pb.string(forType: .string) // save user clipboard (string flavor)

        pb.clearContents()
        pb.setString(safe, forType: .string)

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
        if let saved {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                pb.clearContents()
                pb.setString(saved, forType: .string)
            }
        }
        return nil
    }
}
