import Foundation

/// Evaluates user routing rules and built-in native app hand-offs on the hot path.
///
/// Precedence (highest wins):
/// 1. `source_app` + exact host (optionally + `path_prefix`)
/// 2. `source_app` + wildcard host or `path_prefix`
/// 3. exact host (optionally + `path_prefix`)
/// 4. wildcard domain (`*.company.com` matches apex and subdomains, optionally + `path_prefix`)
/// 5. `source_app` catch-all
/// 6. `path_prefix` only
///
/// Within a tier: longer `path_prefix` first, then more host labels, then file order.
/// Empty rules and rules targeting uninstalled targets are skipped.
public struct RuleEngine: RuleEvaluating, Sendable {
    public init() {}

    public func route(
        _ link: InterceptedLink,
        config: AppConfig,
        targets: [BrowserTarget]
    ) -> RouteDecision? {
        if let forceModifier = config.general.forcePickerModifier,
           link.heldModifiers.contains(forceModifier)
        {
            return nil
        }

        guard !targets.isEmpty else { return nil }

        let linkHost = Self.normalizeHost(link.url.host(percentEncoded: false))
        let linkSource = link.sourceBundleID.flatMap(Self.normalizeNonEmptyASCII)
        let rawPath = link.url.path
        let linkPath = rawPath.isEmpty ? "/" : rawPath

        var bestMatch: (rank: MatchRank, target: BrowserTarget, rule: RoutingRule)?

        for (index, rule) in config.rules.enumerated() {
            let ruleSource = rule.sourceApp.flatMap(Self.normalizeNonEmptyASCII)
            let ruleHost = rule.host.flatMap(Self.parseHostPattern)
            let rulePath = Self.normalizeNonEmpty(rule.pathPrefix)

            // Reject invalid host patterns explicitly configured on a rule.
            if let rawHost = rule.host, !Self.trimASCIIWhitespace(rawHost).isEmpty, ruleHost == nil {
                continue
            }

            let hasSource = ruleSource != nil
            let hasHost = ruleHost != nil
            let hasPath = rulePath != nil

            // Empty rules (no conditions) are ignored.
            guard hasSource || hasHost || hasPath else { continue }

            let tier = Self.tier(hasSource: hasSource, hostPattern: ruleHost, hasPath: hasPath)
            let rank = MatchRank(
                tier: tier,
                pathLength: rulePath?.utf8.count ?? 0,
                hostLabels: ruleHost?.labelCount ?? 0,
                fileIndex: index
            )

            // Skip condition and target checks if a strictly better rule has already matched.
            if let currentBest = bestMatch, !(rank < currentBest.rank) {
                continue
            }

            if let ruleSource {
                guard linkSource == ruleSource else { continue }
            }

            if let ruleHost {
                guard let linkHost, ruleHost.matches(linkHost) else { continue }
            }

            if let rulePath {
                guard linkPath.hasPrefix(rulePath) else { continue }
            }

            // Skip rules whose target is not installed (fall through to lower-priority rules).
            guard let target = Self.resolveTarget(rule.target, in: targets) else { continue }

            bestMatch = (rank, target, rule)
        }

        if let bestMatch {
            return RouteDecision(target: bestMatch.target, url: link.url, rule: bestMatch.rule)
        }

        if config.general.nativeAppHandoff,
           let linkHost,
           let scheme = link.url.scheme,
           Self.isHTTPOrHTTPS(scheme)
        {
            return NativeAppHandoff.match(url: link.url, normalizedHost: linkHost, targets: targets)
        }

        return nil
    }

    // MARK: - Helpers

    /// Finds the target a rule names. Profiles are matched loosely so rules survive profile changes:
    /// a bundle-only id opens the browser without choosing a profile even when it lists profiles, and
    /// a profile id still opens that profile when the browser currently shows as a single target.
    static func resolveTarget(_ id: TargetID, in targets: [BrowserTarget]) -> BrowserTarget? {
        if let exact = targets.first(where: { $0.id == id }) {
            return exact
        }
        guard let app = targets.first(where: { $0.bundleID == id.bundleID }) else { return nil }
        let profile = id.profileID.map { profileID in
            targets.first(where: { $0.bundleID == id.bundleID && $0.profile?.id == profileID })?.profile
                ?? BrowserProfile(id: profileID, name: profileID)
        }
        return BrowserTarget(
            bundleID: app.bundleID,
            appName: app.appName,
            appURL: app.appURL,
            profile: profile,
            kind: app.kind
        )
    }

