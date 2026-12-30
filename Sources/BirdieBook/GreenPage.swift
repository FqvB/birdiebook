import AppKit

enum GreenPage {
    private static let margin: CGFloat = 18
    private static let drawingArea = CGRect(x: 8, y: 44, width: BookPage.size.width - 16, height: 408)
    private static let pointsPerMetre = BookPage.largestPointsPerMetre

    /// Slope classes, each lighter than the next so that they also read in black and white.
    private static let slopeClasses: [(upperPercent: Double, name: String, colour: NSColor)] = [
        (1, "0–1", NSColor(red: 1.00, green: 1.00, blue: 0.90, alpha: 1)),
        (2, "1–2", NSColor(red: 1.00, green: 0.93, blue: 0.63, alpha: 1)),
        (3, "2–3", NSColor(red: 1.00, green: 0.80, blue: 0.40, alpha: 1)),
        (4, "3–4", NSColor(red: 0.99, green: 0.62, blue: 0.27, alpha: 1)),
        (6, "4–6", NSColor(red: 0.94, green: 0.40, blue: 0.22, alpha: 1)),
        (.infinity, "6+", NSColor(red: 0.76, green: 0.20, blue: 0.20, alpha: 1)),
    ]

    static func satelliteArea(of hole: GolfHole) -> SatelliteArea? {
        guard let surface = GreenSurface(hole: hole, terrain: nil) else { return nil }
        return SatelliteArea(corners: drawingArea.corners.map {
            surface.geographicPoint(at: CGPoint(x: surface.bounds.midX + ($0.x - drawingArea.midX) / pointsPerMetre,
                                                y: surface.bounds.midY + ($0.y - drawingArea.midY) / pointsPerMetre))
        })
    }

    static func draw(_ hole: GolfHole, terrain: Terrain?, printsCompass: Bool, satelliteImage: SatelliteImage?, in context: CGContext) {
        let top = BookPage.size.height - margin
        PageDrawing.drawText("\(hole.number)", at: CGPoint(x: margin, y: top - 20), font: PageDrawing.font(24, bold: true), in: context)
        guard let surface = GreenSurface(hole: hole, terrain: terrain) else {
            PageDrawing.drawText("No green drawn", at: CGPoint(x: drawingArea.midX, y: drawingArea.midY),
                                 font: PageDrawing.font(12), colour: .gray, alignment: .centre, in: context)
            return
        }
        let bounds = surface.bounds
        PageDrawing.drawText(String(format: "Depth %.0f m   Width %.0f m", bounds.height, bounds.width),
                             at: CGPoint(x: BookPage.size.width - margin, y: top - 18), font: PageDrawing.font(11, bold: true),
                             alignment: .right, in: context)

        func pagePosition(_ metres: CGPoint) -> CGPoint {
            CGPoint(x: drawingArea.midX + (metres.x - bounds.midX) * pointsPerMetre,
                    y: drawingArea.midY + (metres.y - bounds.midY) * pointsPerMetre)
        }
        context.saveGState()
        context.clip(to: drawingArea)
        PageDrawing.drawGround(of: hole, in: drawingArea, pointsPerMetre: pointsPerMetre, satelliteImage: satelliteImage,
                               context: context) { pagePosition(surface.position(of: $0)) }
        drawSlopes(surface, pagePosition, in: context)
        drawFiveMetreGrid(surface, pagePosition, in: context)
        drawContours(surface, pagePosition, in: context)
        context.addPath(PageDrawing.path(through: surface.outline.points.map(pagePosition), isClosed: true))
        context.setStrokeColor(NSColor.black.cgColor)
        context.setLineWidth(1.2)
        context.strokePath()
        for arrow in surface.downhillArrows().arrows {
            drawArrow(from: pagePosition(arrow.start), to: pagePosition(arrow.end), in: context)
        }
        if let points = surface.highestAndLowest() {
            drawMarker("H", at: pagePosition(points.highest.position), in: context)
            drawMarker("L", at: pagePosition(points.lowest.position), in: context)
        }
        let numberPlaces = drawGridNumbers(surface, pagePosition, in: context)
        if printsCompass {
            PageDrawing.drawCompass(north: surface.north, in: drawingArea, awayFrom: surface.outline.points.map(pagePosition) + numberPlaces,
                                    ink: satelliteImage == nil ? .black : .white, context: context)
        }
        context.restoreGState()

        drawLegend(in: context)
        let isMissingTerrain = !surface.isShown.contains(true)
        // The scale is never reduced, so a green that does not fit is cut off at the edge of the drawing.
        let isCutOff = bounds.width * pointsPerMetre > drawingArea.width || bounds.height * pointsPerMetre > drawingArea.height
        let warning = isMissingTerrain ? "No terrain data" : (surface.highestAndLowest() == nil ? "Part of the green has no terrain data" : nil)
        let warnings = [warning, isCutOff ? "Green is larger than the page at 1:480" : nil].compactMap { $0 }
        PageDrawing.drawText(warnings.joined(separator: "   "), at: CGPoint(x: drawingArea.midX, y: drawingArea.maxY + 4),
                             font: PageDrawing.font(8), colour: .red, alignment: .centre, in: context)
    }

