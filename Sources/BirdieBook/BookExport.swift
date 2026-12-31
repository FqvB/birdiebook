import AppKit

/// One 4.25 x 7 inch page.
enum BookPage {
    case cover(courseName: String, title: String)
    case hole(GolfHole, Terrain?, printsCompass: Bool, satelliteImage: SatelliteImage? = nil)
    case green(GolfHole, Terrain?, printsCompass: Bool, satelliteImage: SatelliteImage? = nil)
    case credits(terrainCredit: String?, satelliteCredit: String?)

    static let size = CGSize(width: 4.25 * 72, height: 7 * 72)
    /// Scale 1:480, the largest at which a green may be printed.
    static let largestPointsPerMetre = 72 / (0.0254 * 480)

    func draw(in context: CGContext) {
        let middle = CGPoint(x: Self.size.width / 2, y: Self.size.height / 2)
        switch self {
        case let .cover(courseName, title):
            PageDrawing.drawText(courseName, at: CGPoint(x: middle.x, y: middle.y + 10), font: PageDrawing.font(18, bold: true),
                                 alignment: .centre, maximumWidth: Self.size.width - 36, in: context)
            PageDrawing.drawText(title, at: CGPoint(x: middle.x, y: middle.y - 14),
                                 font: PageDrawing.font(12), alignment: .centre, in: context)
        case let .hole(hole, terrain, printsCompass, satelliteImage):
            HolePage.draw(hole, terrain: terrain, printsCompass: printsCompass, satelliteImage: satelliteImage, in: context)
        case let .green(hole, terrain, printsCompass, satelliteImage):
            GreenPage.draw(hole, terrain: terrain, printsCompass: printsCompass, satelliteImage: satelliteImage, in: context)
        case let .credits(terrainCredit, satelliteCredit):
            if let satelliteCredit {
                PageDrawing.drawText("Satellite images: \(satelliteCredit)", at: CGPoint(x: middle.x, y: 74), font: PageDrawing.font(6.5),
                                     alignment: .centre, maximumWidth: Self.size.width - 36, in: context)
            }
            PageDrawing.drawText("Map data © OpenStreetMap contributors", at: CGPoint(x: middle.x, y: 60),
                                 font: PageDrawing.font(8), alignment: .centre, in: context)
            if let terrainCredit {
                PageDrawing.drawText("Terrain data: \(terrainCredit)", at: CGPoint(x: middle.x, y: 46), font: PageDrawing.font(8),
                                     alignment: .centre, maximumWidth: Self.size.width - 36, in: context)
            }
        }
    }

    var satelliteArea: SatelliteArea? {
        switch self {
        case let .hole(hole, _, _, _): HolePage.satelliteArea(of: hole)
        case let .green(hole, _, _, _): GreenPage.satelliteArea(of: hole)
        case .cover, .credits: nil
        }
    }

    func withSatelliteImage(_ image: SatelliteImage) -> BookPage {
        switch self {
        case let .hole(hole, terrain, printsCompass, _): .hole(hole, terrain, printsCompass: printsCompass, satelliteImage: image)
        case let .green(hole, terrain, printsCompass, _): .green(hole, terrain, printsCompass: printsCompass, satelliteImage: image)
        case .cover, .credits: self
        }
    }
}

enum Book: String, CaseIterable {
    case tournament = "Tournament book"
    case course = "Course book"

    /// The tournament cover makes page 2, a left-hand page, hole 1, so each hole faces its green.
    private func pages(of course: GolfCourse, courseName: String, terrain: Terrain?) -> [BookPage] {
        switch self {
        case .tournament:
            [.cover(courseName: courseName, title: rawValue)]
                + course.holes.flatMap { [.hole(course.printedVersion(of: $0), terrain, printsCompass: course.printsCompass), .green($0, terrain, printsCompass: course.printsCompass)] } + [.credits(terrainCredit: terrain?.credit, satelliteCredit: course.satelliteCredit)]
        case .course:
            course.holes.map { .hole(course.printedVersion(of: $0), terrain, printsCompass: course.printsCompass) } + [.credits(terrainCredit: terrain?.credit, satelliteCredit: course.satelliteCredit)]
        }
    }

    /// Pairs of pages for the A4 sheets. The tournament cover sits alone on the right to keep holes beside greens.
    private func sheets(of bookPages: [BookPage]) -> [[BookPage?]] {
        let pages: [BookPage?] = (self == .tournament ? [nil] : []) + bookPages
        return stride(from: 0, to: pages.count, by: 2).map { Array(pages[$0..<min($0 + 2, pages.count)]) }
    }

