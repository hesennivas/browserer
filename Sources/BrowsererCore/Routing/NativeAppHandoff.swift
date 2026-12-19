import Foundation

/// Built-in native app hand-off preset (e.g. Zoom, Figma, Linear, Spotify, Slack).
public struct NativeAppHandoffPreset: Sendable {
    public let name: String
    public let bundleID: String
    public let rewrite: @Sendable (_ url: URL, _ normalizedHost: String) -> URL?

    public init(
        name: String,
        bundleID: String,
        rewrite: @escaping @Sendable (_ url: URL, _ normalizedHost: String) -> URL?
    ) {
        self.name = name
        self.bundleID = bundleID
        self.rewrite = rewrite
    }
}

/// Built-in native app hand-off table evaluated after user rules when `native_app_handoff` is on.
///
/// Google Meet is intentionally omitted: there is no official native macOS Google Meet app.
/// Browser-generated PWA shims use per-profile generated bundle identifiers (such as
/// `com.google.Chrome.app.<hash>`) that vary across installations and profiles and are not
/// a reliable fixed native target.
public enum NativeAppHandoff {
    public static let presets: [NativeAppHandoffPreset] = [
        NativeAppHandoffPreset(name: "Zoom", bundleID: "us.zoom.xos", rewrite: rewriteZoom),
        NativeAppHandoffPreset(name: "Figma", bundleID: "com.figma.Desktop", rewrite: rewriteFigma),
        NativeAppHandoffPreset(name: "Linear", bundleID: "com.linear", rewrite: rewriteLinear),
        NativeAppHandoffPreset(name: "Spotify", bundleID: "com.spotify.client", rewrite: rewriteSpotify),
        NativeAppHandoffPreset(name: "Slack", bundleID: "com.tinyspeck.slackmacgap", rewrite: rewriteSlack),
    ]

    /// Bundle identifiers of all built-in native hand-off targets so discovery can index them
    /// in `allTargets` when installed.
    public static let presetBundleIDs: Set<String> = Set(presets.map(\.bundleID))

    /// Evaluates the built-in presets against `url` (with its pre-normalized ASCII host) and
    /// returns a `RouteDecision` if a matching preset's app is present in `targets`.
    public static func match(
        url: URL,
        normalizedHost: String,
        targets: [BrowserTarget]
    ) -> RouteDecision? {
        for preset in presets {
            guard let rewritten = preset.rewrite(url, normalizedHost) else { continue }
            if let target = targets.first(where: { $0.bundleID == preset.bundleID && $0.profile == nil }) {
                return RouteDecision(target: target, url: rewritten, rule: nil)
            }
        }
        return nil
    }

    // MARK: - Presets

    /// `*.zoom.us/j/<id>?pwd=<pwd>` -> `zoommtg://<host>/join?action=join&confno=<id>&pwd=<pwd>`
    @Sendable
    private static func rewriteZoom(_ url: URL, _ host: String) -> URL? {
        guard host == "zoom.us" || host.hasSuffix(".zoom.us") else { return nil }
        let segments = pathSegments(of: url)
        guard segments.count >= 2, segments[0] == "j", !segments[1].isEmpty else { return nil }
        let confno = segments[1]

        var components = URLComponents()
        components.scheme = "zoommtg"
        components.host = host
        components.path = "/join"

        var queryItems: [URLQueryItem] = [
            URLQueryItem(name: "action", value: "join"),
            URLQueryItem(name: "confno", value: confno),
        ]
        if let incoming = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
           let pwd = incoming.first(where: { $0.name == "pwd" })?.value,
           !pwd.isEmpty
        {
            queryItems.append(URLQueryItem(name: "pwd", value: pwd))
        }
        components.queryItems = queryItems
        return components.url
    }

    /// `figma.com/file|design|board|proto/...` -> Figma app, same URL.
    @Sendable
    private static func rewriteFigma(_ url: URL, _ host: String) -> URL? {
        guard host == "figma.com" || host == "www.figma.com" else { return nil }
        let segments = pathSegments(of: url)
        guard segments.count >= 2 else { return nil }
        switch segments[0] {
        case "file", "design", "board", "proto":
            return url
        default:
            return nil
        }
    }

    /// `linear.app/...` -> `linear://linear.app/...`
    @Sendable
    private static func rewriteLinear(_ url: URL, _ host: String) -> URL? {
        guard host == "linear.app" else { return nil }
        let segments = pathSegments(of: url)
        guard !segments.isEmpty else { return nil }

        let raw = url.absoluteString
        guard let schemeEnd = raw.range(of: "://")?.lowerBound else { return nil }
        return URL(string: "linear" + raw[schemeEnd...])
    }

    /// `open.spotify.com/<type>/<id>` -> `spotify:<type>:<id>`
    @Sendable
    private static func rewriteSpotify(_ url: URL, _ host: String) -> URL? {
        guard host == "open.spotify.com" else { return nil }
        var segments = pathSegments(of: url)
        if let first = segments.first, first.hasPrefix("intl-") {
            segments.removeFirst()
        }
        guard segments.count >= 2 else { return nil }
        let kind = segments[0]
        let identifier = segments[1]
        guard !identifier.isEmpty else { return nil }

        switch kind {
        case "track", "album", "artist", "playlist", "episode", "show", "user", "concert":
            return URL(string: "spotify:\(kind):\(identifier)")
        default:
            return nil
        }
    }

    /// `app.slack.com/client/<team>/<channel>` -> `slack://channel?team=<team>&id=<channel>`
    @Sendable
    private static func rewriteSlack(_ url: URL, _ host: String) -> URL? {
        guard host == "app.slack.com" else { return nil }
        let segments = pathSegments(of: url)
        guard segments.count >= 3, segments[0] == "client" else { return nil }
        let team = segments[1]
        let channel = segments[2]
        guard !team.isEmpty, !channel.isEmpty else { return nil }

        var components = URLComponents()
        components.scheme = "slack"
        components.host = "channel"
        components.queryItems = [
            URLQueryItem(name: "team", value: team),
            URLQueryItem(name: "id", value: channel),
        ]
        return components.url
    }

    private static func pathSegments(of url: URL) -> [String] {
        url.path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
    }
}
