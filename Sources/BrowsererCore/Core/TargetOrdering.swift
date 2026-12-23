import Foundation

/// Pure ordering, visibility, and folder-expansion logic for `BrowserRegistry`.
public enum TargetOrdering {
    /// Applies user ordering and hidden filtering to discovered targets.
    ///
    /// - `allTargets`: every target (visible browsers, hidden browsers, native hand-off apps,
    ///   and rule-targeted apps), with IDs listed in `settings.order` placed first in that order
    ///   and the remaining targets following in their default order.
    /// - `visibleTargets`: the targets the picker offers (`pickerTargets`), in user order.
    public static func organize(
        browsers: [BrowserTarget],
        nativeApps: [BrowserTarget],
        settings: TargetSettings
    ) -> (visible: [BrowserTarget], all: [BrowserTarget]) {
        let combined = browsers + nativeApps
        let orderedAll = applyOrder(combined, preferredOrder: settings.order)
        return (visible: pickerTargets(in: orderedAll, settings: settings), all: orderedAll)
    }

    /// How many browsers the picker starts with before the user selects any.
    public static let startingSelectionCount = 4
    /// The same for a user who already hid the browsers they do not want: what is left is their choice.
    public static let curatedSelectionCount = 8

    /// The targets the picker offers from `ordered`, keeping its order. Only browsers: native apps
    /// are reached through rules and hand-offs.
    ///
    /// With `onlySelected`, these are the selected browsers. Until the user has selected any (or
    /// when none of them is installed any more) they are the first few web browsers, never
    /// everything, so the picker is not empty and stays small.
    public static func pickerTargets(in ordered: [BrowserTarget], settings: TargetSettings) -> [BrowserTarget] {
        let browsers = ordered.filter { $0.kind == .browser }
        if settings.onlySelected {
            let selected = browsers.filter { isSelected($0.id, in: settings.selected) }
            if !selected.isEmpty { return selected }
        }
        let hidden = Set(settings.hidden)
        let shown = browsers.filter { !hidden.contains($0.id) }
        guard settings.onlySelected else { return shown }
        // Hiding some was already a choice: keep what is left.
        guard hidden.isEmpty else { return Array(shown.prefix(curatedSelectionCount)) }
        let known = shown.filter { BrowserFamily.isKnownBrowser(bundleID: $0.bundleID) }
        return Array((known.count > 1 ? known : shown).prefix(startingSelectionCount))
    }

    /// Whether `selected` names the target. A browser and its profiles stand for each other, so
    /// turning `browser_profiles` on or off never makes a selected browser disappear.
    static func isSelected(_ id: TargetID, in selected: [TargetID]) -> Bool {
        selected.contains { choice in
            choice == id || (choice.bundleID == id.bundleID && (choice.profileID == nil || id.profileID == nil))
        }
    }

    /// Places targets listed in `preferredOrder` first (in that order), followed by the rest
    /// preserving their incoming order.
    public static func applyOrder(
        _ targets: [BrowserTarget],
        preferredOrder: [TargetID]
    ) -> [BrowserTarget] {
        guard !preferredOrder.isEmpty, targets.count > 1 else { return targets }

        var byID: [TargetID: BrowserTarget] = [:]
        byID.reserveCapacity(targets.count)
        for target in targets {
            byID[target.id] = target
        }

        var result: [BrowserTarget] = []
        result.reserveCapacity(targets.count)
        var emitted: Set<TargetID> = []
        emitted.reserveCapacity(targets.count)

        for id in preferredOrder {
            if let target = byID[id], emitted.insert(id).inserted {
                result.append(target)
            }
        }

        for target in targets where emitted.insert(target.id).inserted {
            result.append(target)
        }

        return result
    }

    /// Expands `~` in configured `app_folders` without touching disk.
    public static func expandAppFolders(
        _ rawFolders: [String],
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> [URL] {
        var urls: [URL] = []
        var seen: Set<String> = []

        for raw in rawFolders {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }

            let url: URL
            if trimmed == "~" {
                url = homeDirectory.standardizedFileURL
            } else if trimmed.hasPrefix("~/") {
                url = homeDirectory
                    .appendingPathComponent(String(trimmed.dropFirst(2)), isDirectory: true)
                    .standardizedFileURL
            } else {
                url = URL(fileURLWithPath: trimmed, isDirectory: true).standardizedFileURL
            }

            if seen.insert(url.path).inserted {
                urls.append(url)
            }
        }

        return urls
    }
}
