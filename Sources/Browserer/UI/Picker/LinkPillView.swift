import AppKit
import BrowsererCore

/// The one-line link header that goes with the donut: URL warnings, the host, the start of the
/// path, and how many links wait. While modifier keys are held it says what they will do instead.
@MainActor
final class LinkPillView: NSView {
    static let height: CGFloat = 28
    private static let maxWidth: CGFloat = 320

    private static let hostFont = NSFont.systemFont(ofSize: 12, weight: .regular)
    private static let hostBoldFont = NSFont.systemFont(ofSize: 12, weight: .semibold)
    private static let pathFont = NSFont.systemFont(ofSize: 11, weight: .regular)

    private let stack = NSStackView()
    private let httpBadge = BadgePillView(text: "HTTP", tint: .systemOrange)
    private let userInfoBadge = BadgePillView(text: "USER@", tint: .systemRed)
    private let idnBadge = BadgePillView(text: "IDN", tint: .systemBlue)
    private let hostLabel = NSTextField(labelWithString: "")
    private let pathLabel = NSTextField(labelWithString: "")
    private let pendingBadge = BadgePillView(text: "", tint: .controlAccentColor, emphasized: true)

    private var info: URLDisplayInfo?
    /// Replaces the URL while set.
    private var hint: String?

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: Self.maxWidth, height: Self.height))
        for label in [hostLabel, pathLabel] {
            label.translatesAutoresizingMaskIntoConstraints = false
            label.maximumNumberOfLines = 1
        }
        // The registrable domain is at the end of the host: never cut that part off.
        hostLabel.lineBreakMode = .byTruncatingHead
        hostLabel.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        pathLabel.lineBreakMode = .byTruncatingTail
        pathLabel.font = Self.pathFont
        pathLabel.textColor = .secondaryLabelColor
        pathLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 5
        stack.detachesHiddenViews = true
        for view in [httpBadge, userInfoBadge, idnBadge, hostLabel, pathLabel, pendingBadge] {
            stack.addArrangedSubview(view)
        }
        stack.setCustomSpacing(1, after: hostLabel)
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            stack.widthAnchor.constraint(lessThanOrEqualToConstant: Self.maxWidth - 24),
        ])
        for badge in [httpBadge, userInfoBadge, idnBadge, pendingBadge] { badge.isHidden = true }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// The size that fits the current text.
    var preferredSize: NSSize {
        NSSize(width: min(Self.maxWidth, ceil(stack.fittingSize.width) + 24), height: Self.height)
    }

    func show(_ info: URLDisplayInfo) {
        self.info = info
        render()
    }

    /// Returns whether the text changed.
    func setHint(_ hint: String?) -> Bool {
        guard hint != self.hint else { return false }
        self.hint = hint
        render()
        return true
    }

    func setPendingCount(_ count: Int) {
        pendingBadge.isHidden = count == 0
        guard count > 0 else { return }
        pendingBadge.setText("+\(count)")
        pendingBadge.setAccessibilityLabel(PickerText.pendingAccessibilityLabel(count))
    }

    private func render() {
        guard let info else { return }
        httpBadge.isHidden = hint != nil || !info.isInsecureHTTP
        userInfoBadge.isHidden = hint != nil || !info.hasUserInfo
        idnBadge.isHidden = hint != nil || !info.isIDN
        if let hint {
            hostLabel.attributedStringValue = NSAttributedString(
                string: hint, attributes: [
                    .font: Self.hostBoldFont, .foregroundColor: NSColor.labelColor, .paragraphStyle: LinkText.hintTruncation,
                ]
            )
            hostLabel.setAccessibilityLabel(hint)
            pathLabel.isHidden = true
        } else {
            hostLabel.attributedStringValue = LinkText.host(info, font: Self.hostFont, emphasizedFont: Self.hostBoldFont)
            hostLabel.setAccessibilityLabel(LinkText.accessibilityDescription(info))
            // A bare "/" says nothing.
            let path = info.truncatedPathAndQuery(maxLength: 64)
            pathLabel.stringValue = path
            pathLabel.isHidden = path.isEmpty || path == "/"
        }
    }
}
