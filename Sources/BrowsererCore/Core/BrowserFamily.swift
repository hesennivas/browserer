import Foundation

/// How a browser accepts private-window and profile requests on its command line.
///
/// `BrowserLauncher` passes `launchArguments` through LaunchServices. When the browser is already
/// running it starts a second instance with those arguments, which relies on the browser forwarding
/// them to the running instance and exiting. Only browsers known to do that belong to `.chromium`
/// or `.firefox`; everything else is `.other` and opens normally, ignoring the flags.
///
/// Safari has neither command-line flags nor scripting for private windows.
///
/// Deliberately `.other` although Chromium based:
/// - Arc and Dia: custom shells with no documented support for `--incognito` or
///   `--profile-directory`, so a forwarded launch could drop the link.
/// - Opera: its private-window switch is documented only informally (`--private`), not verified.
/// - Ardia: honors `--incognito` on a fresh launch, but a second instance exits without
///   forwarding its arguments, so the link would be lost whenever Ardia is already running.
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
        "net.imput.helium",
        "com.vivaldi.vivaldi",
        "com.vivaldi.vivaldi.snapshot",
        "org.chromium.chromium",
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

    /// Web browsers that are `.other` here because their command line is unknown or unreliable.
    private static let otherBrowserBundleIDs: Set<String> = [
        "ai.perplexity.comet",
        "com.ardia.browser",
        "com.duckduckgo.macos.browser",
        "com.kagi.kagimacos",
        "com.openai.atlas",
        "com.operasoftware.opera",
        "com.operasoftware.operagx",
        "company.thebrowser.browser",
        "company.thebrowser.dia",
        "net.waterfox.waterfox",
        "org.torproject.torbrowser",
    ]

    /// Whether the app is known to be a web browser. Terminals, chat apps and other tools also
    /// register for http links; they are offered like any browser, but never picked for the user.
    public static func isKnownBrowser(bundleID: String) -> Bool {
        detect(bundleID: bundleID) != .other || otherBrowserBundleIDs.contains(IDNA.lowercaseASCII(bundleID))
    }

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

    /// Returns the command-line arguments for a private window or explicit profile, ending with the
    /// URL. Returns `nil` when neither is requested or the family has no such flags, in which case
    /// the URL is opened normally.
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
                // Edge has its own name for it. Chromium ignores switches it does not know.
                args += ["--incognito", "--inprivate"]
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
