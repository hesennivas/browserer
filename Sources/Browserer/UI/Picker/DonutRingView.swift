import AppKit
import BrowsererCore

/// Draws the donut's zones (icon and short name) with the highlighted one in the accent color, and
/// passes on the pointer. The ring's translucent background is its `PickerSurfaceView`.
@MainActor
final class DonutRingView: NSView {
    struct Zone {
        var target: BrowserTarget
        var icon: NSImage?
        var avatar: NSImage?
        var hotkey: Character?
    }

    private static let iconSize: CGFloat = 30
    private static let labelFont = NSFont.systemFont(ofSize: 10.5, weight: .medium)
    private static let labelStyle: NSParagraphStyle = {
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        style.lineBreakMode = .byTruncatingTail
        return style
    }()

    private(set) var layout = DonutLayout(zoneCount: 0)
    private var zones: [Zone] = []
    private var elements: [ZoneElementView] = []

    var highlighted: Int? {
        didSet {
            if highlighted != oldValue { needsDisplay = true }
        }
    }

    /// Fades the targets that cannot open a private window, while one is asked for.
    var dimsNonPrivate = false {
        didSet {
            if dimsNonPrivate != oldValue { needsDisplay = true }
        }
    }

    var onPointerMoved: (() -> Void)?
    /// A click at an offset from the center.
    var onClick: ((_ dx: Double, _ dy: Double) -> Void)?
    /// `(index, always)` for the accessibility actions.
    var onActivate: ((Int, Bool) -> Void)?
    /// Name of the "Always open here" accessibility action, or nil when it is not available.
    var alwaysOpenActionName: String?

    func configure(zones: [Zone]) {
        self.zones = zones
        layout = DonutLayout(zoneCount: zones.count)
        elements.forEach { $0.removeFromSuperview() }
        elements = zones.indices.map { ZoneElementView(index: $0, ring: self) }
        elements.forEach(addSubview)
        positionElements()
        needsDisplay = true
    }

    var diameter: CGFloat { layout.outerRadius * 2 }

    private var center: NSPoint { NSPoint(x: bounds.midX, y: bounds.midY) }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    // MARK: - Drawing

    /// The ring as a path in a view or image where its center is at `center`.
    static func ringPath(_ layout: DonutLayout, center: NSPoint) -> NSBezierPath {
        let path = NSBezierPath()
        path.windingRule = .evenOdd
        for radius in [layout.outerRadius, layout.innerRadius] {
            path.appendOval(in: NSRect(x: center.x - radius, y: center.y - radius, width: 2 * radius, height: 2 * radius))
        }
        return path
    }

    override func draw(_ dirtyRect: NSRect) {
        drawBorders()
        if let highlighted, zones.indices.contains(highlighted), !dimsNonPrivate || zones[highlighted].target.canOpenPrivately {
            drawHighlight(highlighted)
        }
        guard !zones.isEmpty else {
            drawEmptyMessage()
            return
        }
        for (index, zone) in zones.enumerated() {
            let middle = contentCenter(of: index)
            if dimsNonPrivate, !zone.target.canOpenPrivately, let context = NSGraphicsContext.current?.cgContext {
                context.saveGState()
                context.setAlpha(0.35)
                // As one layer: images do not take on the context's alpha by themselves.
                context.beginTransparencyLayer(auxiliaryInfo: nil)
                draw(zone, at: middle, isHighlighted: false)
                context.endTransparencyLayer()
                context.restoreGState()
            } else {
                draw(zone, at: middle, isHighlighted: index == highlighted)
            }
        }
    }

    private func point(angle: Double, radius: Double) -> NSPoint {
        let offset = DonutLayout.offset(angle: angle, radius: radius)
        return NSPoint(x: center.x + offset.dx, y: center.y + offset.dy)
    }

    private func contentCenter(of index: Int) -> NSPoint {
        point(angle: layout.middleAngle(of: index), radius: layout.middleRadius)
    }

    private func drawBorders() {
        NSColor.separatorColor.setStroke()
        // Glass has its own rim around the outside, but knows nothing of the hole.
        let edges = PickerSurfaceView.isGlass ? [layout.innerRadius + 0.25] : [layout.outerRadius - 0.25, layout.innerRadius + 0.25]
        for radius in edges {
            let circle = NSBezierPath(ovalIn: NSRect(x: center.x - radius, y: center.y - radius, width: 2 * radius, height: 2 * radius))
            circle.lineWidth = 0.5
            circle.stroke()
        }
        guard layout.zoneCount > 1 else { return }
        let dividers = NSBezierPath()
        for index in 0..<layout.zoneCount {
            let angle = layout.middleAngle(of: index) + layout.sweep / 2
            dividers.move(to: point(angle: angle, radius: layout.innerRadius))
            dividers.line(to: point(angle: angle, radius: layout.outerRadius))
        }
        dividers.lineWidth = 1
        dividers.stroke()
    }

