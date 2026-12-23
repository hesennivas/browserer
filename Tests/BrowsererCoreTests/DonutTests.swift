import Foundation
import Testing
@testable import BrowsererCore

@Suite("Donut layout")
struct DonutLayoutTests {
    let four = DonutLayout(zoneCount: 4)

    @Test func zonesGoClockwiseFromTheTop() {
        #expect(four.region(dx: 0, dy: 90) == .zone(0))
        #expect(four.region(dx: 90, dy: 0) == .zone(1))
        #expect(four.region(dx: 0, dy: -90) == .zone(2))
        #expect(four.region(dx: -90, dy: 0) == .zone(3))
        // Both sides of the first zone, which spans the top.
        #expect(four.region(dx: -60, dy: 70) == .zone(0))
        #expect(four.region(dx: 60, dy: 70) == .zone(0))
        #expect(four.region(dx: 70, dy: 60) == .zone(1))
    }

    @Test func distanceDecidesTheRegion() {
        #expect(four.region(dx: 3, dy: 3) == .hole(aimedAt: nil))
        #expect(four.region(dx: 30, dy: 0) == .hole(aimedAt: 1))
        #expect(four.region(dx: four.innerRadius, dy: 0) == .zone(1))
        #expect(four.region(dx: four.outerRadius, dy: 0) == .beyond(1))
        #expect(DonutLayout(zoneCount: 0).region(dx: 90, dy: 0) == nil)
        #expect(DonutLayout(zoneCount: 1).region(dx: 0, dy: -90) == .zone(0))
    }

    @Test(arguments: 1...20) func everyZoneContainsItsMiddle(count: Int) {
        let layout = DonutLayout(zoneCount: count)
        for index in 0..<count {
            let middle = DonutLayout.offset(angle: layout.middleAngle(of: index), radius: layout.middleRadius)
            #expect(layout.region(dx: middle.dx, dy: middle.dy) == .zone(index))
        }
    }

    @Test func manyZonesWidenTheRing() {
        #expect(DonutLayout(zoneCount: 8).outerRadius == four.outerRadius)
        let many = DonutLayout(zoneCount: 16)
        #expect(many.outerRadius > four.outerRadius)
        #expect(many.outerRadius - many.innerRadius == DonutLayout.thickness)
    }
}

@Suite("Donut tracker")
struct DonutTrackerTests {
    private func makeTracker(settlingAt start: TimeInterval? = nil) -> DonutTracker {
        DonutTracker(layout: DonutLayout(zoneCount: 4), settlingAt: start)
    }

    @Test func aFlickAcrossTheRingPicksAtOnce() {
        var tracker = makeTracker()
        #expect(tracker.pointerMoved(dx: 20, dy: 0, at: 1) == .none)
        #expect(tracker.highlighted == 1)
        #expect(tracker.pointerMoved(dx: 400, dy: 10, at: 1.01) == .pick(1))
    }

    @Test func stoppingInAZonePicksAfterTheDwell() {
        var tracker = makeTracker()
        #expect(tracker.pointerMoved(dx: 0, dy: -80, at: 1) == .none)
        #expect(tracker.deadline == 1 + DonutTracker.dwell)
        #expect(tracker.tick(at: 1.05) == .none)
        #expect(tracker.tick(at: 1 + DonutTracker.dwell) == .pick(2))
    }

    @Test func movingWithinAZoneDoesNotRestartTheDwell() {
        var tracker = makeTracker()
        #expect(tracker.pointerMoved(dx: 0, dy: -80, at: 1) == .none)
        #expect(tracker.pointerMoved(dx: 4, dy: -85, at: 1.08) == .none)
        #expect(tracker.pointerMoved(dx: 8, dy: -90, at: 1.13) == .pick(2))
    }

    @Test func slidingToTheNextZoneRestartsTheDwell() {
        var tracker = makeTracker()
        #expect(tracker.pointerMoved(dx: 62, dy: 60, at: 1) == .none)
        #expect(tracker.highlighted == 1)
        #expect(tracker.pointerMoved(dx: 58, dy: 64, at: 1.1) == .none)
        #expect(tracker.highlighted == 0)
        #expect(tracker.tick(at: 1.13) == .none)
        #expect(tracker.tick(at: 1.1 + DonutTracker.dwell) == .pick(0))
    }

    @Test func goingBackToTheMiddlePicksNothing() {
        var tracker = makeTracker()
        #expect(tracker.pointerMoved(dx: 0, dy: 80, at: 1) == .none)
        #expect(tracker.pointerMoved(dx: 0, dy: 5, at: 1.05) == .none)
        #expect(tracker.highlighted == nil)
        #expect(tracker.deadline == nil)
        #expect(tracker.tick(at: 2) == .none)
    }

    @Test func aFollowUpWaitsForThePointerToRest() {
        var tracker = makeTracker(settlingAt: 1)
        #expect(tracker.pointerMoved(dx: 300, dy: 0, at: 1.1) == .follow)
        #expect(tracker.tick(at: 1.2) == .none)
        #expect(tracker.highlighted == nil)
        #expect(tracker.tick(at: 1.1 + DonutTracker.settleTime) == .settle)
        #expect(!tracker.isSettling)
        #expect(tracker.pointerMoved(dx: 300, dy: 0, at: 2) == .pick(1))
    }

