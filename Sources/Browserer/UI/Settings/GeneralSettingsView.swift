import AppKit
import BrowsererCore
import Combine
import Observation
import ServiceManagement
import SwiftUI

struct GeneralSettingsView: View {
    @Environment(SettingsModel.self) private var model
    @State private var loginItem = LoginItemModel()
    @State private var fileMessage: String?

    var body: some View {
        Form {
            if model.loadError != nil || model.writeError != nil {
                Section {
                    ConfigStatusBanner()
                }
            }

            Section("Picker") {
                Picker("Position", selection: model.binding(\.general.pickerPosition)) {
                    Text("At the pointer").tag(PickerPosition.cursor)
                    Text("Center of the screen").tag(PickerPosition.center)
                }
                Picker(selection: model.binding(\.general.forcePickerModifier)) {
                    Text("None").tag(ModifierKey?.none)
                    Divider()
                    ForEach(ModifierKey.allCases, id: \.self) { key in
                        Text(Self.name(of: key)).tag(ModifierKey?.some(key))
                    }
                } label: {
                    Text("Always show the picker while holding")
                    Text("Hold this key when clicking a link to skip your rules and choose a browser.")
                }
            }

            Section("Links") {
                Toggle(isOn: model.binding(\.general.stripTrackingParams)) {
                    Text("Remove tracking parameters")
                    Text("Strips utm_source, fbclid and similar parameters before a link opens.")
                }
                Toggle(isOn: model.binding(\.general.unshortenLinks)) {
                    Text("Expand short links")
                    Text("Shows where bit.ly and similar links lead while the picker is open.")
                }
                Toggle(isOn: model.binding(\.general.nativeAppHandoff)) {
                    Text("Open meeting and design links in their apps")
                    Text("Zoom, Figma and similar links open in the installed app, after your own rules.")
                }
            }

            Section("App") {
                Toggle(isOn: model.binding(\.general.showMenuBarIcon)) {
                    Text("Show menu bar icon")
                    Text("When hidden, open Browserer again from Finder or Spotlight to reach its menu.")
                }
                LaunchAtLoginRow(loginItem: loginItem)
            }

            Section("Configuration File") {
                LabeledContent("Location") {
                    Text(ConfigFileActions.abbreviated(model.fileURL))
                        .textSelection(.enabled)
                        .foregroundStyle(.secondary)
                }
                HStack {
                    Button("Open config.toml") { fileMessage = ConfigFileActions.open(model.fileURL) }
                    Button("Reveal in Finder") { fileMessage = ConfigFileActions.reveal(model.fileURL) }
                    if let fileMessage {
                        Text(fileMessage).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onChange(of: loginItem.isEnabled) { _, enabled in
            // Mirror the real state into the file so it documents what is set up.
            model.set(\.general.launchAtLogin, enabled)
        }
    }

    static func name(of key: ModifierKey) -> String {
        switch key {
        case .shift: "Shift"
        case .control: "Control"
        case .option: "Option"
        case .command: "Command"
        case .function: "Fn"
        }
    }
}

/// Launch at login through `SMAppService.mainApp`, showing the system's real state, including
/// when the user has to approve the login item in System Settings.
@MainActor
@Observable
final class LoginItemModel {
    private(set) var status: SMAppService.Status = SMAppService.mainApp.status
    private(set) var error: String?

    var isEnabled: Bool { status == .enabled || status == .requiresApproval }

    func refresh() {
        let current = SMAppService.mainApp.status
        if current != status { status = current }
    }

    func setEnabled(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            error = nil
        } catch {
            self.error = (error as NSError).localizedDescription
        }
        refresh()
    }

    func openLoginItemsSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }
}

private struct LaunchAtLoginRow: View {
    let loginItem: LoginItemModel

    var body: some View {
        Toggle(isOn: Binding(get: { loginItem.isEnabled }, set: { loginItem.setEnabled($0) })) {
            Text("Open at login")
            if let detail {
                Text(detail)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            // The user may have approved or removed the login item in System Settings meanwhile.
            loginItem.refresh()
        }
        if loginItem.status == .requiresApproval {
            HStack {
                Image(systemName: "exclamationmark.circle.fill")
                    .foregroundStyle(.orange)
                    .accessibilityHidden(true)
                Text("Allow Browserer in System Settings to finish turning this on.")
                    .font(.callout)
                Spacer()
                Button("Open Login Items Settings") { loginItem.openLoginItemsSettings() }
            }
            .accessibilityElement(children: .combine)
        }
        if let error = loginItem.error {
            Text(error)
                .font(.callout)
                .foregroundStyle(.red)
        }
    }

    private var detail: String? {
        switch loginItem.status {
        case .enabled: nil
        case .requiresApproval: "Waiting for approval in System Settings."
        case .notFound: "Unavailable for this copy of Browserer. Move it to the Applications folder."
        case .notRegistered: nil
        @unknown default: nil
        }
    }
}
