import Foundation
import Testing
@testable import BrowsererCore

@Suite("FuzzyMatcher")
struct FuzzyMatcherTests {
    @Test func matchesSubsequenceCaseInsensitively() {
        #expect(FuzzyMatcher.score(query: "gc", candidate: "Google Chrome") != nil)
        #expect(FuzzyMatcher.score(query: "ff", candidate: "Firefox") != nil)
        #expect(FuzzyMatcher.score(query: "chr", candidate: "Google Chrome") != nil)
        #expect(FuzzyMatcher.score(query: "xyz", candidate: "Safari") == nil)
    }

    @Test func ranksExactAndPrefixAndBoundaryHigher() {
        let items = ["Chromium", "Google Chrome", "Chrome", "Arc"]
        let ranked = FuzzyMatcher.filter(items, query: "chrome") { $0 }.map(\.item)
        #expect(ranked == ["Chrome", "Google Chrome"])

        let gcRanked = FuzzyMatcher.filter(["Brave Browser", "Google Chrome", "Orion"], query: "gc") { $0 }.map(\.item)
        #expect(gcRanked == ["Google Chrome"])
    }

    @Test func emptyQueryPreservesOriginalOrder() {
        let items = ["Safari", "Arc", "Firefox"]
        let ranked = FuzzyMatcher.filter(items, query: "") { $0 }.map(\.item)
        #expect(ranked == items)
    }

    @Test func prefersConsecutiveMatchOverScatteredMatch() {
        let items = ["Firefox Developer Edition", "Firefox"]
        let ranked = FuzzyMatcher.filter(items, query: "fox") { $0 }.map(\.item)
        #expect(ranked.first == "Firefox")
    }
}
