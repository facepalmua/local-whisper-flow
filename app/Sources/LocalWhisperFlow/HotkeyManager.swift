import AppKit
import IOKit
import IOKit.hidsystem

/// Dictation triggers (configurable in Settings):
///
/// 1. HOLD Right Option (⌥ᴿ, keyCode 61) or Right Control (⌃ᴿ, keyCode 62):
///    press = start, release = stop. Both are active so internal and external
///    keyboards are covered.
/// 2. COMMAND MODE — hold Right Control + Shift (⌃ᴿ+⇧) and speak an
///    instruction; the spoken text transforms the current selection (or
///    composes fresh text). Right Option is always plain dictation.
/// 3. TOGGLE Shift+Caps Lock (keyCode 57): press once = start, again = stop.
///    Caps Lock only reports state *toggles* (no held-down semantics), so this
///    binding is a toggle. After each trigger we reset the OS caps-lock state
///    via IOKit so dictation doesn't leave CAPITALS typing enabled.
///
/// Uses NSEvent global+local flagsChanged monitors (same pattern as the
/// handsfree/foxsay reference apps).
final class HotkeyManager {
    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var isOptionDown = false
    private var isControlDown = false
    private(set) var commandArmed = false // Shift held during a Right-Control hold → command mode
    private var lastCapsTrigger = Date.distantPast

    var onPress: (() -> Void)?              // hold semantics (Right Option / Right Control)
    var onRelease: ((_ commandMode: Bool) -> Void)?  // true if ⌃ᴿ+⇧ were held
    var onToggle: (() -> Void)?             // toggle semantics (Shift+Caps Lock)

    func start() {
        let handler: (NSEvent) -> Void = { [weak self] event in
            guard let self else { return }
            let mode = Settings.shared.hotkeyMode

            // Arm command mode if Shift is added at any point while Right Control
            // is held (covers both shift-then-control and control-then-shift).
            if self.isControlDown, event.modifierFlags.contains(.shift) {
                self.commandArmed = true
            }

            switch event.keyCode {
            case 61 where mode != "shiftCapsLock": // Right Option — hold to talk (always plain dictation)
                let down = Self.isDown(event.modifierFlags, .option, right: 0x40, left: 0x20)
                if down && !self.isOptionDown {
                    self.isOptionDown = true
                    self.onPress?()
                } else if !down && self.isOptionDown {
                    self.isOptionDown = false
                    self.onRelease?(false)
                }

            case 62 where mode != "shiftCapsLock": // Right Control — hold to talk; +Shift = command mode
                let down = Self.isDown(event.modifierFlags, .control, right: 0x2000, left: 0x1)
                if down && !self.isControlDown {
                    self.isControlDown = true
                    self.commandArmed = event.modifierFlags.contains(.shift)
                    self.onPress?()
                } else if !down && self.isControlDown {
                    self.isControlDown = false
                    let cmd = self.commandArmed
                    self.commandArmed = false
                    self.onRelease?(cmd)
                }

            case 57 where mode != "rightOption": // Caps Lock — toggle, Shift required
                guard event.modifierFlags.contains(.shift) else { return }
                // Debounce: our own IOKit caps-reset can echo a flagsChanged
                // for keyCode 57 while Shift is still held — ignore it.
                guard Date().timeIntervalSince(self.lastCapsTrigger) > 0.4 else { return }
                self.lastCapsTrigger = Date()
                // Undo the caps-lock state change this keypress just caused.
                DispatchQueue.global().asyncAfter(deadline: .now() + 0.1) {
                    Self.setCapsLockState(on: false)
                }
                self.onToggle?()

            default:
                break
            }
        }
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged, handler: handler)
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { event in
            handler(event)
            return event
        }
    }

    func stop() {
        if let m = globalMonitor { NSEvent.removeMonitor(m) }
        if let m = localMonitor { NSEvent.removeMonitor(m) }
        globalMonitor = nil
        localMonitor = nil
    }

    /// Is the RIGHT key of this pair held? The general flag stays set while the left one
    /// is down too, and the recording then never ended. Keyboards that don't report
    /// sides (NX_DEVICE… bits) fall back to the general flag.
    static func isDown(_ flags: NSEvent.ModifierFlags, _ key: NSEvent.ModifierFlags, right: UInt, left: UInt) -> Bool {
        guard flags.contains(key) else { return false }
        return flags.rawValue & right != 0 || flags.rawValue & left == 0
    }

    /// Force the OS caps-lock modifier state via IOKit HID.
    static func setCapsLockState(on: Bool) {
        var connect: io_connect_t = 0
        let service = IOServiceGetMatchingService(
            kIOMainPortDefault, IOServiceMatching("IOHIDSystem"))
        guard service != 0 else { return }
        defer { IOObjectRelease(service) }
        guard IOServiceOpen(service, mach_task_self_, UInt32(kIOHIDParamConnectType), &connect) == KERN_SUCCESS else { return }
        defer { IOServiceClose(connect) }
        IOHIDSetModifierLockState(connect, Int32(kIOHIDCapsLockState), on)
    }
}
