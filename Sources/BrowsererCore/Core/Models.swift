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

    /// Whether a link can be opened in a private window here. The pickers refuse a private open
    /// anywhere else: a normal window would keep in the history what was meant to be private.
    public var canOpenPrivately: Bool { BrowserFamily.detect(bundleID: bundleID).supportsPrivateWindowFlag }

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
    /// Open in a private/incognito window. Only for targets that can (`canOpenPrivately`).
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
    /// Modifier keys held when the link arrived (used for the force-picker override).
    public let heldModifiers: Set<ModifierKey>

    public init(
        id: UUID = UUID(),
        url: URL,
        originalURL: URL? = nil,
        sourceBundleID: String? = nil,
        receivedAt: Date = Date(),
        heldModifiers: Set<ModifierKey> = []
    ) {
        self.id = id
        self.url = url
        self.originalURL = originalURL ?? url
        self.sourceBundleID = sourceBundleID
        self.receivedAt = receivedAt
        self.heldModifiers = heldModifiers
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

/// How the picker looks and how a target is chosen in it.
public enum LinkPickerStyle: String, Hashable, Sendable, Codable, CaseIterable {
    /// A list of targets: click one, or press its key.
    case list
    /// A ring of targets around the pointer: move toward one to open the link there, without a click.
    case donut
}

/// A modifier key, as named in `config.toml`.
public enum ModifierKey: String, Hashable, Sendable, Codable, CaseIterable {
    case shift
    case control
    case option
    case command
    case function = "fn"
}

/// The `[general]` table.
public struct GeneralSettings: Hashable, Sendable, Codable {
    public var pickerStyle: LinkPickerStyle = .list
    /// Where the list appears. The donut is always around the pointer.
    public var pickerPosition: PickerPosition = .cursor
    public var showMenuBarIcon = true
    public var stripTrackingParams = true
    public var unshortenLinks = true
    public var launchAtLogin = false
    /// Holding this key while clicking a link skips the rules and always shows the picker.
    /// `nil` (`"none"` in the file) disables the override.
    public var forcePickerModifier: ModifierKey? = .option
    /// Built-in hand-off of meeting/design/music links to their native apps (Zoom, Figma, ...),
    /// applied after the user's own rules when the app is installed.
    public var nativeAppHandoff = true

    public init() {}

    enum CodingKeys: String, CodingKey {
        case pickerStyle = "picker_style"
        case pickerPosition = "picker_position"
        case showMenuBarIcon = "show_menu_bar_icon"
        case stripTrackingParams = "strip_tracking_params"
        case unshortenLinks = "unshorten_links"
        case launchAtLogin = "launch_at_login"
        case forcePickerModifier = "force_picker_modifier"
        case nativeAppHandoff = "native_app_handoff"
    }

    /// Missing keys keep their defaults so a partial config file stays valid.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = GeneralSettings()
        pickerStyle = try c.decodeIfPresent(LinkPickerStyle.self, forKey: .pickerStyle) ?? d.pickerStyle
        pickerPosition = try c.decodeIfPresent(PickerPosition.self, forKey: .pickerPosition) ?? d.pickerPosition
        showMenuBarIcon = try c.decodeIfPresent(Bool.self, forKey: .showMenuBarIcon) ?? d.showMenuBarIcon
        stripTrackingParams = try c.decodeIfPresent(Bool.self, forKey: .stripTrackingParams) ?? d.stripTrackingParams
        unshortenLinks = try c.decodeIfPresent(Bool.self, forKey: .unshortenLinks) ?? d.unshortenLinks
        launchAtLogin = try c.decodeIfPresent(Bool.self, forKey: .launchAtLogin) ?? d.launchAtLogin
        if let raw = try c.decodeIfPresent(String.self, forKey: .forcePickerModifier) {
            if raw == "none" {
                forcePickerModifier = nil
            } else if let key = ModifierKey(rawValue: raw) {
                forcePickerModifier = key
            } else {
                throw DecodingError.dataCorruptedError(
                    forKey: .forcePickerModifier, in: c,
                    debugDescription: "expected one of none, \(ModifierKey.allCases.map(\.rawValue).joined(separator: ", "))"
                )
            }
        } else {
            forcePickerModifier = d.forcePickerModifier
        }
        nativeAppHandoff = try c.decodeIfPresent(Bool.self, forKey: .nativeAppHandoff) ?? d.nativeAppHandoff
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(pickerStyle, forKey: .pickerStyle)
        try c.encode(pickerPosition, forKey: .pickerPosition)
        try c.encode(showMenuBarIcon, forKey: .showMenuBarIcon)
        try c.encode(stripTrackingParams, forKey: .stripTrackingParams)
        try c.encode(unshortenLinks, forKey: .unshortenLinks)
        try c.encode(launchAtLogin, forKey: .launchAtLogin)
        try c.encode(forcePickerModifier?.rawValue ?? "none", forKey: .forcePickerModifier)
        try c.encode(nativeAppHandoff, forKey: .nativeAppHandoff)
    }
}

