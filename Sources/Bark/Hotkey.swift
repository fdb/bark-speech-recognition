import CoreGraphics
import Foundation

/// Supported modifier keys for triggering dictation.
enum HotkeyPreset: String, CaseIterable, Identifiable {
    case rightOption
    case rightCommand
    case rightShift
    case leftOption
    case fn

    var id: String { rawValue }

    var title: String {
        switch self {
        case .rightOption: return "Right ⌥ (Option)"
        case .rightCommand: return "Right ⌘ (Command)"
        case .rightShift: return "Right ⇧ (Shift)"
        case .leftOption: return "Left ⌥ (Option)"
        case .fn: return "Fn (Globe)"
        }
    }

    var shortName: String {
        switch self {
        case .rightOption: return "right ⌥"
        case .rightCommand: return "right ⌘"
        case .rightShift: return "right ⇧"
        case .leftOption: return "left ⌥"
        case .fn: return "Fn"
        }
    }

    var symbol: String {
        switch self {
        case .rightOption, .leftOption: return "⌥"
        case .rightCommand: return "⌘"
        case .rightShift: return "⇧"
        case .fn: return "Fn"
        }
    }

    var keyCode: Int64 {
        switch self {
        case .rightOption: return 61
        case .rightCommand: return 54
        case .rightShift: return 60
        case .leftOption: return 58
        case .fn: return 63
        }
    }

    var deviceMask: UInt64 {
        switch self {
        case .rightOption: return 0x40  // NX_DEVICERALTKEYMASK
        case .rightCommand: return 0x10  // NX_DEVICERCMDKEYMASK
        case .rightShift: return 0x04  // NX_DEVICERSHIFTKEYMASK
        case .leftOption: return 0x20  // NX_DEVICELALTKEYMASK
        case .fn: return CGEventFlags.maskSecondaryFn.rawValue
        }
    }

    var modifierFlag: CGEventFlags {
        switch self {
        case .rightOption, .leftOption: return .maskAlternate
        case .rightCommand: return .maskCommand
        case .rightShift: return .maskShift
        case .fn: return .maskSecondaryFn
        }
    }
}

/// Watches the configured modifier key system-wide with a listen-only event tap.
/// Needs Accessibility (or Input Monitoring) permission; `start()` returns false without it.
final class Hotkey {
    var preset: HotkeyPreset = .rightOption {
        didSet {
            if preset != oldValue { isDown = false }
        }
    }

    var onPress: () -> Void = {}
    var onRelease: () -> Void = {}
    /// Another key was pressed or a mouse button was clicked while the hotkey was down (e.g. ⌥E or ⌥-click): not dictation.
    var onChord: () -> Void = {}
    /// Escape was pressed (used to cancel hands-free dictation).
    var onEscape: () -> Void = {}
    /// The user typed or clicked: the cursor may have moved since the last paste.
    var onInput: () -> Void = {}

    /// Marks events Bark posts itself (the ⌘V of a paste) so the tap ignores them.
    static let ownEventTag: Int64 = 0x4241524B  // "BARK"
    private static let escapeKeyCode: Int64 = 53

    private var tap: CFMachPort?
    private var isDown = false

    var isRunning: Bool { tap != nil }

    func start() -> Bool {
        if tap != nil { return true }
        let mask = [CGEventType.flagsChanged, .keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]
            .reduce(0) { $0 | (1 << $1.rawValue) }
        guard
            let tap = CGEvent.tapCreate(
                tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly,
                eventsOfInterest: CGEventMask(mask),
                callback: { _, type, event, refcon in
                    let hotkey = Unmanaged<Hotkey>.fromOpaque(refcon!).takeUnretainedValue()
                    hotkey.handle(type: type, event: event)
                    return Unmanaged.passUnretained(event)
                },
                userInfo: Unmanaged.passUnretained(self).toOpaque())
        else { return false }
        let source = CFMachPortCreateRunLoopSource(nil, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        self.tap = tap
        return true
    }

    private func handle(type: CGEventType, event: CGEvent) {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
        case .flagsChanged:
            let down = event.flags.rawValue & preset.deviceMask != 0
            if event.getIntegerValueField(.keyboardEventKeycode) == preset.keyCode {
                if down, !isDown {
                    isDown = true
                    DispatchQueue.main.async { self.onPress() }
                } else if !down, isDown {
                    isDown = false
                    DispatchQueue.main.async { self.onRelease() }
                }
            } else if isDown, !event.flags.contains(preset.modifierFlag) {
                // Missed the preset's own release event and the modifier is completely cleared.
                isDown = false
                DispatchQueue.main.async { self.onRelease() }
            }
        case .keyDown:
            guard event.getIntegerValueField(.eventSourceUserData) != Self.ownEventTag else { return }
            let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
            let wasDown = isDown
            DispatchQueue.main.async {
                if wasDown { self.onChord() }
                if keyCode == Self.escapeKeyCode { self.onEscape() }
                self.onInput()
            }
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            let wasDown = isDown
            DispatchQueue.main.async {
                if wasDown { self.onChord() }
                self.onInput()
            }
        default:
            break
        }
    }
}
