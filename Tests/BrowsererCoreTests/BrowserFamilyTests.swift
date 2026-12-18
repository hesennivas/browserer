import Foundation
import Testing
@testable import BrowsererCore

@Suite("BrowserFamily")
struct BrowserFamilyTests {
    let sampleURL = URL(string: "https://example.com/path?a=1")!

    @Test func detectsChromiumFamilyBrowsers() {
        let bundles = [
            "com.google.Chrome",
            "com.google.Chrome.beta",
            "com.google.Chrome.canary",
            "com.brave.Browser",
            "com.microsoft.edgemac",
            "com.vivaldi.Vivaldi",
            "org.chromium.Chromium",
        ]
        for bundle in bundles {
            #expect(BrowserFamily.detect(bundleID: bundle) == .chromium)
        }
    }

    /// Chromium-based browsers whose flag handling is unverified or known not to forward to a
    /// running instance open normally instead.
    @Test func unverifiedChromiumShellsAreOther() {
        let bundles = [
            "company.thebrowser.Browser", // Arc
            "company.thebrowser.dia", // Dia
            "com.operasoftware.Opera",
            "com.operasoftware.OperaGX",
            "com.operasoftware.OperaNext",
            "com.operasoftware.OperaDeveloper",
            "com.ardia.browser",
        ]
        for bundle in bundles {
            #expect(BrowserFamily.detect(bundleID: bundle) == .other)
            #expect(
                BrowserFamily.detect(bundleID: bundle).launchArguments(
                    for: sampleURL, profileID: "Profile 1", options: LaunchOptions(privateWindow: true)
                ) == nil
            )
        }
    }

    @Test func detectsFirefoxFamilyBrowsers() {
        let bundles = [
            "org.mozilla.firefox",
            "org.mozilla.firefoxdeveloperedition",
            "org.mozilla.nightly",
            "app.zen-browser.zen",
            "org.mozilla.librewolf",
        ]
        for bundle in bundles {
            #expect(BrowserFamily.detect(bundleID: bundle) == .firefox)
        }
    }

    @Test func detectsSafariAndOther() {
        #expect(BrowserFamily.detect(bundleID: "com.apple.Safari") == .safari)
        #expect(BrowserFamily.detect(bundleID: "com.apple.SafariTechnologyPreview") == .safari)
        #expect(BrowserFamily.detect(bundleID: "com.unknown.App") == .other)
    }

    @Test func buildsChromiumLaunchArguments() {
        #expect(BrowserFamily.chromium.launchArguments(for: sampleURL, profileID: nil, options: .default) == nil)
        #expect(
            BrowserFamily.chromium.launchArguments(
                for: sampleURL,
                profileID: nil,
                options: LaunchOptions(privateWindow: true)
            ) == ["--incognito", sampleURL.absoluteString]
        )
        #expect(
            BrowserFamily.chromium.launchArguments(
                for: sampleURL,
                profileID: "Profile 1",
                options: .default
            ) == ["--profile-directory=Profile 1", sampleURL.absoluteString]
        )
        #expect(
            BrowserFamily.chromium.launchArguments(
                for: sampleURL,
                profileID: "Profile 1",
                options: LaunchOptions(privateWindow: true)
            ) == ["--profile-directory=Profile 1", "--incognito", sampleURL.absoluteString]
        )
    }

    @Test func buildsFirefoxLaunchArguments() {
        #expect(BrowserFamily.firefox.launchArguments(for: sampleURL, profileID: nil, options: .default) == nil)
        #expect(
            BrowserFamily.firefox.launchArguments(
                for: sampleURL,
                profileID: nil,
                options: LaunchOptions(privateWindow: true)
            ) == ["-private-window", sampleURL.absoluteString]
        )
        #expect(
            BrowserFamily.firefox.launchArguments(
                for: sampleURL,
                profileID: "Work",
                options: .default
            ) == ["-P", "Work", sampleURL.absoluteString]
        )
        #expect(
            BrowserFamily.firefox.launchArguments(
                for: sampleURL,
                profileID: "Work",
                options: LaunchOptions(privateWindow: true)
            ) == ["-P", "Work", "-private-window", sampleURL.absoluteString]
        )
    }

    @Test func safariAndOtherUseStandardWorkspaceOpen() {
        #expect(!BrowserFamily.safari.supportsPrivateWindowFlag)
        #expect(
            BrowserFamily.safari.launchArguments(
                for: sampleURL,
                profileID: nil,
                options: LaunchOptions(privateWindow: true)
            ) == nil
        )
        #expect(
            BrowserFamily.other.launchArguments(
                for: sampleURL,
                profileID: "p1",
                options: LaunchOptions(privateWindow: true)
            ) == nil
        )
    }
}
