import AppKit
import BrowsererCore
import BrowsererKit
import os

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let log = Logger(subsystem: "com.hesennivas.browserer", category: "launch")

    private var config: (any ConfigProviding)?
    private var browsers: (any BrowserProviding)?
    private var picker: (any PickerPresenting)?
    private var interceptor: (any LinkIntercepting)?
    private var coordinator: LinkCoordinator?
    private var menuBar: MenuBarController?
    /// Created after launch: talking to the login item service is not needed to handle links.
    private var loginItems: LoginItemController?
    /// Created with the menu bar and started once launch has settled: updates are never on the link path.
    private var updates: UpdateController?

    /// Links received before `applicationDidFinishLaunching`, typically the one that cold-launched
    /// the app. They are handled once the browser list is started and the picker is prewarmed.
    private var linksBeforeLaunch: [InterceptedLink] = []
    private var didFinishLaunching = false

    func applicationWillFinishLaunching(_ notification: Notification) {
        // The config is small and needed before the first link: load it synchronously.
        let config = Composition.makeConfigStore()
        config.start()

        let cleaner = Composition.makeCleaner()
        let browsers = Composition.makeBrowserProvider()
        let picker = Composition.makePicker(browsers: browsers)
        let rules = Composition.makeRuleEngine()
        let coordinator = LinkCoordinator(
            browsers: browsers,
            launcher: Composition.makeLauncher(),
            picker: picker,
            history: RecentLinksStore(),
            config: config,
            resolver: Composition.makeShortLinkResolver(),
            cleaner: cleaner,
            route: { [unowned config, unowned browsers] link in
                rules.route(link, config: config.config, targets: browsers.allTargets)
            }
        )
        self.config = config
        self.browsers = browsers
        self.picker = picker
        self.coordinator = coordinator

        // Installed before launch finishes so the URL that cold-launched the app is not missed.
        let interceptor = Composition.makeInterceptor(cleaner: cleaner)
        interceptor.install { [weak self] link in
            self?.receive(link)
        }
        self.interceptor = interceptor

        // Called now with the loaded config, then on every change (Settings, file edits).
        config.addObserver { [weak self] config in
            self?.apply(config)
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        browsers?.start()
        picker?.prewarm()

        didFinishLaunching = true
        let pending = linksBeforeLaunch
        linksBeforeLaunch = []
        for link in pending {
            coordinator?.handle(link)
        }

        // The menu bar is not needed to handle links: install it after the first frame.
        DispatchQueue.main.async { [weak self] in
            self?.installMenuBar()
        }
    }

    /// Launching the app again while it runs (Finder, Spotlight, `open`) opens the menu bar menu,
    /// which is the only UI there is to come back to.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if menuBar == nil { installMenuBar() }
        menuBar?.revealMenu()
        return false
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    // MARK: - Private

    private func apply(_ config: AppConfig) {
        interceptor?.cleansURLs = config.general.stripTrackingParams
        browsers?.apply(config.pickerTargets, extraBundleIDs: Set(config.rules.map(\.target.bundleID)))
        picker?.apply(PickerSettings(
            style: config.general.pickerStyle,
            position: config.general.pickerPosition,
            hotkeys: config.hotkeyMap
        ))
        menuBar?.isStatusItemVisible = config.general.showMenuBarIcon
        loginItems?.apply(launchAtLogin: config.general.launchAtLogin)
        updates?.apply(config.updates)
    }

    private func receive(_ link: InterceptedLink) {
        if didFinishLaunching {
            coordinator?.handle(link)
        } else {
            linksBeforeLaunch.append(link)
        }
    }

    private func installMenuBar() {
        guard menuBar == nil, let coordinator, let browsers, let config else { return }
        let loginItems = LoginItemController()
        let updates = makeUpdateController()
        let menuBar = MenuBarController(
            coordinator: coordinator,
            browsers: browsers,
            config: config,
            loginItems: loginItems,
            updates: updates
        )
        menuBar.isStatusItemVisible = config.config.general.showMenuBarIcon
        updates.onStatusChange = { [weak menuBar] in menuBar?.updateStatusItemImage() }
        updates.apply(config.config.updates)
        self.menuBar = menuBar
        self.updates = updates

        if let uptime = ProcessInfo.processInfo.uptimeSinceProcessStart {
            log.debug("ready \(uptime * 1000, format: .fixed(precision: 1)) ms after process start")
        }

        // Reconciling the login item is an XPC round trip: do it once launch has settled.
        DispatchQueue.main.async { [weak self, weak config] in
            guard let self, let config else { return }
            self.loginItems = loginItems
            loginItems.apply(launchAtLogin: config.config.general.launchAtLogin)
            // Loading the feed is asynchronous; starting the updater only reads its settings.
            self.updates?.start()
        }
    }

    private func makeUpdateController() -> UpdateController {
        UpdateController(
            activity: { [weak self] in self?.activity ?? AppActivity() },
            canShowReminders: { [weak self] in self?.menuBar?.isStatusItemVisible ?? false },
            saveSettings: { [weak self] settings in self?.saveUpdateSettings(settings) }
        )
    }

    /// What browserer is doing, for deciding when an update may interrupt.
    private var activity: AppActivity {
        let isHandlingLink = (coordinator.map { $0.current != nil || $0.pendingCount > 0 } ?? false)
            || (picker?.isVisible ?? false)
        let isSettingsOpen = !NSRunningApplication
            .runningApplications(withBundleIdentifier: SettingsHelper.bundleIdentifier).isEmpty
        return AppActivity(
            isHandlingLink: isHandlingLink,
            isMenuOpen: menuBar?.isMenuOpen ?? false,
            isSettingsOpen: isSettingsOpen
        )
    }

    /// Writes update settings changed in Sparkle's alert back to config.toml, which Settings watches.
    private func saveUpdateSettings(_ settings: UpdateSettings) {
        guard let config, config.config.updates != settings else { return }
        do {
            try config.update { $0.updates = settings }
        } catch {
            log.error("could not save update settings: \(String(describing: error), privacy: .public)")
        }
    }
}

private extension ProcessInfo {
    /// Seconds since this process was created, from the kernel's process start time.
    var uptimeSinceProcessStart: TimeInterval? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, processIdentifier]
        guard sysctl(&mib, u_int(mib.count), &info, &size, nil, 0) == 0 else { return nil }
        let start = info.kp_proc.p_un.__p_starttime
        let started = TimeInterval(start.tv_sec) + TimeInterval(start.tv_usec) / 1_000_000
        return Date().timeIntervalSince1970 - started
    }
}
