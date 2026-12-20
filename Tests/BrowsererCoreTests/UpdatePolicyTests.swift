import Foundation
import Testing
@testable import BrowsererCore

@Suite("Updates")
struct UpdatePolicyTests {
    // MARK: - Settings

    @Test func settingsDefaultToCheckingWithoutInstalling() throws {
        let config = try TOMLDecoder().decode(AppConfig.self, from: "[general]\nshow_menu_bar_icon = true\n")
        #expect(config.updates.checkAutomatically)
        #expect(!config.updates.installAutomatically)
        #expect(!config.updates.installsAutomatically)
    }

    @Test func partialUpdatesTableKeepsDefaults() throws {
        let config = try TOMLDecoder().decode(AppConfig.self, from: "[updates]\ninstall_automatically = true\n")
        #expect(config.updates == UpdateSettings(checkAutomatically: true, installAutomatically: true))
        #expect(config.updates.installsAutomatically)
    }

    @Test func installingNeedsAutomaticChecks() {
        let settings = UpdateSettings(checkAutomatically: false, installAutomatically: true)
        #expect(!settings.installsAutomatically)
    }

    @Test func invalidUpdateValueReportsKeyAndLine() {
        #expect {
            try TOMLDecoder().decode(AppConfig.self, from: "[updates]\n\ncheck_automatically = \"daily\"\n")
        } throws: { error in
            guard let error = error as? ConfigLoadError else { return false }
            return error.message.contains("updates.check_automatically") && error.line == 3
        }
    }

    @Test func writerRoundTripsUpdateSettings() throws {
        for check in [false, true] {
            for install in [false, true] {
                var config = AppConfig()
                config.updates = UpdateSettings(checkAutomatically: check, installAutomatically: install)
                let decoded = try TOMLDecoder().decode(AppConfig.self, from: TOMLWriter.write(config))
                #expect(decoded.updates == config.updates)
            }
        }
    }

    // MARK: - Versions

    @Test func displayVersionJoinsBaseAndBuild() {
        #expect(AppVersion.display(shortVersion: "0.0.1", build: "20261220093015") == "0.0.1-20261220093015")
        #expect(AppVersion.display(shortVersion: "0.0.1", build: nil) == "0.0.1")
        #expect(AppVersion.display(shortVersion: " ", build: "20261220093015") == "20261220093015")
        #expect(AppVersion.display(shortVersion: nil, build: "") == nil)
        let info: [String: Any] = ["CFBundleShortVersionString": "1.2.3", "CFBundleVersion": "20270101000000"]
        #expect(AppVersion.display(infoDictionary: info) == "1.2.3-20270101000000")
    }

    // MARK: - Status

    @Test func onlyAFoundUpdateAsksForAttention() {
        #expect(!UpdateStatus.none.needsAttention)
        #expect(UpdateStatus.available(version: "1").needsAttention)
        #expect(!UpdateStatus.readyToInstall(version: "1").needsAttention)
        #expect(UpdateStatus.none.version == nil)
        #expect(UpdateStatus.readyToInstall(version: "0.0.2-1").version == "0.0.2-1")
    }

    // MARK: - Silent installs

    @Test func installsOnlyWhenIdleAndUnused() {
        let idle = UpdateInstallReadiness.requiredIdleTime
        #expect(UpdateInstallReadiness(activity: AppActivity(), secondsSinceUserInput: idle).canInstallNow)
        #expect(!UpdateInstallReadiness(activity: AppActivity(), secondsSinceUserInput: idle - 1).canInstallNow)
        for activity in [
            AppActivity(isHandlingLink: true),
            AppActivity(isMenuOpen: true),
            AppActivity(isSettingsOpen: true),
        ] {
            #expect(activity.isInUse)
            #expect(!UpdateInstallReadiness(activity: activity, secondsSinceUserInput: 3600).canInstallNow)
        }
    }

    // MARK: - Build configuration

    @Test func updatesNeedAnHTTPSFeedAndAKey() {
        let key = "LLvGlfqZ87dEAwB5TJUpfQAr3+p7MmlYVVuR/52X7t4="
        func configured(_ feed: String?, _ key: String?) -> Bool {
            var info: [String: Any] = [:]
            info["SUFeedURL"] = feed
            info["SUPublicEDKey"] = key
            return UpdateSupport.isConfigured(infoDictionary: info)
        }
        #expect(configured("https://github.com/o/r/releases/latest/download/appcast.xml", key))
        #expect(configured("http://127.0.0.1:8123/appcast.xml", key))
        #expect(configured("http://localhost/appcast.xml", key))
        #expect(!configured("https://example.com/appcast.xml", ""))
        #expect(!configured("https://example.com/appcast.xml", nil))
        #expect(!configured(nil, key))
        #expect(!configured("http://example.com/appcast.xml", key))
        #expect(!configured("file:///tmp/appcast.xml", key))
        #expect(!UpdateSupport.isConfigured(infoDictionary: nil))
    }
}
