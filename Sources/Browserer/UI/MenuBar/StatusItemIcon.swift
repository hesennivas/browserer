import AppKit

/// The menu bar icon: the Fira Code SemiBold lowercase b, as a template image.
///
/// The image is rasterized once into 1x and 2x grayscale bitmaps instead of using an SF Symbol or
/// a drawing handler, which AppKit renders through several color conversions whose lookup tables
/// (a few hundred kilobytes each) stay allocated for the life of the process.
///
/// The badged variant adds a dot at the top right, clear of the glyph, while an update waits.
@MainActor
enum StatusItemIcon {
    static let pointSize = NSSize(width: 18, height: 18)

    static func make(badged: Bool = false) -> NSImage {
        let image = NSImage(size: pointSize)
        for scale in [1, 2] {
            if let rep = rasterize(scale: CGFloat(scale), badged: badged) {
                image.addRepresentation(rep)
            }
        }
        image.isTemplate = true
        image.accessibilityDescription = badged ? "browserer, update available" : "browserer"
        return image
    }

    private static func rasterize(scale: CGFloat, badged: Bool) -> NSBitmapImageRep? {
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
        context.setFillColor(gray: 0, alpha: 1)
        context.addPath(makePath())
        if badged {
            // Above the bowl and right of the stem, so it never touches the glyph.
            context.addEllipse(in: CGRect(x: 13.0, y: 12.5, width: 4.5, height: 4.5))
        }
        context.fillPath()
        guard let cgImage = context.makeImage() else { return nil }
        let rep = NSBitmapImageRep(cgImage: cgImage)
        rep.size = pointSize
        return rep
    }

    private static func makePath() -> CGPath {
        let path = CGMutablePath()
        // The 14 pt glyph outline is centered in the 18 pt template. No font lookup at runtime.
        path.move(to: CGPoint(x: 7.13, y: 10.82))
        path.addQuadCurve(to: CGPoint(x: 8.27, y: 11.81), control: CGPoint(x: 7.61, y: 11.45))
        path.addQuadCurve(to: CGPoint(x: 9.70, y: 12.17), control: CGPoint(x: 8.93, y: 12.17))
        path.addQuadCurve(to: CGPoint(x: 12.42, y: 10.80), control: CGPoint(x: 11.58, y: 12.17))
        path.addQuadCurve(to: CGPoint(x: 13.27, y: 7.11), control: CGPoint(x: 13.27, y: 9.42))
        path.addQuadCurve(to: CGPoint(x: 12.83, y: 4.47), control: CGPoint(x: 13.27, y: 5.63))
        path.addQuadCurve(to: CGPoint(x: 11.54, y: 2.66), control: CGPoint(x: 12.40, y: 3.32))
        path.addQuadCurve(to: CGPoint(x: 9.43, y: 2.00), control: CGPoint(x: 10.68, y: 2.00))
        path.addQuadCurve(to: CGPoint(x: 6.97, y: 3.19), control: CGPoint(x: 7.86, y: 2.00))
        path.addLine(to: CGPoint(x: 6.86, y: 2.27))
        path.addLine(to: CGPoint(x: 4.73, y: 2.27))
        path.addLine(to: CGPoint(x: 4.73, y: 15.75))
        path.addLine(to: CGPoint(x: 7.13, y: 16.00))
        path.closeSubpath()

        path.move(to: CGPoint(x: 8.81, y: 3.79))
        path.addQuadCurve(to: CGPoint(x: 10.25, y: 4.57), control: CGPoint(x: 9.73, y: 3.79))
        path.addQuadCurve(to: CGPoint(x: 10.77, y: 7.08), control: CGPoint(x: 10.77, y: 5.35))
        path.addQuadCurve(to: CGPoint(x: 10.30, y: 9.64), control: CGPoint(x: 10.77, y: 8.91))
        path.addQuadCurve(to: CGPoint(x: 9.00, y: 10.37), control: CGPoint(x: 9.82, y: 10.37))
        path.addQuadCurve(to: CGPoint(x: 7.94, y: 10.01), control: CGPoint(x: 8.40, y: 10.37))
        path.addQuadCurve(to: CGPoint(x: 7.13, y: 9.11), control: CGPoint(x: 7.48, y: 9.65))
        path.addLine(to: CGPoint(x: 7.13, y: 4.80))
        path.addQuadCurve(to: CGPoint(x: 7.86, y: 4.05), control: CGPoint(x: 7.44, y: 4.32))
        path.addQuadCurve(to: CGPoint(x: 8.81, y: 3.79), control: CGPoint(x: 8.28, y: 3.79))
        path.closeSubpath()

        return path
    }
}
