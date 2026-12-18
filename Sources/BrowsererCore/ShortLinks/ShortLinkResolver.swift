import Darwin
import Foundation
import os

/// Expands known short links asynchronously off the hot path with an ephemeral URLSession,
/// manual redirect handling, SSRF guards, at most 5 hops, and an 800 ms total budget.
public final class ShortLinkResolver: ShortLinkResolving, Sendable {
    public static let defaultMaxHops = 5
    public static let defaultBudget: Duration = .milliseconds(800)

    /// Known short-link service hosts (lowercase ASCII).
    public static let knownShortenerHosts: Set<String> = [
        "bit.ly",
        "bitly.com",
        "j.mp",
        "t.co",
        "tinyurl.com",
        "ow.ly",
        "buff.ly",
        "lnkd.in",
        "rebrand.ly",
        "is.gd",
        "v.gd",
        "cutt.ly",
        "t.ly",
        "tiny.cc",
        "rb.gy",
        "s.id",
        "shorturl.at",
        "goo.gl",
        "amzn.to",
        "amzn.eu",
        "a.co",
        "g.co",
        "fb.me",
        "wp.me",
        "ift.tt",
        "dlvr.it",
        "bl.ink",
        "short.io",
        "dub.sh",
        "dub.co",
        "clck.ru",
        "spoti.fi",
        "apple.co",
        "aka.ms",
        "nyti.ms",
        "wapo.st",
        "trib.al",
        "shr.lc",
        "tr.im",
        "x.co",
    ]

    /// Returns IP addresses for a host name, or `nil` if resolution failed or was skipped.
    /// Injected in tests so DNS-based SSRF checks run deterministically without real network I/O.
    public typealias HostAddressResolver = @Sendable (_ host: String) -> [ResolvedIPAddress]?

    private let maxHops: Int
    private let budget: Duration
    private let protocolClasses: [AnyClass]?
    private let hostAddressResolver: HostAddressResolver

    public init(
        maxHops: Int = defaultMaxHops,
        budget: Duration = defaultBudget,
        protocolClasses: [AnyClass]? = nil,
        hostAddressResolver: @escaping HostAddressResolver = SSRFGuard.resolveHostAddresses
    ) {
        self.maxHops = maxHops
        self.budget = budget
        self.protocolClasses = protocolClasses
        self.hostAddressResolver = hostAddressResolver
    }

    public func canResolve(_ url: URL) -> Bool {
        guard let scheme = url.scheme, Self.isHTTPOrHTTPS(scheme) else { return false }
        guard let rawHost = url.host(percentEncoded: false),
              let host = Self.normalizeHost(rawHost),
              Self.knownShortenerHosts.contains(host)
        else {
            return false
        }
        // Require a non-root path (e.g. `https://bit.ly/abc`, not `https://bit.ly/`).
        let path = url.path
        return path.count > 1
    }

    public func resolve(_ url: URL) async -> URL? {
        guard canResolve(url) else { return nil }
        guard await isAllowedURL(url) else { return nil }

        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: budget)

        return await withTaskGroup(of: URL?.self) { group in
            group.addTask {
                await self.resolveLoop(startingAt: url, deadline: deadline, clock: clock)
            }
            group.addTask {
                try? await Task.sleep(for: self.budget)
                return nil
            }

            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }

    // MARK: - Redirect Loop

    private func resolveLoop(startingAt initialURL: URL, deadline: ContinuousClock.Instant, clock: ContinuousClock) async -> URL? {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.waitsForConnectivity = false
        if let protocolClasses {
            configuration.protocolClasses = protocolClasses
        }

        let delegate = SingleHopSessionDelegate()
        let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        defer { session.invalidateAndCancel() }

        var currentURL = initialURL

        for hop in 0...maxHops {
            if Task.isCancelled { return nil }
            let remaining = clock.now.duration(to: deadline)
            let remainingSeconds = Self.durationToSeconds(remaining)
            guard remainingSeconds > 0.01 else { return nil }

            guard let response = await fetchHeaders(
                for: currentURL,
                session: session,
                delegate: delegate,
                timeout: remainingSeconds
            ) else {
                return nil
            }

            if Self.isRedirectStatus(response.statusCode),
               let location = response.value(forHTTPHeaderField: "Location")?.trimmingCharacters(in: .whitespacesAndNewlines),
               !location.isEmpty,
               let nextURL = URL(string: location, relativeTo: currentURL)?.absoluteURL
            {
                // Exceeded maximum redirect hops.
                if hop == maxHops {
                    return nil
                }
                guard await isAllowedURL(nextURL) else {
                    return nil
                }
                currentURL = nextURL
                continue
            }

            // Reached a non-redirect response: return only if we actually redirected at least once.
            return hop > 0 ? currentURL : nil
        }

        return nil
    }

