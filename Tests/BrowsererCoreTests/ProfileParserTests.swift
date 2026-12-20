import Foundation
import Testing
@testable import BrowsererCore

@Suite("ProfileParser")
struct ProfileParserTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("browserer-profile-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // MARK: - Access

    @Test func missingProfileFilesMeanNoProfiles() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        #expect(try ChromiumProfileParser.parse(in: dir).isEmpty)
        #expect(try FirefoxProfileParser.parse(in: dir).isEmpty)
    }

    @Test func refusedReadsReportBlockedAccess() throws {
        let dir = try makeTempDir()
        let fm = FileManager.default
        let localState = dir.appendingPathComponent("Local State")
        let profilesINI = dir.appendingPathComponent("profiles.ini")
        try Data("{}".utf8).write(to: localState)
        try Data("[General]".utf8).write(to: profilesINI)
        for url in [localState, profilesINI] {
            try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: url.path)
        }
        defer {
            for url in [localState, profilesINI] {
                try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            }
            try? fm.removeItem(at: dir)
        }

        #expect(throws: ProfileAccessBlocked.self) { try ChromiumProfileParser.parse(in: dir) }
        #expect(throws: ProfileAccessBlocked.self) { try FirefoxProfileParser.parse(in: dir) }
    }

    // MARK: - Chromium

    @Test func chromiumParsesInfoCacheRespectingProfilesOrderAndSkipsEphemeral() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let fm = FileManager.default
        try fm.createDirectory(at: dir.appendingPathComponent("Default"), withIntermediateDirectories: true)
        try fm.createDirectory(at: dir.appendingPathComponent("Profile 1"), withIntermediateDirectories: true)
        try fm.createDirectory(at: dir.appendingPathComponent("Profile 2"), withIntermediateDirectories: true)
        // Profile 3 does NOT exist on disk -> should be skipped when verifying disk directories.

        // Place avatar image in Profile 1 (via gaia_picture_file_name) and Default (via fallback filename).
        let workAvatar = dir.appendingPathComponent("Profile 1/CustomAvatar.png")
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: workAvatar)
        let defaultAvatar = dir.appendingPathComponent("Default/Google Profile Picture.png")
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: defaultAvatar)

        let localState = """
        {
          "profile": {
            "profiles_order": ["Profile 1", "Default"],
            "info_cache": {
              "Default": {
                "name": "Personal",
                "is_ephemeral": false
              },
              "Profile 1": {
                "name": "Work",
                "gaia_picture_file_name": "CustomAvatar.png"
              },
              "Profile 2": {
                "name": "Side Project",
                "gaia_picture_file_name": "../escape.png"
              },
              "Profile 3": {
                "name": "Deleted Profile"
              },
              "Profile 4": {
                "name": "Ephemeral",
                "is_ephemeral": true
              },
              "Profile 5": {
                "name": "Omitted",
                "is_omitted_from_profile_list": true
              },
              "Guest Profile": {
                "name": "Guest"
              },
              "System Profile": {
                "name": "System"
              }
            }
          }
        }
        """
        try localState.write(to: dir.appendingPathComponent("Local State"), atomically: true, encoding: .utf8)

        let profiles = try ChromiumProfileParser.parse(in: dir)
        #expect(profiles.map(\.profile) == [
            BrowserProfile(id: "Profile 1", name: "Work"),
            BrowserProfile(id: "Default", name: "Personal"),
            BrowserProfile(id: "Profile 2", name: "Side Project"),
        ])
        #expect(profiles[0].avatarURL?.standardizedFileURL == workAvatar.standardizedFileURL)
        #expect(profiles[1].avatarURL?.standardizedFileURL == defaultAvatar.standardizedFileURL)
        // Path traversal gaia_picture_file_name is rejected.
        #expect(profiles[2].avatarURL == nil)
    }

    @Test func chromiumFallsBackToNameOrderWhenProfilesOrderMissing() {
        let localState = """
        {
          "profile": {
            "info_cache": {
              "Profile 2": { "name": "Zeta" },
              "Default": { "name": "Alpha" },
              "Profile 1": { "name": "beta" }
            }
          }
        }
        """

        let profiles = ChromiumProfileParser.parse(localStateData: Data(localState.utf8))
        #expect(profiles.map(\.profile) == [
            BrowserProfile(id: "Default", name: "Alpha"),
            BrowserProfile(id: "Profile 1", name: "beta"),
            BrowserProfile(id: "Profile 2", name: "Zeta"),
        ])
    }

    @Test func chromiumDataDirectoryMappingOnlyCoversChromiumFamily() {
        let appSupport = URL(fileURLWithPath: "/Users/test/Library/Application Support", isDirectory: true)

        #expect(ChromiumProfileParser.dataDirectory(forBundleID: "com.google.Chrome", applicationSupportURL: appSupport)?.path == "/Users/test/Library/Application Support/Google/Chrome")
        #expect(ChromiumProfileParser.dataDirectory(forBundleID: "com.google.Chrome.canary", applicationSupportURL: appSupport)?.path == "/Users/test/Library/Application Support/Google/Chrome Canary")
        #expect(ChromiumProfileParser.dataDirectory(forBundleID: "com.brave.Browser", applicationSupportURL: appSupport)?.path == "/Users/test/Library/Application Support/BraveSoftware/Brave-Browser")
        #expect(ChromiumProfileParser.dataDirectory(forBundleID: "com.microsoft.edgemac", applicationSupportURL: appSupport)?.path == "/Users/test/Library/Application Support/Microsoft Edge")
        #expect(ChromiumProfileParser.dataDirectory(forBundleID: "com.vivaldi.Vivaldi", applicationSupportURL: appSupport)?.path == "/Users/test/Library/Application Support/Vivaldi")
        #expect(ChromiumProfileParser.dataDirectory(forBundleID: "org.chromium.Chromium", applicationSupportURL: appSupport)?.path == "/Users/test/Library/Application Support/Chromium")

        // Non-Chromium or `.other` browsers must return nil.
        for excluded in ["company.thebrowser.Browser", "company.thebrowser.dia", "com.operasoftware.Opera", "ai.ardia.browser", "com.apple.Safari", "org.mozilla.firefox"] {
            #expect(ChromiumProfileParser.dataDirectory(forBundleID: excluded, applicationSupportURL: appSupport) == nil)
        }
    }

    // MARK: - Firefox

    @Test func firefoxParsesProfilesIniWithInstallDefaultAndSkipsBrokenAndHidden() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let fm = FileManager.default
        try fm.createDirectory(at: dir.appendingPathComponent("Profiles/abc.default-release"), withIntermediateDirectories: true)
        try fm.createDirectory(at: dir.appendingPathComponent("Profiles/xyz.work"), withIntermediateDirectories: true)
        let absoluteProfile = dir.appendingPathComponent("external-personal")
        try fm.createDirectory(at: absoluteProfile, withIntermediateDirectories: true)

        let ini = """
        [Install2656FF1E876E9973]
        Default=Profiles/xyz.work
        Locked=1

        [General]
        StartWithLastProfile=1
        Version=2

        [Profile0]
        Name=default-release
        IsRelative=1
        Path=Profiles/abc.default-release

        [Profile1]
        Name=Work
        IsRelative=1
        Path=Profiles/xyz.work

        [Profile2]
        Name=Personal
        IsRelative=0
        Path=\(absoluteProfile.path)

        [Profile3]
        Name=BrokenMissingDir
        IsRelative=1
        Path=Profiles/does-not-exist

        [Profile4]
        Name=HiddenOne
        IsRelative=1
        Path=Profiles/abc.default-release
        Hidden=1

        [Profile5]
        IsRelative=1
        Path=Profiles/abc.default-release
        """

        try ini.write(to: dir.appendingPathComponent("profiles.ini"), atomically: true, encoding: .utf8)

        let profiles = try FirefoxProfileParser.parse(in: dir)
        // Work is listed in [Install*].Default so it comes first, then alphabetical.
        #expect(profiles.map(\.profile) == [
            BrowserProfile(id: "Work", name: "Work"),
            BrowserProfile(id: "default-release", name: "default-release"),
            BrowserProfile(id: "Personal", name: "Personal"),
        ])
    }

    @Test func firefoxDataDirectoryMappingCoversSharedFirefoxZenAndLibreWolf() {
        let appSupport = URL(fileURLWithPath: "/Users/test/Library/Application Support", isDirectory: true)

        #expect(FirefoxProfileParser.dataDirectory(forBundleID: "org.mozilla.firefox", applicationSupportURL: appSupport)?.path == "/Users/test/Library/Application Support/Firefox")
        #expect(FirefoxProfileParser.dataDirectory(forBundleID: "org.mozilla.firefoxdeveloperedition", applicationSupportURL: appSupport)?.path == "/Users/test/Library/Application Support/Firefox")
        #expect(FirefoxProfileParser.dataDirectory(forBundleID: "org.mozilla.nightly", applicationSupportURL: appSupport)?.path == "/Users/test/Library/Application Support/Firefox")
        #expect(FirefoxProfileParser.dataDirectory(forBundleID: "app.zen-browser.zen", applicationSupportURL: appSupport)?.path == "/Users/test/Library/Application Support/zen")
        #expect(FirefoxProfileParser.dataDirectory(forBundleID: "org.mozilla.librewolf", applicationSupportURL: appSupport)?.path == "/Users/test/Library/Application Support/librewolf")

        #expect(FirefoxProfileParser.dataDirectory(forBundleID: "com.google.Chrome", applicationSupportURL: appSupport) == nil)
    }

    // MARK: - Target Ordering & Visibility

    @Test func organizesTargetsWithUserOrderHiddenAndNativeApps() {
        let safari = BrowserTarget(bundleID: "com.apple.Safari", appName: "Safari", appURL: URL(fileURLWithPath: "/Applications/Safari.app"))
        let chromeWork = BrowserTarget(
            bundleID: "com.google.Chrome",
            appName: "Google Chrome",
            appURL: URL(fileURLWithPath: "/Applications/Google Chrome.app"),
            profile: BrowserProfile(id: "Profile 1", name: "Work")
        )
        let firefox = BrowserTarget(bundleID: "org.mozilla.firefox", appName: "Firefox", appURL: URL(fileURLWithPath: "/Applications/Firefox.app"))
        let zoom = BrowserTarget(bundleID: "us.zoom.xos", appName: "zoom.us", appURL: URL(fileURLWithPath: "/Applications/zoom.us.app"), kind: .nativeApp)

        var settings = TargetSettings()
        settings.order = [firefox.id, chromeWork.id, "com.nonexistent.App", firefox.id]
        settings.hidden = [safari.id]

        let organized = TargetOrdering.organize(
            browsers: [safari, chromeWork, firefox],
            nativeApps: [zoom],
            settings: settings
        )

        // Visible excludes hidden (Safari) and native apps (Zoom), preserves user order.
        #expect(organized.visible == [firefox, chromeWork])
        // allTargets includes hidden browsers and native apps in user order.
        #expect(organized.all == [firefox, chromeWork, safari, zoom])
    }

    @Test func expandsTildeInAppFolders() {
        let home = URL(fileURLWithPath: "/Users/tester", isDirectory: true)
        let folders = TargetOrdering.expandAppFolders(["~/Apps", "/opt/Apps", "~", "  ", "~/Apps"], homeDirectory: home)
        #expect(folders.map(\.path) == ["/Users/tester/Apps", "/opt/Apps", "/Users/tester"])
    }
}
