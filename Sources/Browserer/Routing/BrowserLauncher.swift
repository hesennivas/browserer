import AppKit
import BrowsererCore
import os

/// Opens URLs in the chosen browser target without blocking the main actor.
///
/// Standard opens go through `NSWorkspace.open(_:withApplicationAt:configuration:)`.
/// Private window and profile launches pass family-specific command-line flags through LaunchServices
/// (see `openWithArguments`).
@MainActor
final class BrowserLauncher: BrowserLaunching {
    private let logger = Logger(subsystem: "com.hesennivas.browserer", category: "BrowserLauncher")

    func open(_ url: URL, in target: BrowserTarget, options: LaunchOptions) {
        let family = BrowserFamily.detect(bundleID: target.bundleID)

        if options.privateWindow && !target.canOpenPrivately {
            // The pickers do not offer this. Never fall back to a normal window.
            logger.error("Private windows are not supported for \(target.bundleID, privacy: .public); not opening")
            NSSound.beep()
            return
        }

        if let arguments = family.launchArguments(for: url, profileID: target.profile?.id, options: options) {
            openWithArguments(arguments, url: url, target: target, options: options)
            return
        }

        openViaWorkspace(url: url, target: target, options: options)
    }

    private func openViaWorkspace(url: URL, target: BrowserTarget, options: LaunchOptions) {
        let config = NSWorkspace.OpenConfiguration()
        config.activates = !options.inBackground

        let bundleID = target.bundleID
        let logger = self.logger
        NSWorkspace.shared.open([url], withApplicationAt: target.appURL, configuration: config) { _, error in
            if let error {
                logger.error(
                    "Failed to open URL in \(bundleID, privacy: .public): \(error.localizedDescription, privacy: .public)"
                )
            }
        }
    }

    /// Launches through LaunchServices with command-line arguments, so the browser stays its own
    /// responsible process (permission prompts are attributed to it, not to Browserer).
    ///
    /// A running browser never sees arguments sent to its existing instance, so in that case a new
    /// instance is requested: Chromium and Firefox forward the arguments to the running instance over
    /// their own IPC and the new process exits.
    ///
    /// If LaunchServices fails, `url` is opened normally without the flags so the link is not lost,
    /// unless it was meant for a private window.
    private func openWithArguments(_ arguments: [String], url: URL, target: BrowserTarget, options: LaunchOptions) {
        let config = NSWorkspace.OpenConfiguration()
        config.activates = !options.inBackground
        config.arguments = arguments
        config.createsNewApplicationInstance = NSRunningApplication
            .runningApplications(withBundleIdentifier: target.bundleID)
            .contains { !$0.isTerminated }

        let bundleID = target.bundleID
        let logger = self.logger
        NSWorkspace.shared.openApplication(at: target.appURL, configuration: config) { [weak self] _, error in
            guard let error else { return }
            logger.error(
                "Failed to launch \(bundleID, privacy: .public) with arguments: \(error.localizedDescription, privacy: .public)"
            )
            Task { @MainActor in
                guard !options.privateWindow else {
                    NSSound.beep()
                    return
                }
                self?.openViaWorkspace(url: url, target: target, options: options)
            }
        }
    }
}
