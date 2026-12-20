import AppKit
import BrowsererCore
import CoreServices
import ImageIO
import os

/// Extension point for expanding a discovered browser app into per-profile targets.
protocol ProfileExpanding: Sendable {
    func expand(_ browser: BrowserTarget) -> [BrowserTarget]
}

/// Optional extension for expanders that also locate profile avatar images on disk.
private protocol ProfileAvatarExpanding: ProfileExpanding {
    func expandWithAvatars(_ browser: BrowserTarget) -> (targets: [BrowserTarget], avatarURLs: [TargetID: URL])
}

/// Expands Chromium-family browsers with 2+ profiles into per-profile targets and avatar URLs.
struct ChromiumProfileExpander: ProfileAvatarExpanding {
    let applicationSupportURL: URL

    init(applicationSupportURL: URL = ChromiumProfileParser.defaultApplicationSupportURL()) {
        self.applicationSupportURL = applicationSupportURL
    }

    func expand(_ browser: BrowserTarget) -> [BrowserTarget] {
        expandWithAvatars(browser).targets
    }

    func expandWithAvatars(_ browser: BrowserTarget) -> (targets: [BrowserTarget], avatarURLs: [TargetID: URL]) {
        guard let dataDir = ChromiumProfileParser.dataDirectory(
            forBundleID: browser.bundleID,
            applicationSupportURL: applicationSupportURL
        ) else {
            return ([], [:])
        }

        let discovered = ChromiumProfileParser.parse(in: dataDir)
        // A browser with 0 or 1 profile stays a single plain target.
        guard discovered.count >= 2 else { return ([], [:]) }

        var targets: [BrowserTarget] = []
        targets.reserveCapacity(discovered.count)
        var avatars: [TargetID: URL] = [:]

        for item in discovered {
            let target = BrowserTarget(
                bundleID: browser.bundleID,
                appName: browser.appName,
                appURL: browser.appURL,
                profile: item.profile,
                kind: .browser
            )
            targets.append(target)
            if let avatarURL = item.avatarURL {
                avatars[target.id] = avatarURL
            }
        }
        return (targets, avatars)
    }
}

/// Expands Firefox-family browsers with 2+ profiles into per-profile targets.
struct FirefoxProfileExpander: ProfileExpanding {
    let applicationSupportURL: URL

    init(applicationSupportURL: URL = ChromiumProfileParser.defaultApplicationSupportURL()) {
        self.applicationSupportURL = applicationSupportURL
    }

    func expand(_ browser: BrowserTarget) -> [BrowserTarget] {
        guard let dataDir = FirefoxProfileParser.dataDirectory(
            forBundleID: browser.bundleID,
            applicationSupportURL: applicationSupportURL
        ) else {
            return []
        }

        let discovered = FirefoxProfileParser.parse(in: dataDir)
        // A browser with 0 or 1 profile stays a single plain target.
        guard discovered.count >= 2 else { return [] }

        return discovered.map { item in
            BrowserTarget(
                bundleID: browser.bundleID,
                appName: browser.appName,
                appURL: browser.appURL,
                profile: item.profile,
                kind: .browser
            )
        }
    }
}

/// Provides cached pre-rendered icons for picker targets without touching disk on the hot path.
@MainActor
public protocol BrowserIconProviding: AnyObject {
    /// The app icon of the target's browser or app.
    func icon(for targetID: TargetID) -> NSImage?
    /// The profile's avatar picture, for profile targets that have one.
    func avatar(for targetID: TargetID) -> NSImage?
}

/// Discovers installed browsers and native hand-off/rule apps off the main actor, expands browser
/// profiles, pre-renders 32x32 @2x icons and profile avatars, watches application and profile
/// directories with debounced FSEvents, and publishes in-memory target lists.
@MainActor
public final class BrowserRegistry: BrowserProviding, BrowserIconProviding {
    public private(set) var targets: [BrowserTarget] = []
    public private(set) var allTargets: [BrowserTarget] = []
    private var changeObservers: [@MainActor () -> Void] = []

