import AppKit
import BrowsererCore
import BrowsererKit
import BrowsererUpdateInterface
import os

/// In-app updates, kept off the link path.
///
/// Sparkle lives in Contents/Frameworks/libBrowsererUpdates.dylib, which `start()` loads with
/// dlopen once launch has settled and no link is being handled, so loading Sparkle never delays
/// a picker. This class makes every decision; the library only drives Sparkle (`BRUpdater`).
///
/// config.toml is the source of truth for the two update settings: `apply(_:)` hands them to
/// Sparkle, and a change made in Sparkle's update alert ("Automatically download and install
/// updates in the future") is written back through `saveSettings`, so Settings shows it too.
///
/// Scheduled checks never open a window while the menu bar icon is shown: a found update puts a dot
/// on the icon and an item in the menu (Sparkle's gentle reminders), so an alert never takes focus
/// from the picker. Updates downloaded automatically install while browserer is idle (see
/// `UpdateInstallReadiness`) or when it quits.
@MainActor
final class UpdateController: NSObject {
    /// Called after `status` changed, to refresh the menu bar icon.
    var onStatusChange: (@MainActor () -> Void)?

    private(set) var status: UpdateStatus = .none {
        didSet { if status != oldValue { onStatusChange?() } }
    }

    /// Whether this build has an update feed and signing key. Without them there is no updater.
    let isSupported: Bool

    private static let libraryName = "libBrowsererUpdates.dylib"
    private static let updaterClassName = "BRSparkleUpdater"
    /// After launch, the updater waits this long, and then for any link being handled to finish.
    private static let startDelay: TimeInterval = 2

    private let log = Logger(subsystem: "com.hesennivas.browserer", category: "Updates")
    private let activity: @MainActor () -> AppActivity
    private let canShowReminders: @MainActor () -> Bool
    private let saveSettings: @MainActor (UpdateSettings) -> Void

    private var updater: (any BRUpdater)?
    private var isStarting = false
    private var settings: UpdateSettings?
    private var checkRequestObserver: (any NSObjectProtocol)?
    /// A check asked for before the updater was loaded runs once it is.
    private var checkWhenStarted = false

    /// Set while an automatically downloaded update waits for an idle moment.
    private var installNow: (() -> Void)?
    private var idleTimer: Timer?

    /// - Parameters:
    ///   - activity: what browserer is doing. No update window and no silent install while it is in use.
    ///   - canShowReminders: true while the menu bar icon is shown, so a found update can wait there.
    ///   - saveSettings: writes update settings changed in Sparkle's alert back to config.toml.
    init(
        activity: @escaping @MainActor () -> AppActivity,
        canShowReminders: @escaping @MainActor () -> Bool,
        saveSettings: @escaping @MainActor (UpdateSettings) -> Void
    ) {
        self.activity = activity
        self.canShowReminders = canShowReminders
        self.saveSettings = saveSettings
        self.isSupported = UpdateSupport.isConfigured(infoDictionary: Bundle.main.infoDictionary)
        super.init()
    }

    /// Whether "Check for Updates..." can run now: false while a check or download is under way.
    /// True before the updater has loaded; the check then runs once it has.
    var canCheckForUpdates: Bool {
        guard isSupported else { return false }
        return updater?.canCheckForUpdates ?? true
    }

    // MARK: - Lifecycle

