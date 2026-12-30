import AppKit
import CoreText

/// Text and line helpers. Pages use native PDF coordinates: points, with y pointing up.
enum PageDrawing {
    enum Alignment { case left, centre, right }

    static func font(_ size: CGFloat, bold: Bool = false) -> NSFont {
        .monospacedDigitSystemFont(ofSize: size, weight: bold ? .bold : .regular)
    }

    static func drawText(_ text: String, at baseline: CGPoint, font: NSFont, colour: NSColor = .black,
                         alignment: Alignment = .left, maximumWidth: CGFloat = .infinity, in context: CGContext) {
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: colour]
        var line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
        if CTLineGetTypographicBounds(line, nil, nil, nil) > maximumWidth {
            let ellipsis = CTLineCreateWithAttributedString(NSAttributedString(string: "…", attributes: attributes))
            line = CTLineCreateTruncatedLine(line, maximumWidth, .end, ellipsis) ?? line
        }
        let width = CTLineGetTypographicBounds(line, nil, nil, nil)
        let offset = alignment == .left ? 0 : (alignment == .centre ? width / 2 : width)
        context.textMatrix = .identity
        context.textPosition = CGPoint(x: baseline.x - offset, y: baseline.y)
        CTLineDraw(line, context)
    }

    /// Draws wrapped text from the top of an area, shrinking it if needed, and returns the height used.
    static func drawWrappedText(_ text: String, in area: CGRect, fontSize: CGFloat, context: CGContext) -> CGFloat {
        var size = fontSize
        while true {
            let string = NSAttributedString(string: text, attributes: [.font: font(size), .foregroundColor: NSColor.black])
            let framesetter = CTFramesetterCreateWithAttributedString(string)
            let neededSize = CTFramesetterSuggestFrameSizeWithConstraints(
                framesetter, CFRange(), nil, CGSize(width: area.width, height: .greatestFiniteMagnitude), nil)
            if neededSize.height <= area.height || size <= 4 {
                context.textMatrix = .identity
                CTFrameDraw(CTFramesetterCreateFrame(framesetter, CFRange(), CGPath(rect: area, transform: nil), nil), context)
                return min(neededSize.height, area.height)
            }
            size -= 0.5
        }
    }

    static func drawLine(from start: CGPoint, to end: CGPoint, width: CGFloat = 0.5, colour: NSColor = .black,
                         in context: CGContext) {
        context.setStrokeColor(colour.cgColor)
        context.setLineWidth(width)
        context.strokeLineSegments(between: [start, end])
    }

    /// Draws the compass in the corner of an area that is farthest from the points to keep clear.
    static func drawCompass(north: CGPoint, in area: CGRect, awayFrom points: [CGPoint], ink: NSColor, context: CGContext) {
        CompassRose.draw(at: compassCentre(in: area, awayFrom: points), north: north, ink: ink, in: context)
    }

    /// `coveredPart` tells how much of a place, from 0 to 1, should rather stay visible.
    static func compassCentre(in area: CGRect, awayFrom points: [CGPoint], coveredPart: (CGRect) -> CGFloat = { _ in 0 }) -> CGPoint {
        let places = area.insetBy(dx: CompassRose.radius + 2, dy: CompassRose.radius + 2)
        let corners = [CGPoint(x: places.maxX, y: places.maxY), CGPoint(x: places.minX, y: places.maxY),
                       CGPoint(x: places.maxX, y: places.minY), CGPoint(x: places.minX, y: places.minY)]
        func clearance(_ corner: CGPoint) -> Double {
            (points.map { distanceBetween(corner, $0) }.min() ?? 0) - 200 * coveredPart(CompassRose.frame(at: corner))
        }
        return corners.max { clearance($0) < clearance($1) } ?? corners[0]
    }

    static func labelWidth(of text: String, fontSize: CGFloat) -> CGFloat {
        NSAttributedString(string: text, attributes: [.font: font(fontSize, bold: true)]).size().width + 5
    }

    /// Small text on a white background, readable on top of lines and photos.
    static func drawLabel(_ text: String, centredAt centre: CGPoint, fontSize: CGFloat, colour: NSColor = .black, in context: CGContext) {
        let width = labelWidth(of: text, fontSize: fontSize)
        let background = CGRect(x: centre.x - width / 2, y: centre.y - 5, width: width, height: 10)
        context.addPath(CGPath(roundedRect: background, cornerWidth: 3, cornerHeight: 3, transform: nil))
        context.setFillColor(NSColor.white.cgColor)
        context.fillPath()
        drawText(text, at: CGPoint(x: centre.x, y: centre.y - fontSize * 0.36), font: font(fontSize, bold: true), colour: colour,
                 alignment: .centre, in: context)
    }

    private static let groundColours: [(kind: CourseShapeKind, colour: NSColor)] = [
        (.woods, treeColour),
        (.fairway, NSColor(red: 0.87, green: 0.95, blue: 0.77, alpha: 1)),
        (.water, NSColor(red: 0.62, green: 0.80, blue: 0.93, alpha: 1)),
        (.tee, NSColor(red: 0.80, green: 0.91, blue: 0.68, alpha: 1)),
        (.green, NSColor(red: 0.45, green: 0.77, blue: 0.42, alpha: 1)),
        (.bunker, NSColor(red: 0.98, green: 0.91, blue: 0.67, alpha: 1)),
    ]
    private static let treeColour = NSColor(red: 0.36, green: 0.55, blue: 0.32, alpha: 1)
    private static let roughColour = NSColor(red: 0.66, green: 0.78, blue: 0.55, alpha: 1)

    /// Fills an area with the shapes of a hole. Everything that is not drawn on the map counts as rough.
    /// On a satellite image the shapes become outlines, and woods are left out because the photo shows them.
    static func drawGround(of hole: GolfHole, in area: CGRect, pointsPerMetre: CGFloat, satelliteImage: SatelliteImage?, context: CGContext,
                           pagePosition: (GeographicPoint) -> CGPoint) {
        context.setFillColor(roughColour.cgColor)
        context.fill(area)
        if let satelliteImage {
            satelliteImage.draw(in: context, pagePosition: pagePosition)
            context.setStrokeColor(NSColor.white.cgColor)
            context.setLineWidth(0.7)
            for shape in hole.shapes where shape.kind == .tree || (groundColours.contains { $0.kind == shape.kind } && shape.kind != .woods) {
                context.addPath(outline(of: shape, pointsPerMetre: pointsPerMetre, pagePosition: pagePosition))
                context.strokePath()
            }
            return
        }
        context.setStrokeColor(NSColor.darkGray.cgColor)
        context.setLineWidth(0.4)
        for (kind, colour) in groundColours {
            context.setFillColor(colour.cgColor)
            for shape in hole.shapes where shape.kind == kind {
                context.addPath(path(through: shape.points.map(pagePosition), isClosed: true))
                context.drawPath(using: .fillStroke)
            }
        }
        // Trees come last because their crowns hang over everything else.
        context.setFillColor(treeColour.cgColor)
        for shape in hole.shapes where shape.kind == .tree {
            context.addPath(outline(of: shape, pointsPerMetre: pointsPerMetre, pagePosition: pagePosition))
            context.drawPath(using: .fillStroke)
        }
    }

    /// The edge of a polygon, or the crown of a tree.
    static func outline(of shape: CourseShape, pointsPerMetre: CGFloat, pagePosition: (GeographicPoint) -> CGPoint) -> CGPath {
        guard shape.kind == .tree else { return path(through: shape.points.map(pagePosition), isClosed: true) }
        let middle = pagePosition(shape.points[0]), radius = shape.treeCrownRadius * pointsPerMetre
        return CGPath(ellipseIn: CGRect(x: middle.x - radius, y: middle.y - radius, width: 2 * radius, height: 2 * radius), transform: nil)
    }

    static func path(through points: [CGPoint], isClosed: Bool) -> CGPath {
        let path = CGMutablePath()
        path.addLines(between: points)
        if isClosed { path.closeSubpath() }
        return path
    }
}

