import Foundation

/// How a version is shown to people: `0.0.1-20261220093015`, the base version and the UTC build
/// timestamp. The About panels, Settings and update alerts all use this form.
public enum AppVersion {
    public static func display(shortVersion: String?, build: String?) -> String? {
        let short = shortVersion?.trimmingCharacters(in: .whitespaces) ?? ""
        let build = build?.trimmingCharacters(in: .whitespaces) ?? ""
        switch (short.isEmpty, build.isEmpty) {
        case (false, false): return "\(short)-\(build)"
        case (false, true): return short
        case (true, false): return build
        case (true, true): return nil
        }
    }

    /// The display version of a bundle's Info.plist.
    public static func display(infoDictionary info: [String: Any]?) -> String? {
        display(
            shortVersion: info?["CFBundleShortVersionString"] as? String,
            build: info?["CFBundleVersion"] as? String
        )
    }
}

/// What the menu bar shows about an update found in the background.
public enum UpdateStatus: Hashable, Sendable {
    case none
    /// A scheduled check found `version`. It waits for the user: a menu item and a dot on the icon.
    case available(version: String)
    /// `version` was downloaded automatically. It installs once browserer is idle, or when it quits.
    case readyToInstall(version: String)

    /// Whether the menu bar icon carries the update dot. A downloaded update installs by itself,
    /// so it does not ask for attention.
    public var needsAttention: Bool {
        if case .available = self { return true }
        return false
    }

    public var version: String? {
        switch self {
        case .none: nil
        case let .available(version), let .readyToInstall(version): version
        }
    }
}

/// What browserer is doing right now, as far as updates care.
public struct AppActivity: Hashable, Sendable {
    /// A link is in the picker, being routed, or waiting behind another.
    public var isHandlingLink: Bool
    public var isMenuOpen: Bool
    public var isSettingsOpen: Bool

    public init(isHandlingLink: Bool = false, isMenuOpen: Bool = false, isSettingsOpen: Bool = false) {
        self.isHandlingLink = isHandlingLink
        self.isMenuOpen = isMenuOpen
        self.isSettingsOpen = isSettingsOpen
    }

    /// Whether the user is working with browserer: no update window and no silent install then.
    public var isInUse: Bool { isHandlingLink || isMenuOpen || isSettingsOpen }
}

/// Whether browserer may install a downloaded update by itself right now, quitting and relaunching
/// without asking. It only does so while nobody is using it, and after a while without keyboard or
/// pointer input, so that a link clicked during the second it takes to relaunch is unlikely.
public struct UpdateInstallReadiness: Hashable, Sendable {
    /// No input for this long before a silent install.
    public static let requiredIdleTime: TimeInterval = 120

    public var activity: AppActivity
    /// Seconds since the last keyboard, pointer or other input event in the login session.
    public var secondsSinceUserInput: TimeInterval

    public init(activity: AppActivity, secondsSinceUserInput: TimeInterval) {
        self.activity = activity
        self.secondsSinceUserInput = secondsSinceUserInput
    }

    public var canInstallNow: Bool {
        !activity.isInUse && secondsSinceUserInput >= Self.requiredIdleTime
    }
}

/// What the app and the Settings helper share about updates.
public enum UpdateSupport {
    /// The menu bar app, which owns the updater.
    public static let appBundleIdentifier = "com.hesennivas.browserer"

    /// Posted by Settings (a distributed notification) to ask the running app to check for updates
    /// now and show the result. It carries nothing; anyone may post it, and all it does is start a
    /// check the user could start from the menu.
    public static let checkRequestNotification = Notification.Name("com.hesennivas.browserer.checkForUpdates")

    /// Whether an app's Info.plist sets up updates: an https feed (http only on this Mac, for
    /// rehearsing a release) and a public EdDSA key. Builds without both have no updater.
    public static func isConfigured(infoDictionary info: [String: Any]?) -> Bool {
        guard let feed = (info?["SUFeedURL"] as? String).flatMap(URL.init(string:)),
              let key = info?["SUPublicEDKey"] as? String,
              !key.trimmingCharacters(in: .whitespaces).isEmpty
        else { return false }
        switch feed.scheme?.lowercased() {
        case "https": return feed.host() != nil
        case "http": return ["localhost", "127.0.0.1"].contains(feed.host() ?? "")
        default: return false
        }
    }
}
