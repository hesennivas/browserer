import Foundation
import Testing
@testable import BrowsererCore

@Suite("URLDisplayInfo")
struct URLDisplayInfoTests {
    let psl = PublicSuffixList(parsing: """
    com
    co.uk
    github.io
    """)

    @Test func splitsSubdomainAndRegistrableDomain() {
        let url = URL(string: "https://docs.api.example.co.uk:8443/v1/guide?page=2#top")!
        let info = URLDisplayInfo(url: url, psl: psl)
        #expect(!info.isInsecureHTTP)
        #expect(!info.hasUserInfo)
        #expect(!info.isIDN)
        #expect(info.hostPrefix == "docs.api.")
        #expect(info.emphasizedHost == "example.co.uk")
        #expect(info.portDisplay == ":8443")
        #expect(info.pathAndQuery == "/v1/guide?page=2#top")
    }

    @Test func flagsInsecureHTTPAndUserInfo() {
        let url = URL(string: "http://paypal.com:secret@evil.com/login")!
        let info = URLDisplayInfo(url: url, psl: psl)
        #expect(info.isInsecureHTTP)
        #expect(info.hasUserInfo)
        #expect(info.userInfoDisplay == "paypal.com:***@")
        #expect(info.emphasizedHost == "evil.com")
    }

    @Test func displaysIDNHostInPunycode() {
        let url = URL(string: "https://www.m\u{00FC}nchen.com/path")!
        let info = URLDisplayInfo(url: url, psl: psl)
        #expect(info.isIDN)
        #expect(info.hostPrefix == "www.")
        #expect(info.emphasizedHost == "xn--mnchen-3ya.com")
    }

    @Test func handlesIPAddressAndFileURL() {
        let ip = URL(string: "http://127.0.0.1:3000/dashboard")!
        let ipInfo = URLDisplayInfo(url: ip, psl: psl)
        #expect(ipInfo.isInsecureHTTP)
        #expect(ipInfo.hostPrefix.isEmpty)
        #expect(ipInfo.emphasizedHost == "127.0.0.1")
        #expect(ipInfo.portDisplay == ":3000")

        let file = URL(string: "file:///Users/alice/Documents/report.html")!
        let fileInfo = URLDisplayInfo(url: file, psl: psl)
        #expect(!fileInfo.isInsecureHTTP)
        #expect(fileInfo.emphasizedHost == "report.html")
        #expect(fileInfo.pathAndQuery == "/Users/alice/Documents")
    }

    @Test func middleTruncatesLongPath() {
        let longPath = "/very/long/nested/directory/structure/leading/to/final-document.html"
        let truncated = URLDisplayInfo.middleTruncate(longPath, maxLength: 30)
        #expect(truncated.count == 30)
        #expect(truncated.hasPrefix("/very/long/"))
        #expect(truncated.contains("..."))
        #expect(truncated.hasSuffix("document.html"))
    }

    @Test func fallsBackToLastTwoLabelsWhenPSLNotLoaded() {
        let url = URL(string: "https://docs.example.com/guide")!
        let info = URLDisplayInfo(url: url, psl: nil)
        #expect(info.hostPrefix == "docs.")
        #expect(info.emphasizedHost == "example.com")

        let localhost = URL(string: "http://localhost:8080/")!
        let localInfo = URLDisplayInfo(url: localhost, psl: nil)
        #expect(localInfo.isInsecureHTTP)
        #expect(localInfo.hostPrefix.isEmpty)
        #expect(localInfo.emphasizedHost == "localhost")
        #expect(localInfo.portDisplay == ":8080")
        #expect(localInfo.pathAndQuery.isEmpty)
    }
}