    /// The accent fill of a selected list row, bent into the zone.
    private func drawHighlight(_ index: Int) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let inset = 4.0
        let corner = 7.0
        // Stroking the outline with round joins rounds the corners by `corner`.
        let outer = layout.outerRadius - inset - corner
        let inner = layout.innerRadius + inset + corner
        let path = NSBezierPath()
        if layout.zoneCount == 1 {
            path.windingRule = .evenOdd
            for radius in [outer, inner] {
                path.appendOval(in: NSRect(x: center.x - radius, y: center.y - radius, width: 2 * radius, height: 2 * radius))
            }
        } else {
            let start = layout.middleAngle(of: index) - layout.sweep / 2
            let end = start + layout.sweep
            // A gap of constant width along the dividers.
            let outerGap = asin((inset + corner) / outer)
            let innerGap = asin((inset + corner) / inner)
            path.appendArc(
                withCenter: center, radius: outer,
                startAngle: Self.degrees(start + outerGap), endAngle: Self.degrees(end - outerGap), clockwise: true
            )
            path.appendArc(
                withCenter: center, radius: inner,
                startAngle: Self.degrees(end - innerGap), endAngle: Self.degrees(start + innerGap), clockwise: false
            )
            path.close()
        }
        path.lineJoinStyle = .round
        path.lineWidth = 2 * corner
        context.saveGState()
        context.setAlpha(0.85)
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        NSColor.controlAccentColor.set()
        path.fill()
        path.stroke()
        context.endTransparencyLayer()
        context.restoreGState()
    }

    /// Clockwise-from-top radians to AppKit's counterclockwise-from-right degrees.
    private static func degrees(_ angle: Double) -> CGFloat {
        90 - angle * 180 / .pi
    }

    private func draw(_ zone: Zone, at middle: NSPoint, isHighlighted: Bool) {
        let label = NSAttributedString(string: PickerText.shortName(for: zone.target), attributes: [
            .font: Self.labelFont,
            .foregroundColor: isHighlighted ? NSColor.white : NSColor.labelColor,
            .paragraphStyle: Self.labelStyle,
        ])
        let labelHeight = ceil(label.size().height)
        let spacing: CGFloat = 2
        let top = middle.y + (Self.iconSize + spacing + labelHeight) / 2
        let icon = NSRect(
            x: round(middle.x - Self.iconSize / 2), y: round(top - Self.iconSize), width: Self.iconSize, height: Self.iconSize
        )
        TargetArtwork.draw(
            zone.icon, avatar: zone.avatar, of: zone.target, in: icon, badgeRadius: 7.5,
            rtl: userInterfaceLayoutDirection == .rightToLeft
        )
        let width = DonutLayout.thickness - 8
        label.draw(in: NSRect(x: middle.x - width / 2, y: icon.minY - spacing - labelHeight, width: width, height: labelHeight))
    }

    private func drawEmptyMessage() {
        let text = NSAttributedString(string: "No browsers", attributes: [
            .font: Self.labelFont, .foregroundColor: NSColor.secondaryLabelColor,
        ])
        let size = text.size()
        text.draw(at: NSPoint(x: center.x - size.width / 2, y: center.y + layout.middleRadius - size.height / 2))
    }

    // MARK: - Pointer

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(
            rect: .zero,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self
        ))
    }

    override func mouseMoved(with event: NSEvent) { onPointerMoved?() }
    override func mouseEntered(with event: NSEvent) { onPointerMoved?() }
    override func mouseExited(with event: NSEvent) { onPointerMoved?() }
    override func mouseDragged(with event: NSEvent) { onPointerMoved?() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    // Taken here so that `mouseUp` arrives too.
    override func mouseDown(with event: NSEvent) {}

    override func mouseUp(with event: NSEvent) {
        let location = convert(event.locationInWindow, from: nil)
        onClick?(location.x - center.x, location.y - center.y)
    }

    // MARK: - Accessibility

    override func isAccessibilityElement() -> Bool { false }
    override func accessibilityRole() -> NSAccessibility.Role? { .group }
    override func accessibilityLabel() -> String? { "Browsers" }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        positionElements()
    }

    private func positionElements() {
        let side = DonutLayout.thickness
        for (index, element) in elements.enumerated() {
            let middle = contentCenter(of: index)
            element.frame = NSRect(x: middle.x - side / 2, y: middle.y - side / 2, width: side, height: side)
        }
    }

    func announceHighlight() {
        guard let highlighted, elements.indices.contains(highlighted) else { return }
        NSAccessibility.post(element: elements[highlighted], notification: .focusedUIElementChanged)
    }

    /// One zone as a button for assistive apps, which open it by pressing instead of pointing.
    /// Draws nothing and leaves the pointer to the ring.
    private final class ZoneElementView: NSView {
        private let index: Int
        private weak var ring: DonutRingView?

        init(index: Int, ring: DonutRingView) {
            self.index = index
            self.ring = ring
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) is not supported")
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func isAccessibilityElement() -> Bool { true }
        override func accessibilityRole() -> NSAccessibility.Role? { .button }

        override func accessibilityLabel() -> String? {
            guard let ring, ring.zones.indices.contains(index) else { return nil }
            return PickerText.rowAccessibilityLabel(for: ring.zones[index].target, hotkey: ring.zones[index].hotkey)
        }

        override func isAccessibilitySelected() -> Bool { ring?.highlighted == index }

        override func accessibilityPerformPress() -> Bool { activate(always: false) }

        override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
            guard let name = ring?.alwaysOpenActionName else { return nil }
            return [NSAccessibilityCustomAction(name: name) { [weak self] in self?.activate(always: true) ?? false }]
        }

        private func activate(always: Bool) -> Bool {
            guard let onActivate = ring?.onActivate else { return false }
            onActivate(index, always)
            return true
        }
    }
}