    private func fetchHeaders(
        for url: URL,
        session: URLSession,
        delegate: SingleHopSessionDelegate,
        timeout: TimeInterval
    ) async -> HTTPURLResponse? {
        if let headResponse = await sendSingleRequest(
            url: url,
            method: "HEAD",
            session: session,
            delegate: delegate,
            timeout: timeout
        ) {
            if Self.shouldFallbackToGET(statusCode: headResponse.statusCode) {
                if let getResponse = await sendSingleRequest(
                    url: url,
                    method: "GET",
                    session: session,
                    delegate: delegate,
                    timeout: timeout
                ) {
                    return getResponse
                }
            }
            return headResponse
        }

        // If HEAD failed at the transport level (e.g. server reset connection on HEAD), try GET once.
        guard !Task.isCancelled else { return nil }
        return await sendSingleRequest(
            url: url,
            method: "GET",
            session: session,
            delegate: delegate,
            timeout: timeout
        )
    }

    private func sendSingleRequest(
        url: URL,
        method: String,
        session: URLSession,
        delegate: SingleHopSessionDelegate,
        timeout: TimeInterval
    ) async -> HTTPURLResponse? {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: timeout)
        request.httpMethod = method
        request.httpShouldHandleCookies = false
        request.setValue("Browserer/1.0", forHTTPHeaderField: "User-Agent")

        let task = session.dataTask(with: request)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                delegate.register(task: task, continuation: continuation)
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    private func isAllowedURL(_ url: URL) async -> Bool {
        guard let scheme = url.scheme, Self.isHTTPOrHTTPS(scheme) else { return false }
        guard let rawHost = url.host(percentEncoded: false),
              let host = Self.normalizeHost(rawHost),
              !host.isEmpty
        else {
            return false
        }

        guard SSRFGuard.isAllowedHostLiteral(host) else {
            return false
        }

        // If the host is an IP literal, literal checking above already validated it; no DNS needed.
        if SSRFGuard.parseIPAddress(host) != nil {
            return true
        }

        // Run DNS check off the cooperative pool if it might block.
        let resolver = self.hostAddressResolver
        let addresses = await Task.detached(priority: .utility) {
            resolver(host)
        }.value

        if let addresses {
            for address in addresses {
                if !SSRFGuard.isAllowedAddress(address) {
                    return false
                }
            }
        }
        return true
    }

    private static func isRedirectStatus(_ code: Int) -> Bool {
        code == 301 || code == 302 || code == 303 || code == 307 || code == 308
    }

    private static func shouldFallbackToGET(statusCode: Int) -> Bool {
        statusCode == 400 || statusCode == 403 || statusCode == 405 || statusCode == 501
    }

    private static func isHTTPOrHTTPS(_ scheme: String) -> Bool {
        let lowered = IDNA.lowercaseASCII(scheme)
        return lowered == "http" || lowered == "https"
    }

    private static func normalizeHost(_ rawHost: String) -> String? {
        guard var ascii = IDNA.toASCII(rawHost), !ascii.isEmpty else { return nil }
        if ascii.hasSuffix(".") { ascii.removeLast() }
        return ascii.isEmpty ? nil : ascii
    }

    private static func durationToSeconds(_ duration: Duration) -> TimeInterval {
        Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
    }
}

// MARK: - Single-Hop URLSession Delegate

private final class SingleHopSessionDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let state = OSAllocatedUnfairLock(
        initialState: [Int: CheckedContinuation<HTTPURLResponse?, Never>]()
    )

    func register(task: URLSessionTask, continuation: CheckedContinuation<HTTPURLResponse?, Never>) {
        state.withLock { $0[task.taskIdentifier] = continuation }
    }

    private func finish(taskIdentifier: Int, with response: HTTPURLResponse?) {
        let continuation = state.withLock { $0.removeValue(forKey: taskIdentifier) }
        continuation?.resume(returning: response)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        // Never auto-follow redirects; return the 3xx response to our loop and refuse the redirect.
        finish(taskIdentifier: task.taskIdentifier, with: response)
        completionHandler(nil)
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        finish(taskIdentifier: dataTask.taskIdentifier, with: response as? HTTPURLResponse)
        // Cancel immediately after headers so no response body is ever downloaded.
        completionHandler(.cancel)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        if error == nil, let http = task.response as? HTTPURLResponse {
            finish(taskIdentifier: task.taskIdentifier, with: http)
        } else {
            finish(taskIdentifier: task.taskIdentifier, with: nil)
        }
    }
}

