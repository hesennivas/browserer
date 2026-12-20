import AppKit
import BrowsererCore
import BrowsererKit
import SwiftUI

struct GeneralSettingsView: View {
    @Environment(SettingsModel.self) private var model
    @Environment(\.colorScheme) private var colorScheme
    @State private var fileMessage: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                if let wordmark = NSImage(named: "Wordmark") {
                    Image(nsImage: wordmark)
                        .renderingMode(.template)
                        .foregroundStyle(colorScheme == .dark ? Color.white : Color.black)
                        .accessibilityLabel("browserer")
                } else {
                    // A bare SwiftPM executable has no bundled artwork.
                    Text("browserer").font(.system(size: 22, weight: .semibold, design: .monospaced))
                }
                Spacer()
                Button("About browserer") { AboutPanel.show() }
            }
            .padding(.horizontal, 20)
            .padding(.top, 20)

            preferences
        }
    }

    private var preferences: some View {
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
                    Text("When hidden, open browserer again from Finder or Spotlight to reach its menu.")
                }
                Toggle(isOn: model.binding(\.general.launchAtLogin)) {
                    Text("Open at login")
                    Text("browserer adds itself to Login Items. If macOS asks you to allow it, choose Allow browserer to Open at Login in the browserer menu.")
                }
            }

            UpdatesSection()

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
