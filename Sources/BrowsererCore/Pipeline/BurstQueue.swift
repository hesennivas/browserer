import Foundation

/// FIFO buffer for links that arrive while the picker is already showing one, plus the duplicate
/// filter that guards the whole pipeline.
///
/// A value type: the `LinkCoordinator` owns the only instance and mutates it on the main actor, so no
/// reference semantics or locking are needed, and tests can build and inspect queues directly.
///
/// Two independent operations:
/// - `admit(_:)` is the duplicate gate. Some apps send the same URL twice in quick succession; a link
///   whose `url` equals one admitted less than `duplicateWindow` earlier is rejected. Time is taken
///   from `InterceptedLink.receivedAt`, so the queue has no clock of its own. Every incoming link
///   goes through the gate, whether it ends up routed, presented or queued.
/// - `enqueue(_:)` / `dequeue()` are a bounded FIFO. When full, the oldest waiting link is dropped
///   to make room, so a runaway sender cannot grow memory without bound and the most recent clicks win.
public struct BurstQueue: Sendable {
    public static let defaultCapacity = 50
    public static let defaultDuplicateWindow: TimeInterval = 1

    /// Maximum number of waiting links.
    public let capacity: Int
    /// Arrivals of the same URL closer together than this are treated as one.
    public let duplicateWindow: TimeInterval

    /// Waiting links, oldest first.
    public private(set) var links: [InterceptedLink] = []
    /// Admission time of each URL seen within the last `duplicateWindow`.
    private var lastAdmitted: [URL: Date] = [:]

    public init(capacity: Int = defaultCapacity, duplicateWindow: TimeInterval = defaultDuplicateWindow) {
        precondition(capacity > 0, "BurstQueue capacity must be positive")
        self.capacity = capacity
        self.duplicateWindow = duplicateWindow
    }

    public var count: Int { links.count }
    public var isEmpty: Bool { links.isEmpty }

    /// Records the arrival of `link` and reports whether it should be processed.
    /// Returns `false` for an exact duplicate of a URL admitted less than `duplicateWindow` before it.
    /// The window is measured from the last admitted arrival, not from rejected duplicates.
    public mutating func admit(_ link: InterceptedLink) -> Bool {
        let now = link.receivedAt
        lastAdmitted = lastAdmitted.filter { abs(now.timeIntervalSince($0.value)) < duplicateWindow }
        if lastAdmitted[link.url] != nil { return false }
        lastAdmitted[link.url] = now
        return true
    }

    /// Appends `link`. When the queue is full the oldest waiting link is removed and returned.
    @discardableResult
    public mutating func enqueue(_ link: InterceptedLink) -> InterceptedLink? {
        var evicted: InterceptedLink?
        if links.count >= capacity {
            evicted = links.removeFirst()
        }
        links.append(link)
        return evicted
    }

    /// Removes and returns the oldest waiting link.
    public mutating func dequeue() -> InterceptedLink? {
        links.isEmpty ? nil : links.removeFirst()
    }

    /// Drops every waiting link. The duplicate filter keeps its memory.
    public mutating func removeAll() {
        links.removeAll()
    }
}
