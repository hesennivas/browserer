import Foundation

/// Browser engine family used to build direct executable launch arguments for flags that
/// `NSWorkspace.OpenConfiguration.arguments` ignores when the browser is already running
/// (private/incognito windows and per-profile launches).
public enum BrowserFamily: String, Hashable, Sendable, CaseIterable {
    case chromium
    case firefox
    case safari
    case other

    private static let chromiumBundleIDs: Set<String> = [
        "com.google.chrome",
        "com.google.chrome.beta",
        "com.google.chrome.canary",
        "com.google.chrome.dev",
        "com.brave.browser",
        "com.brave.browser.beta",
        "com.brave.browser.nightly",
        "com.microsoft.edgemac",
        "com.microsoft.edgemac.beta",
        "com.microsoft.edgemac.dev",
        "com.microsoft.edgemac.canary",
        "company.thebrowser.browser", // Arc
        "company.thebrowser.dia", // Dia
        "com.vivaldi.vivaldi",
        "com.vivaldi.vivaldi.snapshot",
        "org.chromium.chromium",
        "com.operasoftware.opera",
        "com.operasoftware.operagx",
        "com.operasoftware.operanext",
        "com.operasoftware.operadeveloper",
    ]

    private static let firefoxBundleIDs: Set<String> = [
        "org.mozilla.firefox",
        "org.mozilla.firefoxdeveloperedition",
        "org.mozilla.nightly",
        "app.zen-browser.zen",
        "io.github.zen-browser.zen",
        "org.mozilla.librewolf",
        "io.gitlab.librewolf-community.librewolf",
    ]

    private static let safariBundleIDs: Set<String> = [
        "com.apple.safari",
        "com.apple.safaritechnologypreview",
    ]

    public static func detect(bundleID: String) -> BrowserFamily {
        let key = IDNA.lowercaseASCII(bundleID)
        if chromiumBundleIDs.contains(key) { return .chromium }
        if firefoxBundleIDs.contains(key) { return .firefox }
        if safariBundleIDs.contains(key) { return .safari }
        return .other
    }

    public var supportsPrivateWindowFlag: Bool {
        self == .chromium || self == .firefox
    }

    public var supportsProfileFlag: Bool {
        self == .chromium || self == .firefox
    }

    /// Returns CLI arguments to pass directly to the browser's executable when private window
    /// or explicit profile selection is requested. Returns `nil` when standard `NSWorkspace`
    /// opening should be used.
    public func launchArguments(
        for url: URL,
        profileID: String? = nil,
        options: LaunchOptions = .default
    ) -> [String]? {
        let normalizedProfile = (profileID?.isEmpty ?? true) ? nil : profileID
        guard options.privateWindow || normalizedProfile != nil else {
            return nil
        }

        switch self {
        case .chromium:
            var args: [String] = []
            if let profile = normalizedProfile {
                args.append("--profile-directory=\(profile)")
            }
            if options.privateWindow {
                args.append("--incognito")
            }
            args.append(url.absoluteString)
            return args

        case .firefox:
            var args: [String] = []
            if let profile = normalizedProfile {
                args.append("-P")
                args.append(profile)
            }
            if options.privateWindow {
                args.append("-private-window")
                args.append(url.absoluteString)
            } else {
                args.append(url.absoluteString)
            }
            return args

        case .safari, .other:
            return nil
        }
    }
}
