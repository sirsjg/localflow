import Cocoa
import ApplicationServices

/// Inserts text into the focused app by pasting, and reads the current selection by copying.
enum TextInserter {
    typealias ClipboardSnapshot = [NSPasteboardItem]

    private static let pasteboard = NSPasteboard.general
    private static let transientType = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")

    static func snapshotClipboard() -> ClipboardSnapshot {
        (pasteboard.pasteboardItems ?? []).map { item in
            let copy = NSPasteboardItem()
            for type in item.types {
                if let data = item.data(forType: type) { copy.setData(data, forType: type) }
            }
            return copy
        }
    }

    static func restoreClipboard(_ snapshot: ClipboardSnapshot) {
        pasteboard.clearContents()
        if !snapshot.isEmpty { pasteboard.writeObjects(snapshot) }
    }

    /// True when the system reports a focused UI element. Apps that don't implement
    /// accessibility report nothing either way, so "unknown" counts as focused.
    static func hasFocusedElement() -> Bool {
        let system = AXUIElementCreateSystemWide()
        var focused: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &focused)
        return result != .noValue
    }

    /// Pastes `text` at the cursor. If `restore` is non-nil, that clipboard is put back afterwards.
    static func paste(_ text: String, restore: ClipboardSnapshot?) {
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        if restore != nil { pasteboard.setString("", forType: transientType) }
        let ourChange = pasteboard.changeCount
        postKey(9, flags: .maskCommand)  // ⌘V
        if let restore {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                if pasteboard.changeCount == ourChange { restoreClipboard(restore) }
            }
        }
    }

    /// Copies the current selection with ⌘C. Returns nil when nothing was selected.
    static func copySelection() async -> String? {
        let before = pasteboard.changeCount
        postKey(8, flags: .maskCommand)  // ⌘C
        for _ in 0..<15 {
            try? await Task.sleep(nanoseconds: 30_000_000)
            if pasteboard.changeCount != before {
                let text = pasteboard.string(forType: .string)
                return (text?.isEmpty ?? true) ? nil : text
            }
        }
        return nil
    }

    private static func postKey(_ keyCode: CGKeyCode, flags: CGEventFlags) {
        // A private event source keeps any physically held modifiers out of the shortcut.
        let source = CGEventSource(stateID: .privateState)
        for down in [true, false] {
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: down) else { continue }
            event.flags = flags
            event.setIntegerValueField(.eventSourceUserData, value: HotkeyMonitor.syntheticMarker)
            event.post(tap: .cghidEventTap)
        }
    }
}
