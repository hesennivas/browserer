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

    private let highlightView = NSView()
    private let iconView = NSImageView()
    private let avatarView = ProfileAvatarView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let badgeContainer = NSView()
    private let badgeLabel = NSTextField(labelWithString: "")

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

    private static let titleFont = NSFont.systemFont(ofSize: 13, weight: .regular)
    private static let profileFont = NSFont.systemFont(ofSize: 13, weight: .medium)

    init(index: Int) {
        self.index = index
        super.init(frame: NSRect(x: 0, y: 0, width: PickerViewController.panelWidth, height: Self.rowHeight))
        setupViews()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private func setupViews() {
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true

        highlightView.translatesAutoresizingMaskIntoConstraints = false
        highlightView.wantsLayer = true
        highlightView.layer?.cornerRadius = 7
        highlightView.layer?.masksToBounds = true
        addSubview(highlightView)

        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.setContentHuggingPriority(.required, for: .horizontal)
        addSubview(iconView)

        avatarView.isHidden = true
        addSubview(avatarView)

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = Self.titleFont
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        addSubview(titleLabel)

        badgeContainer.translatesAutoresizingMaskIntoConstraints = false
        badgeContainer.wantsLayer = true
        badgeContainer.layer?.cornerRadius = 5
        badgeContainer.layer?.borderWidth = 0.5
        badgeContainer.setContentHuggingPriority(.required, for: .horizontal)
        badgeContainer.isHidden = true
        addSubview(badgeContainer)

        badgeLabel.translatesAutoresizingMaskIntoConstraints = false
        badgeLabel.font = .monospacedSystemFont(ofSize: 11, weight: .medium)
        badgeLabel.alignment = .center
        badgeContainer.addSubview(badgeLabel)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: Self.rowHeight),

            highlightView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            highlightView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            highlightView.topAnchor.constraint(equalTo: topAnchor, constant: 1),
            highlightView.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -1),

            iconView.leadingAnchor.constraint(equalTo: highlightView.leadingAnchor, constant: 8),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 22),
            iconView.heightAnchor.constraint(equalToConstant: 22),

            avatarView.widthAnchor.constraint(equalToConstant: ProfileAvatarView.diameter),
            avatarView.heightAnchor.constraint(equalToConstant: ProfileAvatarView.diameter),
            avatarView.centerXAnchor.constraint(equalTo: iconView.trailingAnchor, constant: -2),
            avatarView.centerYAnchor.constraint(equalTo: iconView.bottomAnchor, constant: -2),

            titleLabel.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 9),
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: badgeContainer.leadingAnchor, constant: -8),

            badgeContainer.trailingAnchor.constraint(equalTo: highlightView.trailingAnchor, constant: -8),
            badgeContainer.centerYAnchor.constraint(equalTo: centerYAnchor),
            badgeContainer.widthAnchor.constraint(greaterThanOrEqualToConstant: 20),
            badgeContainer.heightAnchor.constraint(equalToConstant: 20),

            badgeLabel.leadingAnchor.constraint(equalTo: badgeContainer.leadingAnchor, constant: 5),
            badgeLabel.trailingAnchor.constraint(equalTo: badgeContainer.trailingAnchor, constant: -5),
            badgeLabel.centerYAnchor.constraint(equalTo: badgeContainer.centerYAnchor),
        ])

        updateColors()
    }

    var target: BrowserTarget? { content?.target }

    /// Shows `content`; does nothing when it is what the row already shows.
    func configure(_ content: Content, isSelected: Bool) {
        let selectionChanged = isSelected != self.isSelected
        self.isSelected = isSelected
        guard content != self.content else {
            if selectionChanged { updateColors() }
            return
        }
        let old = self.content
        self.content = content

        if content.icon !== old?.icon || old == nil {
            iconView.image = content.icon ?? Self.fallbackIcon
        }

        if let profile = content.target.profile {
            avatarView.show(profile: profile, image: content.avatar)
            avatarView.isHidden = false
        } else {
            avatarView.isHidden = true
        }

        if let hotkey = content.hotkey {
            badgeLabel.stringValue = String(hotkey).uppercased()
            badgeContainer.isHidden = false
        } else {
            badgeContainer.isHidden = true
        }

        updateColors()
    }

    func setSelected(_ selected: Bool) {
        guard isSelected != selected else { return }
        isSelected = selected
        updateColors()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    private func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            if isSelected {
                highlightView.layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.85).cgColor
                badgeContainer.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.18).cgColor
                badgeContainer.layer?.borderColor = NSColor.white.withAlphaComponent(0.32).cgColor
                badgeLabel.textColor = .white
            } else {
                highlightView.layer?.backgroundColor = NSColor.clear.cgColor
                badgeContainer.layer?.backgroundColor = NSColor.quaternaryLabelColor.withAlphaComponent(0.45).cgColor
                badgeContainer.layer?.borderColor = NSColor.separatorColor.cgColor
                badgeLabel.textColor = .secondaryLabelColor
            }
        }
        updateTitle()
    }

    /// `Google Chrome · Work`: the profile name in a heavier weight so profiles of one browser
    /// are easy to tell apart.
    private func updateTitle() {
        guard let target = content?.target else {
            titleLabel.stringValue = ""
            return
        }
        let primary: NSColor = isSelected ? .white : .labelColor
        guard let profile = target.profile else {
            titleLabel.attributedStringValue = NSAttributedString(
                string: target.appName,
                attributes: [.font: Self.titleFont, .foregroundColor: primary]
            )
            return
        }
        let secondary: NSColor = isSelected ? NSColor.white.withAlphaComponent(0.7) : .tertiaryLabelColor
        let title = NSMutableAttributedString(
            string: target.appName,
            attributes: [.font: Self.titleFont, .foregroundColor: primary]
        )
        title.append(NSAttributedString(string: " \u{00B7} ", attributes: [.font: Self.titleFont, .foregroundColor: secondary]))
        title.append(NSAttributedString(string: profile.name, attributes: [.font: Self.profileFont, .foregroundColor: primary]))
        titleLabel.attributedStringValue = title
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

/// Small round badge over the app icon of a profile target: the profile's avatar picture, or
/// its initial on a color derived from the profile id.
@MainActor
final class ProfileAvatarView: NSView {
    static let diameter: CGFloat = 13

    private static let palette: [NSColor] = [
        .systemBlue, .systemPurple, .systemPink, .systemOrange, .systemTeal, .systemGreen, .systemIndigo, .systemBrown,
    ]
    private static let initialFont = NSFont.systemFont(ofSize: 8, weight: .bold)

    private let imageView = NSImageView()
    private let initialLabel = NSTextField(labelWithString: "")
    private var fillColor: NSColor = .clear

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: Self.diameter, height: Self.diameter))
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = Self.diameter / 2
        layer?.masksToBounds = true
        layer?.borderWidth = 1.25

        imageView.translatesAutoresizingMaskIntoConstraints = false
        imageView.imageScaling = .scaleProportionallyUpOrDown
        addSubview(imageView)

        initialLabel.translatesAutoresizingMaskIntoConstraints = false
        initialLabel.font = Self.initialFont
        initialLabel.alignment = .center
        initialLabel.textColor = .white
        addSubview(initialLabel)

        NSLayoutConstraint.activate([
            imageView.leadingAnchor.constraint(equalTo: leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: trailingAnchor),
            imageView.topAnchor.constraint(equalTo: topAnchor),
            imageView.bottomAnchor.constraint(equalTo: bottomAnchor),
            initialLabel.centerXAnchor.constraint(equalTo: centerXAnchor),
            initialLabel.centerYAnchor.constraint(equalTo: centerYAnchor, constant: 0.5),
        ])
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func show(profile: BrowserProfile, image: NSImage?) {
        if let image {
            imageView.image = image
            imageView.isHidden = false
            initialLabel.isHidden = true
            fillColor = .clear
        } else {
            imageView.image = nil
            imageView.isHidden = true
            initialLabel.stringValue = ProfileBadge.initial(for: profile.name)
            initialLabel.isHidden = false
            fillColor = Self.palette[ProfileBadge.colorIndex(for: profile.id, count: Self.palette.count)]
        }
        updateColors()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    private func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = fillColor.cgColor
            // A ring in the panel's color separates the badge from the icon beneath it.
            layer?.borderColor = NSColor.windowBackgroundColor.cgColor
        }
    }
}
