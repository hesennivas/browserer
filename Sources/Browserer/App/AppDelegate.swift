import AppKit
import BrowsererCore
import os

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let log = Logger(subsystem: "app.browserer.Browserer", category: "launch")

    private var browsers: (any BrowserProviding)?
    private var picker: (any PickerPresenting)?
    private var interceptor: (any LinkIntercepting)?
    private var coordinator: LinkCoordinator?
    private var menuBar: MenuBarController?

    /// Links received before `applicationDidFinishLaunching`, typically the one that cold-launched
    /// the app. They are handled once the browser list is started and the picker is prewarmed.
    private var linksBeforeLaunch: [InterceptedLink] = []
    private var didFinishLaunching = false

    func applicationWillFinishLaunching(_ notification: Notification) {
        let browsers = Composition.makeBrowserProvider()
        let picker = Composition.makePicker(browsers: browsers)
        let coordinator = LinkCoordinator(
            browsers: browsers,
            launcher: Composition.makeLauncher(),
            picker: picker,
            history: RecentLinksStore(),
            // Wave 2 plugs the rule engine in here.
            route: { _ in nil }
        )
        self.browsers = browsers
        self.picker = picker
        self.coordinator = coordinator

        // Installed before launch finishes so the URL that cold-launched the app is not missed.
        let interceptor = Composition.makeInterceptor(cleaner: Composition.makeCleaner())
        interceptor.install { [weak self] link in
            self?.receive(link)
        }
        self.interceptor = interceptor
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

    private func receive(_ link: InterceptedLink) {
        if didFinishLaunching {
            coordinator?.handle(link)
        } else {
            linksBeforeLaunch.append(link)
        }
    }

    private func installMenuBar() {
        guard menuBar == nil, let coordinator, let browsers else { return }
        let menuBar = MenuBarController(coordinator: coordinator, browsers: browsers)
        // Wave 2 reads `show_menu_bar_icon` from the config here.
        menuBar.isStatusItemVisible = true
        self.menuBar = menuBar

        if let uptime = ProcessInfo.processInfo.uptimeSinceProcessStart {
            log.debug("ready \(uptime * 1000, format: .fixed(precision: 1)) ms after process start")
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
