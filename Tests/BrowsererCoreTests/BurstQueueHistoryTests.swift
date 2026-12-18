import Foundation
import Testing
@testable import BrowsererCore

private let t0 = Date(timeIntervalSinceReferenceDate: 1_000_000)

private func link(_ string: String, at offset: TimeInterval = 0, source: String? = nil) -> InterceptedLink {
    InterceptedLink(url: URL(string: string)!, sourceBundleID: source, receivedAt: t0.addingTimeInterval(offset))
}

private func target(_ bundleID: String, profile: String? = nil) -> BrowserTarget {
    BrowserTarget(
        bundleID: bundleID,
        appName: bundleID,
        appURL: URL(fileURLWithPath: "/Applications/\(bundleID).app"),
        profile: profile.map { BrowserProfile(id: $0, name: $0) }
    )
}

// `#expect` cannot call mutating members directly; these forward through `inout`.
private func admit(_ queue: inout BurstQueue, _ link: InterceptedLink) -> Bool { queue.admit(link) }
private func enqueue(_ queue: inout BurstQueue, _ link: InterceptedLink) -> InterceptedLink? { queue.enqueue(link) }
private func dequeue(_ queue: inout BurstQueue) -> InterceptedLink? { queue.dequeue() }

@Suite("BurstQueue")
struct BurstQueueTests {
    @Test func drainsInArrivalOrder() {
        var queue = BurstQueue()
        let links = (0..<3).map { link("https://example.com/\($0)") }
        for l in links { queue.enqueue(l) }
        #expect(queue.count == 3)
        #expect(dequeue(&queue) == links[0])
        #expect(dequeue(&queue) == links[1])
        #expect(dequeue(&queue) == links[2])
        #expect(dequeue(&queue) == nil)
        #expect(queue.isEmpty)
    }

    @Test func dropsOldestWhenFull() {
        var queue = BurstQueue(capacity: 3)
        let links = (0..<5).map { link("https://example.com/\($0)") }
        #expect(enqueue(&queue, links[0]) == nil)
        #expect(enqueue(&queue, links[1]) == nil)
        #expect(enqueue(&queue, links[2]) == nil)
        #expect(enqueue(&queue, links[3]) == links[0])
        #expect(enqueue(&queue, links[4]) == links[1])
        #expect(queue.links == Array(links[2...]))
    }

    @Test func defaultCapacityIsBounded() {
        var queue = BurstQueue()
        for i in 0..<(BurstQueue.defaultCapacity + 10) {
            queue.enqueue(link("https://example.com/\(i)"))
        }
        #expect(queue.count == BurstQueue.defaultCapacity)
        #expect(queue.links.first?.url.path() == "/10")
    }

    @Test func rejectsDuplicateWithinWindow() {
        var queue = BurstQueue()
        #expect(admit(&queue, link("https://example.com/a", at: 0)))
        #expect(!admit(&queue, link("https://example.com/a", at: 0.2)))
        #expect(!admit(&queue, link("https://example.com/a", at: 0.99)))
    }

    @Test func admitsSameURLAfterWindow() {
        var queue = BurstQueue()
        #expect(admit(&queue, link("https://example.com/a", at: 0)))
        #expect(admit(&queue, link("https://example.com/a", at: 1.0)))
        #expect(!admit(&queue, link("https://example.com/a", at: 1.5)))
    }

    @Test func windowIsMeasuredFromLastAdmittedArrival() {
        var queue = BurstQueue()
        #expect(admit(&queue, link("https://example.com/a", at: 0)))
        #expect(!admit(&queue, link("https://example.com/a", at: 0.8)))
        // 1.2 s after the admitted arrival, although only 0.4 s after the rejected one.
        #expect(admit(&queue, link("https://example.com/a", at: 1.2)))
    }

    @Test func differentURLsAreNotDuplicates() {
        var queue = BurstQueue()
        #expect(admit(&queue, link("https://example.com/a", at: 0)))
        #expect(admit(&queue, link("https://example.com/b", at: 0)))
        #expect(admit(&queue, link("https://example.com/a?x=1", at: 0)))
        #expect(admit(&queue, link("http://example.com/a", at: 0)))
    }

    @Test func customWindow() {
        var queue = BurstQueue(duplicateWindow: 0.1)
        #expect(admit(&queue, link("https://example.com/a", at: 0)))
        #expect(admit(&queue, link("https://example.com/a", at: 0.2)))
    }
}

@Suite("RecentLinksStore")
@MainActor
struct RecentLinksStoreTests {
    @Test func newestFirst() {
        let store = RecentLinksStore()
        store.record(link("https://a.example/", source: "com.tinyspeck.slackmacgap"), in: target("com.apple.Safari"), at: t0)
        store.record(link("https://b.example/"), in: target("com.google.Chrome", profile: "Profile 1"), at: t0 + 1)

        #expect(store.entries.map(\.url.host) == ["b.example", "a.example"])
        let newest = try! #require(store.entries.first)
        #expect(newest.targetID == TargetID(bundleID: "com.google.Chrome", profileID: "Profile 1"))
        #expect(newest.targetName == "com.google.Chrome - Profile 1")
        #expect(newest.openedAt == t0 + 1)
        #expect(store.entries.last?.sourceBundleID == "com.tinyspeck.slackmacgap")
    }

    @Test func ringBufferWrapsAround() {
        let store = RecentLinksStore(capacity: 20)
        for i in 0..<25 {
            store.record(link("https://example.com/\(i)"), in: target("com.apple.Safari"))
        }
        #expect(store.entries.count == 20)
        #expect(store.entries.first?.url.path() == "/24")
        #expect(store.entries.last?.url.path() == "/5")
    }

    @Test func reopeningMovesEntryToFront() {
        let store = RecentLinksStore()
        let safari = target("com.apple.Safari")
        store.record(link("https://a.example/"), in: safari)
        store.record(link("https://b.example/"), in: safari)
        store.record(link("https://a.example/"), in: safari)
        #expect(store.entries.map(\.url.host) == ["a.example", "b.example"])

        // Same URL in another target is a separate entry.
        store.record(link("https://b.example/"), in: target("com.google.Chrome"))
        #expect(store.entries.count == 3)
    }

    @Test func notifiesAndClears() {
        let store = RecentLinksStore()
        var changes = 0
        store.onChange = { changes += 1 }
        store.record(link("https://a.example/"), in: target("com.apple.Safari"))
        #expect(changes == 1)
        let id = try! #require(store.entries.first?.id)
        #expect(store.entry(id: id)?.url.host == "a.example")

        store.removeAll()
        #expect(store.isEmpty)
        #expect(changes == 2)
        store.removeAll()
        #expect(changes == 2)
    }

    @Test func menuTitle() {
        let safari = target("com.apple.Safari")
        func title(_ s: String, max: Int = 50) -> String {
            RecentLink(url: URL(string: s)!, target: safari, sourceBundleID: nil, openedAt: t0).menuTitle(maxLength: max)
        }
        #expect(title("https://github.com/") == "github.com")
        #expect(title("https://github.com") == "github.com")
        #expect(title("https://github.com/apple/swift?tab=readme#top") == "github.com/apple/swift")
        #expect(title("https://example.com/abcdefghij", max: 12) == "example.com\u{2026}")
        #expect(title("https://example.com/abcdefghij", max: 12).count == 12)
    }
}
