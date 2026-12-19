import Foundation
import Testing
@testable import BrowsererCore

@Suite("RuleEngine")
struct RuleEngineTests {
    private let engine = RuleEngine()

    private let safari = BrowserTarget(
        bundleID: "com.apple.Safari",
        appName: "Safari",
        appURL: URL(fileURLWithPath: "/Applications/Safari.app")
    )
    private let chromeWork = BrowserTarget(
        bundleID: "com.google.Chrome",
        appName: "Google Chrome",
        appURL: URL(fileURLWithPath: "/Applications/Google Chrome.app"),
        profile: BrowserProfile(id: "Profile 1", name: "Work")
    )
    private let chromePersonal = BrowserTarget(
        bundleID: "com.google.Chrome",
        appName: "Google Chrome",
        appURL: URL(fileURLWithPath: "/Applications/Google Chrome.app"),
        profile: BrowserProfile(id: "Default", name: "Personal")
    )
    private let firefox = BrowserTarget(
        bundleID: "org.mozilla.firefox",
        appName: "Firefox",
        appURL: URL(fileURLWithPath: "/Applications/Firefox.app")
    )
    private let zoom = BrowserTarget(
        bundleID: "us.zoom.xos",
        appName: "zoom.us",
        appURL: URL(fileURLWithPath: "/Applications/zoom.us.app"),
        kind: .nativeApp
    )
    private let figma = BrowserTarget(
        bundleID: "com.figma.Desktop",
        appName: "Figma",
        appURL: URL(fileURLWithPath: "/Applications/Figma.app"),
        kind: .nativeApp
    )
    private let linear = BrowserTarget(
        bundleID: "com.linear",
        appName: "Linear",
        appURL: URL(fileURLWithPath: "/Applications/Linear.app"),
        kind: .nativeApp
    )
    private let spotify = BrowserTarget(
        bundleID: "com.spotify.client",
        appName: "Spotify",
        appURL: URL(fileURLWithPath: "/Applications/Spotify.app"),
        kind: .nativeApp
    )
    private let slack = BrowserTarget(
        bundleID: "com.tinyspeck.slackmacgap",
        appName: "Slack",
        appURL: URL(fileURLWithPath: "/Applications/Slack.app"),
        kind: .nativeApp
    )

    private var allTargets: [BrowserTarget] {
        [safari, chromeWork, chromePersonal, firefox, zoom, figma, linear, spotify, slack]
    }

    private func makeLink(
        _ urlString: String,
        source: String? = nil,
        modifiers: Set<ModifierKey> = []
    ) -> InterceptedLink {
        InterceptedLink(
            url: URL(string: urlString)!,
            sourceBundleID: source,
            heldModifiers: modifiers
        )
    }

    @Test func enforcesPrecedenceAcrossAllFiveTiers() {
        var config = AppConfig()
        config.general.nativeAppHandoff = false
        config.rules = [
            // Tier 5: source app catch-all
            RoutingRule(name: "t5", sourceApp: "com.tinyspeck.slackmacgap", target: safari.id),
            // Tier 4: wildcard domain
            RoutingRule(name: "t4", host: "*.github.com", target: firefox.id),
            // Tier 3: exact host
            RoutingRule(name: "t3", host: "gist.github.com", target: chromePersonal.id),
            // Tier 2: source app + wildcard host
            RoutingRule(name: "t2", sourceApp: "com.tinyspeck.slackmacgap", host: "*.github.com", target: chromeWork.id),
            // Tier 1: source app + exact host
            RoutingRule(name: "t1", sourceApp: "com.tinyspeck.slackmacgap", host: "gist.github.com", target: zoom.id),
        ]

        // All five match -> Tier 1 wins
        let d1 = engine.route(
            makeLink("https://gist.github.com/abc", source: "com.tinyspeck.slackmacgap"),
            config: config,
            targets: allTargets
        )
        #expect(d1?.rule?.name == "t1")

        // Tier 2 vs Tier 3 vs Tier 4 vs Tier 5 -> Tier 2 wins
        let d2 = engine.route(
            makeLink("https://docs.github.com/en", source: "com.tinyspeck.slackmacgap"),
            config: config,
            targets: allTargets
        )
        #expect(d2?.rule?.name == "t2")

        // Tier 3 vs Tier 4 -> Tier 3 wins
        let d3 = engine.route(
            makeLink("https://gist.github.com/abc", source: "com.apple.mail"),
            config: config,
            targets: allTargets
        )
        #expect(d3?.rule?.name == "t3")

        // Tier 4 alone (including apex match) -> Tier 4 wins
        let d4Apex = engine.route(
            makeLink("https://github.com/org/repo"),
            config: config,
            targets: allTargets
        )
        #expect(d4Apex?.rule?.name == "t4")

        // Tier 5 catch-all -> Tier 5 wins
        let d5 = engine.route(
            makeLink("https://example.org/news", source: "com.tinyspeck.slackmacgap"),
            config: config,
            targets: allTargets
        )
        #expect(d5?.rule?.name == "t5")
    }