    /// Optional additional folders to scan and watch for `.app` bundles.
    public var extraSearchFolders: [URL] = [] {
        didSet {
            guard extraSearchFolders != oldValue, isStarted else { return }
            restartWatchers()
            scheduleScan()
        }
    }

    private let profileExpanders: [any ProfileExpanding]
    private let logger = Logger(subsystem: "com.hesennivas.browserer", category: "BrowserRegistry")

    private var targetSettings = TargetSettings()
    private var extraBundleIDs: Set<String> = []
    private var rawBrowsers: [BrowserTarget] = []
    private var rawNativeApps: [BrowserTarget] = []

    private var iconCache: [String: NSImage] = [:]
    private var avatarCache: [TargetID: NSImage] = [:]
    private var isStarted = false
    private var hasCompletedInitialScan = false
    private var scanGeneration: UInt64 = 0
    private var appWatcher: DirectoryWatcher?
    private var profileWatcher: DirectoryWatcher?

    public convenience init() {
        self.init(profileExpanders: [ChromiumProfileExpander(), FirefoxProfileExpander()])
    }

    init(
        profileExpanders: [any ProfileExpanding],
        extraSearchFolders: [URL] = []
    ) {
        self.profileExpanders = profileExpanders
        self.extraSearchFolders = extraSearchFolders
    }

    public func icon(for targetID: TargetID) -> NSImage? {
        iconCache[targetID.bundleID]
    }

    public func avatar(for targetID: TargetID) -> NSImage? {
        avatarCache[targetID]
    }

    public func addChangeObserver(_ observer: @escaping @MainActor () -> Void) {
        changeObservers.append(observer)
    }

    public func start() {
        guard !isStarted else { return }
        isStarted = true
        scheduleScan()
        restartWatchers()
    }

    public func stop() {
        appWatcher?.stop()
        appWatcher = nil
        profileWatcher?.stop()
        profileWatcher = nil
        isStarted = false
    }

    /// Applies `[targets]` settings and extra rule-targeted bundle IDs without touching disk on
    /// the main actor. Cheap no-op when unchanged.
    public func apply(_ settings: TargetSettings, extraBundleIDs: Set<String>) {
        guard settings != targetSettings || extraBundleIDs != self.extraBundleIDs else {
            return
        }

        let foldersChanged = settings.appFolders != targetSettings.appFolders
        let extraBundlesChanged = extraBundleIDs != self.extraBundleIDs

        targetSettings = settings
        self.extraBundleIDs = extraBundleIDs

        if hasCompletedInitialScan {
            republishOrganizedTargets()
        }

        if isStarted {
            if foldersChanged {
                restartAppWatcher()
            }
            if foldersChanged || extraBundlesChanged {
                scheduleScan()
            }
        }
    }

    // MARK: - Private Helpers

    private var effectiveExtraFolders: [URL] {
        let configured = TargetOrdering.expandAppFolders(targetSettings.appFolders)
        var combined: [URL] = []
        var seen: Set<String> = []
        for url in extraSearchFolders + configured {
            let path = url.standardizedFileURL.path
            if seen.insert(path).inserted {
                combined.append(url.standardizedFileURL)
            }
        }
        return combined
    }

    private func republishOrganizedTargets(forceNotify: Bool = false) {
        let organized = TargetOrdering.organize(
            browsers: rawBrowsers,
            nativeApps: rawNativeApps,
            settings: targetSettings
        )
        let changed = organized.visible != targets || organized.all != allTargets || forceNotify
        targets = organized.visible
        allTargets = organized.all

        if changed {
            logger.debug(
                "BrowserRegistry published \(self.targets.count, privacy: .public) visible / \(self.allTargets.count, privacy: .public) total targets"
            )
            for observer in changeObservers { observer() }
        }
    }

    private func restartWatchers() {
        restartAppWatcher()
        restartProfileWatcher()
    }

