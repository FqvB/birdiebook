import AppKit

/// Everything the hole page prints, in metres. Values are nil when a shape they need is missing.
struct HoleMeasurements {
    struct Hazard {
        let name: String
        let polygon: Polygon
        let carryToFront: Double?
        let carryToFarEdge: Double?
    }

    struct Target {
        let label: String
        let position: CGPoint
        let green: (front: Double, middle: Double, back: Double)?
        let elevationChangeToGreen: Double?
    }

    let projection: LocalMetreProjection
    let myTee: CGPoint?
    let centreline: Polyline?
    let green: Polygon?
    let length: Double?
    let hazards: [Hazard]
    let targets: [Target]
    let hasTerrain: Bool
    let elevationChangeFromTeeToGreen: Double?

    init?(hole: GolfHole, terrain: Terrain?) {
        guard let origin = hole.myTee ?? hole.shapes.first?.points.first else { return nil }
        let projection = LocalMetreProjection(origin: origin)
        let myTee = hole.myTee.map(projection.metres)
        let centreline = hole.firstShape(ofKind: .centreline).map { Polyline(points: $0.points.map(projection.metres)) }
        let green = hole.firstShape(ofKind: .green).map { Polygon(points: $0.points.map(projection.metres)) }

        func hazards(ofKind kind: CourseShapeKind, letter: String) -> [Hazard] {
            hole.shapes.filter { $0.kind == kind }
                .map { shape in
                    let polygon = Polygon(points: shape.points.map(projection.metres))
                    return (polygon, myTee.map(polygon.nearestAndFarthestDistance))
                }
                .sorted { ($0.1?.nearest ?? 0) < ($1.1?.nearest ?? 0) }
                .enumerated()
                .map { index, hazard in
                    Hazard(name: "\(letter)\(index + 1)", polygon: hazard.0,
                           carryToFront: hazard.1?.nearest, carryToFarEdge: hazard.1?.farthest)
                }
        }

        /// Positive when the middle of the green is higher than the point.
        func elevationChangeToGreen(from point: GeographicPoint?) -> Double? {
            guard let terrain, let point, let green, let start = terrain.elevation(at: point),
                  let end = terrain.elevation(at: projection.geographicPoint(fromMetres: green.centroid)) else { return nil }
            return end - start
        }

        self.projection = projection
        self.myTee = myTee
        self.centreline = centreline
        self.green = green
        length = myTee.flatMap { tee in centreline?.length(startingFrom: tee) }
        self.hazards = hazards(ofKind: .bunker, letter: "B") + hazards(ofKind: .water, letter: "W")
        targets = hole.shapes.filter { $0.kind == .target }.map { shape in
            let position = projection.metres(from: shape.points[0])
            return Target(label: shape.label, position: position, green: green?.frontMiddleBackDistances(from: position),
                          elevationChangeToGreen: elevationChangeToGreen(from: shape.points[0]))
        }
        hasTerrain = terrain != nil
        elevationChangeFromTeeToGreen = elevationChangeToGreen(from: hole.myTee)
    }
}

enum HolePage {
    private static let margin: CGFloat = 18
    private static let contentWidth = BookPage.size.width - 2 * margin
    private static let drawingArea = CGRect(x: margin, y: 152, width: 158, height: 296)

    static func draw(_ hole: GolfHole, terrain: Terrain?, in context: CGContext) {
        let measurements = HoleMeasurements(hole: hole, terrain: terrain)
        drawHeader(hole, length: measurements?.length, in: context)
        if let measurements {
            drawHole(hole, measurements, in: context)
            drawTables(measurements, in: context)
        }
        drawNotes(hole.notes, in: context)
    }

    private static func metresText(_ metres: Double?) -> String {
        metres.map { String(Int($0.rounded())) } ?? "–"
    }

    private static func elevationText(_ metres: Double?) -> String {
        metres.map { String(format: "%+.1f m", $0) } ?? "no data"
    }

