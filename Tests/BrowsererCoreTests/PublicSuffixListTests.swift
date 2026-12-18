import Foundation
import Testing
@testable import BrowsererCore

@Suite("PublicSuffixList")
struct PublicSuffixListTests {
    // Inline fixture covering ICANN, private domains, wildcards, exceptions, comments, and IDN.
    static let fixture = """
    // ===BEGIN ICANN DOMAINS===
    com
    co.uk
    uk
    // Wildcard and exception
    *.ck
    !www.ck
    *.kawasaki.jp
    !city.kawasaki.jp
    // IDN rules
    \u{98DF}\u{72EE}.\u{4E2D}\u{56FD}
    \u{307F}\u{3093}\u{306A}
    \u{0440}\u{0444}

    // ===BEGIN PRIVATE DOMAINS===
    github.io
    s3.amazonaws.com
    // ===END PRIVATE DOMAINS===
    """

    let psl = PublicSuffixList(parsing: Self.fixture)

    @Test func standardAndMultiLabelICANN() {
        #expect(psl.registrableDomain(for: "example.com") == "example.com")
        #expect(psl.registrableDomain(for: "sub.example.com") == "example.com")
        #expect(psl.registrableDomain(for: "EXAMPLE.COM.") == "example.com")
        #expect(psl.registrableDomain(for: "com") == nil)

        #expect(psl.registrableDomain(for: "example.co.uk") == "example.co.uk")
        #expect(psl.registrableDomain(for: "a.b.example.co.uk") == "example.co.uk")
        #expect(psl.registrableDomain(for: "co.uk") == nil)
    }

    @Test func privateSectionRules() {
        #expect(psl.registrableDomain(for: "octocat.github.io") == "octocat.github.io")
        #expect(psl.registrableDomain(for: "docs.octocat.github.io") == "octocat.github.io")
        #expect(psl.registrableDomain(for: "github.io") == nil)
        #expect(psl.registrableDomain(for: "mybucket.s3.amazonaws.com") == "mybucket.s3.amazonaws.com")
    }

    @Test func wildcardAndExceptionRules() {
        #expect(psl.registrableDomain(for: "foo.ck") == nil)
        #expect(psl.registrableDomain(for: "bar.foo.ck") == "bar.foo.ck")
        #expect(psl.registrableDomain(for: "www.ck") == "www.ck")
        #expect(psl.registrableDomain(for: "sub.www.ck") == "www.ck")

        #expect(psl.registrableDomain(for: "foo.kawasaki.jp") == nil)
        #expect(psl.registrableDomain(for: "bar.foo.kawasaki.jp") == "bar.foo.kawasaki.jp")
        #expect(psl.registrableDomain(for: "city.kawasaki.jp") == "city.kawasaki.jp")
        #expect(psl.registrableDomain(for: "sub.city.kawasaki.jp") == "city.kawasaki.jp")
    }

    @Test func idnAndPunycodeNormalization() {
        // RFC 3492 standard vector: münchen -> xn--mnchen-3ya
        #expect(IDNA.toASCII("m\u{00FC}nchen.de") == "xn--mnchen-3ya.de")
        #expect(IDNA.toASCII("M\u{00DC}NCHEN.DE") == "xn--mnchen-3ya.de")
        #expect(IDNA.isIDN("m\u{00FC}nchen.de"))
        #expect(IDNA.isIDN("xn--mnchen-3ya.de"))
        #expect(!IDNA.isIDN("example.com"))

        // Unicode PSL rule matches both Unicode and punycode input.
        let unicodeResult = psl.registrableDomain(for: "foo.\u{98DF}\u{72EE}.\u{4E2D}\u{56FD}")
        #expect(unicodeResult == "foo.xn--85x722f.xn--fiqs8s")
        #expect(psl.registrableDomain(for: "bar.foo.xn--85x722f.xn--fiqs8s") == "foo.xn--85x722f.xn--fiqs8s")
        #expect(psl.registrableDomain(for: "\u{98DF}\u{72EE}.\u{4E2D}\u{56FD}") == nil)

        #expect(psl.registrableDomain(for: "sub.test.\u{0440}\u{0444}") == "test.xn--p1ai")
    }

    @Test func rejectsIPAddressesAndInvalidHosts() {
        #expect(psl.registrableDomain(for: "127.0.0.1") == nil)
        #expect(psl.registrableDomain(for: "192.168.1.1") == nil)
        #expect(psl.registrableDomain(for: "::1") == nil)
        #expect(psl.registrableDomain(for: "[::1]") == nil)
        #expect(psl.registrableDomain(for: "[2001:db8::1]") == nil)
        #expect(psl.registrableDomain(for: "localhost") == nil)
        #expect(psl.registrableDomain(for: "") == nil)
        #expect(psl.registrableDomain(for: ".example.com") == nil)
        #expect(psl.registrableDomain(for: "a..example.com") == nil)
    }

    @Test func fallbackUsesLastTwoLabels() {
        #expect(PublicSuffixList.fallbackRegistrableDomain(for: "sub.example.com") == "example.com")
        #expect(PublicSuffixList.fallbackRegistrableDomain(for: "example.com") == "example.com")
        #expect(PublicSuffixList.fallbackRegistrableDomain(for: "localhost") == nil)
        #expect(PublicSuffixList.fallbackRegistrableDomain(for: "10.0.0.1") == nil)
        #expect(PublicSuffixList.fallbackRegistrableDomain(for: "[::1]") == nil)
    }

    @Test func parsesBytesLikeText() {
        let fromData = PublicSuffixList(parsing: Data(Self.fixture.utf8))
        #expect(fromData.ruleCount == psl.ruleCount)
        for host in ["a.b.example.co.uk", "x.foo.ck", "a.www.ck", "a.city.kawasaki.jp", "user.github.io", "www.\u{98DF}\u{72EE}.\u{4E2D}\u{56FD}"] {
            #expect(fromData.registrableDomain(for: host) == psl.registrableDomain(for: host))
        }
    }

    @Test func toleratesLineEndingsCaseDuplicatesAndTrailingText() {
        let list = PublicSuffixList(parsing: "// comment\r\nCOM\r\ncom\r\n\tco.UK   trailing words\r\n*\r\n!\r\n*.\r\n\r\n*.CK\n!WWW.ck")
        // `com` once (case folded, deduplicated), `co.uk`, `ck` (wildcard) and `www.ck` (exception);
        // the bare `*`, `!` and `*.` lines carry no rule.
        #expect(list.ruleCount == 4)
        #expect(list.registrableDomain(for: "a.b.example.co.uk") == "example.co.uk")
        #expect(list.registrableDomain(for: "a.b.example.com") == "example.com")
        #expect(list.registrableDomain(for: "a.b.foo.ck") == "b.foo.ck")
        #expect(list.registrableDomain(for: "a.www.ck") == "www.ck")
    }

    @Test func emptyListFallsBackToImplicitRule() {
        let list = PublicSuffixList(parsing: "")
        #expect(list.ruleCount == 0)
        #expect(list.registrableDomain(for: "a.example.co.uk") == "co.uk")
    }
}
