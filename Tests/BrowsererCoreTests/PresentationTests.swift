import Foundation
import Testing
@testable import BrowsererCore

private func target(_ bundle: String, _ name: String, profile: String? = nil) -> BrowserTarget {
    BrowserTarget(
        bundleID: bundle,
        appName: name,
        appURL: URL(fileURLWithPath: "/Applications/\(name).app"),
        profile: profile.map { BrowserProfile(id: $0, name: $0) }
    )
}

@Suite("PickerText")
struct PickerTextTests {
    @Test func alwaysOpenHostIsLowercasedHostOfWebLinks() {
        #expect(PickerText.alwaysOpenHost(for: URL(string: "https://Docs.GitHub.com/a?b=1")!) == "docs.github.com")
        #expect(PickerText.alwaysOpenHost(for: URL(string: "http://example.com./")!) == "example.com")
    }

    @Test func alwaysOpenHostIsNilWithoutAWebHost() {
        #expect(PickerText.alwaysOpenHost(for: URL(fileURLWithPath: "/tmp/a.html")) == nil)
        #expect(PickerText.alwaysOpenHost(for: URL(string: "mailto:a@b.c")!) == nil)
    }

    @Test func pendingLabelIsPluralized() {
        #expect(PickerText.pendingAccessibilityLabel(1) == "1 more link waiting")
        #expect(PickerText.pendingAccessibilityLabel(4) == "4 more links waiting")
    }

    @Test func rowLabelNamesProfileAndHotkey() {
        let work = target("com.google.Chrome", "Google Chrome", profile: "Work")
        #expect(PickerText.rowAccessibilityLabel(for: work, hotkey: "w") == "Google Chrome, profile Work, hotkey W")
        #expect(PickerText.rowAccessibilityLabel(for: target("com.apple.Safari", "Safari"), hotkey: nil) == "Safari")
    }

    @Test func profileInitialSkipsPunctuation() {
        #expect(ProfileBadge.initial(for: "work") == "W")
        #expect(ProfileBadge.initial(for: "  (2) Side") == "2")
        #expect(ProfileBadge.initial(for: "") == "?")
    }

    @Test func profileColorIndexIsStableAndInRange() {
        let a = ProfileBadge.colorIndex(for: "Profile 1", count: 7)
        #expect(a == ProfileBadge.colorIndex(for: "Profile 1", count: 7))
        #expect((0..<7).contains(a))
        #expect(ProfileBadge.colorIndex(for: "x", count: 0) == 0)
        let spread = Set((1...20).map { ProfileBadge.colorIndex(for: "Profile \($0)", count: 7) })
        #expect(spread.count > 3)
    }
}

@Suite("HostPattern and RuleDraft")
struct RuleDraftTests {
    @Test func acceptsExactAndWildcardHosts() throws {
        #expect(try HostPattern.validate(" GitHub.com ").get() == "github.com")
        #expect(try HostPattern.validate("*.github.com").get() == "*.github.com")
        #expect(try HostPattern.validate("localhost").get() == "localhost")
        #expect(try HostPattern.validate("bücher.de").get() == "bücher.de")
        #expect(try HostPattern.validate("").get() == "")
    }

    @Test func rejectsMalformedHosts() {
        #expect(HostPattern.validate("https://github.com") == .failure(.hasScheme))
        #expect(HostPattern.validate("github.com/org") == .failure(.hasPath))
        #expect(HostPattern.validate("localhost:8080") == .failure(.hasPort))
        #expect(HostPattern.validate("*github.com") == .failure(.misplacedWildcard))
        #expect(HostPattern.validate("a.*.com") == .failure(.misplacedWildcard))
        #expect(HostPattern.validate("*") == .failure(.misplacedWildcard))
        #expect(HostPattern.validate("*.") == .failure(.emptyLabel))
        #expect(HostPattern.validate("a..b") == .failure(.emptyLabel))
        #expect(HostPattern.validate("a b.com") == .failure(.invalidCharacter(" ")))
        #expect(HostPattern.validate("-a.com") == .failure(.hyphenAtLabelEdge))
    }

    @Test func draftBuildsRuleWithEmptyFieldsUnset() {
        let draft = RuleDraft(name: " Work ", host: "*.Corp.example", target: "com.google.Chrome::Profile 1")
        #expect(draft.issues.isEmpty)
        #expect(draft.rule == RoutingRule(name: "Work", host: "*.corp.example", target: "com.google.Chrome::Profile 1"))
    }

    @Test func draftReportsEveryIssue() {
        let draft = RuleDraft(name: "", host: "", pathPrefix: "", target: nil)
        #expect(draft.issues == [.missingName, .missingTarget, .noConditions])
        #expect(draft.rule == nil)

        let badPath = RuleDraft(name: "x", pathPrefix: "docs", target: "a.b")
        #expect(badPath.issues == [.pathPrefix])
        let badHost = RuleDraft(name: "x", host: "a/b", target: "a.b")
        #expect(badHost.issues == [.host(.hasPath)])
    }