    private static func drawHeader(_ hole: GolfHole, length: Double?, in context: CGContext) {
        let top = BookPage.size.height - margin
        PageDrawing.drawText("\(hole.number)", at: CGPoint(x: margin, y: top - 24), font: PageDrawing.font(30, bold: true), in: context)
        PageDrawing.drawText("Par \(hole.par)", at: CGPoint(x: BookPage.size.width / 2, y: top - 22),
                             font: PageDrawing.font(14), alignment: .centre, in: context)
        PageDrawing.drawText("\(metresText(length)) m", at: CGPoint(x: BookPage.size.width - margin, y: top - 22),
                             font: PageDrawing.font(14, bold: true), alignment: .right, in: context)
        PageDrawing.drawLine(from: CGPoint(x: margin, y: top - 32), to: CGPoint(x: margin + contentWidth, y: top - 32), in: context)
    }

    // MARK: Hole drawing

    private static let fillColours: [(kind: CourseShapeKind, colour: NSColor)] = [
        (.water, NSColor(red: 0.62, green: 0.80, blue: 0.93, alpha: 1)),
        (.fairway, NSColor(red: 0.84, green: 0.93, blue: 0.78, alpha: 1)),
        (.tee, NSColor(red: 0.70, green: 0.84, blue: 0.62, alpha: 1)),
        (.green, NSColor(red: 0.55, green: 0.78, blue: 0.48, alpha: 1)),
        (.bunker, NSColor(red: 0.96, green: 0.88, blue: 0.62, alpha: 1)),
    ]

    private static func drawHole(_ hole: GolfHole, _ measurements: HoleMeasurements, in context: CGContext) {
        let projection = measurements.projection
        let start = measurements.myTee ?? measurements.centreline?.points.first ?? .zero
        let end = measurements.green?.centroid ?? measurements.centreline?.points.last ?? start
        let orientation = PageOrientation(from: start, towards: end)

        // Water is left out of the fit because a lake can be far larger than the hole. It is clipped instead.
        let fittedPoints = (hole.shapes.filter { $0.kind != .water }.flatMap(\.points).map(projection.metres) + [start])
            .map(orientation.rotated)
        let bounds = boundingBox(of: fittedPoints).insetBy(dx: -5, dy: -5)
        let pointsPerMetre = min(drawingArea.width / bounds.width, drawingArea.height / bounds.height,
                                 BookPage.largestPointsPerMetre)
        func pagePosition(_ metres: CGPoint) -> CGPoint {
            let rotated = orientation.rotated(metres)
            return CGPoint(x: drawingArea.midX + (rotated.x - bounds.midX) * pointsPerMetre,
                           y: drawingArea.midY + (rotated.y - bounds.midY) * pointsPerMetre)
        }

        context.saveGState()
        context.clip(to: drawingArea)
        for (kind, colour) in fillColours {
            for shape in hole.shapes where shape.kind == kind {
                context.addPath(PageDrawing.path(through: shape.points.map { pagePosition(projection.metres(from: $0)) }, isClosed: true))
                context.setFillColor(colour.cgColor)
                context.setStrokeColor(NSColor.darkGray.cgColor)
                context.setLineWidth(0.4)
                context.drawPath(using: .fillStroke)
            }
        }
        if let centreline = measurements.centreline {
            context.addPath(PageDrawing.path(through: centreline.points.map(pagePosition), isClosed: false))
            context.setStrokeColor(NSColor.gray.cgColor)
            context.setLineWidth(0.6)
            context.setLineDash(phase: 0, lengths: [3, 2])
            context.strokePath()
            context.setLineDash(phase: 0, lengths: [])
        }
        if let myTee = measurements.myTee {
            let position = pagePosition(myTee)
            context.setFillColor(NSColor.black.cgColor)
            context.fillEllipse(in: CGRect(x: position.x - 2, y: position.y - 2, width: 4, height: 4))
        }
        for target in measurements.targets {
            let position = pagePosition(target.position)
            context.setStrokeColor(NSColor.red.cgColor)
            context.setLineWidth(0.8)
            context.strokeEllipse(in: CGRect(x: position.x - 3, y: position.y - 3, width: 6, height: 6))
            PageDrawing.drawText(target.label, at: CGPoint(x: position.x + 5, y: position.y - 2.5),
                                 font: PageDrawing.font(7), colour: .red, in: context)
        }
        for hazard in measurements.hazards {
            var position = pagePosition(hazard.polygon.centroid)
            let hazardBounds = boundingBox(of: hazard.polygon.points.map(pagePosition))
            if hazardBounds.width < 16 { position.x = hazardBounds.maxX + 7 } // Beside a small bunker, not on top of it.
            // A lake's centre can lie outside the drawing, so its name is moved to the edge.
            let labelPosition = CGPoint(x: min(max(position.x, drawingArea.minX + 7), drawingArea.maxX - 7),
                                        y: min(max(position.y, drawingArea.minY + 5), drawingArea.maxY - 5))
            PageDrawing.drawText(hazard.name, at: CGPoint(x: labelPosition.x, y: labelPosition.y - 2.5),
                                 font: PageDrawing.font(7, bold: true), alignment: .centre, in: context)
        }
        context.restoreGState()
    }

