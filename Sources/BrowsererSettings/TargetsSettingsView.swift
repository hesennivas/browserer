import AppKit
import BrowsererCore
import BrowsererKit
import SwiftUI

struct TargetsSettingsView: View {
    @Environment(SettingsModel.self) private var model
    let services: SettingsServices

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            // Only while there is something to report: an empty banner still adds stack spacing.
            if model.loadError != nil || model.writeError != nil {
                ConfigStatusBanner()
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("Browsers and Apps").font(.headline)
                Text(explanation)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            targetList

            BrowserProfilesSection()

            AppFoldersSection()
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var explanation: String {
        let order = model.config.general.pickerStyle == .donut
            ? "Checked browsers are in the donut, clockwise from the top. Drag to change the order."
            : "Checked browsers are in the picker. Drag to change the order."
        return order + " The others stay available to rules. A hotkey is a single letter or digit 1-9; leave it empty to assign one automatically."
    }

    private var targetList: some View {
        let issues = model.hotkeyIssues
        let effective = model.effectiveHotkeys
        let shown = Set(model.shownTargets.map(\.id))
        return List {
            ForEach(model.targets) { target in
                TargetSettingsRow(
                    target: target,
                    icons: services.icons,
                    isShown: shown.contains(target.id),
                    automaticKey: effective[target.id],
                    issue: issues[target.id],
                    isFirst: target.id == model.targets.first?.id,
                    isLast: target.id == model.targets.last?.id
                )
            }
            .onMove { offsets, destination in
                model.moveTargets(fromOffsets: offsets, toOffset: destination)
            }
        }
        .listStyle(.bordered(alternatesRowBackgrounds: true))
        .roundedList()
        .overlay {
            if model.targets.isEmpty {
                Text("No browsers found").foregroundStyle(.secondary)
            }
        }
        .frame(minHeight: 160, maxHeight: .infinity)
        .accessibilityLabel("Picker targets")
    }
}

private struct TargetSettingsRow: View {
    @Environment(SettingsModel.self) private var model
    let target: BrowserTarget
    let icons: TargetIcons
    let isShown: Bool
    let automaticKey: Character?
    let issue: TargetListEditing.HotkeyIssue?
    let isFirst: Bool
    let isLast: Bool

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "line.3.horizontal")
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)
            TargetIconView(target: target, icons: icons, size: 24)
            VStack(alignment: .leading, spacing: 1) {
                TargetNameView(target: target)
                Text(target.kind == .nativeApp ? "\(target.bundleID) (app)" : target.bundleID)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let issue {
                    Label(issue.description, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.red)
                        .labelStyle(.titleAndIcon)
                }
            }
            .opacity(isShown || target.kind == .nativeApp ? 1 : 0.55)
            Spacer(minLength: 8)
            if target.kind == .browser {
                HotkeyField(target: target, automaticKey: automaticKey, hasIssue: issue != nil)
                    .disabled(!isShown)
                Toggle("Show in picker", isOn: Binding(
                    get: { isShown },
                    set: { model.setShown($0, for: target.id) }
                ))
                .toggleStyle(.checkbox)
                .labelsHidden()
                .disabled(!model.canChangeShown(target.id))
                .help(isShown ? "In the picker" : "Not in the picker")
                .accessibilityLabel("Show \(target.displayName) in picker")
            } else {
                // Only rules and hand-offs open native apps; the picker never lists them.
                Text("Rules only").font(.callout).foregroundStyle(.tertiary)
            }
        }
        .padding(.vertical, 2)
        .contextMenu {
            Button("Move Up") { model.moveTarget(target.id, by: -1) }.disabled(isFirst)
            Button("Move Down") { model.moveTarget(target.id, by: 1) }.disabled(isLast)
            if target.kind == .browser {
                Divider()
                Button(isShown ? "Remove from Picker" : "Add to Picker") { model.setShown(!isShown, for: target.id) }
                    .disabled(!model.canChangeShown(target.id))
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(target.displayName)
        .accessibilityAction(named: "Move up") { model.moveTarget(target.id, by: -1) }
        .accessibilityAction(named: "Move down") { model.moveTarget(target.id, by: 1) }
    }
}

/// A one-character field for a target's hotkey. Typing replaces the key; deleting it returns
/// the target to automatic assignment, whose key is shown as the placeholder.
private struct HotkeyField: View {
    @Environment(SettingsModel.self) private var model
    let target: BrowserTarget
    let automaticKey: Character?
    let hasIssue: Bool

