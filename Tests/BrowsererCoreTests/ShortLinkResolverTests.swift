import Foundation
import os
import Testing
@testable import BrowsererCore

// MARK: - Stub URLProtocol (no real network)

private struct StubResponse: Sendable {
    let statusCode: Int
    let headers: [String: String]
    let delayMs: UInt64

    init(statusCode: Int, headers: [String: String] = [:], delayMs: UInt64 = 0) {
        self.statusCode = statusCode
        self.headers = headers
        self.delayMs = delayMs
    }
}

private final class StubURLProtocol: URLProtocol, @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest) -> StubResponse?

    private static let handlerLock = OSAllocatedUnfairLock<Handler?>(initialState: nil)
    private static let requestsLock = OSAllocatedUnfairLock<[URLRequest]>(initialState: [])

    static func install(_ handler: @escaping Handler) {
        handlerLock.withLock { $0 = handler }
        requestsLock.withLock { $0 = [] }
    }

    static func reset() {
        handlerLock.withLock { $0 = nil }
        requestsLock.withLock { $0 = [] }
    }

    static var recordedRequests: [URLRequest] {
        requestsLock.withLock { $0 }
    }

    private let cancelled = OSAllocatedUnfairLock(initialState: false)

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.requestsLock.withLock { $0.append(request) }
        guard let handler = Self.handlerLock.withLock({ $0 }),
              let stub = handler(request),
              let url = request.url
        else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
            return
        }

        let deliver: @Sendable () -> Void = { [weak self] in
            guard let self, !self.cancelled.withLock({ $0 }) else { return }
            let http = HTTPURLResponse(
                url: url,
                statusCode: stub.statusCode,
                httpVersion: "HTTP/1.1",
                headerFields: stub.headers
            )!
            if (300...399).contains(stub.statusCode),
               let loc = stub.headers["Location"],
               let redirectURL = URL(string: loc, relativeTo: url)?.absoluteURL
            {
                self.client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: redirectURL), redirectResponse: http)
                return
            }
            self.client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
            self.client?.urlProtocolDidFinishLoading(self)
        }

        if stub.delayMs > 0 {
            DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(Int(stub.delayMs)), execute: deliver)
        } else {
            deliver()
        }
    }

    override func stopLoading() {
        cancelled.withLock { $0 = true }
    }
}

private let publicDNS: ShortLinkResolver.HostAddressResolver = { _ in
    [.ipv4(0x5DB8_D822)] // 93.184.216.34
}

// MARK: - Tests

@Suite("ShortLinkResolver", .serialized)
struct ShortLinkResolverTests {
    private func makeResolver(
        maxHops: Int = 5,
        budget: Duration = .milliseconds(800),
        dns: @escaping ShortLinkResolver.HostAddressResolver = publicDNS
    ) -> ShortLinkResolver {
        ShortLinkResolver(
            maxHops: maxHops,
            budget: budget,
            protocolClasses: [StubURLProtocol.self],
            hostAddressResolver: dns
        )
    }

    @Test func detectsKnownShortenersAndRejectsBareRoots() {
        let resolver = makeResolver()
        for good in [
            "https://bit.ly/3abcXYZ",
            "http://t.co/xyz",
            "https://tinyurl.com/my-link",
            "https://lnkd.in/e123",
            "https://is.gd/abc",
            "https://rb.gy/def",
            "https://shorturl.at/gh12",
            "https://BIT.LY./MixedCase",
        ] {
            #expect(resolver.canResolve(URL(string: good)!), "expected true for \(good)")
        }

        for bad in [
            "https://bit.ly/",
            "https://bit.ly",
            "https://example.com/abc",
            "ftp://bit.ly/abc",
            "file:///tmp/bit.ly",
        ] {
            #expect(!resolver.canResolve(URL(string: bad)!), "expected false for \(bad)")
        }
    }

    @Test func resolvesMultiHopRedirectsUsingHEAD() async {
        defer { StubURLProtocol.reset() }
        StubURLProtocol.install { request in
            switch request.url?.absoluteString {
            case "https://bit.ly/start":
                return StubResponse(statusCode: 301, headers: ["Location": "https://t.co/mid"])
            case "https://t.co/mid":
                return StubResponse(statusCode: 302, headers: ["Location": "/final?ok=1"])
            case "https://t.co/final?ok=1":
                return StubResponse(statusCode: 200)
            default:
                return nil
            }
        }

        let resolver = makeResolver()
        let result = await resolver.resolve(URL(string: "https://bit.ly/start")!)
        #expect(result?.absoluteString == "https://t.co/final?ok=1")
        #expect(StubURLProtocol.recordedRequests.allSatisfy { $0.httpMethod == "HEAD" })
    }

