import Foundation

/// A browser profile discovered on disk, paired with an optional avatar image file URL.
public struct DiscoveredProfile: Hashable, Sendable {
    public let profile: BrowserProfile
    /// Path to a profile avatar image on disk (e.g. `Google Profile Picture.png`), when available.
    public let avatarURL: URL?

    public init(profile: BrowserProfile, avatarURL: URL? = nil) {
        self.profile = profile
        self.avatarURL = avatarURL
    }
}

/// Parses Chromium-family `Local State` JSON files to discover browser profiles and avatars.
///
/// Only covers browsers that `BrowserFamily` classifies as `.chromium` (Chrome, Brave, Edge,
/// Vivaldi, Chromium and their release channels).
public enum ChromiumProfileParser {
    /// Mapping from lowercase Chromium-family bundle ID to its relative directory under
    /// `~/Library/Application Support`.
    private static let relativeDataDirs: [String: String] = [
        "com.google.chrome": "Google/Chrome",
        "com.google.chrome.beta": "Google/Chrome Beta",
        "com.google.chrome.canary": "Google/Chrome Canary",
        "com.google.chrome.dev": "Google/Chrome Dev",
        "com.brave.browser": "BraveSoftware/Brave-Browser",
        "com.brave.browser.beta": "BraveSoftware/Brave-Browser-Beta",
        "com.brave.browser.nightly": "BraveSoftware/Brave-Browser-Nightly",
        "com.microsoft.edgemac": "Microsoft Edge",
        "com.microsoft.edgemac.beta": "Microsoft Edge Beta",
        "com.microsoft.edgemac.dev": "Microsoft Edge Dev",
        "com.microsoft.edgemac.canary": "Microsoft Edge Canary",
        "com.vivaldi.vivaldi": "Vivaldi",
        "com.vivaldi.vivaldi.snapshot": "Vivaldi Snapshot",
        "org.chromium.chromium": "Chromium",
    ]

    private static let excludedProfileDirectories: Set<String> = [
        "Guest Profile",
        "System Profile",
    ]

    private static let fallbackAvatarFilenames: [String] = [
        "Google Profile Picture.png",
        "Edge Profile Picture.png",
    ]

    /// Returns the browser's user data directory under `applicationSupportURL`, or `nil` if
    /// `bundleID` is not a supported `.chromium` browser.
    public static func dataDirectory(
        forBundleID bundleID: String,
        applicationSupportURL: URL = defaultApplicationSupportURL()
    ) -> URL? {
        guard BrowserFamily.detect(bundleID: bundleID) == .chromium else { return nil }
        let key = IDNA.lowercaseASCII(bundleID)
        guard let relative = relativeDataDirs[key] else { return nil }
        return applicationSupportURL.appendingPathComponent(relative, isDirectory: true)
    }

    /// Returns all known Chromium-family data directories under `applicationSupportURL`.
    public static func allDataDirectories(
        applicationSupportURL: URL = defaultApplicationSupportURL()
    ) -> [URL] {
        Set(relativeDataDirs.values).sorted().map {
            applicationSupportURL.appendingPathComponent($0, isDirectory: true)
        }
    }

    /// Reads and parses `Local State` inside `dataDirectory`: no profiles when the file is missing
    /// or unreadable, `ProfileAccessBlocked` when macOS refused the read.
    public static func parse(in dataDirectory: URL) throws(ProfileAccessBlocked) -> [DiscoveredProfile] {
        let localStateURL = dataDirectory.appendingPathComponent("Local State", isDirectory: false)
        guard let data = try ProfileFileReader.read(localStateURL) else { return [] }
        return parse(localStateData: data, dataDirectory: dataDirectory, verifyDirectoriesExist: true)
    }

    /// Parses raw `Local State` JSON bytes. When `dataDirectory` is provided, resolves avatar
    /// file URLs and optionally filters out profile directories missing on disk.
    public static func parse(
        localStateData: Data,
        dataDirectory: URL? = nil,
        verifyDirectoriesExist: Bool = false
    ) -> [DiscoveredProfile] {
        guard let root = try? JSONSerialization.jsonObject(with: localStateData) as? [String: Any],
              let profileSection = root["profile"] as? [String: Any],
              let infoCache = profileSection["info_cache"] as? [String: Any]
        else {
            return []
        }

        let explicitOrder = profileSection["profiles_order"] as? [String] ?? []
        var orderRank: [String: Int] = [:]
        for (index, dir) in explicitOrder.enumerated() where orderRank[dir] == nil {
            orderRank[dir] = index
        }

        let fm = FileManager.default
        var discovered: [DiscoveredProfile] = []
        discovered.reserveCapacity(infoCache.count)

        for (dirName, rawEntry) in infoCache {
            guard !dirName.isEmpty, !excludedProfileDirectories.contains(dirName) else { continue }
            guard let entry = rawEntry as? [String: Any] else { continue }

            if (entry["is_ephemeral"] as? Bool) == true { continue }
            if (entry["is_omitted_from_profile_list"] as? Bool) == true { continue }

            let profileDirURL = dataDirectory?.appendingPathComponent(dirName, isDirectory: true)
            if verifyDirectoriesExist, let profileDirURL {
                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: profileDirURL.path, isDirectory: &isDir), isDir.boolValue else {
                    continue
                }
            }

            let rawName = (entry["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let displayName = (rawName?.isEmpty == false) ? rawName! : dirName

            let avatarURL = resolveAvatarURL(entry: entry, profileDirURL: profileDirURL, fileManager: fm)
            discovered.append(DiscoveredProfile(
                profile: BrowserProfile(id: dirName, name: displayName),
                avatarURL: avatarURL
            ))
        }

        discovered.sort { lhs, rhs in
            let lhsRank = orderRank[lhs.profile.id]
            let rhsRank = orderRank[rhs.profile.id]
            switch (lhsRank, rhsRank) {
            case let (l?, r?):
                return l < r
            case (_?, nil):
                return true
            case (nil, _?):
                return false
            case (nil, nil):
                let cmp = lhs.profile.name.localizedCaseInsensitiveCompare(rhs.profile.name)
                if cmp != .orderedSame { return cmp == .orderedAscending }
                return lhs.profile.id < rhs.profile.id
            }
        }

        return discovered
    }

    private static func resolveAvatarURL(
        entry: [String: Any],
        profileDirURL: URL?,
        fileManager: FileManager
    ) -> URL? {
        guard let profileDirURL else { return nil }

        var candidateNames: [String] = []
        if let gaiaFile = entry["gaia_picture_file_name"] as? String,
           !gaiaFile.isEmpty,
           !gaiaFile.contains("/"),
           !gaiaFile.contains("\\"),
           !gaiaFile.contains("..")
        {
            candidateNames.append(gaiaFile)
        }
        for fallback in fallbackAvatarFilenames where !candidateNames.contains(fallback) {
            candidateNames.append(fallback)
        }

        for filename in candidateNames {
            let candidateURL = profileDirURL.appendingPathComponent(filename, isDirectory: false)
            if fileManager.fileExists(atPath: candidateURL.path) {
                return candidateURL
            }
        }
        return nil
    }

    public static func defaultApplicationSupportURL() -> URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support", isDirectory: true)
    }
}