    @Test func breaksTiesByPathLengthThenHostLabelsThenFileOrder() {
        var config = AppConfig()
        config.general.nativeAppHandoff = false
        config.rules = [
            RoutingRule(name: "short-path", host: "*.company.com", pathPrefix: "/a", target: safari.id),
            RoutingRule(name: "long-path", host: "*.company.com", pathPrefix: "/a/b/c", target: chromeWork.id),
            RoutingRule(name: "two-labels", host: "*.company.com", target: safari.id),
            RoutingRule(name: "three-labels", host: "*.eng.company.com", target: firefox.id),
            RoutingRule(name: "first-in-file", host: "exact.example.com", target: chromePersonal.id),
            RoutingRule(name: "second-in-file", host: "exact.example.com", target: safari.id),
        ]

        // Longer path wins
        let p = engine.route(makeLink("https://x.company.com/a/b/c/d"), config: config, targets: allTargets)
        #expect(p?.rule?.name == "long-path")

        // More host labels wins when path lengths tie
        let l = engine.route(makeLink("https://ci.eng.company.com/build"), config: config, targets: allTargets)
        #expect(l?.rule?.name == "three-labels")

        // File order breaks remaining ties
        let f = engine.route(makeLink("https://exact.example.com/"), config: config, targets: allTargets)
        #expect(f?.rule?.name == "first-in-file")
    }

    @Test func normalizesHostCaseIDNTrailingDotAndIgnoresPort() {
        var config = AppConfig()
        config.general.nativeAppHandoff = false
        config.rules = [
            RoutingRule(name: "idn", host: "MÜNCHEN.de.", target: safari.id),
            RoutingRule(name: "wild", host: "*.Company.COM", target: chromeWork.id),
        ]

        let idnMatch = engine.route(makeLink("https://xn--mnchen-3ya.de.:8443/info"), config: config, targets: allTargets)
        #expect(idnMatch?.target == safari)

        let wildMatch = engine.route(makeLink("https://PORTAL.company.com.:3000/app"), config: config, targets: allTargets)
        #expect(wildMatch?.target == chromeWork)

        // Suffix boundary must be a label dot, not substring
        let nonMatch = engine.route(makeLink("https://notcompany.com/"), config: config, targets: allTargets)
        #expect(nonMatch == nil)
    }

    @Test func skipsEmptyRulesAndMissingTargetsAndFallsThrough() {
        var config = AppConfig()
        config.general.nativeAppHandoff = false
        config.rules = [
            RoutingRule(name: "empty", target: safari.id),
            RoutingRule(name: "missing-target", host: "github.com", target: "com.nonexistent.Browser"),
            RoutingRule(name: "fallback", host: "*.github.com", target: firefox.id),
        ]

        let decision = engine.route(makeLink("https://github.com/org"), config: config, targets: allTargets)
        #expect(decision?.target == firefox)
        #expect(decision?.rule?.name == "fallback")
    }