    @Test func fallsBackToGETWhenHEADIsRefused() async {
        defer { StubURLProtocol.reset() }
        StubURLProtocol.install { request in
            if request.url?.absoluteString == "https://bit.ly/no-head" {
                if request.httpMethod == "HEAD" {
                    return StubResponse(statusCode: 405)
                }
                return StubResponse(statusCode: 301, headers: ["Location": "https://example.com/article"])
            }
            return nil
        }

        let resolver = makeResolver()
        let result = await resolver.resolve(URL(string: "https://bit.ly/no-head")!)
        #expect(result?.absoluteString == "https://example.com/article")
        let methods = StubURLProtocol.recordedRequests.compactMap(\.httpMethod)
        #expect(methods == ["HEAD", "GET"])
    }

    @Test func followsChainedShortenersWithoutRequestingTheDestination() async {
        defer { StubURLProtocol.reset() }
        StubURLProtocol.install { request in
            let target = request.url?.host() == "t.co" ? "https://bit.ly/mid" : "https://example.com/article"
            return StubResponse(statusCode: 302, headers: ["Location": target, "Set-Cookie": "test=1"])
        }

        let resolver = makeResolver()
        for _ in 0..<2 {
            let result = await resolver.resolve(URL(string: "https://t.co/start")!)
            #expect(result?.absoluteString == "https://example.com/article")
        }
        let requests = StubURLProtocol.recordedRequests
        #expect(requests.compactMap { $0.url?.host() } == ["t.co", "bit.ly", "t.co", "bit.ly"])
        #expect(requests.allSatisfy { !$0.httpShouldHandleCookies && $0.value(forHTTPHeaderField: "Cookie") == nil })
    }

    @Test(arguments: [5, 6])
    func enforcesMaxFiveHops(count: Int) async {
        defer { StubURLProtocol.reset() }
        StubURLProtocol.install { request in
            guard let hop = request.url.flatMap({ Int($0.lastPathComponent) }) else { return nil }
            if hop == count { return StubResponse(statusCode: 200) }
            return StubResponse(statusCode: 301, headers: ["Location": "/\(hop + 1)"])
        }

        let result = await makeResolver(maxHops: 10).resolve(URL(string: "https://bit.ly/0")!)
        #expect(result?.absoluteString == (count == 5 ? "https://bit.ly/5" : nil))
        #expect(StubURLProtocol.recordedRequests.count == 6)
    }

    @Test(arguments: [0, 1, 2])
    func returnsLastValidatedTargetAtDeadline(hops: Int) async {
        defer { StubURLProtocol.reset() }
        StubURLProtocol.install { request in
            guard let hop = request.url.flatMap({ Int($0.lastPathComponent) }) else { return nil }
            return StubResponse(statusCode: 302, headers: ["Location": "/\(hop + 1)"], delayMs: hop == hops ? 1000 : 0)
        }

        let resolver = makeResolver(budget: .milliseconds(150))
        let result = await resolver.resolve(URL(string: "https://bit.ly/0")!)
        #expect(result?.absoluteString == (hops == 0 ? nil : "https://bit.ly/\(hops)"))
        #expect(StubURLProtocol.recordedRequests.count == hops + 1)
    }

    @Test func cancellingOneResolutionDiscardsProgressAndLeavesTheSessionUsable() async {
        defer { StubURLProtocol.reset() }
        let (started, signal) = AsyncStream<Void>.makeStream()
        StubURLProtocol.install { request in
            switch request.url?.path {
            case "/start":
                return StubResponse(statusCode: 302, headers: ["Location": "/pending"])
            case "/pending":
                signal.yield()
                return StubResponse(statusCode: 200, delayMs: 1000)
            default:
                return StubResponse(statusCode: 302, headers: ["Location": "https://example.com/other"])
            }
        }
        let resolver = makeResolver()
        let task = Task {
            defer { signal.finish() }
            return await resolver.resolve(URL(string: "https://bit.ly/start")!)
        }
        var iterator = started.makeAsyncIterator()
        #expect(await iterator.next() != nil)
        task.cancel()
        let other = await resolver.resolve(URL(string: "https://bit.ly/other")!)
        #expect(await task.value == nil)
        #expect(other?.absoluteString == "https://example.com/other")
    }

