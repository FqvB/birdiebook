import AppKit

enum HolePage {
    private static let margin: CGFloat = 18
    private static let contentWidth = BookPage.size.width - 2 * margin
    private static let drawingArea = CGRect(x: margin, y: 152, width: 158, height: 296)

    private static let measurementColour = NSColor(red: 0.75, green: 0.1, blue: 0.45, alpha: 1)

    static func draw(_ hole: GolfHole, terrain: Terrain?, printsCompass: Bool, satelliteImage: SatelliteImage?, in context: CGContext) {
        let measurements = HoleMeasurements(hole: hole, terrain: terrain)
        drawHeader(hole, length: measurements?.length, in: context)
        if let measurements {
            drawHole(hole, measurements, printsCompass: printsCompass, satelliteImage: satelliteImage, in: context)
            drawTables(measurements, greenSize: GreenSize(of: hole), in: context)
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

    /// Where the ground lies in the drawing area. Metres are those of the measurements.
    private struct Layout {
        let start: CGPoint
        let end: CGPoint
        let orientation: PageOrientation
        let bounds: CGRect
        let pointsPerMetre: CGFloat

        func pagePosition(_ metres: CGPoint) -> CGPoint {
            let rotated = orientation.rotated(metres)
            return CGPoint(x: drawingArea.midX + (rotated.x - bounds.midX) * pointsPerMetre,
                           y: drawingArea.midY + (rotated.y - bounds.midY) * pointsPerMetre)
        }

        func metres(at pagePosition: CGPoint) -> CGPoint {
            orientation.unrotated(CGPoint(x: bounds.midX + (pagePosition.x - drawingArea.midX) / pointsPerMetre,
                                          y: bounds.midY + (pagePosition.y - drawingArea.midY) / pointsPerMetre))
        }
    }

    static func satelliteArea(of hole: GolfHole) -> SatelliteArea? {
        guard let measurements = HoleMeasurements(hole: hole, terrain: nil) else { return nil }
        let layout = layout(of: hole, measurements)
        return SatelliteArea(corners: drawingArea.corners.map { measurements.projection.geographicPoint(fromMetres: layout.metres(at: $0)) })
    }

    private static func layout(of hole: GolfHole, _ measurements: HoleMeasurements) -> Layout {
        let start = measurements.myTee ?? measurements.centreline?.points.first ?? .zero
        let end = measurements.green?.centroid ?? measurements.centreline?.points.last ?? start
        let orientation = PageOrientation(from: start, towards: end)
        // Water and trees are left out of the fit because they can reach far beyond the hole. They are clipped instead.
        let fittedPoints = (hole.shapes.filter { !$0.kind.isSurroundings }.flatMap(\.points).map(measurements.projection.metres) + [start])
            .map(orientation.rotated)
        let bounds = boundingBox(of: fittedPoints).insetBy(dx: -5, dy: -5)
        let pointsPerMetre = min(drawingArea.width / bounds.width, drawingArea.height / bounds.height,
                                 BookPage.largestPointsPerMetre)
        return Layout(start: start, end: end, orientation: orientation, bounds: bounds, pointsPerMetre: pointsPerMetre)
    }

    private static func drawHole(_ hole: GolfHole, _ measurements: HoleMeasurements, printsCompass: Bool,
                                 satelliteImage: SatelliteImage?, in context: CGContext) {
        let projection = measurements.projection
        let layout = layout(of: hole, measurements)
        let pagePosition = layout.pagePosition
        let ink: NSColor = satelliteImage == nil ? .black : .white

        context.saveGState()
        context.clip(to: drawingArea)
        PageDrawing.drawGround(of: hole, in: drawingArea, pointsPerMetre: layout.pointsPerMetre, satelliteImage: satelliteImage,
                               context: context) { pagePosition(projection.metres(from: $0)) }
        if let centreline = measurements.centreline {
            context.addPath(PageDrawing.path(through: centreline.points.map(pagePosition), isClosed: false))
            context.setStrokeColor((satelliteImage == nil ? NSColor.darkGray : .white).cgColor)
            context.setLineWidth(0.6)
            context.setLineDash(phase: 0, lengths: [3, 2])
            context.strokePath()
            context.setLineDash(phase: 0, lengths: [])
        }
        if let myTee = measurements.myTee {
            let position = pagePosition(myTee)
            context.setFillColor(ink.cgColor)
            context.fillEllipse(in: CGRect(x: position.x - 2, y: position.y - 2, width: 4, height: 4))
        }
        let measuredLines = hole.shapes.filter { $0.kind == .measurement }
        for shape in measuredLines {
            let ends = shape.points.map { pagePosition(projection.metres(from: $0)) }
            PageDrawing.drawLine(from: ends[0], to: ends[1], width: 0.8, colour: measurementColour, in: context)
            context.setFillColor(measurementColour.cgColor)
            for end in ends { context.fillEllipse(in: CGRect(x: end.x - 1.5, y: end.y - 1.5, width: 3, height: 3)) }
        }
        let hasOptions = measurements.plans.count > 1
        // The first option lies on top where two cross. Shots that options share come last, in one plain line.
        for (shot, _, options) in measurements.labelledShots.reversed().sorted(by: { $0.options.count < $1.options.count }) {
            let isShared = !hasOptions || options.count > 1
            let colour = isShared ? ink : (satelliteImage == nil ? options[0].darkColour : options[0].brightColour)
            let end = pagePosition(shot.end)
            context.setLineDash(phase: 0, lengths: isShared ? [] : options[0].dashes)
            PageDrawing.drawLine(from: pagePosition(shot.start), to: end, width: hasOptions ? 1.4 : 1, colour: colour, in: context)
            context.setLineDash(phase: 0, lengths: [])
            context.setFillColor(colour.cgColor)
            context.fillEllipse(in: CGRect(x: end.x - 2, y: end.y - 2, width: 4, height: 4))
        }
        for target in measurements.targets {
            context.setStrokeColor(NSColor.red.cgColor)
            context.setLineWidth(0.8)
            context.strokeEllipse(in: circle(around: pagePosition(target.position)))
        }
        let (labels, compassCentre) = labels(of: hole, measurements, printsCompass: printsCompass, isOnPhoto: satelliteImage != nil)
        for label in labels {
            let edge = label.frame.closestPoint(to: label.anchor)
            guard distanceBetween(edge, label.anchor) > 3 else { continue }
            PageDrawing.drawLine(from: edge, to: label.anchor, width: 0.5, colour: ink, in: context)
        }
        for label in labels {
            let centre = CGPoint(x: label.frame.midX, y: label.frame.midY)
            if label.hasBackground {
                PageDrawing.drawLabel(label.text, centredAt: centre, fontSize: label.fontSize, colour: label.colour, in: context)
            } else {
                PageDrawing.drawText(label.text, at: CGPoint(x: centre.x, y: centre.y - 2.5), font: PageDrawing.font(label.fontSize, bold: true),
                                     colour: label.colour, alignment: .centre, in: context)
            }
        }
        if let compassCentre {
            CompassRose.draw(at: compassCentre, north: layout.orientation.rotated(CGPoint(x: 0, y: 1)), ink: ink, in: context)
        }
        context.restoreGState()
    }

    // MARK: Labels

    struct Label {
        let text: String
        let fontSize: CGFloat
        let colour: NSColor
        let hasBackground: Bool
        let frame: CGRect
        /// The spot the label belongs to. A thin line leads there when it is not right beside the label.
        let anchor: CGPoint
    }

    private static func circle(around centre: CGPoint) -> CGRect { CGRect(x: centre.x - 3, y: centre.y - 3, width: 6, height: 6) }

    /// Places all text of the drawing beside the fairway, greens, bunkers, water and trees. Woods and rough may be covered.
    static func labels(of hole: GolfHole, _ measurements: HoleMeasurements, printsCompass: Bool,
                       isOnPhoto: Bool) -> (labels: [Label], compassCentre: CGPoint?) {
        let layout = layout(of: hole, measurements)
        func pagePosition(_ point: GeographicPoint) -> CGPoint { layout.pagePosition(measurements.projection.metres(from: point)) }
        func outline(_ shape: CourseShape) -> CGPath {
            PageDrawing.outline(of: shape, pointsPerMetre: layout.pointsPerMetre, pagePosition: pagePosition)
        }
        func line(_ points: [CGPoint]) -> CGPath { PageDrawing.path(through: points, isClosed: false) }

        let shots = measurements.labelledShots
        let shotLines = shots.map { [layout.pagePosition($0.shot.start), layout.pagePosition($0.shot.end)] }
        let measuredShapes = hole.shapes.filter { $0.kind == .measurement }
        let measuredLines = measuredShapes.map { $0.points.map(pagePosition) }
        let playingLine = ([layout.start] + (measurements.centreline?.points ?? []) + [layout.end]).map(layout.pagePosition)
        let targets = measurements.targets.map { layout.pagePosition($0.position) }

        let visibleKinds: [CourseShapeKind] = [.fairway, .green, .bunker, .water, .tree]
        var placer = LabelPlacer(area: drawingArea, keepingClear: hole.shapes.filter { visibleKinds.contains($0.kind) }.map(outline),
                                 lines: hole.shapes.filter { $0.kind == .tee }.map(outline) + (shotLines + measuredLines + [playingLine]).map(line)
                                     + targets.map { CGPath(ellipseIn: circle(around: $0), transform: nil) })
        var compassCentre: CGPoint?
        if printsCompass {
            // Points along the lines count too, because the middle of a long straight can pass close to a corner.
            let pointsAlongLines = (shotLines + measuredLines + [playingLine]).flatMap { points in
                zip(points, points.dropFirst()).flatMap { ends in (0...20).map { point(at: CGFloat($0) / 20, from: ends.0, to: ends.1) } }
            }
            let hazards = measurements.hazards.map { layout.pagePosition($0.polygon.centroid) }
            let centre = PageDrawing.compassCentre(in: drawingArea, awayFrom: pointsAlongLines + hazards + targets) { placer.coveredPart(of: $0) }
            placer.reserve(CompassRose.frame(at: centre))
            compassCentre = centre
        }

        var labels: [Label] = []
        func add(_ text: String, fontSize: CGFloat, colour: NSColor, hasBackground: Bool, near anchors: [LabelPlacer.Anchor]) {
            guard !text.isEmpty else { return }
            let width = PageDrawing.labelWidth(of: text, fontSize: fontSize)
            let place = placer.place(size: CGSize(width: width, height: hasBackground ? 10 : 8), near: anchors)
            labels.append(Label(text: text, fontSize: fontSize, colour: colour, hasBackground: hasBackground, frame: place.frame, anchor: place.anchor))
        }
        /// Beside the middle of a line if possible, otherwise further along it.
        func anchors(along ends: [CGPoint]) -> [LabelPlacer.Anchor] {
            let length = distanceBetween(ends[0], ends[1])
            return stride(from: 0.2, through: 0.8, by: 0.05).map { (point(at: $0, from: ends[0], to: ends[1]), abs($0 - 0.5) * length * 0.3) }
        }
        // The names of hazards come first, because they have to stay close to something small.
        for hazard in measurements.hazards {
            // Only the part of a lake that is on the page can be named.
            let points = hazard.polygon.points.map(layout.pagePosition).map(drawingArea.closestPoint)
            add(hazard.name, fontSize: 7, colour: .black, hasBackground: isOnPhoto, near: points.map { ($0, 0) })
        }
        for (target, position) in zip(measurements.targets, targets) {
            add(target.label, fontSize: 7, colour: .red, hasBackground: isOnPhoto, near: [(position, 0)])
        }
        for ((shot, letters, options), ends) in zip(shots, shotLines) {
            add([letters, metresText(shot.carry.distance)].filter { !$0.isEmpty }.joined(separator: " "), fontSize: 7.5,
                colour: measurements.plans.count > 1 && options.count == 1 ? options[0].darkColour : .black, hasBackground: true, near: anchors(along: ends))
        }
        for (shape, ends) in zip(measuredShapes, measuredLines) {
            add(metresText(shape.length), fontSize: 7, colour: measurementColour, hasBackground: true, near: anchors(along: ends))
        }
        return (labels, compassCentre)
    }

    private static func point(at fraction: CGFloat, from start: CGPoint, to end: CGPoint) -> CGPoint {
        CGPoint(x: start.x + fraction * (end.x - start.x), y: start.y + fraction * (end.y - start.y))
    }

    // MARK: Tables

    private static func drawTables(_ measurements: HoleMeasurements, greenSize: GreenSize?, in context: CGContext) {
        enum Row {
            case heading(String, columns: [String])
            case values(String, columns: [String])
            case optionName(String, colour: NSColor)
            case shotHeading(String, columns: [String])
            case shot(String, columns: [String])
            case space
        }
        var rows: [Row] = []
        let plans = measurements.plans.filter { !$0.shots.isEmpty }
        if !plans.isEmpty {
            rows.append(.shotHeading("Shots", columns: ["", "necessary"]))
            rows.append(.shotHeading("", columns: ["distance", "flat"]))
            for plan in plans {
                if measurements.plans.count > 1 {
                    rows.append(.optionName(plan.option.letter + "  " + plan.name, colour: plan.option.darkColour))
                } else if !plan.name.isEmpty {
                    rows.append(.optionName(plan.name, colour: .black))
                }
                for (index, shot) in plan.shots.enumerated() {
                    rows.append(.shot("Shot \(index + 1)", columns: [metresText(shot.carry.distance), metresText(shot.carry.necessaryFlat)]))
                    for hazard in shot.hazards {
                        rows.append(.shot(hazard.carryToClear == nil ? "  lands in \(hazard.name)" : "  clear \(hazard.name)",
                                          columns: hazard.carryToClear.map { [metresText($0.distance), metresText($0.necessaryFlat)] } ?? []))
                    }
                }
            }
            rows.append(.space)
        }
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
        if let greenSize {
            rows.append(.heading("Green size", columns: []))
            rows.append(.values("Length", columns: [String(format: "≈ %.0f m", greenSize.length)]))
            rows.append(.values("Width", columns: [String(format: "≈ %.0f m", greenSize.width)]))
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
            func drawRow(_ title: String, _ columns: [String], bold: Bool, colour: NSColor = .black, lastColumnWidth: CGFloat = 25) {
                let columnWidth: CGFloat = columns.count == 1 ? 36 : 25
                let widthOfColumns = columns.isEmpty ? 0 : columnWidth * CGFloat(columns.count - 1) + (columns.count == 1 ? 36 : lastColumnWidth)
                PageDrawing.drawText(title, at: CGPoint(x: left, y: baseline), font: PageDrawing.font(fontSize, bold: bold), colour: colour,
                                     maximumWidth: right - left - widthOfColumns, in: context)
                for (columnIndex, text) in columns.enumerated() {
                    let isLast = columnIndex == columns.count - 1
                    let columnRight = isLast ? right : right - lastColumnWidth - columnWidth * CGFloat(columns.count - 2 - columnIndex)
                    PageDrawing.drawText(text, at: CGPoint(x: columnRight, y: baseline),
                                         font: PageDrawing.font(bold ? fontSize * 0.85 : fontSize), alignment: .right, in: context)
                }
            }
            switch row {
            case let .heading(title, columns): drawRow(title, columns, bold: true)
            case let .values(title, columns): drawRow(title, columns, bold: false)
            case let .optionName(name, colour): drawRow(name, [], bold: true, colour: colour)
            // Wide enough for the word "necessary".
            case let .shotHeading(title, columns): drawRow(title, columns, bold: true, lastColumnWidth: 35)
            case let .shot(title, columns): drawRow(title, columns, bold: false, lastColumnWidth: 35)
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
