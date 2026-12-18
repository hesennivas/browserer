import Darwin
import Foundation

/// Minimal IDNA / RFC 3492 Punycode conversion for normalizing internationalized domain names
/// to lowercase ASCII form on the hot path.
public enum IDNA {
    private static let base = 36
    private static let tMin = 1
    private static let tMax = 26
    private static let skew = 38
    private static let damp = 700
    private static let initialBias = 72
    private static let initialN: UInt32 = 128

    /// Converts a host name to canonical lowercase ASCII / punycode form.
    /// Returns `nil` if the host is empty or contains invalid/unencodable labels.
    public static func toASCII(_ rawHost: String) -> String? {
        guard !rawHost.isEmpty else { return nil }

        // Fast path: pure ASCII with no percent-encoding.
        let bytes = rawHost.utf8
        var allASCII = true
        var hasPercent = false
        for b in bytes {
            if b >= 0x80 {
                allASCII = false
                break
            }
            if b == 0x25 { // '%'
                hasPercent = true
            }
        }

        if allASCII && !hasPercent {
            return lowercaseASCII(rawHost)
        }

        let decoded: String
        if hasPercent, let unescaped = rawHost.removingPercentEncoding {
            decoded = unescaped
        } else {
            decoded = rawHost
        }

        // Normalize IDNA label separators to ASCII '.'.
        let normalizedDots = decoded
            .replacingOccurrences(of: "\u{3002}", with: ".")
            .replacingOccurrences(of: "\u{FF0E}", with: ".")
            .replacingOccurrences(of: "\u{FF61}", with: ".")

        var labels: [String] = []
        let rawLabels = normalizedDots.split(separator: ".", omittingEmptySubsequences: false)
        labels.reserveCapacity(rawLabels.count)

        for labelSlice in rawLabels {
            if labelSlice.isEmpty {
                labels.append("")
                continue
            }
            let label = String(labelSlice)
            if label.utf8.allSatisfy({ $0 < 0x80 }) {
                labels.append(lowercaseASCII(label))
            } else {
                let folded = label.lowercased().precomposedStringWithCanonicalMapping
                if folded.utf8.allSatisfy({ $0 < 0x80 }) {
                    labels.append(folded)
                } else {
                    guard let encoded = punycodeEncode(folded) else { return nil }
                    labels.append("xn--" + encoded)
                }
            }
        }

        return labels.joined(separator: ".")
    }

    /// Returns true if the host contains non-ASCII characters or any `xn--` punycode label.
    public static func isIDN(_ rawHost: String) -> Bool {
        if rawHost.utf8.contains(where: { $0 >= 0x80 }) {
            return true
        }
        let ascii = toASCII(rawHost) ?? rawHost.lowercased()
        for label in ascii.split(separator: ".") {
            if label.hasPrefix("xn--") {
                return true
            }
        }
        return false
    }

    /// Returns true if `host` is an IPv4 or IPv6 literal (with or without enclosing brackets).
    public static func isIPAddress(_ host: String) -> Bool {
        guard !host.isEmpty else { return false }

        // Bracketed IPv6 literal like [::1]
        if host.hasPrefix("[") && host.hasSuffix("]") {
            let inner = String(host.dropFirst().dropLast())
            return isIPv6(inner)
        }

        if host.contains(":") {
            return isIPv6(host)
        }

        return isIPv4(host)
    }

