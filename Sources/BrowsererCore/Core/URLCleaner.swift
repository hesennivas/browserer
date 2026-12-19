import Foundation

/// Unwraps local redirect wrappers and strips known tracking query parameters from http/https URLs
/// while preserving remaining query parameters byte-for-byte in their original order and encoding.
public struct URLCleaner: URLCleaning, Sendable {
    private static let maxUnwrapDepth = 5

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

        let unwrapped = unwrapRedirects(url)
        return stripTrackingParameters(unwrapped)
    }

    // MARK: - Local Redirect Unwrapping

    /// Synchronously unwraps known local redirect wrappers (Google, Facebook, Instagram,
    /// Outlook Safe Links, Slack, LinkedIn, href.li, YouTube, Reddit, Steam).
    /// Only unwraps when the destination is an `http` or `https` URL with a host.
    private func unwrapRedirects(_ url: URL) -> URL {
        var current = url
        for _ in 0..<Self.maxUnwrapDepth {
            guard let next = unwrapSingleRedirect(current), next != current else {
                break
            }
            current = next
        }
        return current
    }

    private func unwrapSingleRedirect(_ url: URL) -> URL? {
        guard let rawHost = url.host(percentEncoded: false) else { return nil }
        var host = IDNA.lowercaseASCII(rawHost)
        if host.hasSuffix(".") {
            host.removeLast()
        }
        let path = url.path

        // href.li/?https://example.com/... puts the target URL directly as the query string.
        if host == "href.li" || host == "www.href.li" {
            return unwrapHrefLi(url)
        }

        // Google /url?q=... or /url?url=...
        if isGoogleHost(host), path == "/url" {
            return extractTargetURL(from: url, parameterNames: ["q", "url"])
        }

        // Facebook l.facebook.com/l.php?u=... (also lm.facebook.com, m.facebook.com)
        if (host == "l.facebook.com" || host == "lm.facebook.com" || host == "m.facebook.com"),
           path == "/l.php"
        {
            return extractTargetURL(from: url, parameterNames: ["u"])
        }

        // Instagram l.instagram.com/?u=...
        if host == "l.instagram.com", (path.isEmpty || path == "/" || path == "/l.php") {
            return extractTargetURL(from: url, parameterNames: ["u"])
        }

        // Outlook Safe Links *.safelinks.protection.outlook.com/?url=...
        if host.hasSuffix(".safelinks.protection.outlook.com") || host == "safelinks.protection.outlook.com" {
            return extractTargetURL(from: url, parameterNames: ["url"])
        }

        // Slack slack-redir.net/link?url=...
        if host == "slack-redir.net", path == "/link" {
            return extractTargetURL(from: url, parameterNames: ["url"])
        }

        // LinkedIn www.linkedin.com/redir/redirect?url=... (and /safety/go?url=...)
        if (host == "www.linkedin.com" || host == "linkedin.com"),
           (path == "/redir/redirect" || path == "/safety/go")
        {
            return extractTargetURL(from: url, parameterNames: ["url"])
        }

        // YouTube www.youtube.com/redirect?q=...
        if (host == "www.youtube.com" || host == "youtube.com"), path == "/redirect" {
            return extractTargetURL(from: url, parameterNames: ["q"])
        }

        // Reddit out.reddit.com/?url=...
        if host == "out.reddit.com" {
            return extractTargetURL(from: url, parameterNames: ["url"])
        }

        // Steam steamcommunity.com/linkfilter/?u=... or ?url=...
        if host == "steamcommunity.com", (path == "/linkfilter/" || path == "/linkfilter") {
            return extractTargetURL(from: url, parameterNames: ["u", "url"])
        }

        return nil
    }

    private func isGoogleHost(_ host: String) -> Bool {
        if host == "google.com" || host == "www.google.com" { return true }
        // Regional Google domains like google.co.uk, www.google.de
        let stripped = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        guard stripped.hasPrefix("google.") else { return false }
        let suffix = stripped.dropFirst("google.".count)
        return !suffix.isEmpty && !suffix.contains("..")
    }

    private func extractTargetURL(from url: URL, parameterNames: [String]) -> URL? {
        guard let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else {
            return nil
        }
        for name in parameterNames {
            if let value = items.first(where: { $0.name == name })?.value,
               let candidate = validatedHTTPURL(from: value)
            {
                return candidate
            }
        }
        return nil
    }

    private func unwrapHrefLi(_ url: URL) -> URL? {
        let raw = url.absoluteString
        guard let qIndex = raw.firstIndex(of: "?") else { return nil }
        let afterQ = raw.index(after: qIndex)
        let end = raw[afterQ...].firstIndex(of: "#") ?? raw.endIndex
        let candidateRaw = String(raw[afterQ..<end])
        guard !candidateRaw.isEmpty else { return nil }

        if let direct = validatedHTTPURL(from: candidateRaw) {
            return direct
        }
        if let decoded = candidateRaw.removingPercentEncoding,
           let parsed = validatedHTTPURL(from: decoded)
        {
            return parsed
        }
        return nil
    }

    private func validatedHTTPURL(from string: String) -> URL? {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let candidate = URL(string: trimmed),
              let scheme = candidate.scheme,
              isHTTPOrHTTPS(scheme),
              let host = candidate.host(percentEncoded: false),
              !host.isEmpty
        else {
            return nil
        }
        return candidate
    }

    // MARK: - Tracking Parameter Stripping

    private func stripTrackingParameters(_ url: URL) -> URL {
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