// MARK: - SSRF Guard

/// Parsed IPv4 or IPv6 address used by `SSRFGuard`.
public enum ResolvedIPAddress: Equatable, Sendable {
    case ipv4(UInt32) // host byte order
    case ipv6(UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
              UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8)
}

/// Blocks loopback, private, link-local, CGNAT, multicast, reserved, and local-domain targets.
public enum SSRFGuard {
    /// Checks a normalized lowercase ASCII hostname or IP literal without touching DNS.
    public static func isAllowedHostLiteral(_ normalizedHost: String) -> Bool {
        let host = normalizedHost.hasPrefix("[") && normalizedHost.hasSuffix("]")
            ? String(normalizedHost.dropFirst().dropLast())
            : normalizedHost
        guard !host.isEmpty else { return false }

        if host == "localhost"
            || host == "localhost.localdomain"
            || host.hasSuffix(".localhost")
            || host.hasSuffix(".local")
            || host.hasSuffix(".internal")
        {
            return false
        }

        if let ip = parseIPAddress(host) {
            return isAllowedAddress(ip)
        }

        return true
    }

    /// Parses IPv4 (including shorthand/hex/octal notations via `inet_aton`) and IPv6 literals.
    public static func parseIPAddress(_ host: String) -> ResolvedIPAddress? {
        let clean = host.hasPrefix("[") && host.hasSuffix("]")
            ? String(host.dropFirst().dropLast())
            : host

        // IPv6 (strip optional zone identifier like fe80::1%en0)
        if clean.contains(":") {
            let withoutZone = clean.split(separator: "%", maxSplits: 1).first.map(String.init) ?? clean
            var addr6 = in6_addr()
            if withoutZone.withCString({ inet_pton(AF_INET6, $0, &addr6) }) == 1 {
                let b = addr6.__u6_addr.__u6_addr8
                return .ipv6(
                    b.0, b.1, b.2, b.3, b.4, b.5, b.6, b.7,
                    b.8, b.9, b.10, b.11, b.12, b.13, b.14, b.15
                )
            }
            return nil
        }

        // Standard dotted-quad IPv4
        var addr4 = in_addr()
        if clean.withCString({ inet_pton(AF_INET, $0, &addr4) }) == 1 {
            return .ipv4(UInt32(bigEndian: addr4.s_addr))
        }

        // Legacy/shorthand IPv4 forms (e.g. `127.1`, `2130706433`, `0x7f000001`, `0177.0.0.1`)
        if looksLikeNumericIPv4(clean), clean.withCString({ inet_aton($0, &addr4) }) != 0 {
            return .ipv4(UInt32(bigEndian: addr4.s_addr))
        }

        return nil
    }

    /// Returns `true` only if `address` is a globally routable unicast address.
    public static func isAllowedAddress(_ address: ResolvedIPAddress) -> Bool {
        switch address {
        case let .ipv4(ip):
            return isAllowedIPv4(ip)
        case let .ipv6(b0, b1, b2, b3, b4, b5, b6, b7, b8, b9, b10, b11, b12, b13, b14, b15):
            return isAllowedIPv6(b0, b1, b2, b3, b4, b5, b6, b7, b8, b9, b10, b11, b12, b13, b14, b15)
        }
    }

    private static func isAllowedIPv4(_ ip: UInt32) -> Bool {
        let a = (ip >> 24) & 0xFF
        let b = (ip >> 16) & 0xFF
        let c = (ip >> 8) & 0xFF

        if a == 0 { return false } // 0.0.0.0/8 (unspecified / current network)
        if a == 10 { return false } // 10.0.0.0/8 (RFC 1918 private)
        if a == 100 && (b & 0xC0) == 64 { return false } // 100.64.0.0/10 (CGNAT)
        if a == 127 { return false } // 127.0.0.0/8 (loopback)
        if a == 169 && b == 254 { return false } // 169.254.0.0/16 (link-local / cloud metadata)
        if a == 172 && (b & 0xF0) == 16 { return false } // 172.16.0.0/12 (RFC 1918 private)
        if a == 192 && b == 0 && c == 0 { return false } // 192.0.0.0/24 (IETF protocol assignments)
        if a == 192 && b == 0 && c == 2 { return false } // 192.0.2.0/24 (TEST-NET-1)
        if a == 192 && b == 168 { return false } // 192.168.0.0/16 (RFC 1918 private)
        if a == 198 && (b & 0xFE) == 18 { return false } // 198.18.0.0/15 (benchmarking)
        if a == 198 && b == 51 && c == 100 { return false } // 198.51.100.0/24 (TEST-NET-2)
        if a == 203 && b == 0 && c == 113 { return false } // 203.0.113.0/24 (TEST-NET-3)
        if a >= 224 { return false } // 224.0.0.0/4 multicast + 240.0.0.0/4 reserved + broadcast
        return true
    }

