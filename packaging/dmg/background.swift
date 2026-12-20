// Render the Finder background at both display scales without a window server.
import AppKit

// Include enough background for Finder windows with the path and status bars hidden.
let width = 810, height = 422
let cellWidth: CGFloat = 90, cellHeight: CGFloat = 72
// One outward tab per piece. Neighbors share a seam, so a tab is also a recess.
// Keep the arrangement fixed across releases and both TIFF representations.
let tabs = [
    "RDLDLRRDL",
    "UDUDUUULU",
    "RDUDUUUDD",
    "ULDDLUDDD",
    "RULLRULLL",
    "URULULURU",
].map(Array.init)

func draw(_ context: CGContext) {
    context.setFillColor(gray: 0, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    context.setLineWidth(1)
    context.setLineCap(.round)

    // Draw each internal edge once, in local coordinates along the seam.
    func seam(_ x: Int, _ y: Int, vertical: Bool, positive: Bool, negative: Bool) {
        precondition(!positive || !negative)
        context.saveGState()
        defer { context.restoreGState() }
        context.translateBy(x: CGFloat(x) * cellWidth, y: CGFloat(y) * cellHeight)
        if vertical { context.rotate(by: .pi / 2) }
        let length = vertical ? cellHeight : cellWidth
        let folder = !vertical && y == 2 && (x == 2 || x == 6)
        // The native Applications icon supplies this edge, including the tab.
        if folder && x == 6 { return }
        context.setStrokeColor(gray: folder ? 0.34 : 0.2, alpha: 1)
        context.move(to: .zero)
        if folder {
            context.addLine(to: CGPoint(x: 0, y: -2))
            context.addQuadCurve(to: CGPoint(x: 5, y: -7), control: CGPoint(x: 0, y: -7))
            context.addLine(to: CGPoint(x: 24, y: -7))
            context.addCurve(to: CGPoint(x: 34, y: 0), control1: CGPoint(x: 29, y: -7), control2: CGPoint(x: 29, y: 0))
        } else if positive || negative {
            let a = length / 2 - 18
            let h: CGFloat = positive ? 7 : -7
            context.addLine(to: CGPoint(x: a, y: 0))
            context.addCurve(to: CGPoint(x: a + 10, y: h), control1: CGPoint(x: a + 5, y: 0), control2: CGPoint(x: a + 5, y: h))
            context.addLine(to: CGPoint(x: a + 26, y: h))
            context.addCurve(to: CGPoint(x: a + 36, y: 0), control1: CGPoint(x: a + 31, y: h), control2: CGPoint(x: a + 31, y: 0))
        }
        context.addLine(to: CGPoint(x: length, y: 0))
        context.strokePath()
    }

    for (y, row) in tabs.enumerated() {
        for (x, tab) in row.enumerated() {
            if x > 0 { seam(x, y, vertical: true, positive: tab == "L", negative: row[x - 1] == "R") }
            if y > 0 { seam(x, y, vertical: false, positive: tabs[y - 1][x] == "D", negative: tab == "U") }
        }
    }

    // Finder draws black filenames on image backgrounds.
    for x in [2, 6] {
        let label = CGRect(x: CGFloat(x) * cellWidth + 2, y: cellHeight * 2.5 + 54, width: cellWidth - 4, height: 20)
        context.setFillColor(gray: 0.58, alpha: 1)
        context.addPath(CGPath(roundedRect: label, cornerWidth: 6, cornerHeight: 6, transform: nil))
        context.fillPath()
    }

    context.translateBy(x: CGFloat(width) / 2, y: cellHeight * 2.5)
    context.setLineWidth(2)
    context.setLineJoin(.round)
    context.move(to: CGPoint(x: -32, y: 0))
    context.addLine(to: CGPoint(x: 32, y: 0))
    context.move(to: CGPoint(x: 23, y: -9))
    context.addLine(to: CGPoint(x: 32, y: 0))
    context.addLine(to: CGPoint(x: 23, y: 9))
    context.replacePathWithStrokedPath()
    context.clip()
    let gradient = CGGradient(colorSpace: CGColorSpaceCreateDeviceGray(), colorComponents: [0.2, 1, 0.88, 1], locations: nil, count: 2)!
    context.drawLinearGradient(gradient, start: CGPoint(x: -33, y: 0), end: CGPoint(x: 33, y: 0), options: [])
}

let representations: [NSBitmapImageRep] = [1, 2].map { scale in
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width * scale, pixelsHigh: height * scale,
                                  bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                  colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    let context = NSGraphicsContext(bitmapImageRep: bitmap)!.cgContext
    context.translateBy(x: 0, y: CGFloat(height * scale))
    context.scaleBy(x: CGFloat(scale), y: -CGFloat(scale))
    draw(context)
    bitmap.size = NSSize(width: width, height: height)
    return bitmap
}
let data = NSBitmapImageRep.tiffRepresentationOfImageReps(in: representations, using: .lzw, factor: 1)!
try data.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
