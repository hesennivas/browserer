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

    /// Shown when a private open is asked of a target that cannot do it.
    public static func privateUnavailable(for target: BrowserTarget) -> String {
        "\(shortName(ofApp: target)) can't open links privately"
    }

    /// What the held modifier keys will do with the chosen target; nil for a plain open.
    public static func modifierHint(options: LaunchOptions, always: Bool, host: String?) -> String? {
        if always, let host { return alwaysOpenHint(host: host) }
        switch (options.privateWindow, options.inBackground) {
        case (true, true): return "Open privately in the background"
        case (true, false): return "Open in a private window"
        case (false, true): return "Open in the background"
        case (false, false): return nil
        }
    }

    private static let vendorPrefixes = ["Google ", "Microsoft ", "Mozilla "]
    private static let genericSuffixes = [" Browser", " Web Browser"]

    /// The name on a donut zone, which only has room for a word: the profile's name, or the app's
    /// without its vendor (`Google Chrome` -> `Chrome`, `Brave Browser` -> `Brave`).
    public static func shortName(for target: BrowserTarget) -> String {
        if let profile = target.profile, !profile.name.isEmpty { return profile.name }
        return shortName(ofApp: target)
    }

    private static func shortName(ofApp target: BrowserTarget) -> String {
        var name = target.appName
        for prefix in vendorPrefixes where name.hasPrefix(prefix) && name.count > prefix.count {
            name.removeFirst(prefix.count)
        }
        for suffix in genericSuffixes.reversed() where name.hasSuffix(suffix) && name.count > suffix.count {
            name.removeLast(suffix.count)
        }
        return name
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
