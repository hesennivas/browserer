import Foundation

/// Pure helpers behind the Targets tab of Settings: ordering, visibility and hotkeys.
public enum TargetListEditing {
    /// `targets` sorted the way `[targets] order` asks: listed targets first, in that order,
    /// then the rest in their current order.
    public static func ordered(_ targets: [BrowserTarget], by order: [TargetID]) -> [BrowserTarget] {
        guard !order.isEmpty else { return targets }
        var rank: [TargetID: Int] = [:]
        for (index, id) in order.enumerated() where rank[id] == nil {
            rank[id] = index
        }
        return targets.enumerated()
            .sorted { lhs, rhs in
                switch (rank[lhs.element.id], rank[rhs.element.id]) {
                case let (l?, r?): l < r
                case (.some, nil): true
                case (nil, .some): false
                case (nil, nil): lhs.offset < rhs.offset
                }
            }
            .map(\.element)
    }

    /// `ids` with the elements at `offsets` moved to before the element that was at `destination`,
    /// with the semantics of SwiftUI's `onMove`.
    public static func moving<Element>(_ ids: [Element], fromOffsets offsets: IndexSet, toOffset destination: Int) -> [Element] {
        let valid = offsets.filter { $0 >= 0 && $0 < ids.count }
        guard !valid.isEmpty else { return ids }
        let moved = valid.map { ids[$0] }
        var remaining: [Element] = []
        remaining.reserveCapacity(ids.count)
        for (index, element) in ids.enumerated() where !valid.contains(index) {
            remaining.append(element)
        }
        let clamped = max(0, min(destination, ids.count))
        let insertAt = clamped - valid.filter { $0 < clamped }.count
        remaining.insert(contentsOf: moved, at: insertAt)
        return remaining
    }

    /// `hidden` with `id` added or removed, keeping the existing order.
    public static func settingHidden(_ isHidden: Bool, for id: TargetID, in hidden: [TargetID]) -> [TargetID] {
        if isHidden {
            return hidden.contains(id) ? hidden : hidden + [id]
        }
        return hidden.filter { $0 != id }
    }

    /// The new `selected` after adding or removing `id`. It spells out every target in `current`
    /// (what the picker shows now), so a browser that stood for all of its profiles becomes the
    /// profiles that are left. Selected targets that are not installed at the moment are kept.
    public static func settingSelected(
        _ isSelected: Bool,
        for id: TargetID,
        current: [TargetID],
        selected: [TargetID],
        known: [TargetID]
    ) -> [TargetID] {
        let knownBundles = Set(known.map(\.bundleID))
        let missing = selected.filter { !knownBundles.contains($0.bundleID) }
        let kept = current.filter { $0 != id }
        return kept + (isSelected ? [id] : []) + missing
    }

    /// The configured key typed into a hotkey field, normalized, or nil when it is not a single
    /// letter or digit 1-9.
    public static func normalizedHotkey(_ text: String) -> Character? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard trimmed.count == 1, let char = trimmed.first else { return nil }
        return HotkeyAssigner.normalizedHotkey(char)
    }

    public enum HotkeyIssue: Hashable, Sendable, CustomStringConvertible {
        /// The configured value is not a single letter or digit 1-9.
        case invalid(String)
        /// Another shown target is configured with the same key; `winner` is the one that gets it.
        case duplicate(key: Character, others: [String], isWinner: Bool)

        public var description: String {
            switch self {
            case let .invalid(value):
                "\"\(value)\" is not a single letter or digit 1-9"
            case let .duplicate(key, others, isWinner):
                isWinner
                    ? "\(String(key).uppercased()) is also set for \(others.joined(separator: ", "))"
                    : "\(String(key).uppercased()) is taken by \(others.joined(separator: ", ")); this target gets another key"
            }
        }
    }

    /// Problems with the configured hotkeys of the shown targets (in picker order), keyed by target.
    public static func hotkeyIssues(hotkeys: [String: String], shown targets: [BrowserTarget]) -> [TargetID: HotkeyIssue] {
        var issues: [TargetID: HotkeyIssue] = [:]
        var byKey: [Character: [BrowserTarget]] = [:]
        for target in targets {
            guard let raw = hotkeys[target.id.rawValue] else { continue }
            guard let key = normalizedHotkey(raw) else {
                issues[target.id] = .invalid(raw)
                continue
            }
            byKey[key, default: []].append(target)
        }
        for (key, sharing) in byKey where sharing.count > 1 {
            for (index, target) in sharing.enumerated() {
                let others = sharing.filter { $0.id != target.id }.map(\.displayName)
                issues[target.id] = .duplicate(key: key, others: others, isWinner: index == 0)
            }
        }
        return issues
    }

    /// The key each shown target gets in the picker, configured or automatic.
    public static func effectiveHotkeys(hotkeys: [String: String], shown targets: [BrowserTarget]) -> [TargetID: Character] {
        var overrides: [TargetID: Character] = [:]
        for target in targets {
            if let raw = hotkeys[target.id.rawValue], let key = normalizedHotkey(raw) {
                overrides[target.id] = key
            }
        }
        return HotkeyAssigner.assign(for: targets, overrides: overrides)
    }
}