/// Turns the ground so that a chosen direction points up the page.
struct PageOrientation {
    let up: CGPoint

    /// Falls back to north when the two points coincide.
    init(from start: CGPoint, towards end: CGPoint) {
        let distance = distanceBetween(start, end)
        up = distance > 0.01 ? CGPoint(x: (end.x - start.x) / distance, y: (end.y - start.y) / distance) : CGPoint(x: 0, y: 1)
    }

    func rotated(_ point: CGPoint) -> CGPoint {
        CGPoint(x: point.x * up.y - point.y * up.x, y: point.x * up.x + point.y * up.y)
    }

    func unrotated(_ point: CGPoint) -> CGPoint {
        CGPoint(x: point.x * up.y + point.y * up.x, y: point.y * up.y - point.x * up.x)
    }
}

func boundingBox(of points: [CGPoint]) -> CGRect {
    guard let first = points.first else { return .zero }
    return points.reduce(CGRect(origin: first, size: .zero)) { $0.union(CGRect(origin: $1, size: .zero)) }
}

extension CGRect {
    var corners: [CGPoint] {
        [CGPoint(x: minX, y: minY), CGPoint(x: maxX, y: minY), CGPoint(x: maxX, y: maxY), CGPoint(x: minX, y: maxY)]
    }
}