    @State private var text = ""
    @State private var isInvalid = false

    var body: some View {
        let configured = model.configuredHotkey(for: target.id)
        TextField(
            "Hotkey",
            text: $text,
            prompt: Text(automaticKey.map { String($0).uppercased() } ?? "")
        )
        .labelsHidden()
        .multilineTextAlignment(.center)
        .font(.body.monospaced())
        .frame(width: 34)
        .overlay(
            RoundedRectangle(cornerRadius: 5)
                .strokeBorder(Color.red, lineWidth: isInvalid || hasIssue ? 1 : 0)
        )
        .help(isInvalid ? "Use a single letter or a digit 1-9" : "Hotkey; empty assigns one automatically")
        .accessibilityLabel("Hotkey for \(target.displayName)")
        .accessibilityValue(text.isEmpty ? "automatic \(automaticKey.map { String($0).uppercased() } ?? "none")" : text)
        .onAppear { text = configured.uppercased() }
        .onChange(of: configured) { _, newValue in
            // Edits made elsewhere (config.toml) show up here unless they match what was typed.
            if newValue.lowercased() != text.lowercased() { text = newValue.uppercased() }
        }
        .onChange(of: text) { _, newValue in
            // Single key: the last character typed replaces the previous one.
            if newValue.count > 1, let last = newValue.last {
                text = String(last).uppercased()
                return
            }
            if newValue != newValue.uppercased() {
                text = newValue.uppercased()
                return
            }
            isInvalid = !model.setHotkey(newValue, for: target.id)
        }
    }
}

/// The opt-in for per-profile targets, and what to do when macOS blocks reading them.
private struct BrowserProfilesSection: View {
    @Environment(SettingsModel.self) private var model

    /// Privacy & Security > Files & Folders, where macOS lists access to other apps' data.
    private static let filesAndFoldersURL = URL(
        string: "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders"
    )!

    var body: some View {
        let blocked = model.config.targets.browserProfiles ? model.blockedProfileApps : []
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Browser Profiles").font(.headline)
                    Text("List every Chrome, Edge, Brave or Firefox profile on its own. Needs macOS permission.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Toggle("Browser Profiles", isOn: model.binding(\.targets.browserProfiles))
                    .toggleStyle(.switch)
                    // The size of the switches in the other tabs' forms.
                    .controlSize(.mini)
                    .labelsHidden()
            }
            if !blocked.isEmpty {
                HStack(alignment: .center, spacing: 12) {
                    Label {
                        Text("macOS is blocking \(blocked.formatted(.list(type: .and))). In Files & Folders, expand browserer and turn \(blocked.count == 1 ? "it" : "them") on.")
                            .fixedSize(horizontal: false, vertical: true)
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
                    }
                    .font(.callout)
                    Spacer(minLength: 0)
                    Button("Open Files & Folders") {
                        NSWorkspace.shared.open(Self.filesAndFoldersURL)
                    }
                }
            }
        }
    }
}

private struct AppFoldersSection: View {
    @Environment(SettingsModel.self) private var model
    @State private var selection: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Extra App Folders").font(.headline)
            Text("Apps in these folders are found in addition to the ones macOS knows about.")
                .font(.callout)
                .foregroundStyle(.secondary)
            List(model.config.targets.appFolders, id: \.self, selection: $selection) { folder in
                Label(folder, systemImage: "folder")
            }
            .listStyle(.bordered)
            .roundedList()
            .frame(height: 76)
            .onDeleteCommand { removeSelected() }
            .accessibilityLabel("Extra app folders")
            HStack(spacing: 0) {
                Button {
                    addFolders()
                } label: {
                    Image(systemName: "plus").frame(width: 22, height: 18)
                }
                .accessibilityLabel("Add folder")
                Button {
                    removeSelected()
                } label: {
                    Image(systemName: "minus").frame(width: 22, height: 18)
                }
                .disabled(selection == nil)
                .accessibilityLabel("Remove selected folder")
            }
            .buttonStyle(.borderless)
        }
    }

    private func removeSelected() {
        guard let selection else { return }
        model.removeAppFolder(selection)
        self.selection = nil
    }

    private func addFolders() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Add"
        panel.message = "Choose folders that contain apps"
        guard panel.runModal() == .OK else { return }
        for url in panel.urls {
            model.addAppFolder(url.path)
        }
    }
}
