import Foundation
import Testing
@testable import BrowsererCore

@Suite("ConfigStore")
@MainActor
struct ConfigStoreTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("browserer-config-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test func resolvesXDGAndDefaultPaths() {
        let home = URL(fileURLWithPath: "/Users/tester", isDirectory: true)

        let defaultURL = ConfigStore.defaultFileURL(environment: [:], homeDirectory: home)
        #expect(defaultURL.path == "/Users/tester/.config/browserer/config.toml")

        let xdgURL = ConfigStore.defaultFileURL(
            environment: ["XDG_CONFIG_HOME": "/tmp/custom-xdg"],
            homeDirectory: home
        )
        #expect(xdgURL.path == "/tmp/custom-xdg/browserer/config.toml")

        let emptyXDG = ConfigStore.defaultFileURL(
            environment: ["XDG_CONFIG_HOME": "   "],
            homeDirectory: home
        )
        #expect(emptyXDG.path == "/Users/tester/.config/browserer/config.toml")
    }

    @Test func createsCommentedDefaultWhenMissing() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("nested/config.toml")
        let store = ConfigStore(fileURL: fileURL, debounceInterval: 0.05)
        defer { store.stop() }

        store.start()
        #expect(FileManager.default.fileExists(atPath: fileURL.path))
        #expect(store.config == AppConfig())
        #expect(store.loadError == nil)

        let text = try String(contentsOf: fileURL, encoding: .utf8)
        #expect(text.contains("# picker_position"))
        #expect(text.contains("# force_picker_modifier"))
    }

    @Test func updateRewritesCanonicallyAndRoundTrips() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("config.toml")
        let store = ConfigStore(fileURL: fileURL, debounceInterval: 0.05)
        defer { store.stop() }

        var observed: [AppConfig] = []
        store.addObserver { observed.append($0) }
        store.start()

        try store.update { config in
            config.general.pickerPosition = .center
            config.general.forcePickerModifier = nil
            config.hotkeys["com.google.Chrome::Profile 1"] = "w"
            config.targets.hidden = ["com.microsoft.edgemac"]
            config.general.pickerStyle = .donut
            config.targets.onlySelected = true
            config.targets.selected = ["com.apple.Safari", "com.google.Chrome::Profile 1"]
            config.rules.append(RoutingRule(name: "GitHub", host: "*.github.com", target: "com.google.Chrome::Profile 1"))
        }

        #expect(store.loadError == nil)
        #expect(store.config.general.pickerPosition == .center)
        #expect(store.config.general.forcePickerModifier == nil)
        #expect(observed.last == store.config)

        // Fresh store reads the exact same config back.
        let reloaded = ConfigStore(fileURL: fileURL, debounceInterval: 0.05)
        defer { reloaded.stop() }
        reloaded.start()
        #expect(reloaded.config == store.config)
        #expect(reloaded.loadError == nil)
    }

    @Test func appendRulePreservesCommentsAndLayout() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("config.toml")
        let initial = """
        # My custom header comment
        [general]
        picker_position = "center" # inline note

        # Favorite browser shortcuts
        [hotkeys]
        "com.apple.Safari" = "s"
        """
        try initial.write(to: fileURL, atomically: true, encoding: .utf8)

        let store = ConfigStore(fileURL: fileURL, debounceInterval: 0.05)
        defer { store.stop() }
        store.start()

        let rule = RoutingRule(name: "example.com -> Safari", host: "example.com", target: "com.apple.Safari")
        try store.appendRule(rule)

        let after = try String(contentsOf: fileURL, encoding: .utf8)
        #expect(after.contains("# My custom header comment"))
        #expect(after.contains("# inline note"))
        #expect(after.contains("# Favorite browser shortcuts"))
        #expect(after.contains("[[rules]]"))
        #expect(after.contains(#"host = "example.com""#))
        #expect(store.config.rules == [rule])
        #expect(store.loadError == nil)
    }

    @Test func appendRuleFallsBackToCanonicalWhenRulesIsInlineArray() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("config.toml")
        let inlineRules = """
        rules = [{ name = "One", host = "a.com", target = "com.apple.Safari" }]
        """
        try inlineRules.write(to: fileURL, atomically: true, encoding: .utf8)

        let store = ConfigStore(fileURL: fileURL, debounceInterval: 0.05)
        defer { store.stop() }
        store.start()

        let second = RoutingRule(name: "Two", host: "b.com", target: "com.google.Chrome")
        try store.appendRule(second)

        #expect(store.config.rules.count == 2)
        #expect(store.config.rules[1] == second)
        #expect(store.loadError == nil)

        let text = try String(contentsOf: fileURL, encoding: .utf8)
        #expect(text.contains("[general]"))
        #expect(text.contains("[[rules]]"))
    }

    @Test func keepsLastGoodConfigOnInvalidEditAndRecoversOnValidAtomicSave() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("config.toml")
        let validInitial = """
        [general]
        picker_position = "center"
        """
        try validInitial.write(to: fileURL, atomically: true, encoding: .utf8)

        let store = ConfigStore(fileURL: fileURL, debounceInterval: 0.05)
        defer { store.stop() }

        var notifications = 0
        store.addObserver { _ in notifications += 1 }
        store.start()

        #expect(store.config.general.pickerPosition == .center)
        #expect(store.loadError == nil)

        // Write an invalid file atomically (simulating an editor save by rename).
        let invalid = """
        [general]
        picker_position = "center"
        show_menu_bar_icon = "not-a-bool"
        """
        try invalid.write(to: fileURL, atomically: true, encoding: .utf8)

        for _ in 0..<80 where store.loadError == nil {
            try await Task.sleep(for: .milliseconds(25))
        }

        let err = try #require(store.loadError)
        #expect(err.line == 3)
        #expect(err.message.contains("show_menu_bar_icon"))
        // Last good config stays active.
        #expect(store.config.general.pickerPosition == .center)

        // Writes are refused while the file is invalid, so the user's broken edit is never overwritten.
        #expect(throws: ConfigLoadError.self) { try store.update { $0.general.unshortenLinks = false } }
        #expect(throws: ConfigLoadError.self) {
            try store.appendRule(RoutingRule(name: "x", host: "example.com", target: "com.apple.Safari"))
        }
        #expect(try String(contentsOf: fileURL, encoding: .utf8) == invalid)

        // Now save a valid edit atomically.
        let recovered = """
        [general]
        picker_position = "cursor"
        show_menu_bar_icon = false
        """
        try recovered.write(to: fileURL, atomically: true, encoding: .utf8)

        for _ in 0..<80 where store.loadError != nil {
            try await Task.sleep(for: .milliseconds(25))
        }

        #expect(store.loadError == nil)
        #expect(store.config.general.pickerPosition == .cursor)
        #expect(store.config.general.showMenuBarIcon == false)
        #expect(notifications >= 3)
    }

    @Test func ignoresOwnWritesWithoutExtraObserverNotification() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("config.toml")
        let store = ConfigStore(fileURL: fileURL, debounceInterval: 0.05)
        defer { store.stop() }
        store.start()

        var notifications = 0
        store.addObserver { _ in notifications += 1 }
        #expect(notifications == 1)

        try store.update { $0.general.launchAtLogin = true }
        #expect(notifications == 2)

        // Wait past debounce interval to make sure the watcher ignores our own write.
        try await Task.sleep(for: .milliseconds(250))
        #expect(notifications == 2)
    }

    // MARK: - Two processes on one file (the app and its Settings helper)

    @Test func otherStoreWritesAndThisOneReloadsWithoutLooping() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("config.toml")
        let app = ConfigStore(fileURL: fileURL, debounceInterval: 0.05)
        let helper = ConfigStore(fileURL: fileURL, debounceInterval: 0.05)
        defer {
            app.stop()
            helper.stop()
        }
        app.start()
        helper.start()

        var appNotifications = 0
        var helperNotifications = 0
        app.addObserver { _ in appNotifications += 1 }
        helper.addObserver { _ in helperNotifications += 1 }

        try helper.update { $0.general.pickerPosition = .center }
        let written = try Data(contentsOf: fileURL)

        for _ in 0..<80 where app.config.general.pickerPosition != .center {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(app.config.general.pickerPosition == .center)

        // Let both watchers settle: neither store reacts to the other's reload or its own write.
        try await Task.sleep(for: .milliseconds(300))
        #expect(appNotifications == 2)
        #expect(helperNotifications == 2)
        #expect(try Data(contentsOf: fileURL) == written)
        #expect(app.config == helper.config)
    }

    @Test func staleStoreTakesInTheOtherWriteBeforeWriting() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("config.toml")
        // A long debounce stands in for a watcher that has not fired yet.
        let app = ConfigStore(fileURL: fileURL, debounceInterval: 60)
        let helper = ConfigStore(fileURL: fileURL, debounceInterval: 60)
        defer {
            app.stop()
            helper.stop()
        }
        app.start()
        helper.start()

        let rule = RoutingRule(name: "Docs", host: "docs.example.com", target: "com.apple.Safari")
        try app.appendRule(rule)
        #expect(helper.config.rules.isEmpty)

        try helper.update { $0.general.showMenuBarIcon = false }

        #expect(helper.config.rules == [rule])
        let onDisk = try TOMLDecoder().decode(AppConfig.self, from: String(contentsOf: fileURL, encoding: .utf8))
        #expect(onDisk.rules == [rule])
        #expect(onDisk.general.showMenuBarIcon == false)
    }

    @Test func staleStoreRefusesToWriteOverAnInvalidFile() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("config.toml")
        let store = ConfigStore(fileURL: fileURL, debounceInterval: 60)
        defer { store.stop() }
        store.start()

        let invalid = "[general]\nshow_menu_bar_icon = \"nope\"\n"
        try invalid.write(to: fileURL, atomically: true, encoding: .utf8)

        #expect(throws: ConfigLoadError.self) { try store.update { $0.general.unshortenLinks = false } }
        #expect(store.loadError != nil)
        #expect(try String(contentsOf: fileURL, encoding: .utf8) == invalid)
    }
}
