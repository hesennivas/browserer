import Darwin
import Foundation
import os

/// Owns `config.toml`: loads synchronously at startup, watches the directory for external saves,
/// ignores its own writes, keeps the last good configuration on parse errors, and writes atomically.
///
/// Several stores may own the same file (the app and its Settings helper each run one). Every write
/// first takes in what is on disk, so a store whose watcher has not fired yet never overwrites
/// another writer's change with its stale copy.
@MainActor
public final class ConfigStore: ConfigProviding {
    public private(set) var config: AppConfig = AppConfig()
    public private(set) var loadError: ConfigLoadError?
    public let fileURL: URL

    private let decoder = TOMLDecoder()
    private let debounceInterval: TimeInterval
    private let logger = Logger(subsystem: "com.hesennivas.browserer", category: "ConfigStore")

    private var observers: [@MainActor (AppConfig) -> Void] = []
    private var lastKnownData: Data?
    private var watcher: ConfigDirectoryWatcher?
    private var isStarted = false

    /// Resolves `$XDG_CONFIG_HOME/browserer/config.toml` or defaults to `~/.config/browserer/config.toml`.
    public static func defaultFileURL(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL {
        if let rawXDG = environment["XDG_CONFIG_HOME"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawXDG.isEmpty
        {
            let expanded: String
            if rawXDG == "~" {
                expanded = homeDirectory.path
            } else if rawXDG.hasPrefix("~/") {
                expanded = homeDirectory.appendingPathComponent(String(rawXDG.dropFirst(2))).path
            } else {
                expanded = rawXDG
            }
            return URL(fileURLWithPath: expanded, isDirectory: true)
                .appendingPathComponent("browserer", isDirectory: true)
                .appendingPathComponent("config.toml", isDirectory: false)
        }

        return homeDirectory
            .appendingPathComponent(".config", isDirectory: true)
            .appendingPathComponent("browserer", isDirectory: true)
            .appendingPathComponent("config.toml", isDirectory: false)
    }

    public init(
        fileURL: URL = ConfigStore.defaultFileURL(),
        debounceInterval: TimeInterval = 0.15
    ) {
        self.fileURL = fileURL
        self.debounceInterval = debounceInterval
    }

    public func addObserver(_ observer: @escaping @MainActor (AppConfig) -> Void) {
        observers.append(observer)
        observer(config)
    }

    public func start() {
        guard !isStarted else { return }
        isStarted = true

        loadInitialSynchronously()
        startWatcher()
    }

    public func stop() {
        watcher?.stop()
        watcher = nil
        isStarted = false
    }

    public func update(_ change: (inout AppConfig) -> Void) throws {
        catchUpWithDisk()
        // The file on disk has the user's unsaved-to-us edits; never overwrite it with the last good config.
        if let loadError { throw loadError }
        var updated = config
        change(&updated)

        let serialized = TOMLWriter.write(updated)
        let data = Data(serialized.utf8)
        try writeAtomically(data)

        let changed = updated != config || loadError != nil
        config = updated
        loadError = nil
        lastKnownData = data

        if changed {
            notifyObservers()
        }
    }

    public func appendRule(_ rule: RoutingRule) throws {
        catchUpWithDisk()
        if let loadError { throw loadError }
        let existingText: String
        if FileManager.default.fileExists(atPath: fileURL.path),
           let data = try? Data(contentsOf: fileURL),
           let text = String(data: data, encoding: .utf8)
        {
            existingText = text
        } else {
            try update { $0.rules.append(rule) }
            return
        }

        let block = TOMLWriter.formatRuleBlock(rule)
        let separator: String
        if existingText.isEmpty {
            separator = ""
        } else if existingText.hasSuffix("\n\n") {
            separator = ""
        } else if existingText.hasSuffix("\n") {
            separator = "\n"
        } else {
            separator = "\n\n"
        }

        let candidateText = existingText + separator + block + "\n"

        // Verify the textual append still parses cleanly and includes the new rule.
        if let decoded = try? decoder.decode(AppConfig.self, from: candidateText),
           decoded.rules.last == rule
        {
            let data = Data(candidateText.utf8)
            try writeAtomically(data)

            let changed = decoded != config || loadError != nil
            config = decoded
            loadError = nil
            lastKnownData = data

            if changed {
                notifyObservers()
            }
            return
        }

        // Fall back to a canonical rewrite when textual append cannot be parsed (e.g. inline rules array).
        try update { $0.rules.append(rule) }
    }

    // MARK: - Loading & Reloading

    private func loadInitialSynchronously() {
        let fm = FileManager.default
        if !fm.fileExists(atPath: fileURL.path) {
            let template = TOMLWriter.defaultTemplate() + "\n"
            let data = Data(template.utf8)
            do {
                try writeAtomically(data)
                lastKnownData = data
            } catch {
                logger.error("Failed to create default config.toml: \(error.localizedDescription, privacy: .public)")
            }
            config = AppConfig()
            loadError = nil
            notifyObservers()
            return
        }

        reloadFromDisk(forceNotify: true)
    }

    /// Reloads now if the file changed since this store last read or wrote it, rather than waiting
    /// for the watcher. Observers are notified as for any reload.
    private func catchUpWithDisk() {
        guard isStarted else { return }
        reloadFromDisk()
    }

    private func reloadFromDisk(forceNotify: Bool = false) {
        let data: Data
        do {
            data = try Data(contentsOf: fileURL)
        } catch {
            // If the file disappeared transiently during an atomic save, wait for the next event.
            return
        }

        if !forceNotify, data == lastKnownData {
            return
        }
        lastKnownData = data

        guard let text = String(data: data, encoding: .utf8) else {
            let newError = ConfigLoadError(message: "file is not valid UTF-8", line: nil)
            let changed = loadError != newError
            loadError = newError
            if changed || forceNotify {
                notifyObservers()
            }
            return
        }

        do {
            let decoded = try decoder.decode(AppConfig.self, from: text)
            let changed = decoded != config || loadError != nil
            config = decoded
            loadError = nil
            if changed || forceNotify {
                notifyObservers()
            }
        } catch let error as ConfigLoadError {
            let changed = loadError != error
            loadError = error
            logger.warning("Invalid config.toml: \(error.description, privacy: .public)")
            if changed || forceNotify {
                notifyObservers()
            }
        } catch {
            let wrapped = ConfigLoadError(message: error.localizedDescription, line: nil)
            let changed = loadError != wrapped
            loadError = wrapped
            if changed || forceNotify {
                notifyObservers()
            }
        }
    }

    private func writeAtomically(_ data: Data) throws {
        let directory = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: fileURL, options: [.atomic])
    }

    private func notifyObservers() {
        for observer in observers {
            observer(config)
        }
    }

    // MARK: - Watching

    private func startWatcher() {
        let directory = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let newWatcher = ConfigDirectoryWatcher(
            directory: directory,
            fileURL: fileURL,
            debounceInterval: debounceInterval
        ) { [weak self] in
            Task { @MainActor [weak self] in
                self?.reloadFromDisk()
            }
        }
        newWatcher.start()
        watcher = newWatcher
    }
}

// MARK: - Directory & File Watcher (pure Darwin DispatchSource)

/// Watches both the config directory (for atomic rename saves) and the config file itself
/// (for in-place edits), invoking a debounced callback on changes.
private final class ConfigDirectoryWatcher: @unchecked Sendable {
    private let directory: URL
    private let fileURL: URL
    private let debounceInterval: TimeInterval
    private let onEvent: @Sendable () -> Void
    private let queue = DispatchQueue(label: "com.hesennivas.browserer.ConfigStore.watch", qos: .utility)

