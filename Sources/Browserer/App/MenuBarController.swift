import AppKit
import BrowsererCore

/// The menu bar item and its menu.
///
/// The menu is rebuilt in `menuNeedsUpdate(_:)` each time it opens, so there is no idle work:
/// nothing observes history or browser changes while the menu is closed.
@MainActor
final class MenuBarController: NSObject, NSMenuDelegate {
    private static let autosaveName = "BrowsererStatusItem"
    private static let desktopAndDockSettingsURL = URL(string: "x-apple.systempreferences:com.apple.Desktop-Settings.extension")!
    private static let webSchemes = ["http", "https"]

    private let coordinator: LinkCoordinator
    private let browsers: any BrowserProviding
    /// The Settings window reads and writes the configuration through this.
    private let config: any ConfigProviding
    private var history: RecentLinksStore { coordinator.history }

    private var statusItem: NSStatusItem?
    private let menu = NSMenu()
    private var isSettingDefaultBrowser = false
    /// Exists only while the Settings window is open.
    private var settingsWindow: SettingsWindowController?

    init(coordinator: LinkCoordinator, browsers: any BrowserProviding, config: any ConfigProviding) {
        self.coordinator = coordinator
        self.browsers = browsers
        self.config = config
        super.init()
        menu.delegate = self
        menu.autoenablesItems = false

        // One observer for the app's lifetime (observers cannot be removed); it forwards to the
        // Settings window while one is open and costs nothing otherwise.
        config.addObserver { [weak self] _ in
            self?.settingsWindow?.model.configDidChange()
        }
        // Chained, not replaced: the picker and the coordinator observe target changes too.
        let previousOnChange = browsers.onChange
        browsers.onChange = { [weak self] in
            previousOnChange?()
            self?.settingsWindow?.model.targetsDidChange()
        }

        #if DEBUG
        // Development aid: `-BrowsererOpenSettings YES` opens Settings at launch, and
        // `-BrowsererSampleRules YES` adds example rules to exercise the Rules tab.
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
        if defaults.bool(forKey: "BrowsererOpenSettings") {
            DispatchQueue.main.async { [weak self] in self?.openSettings() }
            let closeAfter = defaults.double(forKey: "BrowsererCloseSettingsAfter")
            if closeAfter > 0 {
                DispatchQueue.main.asyncAfter(deadline: .now() + closeAfter) { [weak self] in
                    self?.settingsWindow?.close()
                }
            }
        }
        #endif
    }

    // MARK: - Visibility

    /// Whether the status item is in the menu bar (`show_menu_bar_icon`).
    /// Hiding removes the item entirely; its position is remembered by `autosaveName`.
    var isStatusItemVisible: Bool {
        get { statusItem != nil }
        set {
            guard newValue != isStatusItemVisible else { return }
            if newValue {
                installStatusItem()
            } else if let statusItem {
                NSStatusBar.system.removeStatusItem(statusItem)
                self.statusItem = nil
            }
        }
    }

    /// Opens the menu, showing the status item first if it was hidden. Used when the app is
    /// launched again while running, which is the only way back to the menu when the item is hidden.
    func revealMenu() {
        isStatusItemVisible = true
        // Open on the next turn of the run loop: menu tracking blocks, and callers are usually
        // in the middle of handling an Apple Event.
        DispatchQueue.main.async { [weak self] in
            self?.statusItem?.button?.performClick(nil)
        }
    }