    private static func isIPv4(_ host: String) -> Bool {
        var addr = in_addr()
        if host.withCString({ inet_pton(AF_INET, $0, &addr) }) == 1 {
            return true
        }
        // Reject purely numeric hosts (e.g. shorthand IPv4 like 127.1 or decimal IP).
        let trimmed = host.hasSuffix(".") ? String(host.dropLast()) : host
        guard !trimmed.isEmpty else { return false }
        let labels = trimmed.split(separator: ".", omittingEmptySubsequences: false)
        if let last = labels.last, !last.isEmpty, last.utf8.allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }) {
            return true
        }
        return false
    }

    private static func isIPv6(_ host: String) -> Bool {
        // Strip optional zone ID (e.g. fe80::1%en0)
        let clean = host.split(separator: "%", maxSplits: 1).first.map(String.init) ?? host
        var addr = in6_addr()
        return clean.withCString { inet_pton(AF_INET6, $0, &addr) } == 1
    }

    static func lowercaseASCII(_ string: String) -> String {
        var needsLower = false
        for b in string.utf8 where b >= 0x41 && b <= 0x5A {
            needsLower = true
            break
        }
        guard needsLower else { return string }
        var bytes = Array(string.utf8)
        for i in bytes.indices where bytes[i] >= 0x41 && bytes[i] <= 0x5A {
            bytes[i] &+= 32
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    /// RFC 3492 Punycode encoder for a single normalized Unicode label.
    static func punycodeEncode(_ input: String) -> String? {
        let scalars = input.unicodeScalars.map(\.value)
        var output: [UInt8] = []
        output.reserveCapacity(scalars.count + 8)

        for scalar in scalars where scalar < 0x80 {
            output.append(UInt8(scalar))
        }

        let basicCount = output.count
        var handled = basicCount
        if basicCount > 0 {
            output.append(0x2D) // '-'
        }

        var n = initialN
        var delta = 0
        var bias = initialBias

        while handled < scalars.count {
            var m = UInt32.max
            for scalar in scalars where scalar >= n && scalar < m {
                m = scalar
            }
            guard m < UInt32.max else { return nil }

            let diff = Int(m - n)
            let (prod, overflow1) = diff.multipliedReportingOverflow(by: handled + 1)
            let (nextDelta, overflow2) = delta.addingReportingOverflow(prod)
            guard !overflow1 && !overflow2 else { return nil }
            delta = nextDelta
            n = m

            for scalar in scalars {
                if scalar < n {
                    let (inc, ov) = delta.addingReportingOverflow(1)
                    guard !ov else { return nil }
                    delta = inc
                } else if scalar == n {
                    var q = delta
                    var k = base
                    while true {
                        let t: Int
                        if k <= bias {
                            t = tMin
                        } else if k >= bias + tMax {
                            t = tMax
                        } else {
                            t = k - bias
                        }
                        if q < t { break }
                        let digit = t + (q - t) % (base - t)
                        output.append(encodeDigit(digit))
                        q = (q - t) / (base - t)
                        k += base
                    }
                    output.append(encodeDigit(q))
                    bias = adapt(delta: delta, numPoints: handled + 1, firstTime: handled == basicCount)
                    delta = 0
                    handled += 1
                }
            }

            delta += 1
            n += 1
        }

        return String(decoding: output, as: UTF8.self)
    }

    private static func encodeDigit(_ d: Int) -> UInt8 {
        if d < 26 {
            return UInt8(0x61 + d) // 'a'..'z'
        }
        return UInt8(0x30 + (d - 26)) // '0'..'9'
    }

    private static func adapt(delta: Int, numPoints: Int, firstTime: Bool) -> Int {
        var d = firstTime ? (delta / damp) : (delta / 2)
        d += d / numPoints
        var k = 0
        let threshold = ((base - tMin) * tMax) / 2
        while d > threshold {
            d /= (base - tMin)
            k += base
        }
        return k + (((base - tMin + 1) * d) / (d + skew))
    }
}

/// Parses and queries the Public Suffix List (https://publicsuffix.org/) for registrable domains (eTLD+1).
/// Supports ICANN and private sections, wildcard rules (`*.foo`), exception rules (`!bar.foo`),
/// and internationalized domain names (compared in canonical lowercase punycode form).
///
/// The list stays resident for the whole session, so rules are kept compactly: each kind is one
/// sorted UTF-8 buffer searched by binary search (about 0.2 MB for the full list, against 1.5 MB
/// for sets of strings). Parsing works on bytes and only builds strings for the few IDN rules.
public struct PublicSuffixList: Sendable {
    private let exactRules: CompactRuleSet
    /// Stores the parent suffix of wildcard rules: `*.ck` is stored as `"ck"`.
    private let wildcardParents: CompactRuleSet
    /// Stores the full domain of exception rules without `!`: `!www.ck` is stored as `"www.ck"`.
    private let exceptionRules: CompactRuleSet

    /// Parses the standard PSL text format (both ICANN and private sections).
    public init(parsing content: String) {
        var content = content
        self = content.withUTF8 { Self(utf8: $0) }
    }

    /// Parses the standard PSL text format from raw UTF-8 bytes, e.g. the bundled file's contents.
    public init(parsing data: Data) {
        self = data.withUnsafeBytes { Self(utf8: $0.bindMemory(to: UInt8.self)) }
    }

    private init(utf8 text: UnsafeBufferPointer<UInt8>) {
        var exact = CompactRuleSet.Builder()
        var wildcards = CompactRuleSet.Builder()
        var exceptions = CompactRuleSet.Builder()

        var lineStart = 0
        while lineStart < text.count {
            var lineEnd = lineStart
            while lineEnd < text.count, text[lineEnd] != 0x0A, text[lineEnd] != 0x0D {
                lineEnd += 1
            }
            defer { lineStart = lineEnd + 1 }

            // Per PSL spec, each rule is the first whitespace-delimited token on the line.
            var tokenStart = lineStart
            while tokenStart < lineEnd, Self.isSpace(text[tokenStart]) {
                tokenStart += 1
            }
            var tokenEnd = tokenStart
            while tokenEnd < lineEnd, !Self.isSpace(text[tokenEnd]) {
                tokenEnd += 1
            }
            let token = UnsafeBufferPointer(rebasing: text[tokenStart..<tokenEnd])
            guard !token.isEmpty else { continue }
            if token.count >= 2, token[0] == 0x2F, token[1] == 0x2F { continue } // "//" comment

            if token[0] == 0x21 { // "!"
                Self.appendNormalized(UnsafeBufferPointer(rebasing: token[1...]), to: &exceptions)
            } else if token.count >= 2, token[0] == 0x2A, token[1] == 0x2E { // "*."
                Self.appendNormalized(UnsafeBufferPointer(rebasing: token[2...]), to: &wildcards)
            } else if !(token.count == 1 && token[0] == 0x2A) { // not the bare "*" rule
                Self.appendNormalized(token, to: &exact)
            }
        }

        self.exactRules = exact.build()
        self.wildcardParents = wildcards.build()
        self.exceptionRules = exceptions.build()
    }

    private static func isSpace(_ byte: UInt8) -> Bool {
        byte == 0x20 || byte == 0x09
    }

    /// Appends the rule in canonical form, matching `IDNA.toASCII`: plain ASCII is lowercased in
    /// place, anything else (non-ASCII or percent-encoded) goes through IDNA. Empty rules are dropped.
    private static func appendNormalized(_ rule: UnsafeBufferPointer<UInt8>, to builder: inout CompactRuleSet.Builder) {
        guard !rule.isEmpty else { return }
        if rule.allSatisfy({ $0 < 0x80 && $0 != 0x25 }) {
            builder.append(rule.lazy.map { (0x41...0x5A).contains($0) ? $0 | 0x20 : $0 })
        } else if let ascii = IDNA.toASCII(String(decoding: rule, as: UTF8.self)), !ascii.isEmpty {
            builder.append(ascii.utf8)
        }
    }

    public var ruleCount: Int {
        exactRules.count + wildcardParents.count + exceptionRules.count
    }

    /// Returns the registrable domain (eTLD+1) in canonical lowercase ASCII/punycode form,
    /// or `nil` for IP addresses, invalid hosts, single-label hosts, or bare public suffixes.
    public func registrableDomain(for rawHost: String) -> String? {
        guard let labels = Self.normalizedLabels(for: rawHost) else { return nil }
        let k = labels.count
        guard k >= 2 else { return nil }

        // Per PSL spec:
        // 1. If any exception rule matches, it prevails and the public suffix has (ruleLabels - 1) labels.
        // 2. Otherwise the matching exact or wildcard rule with the most labels prevails.
        // 3. If no rule matches, the implicit `*` rule applies (public suffix has 1 label).
        var exceptionLabelCount: Int?
        var longestMatchLabelCount = 0

        for labelCount in stride(from: k, through: 1, by: -1) {
            let candidate = Self.joinSuffix(labels, count: labelCount)

            if exceptionRules.contains(candidate) {
                exceptionLabelCount = labelCount
                break
            }

            if longestMatchLabelCount == 0 {
                if exactRules.contains(candidate) {
                    longestMatchLabelCount = labelCount
                } else if labelCount >= 2 {
                    let parent = Self.joinSuffix(labels, count: labelCount - 1)
                    if wildcardParents.contains(parent) {
                        longestMatchLabelCount = labelCount
                    }
                }
            }
        }

        let publicSuffixLength: Int
        if let exc = exceptionLabelCount {
            publicSuffixLength = exc - 1
        } else if longestMatchLabelCount > 0 {
            publicSuffixLength = longestMatchLabelCount
        } else {
            publicSuffixLength = 1
        }

        guard publicSuffixLength >= 1, k > publicSuffixLength else {
            return nil
        }

        return Self.joinSuffix(labels, count: publicSuffixLength + 1)
    }

    /// Fallback registrable domain heuristic ("last two labels") used before the full PSL
    /// has finished loading off the main thread at launch.
    public static func fallbackRegistrableDomain(for rawHost: String) -> String? {
        guard let labels = normalizedLabels(for: rawHost) else { return nil }
        guard labels.count >= 2 else { return nil }
        return joinSuffix(labels, count: 2)
    }

    private static func normalizedLabels(for rawHost: String) -> [Substring]? {
        guard let ascii = IDNA.toASCII(rawHost), !ascii.isEmpty else { return nil }
        guard !IDNA.isIPAddress(ascii) else { return nil }

        // Strip a single trailing FQDN dot, but reject double trailing dots or leading dots.
        let trimmed: Substring
        if ascii.hasSuffix(".") {
            trimmed = ascii.dropLast()
        } else {
            trimmed = ascii[...]
        }
        guard !trimmed.isEmpty, !trimmed.hasPrefix(".") else { return nil }

        let labels = trimmed.split(separator: ".", omittingEmptySubsequences: false)
        for label in labels where label.isEmpty {
            return nil
        }
        return labels
    }

    private static func joinSuffix(_ labels: [Substring], count: Int) -> String {
        let start = labels.count - count
        if count == 1 {
            return String(labels[start])
        }
        if count == 2 {
            return "\(labels[start]).\(labels[start + 1])"
        }
        return labels[start...].joined(separator: ".")
    }
}

/// An immutable set of byte strings stored back to back in one sorted buffer.
/// Membership is a binary search: about 14 comparisons for 10k rules.
struct CompactRuleSet: Sendable {
    /// All rules, sorted bytewise and deduplicated, concatenated.
    private let storage: [UInt8]
    /// `count + 1` offsets: rule `i` is `storage[starts[i]..<starts[i + 1]]`.
    private let starts: [UInt32]

    var count: Int { starts.count - 1 }

    func contains(_ string: String) -> Bool {
        var string = string
        return string.withUTF8 { contains($0) }
    }

    func contains(_ key: UnsafeBufferPointer<UInt8>) -> Bool {
        storage.withUnsafeBufferPointer { buffer in
            var low = 0
            var high = count
            while low < high {
                let mid = (low + high) / 2
                let rule = UnsafeBufferPointer(rebasing: buffer[Int(starts[mid])..<Int(starts[mid + 1])])
                let order = Self.compare(rule, key)
                if order == 0 { return true }
                if order < 0 { low = mid + 1 } else { high = mid }
            }
            return false
        }
    }

    /// Bytewise ordering: negative, zero or positive like `memcmp`, shorter first on a common prefix.
    static func compare(_ a: UnsafeBufferPointer<UInt8>, _ b: UnsafeBufferPointer<UInt8>) -> Int {
        let common = min(a.count, b.count)
        if common > 0, let pa = a.baseAddress, let pb = b.baseAddress {
            let result = memcmp(pa, pb, common)
            if result != 0 { return Int(result) }
        }
        return a.count - b.count
    }

    /// Collects rules in any order, then sorts and packs them.
    struct Builder {
        private var bytes: [UInt8] = []
        private var ranges: [(start: UInt32, end: UInt32)] = []

        mutating func append(_ rule: some Sequence<UInt8>) {
            let start = UInt32(bytes.count)
            bytes.append(contentsOf: rule)
            ranges.append((start, UInt32(bytes.count)))
        }

        func build() -> CompactRuleSet {
            bytes.withUnsafeBufferPointer { source in
                func slice(_ range: (start: UInt32, end: UInt32)) -> UnsafeBufferPointer<UInt8> {
                    UnsafeBufferPointer(rebasing: source[Int(range.start)..<Int(range.end)])
                }
                let sorted = ranges.sorted { CompactRuleSet.compare(slice($0), slice($1)) < 0 }

                var storage: [UInt8] = []
                storage.reserveCapacity(bytes.count)
                var starts: [UInt32] = [0]
                starts.reserveCapacity(sorted.count + 1)
                var previous: UnsafeBufferPointer<UInt8>?
                for range in sorted {
                    let rule = slice(range)
                    if let previous, CompactRuleSet.compare(previous, rule) == 0 { continue }
                    storage.append(contentsOf: rule)
                    starts.append(UInt32(storage.count))
                    previous = rule
                }
                return CompactRuleSet(storage: storage, starts: starts)
            }
        }
    }
}
