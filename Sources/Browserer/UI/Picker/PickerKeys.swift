import AppKit
import BrowsererCore

/// Reading key events the way every picker style does.
enum PickerKeys {
    static func hotkey(from event: NSEvent) -> Character? {
        if let chars = event.charactersIgnoringModifiers,
           chars.count == 1,
           let first = chars.first,
           let normalized = HotkeyAssigner.normalizedHotkey(first)
        {
            return normalized
        }

        // Handle Shift+digit (e.g. Shift+1 produces '!' on US keyboards).
        switch event.keyCode {
        case 18: return "1"
        case 19: return "2"
        case 20: return "3"
        case 21: return "4"
        case 23: return "5"
        case 22: return "6"
        case 26: return "7"
        case 28: return "8"
        case 25: return "9"
        default: return nil
        }
    }

    static func printableCharacters(from event: NSEvent) -> String? {
        guard let chars = event.characters, !chars.isEmpty else { return nil }
        let filtered = chars.unicodeScalars.filter { scalar in
            // Exclude ASCII control chars and Apple private-use function keys (0xF700-0xF8FF).
            scalar.value >= 0x20 && scalar.value != 0x7F && !(scalar.value >= 0xF700 && scalar.value <= 0xF8FF)
        }
        guard !filtered.isEmpty else { return nil }
        return String(String.UnicodeScalarView(filtered))
    }

    static func modifiers(in flags: NSEvent.ModifierFlags) -> Set<ModifierKey> {
        var keys: Set<ModifierKey> = []
        if flags.contains(.shift) { keys.insert(.shift) }
        if flags.contains(.control) { keys.insert(.control) }
        if flags.contains(.option) { keys.insert(.option) }
        if flags.contains(.command) { keys.insert(.command) }
        if flags.contains(.function) { keys.insert(.function) }
        return keys
    }
}