    private var dirSource: (any DispatchSourceFileSystemObject)?
    private var fileSource: (any DispatchSourceFileSystemObject)?
    private var debounceWork: DispatchWorkItem?
    private var stopped = false

    init(
        directory: URL,
        fileURL: URL,
        debounceInterval: TimeInterval,
        onEvent: @escaping @Sendable () -> Void
    ) {
        self.directory = directory
        self.fileURL = fileURL
        self.debounceInterval = debounceInterval
        self.onEvent = onEvent
    }

    func start() {
        queue.sync {
            guard !stopped else { return }
            attachDirectoryWatcher()
            attachFileWatcher()
        }
    }

    func stop() {
        queue.sync {
            stopped = true
            debounceWork?.cancel()
            debounceWork = nil
            dirSource?.cancel()
            dirSource = nil
            fileSource?.cancel()
            fileSource = nil
        }
    }

    private func attachDirectoryWatcher() {
        let fd = open(directory.path, O_EVTONLY)
        guard fd >= 0 else { return }

        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .rename, .extend, .link, .delete],
            queue: queue
        )
        source.setEventHandler { [weak self] in
            guard let self, !self.stopped else { return }
            self.reattachFileWatcher()
            self.scheduleDebouncedEvent()
        }
        source.setCancelHandler {
            close(fd)
        }
        dirSource = source
        source.resume()
    }

    private func attachFileWatcher() {
        let fd = open(fileURL.path, O_EVTONLY)
        guard fd >= 0 else { return }

        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .extend, .rename, .delete, .attrib],
            queue: queue
        )
        source.setEventHandler { [weak self] in
            guard let self, !self.stopped else { return }
            let flags = source.data
            if flags.contains(.delete) || flags.contains(.rename) {
                self.reattachFileWatcher()
            }
            self.scheduleDebouncedEvent()
        }
        source.setCancelHandler {
            close(fd)
        }
        fileSource = source
        source.resume()
    }

    private func reattachFileWatcher() {
        fileSource?.cancel()
        fileSource = nil
        attachFileWatcher()
    }

    private func scheduleDebouncedEvent() {
        debounceWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.stopped else { return }
            self.onEvent()
        }
        debounceWork = work
        queue.asyncAfter(deadline: .now() + debounceInterval, execute: work)
    }

    deinit {
        dirSource?.cancel()
        fileSource?.cancel()
    }
}
