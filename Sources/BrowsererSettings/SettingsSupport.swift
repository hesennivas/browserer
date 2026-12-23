import AppKit
import BrowsererCore
import BrowsererKit
import Observation
import SwiftUI

/// The tabs of the Settings window, in order.
enum SettingsTab: Int {
    case general, picker, browsers, rules
}

/// App services the Settings views need besides `SettingsModel`. Lives only while the window is open.
@MainActor
final class SettingsServices {
    let icons: TargetIcons
    let apps = AppCatalog()
    /// Switches the window to another tab.
    var showTab: (SettingsTab) -> Void = { _ in }

    init(iconProvider: (any BrowserIconProviding)?) {
        self.icons = TargetIcons(provider: iconProvider)
    }
}

// MARK: - Bindings

extension SettingsModel {
    /// A binding that writes through `config.update`. Settings bindings are only used on the main
    /// actor, by SwiftUI.
    func binding<Value: Equatable & Sendable>(_ keyPath: WritableKeyPath<AppConfig, Value>) -> Binding<Value> {
        nonisolated(unsafe) let keyPath = keyPath
        return Binding(
            get: { MainActor.assumeIsolated { self.config[keyPath: keyPath] } },
            set: { value in MainActor.assumeIsolated { self.set(keyPath, value) } }
        )
    }
}

// MARK: - Icons

/// App icons and profile avatars for Settings: the registry's pre-rendered icons when it has
/// them, the workspace icon of the app bundle otherwise.
@MainActor
final class TargetIcons {
    private weak var provider: (any BrowserIconProviding)?
    private var cache: [String: NSImage] = [:]

    init(provider: (any BrowserIconProviding)?) {
        self.provider = provider
    }

    func icon(for target: BrowserTarget) -> NSImage {
        if let icon = provider?.icon(for: target.id) { return icon }
        return icon(forAppAt: target.appURL)
    }

    func icon(forAppAt url: URL) -> NSImage {
        if let cached = cache[url.path] { return cached }
        let icon = NSWorkspace.shared.icon(forFile: url.path)
        cache[url.path] = icon
        return icon
    }

    func avatar(for target: BrowserTarget) -> NSImage? {
        target.profile == nil ? nil : provider?.avatar(for: target.id)
    }
}

/// An app icon with the profile badge used by the picker: the avatar picture, or the profile's
/// initial on a stable color.
struct TargetIconView: View {
    let target: BrowserTarget
    let icons: TargetIcons
    var size: CGFloat = 24

    private static let palette: [Color] = [.blue, .purple, .pink, .orange, .teal, .green, .indigo, .brown]

    var body: some View {
        Image(nsImage: icons.icon(for: target))
            .resizable()
            .interpolation(.high)
            .frame(width: size, height: size)
            .overlay(alignment: .bottomTrailing) {
                if let profile = target.profile {
                    badge(for: profile)
                        .frame(width: size * 0.55, height: size * 0.55)
                        .overlay(Circle().strokeBorder(Color(nsColor: .windowBackgroundColor), lineWidth: 1.25))
                        .offset(x: size * 0.12, y: size * 0.12)
                }
            }
            .accessibilityHidden(true)
    }

    @ViewBuilder
    private func badge(for profile: BrowserProfile) -> some View {
        if let avatar = icons.avatar(for: target) {
            Image(nsImage: avatar).resizable().clipShape(Circle())
        } else {
            Circle()
                .fill(Self.palette[ProfileBadge.colorIndex(for: profile.id, count: Self.palette.count)])
                .overlay(
                    Text(ProfileBadge.initial(for: profile.name))
                        .font(.system(size: size * 0.32, weight: .bold))
                        .foregroundStyle(.white)
                )
        }
    }
}

/// `Google Chrome · Work`, with the profile name emphasized, as in the picker.
struct TargetNameView: View {
    let target: BrowserTarget

    var body: some View {
        if let profile = target.profile {
            Text(target.appName) + Text(" \u{00B7} ").foregroundStyle(.tertiary) + Text(profile.name).fontWeight(.medium)
        } else {
            Text(target.appName)
        }
    }
}

// MARK: - Surfaces

extension View {
    /// The background of a picker preview: the same theme-tinted Liquid Glass as the picker's own
    /// (`PickerSurfaceView`), or a plain raised surface before macOS 26.
    @ViewBuilder
    func pickerSurface(in shape: some Shape) -> some View {
        if #available(macOS 26, *) {
            glassEffect(.regular.tint(Color(nsColor: PickerGlass.tint)), in: shape)
        } else {
            background {
                shape.fill(Color(nsColor: .controlBackgroundColor)).shadow(color: .black.opacity(0.18), radius: 5, y: 2)
            }
            .overlay(shape.stroke(Color(nsColor: .separatorColor), lineWidth: 0.5))
        }
    }

    /// What a picker preview floats over. Glass shows what is behind it, so there it has a color.
    @ViewBuilder
    func previewBackdrop(in shape: some Shape) -> some View {
        if #available(macOS 26, *) {
            background(
                LinearGradient(
                    colors: [.accentColor.opacity(0.5), .accentColor.opacity(0.12)],
                    startPoint: .topLeading, endPoint: .bottomTrailing
                ),
                in: shape
            )
        } else {
            background(.quaternary.opacity(0.5), in: shape)
        }
    }

    /// Rounds a bordered list on macOS 26 and later, where every other control is round.
    @ViewBuilder
    func roundedList() -> some View {
        if #available(macOS 26, *) {
            let shape = RoundedRectangle(cornerRadius: 10)
            scrollContentBackground(.hidden)
                .background(Color(nsColor: .controlBackgroundColor))
                .clipShape(shape)
                .overlay(shape.strokeBorder(Color(nsColor: .separatorColor)))
        } else {
            self
        }
    }
}