    @Test func draftRoundTripsARule() {
        let rule = RoutingRule(name: "Slack", sourceApp: "com.tinyspeck.slackmacgap", host: nil, pathPrefix: "/x", target: "org.mozilla.firefox")
        #expect(RuleDraft(rule).rule == rule)
    }

    @Test func conditionSummary() {
        #expect(RoutingRule(name: "a", host: "*.github.com", pathPrefix: "/org", target: "x").conditionSummary == "*.github.com/org")
        #expect(RoutingRule(name: "a", sourceApp: "com.app", pathPrefix: "/p", target: "x").conditionSummary == "path /p, from com.app")
        #expect(RoutingRule(name: "a", target: "x").conditionSummary == "Any link")
    }

    @Test func copyNamesAreUnique() {
        let rules = [RoutingRule(name: "A", target: "x"), RoutingRule(name: "A copy", target: "x")]
        #expect(RuleListEditing.copyName(for: "B", existing: rules) == "B copy")
        #expect(RuleListEditing.copyName(for: "A", existing: rules) == "A copy 2")
    }
}

@Suite("TargetListEditing")
struct TargetListEditingTests {
    let safari = target("com.apple.Safari", "Safari")
    let chrome = target("com.google.Chrome", "Google Chrome")
    let firefox = target("org.mozilla.firefox", "Firefox")

    @Test func orderedPutsListedTargetsFirst() {
        let ordered = TargetListEditing.ordered([safari, chrome, firefox], by: [firefox.id, "missing.app", safari.id])
        #expect(ordered.map(\.id) == [firefox.id, safari.id, chrome.id])
        #expect(TargetListEditing.ordered([safari, chrome], by: []).map(\.id) == [safari.id, chrome.id])
    }

    @Test func movingMatchesOnMoveSemantics() {
        let ids = ["a", "b", "c", "d"]
        #expect(TargetListEditing.moving(ids, fromOffsets: [0], toOffset: 3) == ["b", "c", "a", "d"])
        #expect(TargetListEditing.moving(ids, fromOffsets: [3], toOffset: 0) == ["d", "a", "b", "c"])
        #expect(TargetListEditing.moving(ids, fromOffsets: [0, 2], toOffset: 4) == ["b", "d", "a", "c"])
        #expect(TargetListEditing.moving(ids, fromOffsets: [1], toOffset: 1) == ids)
        #expect(TargetListEditing.moving(ids, fromOffsets: [9], toOffset: 0) == ids)
    }

    @Test func settingHiddenAddsOnceAndRemoves() {
        let hidden = TargetListEditing.settingHidden(true, for: chrome.id, in: [safari.id])
        #expect(hidden == [safari.id, chrome.id])
        #expect(TargetListEditing.settingHidden(true, for: chrome.id, in: hidden) == hidden)
        #expect(TargetListEditing.settingHidden(false, for: safari.id, in: hidden) == [chrome.id])
    }

    @Test func normalizesTypedHotkeys() {
        #expect(TargetListEditing.normalizedHotkey("G") == "g")
        #expect(TargetListEditing.normalizedHotkey(" 3 ") == "3")
        #expect(TargetListEditing.normalizedHotkey("0") == nil)
        #expect(TargetListEditing.normalizedHotkey("ab") == nil)
        #expect(TargetListEditing.normalizedHotkey("!") == nil)
    }

    @Test func flagsInvalidAndDuplicateHotkeys() {
        let hotkeys = [safari.id.rawValue: "x", chrome.id.rawValue: "X", firefox.id.rawValue: "!!"]
        let issues = TargetListEditing.hotkeyIssues(hotkeys: hotkeys, shown: [safari, chrome, firefox])
        #expect(issues[safari.id] == .duplicate(key: "x", others: ["Google Chrome"], isWinner: true))
        #expect(issues[chrome.id] == .duplicate(key: "x", others: ["Safari"], isWinner: false))
        #expect(issues[firefox.id] == .invalid("!!"))
    }

    @Test func effectiveHotkeysHonorConfiguredKeys() {
        let keys = TargetListEditing.effectiveHotkeys(hotkeys: [chrome.id.rawValue: "S"], shown: [safari, chrome])
        #expect(keys[chrome.id] == "s")
        #expect(keys[safari.id] == "a")
    }
}

@Suite("ConfigErrorText")
struct ConfigErrorTextTests {
    @Test func menuTitleIncludesLineAndTruncates() {
        #expect(ConfigErrorText.menuTitle(for: ConfigLoadError(message: "expected a value", line: 3))
            == "config.toml has an error: line 3: expected a value")
        let long = ConfigErrorText.menuTitle(for: ConfigLoadError(message: String(repeating: "x", count: 200)), maxLength: 40)
        #expect(long.count == 40)
        #expect(long.hasSuffix("..."))
    }
}