/// The `[updates]` table: how browserer looks for and installs new versions.
public struct UpdateSettings: Hashable, Sendable, Codable {
    /// Checks the update feed in the background, once a day.
    public var checkAutomatically = true
    /// Downloads updates in the background and installs them once browserer is idle (or on quit).
    /// Has no effect while `checkAutomatically` is off.
    public var installAutomatically = false

    public init(checkAutomatically: Bool = true, installAutomatically: Bool = false) {
        self.checkAutomatically = checkAutomatically
        self.installAutomatically = installAutomatically
    }

    /// Whether updates are downloaded and installed without asking: both settings are on.
    public var installsAutomatically: Bool { checkAutomatically && installAutomatically }

    enum CodingKeys: String, CodingKey {
        case checkAutomatically = "check_automatically"
        case installAutomatically = "install_automatically"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = UpdateSettings()
        checkAutomatically = try c.decodeIfPresent(Bool.self, forKey: .checkAutomatically) ?? d.checkAutomatically
        installAutomatically = try c.decodeIfPresent(Bool.self, forKey: .installAutomatically) ?? d.installAutomatically
    }
}

/// The `[targets]` table: which targets the picker lists, and in what order.
public struct TargetSettings: Hashable, Sendable, Codable {
    /// Targets in picker order. Targets not listed follow, in default order.
    public var order: [TargetID] = []
    /// Targets left out while the picker shows every browser (rules may still route to them).
    public var hidden: [TargetID] = []
    /// The list shows only `selected` instead of everything that is not `hidden`. The donut
    /// always does, whatever this says: see `AppConfig.pickerTargets`.
    public var onlySelected = false
    /// The targets the user chose for the picker. Empty until the first choice, when
    /// `TargetOrdering` picks a few to start with. Shown in `order`, not in the order listed here.
    public var selected: [TargetID] = []
    /// Extra folders scanned for apps, besides the apps LaunchServices knows. `~` is expanded.
    public var appFolders: [String] = []
    /// Lists each profile of Chromium- and Firefox-family browsers as its own target. Off by
    /// default: discovery reads other browsers' data, which macOS blocks until the user allows it.
    /// Rules that name a profile open it either way.
    public var browserProfiles = false

    public init() {}

    enum CodingKeys: String, CodingKey {
        case order
        case hidden
        case onlySelected = "only_selected"
        case selected
        case appFolders = "app_folders"
        case browserProfiles = "browser_profiles"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        order = try c.decodeIfPresent([TargetID].self, forKey: .order) ?? []
        hidden = try c.decodeIfPresent([TargetID].self, forKey: .hidden) ?? []
        onlySelected = try c.decodeIfPresent(Bool.self, forKey: .onlySelected) ?? false
        selected = try c.decodeIfPresent([TargetID].self, forKey: .selected) ?? []
        appFolders = try c.decodeIfPresent([String].self, forKey: .appFolders) ?? []
        browserProfiles = try c.decodeIfPresent(Bool.self, forKey: .browserProfiles) ?? false
    }
}

/// The whole user configuration.
public struct AppConfig: Hashable, Sendable, Codable {
    public var general = GeneralSettings()
    public var updates = UpdateSettings()
    /// Single-key picker hotkeys keyed by `TargetID.rawValue`.
    public var hotkeys: [String: String] = [:]
    public var targets = TargetSettings()
    public var rules: [RoutingRule] = []

    public init() {}

    enum CodingKeys: String, CodingKey {
        case general
        case updates
        case hotkeys
        case targets
        case rules
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        general = try c.decodeIfPresent(GeneralSettings.self, forKey: .general) ?? GeneralSettings()
        updates = try c.decodeIfPresent(UpdateSettings.self, forKey: .updates) ?? UpdateSettings()
        hotkeys = try c.decodeIfPresent([String: String].self, forKey: .hotkeys) ?? [:]
        targets = try c.decodeIfPresent(TargetSettings.self, forKey: .targets) ?? TargetSettings()
        rules = try c.decodeIfPresent([RoutingRule].self, forKey: .rules) ?? []
    }

    /// `targets` as the picker in use applies it: the donut only ever has the selected targets.
    public var pickerTargets: TargetSettings {
        var settings = targets
        if general.pickerStyle == .donut { settings.onlySelected = true }
        return settings
    }

    /// `hotkeys` as typed values; entries with an invalid id or not exactly one character are skipped.
    public var hotkeyMap: [TargetID: Character] {
        var map: [TargetID: Character] = [:]
        for (raw, key) in hotkeys {
            guard let id = TargetID(rawValue: raw), key.count == 1, let char = key.first else { continue }
            map[id] = char
        }
        return map
    }
}