    @Test func forcePickerModifierBypassesUserRulesAndNativeHandoff() {
        var config = AppConfig()
        config.general.forcePickerModifier = .option
        config.general.nativeAppHandoff = true
        config.rules = [
            RoutingRule(name: "all-gh", host: "*.github.com", target: chromeWork.id),
        ]

        let forcedUser = engine.route(
            makeLink("https://github.com/foo", modifiers: [.option]),
            config: config,
            targets: allTargets
        )
        #expect(forcedUser == nil)

        let forcedNative = engine.route(
            makeLink("https://us02web.zoom.us/j/12345", modifiers: [.option]),
            config: config,
            targets: allTargets
        )
        #expect(forcedNative == nil)

        // Different modifier does not suppress routing
        let otherMod = engine.route(
            makeLink("https://github.com/foo", modifiers: [.shift]),
            config: config,
            targets: allTargets
        )
        #expect(otherMod?.target == chromeWork)

        // Setting forcePickerModifier to nil disables the override
        config.general.forcePickerModifier = nil
        let disabled = engine.route(
            makeLink("https://github.com/foo", modifiers: [.option]),
            config: config,
            targets: allTargets
        )
        #expect(disabled?.target == chromeWork)
    }

    @Test func nativeAppHandoffPresets() {
        var config = AppConfig()
        config.general.nativeAppHandoff = true

        // Zoom with password
        let zoomPwd = engine.route(
            makeLink("https://us02web.zoom.us/j/987654321?pwd=secret"),
            config: config,
            targets: allTargets
        )
        #expect(zoomPwd?.target == zoom)
        #expect(zoomPwd?.rule == nil)
        #expect(zoomPwd?.url.absoluteString == "zoommtg://us02web.zoom.us/join?action=join&confno=987654321&pwd=secret")

        // Zoom without password
        let zoomNoPwd = engine.route(
            makeLink("https://zoom.us/j/111222333"),
            config: config,
            targets: allTargets
        )
        #expect(zoomNoPwd?.url.absoluteString == "zoommtg://zoom.us/join?action=join&confno=111222333")

        // Figma (file, design, board, proto keep same URL; unrelated path does not match)
        for kind in ["file", "design", "board", "proto"] {
            let url = "https://www.figma.com/\(kind)/abc123/My-Doc"
            let d = engine.route(makeLink(url), config: config, targets: allTargets)
            #expect(d?.target == figma)
            #expect(d?.url.absoluteString == url)
        }
        #expect(engine.route(makeLink("https://figma.com/pricing"), config: config, targets: allTargets) == nil)

        // Linear
        let lin = engine.route(
            makeLink("https://linear.app/acme/issue/ENG-42/fix-bug?foo=1#top"),
            config: config,
            targets: allTargets
        )
        #expect(lin?.target == linear)
        #expect(lin?.url.absoluteString == "linear://linear.app/acme/issue/ENG-42/fix-bug?foo=1#top")
        #expect(engine.route(makeLink("https://linear.app/"), config: config, targets: allTargets) == nil)

        // Spotify (plain and localized path)
        let spot = engine.route(
            makeLink("https://open.spotify.com/track/4cOdK2wGLETKBW3PvgPWqT"),
            config: config,
            targets: allTargets
        )
        #expect(spot?.target == spotify)
        #expect(spot?.url.absoluteString == "spotify:track:4cOdK2wGLETKBW3PvgPWqT")

        let spotIntl = engine.route(
            makeLink("https://open.spotify.com/intl-fr/playlist/37i9dQZF1DXcBWIGoYBM5M"),
            config: config,
            targets: allTargets
        )
        #expect(spotIntl?.url.absoluteString == "spotify:playlist:37i9dQZF1DXcBWIGoYBM5M")

        // Slack
        let slk = engine.route(
            makeLink("https://app.slack.com/client/T0123456/C9876543"),
            config: config,
            targets: allTargets
        )
        #expect(slk?.target == slack)
        #expect(slk?.url.absoluteString == "slack://channel?team=T0123456&id=C9876543")
    }