    private func installStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.autosaveName = Self.autosaveName
        if let button = item.button {
            // Drawn in sRGB like the icon, so no color conversion tables are built for it.
            button.window?.colorSpace = .sRGB
            button.image = StatusItemIcon.make()
            button.toolTip = "Browserer"
        }
        item.menu = menu
        statusItem = item
    }

    // MARK: - NSMenuDelegate

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === self.menu else { return }
        menu.removeAllItems()

        if let error = config.loadError {
            let item = actionItem(ConfigErrorText.menuTitle(for: error), #selector(openConfigFile))
            item.image = NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: "Warning")
            item.toolTip = "\(error.description)\nThe last valid settings stay in effect. Click to open the file."
            menu.addItem(item)
            menu.addItem(.separator())
        }

        if isSettingDefaultBrowser {
            menu.addItem(disabledItem("Waiting for confirmation..."))
        } else if isDefaultBrowser {
            menu.addItem(disabledItem("Browserer is your default browser"))
        } else {
            menu.addItem(actionItem("Make Browserer the Default Browser...", #selector(makeDefaultBrowser)))
        }
        menu.addItem(actionItem("Open Default Browser Settings...", #selector(openDefaultBrowserSettings)))
        menu.addItem(.separator())

        let recent = NSMenuItem(title: "Recent Links", action: nil, keyEquivalent: "")
        recent.submenu = makeRecentLinksMenu()
        menu.addItem(recent)
        menu.addItem(.separator())

        menu.addItem(actionItem("Settings...", #selector(openSettings), key: ","))
        menu.addItem(actionItem("About Browserer", #selector(showAbout)))
        menu.addItem(.separator())
        menu.addItem(actionItem("Quit Browserer", #selector(quit), key: "q"))
    }

    // MARK: - Recent links

    private func makeRecentLinksMenu() -> NSMenu {
        let submenu = NSMenu(title: "Recent Links")
        submenu.autoenablesItems = false

        guard !history.isEmpty else {
            submenu.addItem(disabledItem("No recent links"))
            return submenu
        }

        for entry in history.entries {
            let item = actionItem(entry.menuTitle(), #selector(reopenRecentLink(_:)))
            item.representedObject = entry.id
            item.toolTip = "\(entry.url.absoluteString)\nOpened in \(entry.targetName)"
            if #available(macOS 14.4, *) {
                item.subtitle = entry.targetName
            }
            submenu.addItem(item)
        }
        submenu.addItem(.separator())
        submenu.addItem(actionItem("Clear", #selector(clearRecentLinks)))
        return submenu
    }

    @objc private func reopenRecentLink(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? RecentLink.ID, let entry = history.entry(id: id) else { return }
        // Prefer the freshly discovered target (the app may have moved); fall back to the recorded one.
        let target = browsers.targets.first { $0.id == entry.targetID } ?? entry.target
        coordinator.open(InterceptedLink(url: entry.url, sourceBundleID: entry.sourceBundleID), in: target)
    }

    @objc private func clearRecentLinks() {
        history.removeAll()
    }

    // MARK: - Default browser

    /// True when this app's bundle identifier is the handler for both http and https.
    private var isDefaultBrowser: Bool {
        guard let ownID = Bundle.main.bundleIdentifier else { return false }
        return Self.webSchemes.allSatisfy { scheme in
            guard let probe = URL(string: "\(scheme)://example.com"),
                  let handler = NSWorkspace.shared.urlForApplication(toOpen: probe)
            else { return false }
            return Bundle(url: handler)?.bundleIdentifier == ownID
        }
    }

    @objc private func makeDefaultBrowser() {
        guard !isSettingDefaultBrowser else { return }
        isSettingDefaultBrowser = true
        let appURL = Bundle.main.bundleURL
        Task { @MainActor [weak self] in
            defer { self?.isSettingDefaultBrowser = false }
            do {
                // macOS asks the user to confirm; the call returns once they have answered.
                for scheme in Self.webSchemes {
                    try await NSWorkspace.shared.setDefaultApplication(at: appURL, toOpenURLsWithScheme: scheme)
                }
            } catch {
                self?.reportDefaultBrowserError(error)
            }
        }
    }

    private func reportDefaultBrowserError(_ error: any Error) {
        let nsError = error as NSError
        // Declining the system prompt is a choice, not a failure.
        if nsError.domain == NSCocoaErrorDomain, nsError.code == NSUserCancelledError { return }

        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Browserer could not become the default browser"
        alert.informativeText = "\(nsError.localizedDescription)\n\nYou can choose it in System Settings > Desktop & Dock > Default web browser."
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Open System Settings")
        NSApp.activate()
        if alert.runModal() == .alertSecondButtonReturn {
            openDefaultBrowserSettings()
        }
    }

    @objc private func openDefaultBrowserSettings() {
        NSWorkspace.shared.open(Self.desktopAndDockSettingsURL)
    }

    // MARK: - Settings

    @objc func openSettings() {
        if settingsWindow == nil {
            let model = SettingsModel(
                store: config,
                browsers: browsers,
                ruleEngine: Composition.makeRuleEngine(),
                cleaner: Composition.makeCleaner()
            )
            let controller = SettingsWindowController(
                model: model,
                services: SettingsServices(iconProvider: browsers as? any BrowserIconProviding)
            )
            controller.onClose = { [weak self] in
                self?.settingsWindow = nil
                // SwiftUI frees most of what the window used; return those pages to the system.
                PickerController.scheduleMemoryRelief(after: 1)
            }
            settingsWindow = controller
        }
        settingsWindow?.show()
    }

    @objc private func openConfigFile() {
        if let message = ConfigFileActions.open(config.fileURL) {
            let alert = NSAlert()
            alert.messageText = "Could not open config.toml"
            alert.informativeText = message
            NSApp.activate()
            alert.runModal()
        }
    }

    // MARK: - App

    @objc private func showAbout() {
        NSApp.activate()
        NSApp.orderFrontStandardAboutPanel(nil)
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }

    // MARK: - Helpers

    private func actionItem(_ title: String, _ action: Selector, key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        return item
    }

    private func disabledItem(_ title: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }
}