    private static func drawSlopes(_ surface: GreenSurface, _ pagePosition: (CGPoint) -> CGPoint, in context: CGContext) {
        var squares: [[CGRect]] = Array(repeating: [], count: slopeClasses.count)
        let size = GreenSurface.nodeSpacing * pointsPerMetre
        for row in 0..<surface.rowCount {
            for column in 0..<surface.columnCount where surface.isShown(column, row) {
                guard let slope = surface.slopePercent(column, row),
                      let classIndex = slopeClasses.firstIndex(where: { slope < $0.upperPercent }) else { continue }
                let middle = pagePosition(surface.position(column, row))
                squares[classIndex].append(CGRect(x: middle.x - size / 2, y: middle.y - size / 2, width: size, height: size))
            }
        }
        context.setShouldAntialias(false) // Otherwise hairlines show between the squares.
        for (slopeClass, classSquares) in zip(slopeClasses, squares) {
            context.setFillColor(slopeClass.colour.cgColor)
            context.fill(classSquares)
        }
        context.setShouldAntialias(true)
    }

    /// Lines every 5 m, counted from the front of the green and from its middle line, which are both drawn heavier.
    private static func drawFiveMetreGrid(_ surface: GreenSurface, _ pagePosition: (CGPoint) -> CGPoint, in context: CGContext) {
        let area = surface.bounds.insetBy(dx: -5, dy: -5)
        for (step, x) in gridColumns(of: surface) {
            PageDrawing.drawLine(from: pagePosition(CGPoint(x: x, y: area.minY)), to: pagePosition(CGPoint(x: x, y: area.maxY)),
                                 width: step == 0 ? 1 : 0.5, colour: gridColour, in: context)
        }
        for (step, y) in gridRows(of: surface) {
            PageDrawing.drawLine(from: pagePosition(CGPoint(x: area.minX, y: y)), to: pagePosition(CGPoint(x: area.maxX, y: y)),
                                 width: step == 0 ? 1 : 0.5, colour: gridColour, in: context)
        }
    }

    private static let gridColour = NSColor(red: 0.10, green: 0.15, blue: 0.45, alpha: 1)

    /// Lines across the green that reach it, with their number of 5 m steps from the front.
    private static func gridRows(of surface: GreenSurface) -> [(step: Int, y: Double)] {
        (0...40).map { ($0, surface.bounds.minY + 5 * Double($0)) }.filter { $0.1 <= surface.bounds.maxY + 5 }
    }

    /// Lines along the green, with their number of 5 m steps to the right of the middle.
    private static func gridColumns(of surface: GreenSurface) -> [(step: Int, x: Double)] {
        (-20...20).map { ($0, surface.bounds.midX + 5 * Double($0)) }.filter { abs($0.1 - surface.bounds.midX) <= surface.bounds.width / 2 + 5 }
    }

