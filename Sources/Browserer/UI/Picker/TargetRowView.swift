import AppKit
import BrowsererCore

/// Single reusable row in the picker representing one `BrowserTarget`: pre-rendered app icon
/// (with a profile avatar badge for profile targets), name, and optional single-key hotkey badge.
///
/// Rows are created once and stay in the list; `configure` is a no-op when nothing changed, so
/// presenting the picker again with the same targets does no view work.
@MainActor
final class TargetRowView: NSView {
    static let rowHeight: CGFloat = 34

    /// What a row shows. Images compare by identity: providers hand out cached instances.
    struct Content: Equatable {
        var target: BrowserTarget
        var icon: NSImage?
        var avatar: NSImage?
        var hotkey: Character?

        static func == (lhs: Content, rhs: Content) -> Bool {
            lhs.icon === rhs.icon && lhs.avatar === rhs.avatar && lhs.hotkey == rhs.hotkey && lhs.target == rhs.target
        }
    }

    /// Position of the row in the list; reported back by the callbacks.
    let index: Int

    private let titleCell = NSTextFieldCell(textCell: "")

    private static let hotkeyFont = NSFont.monospacedSystemFont(ofSize: 11, weight: .medium)
    private static let palette: [NSColor] = [
        .systemBlue, .systemPurple, .systemPink, .systemOrange, .systemTeal, .systemGreen, .systemIndigo, .systemBrown,
    ]
    private static let initialFont = NSFont.systemFont(ofSize: 8, weight: .bold)

    private var content: Content?
    private var isSelected = false
    private var trackingAreaRef: NSTrackingArea?

    var onHover: ((Int) -> Void)?
    /// `(index, options, always)`: `always` is true for Cmd+click ("Always open here").
    var onActivate: ((Int, LaunchOptions, Bool) -> Void)?
    /// Name of the "Always open here" accessibility action, or nil when it is not available.
    var alwaysOpenActionName: String? {
        didSet {
            guard alwaysOpenActionName != oldValue else { return }
            updateAccessibilityActions()
        }
    }

    private static let fallbackIcon: NSImage = {
        let symbol = NSImage(systemSymbolName: "globe", accessibilityDescription: nil) ?? NSImage()
        symbol.size = NSSize(width: 22, height: 22)
        return symbol
    }()

    private static let titleStyle: NSParagraphStyle = {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        return style
    }()

    private static let titleFont = NSFont.systemFont(ofSize: 13, weight: .regular)
    private static let profileFont = NSFont.systemFont(ofSize: 13, weight: .medium)

    init(index: Int) {
        self.index = index
        super.init(frame: NSRect(x: 0, y: 0, width: PickerViewController.panelWidth, height: Self.rowHeight))
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: Self.rowHeight).isActive = true
        titleCell.usesSingleLineMode = true
        titleCell.lineBreakMode = .byTruncatingTail
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    var target: BrowserTarget? { content?.target }

    func configure(_ content: Content, isSelected: Bool) {
        guard content != self.content || isSelected != self.isSelected else { return }
        self.content = content
        self.isSelected = isSelected
        updateTitle()
    }

    func setSelected(_ selected: Bool) {
        guard isSelected != selected else { return }
        isSelected = selected
        updateTitle()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    /// The row is a single accessible button. Draw its decorations together so the idle
    /// picker only keeps one view per target, with no layout constraints between decorations.
    override func draw(_ dirtyRect: NSRect) {
        guard let content else { return }
        let background = bounds.insetBy(dx: 6, dy: 1)
        if isSelected {
            NSColor.controlAccentColor.withAlphaComponent(0.85).setFill()
            NSBezierPath(roundedRect: background, xRadius: 7, yRadius: 7).fill()
        }

        let rtl = userInterfaceLayoutDirection == .rightToLeft
        let interior = background.insetBy(dx: 8, dy: 0)
        let (icon, textArea) = interior.divided(atDistance: 22, from: rtl ? .maxXEdge : .minXEdge)
        let iconRect = icon.insetBy(dx: 0, dy: 5)
        (content.icon ?? Self.fallbackIcon).draw(in: iconRect)
        if let profile = content.target.profile {
            let centerX = rtl ? iconRect.minX + 2 : iconRect.maxX - 2
            let radius: CGFloat = 6.5
            let rect = NSRect(x: centerX - radius, y: iconRect.minY + 2 - radius, width: 2 * radius, height: 2 * radius)
            drawAvatar(profile, image: content.avatar, in: rect)
        }

        var titleRect = textArea
        if let hotkey = content.hotkey {
            let key = NSAttributedString(string: String(hotkey).uppercased(), attributes: [
                .font: Self.hotkeyFont, .foregroundColor: isSelected ? NSColor.white : NSColor.secondaryLabelColor,
            ])
            let width = max(20, ceil(key.size().width) + 14)
            let (badge, rest) = textArea.divided(atDistance: width, from: rtl ? .minXEdge : .maxXEdge)
            drawBadge(key, in: badge.insetBy(dx: 0, dy: 6))
            titleRect = rest
        }
        let height = titleCell.cellSize.height
        titleCell.draw(withFrame: titleRect.insetBy(dx: 7, dy: (titleRect.height - height) / 2), in: self)
    }

    private func drawBadge(_ key: NSAttributedString, in rect: NSRect) {
        let path = NSBezierPath(roundedRect: rect.insetBy(dx: 0.25, dy: 0.25), xRadius: 4.75, yRadius: 4.75)
        let fill = isSelected ? NSColor.white.withAlphaComponent(0.18) : NSColor.quaternaryLabelColor.withAlphaComponent(0.45)
        let border = isSelected ? NSColor.white.withAlphaComponent(0.32) : NSColor.separatorColor
        fill.setFill()
        path.fill()
        border.setStroke()
        path.lineWidth = 0.5
        path.stroke()
        let size = key.size()
        key.draw(at: NSPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2))
    }

