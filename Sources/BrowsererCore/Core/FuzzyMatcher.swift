import Foundation

/// Case-insensitive ranked subsequence matcher for filtering browser targets in the picker.
public enum FuzzyMatcher {
    public struct Match<Item: Sendable>: Sendable {
        public let item: Item
        public let score: Int
        public let matchedIndices: [Int]

        public init(item: Item, score: Int, matchedIndices: [Int]) {
            self.item = item
            self.score = score
            self.matchedIndices = matchedIndices
        }
    }

    /// Scores `query` against `candidate`. Returns `nil` if `query` is not a subsequence of `candidate`.
    public static func score(query: String, candidate: String) -> (score: Int, indices: [Int])? {
        if query.isEmpty {
            return (0, [])
        }

        let queryChars = Array(query.lowercased())
        let originalChars = Array(candidate)
        let candidateChars = Array(candidate.lowercased())

        // Fast fail when query is longer than candidate.
        guard queryChars.count <= candidateChars.count else { return nil }

        // Find the best subsequence alignment greedily with word-boundary preference.
        guard let indices = bestMatchIndices(
            query: queryChars,
            candidateLower: candidateChars,
            candidateOriginal: originalChars
        ) else {
            return nil
        }

        var total = 0
        if candidateChars == queryChars {
            total += 100
        }
        if indices.first == 0 {
            total += 25
        }

        var consecutive = 0
        for (i, pos) in indices.enumerated() {
            if i > 0 {
                let prev = indices[i - 1]
                if pos == prev + 1 {
                    consecutive += 1
                    total += 15 + consecutive * 2
                } else {
                    consecutive = 0
                    total -= (pos - prev - 1)
                }
            }
            if isWordBoundary(at: pos, original: originalChars) {
                total += (pos == 0) ? 30 : 20
            }
        }

        // Mild tie-breaker favoring shorter candidates.
        total -= max(0, candidateChars.count - queryChars.count)

        return (total, indices)
    }

    /// Filters and ranks `items` by `query`, preserving original order on equal scores.
    public static func filter<Item: Sendable>(
        _ items: [Item],
        query: String,
        text: (Item) -> String
    ) -> [Match<Item>] {
        if query.isEmpty {
            return items.map { Match(item: $0, score: 0, matchedIndices: []) }
        }

        var indexed: [(offset: Int, match: Match<Item>)] = []
        indexed.reserveCapacity(items.count)

        for (offset, item) in items.enumerated() {
            if let result = score(query: query, candidate: text(item)) {
                indexed.append((offset, Match(item: item, score: result.score, matchedIndices: result.indices)))
            }
        }

        indexed.sort { lhs, rhs in
            if lhs.match.score != rhs.match.score {
                return lhs.match.score > rhs.match.score
            }
            return lhs.offset < rhs.offset
        }

        return indexed.map(\.match)
    }

    private static func bestMatchIndices(
        query: [Character],
        candidateLower: [Character],
        candidateOriginal: [Character]
    ) -> [Int]? {
        // First verify a match exists at all and find earliest rightmost positions so we know
        // whether a word-boundary match still leaves room for the rest of the query.
        let qCount = query.count
        let cCount = candidateLower.count
        var rightmost = Array(repeating: -1, count: qCount)

        var qi = qCount - 1
        var ci = cCount - 1
        while qi >= 0 && ci >= 0 {
            if candidateLower[ci] == query[qi] {
                rightmost[qi] = ci
                qi -= 1
            }
            ci -= 1
        }
        guard qi < 0 else { return nil }

        // Forward scan: prefer consecutive continuation or word boundary within valid window.
        var chosen: [Int] = []
        chosen.reserveCapacity(qCount)
        var searchStart = 0

        for idx in 0..<qCount {
            let target = query[idx]
            let limit = rightmost[idx]
            var bestPos: Int?
            var bestRank = Int.min

            for pos in searchStart...limit where candidateLower[pos] == target {
                var rank = 0
                if let prev = chosen.last, pos == prev + 1 {
                    rank += 40
                }
                if isWordBoundary(at: pos, original: candidateOriginal) {
                    rank += (pos == 0) ? 35 : 30
                }
                // Slight preference for earlier position among equal ranks.
                rank -= pos
                if rank > bestRank {
                    bestRank = rank
                    bestPos = pos
                }
            }

            guard let pos = bestPos else { return nil }
            chosen.append(pos)
            searchStart = pos + 1
        }

        return chosen
    }

    private static func isWordBoundary(at index: Int, original: [Character]) -> Bool {
        if index == 0 { return true }
        let prev = original[index - 1]
        if prev == " " || prev == "-" || prev == "_" || prev == "." || prev == "/" {
            return true
        }
        let curr = original[index]
        if prev.isLowercase && curr.isUppercase {
            return true
        }
        return false
    }
}
