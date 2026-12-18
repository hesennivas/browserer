import Foundation
import Testing
@testable import BrowsererCore

@Suite("TargetID")
struct TargetIDTests {
    @Test func parsesBundleOnly() {
        let id = TargetID(rawValue: "com.apple.Safari")
        #expect(id?.bundleID == "com.apple.Safari")
        #expect(id?.profileID == nil)
        #expect(id?.rawValue == "com.apple.Safari")
    }

    @Test func parsesBundleAndProfile() {
        let id = TargetID(rawValue: "com.google.Chrome::Profile 1")
        #expect(id?.bundleID == "com.google.Chrome")
        #expect(id?.profileID == "Profile 1")
        #expect(id?.rawValue == "com.google.Chrome::Profile 1")
    }

    @Test func emptyProfileCollapsesToBundle() {
        #expect(TargetID(rawValue: "com.google.Chrome::") == TargetID(bundleID: "com.google.Chrome"))
    }

    @Test func rejectsEmpty() {
        #expect(TargetID(rawValue: "") == nil)
        #expect(TargetID(rawValue: "::Default") == nil)
    }

    @Test func codesAsPlainString() throws {
        let id: TargetID = "app.zen-browser.zen::default-release"
        let data = try JSONEncoder().encode([id])
        #expect(String(decoding: data, as: UTF8.self) == #"["app.zen-browser.zen::default-release"]"#)
        #expect(try JSONDecoder().decode([TargetID].self, from: data) == [id])
    }
}

@Suite("AppConfig")
struct AppConfigTests {
    @Test func partialConfigKeepsDefaults() throws {
        let json = #"{"general":{"picker_position":"center"},"rules":[{"name":"GH","host":"*.github.com","target":"com.google.Chrome::Profile 1"}]}"#
        let config = try JSONDecoder().decode(AppConfig.self, from: Data(json.utf8))
        #expect(config.general.pickerPosition == .center)
        #expect(config.general.showMenuBarIcon)
        #expect(config.hotkeys.isEmpty)
        #expect(config.rules.first?.target == TargetID(bundleID: "com.google.Chrome", profileID: "Profile 1"))
    }
}
