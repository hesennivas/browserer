import AppKit
import BrowsererCore
import BrowsererKit

/// `Browserer Settings.app`: the Settings window in its own process, launched by the menu bar app
/// and quit when the window closes. It shares only config.toml with the app.
@main
enum SettingsApp {
    @MainActor
    static func main() {
        let app = NSApplication.shared
        let delegate = SettingsAppDelegate()
        app.delegate = delegate
        // Regular app while open: Dock icon, Cmd+Tab and a main menu (also set by Info.plist).
        app.setActivationPolicy(.regular)
        withExtendedLifetime(delegate) {
            app.run()
        }
    }
}

@MainActor
final class SettingsAppDelegate: NSObject, NSApplicationDelegate {
    private var config: ConfigStore?
    private var browsers: BrowserRegistry?
    private var windowController: SettingsWindowController?

    func applicationWillFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = Self.makeMainMenu()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let config = ConfigStore(fileURL: Self.configFileURL())
        config.start()
        let browsers = BrowserRegistry()
        let model = SettingsModel(store: config, browsers: browsers, ruleEngine: RuleEngine(), cleaner: URLCleaner())

        // Rule targets are looked up like in the app, so the Rules tab and the simulator see the
        // same targets the app routes to.
        config.addObserver { [weak browsers, weak model] config in
            browsers?.apply(config.pickerTargets, extraBundleIDs: Set(config.rules.map(\.target.bundleID)))
            model?.configDidChange()
        }
        browsers.addChangeObserver { [weak browsers, weak model] in
            model?.targetsDidChange()
            model?.profileAccessDidChange(blockedApps: browsers?.blockedProfileApps ?? [])
        }
        browsers.start()

        let windowController = SettingsWindowController(
            model: model,
            services: SettingsServices(iconProvider: browsers)
        )
        self.config = config
        self.browsers = browsers
        self.windowController = windowController

        #if DEBUG
        runDebugLaunchActions(config: config)
        #endif

        windowController.show()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    /// "Settings..." in the app's menu while the helper runs: bring the window back.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        windowController?.show()
        return false
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    // MARK: - Private

    /// The file the app passed with `-BrowsererConfigFile`, or the default location when the helper
    /// was opened some other way.
    private static func configFileURL() -> URL {
        if let path = UserDefaults.standard.string(forKey: SettingsHelper.configFileArgument), !path.isEmpty {
            return URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        }
        return ConfigStore.defaultFileURL()
    }

    #if DEBUG
    /// Development aids: `-BrowsererSampleRules YES` writes example rules and hotkeys to the config
    /// file in use (only use it with a scratch `-BrowsererConfigFile`), and
    /// `-BrowsererCloseSettingsAfter <seconds>` closes the window, and so quits, after a delay.
    private func runDebugLaunchActions(config: ConfigStore) {
        let defaults = UserDefaults.standard
        if defaults.bool(forKey: "BrowsererSampleRules") {
            try? config.update { config in
                config.rules = [
                    RoutingRule(name: "GitHub", host: "*.github.com", target: "com.google.Chrome"),
                    RoutingRule(name: "Slack links", sourceApp: "com.tinyspeck.slackmacgap", target: "org.mozilla.firefox"),
                    RoutingRule(name: "Docs", host: "docs.example.com", pathPrefix: "/api", target: "com.example.missing"),
                ]
                config.hotkeys = ["com.apple.Safari": "x", "com.google.Chrome": "x"]
            }
        }
        let closeAfter = defaults.double(forKey: "BrowsererCloseSettingsAfter")
        if closeAfter > 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + closeAfter) { [weak self] in
                self?.windowController?.close()
            }
        }
    }
    #endif

    @objc private func showAbout() {
        AboutPanel.show()
    }

    /// App, Edit and Window menus. Without an Edit menu, Cmd+C/V/X/A/Z do nothing in text fields.
    private static func makeMainMenu() -> NSMenu {
        let main = NSMenu()

        let appMenu = NSMenu(title: "browserer settings")
        appMenu.addItem(withTitle: "About browserer", action: #selector(showAbout), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Hide browserer settings", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let hideOthers = appMenu.addItem(withTitle: "Hide Others", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(withTitle: "Show All", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit browserer settings", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        main.addItem(submenuItem(appMenu))

        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = editMenu.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        main.addItem(submenuItem(editMenu))

        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowMenu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        main.addItem(submenuItem(windowMenu))
        NSApp.windowsMenu = windowMenu

        return main
    }

    private static func submenuItem(_ menu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem(title: menu.title, action: nil, keyEquivalent: "")
        item.submenu = menu
        return item
    }
}