    private static func isAllowedIPv6(
        _ b0: UInt8, _ b1: UInt8, _ b2: UInt8, _ b3: UInt8,
        _ b4: UInt8, _ b5: UInt8, _ b6: UInt8, _ b7: UInt8,
        _ b8: UInt8, _ b9: UInt8, _ b10: UInt8, _ b11: UInt8,
        _ b12: UInt8, _ b13: UInt8, _ b14: UInt8, _ b15: UInt8
    ) -> Bool {
        let isAllZeroPrefix10 = b0 == 0 && b1 == 0 && b2 == 0 && b3 == 0 && b4 == 0
            && b5 == 0 && b6 == 0 && b7 == 0 && b8 == 0 && b9 == 0

        // :: (unspecified) and ::1 (loopback)
        if isAllZeroPrefix10 && b10 == 0 && b11 == 0 && b12 == 0 && b13 == 0 && b14 == 0 && (b15 == 0 || b15 == 1) {
            return false
        }

        // ::ffff:0:0/96 (IPv4-mapped IPv6)
        if isAllZeroPrefix10 && b10 == 0xFF && b11 == 0xFF {
            let v4 = (UInt32(b12) << 24) | (UInt32(b13) << 16) | (UInt32(b14) << 8) | UInt32(b15)
            return isAllowedIPv4(v4)
        }

        // 64:ff9b::/96 (NAT64 well-known prefix)
        if b0 == 0x00 && b1 == 0x64 && b2 == 0xFF && b3 == 0x9B
            && b4 == 0 && b5 == 0 && b6 == 0 && b7 == 0 && b8 == 0 && b9 == 0 && b10 == 0 && b11 == 0
        {
            let v4 = (UInt32(b12) << 24) | (UInt32(b13) << 16) | (UInt32(b14) << 8) | UInt32(b15)
            return isAllowedIPv4(v4)
        }

        // 100::/64 (discard-only)
        if b0 == 0x01 && b1 == 0 && b2 == 0 && b3 == 0 && b4 == 0 && b5 == 0 && b6 == 0 && b7 == 0 {
            return false
        }

        // fc00::/7 (unique-local)
        if (b0 & 0xFE) == 0xFC { return false }

        // fe80::/10 (link-local) and fec0::/10 (deprecated site-local)
        if b0 == 0xFE && ((b1 & 0xC0) == 0x80 || (b1 & 0xC0) == 0xC0) { return false }

        // ff00::/8 (multicast)
        if b0 == 0xFF { return false }

        return true
    }

    private static func looksLikeNumericIPv4(_ host: String) -> Bool {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard !parts.isEmpty, parts.count <= 4 else { return false }
        for part in parts {
            guard !part.isEmpty else { return false }
            if part.hasPrefix("0x") || part.hasPrefix("0X") {
                let hex = part.dropFirst(2)
                guard !hex.isEmpty, hex.allSatisfy(\.isHexDigit) else { return false }
            } else {
                guard part.allSatisfy({ $0 >= "0" && $0 <= "9" }) else { return false }
            }
        }
        return true
    }

    /// Resolves a hostname via `getaddrinfo` for DNS-level SSRF checks.
    @Sendable
    public static func resolveHostAddresses(_ host: String) -> [ResolvedIPAddress]? {
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        hints.ai_flags = AI_ADDRCONFIG

        var res: UnsafeMutablePointer<addrinfo>?
        let status = host.withCString { getaddrinfo($0, nil, &hints, &res) }
        guard status == 0, let first = res else { return nil }
        defer { freeaddrinfo(first) }

        var results: [ResolvedIPAddress] = []
        var cursor: UnsafeMutablePointer<addrinfo>? = first
        while let current = cursor {
            if let sa = current.pointee.ai_addr {
                if current.pointee.ai_family == AF_INET {
                    let sin = sa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee }
                    results.append(.ipv4(UInt32(bigEndian: sin.sin_addr.s_addr)))
                } else if current.pointee.ai_family == AF_INET6 {
                    let sin6 = sa.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { $0.pointee }
                    let b = sin6.sin6_addr.__u6_addr.__u6_addr8
                    results.append(.ipv6(
                        b.0, b.1, b.2, b.3, b.4, b.5, b.6, b.7,
                        b.8, b.9, b.10, b.11, b.12, b.13, b.14, b.15
                    ))
                }
            }
            cursor = current.pointee.ai_next
        }
        return results
    }
}
