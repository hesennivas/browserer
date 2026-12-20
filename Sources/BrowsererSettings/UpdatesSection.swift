import AppKit
import BrowsererCore
import BrowsererKit
import SwiftUI

/// The Updates section of the General tab. The settings live in config.toml like every other; the
/// app owns the updater, so "Check Now" asks the running app to check and show the result.
struct UpdatesSection: View {
    @Environment(SettingsModel.self) private var model
    @State private var appIsRunning = UpdateCheckRequest.appIsRunning

    private let isSupported = UpdateCheckRequest.appSupportsUpdates
    private let version = AppVersion.display(infoDictionary: Bundle.main.infoDictionary) ?? "unknown"

    var body: some View {
        Section {
            Toggle(isOn: model.binding(\.updates.checkAutomatically)) {
                Text("Check for updates automatically")
                Text("Looks for a new version once a day and sends nothing but the app version.")
            }
            Toggle(isOn: installBinding) {
                Text("Download and install updates automatically")
                Text("Updates install while you are away from your Mac, never while a link is open.")
            }
            .disabled(!model.config.updates.checkAutomatically)

            LabeledContent("Version") {
                HStack(spacing: 12) {
                    Text(version)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                    Button("Check Now") { UpdateCheckRequest.send() }
                        .disabled(!isSupported || !appIsRunning)
                        .help(appIsRunning ? "Check for a new version of browserer now" : "browserer is not running")
                }
            }
        } header: {
            Text("Updates")
        } footer: {
            if !isSupported {
                Text("This build of browserer was made without update signing, so it cannot update itself.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .disabled(!isSupported)
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didLaunchApplicationNotification)) { _ in
            appIsRunning = UpdateCheckRequest.appIsRunning
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didTerminateApplicationNotification)) { _ in
            appIsRunning = UpdateCheckRequest.appIsRunning
        }
    }

    /// Shown off while automatic checks are off, since nothing is downloaded then; the stored value
    /// is kept for when checks come back on.
    private var installBinding: Binding<Bool> {
        Binding(
            get: { model.config.updates.installsAutomatically },
            set: { model.set(\.updates.installAutomatically, $0) }
        )
    }
}

/// Asks the menu bar app, which owns the updater, to check for updates now.
@MainActor
enum UpdateCheckRequest {
    /// The app this helper is bundled in, when it is bundled.
    private static var appBundle: Bundle? {
        Bundle(url: SettingsHelper.mainBundleURL(containing: Bundle.main.bundleURL))
    }

    /// Whether the containing app was built with an update feed and signing key.
    static var appSupportsUpdates: Bool {
        guard let app = appBundle, app.bundleIdentifier == UpdateSupport.appBundleIdentifier else { return false }
        return UpdateSupport.isConfigured(infoDictionary: app.infoDictionary)
    }

    static var appIsRunning: Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: UpdateSupport.appBundleIdentifier).isEmpty
    }

    static func send() {
        // The app shows Sparkle's window: let it take focus from this window.
        NSApp.yieldActivation(toApplicationWithBundleIdentifier: UpdateSupport.appBundleIdentifier)
        DistributedNotificationCenter.default().postNotificationName(
            UpdateSupport.checkRequestNotification,
            object: nil,
            userInfo: nil,
            deliverImmediately: true
        )
    }
}