    @Test func deadlineDoesNotWaitForOrTrustUnfinishedDNS() async {
        defer { StubURLProtocol.reset() }
        StubURLProtocol.install { request in
            let target = request.url?.host() == "t.co" ? "https://bit.ly/mid" : "https://slow.example/page"
            return StubResponse(statusCode: 302, headers: ["Location": target])
        }
        let resolver = makeResolver(budget: .milliseconds(150)) { host in
            if host == "slow.example" { Thread.sleep(forTimeInterval: 1) }
            return publicDNS(host)
        }
        let start = ContinuousClock.now
        let result = await resolver.resolve(URL(string: "https://t.co/start")!)
        #expect(start.duration(to: .now) < .milliseconds(800))
        #expect(result?.absoluteString == "https://bit.ly/mid")
    }

    @Test func refusesPrivateMidChainRedirectInsteadOfReturningProgress() async {
        defer { StubURLProtocol.reset() }
        StubURLProtocol.install { request in
            let target = request.url?.host() == "t.co" ? "https://bit.ly/mid" : "http://10.0.0.1/secret"
            return StubResponse(statusCode: 302, headers: ["Location": target])
        }
        let result = await makeResolver().resolve(URL(string: "https://t.co/start")!)
        #expect(result == nil)
        #expect(StubURLProtocol.recordedRequests.count == 2)
    }

    @Test func refusesDestinationWhenDNSFails() async {
        defer { StubURLProtocol.reset() }
        StubURLProtocol.install { _ in
            StubResponse(statusCode: 302, headers: ["Location": "https://unresolved.example/page"])
        }
        let resolver = makeResolver { host in host == "bit.ly" ? publicDNS(host) : nil }
        let result = await resolver.resolve(URL(string: "https://bit.ly/start")!)
        #expect(result == nil)
        #expect(StubURLProtocol.recordedRequests.count == 1)
    }

    @Test func blocksNonHTTPSchemesAndSSRFTargets() async {
        defer { StubURLProtocol.reset() }

        let blockedLocations = [
            "http://127.0.0.1/admin",
            "http://10.0.0.1/secret",
            "http://172.16.0.1/secret",
            "http://192.168.1.1/router",
            "http://169.254.169.254/latest/meta-data/",
            "http://100.64.0.1/cgnat",
            "http://224.0.0.1/multicast",
            "http://[::1]/loopback",
            "http://[fc00::1]/ula",
            "http://[fe80::1]/linklocal",
            "http://[ff02::1]/multicast",
            "http://[::ffff:127.0.0.1]/mapped",
            "http://localhost/local",
            "http://printer.local/status",
            "http://metadata.internal/token",
            "http://2130706433/decimal-loopback",
            "file:///etc/passwd",
            "javascript:alert(1)",
        ]

        let resolver = makeResolver()
        for target in blockedLocations {
            StubURLProtocol.install { request in
                if request.url?.absoluteString == "https://bit.ly/ssrf" {
                    return StubResponse(statusCode: 302, headers: ["Location": target])
                }
                return StubResponse(statusCode: 200)
            }
            let result = await resolver.resolve(URL(string: "https://bit.ly/ssrf")!)
            #expect(result == nil, "SSRF guard should block redirect to \(target)")
        }
    }

    @Test func blocksHostsResolvingToPrivateIPsViaDNS() async {
        defer { StubURLProtocol.reset() }
        StubURLProtocol.install { request in
            if request.url?.absoluteString == "https://bit.ly/rebind" {
                return StubResponse(statusCode: 302, headers: ["Location": "https://rebind.attacker.example/secret"])
            }
            return StubResponse(statusCode: 200)
        }

        let rebindingDNS: ShortLinkResolver.HostAddressResolver = { host in
            if host == "rebind.attacker.example" {
                return [.ipv4(0x7F00_0001)] // 127.0.0.1
            }
            return [.ipv4(0x5DB8_D822)]
        }

        let resolver = makeResolver(dns: rebindingDNS)
        let result = await resolver.resolve(URL(string: "https://bit.ly/rebind")!)
        #expect(result == nil)
    }

    @Test func returnsNilWhenShortenerDoesNotRedirect() async {
        defer { StubURLProtocol.reset() }
        StubURLProtocol.install { _ in StubResponse(statusCode: 200) }

        let resolver = makeResolver()
        let result = await resolver.resolve(URL(string: "https://bit.ly/dead")!)
        #expect(result == nil)
    }
}