    @Test func nativeAppHandoffRespectsFlagInstallationAndUserRulePriority() {
        var config = AppConfig()
        config.general.nativeAppHandoff = false
        #expect(engine.route(makeLink("https://open.spotify.com/track/abc"), config: config, targets: allTargets) == nil)

        // Installed check: without Spotify in targets, hand-off does not trigger.
        config.general.nativeAppHandoff = true
        #expect(engine.route(makeLink("https://open.spotify.com/track/abc"), config: config, targets: [safari]) == nil)

        // User rule takes precedence over built-in hand-off.
        config.rules = [RoutingRule(name: "Spotify in Chrome", host: "open.spotify.com", target: chromePersonal.id)]
        let decision = engine.route(makeLink("https://open.spotify.com/track/abc"), config: config, targets: allTargets)
        #expect(decision?.target == chromePersonal)
        #expect(decision?.rule?.name == "Spotify in Chrome")
    }

    @Test func evaluates200RulesWellUnder1Millisecond() {
        var config = AppConfig()
        config.general.nativeAppHandoff = true
        for i in 0..<199 {
            config.rules.append(RoutingRule(
                name: "rule-\(i)",
                sourceApp: i % 3 == 0 ? "com.example.app\(i)" : nil,
                host: "*.service-\(i).example.com",
                pathPrefix: "/v\(i)/",
                target: chromeWork.id
            ))
        }
        config.rules.append(RoutingRule(
            name: "winner",
            host: "*.target.example.com",
            pathPrefix: "/docs/",
            target: safari.id
        ))

        let link = makeLink("https://api.target.example.com/docs/getting-started", source: "com.tinyspeck.slackmacgap")

        // Warm up once, then measure 50 iterations and check average latency is < 1 ms.
        _ = engine.route(link, config: config, targets: allTargets)

        let clock = ContinuousClock()
        let iterations = 50
        let start = clock.now
        for _ in 0..<iterations {
            let result = engine.route(link, config: config, targets: allTargets)
            #expect(result?.target == safari)
        }
        let elapsed = start.duration(to: clock.now)
        let avgMs = (Double(elapsed.components.seconds) * 1000.0 + Double(elapsed.components.attoseconds) / 1e15) / Double(iterations)
        #expect(avgMs < 1.0, "average evaluation took \(avgMs) ms, expected < 1.0 ms")
    }
}

@Suite("RuleEngine target resolution")
struct RuleEngineTargetResolutionTests {
    private let appURL = URL(fileURLWithPath: "/Applications/Google Chrome.app")

    private func chrome(_ profile: String?) -> BrowserTarget {
        BrowserTarget(
            bundleID: "com.google.Chrome",
            appName: "Google Chrome",
            appURL: appURL,
            profile: profile.map { BrowserProfile(id: $0, name: $0 == "Default" ? "Personal" : "Work") }
        )
    }

    @Test func exactIDWins() {
        let targets = [chrome("Default"), chrome("Profile 1")]
        #expect(RuleEngine.resolveTarget("com.google.Chrome::Profile 1", in: targets) == chrome("Profile 1"))
    }

    @Test func bundleOnlyRuleOpensBrowserWithoutProfile() {
        let resolved = RuleEngine.resolveTarget("com.google.Chrome", in: [chrome("Default"), chrome("Profile 1")])
        #expect(resolved?.bundleID == "com.google.Chrome")
        #expect(resolved?.profile == nil)
    }

    @Test func profileRuleSurvivesSingleTargetBrowser() {
        let resolved = RuleEngine.resolveTarget("com.google.Chrome::Profile 1", in: [chrome(nil)])
        #expect(resolved?.id == TargetID(bundleID: "com.google.Chrome", profileID: "Profile 1"))
    }

    @Test func missingAppDoesNotMatch() {
        #expect(RuleEngine.resolveTarget("org.mozilla.firefox", in: [chrome(nil)]) == nil)
    }
}
