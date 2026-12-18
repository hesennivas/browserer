import Foundation

/// Decomposed, anti-phishing representation of a URL for display in the picker's URL bar.
///
/// Highlights the registrable domain (eTLD+1), converts IDN hosts to punycode, flags insecure
/// `http` schemes and `user@host` userinfo, and middle-truncates long paths.
public struct URLDisplayInfo: Hashable, Sendable {
    public let scheme: String?
    public let isInsecureHTTP: Bool
    public let hasUserInfo: Bool
    public let userInfoDisplay: String?
    public let isIDN: Bool
    /// Subdomain prefix including trailing dot (e.g. `"docs."`), empty when none.
    public let hostPrefix: String
    /// Registrable domain (eTLD+1) in punycode/ASCII, or the full host when no eTLD+1 applies
    /// (IP address, localhost, bare public suffix), or filename for `file://` URLs.
    public let emphasizedHost: String
    /// Optional port suffix (e.g. `":8080"`).
    public let portDisplay: String?
    /// Remaining path, query, and fragment (omitted when just `"/"`).
    public let pathAndQuery: String

    public init(url: URL, psl: PublicSuffixList? = nil) {
        let scheme = url.scheme.map(IDNA.lowercaseASCII)
        self.scheme = scheme
        self.isInsecureHTTP = (scheme == "http")

        if scheme == "file" {
            self.hasUserInfo = false
            self.userInfoDisplay = nil
            self.isIDN = false
            let filePath = url.path(percentEncoded: false)
            let fileName = url.lastPathComponent
            var parentPath = url.deletingLastPathComponent().path(percentEncoded: false)
            if parentPath.count > 1 && parentPath.hasSuffix("/") {
                parentPath.removeLast()
            }
            self.hostPrefix = ""
            self.emphasizedHost = fileName.isEmpty ? filePath : fileName
            self.portDisplay = nil
            self.pathAndQuery = parentPath
            return
        }

        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)

        if let user = components?.user {
            self.hasUserInfo = true
            if components?.password != nil {
                self.userInfoDisplay = "\(user):***@"
            } else {
                self.userInfoDisplay = "\(user)@"
            }
        } else if components?.password != nil {
            self.hasUserInfo = true
            self.userInfoDisplay = ":***@"
        } else {
            self.hasUserInfo = false
            self.userInfoDisplay = nil
        }

        let rawHost = components?.percentEncodedHost ?? url.host(percentEncoded: false) ?? ""
        self.isIDN = IDNA.isIDN(rawHost)
        let asciiHost = IDNA.toASCII(rawHost) ?? rawHost

        let registrable: String?
        if let psl {
            registrable = psl.registrableDomain(for: asciiHost)
        } else {
            registrable = PublicSuffixList.fallbackRegistrableDomain(for: asciiHost)
        }

        let cleanHost = asciiHost.hasSuffix(".") ? String(asciiHost.dropLast()) : asciiHost
        if let registrable, cleanHost.count > registrable.count, cleanHost.hasSuffix("." + registrable) {
            let prefixEnd = cleanHost.index(cleanHost.endIndex, offsetBy: -registrable.count)
            self.hostPrefix = String(cleanHost[..<prefixEnd])
            self.emphasizedHost = registrable
        } else if let registrable {
            self.hostPrefix = ""
            self.emphasizedHost = registrable
        } else {
            self.hostPrefix = ""
            self.emphasizedHost = cleanHost.isEmpty ? url.absoluteString : cleanHost
        }

        if let port = components?.port {
            self.portDisplay = ":\(port)"
        } else {
            self.portDisplay = nil
        }

        self.pathAndQuery = Self.extractPathAndQuery(from: url, components: components)
    }

    /// Middle-truncates `pathAndQuery` to at most `maxLength` characters.
    public func truncatedPathAndQuery(maxLength: Int = 56) -> String {
        Self.middleTruncate(pathAndQuery, maxLength: maxLength)
    }

    public static func middleTruncate(_ text: String, maxLength: Int) -> String {
        guard maxLength >= 5, text.count > maxLength else { return text }
        let ellipsis = "..."
        let budget = maxLength - ellipsis.count
        let headCount = (budget + 1) / 2
        let tailCount = budget - headCount
        let head = text.prefix(headCount)
        let tail = text.suffix(tailCount)
        return "\(head)\(ellipsis)\(tail)"
    }

    private static func extractPathAndQuery(from url: URL, components: URLComponents?) -> String {
        let path = components?.percentEncodedPath ?? ""
        let query = components?.percentEncodedQuery
        let fragment = components?.percentEncodedFragment

        var result = ""
        if !path.isEmpty && (path != "/" || query != nil || fragment != nil) {
            result.append(path)
        }
        if let query {
            result.append("?")
            result.append(query)
        }
        if let fragment {
            result.append("#")
            result.append(fragment)
        }
        return result
    }
}