    private func restartAppWatcher() {
        appWatcher?.stop()

        let homeApps = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications")
        let paths = [URL(fileURLWithPath: "/Applications"), homeApps] + effectiveExtraFolders

        let newWatcher = DirectoryWatcher(
            directories: paths,
            debounceInterval: 0.5,
            fileFilter: nil
        ) { [weak self] in
            Task { @MainActor [weak self] in
                self?.scheduleScan()
            }
        }
        newWatcher.start()
        appWatcher = newWatcher
    }

    private func restartProfileWatcher() {
        profileWatcher?.stop()

        let profileDirs = ChromiumProfileParser.allDataDirectories() + FirefoxProfileParser.allDataDirectories()
        let watchedFilenames: Set<String> = [
            "Local State",
            "profiles.ini",
            "Google Profile Picture.png",
            "Edge Profile Picture.png",
        ]

        let newWatcher = DirectoryWatcher(
            directories: profileDirs,
            debounceInterval: 0.5,
            fileFilter: { path in
                let lastComponent = (path as NSString).lastPathComponent
                return watchedFilenames.contains(lastComponent)
            }
        ) { [weak self] in
            Task { @MainActor [weak self] in
                self?.scheduleScan()
            }
        }
        newWatcher.start()
        profileWatcher = newWatcher
    }

