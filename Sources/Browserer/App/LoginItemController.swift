import AppKit
import os
import ServiceManagement

/// Keeps the app's login item (`SMAppService.mainApp`) in line with `general.launch_at_login`.
///
/// config.toml is the source of truth: Settings only edits the file, and this registers or
/// unregisters the app whenever the setting differs from the system's state. macOS may ask the
/// user to approve the login item; until they do, the menu bar offers to open Login Items settings.
@MainActor
final class LoginItemController {
    private let service = SMAppService.mainApp
    private let log = Logger(subsystem: "com.hesennivas.browserer", category: "LoginItem")
    private var wantsLaunchAtLogin: Bool?

    /// True when the setting is on but the user still has to allow the login item in System Settings.
    var needsApproval: Bool {
        wantsLaunchAtLogin == true && service.status == .requiresApproval
    }

    /// Applies the setting. Cheap when it did not change since the last call.
    func apply(launchAtLogin: Bool) {
        guard launchAtLogin != wantsLaunchAtLogin else { return }
        wantsLaunchAtLogin = launchAtLogin
        reconcile()
    }

    func openLoginItemsSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }

    private func reconcile() {
        guard let wantsLaunchAtLogin else { return }
        let status = service.status
        do {
            switch (wantsLaunchAtLogin, status) {
            case (true, .notRegistered), (true, .notFound):
                try service.register()
                log.info("registered login item, status \(self.service.status.rawValue)")
            case (false, .enabled), (false, .requiresApproval):
                try service.unregister()
                log.info("unregistered login item")
            default:
                break
            }
        } catch {
            // Typically a copy of the app outside /Applications. The setting stays as the user chose it.
            log.error("login item \(wantsLaunchAtLogin ? "registration" : "removal", privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
        }
    }
}
