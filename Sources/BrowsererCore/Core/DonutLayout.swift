import Foundation

/// Geometry of the donut picker: equal zones around the pointer, the first one centered at the top
/// and the rest following clockwise, so a target is always in the same direction.
///
/// Offsets are measured from the center with y pointing up, as on the screen. Angles are in radians,
/// clockwise from the top.
public struct DonutLayout: Hashable, Sendable {
    /// Where the pointer is relative to the ring.
    public enum Region: Hashable, Sendable {
        /// Inside the hole. `aimedAt` is the zone in the pointer's direction, or nil too close to
        /// the center to tell.
        case hole(aimedAt: Int?)
        case zone(Int)
        /// Past the ring, in the direction of the zone.
        case beyond(Int)
    }

    public static let thickness: Double = 66
    /// The ring's middle radius while the zones have room, and the width each zone needs there.
    /// More zones than fit make the ring wider instead of the zones smaller.
    private static let baseMiddleRadius: Double = 92
    private static let zoneWidth: Double = 58
    /// Movement around the center that does not point anywhere yet.
    private static let aimRadius: Double = 12

    public let zoneCount: Int
    public let innerRadius: Double
    public let outerRadius: Double

    public init(zoneCount: Int) {
        self.zoneCount = max(0, zoneCount)
        let middle = max(Self.baseMiddleRadius, (Double(self.zoneCount) * Self.zoneWidth / (2 * .pi)).rounded(.up))
        innerRadius = middle - Self.thickness / 2
        outerRadius = middle + Self.thickness / 2
    }

    public var middleRadius: Double { (innerRadius + outerRadius) / 2 }

    /// The angle a zone covers.
    public var sweep: Double { zoneCount > 0 ? 2 * .pi / Double(zoneCount) : 2 * .pi }

    /// The direction of the middle of zone `index`.
    public func middleAngle(of index: Int) -> Double { Double(index) * sweep }

    /// The offset of the point at `radius` in direction `angle`.
    public static func offset(angle: Double, radius: Double) -> (dx: Double, dy: Double) {
        (dx: sin(angle) * radius, dy: cos(angle) * radius)
    }

    /// Nil only when there are no zones.
    public func region(dx: Double, dy: Double) -> Region? {
        guard zoneCount > 0 else { return nil }
        let distance = (dx * dx + dy * dy).squareRoot()
        if distance < Self.aimRadius { return .hole(aimedAt: nil) }
        let index = zone(dx: dx, dy: dy)
        if distance < innerRadius { return .hole(aimedAt: index) }
        return distance < outerRadius ? .zone(index) : .beyond(index)
    }

    private func zone(dx: Double, dy: Double) -> Int {
        // Half a zone further, so that zones start at a multiple of `sweep`.
        var angle = atan2(dx, dy) + sweep / 2
        if angle < 0 { angle += 2 * .pi }
        return Int(angle / sweep) % zoneCount
    }
}

/// Decides which zone the pointer picks, and when.
///
/// Crossing the ring picks at once, so a flick works. Stopping inside a zone picks after a short
/// dwell, long enough to slide over to the next zone when the pointer entered beside the right one,
/// and going back to the middle picks nothing.
///
/// A donut that follows a picked link (several arrived together) appears while the pointer is still
/// moving from that pick. It starts `isSettling`: it moves along with the pointer and picks nothing
/// until the pointer rests.
///
/// The owner reports pointer movement, and calls `tick` once `deadline` is reached.
public struct DonutTracker: Sendable {
    public enum Action: Hashable, Sendable {
        case none
        /// The pointer moved before settling: center the donut on it.
        case follow
        /// The pointer came to rest: the donut stays here from now on.
        case settle
        case pick(Int)
    }

    /// How long the pointer stays in one zone before the zone is picked.
    public static let dwell: TimeInterval = 0.12
    /// How long the pointer rests before a donut that follows it stays put.
    public static let settleTime: TimeInterval = 0.15

    public let layout: DonutLayout
    /// The zone that would be opened, by pointer or keyboard.
    public private(set) var highlighted: Int?
    public private(set) var isSettling: Bool
    /// When `tick` is due; nil while there is nothing to wait for.
    public private(set) var deadline: TimeInterval?

    /// The zone the pointer is in, waiting for the dwell.
    private var entered: Int?
    private var highlightFollowsPointer = false

    public init(layout: DonutLayout, settlingAt now: TimeInterval? = nil) {
        self.layout = layout
        isSettling = now != nil
        deadline = now.map { $0 + Self.settleTime }
    }

    public mutating func pointerMoved(dx: Double, dy: Double, at now: TimeInterval) -> Action {
        if isSettling {
            deadline = now + Self.settleTime
            return .follow
        }
        guard let region = layout.region(dx: dx, dy: dy) else { return .none }
        switch region {
        case let .hole(aimedAt):
            entered = nil
            deadline = nil
            // Jitter around the center leaves a zone chosen with the arrow keys alone.
            if aimedAt != nil || highlightFollowsPointer { point(at: aimedAt) }
            return .none
        case let .zone(index):
            point(at: index)
            if entered != index {
                entered = index
                deadline = now + Self.dwell
            }
            // The pointer may move all through the dwell: do not depend on `tick` alone.
            return tick(at: now)
        case let .beyond(index):
            point(at: index)
            deadline = nil
            return .pick(index)
        }
    }

    public mutating func tick(at now: TimeInterval) -> Action {
        guard let deadline, now >= deadline else { return .none }
        self.deadline = nil
        if isSettling {
            isSettling = false
            return .settle
        }
        return entered.map(Action.pick) ?? .none
    }

    /// Moves the highlight by keyboard, clockwise for a positive `step`. The first press
    /// highlights the first zone (or the last one, going back).
    public mutating func moveHighlight(by step: Int) {
        let count = layout.zoneCount
        guard count > 0 else { return }
        if let highlighted {
            self.highlighted = ((highlighted + step) % count + count) % count
        } else {
            highlighted = step > 0 ? 0 : count - 1
        }
        highlightFollowsPointer = false
    }

    private mutating func point(at index: Int?) {
        highlighted = index
        highlightFollowsPointer = index != nil
    }
}

/// Modifier keys pressed on purpose for the choice, as opposed to those still held from clicking
/// the link (Option to force the picker, or Command, which many apps need to open a link at all).
/// The donut picks within a fraction of a second of that click, so a key held since then would
/// otherwise open a private window or save a rule. It counts again once released.
public struct FreshModifiers: Sendable {
    private var held: Set<ModifierKey>

    public init(heldAtStart: Set<ModifierKey>) {
        held = heldAtStart
    }

    /// The keys in `down` that were pressed after the start.
    public mutating func update(down: Set<ModifierKey>) -> Set<ModifierKey> {
        held.formIntersection(down)
        return down.subtracting(held)
    }
}
