import AppKit
import BrowsererCore
import BrowsererKit
import SwiftUI

/// The Settings window: an AppKit window with toolbar tabs, each hosting a SwiftUI view.
/// The helper app shows exactly one and quits when it closes.
@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    private static let size = NSSize(width: 660, height: 600)
    private static let selectedTabKey = "SettingsSelectedTab"

    let model: SettingsModel
    private let services: SettingsServices
    private var window: NSWindow?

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
            PickerSettingsView(services: services),
            label: "Picker",
            symbol: "cursorarrow.rays"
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
        services.showTab = { [weak tabs] tab in
            tabs?.selectedTabViewItemIndex = tab.rawValue
        }
        let saved = UserDefaults.standard.integer(forKey: Self.selectedTabKey)
        if tabs.tabViewItems.indices.contains(saved) {
            tabs.selectedTabViewItemIndex = saved
        }

        let window = NSWindow(contentViewController: tabs)
        window.styleMask = [.titled, .closable, .miniaturizable]
        window.toolbarStyle = .preference
        window.isReleasedWhenClosed = false
        window.colorSpace = .sRGB
        window.delegate = self
        window.setContentSize(Self.size)
        tabs.title = tabs.tabViewItems[tabs.selectedTabViewItemIndex].label
        return window
    }

    private func tab(_ view: some View, label: String, symbol: String) -> NSTabViewItem {
        let root = view
            .environment(model)
            .frame(width: Self.size.width, height: Self.size.height)
        let controller = NSHostingController(rootView: root)
        controller.sizingOptions = []
        // The window title follows the content view controller's title, which the tab view
        // controller takes from the selected tab's controller; untitled, the window reads "Untitled".
        controller.title = label
        let item = NSTabViewItem(viewController: controller)
        item.label = label
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        return item
    }
}

/// Toolbar tabs that keep the window title in step with the selected tab, like System Settings panes.
/// The window's title is bound to this controller's title, so set that rather than the window's.
private final class TitledTabViewController: NSTabViewController {
    override func tabView(_ tabView: NSTabView, didSelect tabViewItem: NSTabViewItem?) {
        super.tabView(tabView, didSelect: tabViewItem)
        if let label = tabViewItem?.label {
            title = label
        }
    }
}