    private func scheduleScan() {
        scanGeneration &+= 1
        let generation = scanGeneration
        let extraFolders = effectiveExtraFolders
        let expanders = profileExpanders
        let extraBundles = extraBundleIDs
        let ownBundleID = Bundle.main.bundleIdentifier
        let ownBundleURL = Bundle.main.bundleURL.standardizedFileURL

        Task.detached(priority: .utility) {
            let result = Self.performScan(
                extraFolders: extraFolders,
                expanders: expanders,
                extraBundleIDs: extraBundles,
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

        let targetSize = NSSize(width: 32, height: 32)

        var newIcons: [String: NSImage] = [:]
        newIcons.reserveCapacity(result.icons.count)
        for (bundleID, cgImage) in result.icons {
            newIcons[bundleID] = NSImage(cgImage: cgImage, size: targetSize)
        }
        iconCache = newIcons

        var newAvatars: [TargetID: NSImage] = [:]
        newAvatars.reserveCapacity(result.avatars.count)
        for (targetID, cgImage) in result.avatars {
            newAvatars[targetID] = NSImage(cgImage: cgImage, size: targetSize)
        }
        avatarCache = newAvatars

        rawBrowsers = result.browsers
        rawNativeApps = result.nativeApps

        let isInitial = !hasCompletedInitialScan
        hasCompletedInitialScan = true
        republishOrganizedTargets(forceNotify: isInitial)
    }

    // MARK: - Background Discovery

    private struct ScanResult: Sendable {
        let browsers: [BrowserTarget]
        let nativeApps: [BrowserTarget]
        let icons: [String: CGImage]
        let avatars: [TargetID: CGImage]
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
        extraBundleIDs: Set<String>,
        ownBundleID: String?,
        ownBundleURL: URL
    ) -> ScanResult {
        var candidateURLs: [URL] = []
        if let httpsProbe = URL(string: "https://example.com") {
            candidateURLs.append(contentsOf: NSWorkspace.shared.urlsForApplications(toOpen: httpsProbe))
        }

        var extraFolderAppsByBundleID: [String: (url: URL, info: AppBundleInfo)] = [:]
        for folder in extraFolders {
            let folderApps = listAppBundles(in: folder)
            for appURL in folderApps {
                guard let info = readAppBundleInfo(at: appURL) else { continue }
                if extraFolderAppsByBundleID[info.bundleID] == nil {
                    extraFolderAppsByBundleID[info.bundleID] = (appURL.standardizedFileURL, info)
                }
                if info.supportsHTTPS {
                    candidateURLs.append(appURL)
                }
            }
        }

        var bestByBundleID: [String: DiscoveredApp] = [:]
        let homeAppsPath = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Applications")
            .standardizedFileURL.path

        for rawURL in candidateURLs {
            let appURL = rawURL.standardizedFileURL
            if appURL == ownBundleURL { continue }

            guard let info = readAppBundleInfo(at: appURL) else { continue }
            let bundleID = info.bundleID

            if bundleID == ownBundleID || bundleID == "com.hesennivas.browserer" {
                continue
            }

            let priority = locationPriority(for: appURL.path, homeAppsPath: homeAppsPath)
            let candidate = DiscoveredApp(bundleID: bundleID, appName: info.appName, appURL: appURL, priority: priority)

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

        var browsers: [BrowserTarget] = []
        browsers.reserveCapacity(bestByBundleID.count)
        var icons: [String: CGImage] = [:]
        icons.reserveCapacity(bestByBundleID.count)
        var avatars: [TargetID: CGImage] = [:]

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
                if let avatarExpander = expander as? any ProfileAvatarExpanding {
                    let result = avatarExpander.expandWithAvatars(base)
                    if !result.targets.isEmpty {
                        expanded.append(contentsOf: result.targets)
                        for (targetID, avatarURL) in result.avatarURLs {
                            if let rendered = renderAvatar(at: avatarURL) {
                                avatars[targetID] = rendered
                            }
                        }
                    }
                } else {
                    let profiles = expander.expand(base)
                    if !profiles.isEmpty {
                        expanded.append(contentsOf: profiles)
                    }
                }
            }

            if expanded.isEmpty {
                browsers.append(base)
            } else {
                browsers.append(contentsOf: expanded)
            }

            if let rendered = renderIcon(forAppAt: app.appURL) {
                icons[app.bundleID] = rendered
            }
        }

        browsers.sort { lhs, rhs in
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

        // Resolve installed native hand-off preset apps and rule-targeted apps not already known as browsers.
        let wantedNativeBundleIDs = NativeAppHandoff.presetBundleIDs.union(extraBundleIDs)
        var nativeApps: [BrowserTarget] = []
        for bundleID in wantedNativeBundleIDs {
            if bundleID.isEmpty || bundleID == ownBundleID || bundleID == "com.hesennivas.browserer" {
                continue
            }
            if bestByBundleID[bundleID] != nil {
                continue
            }
            let resolvedURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)?.standardizedFileURL
                ?? extraFolderAppsByBundleID[bundleID]?.url
            guard let appURL = resolvedURL, appURL != ownBundleURL,
                  let info = readAppBundleInfo(at: appURL)
            else { continue }

            nativeApps.append(BrowserTarget(
                bundleID: bundleID,
                appName: info.appName,
                appURL: appURL,
                profile: nil,
                kind: .nativeApp
            ))

            if icons[bundleID] == nil, let rendered = renderIcon(forAppAt: appURL) {
                icons[bundleID] = rendered
            }
        }

        nativeApps.sort { lhs, rhs in
            let nameOrder = lhs.displayName.localizedCaseInsensitiveCompare(rhs.displayName)
            if nameOrder != .orderedSame {
                return nameOrder == .orderedAscending
            }
            return lhs.id < rhs.id
        }

        return ScanResult(browsers: browsers, nativeApps: nativeApps, icons: icons, avatars: avatars)
    }

    private nonisolated static func listAppBundles(in folder: URL) -> [URL] {
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        return entries.filter { $0.pathExtension.lowercased() == "app" }
    }

    private struct AppBundleInfo {
        let bundleID: String
        let appName: String
        let supportsHTTPS: Bool
    }

    /// Reads `Contents/Info.plist` directly instead of calling `Bundle(url:)`, which permanently
    /// retains every loaded third-party `CFBundle` and its `Info.plist` in a process-wide cache.
    private nonisolated static func readAppBundleInfo(at appURL: URL) -> AppBundleInfo? {
        autoreleasepool {
            let plistURL = appURL.appendingPathComponent("Contents/Info.plist", isDirectory: false)
            guard let data = try? Data(contentsOf: plistURL),
                  let dict = (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)) as? [String: Any],
                  let bundleID = dict["CFBundleIdentifier"] as? String,
                  !bundleID.isEmpty
            else {
                return nil
            }

            let appName: String
            if let display = dict["CFBundleDisplayName"] as? String, !display.isEmpty {
                appName = display
            } else if let name = dict["CFBundleName"] as? String, !name.isEmpty {
                appName = name
            } else {
                appName = appURL.deletingPathExtension().lastPathComponent
            }

            var supportsHTTPS = false
            if let urlTypes = dict["CFBundleURLTypes"] as? [[String: Any]] {
                for entry in urlTypes {
                    if let schemes = entry["CFBundleURLSchemes"] as? [String],
                       schemes.contains(where: { $0.caseInsensitiveCompare("https") == .orderedSame })
                    {
                        supportsHTTPS = true
                        break
                    }
                }
            }

            return AppBundleInfo(bundleID: bundleID, appName: appName, supportsHTTPS: supportsHTTPS)
        }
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

    /// Pre-renders the app icon into a concrete 64x64 px (32x32 @2x) sRGB BGRA8888 CGImage off
    /// the main thread so the picker never invokes icon services or lazy drawing on the hot path
    /// and avoids triggering extra `.deviceRGB` ColorSync LUT allocations.
    private nonisolated static func renderIcon(forAppAt appURL: URL) -> CGImage? {
        autoreleasepool {
            let icon = NSWorkspace.shared.icon(forFile: appURL.path)
            let pixelSize = 64
            let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
            let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
            guard let cgContext = CGContext(
                data: nil,
                width: pixelSize,
                height: pixelSize,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: bitmapInfo
            ) else {
                return nil
            }

            cgContext.interpolationQuality = .high
            let nsContext = NSGraphicsContext(cgContext: cgContext, flipped: false)
            NSGraphicsContext.saveGraphicsState()
            defer { NSGraphicsContext.restoreGraphicsState() }
            NSGraphicsContext.current = nsContext
            icon.draw(
                in: NSRect(x: 0, y: 0, width: pixelSize, height: pixelSize),
                from: .zero,
                operation: .copy,
                fraction: 1.0
            )
            cgContext.flush()
            return cgContext.makeImage()
        }
    }

    /// Pre-renders a profile avatar image on disk into a concrete 64x64 px CGImage via ImageIO.
    private nonisolated static func renderAvatar(at imageURL: URL) -> CGImage? {
        autoreleasepool {
            guard let source = CGImageSourceCreateWithURL(imageURL as CFURL, nil) else {
                return nil
            }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 64,
            ]
            return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        }
    }
}

