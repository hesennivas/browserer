import Foundation

/// A link that was opened in a target, as listed in the menu bar's Recent Links.
public struct RecentLink: Hashable, Identifiable, Sendable {
    public let id: UUID
    public let url: URL
    /// The target it was opened in. Kept whole so the link can be reopened even if the target
    /// later disappears from discovery; callers should prefer a fresh target with the same `targetID`.
    public let target: BrowserTarget
    public let sourceBundleID: String?
    public let openedAt: Date

    public init(id: UUID = UUID(), url: URL, target: BrowserTarget, sourceBundleID: String?, openedAt: Date) {
        self.id = id
        self.url = url
        self.target = target
        self.sourceBundleID = sourceBundleID
        self.openedAt = openedAt
    }

    public var targetID: TargetID { target.id }
    public var targetName: String { target.displayName }

    /// Short label for menus: host and path without scheme, query or fragment, cut to `maxLength`
    /// characters with a trailing ellipsis when longer.
    public func menuTitle(maxLength: Int = 50) -> String {
        var label = url.host() ?? ""
        let path = url.path()
        if path != "/" { label += path }
        if label.isEmpty { label = url.absoluteString }
        guard label.count > maxLength, maxLength > 1 else { return label }
        return String(label.prefix(maxLength - 1)) + "\u{2026}"
    }
}

/// In-memory history of the most recently opened links, newest first.
///
/// A fixed-size ring: once `capacity` entries are stored, recording a new link drops the oldest.
/// Reopening a link that is already listed in the same target moves it to the front instead of
/// adding a duplicate row. Nothing is written to disk (privacy); history lasts for the session.
@MainActor
public final class RecentLinksStore {
    public static let defaultCapacity = 20

    public let capacity: Int
    /// Newest first.
    public private(set) var entries: [RecentLink] = []
    /// Called on the main actor after `entries` changed.
    public var onChange: (@MainActor () -> Void)?

    public init(capacity: Int = defaultCapacity) {
        precondition(capacity > 0, "RecentLinksStore capacity must be positive")
        self.capacity = capacity
    }

    public var isEmpty: Bool { entries.isEmpty }

    public func record(_ link: InterceptedLink, in target: BrowserTarget, at date: Date = Date()) {
        entries.removeAll { $0.url == link.url && $0.targetID == target.id }
        entries.insert(
            RecentLink(url: link.url, target: target, sourceBundleID: link.sourceBundleID, openedAt: date),
            at: 0
        )
        if entries.count > capacity {
            entries.removeLast(entries.count - capacity)
        }
        onChange?()
    }

    public func entry(id: RecentLink.ID) -> RecentLink? {
        entries.first { $0.id == id }
    }

    public func removeAll() {
        guard !entries.isEmpty else { return }
        entries.removeAll()
        onChange?()
    }
}
