import AppKit
import CoreGraphics

/// Puts text into the focused field of the frontmost app by pasting it,
/// then puts the previous clipboard contents back.
@MainActor
enum Inserter {
    private static let vKeyCode: CGKeyCode = 9  // kVK_ANSI_V, by physical position

    private static var savedItems: [NSPasteboardItem]?
    private static var expectedChangeCount: Int?
    private static var restoreWork: DispatchWorkItem?

    static func paste(_ text: String) {
        let pasteboard = NSPasteboard.general
        restoreWork?.cancel()

        // Keep the original pre-dictation clipboard if we are pasting again before the previous restore ran.
        if savedItems == nil || pasteboard.changeCount != expectedChangeCount {
            savedItems = (pasteboard.pasteboardItems ?? []).map { item in
                let copy = NSPasteboardItem()
                for type in item.types {
                    if let data = item.data(forType: type) { copy.setData(data, forType: type) }
                }
                return copy
            }
        }

        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        // Ask clipboard managers to skip this entry (nspasteboard.org convention).
        pasteboard.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
        let ourChange = pasteboard.changeCount
        expectedChangeCount = ourChange

        let source = CGEventSource(stateID: .combinedSessionState)
        let down = CGEvent(keyboardEventSource: source, virtualKey: vKeyCode, keyDown: true)
        let up = CGEvent(keyboardEventSource: source, virtualKey: vKeyCode, keyDown: false)
        for event in [down, up] {
            event?.flags = .maskCommand
            event?.setIntegerValueField(.eventSourceUserData, value: Hotkey.ownEventTag)
        }
        down?.post(tap: .cghidEventTap)
        up?.post(tap: .cghidEventTap)

        // Give the target app time to read the pasteboard before restoring it.
        let work = DispatchWorkItem {
            defer {
                savedItems = nil
                expectedChangeCount = nil
                restoreWork = nil
            }
            guard pasteboard.changeCount == ourChange else { return }  // something else was copied meanwhile
            pasteboard.clearContents()
            if let savedItems, !savedItems.isEmpty { pasteboard.writeObjects(savedItems) }
        }
        restoreWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }
}
