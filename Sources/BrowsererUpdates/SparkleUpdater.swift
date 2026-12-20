import AppKit
import BrowsererUpdateInterface
import os
import Sparkle

/// Sparkle behind `BRUpdater`, built as libBrowsererUpdates.dylib and loaded by the app after
/// launch. It only translates: when to remind, install or ask is decided by the app's
/// `UpdateController` through `BRUpdaterHost`.
@MainActor
@objc(BRSparkleUpdater)
final class SparkleUpdater: NSObject, BRUpdater {
    private let log = Logger(subsystem: "com.hesennivas.browserer", category: "Updates")
    private weak var host: (any BRUpdaterHost)?
    private var userDriver: SPUStandardUserDriver!
    private var updater: SPUUpdater!
    private let versionDisplay = VersionDisplay()
    private var observation: NSKeyValueObservation?

    init(host: any BRUpdaterHost) {
        self.host = host
        super.init()
        let bundle = Bundle.main
        userDriver = SPUStandardUserDriver(hostBundle: bundle, delegate: self)
        updater = SPUUpdater(hostBundle: bundle, applicationBundle: bundle, userDriver: userDriver, delegate: self)
    }

    func start() throws {
        try updater.start()
        observation = updater.observe(\.automaticallyDownloadsUpdates, options: [.new]) { [weak self] updater, _ in
            MainActor.assumeIsolated {
                self?.host?.updaterAutomaticallyDownloadsUpdatesDidChange(updater.automaticallyDownloadsUpdates)
            }
        }
    }

    var automaticallyChecksForUpdates: Bool {
        get { updater.automaticallyChecksForUpdates }
        set { updater.automaticallyChecksForUpdates = newValue }
    }

    var automaticallyDownloadsUpdates: Bool {
        get { updater.automaticallyDownloadsUpdates }
        set { updater.automaticallyDownloadsUpdates = newValue }
    }

    var canCheckForUpdates: Bool { updater.canCheckForUpdates }

    func checkForUpdates() {
        updater.checkForUpdates()
    }

    fileprivate static func displayVersion(of item: SUAppcastItem) -> String {
        VersionDisplay.display(short: item.displayVersionString, build: item.versionString)
    }
}

// MARK: - SPUUpdaterDelegate

extension SparkleUpdater: SPUUpdaterDelegate {
    /// config.toml decides whether to check: never ask with Sparkle's own prompt.
    func updaterShouldPromptForPermissionToCheck(forUpdates updater: SPUUpdater) -> Bool {
        false
    }

    func updater(
        _ updater: SPUUpdater,
        willInstallUpdateOnQuit item: SUAppcastItem,
        immediateInstallationBlock immediateInstallHandler: @escaping () -> Void
    ) -> Bool {
        guard let host else { return false }
        log.info("update \(item.versionString, privacy: .public) downloaded")
        host.updaterWillInstallUpdate(onQuit: Self.displayVersion(of: item), installNow: immediateInstallHandler)
        return true
    }

    func updaterWillRelaunchApplication(_ updater: SPUUpdater) {
        host?.updaterWillRelaunchApplication()
    }

    func updater(_ updater: SPUUpdater, didAbortWithError error: any Error) {
        log.error("update aborted: \(error.localizedDescription, privacy: .public)")
    }

    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: (any Error)?) {
        guard let error = error as NSError? else { return }
        let isNoUpdate = error.domain == SUSparkleErrorDomain && error.code == Int(SUError.noUpdateError.rawValue)
        if !isNoUpdate {
            log.error("update check failed: \(error.localizedDescription, privacy: .public)")
        }
    }
}

// MARK: - SPUStandardUserDriverDelegate

extension SparkleUpdater: @preconcurrency SPUStandardUserDriverDelegate {
    var supportsGentleScheduledUpdateReminders: Bool { true }

    func standardUserDriverShouldHandleShowingScheduledUpdate(
        _ update: SUAppcastItem,
        andInImmediateFocus immediateFocus: Bool
    ) -> Bool {
        host?.updaterMayShowScheduledUpdate() ?? true
    }

    func standardUserDriverWillHandleShowingUpdate(
        _ handleShowingUpdate: Bool,
        forUpdate update: SUAppcastItem,
        state: SPUUserUpdateState
    ) {
        guard !handleShowingUpdate, !state.userInitiated else { return }
        host?.updaterDidFindUpdate(forReminder: Self.displayVersion(of: update))
    }

    func standardUserDriverDidReceiveUserAttention(forUpdate update: SUAppcastItem) {
        host?.updaterUpdateDidReceiveUserAttention()
    }

    func standardUserDriverWillFinishUpdateSession() {
        host?.updaterWillFinishUpdateSession()
    }

    func standardUserDriverRequestsVersionDisplayer() -> (any SUVersionDisplay)? {
        versionDisplay
    }
}

/// Shows versions in update alerts the way the About panel does, `0.0.1-20261220093015`, instead
/// of the base version alone, which most releases share.
private final class VersionDisplay: NSObject, SUVersionDisplay {
    static func display(short: String, build: String) -> String {
        short.isEmpty || short == build ? build : "\(short)-\(build)"
    }

    func formatUpdateVersion(
        fromUpdate update: SUAppcastItem,
        andBundleDisplayVersion inOutBundleDisplayVersion: AutoreleasingUnsafeMutablePointer<NSString>,
        withBundleVersion bundleVersion: String
    ) -> String {
        inOutBundleDisplayVersion.pointee = Self.display(
            short: inOutBundleDisplayVersion.pointee as String,
            build: bundleVersion
        ) as NSString
        return Self.display(short: update.displayVersionString, build: update.versionString)
    }

    func formatBundleDisplayVersion(
        _ bundleDisplayVersion: String,
        withBundleVersion bundleVersion: String,
        matchingUpdate: SUAppcastItem?
    ) -> String {
        Self.display(short: bundleDisplayVersion, build: bundleVersion)
    }
}