    private struct MatchRank: Comparable {
        let tier: Int
        let pathLength: Int
        let hostLabels: Int
        let fileIndex: Int

        /// Returns `true` when `lhs` has strictly higher precedence than `rhs`.
        static func < (lhs: MatchRank, rhs: MatchRank) -> Bool {
            if lhs.tier != rhs.tier { return lhs.tier < rhs.tier }
            if lhs.pathLength != rhs.pathLength { return lhs.pathLength > rhs.pathLength }
            if lhs.hostLabels != rhs.hostLabels { return lhs.hostLabels > rhs.hostLabels }
            return lhs.fileIndex < rhs.fileIndex
        }
    }

    private struct HostPattern {
        let domain: String
        let isWildcard: Bool
        let labelCount: Int

        func matches(_ host: String) -> Bool {
            if host == domain { return true }
            guard isWildcard else { return false }
            let hBytes = host.utf8
            let dBytes = domain.utf8
            guard hBytes.count > dBytes.count else { return false }
            let dotIndex = hBytes.index(hBytes.endIndex, offsetBy: -(dBytes.count + 1))
            guard hBytes[dotIndex] == 0x2E else { return false } // '.'
            let suffixStart = hBytes.index(after: dotIndex)
            return hBytes[suffixStart...].elementsEqual(dBytes)
        }
    }

    private static func tier(hasSource: Bool, hostPattern: HostPattern?, hasPath: Bool) -> Int {
        if hasSource {
            if let hostPattern {
                return hostPattern.isWildcard ? 2 : 1
            }
            return hasPath ? 2 : 5
        }
        if let hostPattern {
            return hostPattern.isWildcard ? 4 : 3
        }
        return 6
    }

    private static func parseHostPattern(_ raw: String) -> HostPattern? {
        let trimmed = trimASCIIWhitespace(raw)
        guard !trimmed.isEmpty else { return nil }

        let isWildcard: Bool
        let body: String
        if trimmed.hasPrefix("*.") {
            isWildcard = true
            body = String(trimmed.dropFirst(2))
        } else {
            isWildcard = false
            body = trimmed
        }

        guard let normalized = normalizeHost(body) else { return nil }
        let labels = normalized.utf8.reduce(1) { count, byte in byte == 0x2E ? count + 1 : count }
        return HostPattern(domain: normalized, isWildcard: isWildcard, labelCount: labels)
    }

    static func normalizeHost(_ rawHost: String?) -> String? {
        guard let rawHost, !rawHost.isEmpty else { return nil }
        guard var ascii = IDNA.toASCII(rawHost), !ascii.isEmpty else { return nil }
        if ascii.hasSuffix(".") {
            ascii.removeLast()
        }
        guard !ascii.isEmpty, !ascii.hasPrefix("."), !ascii.hasSuffix(".") else { return nil }
        return ascii
    }

    private static func normalizeNonEmptyASCII(_ raw: String) -> String? {
        let trimmed = trimASCIIWhitespace(raw)
        guard !trimmed.isEmpty else { return nil }
        return IDNA.lowercaseASCII(trimmed)
    }

    private static func trimASCIIWhitespace(_ string: String) -> String {
        let bytes = string.utf8
        var start = bytes.startIndex
        var end = bytes.endIndex
        while start < end, isASCIIWhitespace(bytes[start]) {
            bytes.formIndex(after: &start)
        }
        while end > start {
            let prev = bytes.index(before: end)
            if isASCIIWhitespace(bytes[prev]) {
                end = prev
            } else {
                break
            }
        }
        if start == bytes.startIndex && end == bytes.endIndex {
            return string
        }
        return String(string[start..<end])
    }

    private static func isASCIIWhitespace(_ byte: UInt8) -> Bool {
        byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D
    }

    private static func normalizeNonEmpty(_ raw: String?) -> String? {
        guard let raw, !raw.isEmpty else { return nil }
        return raw
    }

    private static func isHTTPOrHTTPS(_ scheme: String) -> Bool {
        let lowered = IDNA.lowercaseASCII(scheme)
        return lowered == "http" || lowered == "https"
    }
}
