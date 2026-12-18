import Foundation

/// Auto-assigns one unique single-character hotkey per target, respecting explicit overrides.
///
/// Order of fallback for each target without an override:
/// 1. First free ASCII letter from the target's name (`appName`, then `displayName`).
/// 2. First free remaining ASCII letter `a`...`z`.
/// 3. First free digit `1`...`9`.
public enum HotkeyAssigner {
    private static let alphabet: [Character] = Array("abcdefghijklmnopqrstuvwxyz")
    private static let digits: [Character] = Array("123456789")

    public static func assign(
        for targets: [BrowserTarget],
        overrides: [TargetID: Character] = [:]
    ) -> [TargetID: Character] {
        var result: [TargetID: Character] = [:]
        result.reserveCapacity(targets.count)
        var usedKeys = Set<Character>()
        usedKeys.reserveCapacity(targets.count)

        // First pass: apply valid overrides in target order so earlier auto-assignments
        // cannot steal a user-configured key.
        for target in targets {
            guard let rawKey = overrides[target.id],
                  let key = normalizedHotkey(rawKey),
                  !usedKeys.contains(key)
            else { continue }
            result[target.id] = key
            usedKeys.insert(key)
        }

        // Second pass: auto-assign remaining targets.
        for target in targets where result[target.id] == nil {
            if let key = pickFreeKey(for: target, used: usedKeys) {
                result[target.id] = key
                usedKeys.insert(key)
            }
        }

        return result
    }

    public static func normalizedHotkey(_ char: Character) -> Character? {
        guard let scalar = char.unicodeScalars.first, char.unicodeScalars.count == 1 else {
            return nil
        }
        let v = scalar.value
        if v >= 0x41 && v <= 0x5A { // A-Z
            return Character(UnicodeScalar(v + 32)!)
        }
        if (v >= 0x61 && v <= 0x7A) || (v >= 0x31 && v <= 0x39) { // a-z, 1-9
            return char
        }
        return nil
    }

    private static func pickFreeKey(for target: BrowserTarget, used: Set<Character>) -> Character? {
        for char in target.displayName {
            if let key = normalizedASCIILetter(char), !used.contains(key) {
                return key
            }
        }
        for key in alphabet where !used.contains(key) {
            return key
        }
        for key in digits where !used.contains(key) {
            return key
        }
        return nil
    }

    private static func normalizedASCIILetter(_ char: Character) -> Character? {
        guard let scalar = char.unicodeScalars.first, char.unicodeScalars.count == 1 else {
            return nil
        }
        let v = scalar.value
        if v >= 0x41 && v <= 0x5A {
            return Character(UnicodeScalar(v + 32)!)
        }
        if v >= 0x61 && v <= 0x7A {
            return char
        }
        return nil
    }
}
