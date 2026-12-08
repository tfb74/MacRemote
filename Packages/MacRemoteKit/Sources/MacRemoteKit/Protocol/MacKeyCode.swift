import Foundation

/// macOS virtual key codes (Carbon `kVK_*`) plus the translations the client needs.
/// Keys are positional: the Mac applies its own keyboard layout, so a German
/// hardware keyboard on the iPad produces German characters on a German Mac.
public enum MacKeyCode {
    public static let returnKey: UInt16 = 36
    public static let tab: UInt16 = 48
    public static let space: UInt16 = 49
    public static let delete: UInt16 = 51
    public static let escape: UInt16 = 53
    public static let command: UInt16 = 55
    public static let shift: UInt16 = 56
    public static let option: UInt16 = 58
    public static let control: UInt16 = 59
    public static let rightCommand: UInt16 = 54
    public static let rightControl: UInt16 = 62
    public static let forwardDelete: UInt16 = 117
    public static let home: UInt16 = 115
    public static let end: UInt16 = 119
    public static let pageUp: UInt16 = 116
    public static let pageDown: UInt16 = 121
    public static let leftArrow: UInt16 = 123
    public static let rightArrow: UInt16 = 124
    public static let downArrow: UInt16 = 125
    public static let upArrow: UInt16 = 126

    /// USB HID usage (as reported by `UIKey.keyCode`) to macOS virtual key code.
    public static func fromHIDUsage(_ usage: Int) -> UInt16? {
        hidTable[usage]
    }

    /// Key code for a character on a US layout, used when a soft-keyboard character
    /// has to be sent with modifiers (e.g. ⌘C), where Unicode text would not work.
    public static func forCharacter(_ character: Character) -> UInt16? {
        characterTable[Character(character.lowercased())]
    }

    private static let letters: [(Character, UInt16)] = [
        ("a", 0), ("b", 11), ("c", 8), ("d", 2), ("e", 14), ("f", 3), ("g", 5), ("h", 4),
        ("i", 34), ("j", 38), ("k", 40), ("l", 37), ("m", 46), ("n", 45), ("o", 31), ("p", 35),
        ("q", 12), ("r", 15), ("s", 1), ("t", 17), ("u", 32), ("v", 9), ("w", 13), ("x", 7),
        ("y", 16), ("z", 6),
    ]
    // HID order is 1...9, 0
    private static let digits: [(Character, UInt16)] = [
        ("1", 18), ("2", 19), ("3", 20), ("4", 21), ("5", 23),
        ("6", 22), ("7", 26), ("8", 28), ("9", 25), ("0", 29),
    ]

    private static let characterTable: [Character: UInt16] = {
        var table = Dictionary(uniqueKeysWithValues: letters + digits)
        table[" "] = space
        return table
    }()

    private static let hidTable: [Int: UInt16] = {
        var table: [Int: UInt16] = [:]
        for (index, entry) in letters.enumerated() { table[0x04 + index] = entry.1 }
        for (index, entry) in digits.enumerated() { table[0x1E + index] = entry.1 }
        let others: [Int: UInt16] = [
            0x28: returnKey, 0x29: escape, 0x2A: delete, 0x2B: tab, 0x2C: space,
            0x2D: 27, 0x2E: 24, 0x2F: 33, 0x30: 30, 0x31: 42, 0x32: 42, 0x33: 41,
            0x34: 39, 0x35: 50, 0x36: 43, 0x37: 47, 0x38: 44, 0x39: 57,
            // F1...F12
            0x3A: 122, 0x3B: 120, 0x3C: 99, 0x3D: 118, 0x3E: 96, 0x3F: 97,
            0x40: 98, 0x41: 100, 0x42: 101, 0x43: 109, 0x44: 103, 0x45: 111,
            0x4A: home, 0x4B: pageUp, 0x4C: forwardDelete, 0x4D: end, 0x4E: pageDown,
            0x4F: rightArrow, 0x50: leftArrow, 0x51: downArrow, 0x52: upArrow,
            0x64: 10, // ISO key left of Z (<> on German keyboards)
            0xE0: control, 0xE1: shift, 0xE2: option, 0xE3: command,
            0xE4: 62, 0xE5: 60, 0xE6: 61, 0xE7: 54,
        ]
        table.merge(others) { _, new in new }
        return table
    }()
}

/// Adapts keys from an Apple keyboard to the host (D32). The host applies keys 1:1
/// (Windows: command = Win, control = Ctrl), so Apple clients swap ⌘ and ⌃ for a Windows host:
/// ⌘C copies there as it does on a Mac, and ⌃ reaches the Win key.
public enum HostKeyMapping {
    public static func adapt(code: UInt16, modifiers: KeyModifiers, for platform: HostPlatform) -> (UInt16, KeyModifiers) {
        guard platform.usesControlForShortcuts else { return (code, modifiers) }
        let swappedCode: UInt16
        switch code {
        case MacKeyCode.command: swappedCode = MacKeyCode.control
        case MacKeyCode.rightCommand: swappedCode = MacKeyCode.rightControl
        case MacKeyCode.control: swappedCode = MacKeyCode.command
        case MacKeyCode.rightControl: swappedCode = MacKeyCode.rightCommand
        default: swappedCode = code
        }
        var swapped = modifiers.subtracting([.command, .control])
        if modifiers.contains(.command) { swapped.insert(.control) }
        if modifiers.contains(.control) { swapped.insert(.command) }
        return (swappedCode, swapped)
    }
}
