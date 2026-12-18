import AppKit
import BrowsererCore

/// Single reusable row in the picker representing one `BrowserTarget`:
/// pre-rendered icon, display name, and optional single-key hotkey badge.
@MainActor
final class TargetRowView: NSView {
    static let rowHeight: CGFloat = 34

    private let highlightView = NSView()
    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let badgeContainer = NSView()
    private let badgeLabel = NSTextField(labelWithString: "")

    private var target: BrowserTarget?
    private var hotkey: Character?
    private var isSelected = false
    private var trackingAreaRef: NSTrackingArea?

    var onHover: (() -> Void)?
    var onActivate: ((BrowserTarget, LaunchOptions) -> Void)?

    private static let fallbackIcon: NSImage = {
        let symbol = NSImage(systemSymbolName: "globe", accessibilityDescription: nil) ?? NSImage()
        symbol.size = NSSize(width: 22, height: 22)
        return symbol
    }()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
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

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = .systemFont(ofSize: 13, weight: .regular)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        addSubview(titleLabel)

        badgeContainer.translatesAutoresizingMaskIntoConstraints = false
        badgeContainer.wantsLayer = true
        badgeContainer.layer?.cornerRadius = 5
        badgeContainer.layer?.borderWidth = 0.5
        badgeContainer.setContentHuggingPriority(.required, for: .horizontal)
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

            titleLabel.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 8),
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

    func configure(
        target: BrowserTarget,
        icon: NSImage?,
        hotkey: Character?,
        showHotkey: Bool,
        isSelected: Bool
    ) {
        self.target = target
        self.hotkey = showHotkey ? hotkey : nil
        self.isSelected = isSelected

        iconView.image = icon ?? Self.fallbackIcon
        titleLabel.stringValue = target.displayName

        if showHotkey, let hotkey {
            badgeLabel.stringValue = String(hotkey).uppercased()
            badgeContainer.isHidden = false
        } else {
            badgeLabel.stringValue = ""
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
                titleLabel.textColor = .white
                badgeContainer.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.18).cgColor
                badgeContainer.layer?.borderColor = NSColor.white.withAlphaComponent(0.32).cgColor
                badgeLabel.textColor = .white
            } else {
                highlightView.layer?.backgroundColor = NSColor.clear.cgColor
                titleLabel.textColor = .labelColor
                badgeContainer.layer?.backgroundColor = NSColor.quaternaryLabelColor.withAlphaComponent(0.45).cgColor
                badgeContainer.layer?.borderColor = NSColor.separatorColor.cgColor
                badgeLabel.textColor = .secondaryLabelColor
            }
        }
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
        onHover?()
    }

    override func mouseUp(with event: NSEvent) {
        guard let target else { return }
        let local = convert(event.locationInWindow, from: nil)
        guard bounds.contains(local) else { return }
        let flags = event.modifierFlags
        let options = LaunchOptions(
            inBackground: flags.contains(.shift),
            privateWindow: flags.contains(.option)
        )
        onActivate?(target, options)
    }

    // MARK: - Accessibility

    override func isAccessibilityElement() -> Bool { true }

    override func accessibilityRole() -> NSAccessibility.Role? { .button }

    override func accessibilityLabel() -> String? {
        guard let target else { return nil }
        if let hotkey {
            return "\(target.displayName), hotkey \(String(hotkey).uppercased())"
        }
        return target.displayName
    }

    override func accessibilityPerformPress() -> Bool {
        guard let target else { return false }
        onActivate?(target, .default)
        return true
    }
}