    /// Writes the book and its A4 version to the course's exports folder and returns both files.
    @MainActor func export(_ course: GolfCourse, folder: CourseFolder, terrain: Terrain?) async throws -> [URL] {
        try FileManager.default.createDirectory(at: folder.exportsURL, withIntermediateDirectories: true)
        let bookURL = folder.exportsURL.appendingPathComponent("\(rawValue).pdf")
        let sheetsURL = folder.exportsURL.appendingPathComponent("\(rawValue) A4.pdf")
        var bookPages = pages(of: course, courseName: folder.name, terrain: terrain)
        if course.printsSatelliteImages {
            for (index, page) in bookPages.enumerated() {
                if let area = page.satelliteArea { bookPages[index] = page.withSatelliteImage(try await SatelliteImage.load(area, esriRelease: course.esriRelease)) }
            }
        }
        try PDFRenderer.pdf(of: bookPages).write(to: bookURL, options: .atomic)
        try PDFRenderer.a4PDF(of: sheets(of: bookPages)).write(to: sheetsURL, options: .atomic)
        if self == .tournament, let terrain { GreenSurface.printHighestAndLowestPoint(of: course.holes[0], terrain: terrain) }
        return [bookURL, sheetsURL]
    }
}

enum PDFRenderer {
    private static let pointsPerMillimetre = 72 / 25.4
    private static let a4LandscapeSize = CGSize(width: 297 * pointsPerMillimetre, height: 210 * pointsPerMillimetre)

    static func pdf(of pages: [BookPage]) -> Data {
        makePDF(pageSize: BookPage.size, pages: pages) { page, context in page.draw(in: context) }
    }

    static func a4PDF(of sheets: [[BookPage?]]) -> Data {
        let left = (a4LandscapeSize.width - 2 * BookPage.size.width) / 2
        let bottom = (a4LandscapeSize.height - BookPage.size.height) / 2
        return makePDF(pageSize: a4LandscapeSize, pages: sheets) { sheet, context in
            for (index, page) in sheet.enumerated() {
                context.saveGState()
                context.translateBy(x: left + CGFloat(index) * BookPage.size.width, y: bottom)
                context.clip(to: CGRect(origin: .zero, size: BookPage.size))
                page?.draw(in: context)
                context.restoreGState()
            }
            drawCutMarks(left: left, bottom: bottom, in: context)
            drawCheckLine(centredAt: CGPoint(x: left / 2, y: a4LandscapeSize.height / 2), in: context)
        }
    }

    private static func makePDF<Page>(pageSize: CGSize, pages: [Page], drawPage: (Page, CGContext) -> Void) -> Data {
        let data = NSMutableData()
        var mediaBox = CGRect(origin: .zero, size: pageSize)
        guard let consumer = CGDataConsumer(data: data), let context = CGContext(consumer: consumer, mediaBox: &mediaBox, nil) else {
            fatalError("Core Graphics could not create a PDF in memory.")
        }
        for page in pages {
            context.beginPDFPage(nil)
            drawPage(page, context)
            context.endPDFPage()
        }
        context.closePDF()
        return data as Data
    }

    /// Short lines just outside the pages at every place to cut.
    private static func drawCutMarks(left: CGFloat, bottom: CGFloat, in context: CGContext) {
        let gap = 2 * pointsPerMillimetre, length = 6 * pointsPerMillimetre
        let right = left + 2 * BookPage.size.width, top = bottom + BookPage.size.height
        for x in [left, left + BookPage.size.width, right] {
            PageDrawing.drawLine(from: CGPoint(x: x, y: bottom - gap), to: CGPoint(x: x, y: bottom - gap - length), width: 0.25, in: context)
            PageDrawing.drawLine(from: CGPoint(x: x, y: top + gap), to: CGPoint(x: x, y: top + gap + length), width: 0.25, in: context)
        }
        for y in [bottom, top] {
            PageDrawing.drawLine(from: CGPoint(x: left - gap, y: y), to: CGPoint(x: left - gap - length, y: y), width: 0.25, in: context)
            PageDrawing.drawLine(from: CGPoint(x: right + gap, y: y), to: CGPoint(x: right + gap + length, y: y), width: 0.25, in: context)
        }
    }

    private static func drawCheckLine(centredAt centre: CGPoint, in context: CGContext) {
        let halfLength = 25 * pointsPerMillimetre
        PageDrawing.drawLine(from: CGPoint(x: centre.x, y: centre.y - halfLength), to: CGPoint(x: centre.x, y: centre.y + halfLength), in: context)
        for y in [centre.y - halfLength, centre.y + halfLength] {
            PageDrawing.drawLine(from: CGPoint(x: centre.x - 4, y: y), to: CGPoint(x: centre.x + 4, y: y), width: 0.25, in: context)
        }
        PageDrawing.drawText("50 mm", at: CGPoint(x: centre.x + 6, y: centre.y), font: PageDrawing.font(7), in: context)
        PageDrawing.drawText("print at 100%", at: CGPoint(x: centre.x + 6, y: centre.y - 9), font: PageDrawing.font(6), in: context)
    }
}
