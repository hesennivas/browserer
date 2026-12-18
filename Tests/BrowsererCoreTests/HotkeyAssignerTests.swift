import Foundation
import Testing
@testable import BrowsererCore

@Suite("HotkeyAssigner")
struct HotkeyAssignerTests {
    private func makeTarget(_ bundle: String, _ name: String, profile: String? = nil) -> BrowserTarget {
        BrowserTarget(
            bundleID: bundle,
            appName: name,
            appURL: URL(fileURLWithPath: "/Applications/\(name).app"),
            profile: profile.map { BrowserProfile(id: $0, name: $0) }
        )
    }

    @Test func assignsFirstFreeLetterOfName() {
        let safari = makeTarget("com.apple.Safari", "Safari")
        let chrome = makeTarget("com.google.Chrome", "Google Chrome")
        let firefox = makeTarget("org.mozilla.firefox", "Firefox")
        let sigma = makeTarget("com.sigmaos.app", "SigmaOS")

        let keys = HotkeyAssigner.assign(for: [safari, chrome, firefox, sigma])
        #expect(keys[safari.id] == "s")
        #expect(keys[chrome.id] == "g")
        #expect(keys[firefox.id] == "f")
        #expect(keys[sigma.id] == "i")
    }

    @Test func honorsOverridesBeforeAutoAssignment() {
        let safari = makeTarget("com.apple.Safari", "Safari")
        let chrome = makeTarget("com.google.Chrome", "Google Chrome")
        let overrides: [TargetID: Character] = [chrome.id: "S"]

        let keys = HotkeyAssigner.assign(for: [safari, chrome], overrides: overrides)
        #expect(keys[chrome.id] == "s")
        #expect(keys[safari.id] == "a")
    }

    @Test func fallsBackToAlphabetThenDigits() {
        var targets: [BrowserTarget] = []
        for i in 0..<36 {
            targets.append(makeTarget("app.test.b\(i)", "AAA"))
        }

        let keys = HotkeyAssigner.assign(for: targets)
        // 26 letters + 9 digits = 35 unique hotkeys; 36th gets nil.
        #expect(keys.count == 35)
        #expect(Set(keys.values).count == 35)
        #expect(keys[targets[0].id] == "a")
        #expect(keys[targets[26].id] == "1")
        #expect(keys[targets[34].id] == "9")
        #expect(keys[targets[35].id] == nil)
    }
}
