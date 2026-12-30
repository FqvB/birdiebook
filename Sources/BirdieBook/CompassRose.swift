import AppKit

/// A compass rose without a background. North has the longest point.
enum CompassRose {
    static let radius: CGFloat = 21

    static func frame(at centre: CGPoint) -> CGRect {
        CGRect(x: centre.x - radius, y: centre.y - radius, width: 2 * radius, height: 2 * radius)
    }

    /// `ink` is used for the rings and letters, which lie directly on the ground.
    static func draw(at centre: CGPoint, north: CGPoint, ink: NSColor, in context: CGContext) {
        /// A place at an angle clockwise from north.
        func place(_ degrees: Double, _ distance: CGFloat) -> CGPoint {
            let forward = distance * cos(degrees * .pi / 180), right = distance * sin(degrees * .pi / 180)
            return CGPoint(x: centre.x + forward * north.x + right * north.y, y: centre.y + forward * north.y - right * north.x)
        }
        /// A star point with a white half and a dark half.
        func drawPoint(_ degrees: Double, length: CGFloat, waist: CGFloat, halfAngle: Double) {
            let tip = place(degrees, length)
            for (side, colour) in [(-halfAngle, NSColor.white), (halfAngle, NSColor.black)] {
                context.addPath(PageDrawing.path(through: [centre, place(degrees + side, waist), tip], isClosed: true))
                context.setFillColor(colour.cgColor)
                context.setStrokeColor(NSColor.black.cgColor)
                context.setLineWidth(0.3)
                context.drawPath(using: .fillStroke)
            }
        }

        context.saveGState()
        context.setLineJoin(.round)
        context.setStrokeColor(ink.cgColor)
        for (ring, width) in [(12.5, 0.5), (8.5, 0.3), (7.7, 0.3)] {
            context.setLineWidth(width)
            context.strokeEllipse(in: CGRect(x: centre.x - ring, y: centre.y - ring, width: 2 * ring, height: 2 * ring))
        }
        for degrees in stride(from: 0.0, to: 360, by: 15) {
            PageDrawing.drawLine(from: place(degrees, 11), to: place(degrees, 12.5), width: 0.3, colour: ink, in: context)
        }
        for degrees in stride(from: 45.0, to: 360, by: 90) { drawPoint(degrees, length: 9.5, waist: 3, halfAngle: 30) }
        for degrees in [90.0, 180, 270] { drawPoint(degrees, length: 12.5, waist: 3.4, halfAngle: 45) }
        drawPoint(0, length: 15, waist: 3.4, halfAngle: 45)
        // The letters stay upright so that they can be read on every page.
        for (letter, degrees, distance, size) in [("N", 0.0, 18.5, 7.0), ("E", 90, 16, 5), ("S", 180, 16, 5), ("W", 270, 16, 5)] {
            let middle = place(degrees, distance)
            let font = NSFont(name: "TimesNewRomanPS-BoldMT", size: size) ?? PageDrawing.font(size, bold: true)
            PageDrawing.drawText(letter, at: CGPoint(x: middle.x, y: middle.y - size * 0.33), font: font, colour: ink,
                                 alignment: .centre, in: context)
        }
        context.restoreGState()
    }
}
