import AppKit
import BrowsererCore
import CoreServices
import os

/// Wave 2 extension point for expanding a discovered browser app into per-profile targets.
protocol ProfileExpanding: Sendable {
    func expand(_ browser: BrowserTarget) -> [BrowserTarget]
}

/// Provides cached pre-rendered icons for picker targets without touching disk on the hot path.
@MainActor
protocol BrowserIconProviding: AnyObject {
    /// The app icon of the target's browser or app.
    func icon(for targetID: TargetID) -> NSImage?
    /// The profile's avatar picture, for profile targets that have one.
    func avatar(for targetID: TargetID) -> NSImage?
}

/// Discovers installed browsers off the main actor, pre-renders 32x32 @2x icons, watches
/// application directories with debounced FSEvents, and publishes an in-memory target list.
@MainActor
final class BrowserRegistry: BrowserProviding, BrowserIconProviding {
    private(set) var targets: [BrowserTarget] = []
    /// Wave 2 (2A): include hidden targets and native hand-off apps; apply the user's order.
    var allTargets: [BrowserTarget] { targets }
    var onChange: (@MainActor () -> Void)?

    /// Wave 2 (2A): apply order, hidden targets and extra app folders; resolve rule-targeted apps.
    func apply(_ settings: TargetSettings, extraBundleIDs: Set<String>) {}

    /// Wave 2 (2A): pre-rendered profile avatar for a profile target, when the browser has one.
    func avatar(for targetID: TargetID) -> NSImage? { nil }

    /// Optional additional folders to scan and watch for `.app` bundles.
    var extraSearchFolders: [URL] = [] {
        didSet {
            guard extraSearchFolders != oldValue, isStarted else { return }
            restartWatcher()
            scheduleScan()
        }
    }

    private let profileExpanders: [any ProfileExpanding]
    private let logger = Logger(subsystem: "app.browserer.Browserer", category: "BrowserRegistry")
    private var iconCache: [String: NSImage] = [:]
    private var isStarted = false
    private var hasCompletedInitialScan = false
    private var scanGeneration: UInt64 = 0
    private var watcher: DirectoryWatcher?

    init(profileExpanders: [any ProfileExpanding] = [], extraSearchFolders: [URL] = []) {
        self.profileExpanders = profileExpanders
        self.extraSearchFolders = extraSearchFolders
    }

    func icon(for targetID: TargetID) -> NSImage? {
        iconCache[targetID.bundleID]
    }

    func start() {
        guard !isStarted else { return }
        isStarted = true
        scheduleScan()
        restartWatcher()
    }

    func stop() {
        watcher?.stop()
        watcher = nil
        isStarted = false
    }

    private func restartWatcher() {
        watcher?.stop()

        let homeApps = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications")
        let paths = [URL(fileURLWithPath: "/Applications"), homeApps] + extraSearchFolders

        let newWatcher = DirectoryWatcher(directories: paths, debounceInterval: 0.5) { [weak self] in
            Task { @MainActor [weak self] in
                self?.scheduleScan()
            }
        }
        newWatcher.start()
        watcher = newWatcher
    }

    private func scheduleScan() {
        scanGeneration &+= 1
        let generation = scanGeneration
        let extraFolders = extraSearchFolders
        let expanders = profileExpanders
        let ownBundleID = Bundle.main.bundleIdentifier
        let ownBundleURL = Bundle.main.bundleURL.standardizedFileURL

        Task.detached(priority: .utility) {
            let result = Self.performScan(
                extraFolders: extraFolders,
                expanders: expanders,
                ownBundleID: ownBundleID,
                ownBundleURL: ownBundleURL
            )
            await MainActor.run { [weak self] in
                self?.applyScanResult(result, generation: generation)
            }
        }
    }

    private func applyScanResult(_ result: ScanResult, generation: UInt64) {
        guard generation == scanGeneration else { return }

        var newIcons: [String: NSImage] = [:]
        newIcons.reserveCapacity(result.icons.count)
        let targetSize = NSSize(width: 32, height: 32)
        for (bundleID, cgImage) in result.icons {
            newIcons[bundleID] = NSImage(cgImage: cgImage, size: targetSize)
        }
        iconCache = newIcons

        let changed = result.targets != targets || !hasCompletedInitialScan
        hasCompletedInitialScan = true
        targets = result.targets

        if changed {
            logger.debug("BrowserRegistry published \(result.targets.count, privacy: .public) targets")
            onChange?()
        }
    }

