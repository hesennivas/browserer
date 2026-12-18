import AppKit
import BrowsererCore
import SwiftUI

/// The Settings window: an AppKit window with toolbar tabs, each hosting a SwiftUI view.
///
/// Created when Settings is opened and released when it closes, so it costs no memory while
/// closed. Browserer is a menu bar agent with no Dock icon or menus; while Settings is open it
/// becomes a regular app (Dock icon, Cmd+Tab, an Edit menu so text fields get copy and paste)
/// and returns to an agent when the window closes.
@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    private static let size = NSSize(width: 660, height: 600)
    private static let selectedTabKey = "SettingsSelectedTab"

    /// Called after the window closed; the owner releases the controller.
    var onClose: (() -> Void)?

    let model: SettingsModel
    private let services: SettingsServices
    private var window: NSWindow?
    private var savedMainMenu: NSMenu?

    init(model: SettingsModel, services: SettingsServices) {
        self.model = model
        self.services = services
        super.init()
    }

    func show() {
        let window = self.window ?? makeWindow()
        if self.window == nil {
            self.window = window
            window.center()
        }
        if NSApp.activationPolicy() != .regular {
            savedMainMenu = NSApp.mainMenu
            NSApp.mainMenu = Self.makeMainMenu()
            NSApp.setActivationPolicy(.regular)
        }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    func close() {
        window?.performClose(nil)
    }

    // MARK: - NSWindowDelegate

    func windowWillClose(_ notification: Notification) {
        if let tabs = window?.contentViewController as? NSTabViewController {
            UserDefaults.standard.set(tabs.selectedTabViewItemIndex, forKey: Self.selectedTabKey)
        }
        NSApp.mainMenu = savedMainMenu
        savedMainMenu = nil
        NSApp.setActivationPolicy(.accessory)
        // Release on the next turn: AppKit is still using the window during this call.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.window?.contentViewController = nil
            self.window = nil
            self.onClose?()
        }
    }

    // MARK: - Building

    private func makeWindow() -> NSWindow {
        let tabs = TitledTabViewController()
        tabs.tabStyle = .toolbar
        tabs.transitionOptions = []
        tabs.addTabViewItem(tab(
            GeneralSettingsView(),
            label: "General",
            symbol: "gearshape"
        ))
        tabs.addTabViewItem(tab(
            TargetsSettingsView(services: services),
            label: "Browsers",
            symbol: "macwindow.on.rectangle"
        ))
        tabs.addTabViewItem(tab(
            RulesSettingsView(services: services),
            label: "Rules",
            symbol: "arrow.triangle.branch"
        ))
        let saved = UserDefaults.standard.integer(forKey: Self.selectedTabKey)
        if tabs.tabViewItems.indices.contains(saved) {
            tabs.selectedTabViewItemIndex = saved
        }

        let window = NSWindow(contentViewController: tabs)
        window.styleMask = [.titled, .closable, .miniaturizable]
        window.toolbarStyle = .preference
        window.isReleasedWhenClosed = false
        // Drawing in sRGB avoids most per-color-space conversion tables, which ColorSync caches for
        // the life of the process (they would outlive the window by several megabytes).
        window.colorSpace = .sRGB
        window.delegate = self
        window.setContentSize(Self.size)
        window.title = tabs.tabViewItems[tabs.selectedTabViewItemIndex].label
        return window
    }

    private func tab(_ view: some View, label: String, symbol: String) -> NSTabViewItem {
        let root = view
            .environment(model)
            .frame(width: Self.size.width, height: Self.size.height)
        let controller = NSHostingController(rootView: root)
        controller.sizingOptions = []
        let item = NSTabViewItem(viewController: controller)
        item.label = label
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        return item
    }

    /// App, Edit and Window menus for while Settings is open. Without an Edit menu, Cmd+C/V/X/A/Z
    /// do nothing in text fields.
    private static func makeMainMenu() -> NSMenu {
        let main = NSMenu()

        let appMenu = NSMenu(title: "Browserer")
        appMenu.addItem(withTitle: "About Browserer", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Hide Browserer", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let hideOthers = appMenu.addItem(withTitle: "Hide Others", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(withTitle: "Show All", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit Browserer", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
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

/// Toolbar tabs that keep the window title in step with the selected tab, like System Settings panes.
private final class TitledTabViewController: NSTabViewController {
    override func tabView(_ tabView: NSTabView, didSelect tabViewItem: NSTabViewItem?) {
        super.tabView(tabView, didSelect: tabViewItem)
        if let label = tabViewItem?.label {
            view.window?.title = label
        }
    }
}