// MARK: - FSEvents Directory Watcher

/// Watches a set of directories via FSEvents and invokes a debounced callback on matching changes.
private final class DirectoryWatcher: @unchecked Sendable {
    private let directories: [URL]
    private let debounceInterval: TimeInterval
    private let fileFilter: (@Sendable (String) -> Bool)?
    private let onEvent: @Sendable () -> Void
    private let queue = DispatchQueue(label: "com.hesennivas.browserer.BrowserRegistry.fsevents", qos: .utility)

    private var stream: FSEventStreamRef?
    private var debounceWorkItem: DispatchWorkItem?

    init(
        directories: [URL],
        debounceInterval: TimeInterval,
        fileFilter: (@Sendable (String) -> Bool)?,
        onEvent: @escaping @Sendable () -> Void
    ) {
        self.directories = directories
        self.debounceInterval = debounceInterval
        self.fileFilter = fileFilter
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

        let callback: FSEventStreamCallback = { _, clientInfo, numEvents, eventPaths, _, _ in
            guard let clientInfo else { return }
            let watcher = Unmanaged<DirectoryWatcher>.fromOpaque(clientInfo).takeUnretainedValue()
            let paths = Unmanaged<CFArray>.fromOpaque(eventPaths).takeUnretainedValue() as? [String] ?? []
            watcher.handleEventsOnQueue(paths: paths, count: numEvents)
        }

        var flags = FSEventStreamCreateFlags(
            kFSEventStreamCreateFlagIgnoreSelf
                | kFSEventStreamCreateFlagUseCFTypes
        )
        if fileFilter != nil {
            flags |= FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents)
        }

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

    private func handleEventsOnQueue(paths: [String], count: Int) {
        if let fileFilter {
            let matched = paths.prefix(count).contains(where: fileFilter)
            guard matched else { return }
        }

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
