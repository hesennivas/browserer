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
public struct PublicSuffixList: Sendable {
    private let exactRules: Set<String>
    /// Stores the parent suffix of wildcard rules: `*.ck` is stored as `"ck"`.
    private let wildcardParents: Set<String>
    /// Stores the full domain of exception rules without `!`: `!www.ck` is stored as `"www.ck"`.
    private let exceptionRules: Set<String>

    /// Parses the standard PSL text format (both ICANN and private sections).
    public init(parsing content: String) {
        var exact = Set<String>()
        var wildcards = Set<String>()
        var exceptions = Set<String>()

        content.enumerateLines { rawLine, _ in
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty, !trimmed.hasPrefix("//") else { return }

            // Per PSL spec, each rule is the first whitespace-delimited token on the line.
            let token: String
            if let ws = trimmed.firstIndex(where: { $0 == " " || $0 == "\t" }) {
                token = String(trimmed[..<ws])
            } else {
                token = trimmed
            }

            if token.hasPrefix("!") {
                let body = String(token.dropFirst())
                if let ascii = IDNA.toASCII(body), !ascii.isEmpty {
                    exceptions.insert(ascii)
                }
            } else if token.hasPrefix("*.") {
                let parent = String(token.dropFirst(2))
                if let ascii = IDNA.toASCII(parent), !ascii.isEmpty {
                    wildcards.insert(ascii)
                }
            } else if token != "*" {
                if let ascii = IDNA.toASCII(token), !ascii.isEmpty {
                    exact.insert(ascii)
                }
            }
        }

        self.exactRules = exact
        self.wildcardParents = wildcards
        self.exceptionRules = exceptions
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
