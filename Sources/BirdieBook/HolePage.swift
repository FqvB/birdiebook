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
        for plan in measurements.plans {
            let colour = !hasOptions ? ink : (satelliteImage == nil ? plan.option.darkColour : plan.option.brightColour)
            context.setLineDash(phase: 0, lengths: hasOptions ? plan.option.dashes : [])
            for shot in plan.shots {
                PageDrawing.drawLine(from: pagePosition(shot.start), to: pagePosition(shot.end), width: hasOptions ? 1.4 : 1, colour: colour, in: context)
            }
            context.setLineDash(phase: 0, lengths: [])
            context.setFillColor(colour.cgColor)
            for end in plan.shots.map({ pagePosition($0.end) }) {
                context.fillEllipse(in: CGRect(x: end.x - 2, y: end.y - 2, width: 4, height: 4))
            }
        }
        for (shot, letters, options) in measurements.labelledShots {
            let start = pagePosition(shot.start), end = pagePosition(shot.end)
            let middle = CGPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2)
            PageDrawing.drawLabel([letters, metresText(shot.carry.distance)].filter { !$0.isEmpty }.joined(separator: " "), centredAt: middle,
                                  fontSize: 7.5, colour: hasOptions && options.count == 1 ? options[0].darkColour : .black, in: context)
        }
        for target in measurements.targets {
            let position = pagePosition(target.position)
            context.setStrokeColor(NSColor.red.cgColor)
            context.setLineWidth(0.8)
            context.strokeEllipse(in: CGRect(x: position.x - 3, y: position.y - 3, width: 6, height: 6))
            if satelliteImage == nil {
                PageDrawing.drawText(target.label, at: CGPoint(x: position.x + 5, y: position.y - 2.5),
                                     font: PageDrawing.font(7), colour: .red, in: context)
            } else if !target.label.isEmpty {
                PageDrawing.drawLabel(target.label, centredAt: CGPoint(x: position.x, y: position.y - 10), fontSize: 7, colour: .red, in: context)
            }
        }
        for hazard in measurements.hazards {
            var position = pagePosition(hazard.polygon.centroid)
            let hazardBounds = boundingBox(of: hazard.polygon.points.map(pagePosition))
            if hazardBounds.width < 16 { position.x = hazardBounds.maxX + 7 } // Beside a small bunker, not on top of it.
            // A lake's centre can lie outside the drawing, so its name is moved to the edge.
            let labelPosition = CGPoint(x: min(max(position.x, drawingArea.minX + 7), drawingArea.maxX - 7),
                                        y: min(max(position.y, drawingArea.minY + 5), drawingArea.maxY - 5))
            if satelliteImage == nil {
                PageDrawing.drawText(hazard.name, at: CGPoint(x: labelPosition.x, y: labelPosition.y - 2.5),
                                     font: PageDrawing.font(7, bold: true), alignment: .centre, in: context)
            } else {
                PageDrawing.drawLabel(hazard.name, centredAt: labelPosition, fontSize: 7, in: context)
            }
        }
        for shape in measuredLines {
            let ends = shape.points.map { pagePosition(projection.metres(from: $0)) }
            PageDrawing.drawLabel(metresText(shape.length), centredAt: CGPoint(x: (ends[0].x + ends[1].x) / 2, y: (ends[0].y + ends[1].y) / 2),
                                  fontSize: 7, colour: measurementColour, in: context)
        }
        if printsCompass {
            // Points along the lines count too, because the middle of a long straight can pass close to a corner.
            let playingLine = [layout.start] + (measurements.centreline?.points ?? []) + [layout.end]
            let shotLines = measurements.plans.map { [layout.start] + $0.shots.map(\.end) }
            var pointsAlongLine: [CGPoint] = []
            for (first, second) in ([playingLine] + shotLines).flatMap({ Array(zip($0, $0.dropFirst())) }) {
                for step in 0...20 {
                    let fraction = Double(step) / 20
                    pointsAlongLine.append(CGPoint(x: first.x + fraction * (second.x - first.x), y: first.y + fraction * (second.y - first.y)))
                }
            }
            let labelledPoints = measurements.hazards.map(\.polygon.centroid) + measurements.targets.map(\.position)
                + measuredLines.flatMap(\.points).map(projection.metres)
            PageDrawing.drawCompass(north: layout.orientation.rotated(CGPoint(x: 0, y: 1)), in: drawingArea,
                                    awayFrom: (pointsAlongLine + labelledPoints).map(pagePosition), ink: ink, context: context)
        }
        context.restoreGState()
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