    /// Loads and starts the updater a little after launch, once no link is being handled.
    func start() {
        guard isSupported, updater == nil, !isStarting else { return }
        isStarting = true
        if checkRequestObserver == nil {
            // Settings asks the running app to check; listening costs nothing until it does.
            checkRequestObserver = DistributedNotificationCenter.default().addObserver(
                forName: UpdateSupport.checkRequestNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.checkForUpdates() }
            }
        }
        scheduleLoad(after: Self.startDelay)
    }

    private func scheduleLoad(after delay: TimeInterval) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            if self.activity().isHandlingLink {
                self.scheduleLoad(after: 1)
            } else {
                self.load()
            }
        }
    }

    private func load() {
        defer { isStarting = false }
        guard updater == nil, let updater = Self.makeUpdater(host: self, log: log) else { return }
        // Settings from config.toml go in before the first scheduled check.
        if let settings { push(settings, to: updater) }
        do {
            try updater.start()
        } catch {
            log.error("updater failed to start: \(error.localizedDescription, privacy: .public)")
            return
        }
        self.updater = updater
        if checkWhenStarted {
            checkWhenStarted = false
            checkForUpdates()
        }
    }

    private static func makeUpdater(host: any BRUpdaterHost, log: Logger) -> (any BRUpdater)? {
        guard let frameworks = Bundle.main.privateFrameworksURL else { return nil }
        let path = frameworks.appendingPathComponent(libraryName).path
        // Under the hardened runtime, library validation only admits code signed by the same team.
        guard dlopen(path, RTLD_NOW | RTLD_LOCAL) != nil else {
            let reason = dlerror().map { String(cString: $0) } ?? "unknown error"
            log.error("could not load the updater: \(reason, privacy: .public)")
            return nil
        }
        guard let type = NSClassFromString(updaterClassName) as? any BRUpdater.Type else {
            log.error("the updater library has no \(updaterClassName, privacy: .public)")
            return nil
        }
        return type.init(host: host)
    }

    /// Applies `[updates]` from config.toml. Cheap when unchanged.
    func apply(_ settings: UpdateSettings) {
        guard settings != self.settings else { return }
        self.settings = settings
        if let updater { push(settings, to: updater) }
    }

    private func push(_ settings: UpdateSettings, to updater: any BRUpdater) {
        // Sparkle persists these and resets its schedule on every write: only write changes.
        if updater.automaticallyChecksForUpdates != settings.checkAutomatically {
            updater.automaticallyChecksForUpdates = settings.checkAutomatically
        }
        // While checks are off, the install setting is kept in config.toml only.
        if settings.checkAutomatically, updater.automaticallyDownloadsUpdates != settings.installAutomatically {
            updater.automaticallyDownloadsUpdates = settings.installAutomatically
        }
    }

    // MARK: - Actions

    /// A user-initiated check: shows Sparkle's window with the result, including an update that
    /// is already waiting in the menu.
    func checkForUpdates() {
        guard isSupported else { return }
        guard let updater else {
            // Not loaded yet (a check right after launch): load now and check once started.
            checkWhenStarted = true
            if !isStarting {
                start()
            }
            return
        }
        guard updater.canCheckForUpdates else { return }
        NSApp.activate()
        updater.checkForUpdates()
    }

    /// Installs an automatically downloaded update now and relaunches.
    func installDownloadedUpdate() {
        guard let installNow else { return }
        log.info("installing the downloaded update")
        stopIdleTimer()
        installNow()
    }

    // MARK: - Idle install

    private func startIdleTimer() {
        guard idleTimer == nil else { return }
        let timer = Timer(timeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.installIfIdle() }
        }
        timer.tolerance = 15
        RunLoop.main.add(timer, forMode: .common)
        idleTimer = timer
    }

    private func stopIdleTimer() {
        idleTimer?.invalidate()
        idleTimer = nil
    }

    private func installIfIdle() {
        let readiness = UpdateInstallReadiness(activity: activity(), secondsSinceUserInput: Self.secondsSinceUserInput())
        if readiness.canInstallNow {
            installDownloadedUpdate()
        }
    }

    /// Time since the last input event of any kind in this login session. Reading it needs no
    /// permission and does not observe the events themselves.
    private static func secondsSinceUserInput() -> TimeInterval {
        // kCGAnyInputEventType
        guard let anyInput = CGEventType(rawValue: ~0) else { return 0 }
        return CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: anyInput)
    }
}

// MARK: - BRUpdaterHost

extension UpdateController: BRUpdaterHost {
    /// A scheduled update waits in the menu while the menu bar icon is shown. With the icon hidden,
    /// Sparkle shows its alert, but never while browserer is in use.
    func updaterMayShowScheduledUpdate() -> Bool {
        !canShowReminders() && !activity().isInUse
    }

    func updaterDidFindUpdate(forReminder version: String) {
        log.info("update \(version, privacy: .public) found; waiting in the menu")
        status = .available(version: version)
    }

    func updaterUpdateDidReceiveUserAttention() {
        if status.needsAttention { status = .none }
    }

    func updaterWillFinishUpdateSession() {
        // A downloaded update stays ready until it installs.
        if installNow == nil { status = .none }
    }

    func updaterWillInstallUpdate(onQuit version: String, installNow: @escaping () -> Void) {
        log.info("update \(version, privacy: .public) installs when browserer is idle or quits")
        self.installNow = installNow
        status = .readyToInstall(version: version)
        startIdleTimer()
    }

    func updaterWillRelaunchApplication() {
        stopIdleTimer()
        // The Settings helper runs from inside this bundle, which the update replaces.
        for app in NSRunningApplication.runningApplications(withBundleIdentifier: SettingsHelper.bundleIdentifier) {
            app.terminate()
        }
    }

    /// Sparkle's update alert can turn automatic installs on. Keep config.toml in step.
    func updaterAutomaticallyDownloadsUpdatesDidChange(_ automaticallyDownloadsUpdates: Bool) {
        guard var settings, settings.checkAutomatically,
              automaticallyDownloadsUpdates != settings.installAutomatically
        else { return }
        log.info("automatic installs turned \(automaticallyDownloadsUpdates ? "on" : "off", privacy: .public) in the update alert")
        settings.installAutomatically = automaticallyDownloadsUpdates
        self.settings = settings
        saveSettings(settings)
    }
}
