import Foundation

/// Parses Firefox-family `profiles.ini` files (Firefox, Developer Edition, Nightly, Zen, LibreWolf).
///
/// Known gap: newer Firefox builds with the SQLite-backed profile manager ("profile groups",
/// stored in `Profile Groups/*.sqlite`) manage group profiles outside `profiles.ini`; those
/// SQLite-only profiles are not yet parsed here.
public enum FirefoxProfileParser {
    /// Mapping from lowercase Firefox-family bundle ID to its relative directory under
    /// `~/Library/Application Support`.
    private static let relativeDataDirs: [String: String] = [
        "org.mozilla.firefox": "Firefox",
        "org.mozilla.firefoxdeveloperedition": "Firefox",
        "org.mozilla.nightly": "Firefox",
        "app.zen-browser.zen": "zen",
        "io.github.zen-browser.zen": "zen",
        "org.mozilla.librewolf": "librewolf",
        "io.gitlab.librewolf-community.librewolf": "librewolf",
    ]

    /// Returns the browser's data directory under `applicationSupportURL`, or `nil` if
    /// `bundleID` is not a supported `.firefox` browser.
    public static func dataDirectory(
        forBundleID bundleID: String,
        applicationSupportURL: URL = ChromiumProfileParser.defaultApplicationSupportURL()
    ) -> URL? {
        guard BrowserFamily.detect(bundleID: bundleID) == .firefox else { return nil }
        let key = IDNA.lowercaseASCII(bundleID)
        guard let relative = relativeDataDirs[key] else { return nil }
        return applicationSupportURL.appendingPathComponent(relative, isDirectory: true)
    }

    /// Returns all known Firefox-family data directories under `applicationSupportURL`.
    public static func allDataDirectories(
        applicationSupportURL: URL = ChromiumProfileParser.defaultApplicationSupportURL()
    ) -> [URL] {
        Set(relativeDataDirs.values).sorted().map {
            applicationSupportURL.appendingPathComponent($0, isDirectory: true)
        }
    }

    /// Reads and parses `profiles.ini` inside `dataDirectory`: no profiles when the file is missing
    /// or unreadable, `ProfileAccessBlocked` when macOS refused the read.
    public static func parse(in dataDirectory: URL) throws(ProfileAccessBlocked) -> [DiscoveredProfile] {
        let iniURL = dataDirectory.appendingPathComponent("profiles.ini", isDirectory: false)
        guard let data = try ProfileFileReader.read(iniURL),
              let content = String(data: data, encoding: .utf8)
        else { return [] }
        return parse(iniContent: content, dataDirectory: dataDirectory, verifyDirectoriesExist: true)
    }

    /// Parses raw `profiles.ini` content.
    ///
    /// Skips hidden or broken entries (missing `Name` or `Path`, `Hidden=1`, or missing on disk
    /// when `verifyDirectoriesExist` is enabled). Places `[Install*]` / `Default=1` default
    /// profiles first, followed by remaining profiles sorted by name.
    public static func parse(
        iniContent: String,
        dataDirectory: URL? = nil,
        verifyDirectoriesExist: Bool = false
    ) -> [DiscoveredProfile] {
        var sections: [(name: String, values: [String: String])] = []
        var currentName: String?
        var currentValues: [String: String] = [:]

        func flushSection() {
            if let name = currentName {
                sections.append((name, currentValues))
            }
            currentName = nil
            currentValues = [:]
        }

        for rawLine in iniContent.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix(";") || line.hasPrefix("#") {
                continue
            }
            if line.hasPrefix("["), line.hasSuffix("]") {
                flushSection()
                currentName = String(line.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
                continue
            }
            guard currentName != nil, let eqIndex = line.firstIndex(of: "=") else {
                continue
            }
            let key = line[..<eqIndex].trimmingCharacters(in: .whitespaces)
            let value = line[line.index(after: eqIndex)...].trimmingCharacters(in: .whitespaces)
            if !key.isEmpty {
                currentValues[key] = value
            }
        }
        flushSection()

        // Collect default profile paths declared in `[Install*]` sections.
        var installDefaultPaths: Set<String> = []
        for (name, values) in sections where name.hasPrefix("Install") {
            if let defaultPath = values["Default"], !defaultPath.isEmpty {
                installDefaultPaths.insert(defaultPath)
            }
        }

        struct Candidate {
            let name: String
            let isDefault: Bool
            let sectionOrder: Int
        }

        let fm = FileManager.default
        var seenNames: Set<String> = []
        var candidates: [Candidate] = []

        for (index, section) in sections.enumerated() {
            guard isProfileSection(section.name) else { continue }
            let values = section.values

            if values["Hidden"] == "1" || values["Hidden"]?.lowercased() == "true" {
                continue
            }

            guard let name = values["Name"], !name.isEmpty,
                  let rawPath = values["Path"], !rawPath.isEmpty
            else {
                continue
            }

            let isRelative = (values["IsRelative"] ?? "1") != "0"

            if verifyDirectoriesExist, let dataDirectory {
                let resolvedURL = isRelative
                    ? dataDirectory.appendingPathComponent(rawPath, isDirectory: true)
                    : URL(fileURLWithPath: rawPath, isDirectory: true)
                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: resolvedURL.path, isDirectory: &isDir), isDir.boolValue else {
                    continue
                }
            }

            guard seenNames.insert(name).inserted else { continue }

            let isDefault = installDefaultPaths.contains(rawPath) || values["Default"] == "1"
            candidates.append(Candidate(name: name, isDefault: isDefault, sectionOrder: index))
        }

        candidates.sort { lhs, rhs in
            if lhs.isDefault != rhs.isDefault {
                return lhs.isDefault
            }
            let cmp = lhs.name.localizedCaseInsensitiveCompare(rhs.name)
            if cmp != .orderedSame { return cmp == .orderedAscending }
            return lhs.sectionOrder < rhs.sectionOrder
        }

        return candidates.map { candidate in
            DiscoveredProfile(
                profile: BrowserProfile(id: candidate.name, name: candidate.name),
                avatarURL: nil
            )
        }
    }

    private static func isProfileSection(_ name: String) -> Bool {
        guard name.hasPrefix("Profile") else { return false }
        let suffix = name.dropFirst("Profile".count)
        return !suffix.isEmpty && suffix.allSatisfy(\.isNumber)
    }
}
