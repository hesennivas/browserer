import Foundation

// MARK: - Target identity

/// Stable identity of a launch target: an app bundle, optionally narrowed to one of its profiles.
///
/// The raw form is `bundleID` or `bundleID::profileID`, e.g. `com.google.Chrome::Profile 1`.
/// It is the key used in `config.toml` for hotkeys, rules and ordering.
public struct TargetID: Hashable, Sendable, RawRepresentable, Codable, Comparable,
    ExpressibleByStringLiteral, CustomStringConvertible
{
    public static let separator = "::"

    public let bundleID: String
    public let profileID: String?

    public init(bundleID: String, profileID: String? = nil) {
        self.bundleID = bundleID
        self.profileID = (profileID?.isEmpty ?? true) ? nil : profileID
    }

    public init?(rawValue: String) {
        let trimmed = rawValue.trimmingCharacters(in: .whitespaces)
        if let range = trimmed.range(of: Self.separator) {
            let bundle = String(trimmed[..<range.lowerBound])
            let profile = String(trimmed[range.upperBound...])
            guard !bundle.isEmpty else { return nil }
            self.init(bundleID: bundle, profileID: profile)
        } else {
            guard !trimmed.isEmpty else { return nil }
            self.init(bundleID: trimmed)
        }
    }

    public init(stringLiteral value: String) {
        self = TargetID(rawValue: value) ?? TargetID(bundleID: value)
    }

    public var rawValue: String {
        guard let profileID else { return bundleID }
        return bundleID + Self.separator + profileID
    }

    public var description: String { rawValue }

    public static func < (lhs: TargetID, rhs: TargetID) -> Bool { lhs.rawValue < rhs.rawValue }
}

// MARK: - Browsers and apps

/// A browser profile discovered on disk (Chromium `Local State`, Firefox `profiles.ini`).
public struct BrowserProfile: Hashable, Sendable, Codable {
    /// On-disk key passed back to the browser: Chromium directory name (`Profile 1`) or Firefox profile name.
    public let id: String
    /// User-visible name (`Work`, `Personal`).
    public let name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }
}

/// Something a link can be opened in: a browser, a browser profile, or a native app (Zoom, Figma, ...).
public struct BrowserTarget: Hashable, Identifiable, Sendable {
    public enum Kind: String, Hashable, Sendable, Codable {
        case browser
        case nativeApp
    }

    public let bundleID: String
    /// Display name of the app (`Google Chrome`).
    public let appName: String
    public let appURL: URL
    public let profile: BrowserProfile?
    public let kind: Kind

    public init(bundleID: String, appName: String, appURL: URL, profile: BrowserProfile? = nil, kind: Kind = .browser) {
        self.bundleID = bundleID
        self.appName = appName
        self.appURL = appURL
        self.profile = profile
        self.kind = kind
    }

    public var id: TargetID { TargetID(bundleID: bundleID, profileID: profile?.id) }

    /// Name shown in the picker: `Google Chrome` or `Google Chrome - Work`.
    public var displayName: String {
        guard let profile else { return appName }
        return "\(appName) - \(profile.name)"
    }
}

/// How the user asked for a target to be opened (modifier keys in the picker).
public struct LaunchOptions: Hashable, Sendable {
    /// Open without bringing the browser to the front.
    public var inBackground: Bool
    /// Open in a private/incognito window where the browser supports it.
    public var privateWindow: Bool

    public init(inBackground: Bool = false, privateWindow: Bool = false) {
        self.inBackground = inBackground
        self.privateWindow = privateWindow
    }

    public static let `default` = LaunchOptions()
}

// MARK: - Links

/// A link handed to Browserer by macOS.
public struct InterceptedLink: Hashable, Identifiable, Sendable {
    public let id: UUID
    /// The URL to open: cleaned of tracking parameters and, later, possibly unshortened.
    public var url: URL
    /// The URL exactly as received from the source app.
    public let originalURL: URL
    /// Bundle identifier of the app the link was clicked in, when it could be resolved.
    public let sourceBundleID: String?
    public let receivedAt: Date

    public init(id: UUID = UUID(), url: URL, originalURL: URL? = nil, sourceBundleID: String? = nil, receivedAt: Date = Date()) {
        self.id = id
        self.url = url
        self.originalURL = originalURL ?? url
        self.sourceBundleID = sourceBundleID
        self.receivedAt = receivedAt
    }
}

// MARK: - Configuration (mirrors ~/.config/browserer/config.toml)

/// One `[[rules]]` entry. Every condition that is set must match; unset conditions are ignored.
public struct RoutingRule: Hashable, Sendable, Codable {
    public var name: String
    /// Bundle identifier of the app the link came from.
    public var sourceApp: String?
    /// Exact host (`github.com`) or wildcard (`*.github.com`, which also matches `github.com`).
    public var host: String?
    public var pathPrefix: String?
    public var target: TargetID

    public init(name: String, sourceApp: String? = nil, host: String? = nil, pathPrefix: String? = nil, target: TargetID) {
        self.name = name
        self.sourceApp = sourceApp
        self.host = host
        self.pathPrefix = pathPrefix
        self.target = target
    }

    enum CodingKeys: String, CodingKey {
        case name
        case sourceApp = "source_app"
        case host
        case pathPrefix = "path_prefix"
        case target
    }
}

public enum PickerPosition: String, Hashable, Sendable, Codable, CaseIterable {
    case cursor
    case center
}

/// The `[general]` table.
public struct GeneralSettings: Hashable, Sendable, Codable {
    public var pickerPosition: PickerPosition = .cursor
    public var showMenuBarIcon = true
    public var stripTrackingParams = true
    public var unshortenLinks = true
    public var launchAtLogin = false

    public init() {}

    enum CodingKeys: String, CodingKey {
        case pickerPosition = "picker_position"
        case showMenuBarIcon = "show_menu_bar_icon"
        case stripTrackingParams = "strip_tracking_params"
        case unshortenLinks = "unshorten_links"
        case launchAtLogin = "launch_at_login"
    }

    /// Missing keys keep their defaults so a partial config file stays valid.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = GeneralSettings()
        pickerPosition = try c.decodeIfPresent(PickerPosition.self, forKey: .pickerPosition) ?? d.pickerPosition
        showMenuBarIcon = try c.decodeIfPresent(Bool.self, forKey: .showMenuBarIcon) ?? d.showMenuBarIcon
        stripTrackingParams = try c.decodeIfPresent(Bool.self, forKey: .stripTrackingParams) ?? d.stripTrackingParams
        unshortenLinks = try c.decodeIfPresent(Bool.self, forKey: .unshortenLinks) ?? d.unshortenLinks
        launchAtLogin = try c.decodeIfPresent(Bool.self, forKey: .launchAtLogin) ?? d.launchAtLogin
    }
}

/// The whole user configuration.
public struct AppConfig: Hashable, Sendable, Codable {
    public var general = GeneralSettings()
    /// Single-key picker hotkeys keyed by `TargetID.rawValue`.
    public var hotkeys: [String: String] = [:]
    public var rules: [RoutingRule] = []

    public init() {}

    enum CodingKeys: String, CodingKey {
        case general
        case hotkeys
        case rules
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        general = try c.decodeIfPresent(GeneralSettings.self, forKey: .general) ?? GeneralSettings()
        hotkeys = try c.decodeIfPresent([String: String].self, forKey: .hotkeys) ?? [:]
        rules = try c.decodeIfPresent([RoutingRule].self, forKey: .rules) ?? []
    }
}
