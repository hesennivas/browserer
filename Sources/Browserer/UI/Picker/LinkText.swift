import AppKit
import BrowsererCore

/// The link's host as every picker style shows it: the registrable domain stands out, and
/// credentials in the URL are red, so a lookalike address is easy to spot. A host that is too long
/// loses its beginning, never the domain at its end.
@MainActor
enum LinkText {
    private static let truncation = style(truncating: .byTruncatingHead)
    /// For a sentence with a host in it, whose domain is near the end.
    static let hintTruncation = style(truncating: .byTruncatingMiddle)

    private static func style(truncating mode: NSLineBreakMode) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = mode
        return style
    }

    static func host(_ info: URLDisplayInfo, font: NSFont, emphasizedFont: NSFont) -> NSMutableAttributedString {
        let text = NSMutableAttributedString()
        func append(_ string: String, _ font: NSFont, _ color: NSColor) {
            // The label's own line break mode does not apply to attributed text.
            text.append(NSAttributedString(string: string, attributes: [
                .font: font, .foregroundColor: color, .paragraphStyle: truncation,
            ]))
        }
        if let userInfo = info.userInfoDisplay {
            append(userInfo, emphasizedFont, .systemRed)
        }
        if !info.hostPrefix.isEmpty {
            append(info.hostPrefix, font, .secondaryLabelColor)
        }
        append(info.emphasizedHost, emphasizedFont, .labelColor)
        if let port = info.portDisplay {
            append(port, font, .secondaryLabelColor)
        }
        return text
    }

    static func accessibilityDescription(_ info: URLDisplayInfo) -> String {
        var parts: [String] = []
        if info.isInsecureHTTP { parts.append("Not secure HTTP") }
        if info.hasUserInfo { parts.append("Contains user credentials in URL") }
        if info.isIDN { parts.append("Internationalized domain") }
        parts.append("\(info.hostPrefix)\(info.emphasizedHost)\(info.portDisplay ?? "")")
        return parts.joined(separator: ", ")
    }
}