// MARK: - Apps for the source-app picker

/// Running and installed apps, for choosing a rule's source app. Installed apps are scanned in
/// the background the first time they are needed.
@MainActor
@Observable
final class AppCatalog {
    struct App: Hashable, Identifiable, Sendable {
        let name: String
        let bundleID: String
        let url: URL
        var id: String { bundleID }
    }

    private(set) var installed: [App] = []
    @ObservationIgnored private var isLoading = false

    var running: [App] {
        let apps = NSWorkspace.shared.runningApplications.compactMap { app -> App? in
            guard app.activationPolicy == .regular, let id = app.bundleIdentifier, let url = app.bundleURL else { return nil }
            return App(name: app.localizedName ?? url.deletingPathExtension().lastPathComponent, bundleID: id, url: url)
        }
        return Array(Set(apps)).sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    func name(for bundleID: String) -> String? {
        running.first { $0.bundleID == bundleID }?.name ?? installed.first { $0.bundleID == bundleID }?.name
    }

    func loadInstalledIfNeeded() {
        guard !isLoading, installed.isEmpty else { return }
        isLoading = true
        Task {
            let apps = await Task.detached(priority: .utility) { Self.scanInstalledApps() }.value
            self.installed = apps
            self.isLoading = false
        }
    }

    private nonisolated static func scanInstalledApps() -> [App] {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        let folders = [
            URL(fileURLWithPath: "/Applications"),
            URL(fileURLWithPath: "/Applications/Utilities"),
            URL(fileURLWithPath: "/System/Applications"),
            URL(fileURLWithPath: "/System/Applications/Utilities"),
            home.appendingPathComponent("Applications"),
        ]
        var seen = Set<String>()
        var apps: [App] = []
        for folder in folders {
            let items = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
            for url in items where url.pathExtension == "app" {
                guard let bundle = Bundle(url: url), let id = bundle.bundleIdentifier, seen.insert(id).inserted else { continue }
                let name = (bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
                    ?? (bundle.object(forInfoDictionaryKey: "CFBundleName") as? String)
                    ?? url.deletingPathExtension().lastPathComponent
                apps.append(App(name: name, bundleID: id, url: url))
            }
        }
        return apps.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}

/// A menu button that fills a bundle id field from running or installed apps.
struct AppPickerMenu: View {
    @Binding var bundleID: String
    let catalog: AppCatalog

    var body: some View {
        Menu {
            Button("Any App") { bundleID = "" }
            Divider()
            Section("Running") {
                ForEach(catalog.running) { app in
                    Button(app.name) { bundleID = app.bundleID }
                }
            }
            Menu("Installed") {
                if catalog.installed.isEmpty {
                    Text("Loading...")
                } else {
                    ForEach(catalog.installed) { app in
                        Button(app.name) { bundleID = app.bundleID }
                    }
                }
            }
        } label: {
            Image(systemName: "square.grid.2x2")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Choose an app")
        .accessibilityLabel("Choose an app")
        .onAppear { catalog.loadInstalledIfNeeded() }
    }
}

// MARK: - Status banner

/// Shown at the top of every tab while config.toml is invalid or a change could not be saved.
struct ConfigStatusBanner: View {
    @Environment(SettingsModel.self) private var model
    @State private var openError: String?

    var body: some View {
        VStack(spacing: 8) {
            if let error = model.loadError {
                banner(
                    symbol: "exclamationmark.triangle.fill",
                    tint: .orange,
                    title: "config.toml has an error",
                    detail: "\(error.description). The last valid settings stay in effect until it is fixed."
                ) {
                    Button("Open config.toml") { openError = ConfigFileActions.open(model.fileURL) }
                }
            }
            if let error = model.writeError {
                banner(symbol: "xmark.octagon.fill", tint: .red, title: "Change not saved", detail: error) {
                    Button("Dismiss") { model.dismissWriteError() }
                }
            }
            if let openError {
                Text(openError).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func banner(
        symbol: String,
        tint: Color,
        title: String,
        detail: String,
        @ViewBuilder action: () -> some View
    ) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol)
                .foregroundStyle(tint)
                .font(.title3)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).fontWeight(.semibold)
                Text(detail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            Spacer(minLength: 8)
            action()
        }
        .padding(10)
        .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(tint.opacity(0.35)))
        .accessibilityElement(children: .combine)
    }
}
