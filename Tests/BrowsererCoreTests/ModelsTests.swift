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

@Suite("Wave 2 config fields")
struct Wave2ConfigTests {
    private func decode(_ json: String) throws -> AppConfig {
        try JSONDecoder().decode(AppConfig.self, from: Data(json.utf8))
    }

    @Test func forcePickerModifierDefaultsToOption() throws {
        #expect(try decode("{}").general.forcePickerModifier == .option)
    }

    @Test func forcePickerModifierParsesNoneAndFn() throws {
        #expect(try decode(#"{"general":{"force_picker_modifier":"none"}}"#).general.forcePickerModifier == nil)
        #expect(try decode(#"{"general":{"force_picker_modifier":"fn"}}"#).general.forcePickerModifier == .function)
    }

    @Test func forcePickerModifierRejectsUnknown() {
        #expect(throws: DecodingError.self) {
            try decode(#"{"general":{"force_picker_modifier":"hyper"}}"#)
        }
    }

    @Test func generalSettingsRoundTrip() throws {
        var config = AppConfig()
        config.general.forcePickerModifier = nil
        config.general.nativeAppHandoff = false
        let data = try JSONEncoder().encode(config)
        #expect(try JSONDecoder().decode(AppConfig.self, from: data) == config)
    }

    @Test func targetsTable() throws {
        let config = try decode(#"{"targets":{"order":["com.apple.Safari","com.google.Chrome::Profile 1"],"hidden":["com.microsoft.edgemac"],"app_folders":["~/Apps"],"browser_profiles":true}}"#)
        #expect(config.targets.order == ["com.apple.Safari", "com.google.Chrome::Profile 1"])
        #expect(config.targets.hidden == ["com.microsoft.edgemac"])
        #expect(config.targets.appFolders == ["~/Apps"])
        #expect(config.targets.browserProfiles)
    }

    @Test func browserProfilesAreOffByDefault() throws {
        #expect(!AppConfig().targets.browserProfiles)
        #expect(try !decode(#"{"targets":{"order":[]}}"#).targets.browserProfiles)
    }

    @Test func hotkeyMapSkipsInvalidEntries() throws {
        let config = try decode(#"{"hotkeys":{"com.apple.Safari":"s","com.google.Chrome::Default":"cc","":"x"}}"#)
        #expect(config.hotkeyMap == [TargetID(bundleID: "com.apple.Safari"): "s"])
    }
}
