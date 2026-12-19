import AppKit
import BrowsererCore
import BrowsererKit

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
    private let config: any ConfigProviding
    private let loginItems: LoginItemController
    private var history: RecentLinksStore { coordinator.history }

    private var statusItem: NSStatusItem?
    private let menu = NSMenu()
    private var isSettingDefaultBrowser = false

    init(
        coordinator: LinkCoordinator,
        browsers: any BrowserProviding,
        config: any ConfigProviding,
        loginItems: LoginItemController
    ) {
        self.coordinator = coordinator
        self.browsers = browsers
        self.config = config
        self.loginItems = loginItems
        super.init()
        menu.delegate = self
        menu.autoenablesItems = false

        #if DEBUG
        // Development aid: `-BrowsererOpenSettings YES` opens Settings at launch.
        if UserDefaults.standard.bool(forKey: "BrowsererOpenSettings") {
            DispatchQueue.main.async { [weak self] in self?.openSettings() }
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

        if loginItems.needsApproval {
            let item = actionItem("Allow Browserer to Open at Login...", #selector(openLoginItemsSettings))
            item.image = NSImage(systemSymbolName: "exclamationmark.circle.fill", accessibilityDescription: "Needs approval")
            item.toolTip = "Open at login is on in Settings, but macOS is waiting for you to allow it in Login Items."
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

        if coordinator.isPaused {
            menu.addItem(actionItem("Resume Pending Links (\(coordinator.pendingCount + 1))", #selector(resumePendingLinks)))
            menu.addItem(.separator())
        }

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

    @objc private func resumePendingLinks() {
        // Let the menu finish tracking before the picker takes key focus.
        DispatchQueue.main.async { [weak self] in self?.coordinator.resume() }
    }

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

    /// Opens the Settings helper, or brings its window forward when it already runs (LaunchServices
    /// keeps one instance). It edits config.toml, which this app picks up through its watcher.
    @objc func openSettings() {
        let helperURL = SettingsHelper.bundleURL(inside: Bundle.main.bundleURL)
        guard FileManager.default.fileExists(atPath: helperURL.path) else {
            showSettingsError("Browserer Settings.app is missing from this copy of Browserer. Reinstall Browserer, or edit \(ConfigFileActions.abbreviated(config.fileURL)) directly.")
            return
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        configuration.arguments = ["-\(SettingsHelper.configFileArgument)", config.fileURL.path]
        #if DEBUG
        configuration.arguments += Self.debugArgumentsForSettings()
        #endif
        NSWorkspace.shared.openApplication(at: helperURL, configuration: configuration) { [weak self] _, error in
            guard let error else { return }
            let message = error.localizedDescription
            Task { @MainActor in self?.showSettingsError(message) }
        }
    }

    private func showSettingsError(_ message: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Could not open Settings"
        alert.informativeText = message
        NSApp.activate()
        alert.runModal()
    }

    #if DEBUG
    /// Settings development aids given to this app are passed on to the helper.
    private static func debugArgumentsForSettings() -> [String] {
        let keys = ["BrowsererSampleRules", "BrowsererCloseSettingsAfter", "BrowsererEditRule", "BrowsererTestURL", "SettingsSelectedTab"]
        let arguments = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        return keys.flatMap { key -> [String] in
            guard let value = arguments[key] else { return [] }
            return ["-\(key)", "\(value)"]
        }
    }
    #endif

    @objc private func openLoginItemsSettings() {
        loginItems.openLoginItemsSettings()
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