    // MARK: - Background Discovery

    private struct ScanResult: Sendable {
        let targets: [BrowserTarget]
        let icons: [String: CGImage]
    }

    private struct DiscoveredApp {
        let bundleID: String
        let appName: String
        let appURL: URL
        let priority: Int
    }

    private nonisolated static func performScan(
        extraFolders: [URL],
        expanders: [any ProfileExpanding],
        ownBundleID: String?,
        ownBundleURL: URL
    ) -> ScanResult {
        var candidateURLs: [URL] = []
        if let httpsProbe = URL(string: "https://example.com") {
            candidateURLs.append(contentsOf: NSWorkspace.shared.urlsForApplications(toOpen: httpsProbe))
        }

        for folder in extraFolders {
            candidateURLs.append(contentsOf: scanExtraFolder(folder))
        }

        var bestByBundleID: [String: DiscoveredApp] = [:]
        let homeAppsPath = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Applications")
            .standardizedFileURL.path

        for rawURL in candidateURLs {
            let appURL = rawURL.standardizedFileURL
            if appURL == ownBundleURL { continue }

            guard let bundle = Bundle(url: appURL),
                  let bundleID = bundle.bundleIdentifier,
                  !bundleID.isEmpty
            else { continue }

            if bundleID == ownBundleID || bundleID == "app.browserer.Browserer" {
                continue
            }

            let appName = displayName(for: bundle, appURL: appURL)
            let priority = locationPriority(for: appURL.path, homeAppsPath: homeAppsPath)
            let candidate = DiscoveredApp(bundleID: bundleID, appName: appName, appURL: appURL, priority: priority)

            if let existing = bestByBundleID[bundleID] {
                if candidate.priority < existing.priority
                    || (candidate.priority == existing.priority && candidate.appURL.path.count < existing.appURL.path.count)
                {
                    bestByBundleID[bundleID] = candidate
                }
            } else {
                bestByBundleID[bundleID] = candidate
            }
        }

        var targets: [BrowserTarget] = []
        targets.reserveCapacity(bestByBundleID.count)
        var icons: [String: CGImage] = [:]
        icons.reserveCapacity(bestByBundleID.count)

        for app in bestByBundleID.values {
            let base = BrowserTarget(
                bundleID: app.bundleID,
                appName: app.appName,
                appURL: app.appURL,
                profile: nil,
                kind: .browser
            )

            var expanded: [BrowserTarget] = []
            for expander in expanders {
                let profiles = expander.expand(base)
                if !profiles.isEmpty {
                    expanded.append(contentsOf: profiles)
                }
            }

            if expanded.isEmpty {
                targets.append(base)
            } else {
                targets.append(contentsOf: expanded)
            }

            if let rendered = renderIcon(forAppAt: app.appURL) {
                icons[app.bundleID] = rendered
            }
        }

        targets.sort { lhs, rhs in
            let lhsIsSafari = lhs.bundleID == "com.apple.Safari"
            let rhsIsSafari = rhs.bundleID == "com.apple.Safari"
            if lhsIsSafari != rhsIsSafari {
                return lhsIsSafari
            }
            let nameOrder = lhs.displayName.localizedCaseInsensitiveCompare(rhs.displayName)
            if nameOrder != .orderedSame {
                return nameOrder == .orderedAscending
            }
            return lhs.id < rhs.id
        }

        return ScanResult(targets: targets, icons: icons)
    }

    private nonisolated static func scanExtraFolder(_ folder: URL) -> [URL] {
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        var apps: [URL] = []
        for entry in entries where entry.pathExtension.lowercased() == "app" {
            if bundleSupportsHTTPS(at: entry) {
                apps.append(entry)
            }
        }
        return apps
    }

    private nonisolated static func bundleSupportsHTTPS(at appURL: URL) -> Bool {
        guard let bundle = Bundle(url: appURL),
              let urlTypes = bundle.object(forInfoDictionaryKey: "CFBundleURLTypes") as? [[String: Any]]
        else { return false }

        for entry in urlTypes {
            if let schemes = entry["CFBundleURLSchemes"] as? [String],
               schemes.contains(where: { $0.caseInsensitiveCompare("https") == .orderedSame })
            {
                return true
            }
        }
        return false
    }

