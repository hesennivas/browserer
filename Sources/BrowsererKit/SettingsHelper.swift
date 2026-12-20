import Foundation

/// The Settings helper app, `Browserer Settings.app`, inside `Browserer.app/Contents/Helpers`.
///
/// Settings run in their own process so the menu bar agent never loads SwiftUI, and all the memory
/// Settings use is returned when the helper quits. The two processes share nothing but
/// config.toml: the helper writes it, and the app picks the change up through its file watcher.
public enum SettingsHelper {
    public static let bundleIdentifier = "com.hesennivas.browserer.settings"

    /// Launch argument naming the config.toml the helper edits, so both processes use the same
    /// file even when the app was started with a different `XDG_CONFIG_HOME` than the helper gets
    /// from launchd. Read with `UserDefaults` (`-BrowsererConfigFile <path>`).
    public static let configFileArgument = "BrowsererConfigFile"

    /// Where the helper lives inside `mainBundleURL` (an `.app`).
    public static func bundleURL(inside mainBundleURL: URL) -> URL {
        mainBundleURL
            .appendingPathComponent("Contents/Helpers", isDirectory: true)
            .appendingPathComponent("Browserer Settings.app", isDirectory: true)
    }

    /// The app that contains `helperBundleURL` (`Browserer.app` for `.../Contents/Helpers/Browserer Settings.app`).
    public static func mainBundleURL(containing helperBundleURL: URL) -> URL {
        helperBundleURL
            .deletingLastPathComponent() // Helpers
            .deletingLastPathComponent() // Contents
            .deletingLastPathComponent()
    }
}
