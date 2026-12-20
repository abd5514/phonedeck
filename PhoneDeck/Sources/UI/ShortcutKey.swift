import AppKit

extension NSEvent {
    /// The letter/digit of the key pressed, as on a US keyboard ("a" for the A key),
    /// whatever keyboard layout is active. With an Arabic (or other non-Latin) layout,
    /// `charactersIgnoringModifiers` gives "ش" for ⌘A; shortcuts must use the key's
    /// position instead, as the Mac menu bar does. Other keys: their own character.
    var shortcutKey: String {
        if let latin = Self.usLayout[keyCode] { return latin }
        return charactersIgnoringModifiers?.lowercased() ?? ""
    }

    /// kVK_ANSI_* key codes → US-layout characters.
    private static let usLayout: [UInt16: String] = [
        0: "a", 11: "b", 8: "c", 2: "d", 14: "e", 3: "f", 5: "g", 4: "h", 34: "i", 38: "j",
        40: "k", 37: "l", 46: "m", 45: "n", 31: "o", 35: "p", 12: "q", 15: "r", 1: "s", 17: "t",
        32: "u", 9: "v", 13: "w", 7: "x", 16: "y", 6: "z",
        29: "0", 18: "1", 19: "2", 20: "3", 21: "4", 23: "5", 22: "6", 26: "7", 28: "8", 25: "9",
        43: ",", 47: ".", 50: "`", 44: "/", 41: ";", 39: "'", 33: "[", 30: "]", 42: "\\",
        27: "-", 24: "=",
    ]
}
