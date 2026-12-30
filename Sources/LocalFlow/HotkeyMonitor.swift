import Cocoa

enum HotkeyEvent {
    case dictationDown, dictationUp, commandDown, commandUp
    /// A regular key was pressed while a hotkey was held (the user is typing a shortcut).
    case chord
    case escape
}

/// Watches modifier keys through a CGEvent tap. Needs Accessibility permission.
final class HotkeyMonitor {
    struct Key {
        let keyCode: Int64
        let flagMask: UInt64
    }

    /// Marker set on events LocalFlow posts itself so the tap ignores them.
    static let syntheticMarker: Int64 = 0x4C_46_4C_57

    /// Every key name the config accepts, in the order the setup window lists them.
    static let keyNames = ["rightOption", "leftOption", "rightCommand", "leftCommand", "rightControl", "rightShift", "fn"]

    static func key(named name: String) -> Key? {
        switch name {
        case "rightOption": return Key(keyCode: 61, flagMask: 0x40)
        case "leftOption": return Key(keyCode: 58, flagMask: 0x20)
        case "rightCommand": return Key(keyCode: 54, flagMask: 0x10)
        case "leftCommand": return Key(keyCode: 55, flagMask: 0x08)
        case "rightControl": return Key(keyCode: 62, flagMask: 0x2000)
        case "rightShift": return Key(keyCode: 60, flagMask: 0x04)
        case "fn": return Key(keyCode: 63, flagMask: CGEventFlags.maskSecondaryFn.rawValue)
        default: return nil
        }
    }

    static func displayName(_ name: String) -> String {
        switch name {
        case "rightOption": return "Right ⌥"
        case "leftOption": return "Left ⌥"
        case "rightCommand": return "Right ⌘"
        case "leftCommand": return "Left ⌘"
        case "rightControl": return "Right ⌃"
        case "rightShift": return "Right ⇧"
        case "fn": return "fn"
        default: return name
        }
    }

    var dictationKey: Key?
    var commandKey: Key?
    var onEvent: ((HotkeyEvent) -> Void)?
    /// Whether Escape should be swallowed (only while recording or processing).
    var shouldCaptureEscape: () -> Bool = { false }

    private var tap: CFMachPort?
    private var dictationHeld = false
    private var commandHeld = false

    var isRunning: Bool { tap != nil }

    func start() -> Bool {
        guard tap == nil else { return true }
        let mask = (1 << CGEventType.flagsChanged.rawValue) | (1 << CGEventType.keyDown.rawValue)
        let callback: CGEventTapCallBack = { _, type, event, refcon in
            let monitor = Unmanaged<HotkeyMonitor>.fromOpaque(refcon!).takeUnretainedValue()
            return monitor.handle(type: type, event: event)
        }
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
            eventsOfInterest: CGEventMask(mask), callback: callback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else { return false }
        self.tap = tap
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        return true
    }

    private func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return Unmanaged.passUnretained(event)
        }
        if event.getIntegerValueField(.eventSourceUserData) == Self.syntheticMarker {
            return Unmanaged.passUnretained(event)
        }
        let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
        let flags = event.flags.rawValue

        if type == .flagsChanged {
            if let key = dictationKey, keyCode == key.keyCode {
                let down = flags & key.flagMask != 0
                if down != dictationHeld {
                    dictationHeld = down
                    emit(down ? .dictationDown : .dictationUp)
                }
            } else if let key = commandKey, keyCode == key.keyCode {
                let down = flags & key.flagMask != 0
                if down != commandHeld {
                    commandHeld = down
                    emit(down ? .commandDown : .commandUp)
                }
            }
        } else if type == .keyDown {
            if keyCode == 53, shouldCaptureEscape() {
                emit(.escape)
                return nil
            }
            if dictationHeld || commandHeld {
                emit(.chord)
            }
        }
        return Unmanaged.passUnretained(event)
    }

    private func emit(_ event: HotkeyEvent) {
        DispatchQueue.main.async { self.onEvent?(event) }
    }
}
