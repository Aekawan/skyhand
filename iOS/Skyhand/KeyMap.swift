import RemoteProtocol
import UIKit

/// Translates iOS keyboard input into macOS virtual key codes (kVK_*, US ANSI positions).
enum KeyMap {
    static let returnKey: UInt16 = 36
    static let tab: UInt16 = 48
    static let space: UInt16 = 49
    static let delete: UInt16 = 51
    static let escape: UInt16 = 53
    static let forwardDelete: UInt16 = 117
    static let left: UInt16 = 123
    static let right: UInt16 = 124
    static let down: UInt16 = 125
    static let up: UInt16 = 126
    static let command: UInt16 = 55
    static let shift: UInt16 = 56
    static let option: UInt16 = 58
    static let control: UInt16 = 59
    static let function: UInt16 = 63

    /// The physical modifier keys for a set of modifiers, in the order to press them.
    static func modifierKeys(_ m: Modifiers) -> [(Modifiers, UInt16)] {
        [(Modifiers.control, control), (.option, option), (.shift, shift), (.command, command), (.function, function)]
            .filter { m.contains($0.0) }
    }

    private static let letters: [UInt16] = [0, 11, 8, 2, 14, 3, 5, 4, 34, 38, 40, 37, 46, 45, 31, 35, 12, 15, 1, 17, 32, 9, 13, 7, 16, 6] // a…z
    private static let digits: [UInt16] = [29, 18, 19, 20, 21, 23, 22, 26, 28, 25] // 0…9

    /// Character → (key code, needs shift), for sending shortcuts like ⌘C typed on the soft keyboard.
    static func keyCode(for char: Character) -> (UInt16, Bool)? {
        let s = String(char)
        if let ascii = char.asciiValue {
            switch ascii {
            case 97...122: return (letters[Int(ascii - 97)], false)
            case 65...90: return (letters[Int(ascii - 65)], true)
            case 48...57: return (digits[Int(ascii - 48)], false)
            default: break
            }
        }
        let plain: [String: UInt16] = ["-": 27, "=": 24, "[": 33, "]": 30, "\\": 42, ";": 41, "'": 39,
                                       "`": 50, ",": 43, ".": 47, "/": 44, " ": 49, "\n": 36, "\t": 48]
        if let c = plain[s] { return (c, false) }
        let shifted: [String: UInt16] = ["!": 18, "@": 19, "#": 20, "$": 21, "%": 23, "^": 22, "&": 26, "*": 28,
                                         "(": 25, ")": 29, "_": 27, "+": 24, "{": 33, "}": 30, "|": 42, ":": 41,
                                         "\"": 39, "~": 50, "<": 43, ">": 47, "?": 44]
        if let c = shifted[s] { return (c, true) }
        return nil
    }

    /// Hardware keyboard (HID usage) → mac key code.
    static func keyCode(for hid: UIKeyboardHIDUsage) -> UInt16? {
        let raw = hid.rawValue
        switch raw {
        case 0x04...0x1D: return letters[raw - 0x04]
        case 0x1E...0x26: return digits[raw - 0x1E + 1]
        case 0x27: return digits[0]
        default: return hidTable[raw]
        }
    }

    private static let hidTable: [Int: UInt16] = [
        0x28: 36, 0x29: 53, 0x2A: 51, 0x2B: 48, 0x2C: 49, 0x2D: 27, 0x2E: 24, 0x2F: 33, 0x30: 30, 0x31: 42,
        0x33: 41, 0x34: 39, 0x35: 50, 0x36: 43, 0x37: 47, 0x38: 44, 0x39: 57,
        0x3A: 122, 0x3B: 120, 0x3C: 99, 0x3D: 118, 0x3E: 96, 0x3F: 97, 0x40: 98, 0x41: 100, 0x42: 101,
        0x43: 109, 0x44: 103, 0x45: 111,
        0x4A: 115, 0x4B: 116, 0x4C: 117, 0x4D: 119, 0x4E: 121, 0x4F: 124, 0x50: 123, 0x51: 125, 0x52: 126,
        0xE0: 59, 0xE1: 56, 0xE2: 58, 0xE3: 55, 0xE4: 62, 0xE5: 60, 0xE6: 61, 0xE7: 54,
    ]

    static func modifiers(_ flags: UIKeyModifierFlags) -> Modifiers {
        var m: Modifiers = []
        if flags.contains(.shift) { m.insert(.shift) }
        if flags.contains(.control) { m.insert(.control) }
        if flags.contains(.alternate) { m.insert(.option) }
        if flags.contains(.command) { m.insert(.command) }
        if flags.contains(.alphaShift) { m.insert(.capsLock) }
        return m
    }
}
