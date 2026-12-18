import Foundation
import Testing
@testable import BrowsererCore

@Suite("URLCleaner")
struct URLCleanerTests {
    let cleaner = URLCleaner()

    @Test func stripsAllTrackingParameters() {
        let params = [
            "utm_source=twitter",
            "utm_medium=social",
            "utm_campaign=launch",
            "utm_term=swift",
            "utm_content=hero",
            "utm_id=123",
            "fbclid=fb1",
            "gclid=g1",
            "dclid=d1",
            "gbraid=gb1",
            "wbraid=wb1",
            "msclkid=ms1",
            "yclid=y1",
            "mc_cid=mc1",
            "mc_eid=mc2",
            "igshid=ig1",
            "_hsenc=hs1",
            "_hsmi=hs2",
            "mkt_tok=mk1",
            "oly_anon_id=oa1",
            "oly_enc_id=oe1",
            "vero_id=v1",
            "rb_clickid=rb1",
            "s_cid=sc1",
        ]
        let url = URL(string: "https://example.com/post?\(params.joined(separator: "&"))")!
        #expect(cleaner.clean(url).absoluteString == "https://example.com/post")
    }

    @Test func matchesTrackingParameterNamesCaseInsensitively() {
        let url = URL(string: "https://example.com/p?UTM_Source=x&FbClId=y&GCLID=z&keep=1")!
        #expect(cleaner.clean(url).absoluteString == "https://example.com/p?keep=1")
    }

    @Test func preservesRemainingParameterOrderAndEncodingByteForByte() {
        let raw = "https://example.com/search?redirect=https%3A%2F%2Ffoo.bar%2Fa+b%20c&utm_source=nl&q=hello+world&tag=a%2Fb&fbclid=123&empty=&flag#sec%201"
        let expected = "https://example.com/search?redirect=https%3A%2F%2Ffoo.bar%2Fa+b%20c&q=hello+world&tag=a%2Fb&empty=&flag#sec%201"
        let url = URL(string: raw)!
        #expect(cleaner.clean(url).absoluteString == expected)
    }

    @Test func stripsSIOnlyOnDesignatedHosts() {
        let strippedHosts = [
            "https://youtube.com/watch?v=abc&si=track",
            "https://www.youtube.com/watch?v=abc&si=track",
            "https://m.youtube.com/watch?v=abc&si=track",
            "https://music.youtube.com/watch?v=abc&si=track",
            "https://youtu.be/abc?si=track&t=42",
            "https://open.spotify.com/track/123?SI=track",
        ]
        let expected = [
            "https://youtube.com/watch?v=abc",
            "https://www.youtube.com/watch?v=abc",
            "https://m.youtube.com/watch?v=abc",
            "https://music.youtube.com/watch?v=abc",
            "https://youtu.be/abc?t=42",
            "https://open.spotify.com/track/123",
        ]
        for (input, exp) in zip(strippedHosts, expected) {
            #expect(cleaner.clean(URL(string: input)!).absoluteString == exp)
        }

        let preservedHosts = [
            "https://example.com/?si=keep",
            "https://spotify.com/?si=keep",
            "https://notyoutube.com/?si=keep",
        ]
        for input in preservedHosts {
            #expect(cleaner.clean(URL(string: input)!).absoluteString == input)
        }
    }

    @Test func dropsDanglingQuestionMarkAndPreservesFragment() {
        let withFrag = URL(string: "https://example.com/article?utm_source=hn#comments")!
        #expect(cleaner.clean(withFrag).absoluteString == "https://example.com/article#comments")

        let bareQuestion = URL(string: "https://example.com/article?#top")!
        #expect(cleaner.clean(bareQuestion).absoluteString == "https://example.com/article#top")

        let questionInFragmentOnly = URL(string: "https://example.com/app#route?utm_source=keep")!
        #expect(cleaner.clean(questionInFragmentOnly).absoluteString == "https://example.com/app#route?utm_source=keep")
    }

    @Test func worksOnHTTPAndIgnoresNonHTTPSchemes() {
        let http = URL(string: "http://example.com/page?utm_source=a&id=2")!
        #expect(cleaner.clean(http).absoluteString == "http://example.com/page?id=2")

        let file = URL(string: "file:///Users/test/index.html?utm_source=a")!
        #expect(cleaner.clean(file) == file)

        let mailto = URL(string: "mailto:user@example.com?utm_source=a")!
        #expect(cleaner.clean(mailto) == mailto)

        let custom = URL(string: "myapp://open?utm_source=a&fbclid=b")!
        #expect(cleaner.clean(custom) == custom)
    }

    @Test func leavesCleanURLUntouched() {
        let raw = "https://example.com/a/b?x=1%202&y=a+b#frag"
        let url = URL(string: raw)!
        #expect(cleaner.clean(url).absoluteString == raw)
    }

    @Test func handlesUppercaseSchemeAndValuelessTrackingParams() {
        let url = URL(string: "HTTPS://Example.com/path?fbclid&utm_source=abc&ok")!
        #expect(cleaner.clean(url).absoluteString == "HTTPS://Example.com/path?ok")
    }
}