    // MARK: Tables

    private static func drawTables(_ measurements: HoleMeasurements, in context: CGContext) {
        enum Row {
            case heading(String, columns: [String])
            case values(String, columns: [String])
            case space
        }
        var rows: [Row] = []
        if !measurements.hazards.isEmpty {
            rows.append(.heading("Carry", columns: ["front", "far"]))
            rows += measurements.hazards.map {
                .values($0.name, columns: [metresText($0.carryToFront), metresText($0.carryToFarEdge)])
            }
            rows.append(.space)
        }
        if !measurements.targets.isEmpty {
            rows.append(.heading("Green", columns: ["front", "mid", "back"]))
            for target in measurements.targets {
                rows.append(.values(target.label, columns: []))
                rows.append(.values("", columns: [target.green?.front, target.green?.middle, target.green?.back].map(metresText)))
            }
            rows.append(.space)
        }
        rows.append(.heading("Elevation change", columns: []))
        if measurements.hasTerrain {
            rows.append(.values("Tee to green", columns: [elevationText(measurements.elevationChangeFromTeeToGreen)]))
            rows += measurements.targets.map { .values($0.label, columns: [elevationText($0.elevationChangeToGreen)]) }
        } else {
            rows.append(.values("No terrain data", columns: []))
        }

        let left = drawingArea.maxX + 8
        let right = BookPage.size.width - margin
        let rowHeight = min(11, drawingArea.height / CGFloat(rows.count))
        let fontSize = min(8, rowHeight * 0.75)
        for (rowIndex, row) in rows.enumerated() {
            let baseline = drawingArea.maxY - rowHeight * CGFloat(rowIndex + 1) + 3
            func drawRow(_ title: String, _ columns: [String], bold: Bool) {
                let columnWidth: CGFloat = columns.count == 1 ? 36 : 25
                PageDrawing.drawText(title, at: CGPoint(x: left, y: baseline), font: PageDrawing.font(fontSize, bold: bold),
                                     maximumWidth: right - left - columnWidth * CGFloat(columns.count), in: context)
                for (columnIndex, text) in columns.enumerated() {
                    let columnRight = right - columnWidth * CGFloat(columns.count - 1 - columnIndex)
                    PageDrawing.drawText(text, at: CGPoint(x: columnRight, y: baseline),
                                         font: PageDrawing.font(bold ? fontSize * 0.85 : fontSize), alignment: .right, in: context)
                }
            }
            switch row {
            case let .heading(title, columns): drawRow(title, columns, bold: true)
            case let .values(title, columns): drawRow(title, columns, bold: false)
            case .space: break
            }
        }
    }

    // MARK: Notes

    private static func drawNotes(_ notes: String, in context: CGContext) {
        let top = drawingArea.minY - 6
        PageDrawing.drawLine(from: CGPoint(x: margin, y: top), to: CGPoint(x: margin + contentWidth, y: top), in: context)
        // At least two blank lines are kept for handwriting, however long the notes are.
        let lineSpacing: CGFloat = 18
        let notesArea = CGRect(x: margin, y: margin + 2 * lineSpacing, width: contentWidth, height: top - 4 - margin - 2 * lineSpacing)
        let usedHeight = notes.isEmpty ? 0 : PageDrawing.drawWrappedText(notes, in: notesArea, fontSize: 9, context: context)
        var lineHeight = margin
        while lineHeight <= top - 4 - usedHeight - lineSpacing + 0.01 {
            PageDrawing.drawLine(from: CGPoint(x: margin, y: lineHeight), to: CGPoint(x: margin + contentWidth, y: lineHeight),
                                 width: 0.3, colour: .gray, in: context)
            lineHeight += lineSpacing
        }
    }
}
