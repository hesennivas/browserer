import AppKit

/// The menu bar icon: a stem that forks into two arrows, as a template image.
///
/// The image is rasterized once into 1x and 2x grayscale bitmaps instead of using an SF Symbol or
/// a drawing handler, which AppKit renders through several color conversions whose lookup tables
/// (a few hundred kilobytes each) stay allocated for the life of the process.
@MainActor
enum StatusItemIcon {
    static let pointSize = NSSize(width: 18, height: 18)

    static func make() -> NSImage {
        let image = NSImage(size: pointSize)
        for scale in [1, 2] {
            if let rep = rasterize(scale: CGFloat(scale)) {
                image.addRepresentation(rep)
            }
        }
        image.isTemplate = true
        image.accessibilityDescription = "Browserer"
        return image
    }

    private static func rasterize(scale: CGFloat) -> NSBitmapImageRep? {
        let width = Int(pointSize.width * scale)
        let height = Int(pointSize.height * scale)
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.scaleBy(x: scale, y: scale)
        context.setLineWidth(1.6)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.setStrokeColor(gray: 0, alpha: 1)
        context.addPath(makePath())
        context.strokePath()
        guard let cgImage = context.makeImage() else { return nil }
        let rep = NSBitmapImageRep(cgImage: cgImage)
        rep.size = pointSize
        return rep
    }

    private static func makePath() -> CGPath {
        let path = CGMutablePath()
        let fork = CGPoint(x: 9, y: 8.5)
        let leftTip = CGPoint(x: 3.8, y: 15)
        let rightTip = CGPoint(x: 14.2, y: 15)

        path.move(to: CGPoint(x: 9, y: 2.5))
        path.addLine(to: fork)
        path.move(to: fork)
        path.addLine(to: leftTip)
        path.move(to: fork)
        path.addLine(to: rightTip)
        addArrowHead(to: path, tip: leftTip, from: fork)
        addArrowHead(to: path, tip: rightTip, from: fork)
        return path
    }

    private static func addArrowHead(to path: CGMutablePath, tip: CGPoint, from origin: CGPoint) {
        let dx = tip.x - origin.x
        let dy = tip.y - origin.y
        let length = (dx * dx + dy * dy).squareRoot()
        guard length > 0 else { return }
        let ux = dx / length
        let uy = dy / length
        let back: CGFloat = 3.6
        let spread: CGFloat = 2.9
        let base = CGPoint(x: tip.x - ux * back, y: tip.y - uy * back)
        path.move(to: CGPoint(x: base.x - uy * spread, y: base.y + ux * spread))
        path.addLine(to: tip)
        path.addLine(to: CGPoint(x: base.x + uy * spread, y: base.y - ux * spread))
    }
}
