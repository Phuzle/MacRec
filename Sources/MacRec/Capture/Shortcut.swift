import AppKit
import Carbon.HIToolbox

/// A global shortcut written as `cmd+shift+r`: modifiers (cmd, shift, opt, ctrl) then one key.
/// At least one of cmd, opt or ctrl is required, so a shortcut never swallows plain typing.
struct Shortcut: Equatable, Sendable {
    var key: String
    var cmd = false, shift = false, opt = false, ctrl = false

    init?(_ text: String) {
        let parts = text.lowercased().split(separator: "+", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
        guard let k = parts.last, Self.keyCodes[k] != nil else { return nil }
        key = k
        for m in parts.dropLast() {
            switch m {
            case "cmd", "command": if cmd { return nil }; cmd = true
            case "shift": if shift { return nil }; shift = true
            case "opt", "option", "alt": if opt { return nil }; opt = true
            case "ctrl", "control": if ctrl { return nil }; ctrl = true
            default: return nil
            }
        }
        guard cmd || opt || ctrl else { return nil }
    }

    /// Canonical text: modifiers in the order cmd, shift, opt, ctrl.
    var string: String { ((cmd ? ["cmd"] : []) + (shift ? ["shift"] : []) + (opt ? ["opt"] : []) + (ctrl ? ["ctrl"] : []) + [key]).joined(separator: "+") }
    /// As menus show it: ⌃⌥⇧⌘R.
    var display: String {
        (ctrl ? "⌃" : "") + (opt ? "⌥" : "") + (shift ? "⇧" : "") + (cmd ? "⌘" : "") + (key.count == 1 ? key.uppercased() : key.capitalized)
    }
    var keyCode: Int { Self.keyCodes[key]! }
    /// For `NSMenuItem.keyEquivalent`: the character itself, a space, or the function-key character.
    var menuKeyEquivalent: String {
        if key == "space" { return " " }
        if key.count > 1, key.hasPrefix("f"), let n = Int(key.dropFirst()), let u = UnicodeScalar(NSF1FunctionKey + n - 1) { return String(Character(u)) }
        return key
    }
    /// For `NSMenuItem.keyEquivalentModifierMask`.
    var menuModifiers: NSEvent.ModifierFlags {
        var m: NSEvent.ModifierFlags = []
        if cmd { m.insert(.command) }; if shift { m.insert(.shift) }; if opt { m.insert(.option) }; if ctrl { m.insert(.control) }
        return m
    }
    var carbonModifiers: Int { (cmd ? cmdKey : 0) | (shift ? shiftKey : 0) | (opt ? optionKey : 0) | (ctrl ? controlKey : 0) }

    static let keyCodes: [String: Int] = {
        var m: [String: Int] = [
            "a": kVK_ANSI_A, "b": kVK_ANSI_B, "c": kVK_ANSI_C, "d": kVK_ANSI_D, "e": kVK_ANSI_E, "f": kVK_ANSI_F, "g": kVK_ANSI_G,
            "h": kVK_ANSI_H, "i": kVK_ANSI_I, "j": kVK_ANSI_J, "k": kVK_ANSI_K, "l": kVK_ANSI_L, "m": kVK_ANSI_M, "n": kVK_ANSI_N,
            "o": kVK_ANSI_O, "p": kVK_ANSI_P, "q": kVK_ANSI_Q, "r": kVK_ANSI_R, "s": kVK_ANSI_S, "t": kVK_ANSI_T, "u": kVK_ANSI_U,
            "v": kVK_ANSI_V, "w": kVK_ANSI_W, "x": kVK_ANSI_X, "y": kVK_ANSI_Y, "z": kVK_ANSI_Z,
            "0": kVK_ANSI_0, "1": kVK_ANSI_1, "2": kVK_ANSI_2, "3": kVK_ANSI_3, "4": kVK_ANSI_4,
            "5": kVK_ANSI_5, "6": kVK_ANSI_6, "7": kVK_ANSI_7, "8": kVK_ANSI_8, "9": kVK_ANSI_9,
            "space": kVK_Space, "-": kVK_ANSI_Minus, "=": kVK_ANSI_Equal, "[": kVK_ANSI_LeftBracket, "]": kVK_ANSI_RightBracket,
            ";": kVK_ANSI_Semicolon, "'": kVK_ANSI_Quote, ",": kVK_ANSI_Comma, ".": kVK_ANSI_Period, "/": kVK_ANSI_Slash,
            "\\": kVK_ANSI_Backslash, "`": kVK_ANSI_Grave,
        ]
        let f = [kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10, kVK_F11, kVK_F12]
        for (i, c) in f.enumerated() { m["f\(i + 1)"] = c }
        return m
    }()
}