    /// Metres from the front on the left, and metres to either side of the middle below. Returns where the numbers are.
    private static func drawGridNumbers(_ surface: GreenSurface, _ pagePosition: (CGPoint) -> CGPoint, in context: CGContext) -> [CGPoint] {
        let area = surface.bounds.insetBy(dx: -5, dy: -5)
        let corner = pagePosition(area.origin)
        // On a green that nearly fills the page, the numbers move in from the edge.
        let left = max(corner.x - 9, drawingArea.minX + 9), bottom = max(corner.y - 7, drawingArea.minY + 7)
        let rowNumbers = gridRows(of: surface).map { (text: "\(5 * $0.step)", place: CGPoint(x: left, y: pagePosition(CGPoint(x: 0, y: $0.y)).y)) }
        let columnNumbers = gridColumns(of: surface).map { column in
            let side = column.step == 0 ? "" : (column.step < 0 ? "L" : "R")
            return (text: "\(side)\(5 * abs(column.step))", place: CGPoint(x: pagePosition(CGPoint(x: column.x, y: 0)).x, y: bottom))
        }
        for number in rowNumbers + columnNumbers {
            PageDrawing.drawLabel(number.text, centredAt: number.place, fontSize: 7, colour: gridColour, in: context)
        }
        return (rowNumbers + columnNumbers).map(\.place)
    }

    private static func drawContours(_ surface: GreenSurface, _ pagePosition: (CGPoint) -> CGPoint, in context: CGContext) {
        let segments = surface.contourSegments()
        context.setStrokeColor(NSColor(red: 0.35, green: 0.22, blue: 0.10, alpha: 1).cgColor)
        for isHalfMetre in [false, true] {
            context.setLineWidth(isHalfMetre ? 0.9 : 0.4)
            context.strokeLineSegments(between: segments.filter { ($0.level % 5 == 0) == isHalfMetre }
                .flatMap { [pagePosition($0.start), pagePosition($0.end)] })
        }
    }

    private static func drawArrow(from start: CGPoint, to end: CGPoint, in context: CGContext) {
        let angle = atan2(end.y - start.y, end.x - start.x)
        func headCorner(_ turn: CGFloat) -> CGPoint {
            CGPoint(x: end.x - 2.6 * cos(angle + turn), y: end.y - 2.6 * sin(angle + turn))
        }
        PageDrawing.drawLine(from: start, to: end, width: 0.6, in: context)
        context.addPath(PageDrawing.path(through: [end, headCorner(0.45), headCorner(-0.45)], isClosed: true))
        context.setFillColor(NSColor.black.cgColor)
        context.fillPath()
    }

    private static func drawMarker(_ letter: String, at position: CGPoint, in context: CGContext) {
        let circle = CGRect(x: position.x - 5, y: position.y - 5, width: 10, height: 10)
        context.setFillColor(NSColor.white.cgColor)
        context.fillEllipse(in: circle)
        context.setStrokeColor(NSColor.black.cgColor)
        context.setLineWidth(0.6)
        context.strokeEllipse(in: circle)
        PageDrawing.drawText(letter, at: CGPoint(x: position.x, y: position.y - 2.6), font: PageDrawing.font(7, bold: true),
                             alignment: .centre, in: context)
    }

    private static func drawLegend(in context: CGContext) {
        PageDrawing.drawText("Slope %", at: CGPoint(x: margin, y: 29), font: PageDrawing.font(7, bold: true), in: context)
        for (index, slopeClass) in slopeClasses.enumerated() {
            let left = margin + 38 + CGFloat(index) * 38
            let swatch = CGRect(x: left, y: 27, width: 10, height: 9)
            context.setFillColor(slopeClass.colour.cgColor)
            context.fill(swatch)
            context.setStrokeColor(NSColor.gray.cgColor)
            context.setLineWidth(0.3)
            context.stroke(swatch)
            PageDrawing.drawText(slopeClass.name, at: CGPoint(x: left + 13, y: 29), font: PageDrawing.font(7), in: context)
        }
        PageDrawing.drawText("Scale 1:480   Grid 5 m   Contours 10 cm, heavier every 50 cm   Arrows downhill", at: CGPoint(x: margin, y: 16),
                             font: PageDrawing.font(6), colour: .darkGray, in: context)
    }
}