    @Test func arrowKeysMoveTheHighlightAndSurviveJitter() {
        var tracker = makeTracker()
        tracker.moveHighlight(by: 1)
        #expect(tracker.highlighted == 0)
        tracker.moveHighlight(by: -1)
        #expect(tracker.highlighted == 3)
        #expect(tracker.pointerMoved(dx: 1, dy: 1, at: 1) == .none)
        #expect(tracker.highlighted == 3)
        #expect(tracker.deadline == nil)

        var empty = DonutTracker(layout: DonutLayout(zoneCount: 0))
        empty.moveHighlight(by: 1)
        #expect(empty.highlighted == nil)
        #expect(empty.pointerMoved(dx: 400, dy: 0, at: 1) == .none)
    }
}

@Suite("Fresh modifiers")
struct FreshModifiersTests {
    @Test func keysHeldFromTheClickDoNotCount() {
        var modifiers = FreshModifiers(heldAtStart: [.command])
        #expect(modifiers.update(down: [.command]) == [])
        #expect(modifiers.update(down: [.command, .shift]) == [.shift])
    }

    @Test func keysPressedAfterTheClickCount() {
        var modifiers = FreshModifiers(heldAtStart: [])
        #expect(modifiers.update(down: []) == [])
        #expect(modifiers.update(down: [.option]) == [.option])
        #expect(modifiers.update(down: [.command]) == [.command])
    }

    @Test func aReleasedKeyCountsAgain() {
        var modifiers = FreshModifiers(heldAtStart: [.option])
        #expect(modifiers.update(down: [.option]) == [])
        #expect(modifiers.update(down: []) == [])
        #expect(modifiers.update(down: [.option]) == [.option])
    }
}

@Suite("Picker selection")
struct PickerSelectionTests {
    private func browser(_ name: String, profile: String? = nil) -> BrowserTarget {
        BrowserTarget(
            bundleID: "test.\(name)", appName: name, appURL: URL(fileURLWithPath: "/Applications/\(name).app"),
            profile: profile.map { BrowserProfile(id: $0, name: $0) }
        )
    }

    private var six: [BrowserTarget] { ["A", "B", "C", "D", "E", "F"].map { browser($0) } }

    private func names(_ targets: [BrowserTarget], _ change: (inout TargetSettings) -> Void) -> [String] {
        var settings = TargetSettings()
        change(&settings)
        return TargetOrdering.pickerTargets(in: targets, settings: settings).map { $0.appName + ($0.profile?.id ?? "") }
    }

    @Test func everythingButHiddenByDefault() {
        #expect(names(six) { $0.hidden = ["test.B"] } == ["A", "C", "D", "E", "F"])
    }

    @Test func onlySelectedKeepsThePickerOrder() {
        #expect(names(six) { $0.onlySelected = true; $0.selected = ["test.E", "test.A"] } == ["A", "E"])
        // A selection is explicit: what is hidden from the full list does not matter.
        #expect(names(six) { $0.onlySelected = true; $0.selected = ["test.B"]; $0.hidden = ["test.B"] } == ["B"])
    }

    @Test func startsWithAFewUntilTheUserChooses() {
        #expect(names(six) { $0.onlySelected = true } == ["A", "B", "C", "D"])
        #expect(names(six) { $0.onlySelected = true; $0.hidden = ["test.A"] } == ["B", "C", "D", "E", "F"])
        #expect(names(six) { $0.onlySelected = true; $0.selected = ["test.gone"] } == ["A", "B", "C", "D"])
    }

    @Test func startsWithWebBrowsersRatherThanTools() {
        func app(_ id: String) -> BrowserTarget {
            BrowserTarget(bundleID: id, appName: id, appURL: URL(fileURLWithPath: "/Applications/\(id).app"))
        }
        let safari = app("com.apple.Safari"), chat = app("com.openai.codex"), arc = app("company.thebrowser.Browser")
        #expect(names([safari, chat, arc]) { $0.onlySelected = true } == [safari.appName, arc.appName])
        // A single browser would make a donut without a choice.
        #expect(names([safari, chat]) { $0.onlySelected = true } == [safari.appName, chat.appName])
    }

    @Test func browsersAndTheirProfilesStandForEachOther() {
        let profiles = [browser("A", profile: "1"), browser("A", profile: "2"), browser("B")]
        #expect(names(profiles) { $0.onlySelected = true; $0.selected = ["test.A"] } == ["A1", "A2"])
        #expect(names(profiles) { $0.onlySelected = true; $0.selected = ["test.A::2"] } == ["A2"])
        #expect(names(six) { $0.onlySelected = true; $0.selected = ["test.A::2"] } == ["A"])
    }

    @Test func theDonutOnlyHasSelectedTargets() {
        var config = AppConfig()
        #expect(!config.pickerTargets.onlySelected)
        config.general.pickerStyle = .donut
        #expect(config.pickerTargets.onlySelected)
        #expect(!config.targets.onlySelected)
    }

    @Test func shortNamesDropTheVendor() {
        #expect(PickerText.shortName(for: browser("Google Chrome")) == "Chrome")
        #expect(PickerText.shortName(for: browser("Microsoft Edge")) == "Edge")
        #expect(PickerText.shortName(for: browser("Brave Browser")) == "Brave")
        #expect(PickerText.shortName(for: browser("Safari")) == "Safari")
        #expect(PickerText.shortName(for: browser("Google Chrome", profile: "Work")) == "Work")
    }

    @Test func modifierHints() {
        #expect(PickerText.modifierHint(options: .default, always: false, host: "a.com") == nil)
        #expect(PickerText.modifierHint(options: .default, always: true, host: "a.com") == "Always open a.com here")
        #expect(PickerText.modifierHint(options: LaunchOptions(privateWindow: true), always: true, host: nil) == "Open in a private window")
    }
}
