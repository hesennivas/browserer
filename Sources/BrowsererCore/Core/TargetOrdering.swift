import Foundation

/// Pure ordering, visibility, and folder-expansion logic for `BrowserRegistry`.
public enum TargetOrdering {
    /// Applies user ordering and hidden filtering to discovered targets.
    ///
    /// - `allTargets`: every target (visible browsers, hidden browsers, native hand-off apps,
    ///   and rule-targeted apps), with IDs listed in `settings.order` placed first in that order
    ///   and the remaining targets following in their default order.
    /// - `visibleTargets`: only `.browser` targets not listed in `settings.hidden`, in user order.
    public static func organize(
        browsers: [BrowserTarget],
        nativeApps: [BrowserTarget],
        settings: TargetSettings
    ) -> (visible: [BrowserTarget], all: [BrowserTarget]) {
        let combined = browsers + nativeApps
        let orderedAll = applyOrder(combined, preferredOrder: settings.order)
        let hidden = Set(settings.hidden)
        let visible = orderedAll.filter { $0.kind == .browser && !hidden.contains($0.id) }
        return (visible: visible, all: orderedAll)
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
