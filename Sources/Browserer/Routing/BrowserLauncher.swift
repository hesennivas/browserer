import AppKit
import BrowsererCore
import os

/// Opens URLs in the chosen browser target without blocking the main actor.
///
/// Standard opens go through `NSWorkspace.open(_:withApplicationAt:configuration:)`.
/// Private window and profile launches spawn the browser's executable directly with family-specific
/// CLI flags so already-running Chromium and Firefox instances honor them.
@MainActor
final class BrowserLauncher: BrowserLaunching {
    private let logger = Logger(subsystem: "app.browserer.Browserer", category: "BrowserLauncher")

    func open(_ url: URL, in target: BrowserTarget, options: LaunchOptions) {
        let family = BrowserFamily.detect(bundleID: target.bundleID)

        if options.privateWindow && !family.supportsPrivateWindowFlag {
            logger.notice(
                "Private window flag is not supported for \(target.bundleID, privacy: .public); opening normally"
            )
        }

        if let arguments = family.launchArguments(for: url, profileID: target.profile?.id, options: options) {
            launchDirectProcess(url: url, target: target, arguments: arguments, options: options)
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

    private func launchDirectProcess(
        url: URL,
        target: BrowserTarget,
        arguments: [String],
        options: LaunchOptions
    ) {
        let appURL = target.appURL
        let bundleID = target.bundleID
        let logger = self.logger

        Task.detached(priority: .userInitiated) {
            guard let executableURL = Bundle(url: appURL)?.executableURL else {
                logger.error(
                    "Could not resolve executable for \(bundleID, privacy: .public); falling back to NSWorkspace"
                )
                await MainActor.run { [weak self] in
                    self?.openViaWorkspace(url: url, target: target, options: options)
                }
                return
            }

            let process = Process()
            process.executableURL = executableURL
            process.arguments = arguments
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice

            do {
                try process.run()
            } catch {
                logger.error(
                    "Direct process launch failed for \(bundleID, privacy: .public): \(error.localizedDescription, privacy: .public)"
                )
            }
        }
    }
}
