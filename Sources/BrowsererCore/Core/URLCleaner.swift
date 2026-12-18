import Foundation

/// Strips known tracking query parameters from http/https URLs while preserving remaining
/// query parameters byte-for-byte in their original order and encoding.
public struct URLCleaner: URLCleaning, Sendable {
    private static let globalTrackingParams: Set<String> = [
        "fbclid",
        "gclid",
        "dclid",
        "gbraid",
        "wbraid",
        "msclkid",
        "yclid",
        "mc_cid",
        "mc_eid",
        "igshid",
        "_hsenc",
        "_hsmi",
        "mkt_tok",
        "oly_anon_id",
        "oly_enc_id",
        "vero_id",
        "rb_clickid",
        "s_cid",
    ]

    public init() {}

    public func clean(_ url: URL) -> URL {
        guard let scheme = url.scheme, isHTTPOrHTTPS(scheme) else {
            return url
        }

        let raw = url.absoluteString
        let utf8 = raw.utf8

        // Locate '?' before any '#' fragment so fragments containing '?' are never touched.
        var queryMarkIndex: String.UTF8View.Index?
        var fragmentIndex: String.UTF8View.Index?

        var idx = utf8.startIndex
        while idx < utf8.endIndex {
            let byte = utf8[idx]
            if byte == 0x23 { // '#'
                fragmentIndex = idx
                break
            }
            if byte == 0x3F && queryMarkIndex == nil { // '?'
                queryMarkIndex = idx
            }
            utf8.formIndex(after: &idx)
        }

        guard let qIndex = queryMarkIndex else {
            return url
        }

        let queryStart = utf8.index(after: qIndex)
        let queryEnd = fragmentIndex ?? utf8.endIndex

        // Drop a dangling '?' when the query is already empty.
        if queryStart == queryEnd {
            var rebuilt = String(raw[..<qIndex])
            if let fIndex = fragmentIndex {
                rebuilt.append(contentsOf: raw[fIndex...])
            }
            return URL(string: rebuilt) ?? url
        }

        let stripSI = shouldStripSI(for: url)
        let querySlice = raw[queryStart..<queryEnd]

        var keptSegments: [Substring] = []
        var removedAny = false

        var segStart = querySlice.startIndex
        while segStart <= querySlice.endIndex {
            let segEnd = querySlice[segStart...].firstIndex(of: "&") ?? querySlice.endIndex
            let segment = querySlice[segStart..<segEnd]

            if isTrackingSegment(segment, stripSI: stripSI) {
                removedAny = true
            } else {
                keptSegments.append(segment)
            }

            if segEnd == querySlice.endIndex {
                break
            }
            segStart = querySlice.index(after: segEnd)
        }

        guard removedAny else {
            return url
        }

        var rebuilt = String()
        rebuilt.reserveCapacity(raw.utf8.count)
        rebuilt.append(contentsOf: raw[..<qIndex])

        let nonEmptyKept = keptSegments.filter { !$0.isEmpty }
        if !nonEmptyKept.isEmpty {
            rebuilt.append("?")
            for (offset, segment) in nonEmptyKept.enumerated() {
                if offset > 0 {
                    rebuilt.append("&")
                }
                rebuilt.append(contentsOf: segment)
            }
        }

        if let fIndex = fragmentIndex {
            rebuilt.append(contentsOf: raw[fIndex...])
        }

        return URL(string: rebuilt) ?? url
    }

    private func isHTTPOrHTTPS(_ scheme: String) -> Bool {
        let lowered = IDNA.lowercaseASCII(scheme)
        return lowered == "http" || lowered == "https"
    }

    private func shouldStripSI(for url: URL) -> Bool {
        guard let rawHost = url.host(percentEncoded: false) else { return false }
        var host = IDNA.lowercaseASCII(rawHost)
        if host.hasSuffix(".") {
            host.removeLast()
        }
        return host == "youtube.com"
            || host == "music.youtube.com"
            || host.hasSuffix(".youtube.com")
            || host == "youtu.be"
            || host == "www.youtu.be"
            || host == "open.spotify.com"
    }

    private func isTrackingSegment(_ segment: Substring, stripSI: Bool) -> Bool {
        guard !segment.isEmpty else { return false }
        let nameSlice: Substring
        if let eq = segment.firstIndex(of: "=") {
            nameSlice = segment[..<eq]
        } else {
            nameSlice = segment
        }
        guard !nameSlice.isEmpty else { return false }

        let name = IDNA.lowercaseASCII(String(nameSlice))
        if name.hasPrefix("utm_") {
            return true
        }
        if Self.globalTrackingParams.contains(name) {
            return true
        }
        if stripSI && name == "si" {
            return true
        }
        return false
    }
}
