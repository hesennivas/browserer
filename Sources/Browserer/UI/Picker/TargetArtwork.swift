import AppKit
import BrowsererCore

/// Draws a target's app icon with its profile badge, the same in every picker style.
@MainActor
enum TargetArtwork {
    private static let palette: [NSColor] = [
        .systemBlue, .systemPurple, .systemPink, .systemOrange, .systemTeal, .systemGreen, .systemIndigo, .systemBrown,
    ]

    private static let fallbackIcon: NSImage = {
        let symbol = NSImage(systemSymbolName: "globe", accessibilityDescription: nil) ?? NSImage()
        symbol.size = NSSize(width: 22, height: 22)
        return symbol
    }()

    static func draw(_ icon: NSImage?, avatar: NSImage?, of target: BrowserTarget, in rect: NSRect, badgeRadius: CGFloat, rtl: Bool) {
        (icon ?? fallbackIcon).draw(in: rect)
        guard let profile = target.profile else { return }
        let centerX = rtl ? rect.minX + 2 : rect.maxX - 2
        drawAvatar(profile, image: avatar, in: NSRect(
            x: centerX - badgeRadius, y: rect.minY + 2 - badgeRadius, width: 2 * badgeRadius, height: 2 * badgeRadius
        ))
    }

    private static func drawAvatar(_ profile: BrowserProfile, image: NSImage?, in rect: NSRect) {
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
            let index = ProfileBadge.colorIndex(for: profile.id, count: palette.count)
            palette[index].setFill()
            circle.fill()
            let initial = NSAttributedString(string: ProfileBadge.initial(for: profile.name), attributes: [
                .font: NSFont.systemFont(ofSize: rect.height * 0.62, weight: .bold), .foregroundColor: NSColor.white,
            ])
            let size = initial.size()
            initial.draw(at: NSPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2 + 0.5))
        }
        NSColor.windowBackgroundColor.setStroke()
        // Clipping leaves the inner half of the stroke as the 1.25 pt ring.
        circle.lineWidth = 2.5
        circle.stroke()
    }
}
