import Foundation

/// Text the picker shows besides the URL bar and target names. Kept here so it is unit tested.
public enum PickerText {
    /// The host an "Always open here" rule would be created for, or nil when the link has none
    /// (a `file://` URL, say), in which case Cmd+Enter opens normally.
    public static func alwaysOpenHost(for url: URL) -> String? {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host(percentEncoded: false)?.lowercased(), !host.isEmpty
        else { return nil }
        return host.hasSuffix(".") ? String(host.dropLast()) : host
    }

    /// Footer hint for Cmd+Enter.
    public static func alwaysOpenHint(host: String) -> String {
        "Always open \(host) here"
    }

    /// Spoken description of the pending-links badge.
    public static func pendingAccessibilityLabel(_ count: Int) -> String {
        count == 1 ? "1 more link waiting" : "\(count) more links waiting"
    }

    /// Spoken description of a picker row.
    public static func rowAccessibilityLabel(for target: BrowserTarget, hotkey: Character?) -> String {
        var label = target.appName
        if let profile = target.profile {
            label += ", profile \(profile.name)"
        }
        if let hotkey {
            label += ", hotkey \(String(hotkey).uppercased())"
        }
        return label
    }
}

/// The fallback badge drawn over the app icon of a profile target that has no avatar picture.
public enum ProfileBadge {
    /// First letter or digit of the profile name, uppercased; `?` when there is none.
    public static func initial(for name: String) -> String {
        for char in name where char.isLetter || char.isNumber {
            return String(char).uppercased()
        }
        return "?"
    }

    /// A stable index into a palette of `count` colors for `profileID` (FNV-1a, so it does not
    /// change between launches the way `hashValue` does).
    public static func colorIndex(for profileID: String, count: Int) -> Int {
        guard count > 0 else { return 0 }
        var hash: UInt64 = 0xCBF2_9CE4_8422_2325
        for byte in profileID.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01B3
        }
        return Int(hash % UInt64(count))
    }
}