    private nonisolated static func displayName(for bundle: Bundle, appURL: URL) -> String {
        if let display = bundle.localizedInfoDictionary?["CFBundleDisplayName"] as? String, !display.isEmpty {
            return display
        }
        if let display = bundle.infoDictionary?["CFBundleDisplayName"] as? String, !display.isEmpty {
            return display
        }
        if let name = bundle.localizedInfoDictionary?["CFBundleName"] as? String, !name.isEmpty {
            return name
        }
        if let name = bundle.infoDictionary?["CFBundleName"] as? String, !name.isEmpty {
            return name
        }
        return appURL.deletingPathExtension().lastPathComponent
    }

    private nonisolated static func locationPriority(for path: String, homeAppsPath: String) -> Int {
        if path.hasPrefix("/Applications/") { return 0 }
        if path.hasPrefix("/System/Applications/")
            || path.hasPrefix("/System/Volumes/Preboot/Cryptexes/App/System/Applications/")
        {
            return 1
        }
        if path.hasPrefix(homeAppsPath + "/") { return 2 }
        return 3
    }

    /// Pre-renders the app icon into a concrete 64x64 px (32x32 @2x) CGImage off the main thread
    /// so the picker never invokes icon services or lazy drawing on the hot path.
    private nonisolated static func renderIcon(forAppAt appURL: URL) -> CGImage? {
        let icon = NSWorkspace.shared.icon(forFile: appURL.path)
        let pixelSize = 64
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pixelSize,
            pixelsHigh: pixelSize,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            return nil
        }

        rep.size = NSSize(width: 32, height: 32)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        guard let ctx = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        NSGraphicsContext.current = ctx
        ctx.imageInterpolation = .high
        icon.draw(
            in: NSRect(x: 0, y: 0, width: 32, height: 32),
            from: .zero,
            operation: .copy,
            fraction: 1.0
        )
        ctx.flushGraphics()
        return rep.cgImage
    }
}

// MARK: - FSEvents Directory Watcher

/// Watches a set of directories via FSEvents and invokes a debounced callback on changes.
private final class DirectoryWatcher: @unchecked Sendable {
    private let directories: [URL]
    private let debounceInterval: TimeInterval
    private let onEvent: @Sendable () -> Void
    private let queue = DispatchQueue(label: "app.browserer.BrowserRegistry.fsevents", qos: .utility)

    private var stream: FSEventStreamRef?
    private var debounceWorkItem: DispatchWorkItem?

    init(directories: [URL], debounceInterval: TimeInterval, onEvent: @escaping @Sendable () -> Void) {
        self.directories = directories
        self.debounceInterval = debounceInterval
        self.onEvent = onEvent
    }

    func start() {
        queue.async { [self] in
            startOnQueue()
        }
    }

    func stop() {
        queue.sync {
            debounceWorkItem?.cancel()
            debounceWorkItem = nil
            if let stream {
                FSEventStreamStop(stream)
                FSEventStreamInvalidate(stream)
                FSEventStreamRelease(stream)
                self.stream = nil
            }
        }
    }

    private func startOnQueue() {
        let existingPaths = directories
            .map { $0.standardizedFileURL.path }
            .filter { FileManager.default.fileExists(atPath: $0) }

        guard !existingPaths.isEmpty else { return }

        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil,
            release: nil,
            copyDescription: nil
        )

        let callback: FSEventStreamCallback = { _, clientInfo, _, _, _, _ in
            guard let clientInfo else { return }
            let watcher = Unmanaged<DirectoryWatcher>.fromOpaque(clientInfo).takeUnretainedValue()
            watcher.handleEventOnQueue()
        }

        let flags = FSEventStreamCreateFlags(
            kFSEventStreamCreateFlagIgnoreSelf
                | kFSEventStreamCreateFlagUseCFTypes
        )

        guard let created = FSEventStreamCreate(
            kCFAllocatorDefault,
            callback,
            &context,
            existingPaths as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            debounceInterval,
            flags
        ) else {
            return
        }

        FSEventStreamSetDispatchQueue(created, queue)
        FSEventStreamStart(created)
        stream = created
    }

    private func handleEventOnQueue() {
        debounceWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.onEvent()
        }
        debounceWorkItem = work
        queue.asyncAfter(deadline: .now() + debounceInterval, execute: work)
    }

    deinit {
        if let stream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
        }
    }
}
