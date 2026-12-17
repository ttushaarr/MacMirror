import Foundation
import CoreGraphics
import AppKit
import Carbon.HIToolbox

/// Executes mouse, scroll, and keyboard events on macOS via CoreGraphics `CGEvent`.
final class InputInjector: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.macmirror.input", qos: .userInteractive)
    private let source: CGEventSource?
    private var displayBounds: CGRect = CGDisplayBounds(CGMainDisplayID())
    private var isLeftDragging = false

    init() {
        self.source = CGEventSource(stateID: .hidSystemState)
    }

    func updateDisplay(displayID: CGDirectDisplayID) {
        let bounds = CGDisplayBounds(displayID)
        queue.async {
            self.displayBounds = bounds
        }
    }

    // MARK: - Pointer (Normalized 0..1 coordinates for Direct Touch Mode)

    func moveNormalized(x: Double, y: Double, dragging: Bool = false) {
        queue.async {
            let pt = self.clampPoint(
                x: self.displayBounds.origin.x + x * self.displayBounds.width,
                y: self.displayBounds.origin.y + y * self.displayBounds.height
            )
            let type: CGEventType = (dragging || self.isLeftDragging) ? .leftMouseDragged : .mouseMoved
            if let ev = CGEvent(mouseEventSource: self.source, mouseType: type, mouseCursorPosition: pt, mouseButton: .left) {
                ev.post(tap: .cghidEventTap)
            }
        }
    }

    func mouseDownNormalized(x: Double, y: Double, button: String = "left", clickCount: Int = 1) {
        queue.async {
            let pt = self.clampPoint(
                x: self.displayBounds.origin.x + x * self.displayBounds.width,
                y: self.displayBounds.origin.y + y * self.displayBounds.height
            )
            let isRight = (button == "right")
            let type: CGEventType = isRight ? .rightMouseDown : .leftMouseDown
            let cgButton: CGMouseButton = isRight ? .right : .left
            if !isRight { self.isLeftDragging = true }

            // Move cursor first so macOS updates hover/target window before click
            if let moveEv = CGEvent(mouseEventSource: self.source, mouseType: .mouseMoved, mouseCursorPosition: pt, mouseButton: .left) {
                moveEv.post(tap: .cghidEventTap)
            }
            if let ev = CGEvent(mouseEventSource: self.source, mouseType: type, mouseCursorPosition: pt, mouseButton: cgButton) {
                ev.setIntegerValueField(.mouseEventClickState, value: Int64(max(1, clickCount)))
                ev.post(tap: .cghidEventTap)
            }
        }
    }

    func mouseUpNormalized(x: Double, y: Double, button: String = "left", clickCount: Int = 1) {
        queue.async {
            let pt = self.clampPoint(
                x: self.displayBounds.origin.x + x * self.displayBounds.width,
                y: self.displayBounds.origin.y + y * self.displayBounds.height
            )
            let isRight = (button == "right")
            let type: CGEventType = isRight ? .rightMouseUp : .leftMouseUp
            let cgButton: CGMouseButton = isRight ? .right : .left
            if !isRight { self.isLeftDragging = false }

            if let ev = CGEvent(mouseEventSource: self.source, mouseType: type, mouseCursorPosition: pt, mouseButton: cgButton) {
                ev.setIntegerValueField(.mouseEventClickState, value: Int64(max(1, clickCount)))
                ev.post(tap: .cghidEventTap)
            }
        }
    }

    func clickNormalized(x: Double, y: Double, button: String = "left", clickCount: Int = 1) {
        queue.async {
            let pt = self.clampPoint(
                x: self.displayBounds.origin.x + x * self.displayBounds.width,
                y: self.displayBounds.origin.y + y * self.displayBounds.height
            )
            let isRight = (button == "right")
            let downType: CGEventType = isRight ? .rightMouseDown : .leftMouseDown
            let upType: CGEventType = isRight ? .rightMouseUp : .leftMouseUp
            let cgButton: CGMouseButton = isRight ? .right : .left

            if let moveEv = CGEvent(mouseEventSource: self.source, mouseType: .mouseMoved, mouseCursorPosition: pt, mouseButton: .left) {
                moveEv.post(tap: .cghidEventTap)
            }

            for count in 1...max(1, clickCount) {
                if let down = CGEvent(mouseEventSource: self.source, mouseType: downType, mouseCursorPosition: pt, mouseButton: cgButton) {
                    down.setIntegerValueField(.mouseEventClickState, value: Int64(count))
                    down.post(tap: .cghidEventTap)
                }
                if let up = CGEvent(mouseEventSource: self.source, mouseType: upType, mouseCursorPosition: pt, mouseButton: cgButton) {
                    up.setIntegerValueField(.mouseEventClickState, value: Int64(count))
                    up.post(tap: .cghidEventTap)
                }
            }
        }
    }

    // MARK: - Trackpad Mode (Relative Movement & Click at Current Cursor)

    func moveRelative(dx: Double, dy: Double, dragging: Bool = false) {
        queue.async {
            let current = CGEvent(source: nil)?.location ?? CGPoint(x: self.displayBounds.midX, y: self.displayBounds.midY)
            let pt = self.clampPoint(x: current.x + dx, y: current.y + dy)
            let type: CGEventType = (dragging || self.isLeftDragging) ? .leftMouseDragged : .mouseMoved
            if let ev = CGEvent(mouseEventSource: self.source, mouseType: type, mouseCursorPosition: pt, mouseButton: .left) {
                ev.post(tap: .cghidEventTap)
            }
        }
    }

    func clickCurrent(button: String = "left", clickCount: Int = 1) {
        queue.async {
            let pt = self.clampPointPoint(CGEvent(source: nil)?.location ?? CGPoint(x: self.displayBounds.midX, y: self.displayBounds.midY))
            let isRight = (button == "right")
            let downType: CGEventType = isRight ? .rightMouseDown : .leftMouseDown
            let upType: CGEventType = isRight ? .rightMouseUp : .leftMouseUp
            let cgButton: CGMouseButton = isRight ? .right : .left

            for count in 1...max(1, clickCount) {
                if let down = CGEvent(mouseEventSource: self.source, mouseType: downType, mouseCursorPosition: pt, mouseButton: cgButton) {
                    down.setIntegerValueField(.mouseEventClickState, value: Int64(count))
                    down.post(tap: .cghidEventTap)
                }
                if let up = CGEvent(mouseEventSource: self.source, mouseType: upType, mouseCursorPosition: pt, mouseButton: cgButton) {
                    up.setIntegerValueField(.mouseEventClickState, value: Int64(count))
                    up.post(tap: .cghidEventTap)
                }
            }
        }
    }

    func mouseDownCurrent(button: String = "left") {
        queue.async {
            let pt = self.clampPointPoint(CGEvent(source: nil)?.location ?? CGPoint(x: self.displayBounds.midX, y: self.displayBounds.midY))
            let isRight = (button == "right")
            if !isRight { self.isLeftDragging = true }
            if let ev = CGEvent(mouseEventSource: self.source, mouseType: isRight ? .rightMouseDown : .leftMouseDown, mouseCursorPosition: pt, mouseButton: isRight ? .right : .left) {
                ev.post(tap: .cghidEventTap)
            }
        }
    }

    func mouseUpCurrent(button: String = "left") {
        queue.async {
            let pt = self.clampPointPoint(CGEvent(source: nil)?.location ?? CGPoint(x: self.displayBounds.midX, y: self.displayBounds.midY))
            let isRight = (button == "right")
            if !isRight { self.isLeftDragging = false }
            if let ev = CGEvent(mouseEventSource: self.source, mouseType: isRight ? .rightMouseUp : .leftMouseUp, mouseCursorPosition: pt, mouseButton: isRight ? .right : .left) {
                ev.post(tap: .cghidEventTap)
            }
        }
    }

    // MARK: - Scroll

    func scroll(dx: Double, dy: Double) {
        queue.async {
            let wy = Int32(dy.rounded())
            let wx = Int32(dx.rounded())
            guard wy != 0 || wx != 0 else { return }
            if let ev = CGEvent(
                scrollWheelEvent2Source: self.source,
                units: .pixel,
                wheelCount: 2,
                wheel1: wy,
                wheel2: wx,
                wheel3: 0
            ) {
                ev.post(tap: .cghidEventTap)
            }
        }
    }

    // MARK: - Keyboard

    func typeText(_ text: String, modifiers: [String] = []) {
        guard !text.isEmpty else { return }
        queue.async {
            let flags = self.parseModifiers(modifiers)
            if flags.isEmpty {
                // Use Unicode string events for clean arbitrary character input
                for scalarChar in text {
                    let s = String(scalarChar)
                    let utf16 = Array(s.utf16)
                    if let down = CGEvent(keyboardEventSource: self.source, virtualKey: 0, keyDown: true) {
                        down.keyboardSetUnicodeString(stringLength: utf16.count, unicodeString: utf16)
                        down.post(tap: .cghidEventTap)
                    }
                    if let up = CGEvent(keyboardEventSource: self.source, virtualKey: 0, keyDown: false) {
                        up.keyboardSetUnicodeString(stringLength: utf16.count, unicodeString: utf16)
                        up.post(tap: .cghidEventTap)
                    }
                }
            } else {
                // With modifiers (e.g. Cmd+C), map to virtual key codes so shortcuts work
                for ch in text.lowercased() {
                    if let (code, needsShift) = Self.charToKeyCode[ch] {
                        var combined = flags
                        if needsShift { combined.insert(.maskShift) }
                        self.postKeyCode(code, flags: combined)
                    }
                }
            }
        }
    }

    func sendKey(name: String, modifiers: [String] = []) {
        queue.async {
            let flags = self.parseModifiers(modifiers)
            let lowered = name.lowercased()
            if let code = Self.namedKeyCodes[lowered] {
                self.postKeyCode(code, flags: flags)
            } else if lowered.count == 1, let ch = lowered.first, let (code, needsShift) = Self.charToKeyCode[ch] {
                var combined = flags
                if needsShift { combined.insert(.maskShift) }
                self.postKeyCode(code, flags: combined)
            }
        }
    }

    func performSystemAction(_ action: String) {
        queue.async {
            switch action {
            case "spotlight":
                self.postKeyCode(CGKeyCode(kVK_Space), flags: .maskCommand)
            case "mission_control":
                self.postKeyCode(CGKeyCode(kVK_UpArrow), flags: .maskControl)
            case "app_switcher":
                self.postKeyCode(CGKeyCode(kVK_Tab), flags: .maskCommand)
            case "copy":
                self.postKeyCode(CGKeyCode(kVK_ANSI_C), flags: .maskCommand)
            case "paste":
                self.postKeyCode(CGKeyCode(kVK_ANSI_V), flags: .maskCommand)
            case "cut":
                self.postKeyCode(CGKeyCode(kVK_ANSI_X), flags: .maskCommand)
            case "undo":
                self.postKeyCode(CGKeyCode(kVK_ANSI_Z), flags: .maskCommand)
            case "select_all":
                self.postKeyCode(CGKeyCode(kVK_ANSI_A), flags: .maskCommand)
            case "vol_up":
                self.postMediaKey(NX_KEYTYPE_SOUND_UP)
            case "vol_down":
                self.postMediaKey(NX_KEYTYPE_SOUND_DOWN)
            case "mute":
                self.postMediaKey(NX_KEYTYPE_MUTE)
            case "play_pause":
                self.postMediaKey(NX_KEYTYPE_PLAY)
            default:
                break
            }
        }
    }

    // MARK: - Helpers

    private func clampPoint(x: Double, y: Double) -> CGPoint {
        let minX = displayBounds.minX
        let maxX = max(minX, displayBounds.maxX - 1)
        let minY = displayBounds.minY
        let maxY = max(minY, displayBounds.maxY - 1)
        return CGPoint(
            x: min(max(x, minX), maxX),
            y: min(max(y, minY), maxY)
        )
    }

    private func clampPointPoint(_ pt: CGPoint) -> CGPoint {
        clampPoint(x: pt.x, y: pt.y)
    }

    private func postKeyCode(_ keyCode: CGKeyCode, flags: CGEventFlags) {
        if let down = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true) {
            down.flags = flags
            down.post(tap: .cghidEventTap)
        }
        if let up = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false) {
            up.flags = flags
            up.post(tap: .cghidEventTap)
        }
    }

    private func postMediaKey(_ key: Int32) {
        DispatchQueue.main.async {
            func post(down: Bool) {
                let flags = NSEvent.ModifierFlags(rawValue: down ? 0x0a00 : 0x0b00)
                let data1 = Int((key << 16) | (down ? 0x0a00 : 0x0b00))
                if let ev = NSEvent.otherEvent(
                    with: .systemDefined,
                    location: .zero,
                    modifierFlags: flags,
                    timestamp: 0,
                    windowNumber: 0,
                    context: nil,
                    subtype: 8,
                    data1: data1,
                    data2: -1
                ) {
                    ev.cgEvent?.post(tap: .cghidEventTap)
                }
            }
            post(down: true)
            post(down: false)
        }
    }

    private func parseModifiers(_ modifiers: [String]) -> CGEventFlags {
        var flags: CGEventFlags = []
        for mod in modifiers {
            switch mod.lowercased() {
            case "cmd", "command", "meta": flags.insert(.maskCommand)
            case "opt", "option", "alt": flags.insert(.maskAlternate)
            case "ctrl", "control": flags.insert(.maskControl)
            case "shift": flags.insert(.maskShift)
            default: break
            }
        }
        return flags
    }

    private static let namedKeyCodes: [String: CGKeyCode] = [
        "enter": CGKeyCode(kVK_Return),
        "return": CGKeyCode(kVK_Return),
        "tab": CGKeyCode(kVK_Tab),
        "space": CGKeyCode(kVK_Space),
        "backspace": CGKeyCode(kVK_Delete),
        "delete": CGKeyCode(kVK_ForwardDelete),
        "escape": CGKeyCode(kVK_Escape),
        "esc": CGKeyCode(kVK_Escape),
        "left": CGKeyCode(kVK_LeftArrow),
        "arrowleft": CGKeyCode(kVK_LeftArrow),
        "right": CGKeyCode(kVK_RightArrow),
        "arrowright": CGKeyCode(kVK_RightArrow),
        "up": CGKeyCode(kVK_UpArrow),
        "arrowup": CGKeyCode(kVK_UpArrow),
        "down": CGKeyCode(kVK_DownArrow),
        "arrowdown": CGKeyCode(kVK_DownArrow),
        "home": CGKeyCode(kVK_Home),
        "end": CGKeyCode(kVK_End),
        "pageup": CGKeyCode(kVK_PageUp),
        "pagedown": CGKeyCode(kVK_PageDown),
        "f1": CGKeyCode(kVK_F1), "f2": CGKeyCode(kVK_F2), "f3": CGKeyCode(kVK_F3),
        "f4": CGKeyCode(kVK_F4), "f5": CGKeyCode(kVK_F5), "f6": CGKeyCode(kVK_F6),
        "f7": CGKeyCode(kVK_F7), "f8": CGKeyCode(kVK_F8), "f9": CGKeyCode(kVK_F9),
        "f10": CGKeyCode(kVK_F10), "f11": CGKeyCode(kVK_F11), "f12": CGKeyCode(kVK_F12)
    ]

    private static let charToKeyCode: [Character: (CGKeyCode, Bool)] = [
        "a": (CGKeyCode(kVK_ANSI_A), false), "b": (CGKeyCode(kVK_ANSI_B), false),
        "c": (CGKeyCode(kVK_ANSI_C), false), "d": (CGKeyCode(kVK_ANSI_D), false),
        "e": (CGKeyCode(kVK_ANSI_E), false), "f": (CGKeyCode(kVK_ANSI_F), false),
        "g": (CGKeyCode(kVK_ANSI_G), false), "h": (CGKeyCode(kVK_ANSI_H), false),
        "i": (CGKeyCode(kVK_ANSI_I), false), "j": (CGKeyCode(kVK_ANSI_J), false),
        "k": (CGKeyCode(kVK_ANSI_K), false), "l": (CGKeyCode(kVK_ANSI_L), false),
        "m": (CGKeyCode(kVK_ANSI_M), false), "n": (CGKeyCode(kVK_ANSI_N), false),
        "o": (CGKeyCode(kVK_ANSI_O), false), "p": (CGKeyCode(kVK_ANSI_P), false),
        "q": (CGKeyCode(kVK_ANSI_Q), false), "r": (CGKeyCode(kVK_ANSI_R), false),
        "s": (CGKeyCode(kVK_ANSI_S), false), "t": (CGKeyCode(kVK_ANSI_T), false),
        "u": (CGKeyCode(kVK_ANSI_U), false), "v": (CGKeyCode(kVK_ANSI_V), false),
        "w": (CGKeyCode(kVK_ANSI_W), false), "x": (CGKeyCode(kVK_ANSI_X), false),
        "y": (CGKeyCode(kVK_ANSI_Y), false), "z": (CGKeyCode(kVK_ANSI_Z), false),
        "0": (CGKeyCode(kVK_ANSI_0), false), "1": (CGKeyCode(kVK_ANSI_1), false),
        "2": (CGKeyCode(kVK_ANSI_2), false), "3": (CGKeyCode(kVK_ANSI_3), false),
        "4": (CGKeyCode(kVK_ANSI_4), false), "5": (CGKeyCode(kVK_ANSI_5), false),
        "6": (CGKeyCode(kVK_ANSI_6), false), "7": (CGKeyCode(kVK_ANSI_7), false),
        "8": (CGKeyCode(kVK_ANSI_8), false), "9": (CGKeyCode(kVK_ANSI_9), false),
        " ": (CGKeyCode(kVK_Space), false), "-": (CGKeyCode(kVK_ANSI_Minus), false),
        "=": (CGKeyCode(kVK_ANSI_Equal), false), "[": (CGKeyCode(kVK_ANSI_LeftBracket), false),
        "]": (CGKeyCode(kVK_ANSI_RightBracket), false), "\\": (CGKeyCode(kVK_ANSI_Backslash), false),
        ";": (CGKeyCode(kVK_ANSI_Semicolon), false), "'": (CGKeyCode(kVK_ANSI_Quote), false),
        ",": (CGKeyCode(kVK_ANSI_Comma), false), ".": (CGKeyCode(kVK_ANSI_Period), false),
        "/": (CGKeyCode(kVK_ANSI_Slash), false), "`": (CGKeyCode(kVK_ANSI_Grave), false),
        "+": (CGKeyCode(kVK_ANSI_Equal), true), "_": (CGKeyCode(kVK_ANSI_Minus), true),
        "!": (CGKeyCode(kVK_ANSI_1), true), "@": (CGKeyCode(kVK_ANSI_2), true),
        "#": (CGKeyCode(kVK_ANSI_3), true), "$": (CGKeyCode(kVK_ANSI_4), true),
        "%": (CGKeyCode(kVK_ANSI_5), true), "^": (CGKeyCode(kVK_ANSI_6), true),
        "&": (CGKeyCode(kVK_ANSI_7), true), "*": (CGKeyCode(kVK_ANSI_8), true),
        "(": (CGKeyCode(kVK_ANSI_9), true), ")": (CGKeyCode(kVK_ANSI_0), true)
    ]
}