    private func drawAvatar(_ profile: BrowserProfile, image: NSImage?, in rect: NSRect) {
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        let circle = NSBezierPath(ovalIn: rect)
        circle.addClip()
        if let image {
            let size = image.size
            let scale = min(rect.width / max(size.width, 1), rect.height / max(size.height, 1))
            image.draw(in: rect.insetBy(
                dx: (rect.width - size.width * scale) / 2,
                dy: (rect.height - size.height * scale) / 2
            ))
        } else {
            let index = ProfileBadge.colorIndex(for: profile.id, count: Self.palette.count)
            Self.palette[index].setFill()
            circle.fill()
            let initial = NSAttributedString(string: ProfileBadge.initial(for: profile.name), attributes: [
                .font: Self.initialFont, .foregroundColor: NSColor.white,
            ])
            let size = initial.size()
            initial.draw(at: NSPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2 + 0.5))
        }
        NSColor.windowBackgroundColor.setStroke()
        // Clipping leaves the inner half of the stroke as the 1.25 pt ring.
        circle.lineWidth = 2.5
        circle.stroke()
    }

    /// `Google Chrome · Work`: the profile name in a heavier weight so profiles of one browser
    /// are easy to tell apart.
    private func updateTitle() {
        needsDisplay = true
        guard let target else { return }
        let primary: NSColor = isSelected ? .white : .labelColor
        let title = NSMutableAttributedString(
            string: target.appName,
            attributes: [.font: Self.titleFont, .foregroundColor: primary]
        )
        if let profile = target.profile {
            let secondary: NSColor = isSelected ? NSColor.white.withAlphaComponent(0.7) : .tertiaryLabelColor
            title.append(NSAttributedString(string: " \u{00B7} ", attributes: [.font: Self.titleFont, .foregroundColor: secondary]))
            title.append(NSAttributedString(string: profile.name, attributes: [.font: Self.profileFont, .foregroundColor: primary]))
        }
        title.addAttribute(.paragraphStyle, value: Self.titleStyle, range: NSRange(location: 0, length: title.length))
        titleCell.attributedStringValue = title
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func mouseEntered(with event: NSEvent) {
        onHover?(index)
    }

    override func mouseUp(with event: NSEvent) {
        guard content != nil else { return }
        let local = convert(event.locationInWindow, from: nil)
        guard bounds.contains(local) else { return }
        let flags = event.modifierFlags
        let options = LaunchOptions(
            inBackground: flags.contains(.shift),
            privateWindow: flags.contains(.option)
        )
        onActivate?(index, options, flags.contains(.command))
    }

    // MARK: - Accessibility

    override func isAccessibilityElement() -> Bool { true }

    override func accessibilityRole() -> NSAccessibility.Role? { .button }

    override func accessibilityLabel() -> String? {
        guard let content else { return nil }
        return PickerText.rowAccessibilityLabel(for: content.target, hotkey: content.hotkey)
    }

    override func isAccessibilitySelected() -> Bool { isSelected }

    override func accessibilityPerformPress() -> Bool {
        guard content != nil else { return false }
        onActivate?(index, .default, false)
        return true
    }

    private func updateAccessibilityActions() {
        guard let name = alwaysOpenActionName else {
            setAccessibilityCustomActions(nil)
            return
        }
        let action = NSAccessibilityCustomAction(name: name) { [weak self] in
            guard let self, self.content != nil else { return false }
            self.onActivate?(self.index, .default, true)
            return true
        }
        setAccessibilityCustomActions([action])
    }
}
