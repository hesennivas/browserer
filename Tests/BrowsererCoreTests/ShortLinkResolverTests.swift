import Foundation
import os
import Testing
@testable import BrowsererCore

// MARK: - Stub URLProtocol (no real network)

private struct StubResponse: Sendable {
    let statusCode: Int
    let headers: [String: String]
    let body: Data
    let delayMs: UInt64

    init(statusCode: Int, headers: [String: String] = [:], body: Data = Data(), delayMs: UInt64 = 0) {
        self.statusCode = statusCode
        self.headers = headers
        self.body = body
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

    private var cancelled = false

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
            guard let self, !self.cancelled else { return }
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
            if !stub.body.isEmpty {
                self.client?.urlProtocol(self, didLoad: stub.body)
            }
            self.client?.urlProtocolDidFinishLoading(self)
        }

        if stub.delayMs > 0 {
            DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(Int(stub.delayMs)), execute: deliver)
        } else {
            deliver()
        }
    }

    override func stopLoading() {
        cancelled = true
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
            if request.url?.absoluteString == "https://example.com/article" {
                return StubResponse(statusCode: 200, body: Data(repeating: 0x41, count: 4096))
            }
            return nil
        }

        let resolver = makeResolver()
        let result = await resolver.resolve(URL(string: "https://bit.ly/no-head")!)
        #expect(result?.absoluteString == "https://example.com/article")
        let methods = StubURLProtocol.recordedRequests.prefix(2).compactMap(\.httpMethod)
        #expect(methods == ["HEAD", "GET"])
    }

    @Test func enforcesMaxFiveHops() async {
        defer { StubURLProtocol.reset() }
        StubURLProtocol.install { request in
            switch request.url?.absoluteString {
            case "https://bit.ly/h0": return StubResponse(statusCode: 301, headers: ["Location": "https://example.com/h1"])
            case "https://example.com/h1": return StubResponse(statusCode: 301, headers: ["Location": "https://example.com/h2"])
            case "https://example.com/h2": return StubResponse(statusCode: 301, headers: ["Location": "https://example.com/h3"])
            case "https://example.com/h3": return StubResponse(statusCode: 301, headers: ["Location": "https://example.com/h4"])
            case "https://example.com/h4": return StubResponse(statusCode: 301, headers: ["Location": "https://example.com/h5"])
            case "https://example.com/h5": return StubResponse(statusCode: 301, headers: ["Location": "https://example.com/h6"])
            default: return StubResponse(statusCode: 200)
            }
        }

        let resolver = makeResolver(maxHops: 5)
        // 6 hops exceeds the 5-hop cap -> nil
        let tooMany = await resolver.resolve(URL(string: "https://bit.ly/h0")!)
        #expect(tooMany == nil)

        // Exactly 5 hops (h1 -> h2 -> h3 -> h4 -> h5 -> 200) succeeds
        StubURLProtocol.install { request in
            switch request.url?.absoluteString {
            case "https://bit.ly/h0": return StubResponse(statusCode: 301, headers: ["Location": "https://example.com/h1"])
            case "https://example.com/h1": return StubResponse(statusCode: 301, headers: ["Location": "https://example.com/h2"])
            case "https://example.com/h2": return StubResponse(statusCode: 301, headers: ["Location": "https://example.com/h3"])
            case "https://example.com/h3": return StubResponse(statusCode: 301, headers: ["Location": "https://example.com/h4"])
            case "https://example.com/h4": return StubResponse(statusCode: 301, headers: ["Location": "https://example.com/h5"])
            case "https://example.com/h5": return StubResponse(statusCode: 200)
            default: return nil
            }
        }
        let exactFive = await resolver.resolve(URL(string: "https://bit.ly/h0")!)
        #expect(exactFive?.absoluteString == "https://example.com/h5")
    }

    @Test func enforcesTotalTimeoutBudget() async {
        defer { StubURLProtocol.reset() }
        StubURLProtocol.install { _ in
            StubResponse(statusCode: 301, headers: ["Location": "https://example.com/slow"], delayMs: 500)
        }

        let resolver = makeResolver(budget: .milliseconds(120))
        let result = await resolver.resolve(URL(string: "https://bit.ly/slow")!)
        #expect(result == nil)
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
