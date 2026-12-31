import CoreGraphics
import Foundation

/// Turns downloaded elevation files, whatever their format and map grid, into the one terrain of a course.
struct TerrainImport {
    struct Report {
        var usedCount = 0
        /// Files that belong somewhere else.
        var elsewhere: [String] = []
        var failures: [(name: String, reason: String)] = []
        /// The systems that were worked out from the place of the course, because the files do not state one.
        var assumedSystems: Set<String> = []
        /// Metres between the heights in the coarsest file.
        var coarsestSpacing = 0.0

        /// In words, for the terrain window.
        var summary: String {
            func files(_ count: Int) -> String { count == 1 ? "1 file" : "\(count) files" }
            var lines: [String] = []
            if usedCount > 0 { lines.append("Added \(files(usedCount)).") }
            if !elsewhere.isEmpty {
                lines.append("\(files(elsewhere.count)) not on this course: \(elsewhere.prefix(3).joined(separator: ", "))\(elsewhere.count > 3 ? "…" : ".")")
            }
            if usedCount == 0, elsewhere.isEmpty, failures.isEmpty { lines.append("No elevation files found there. BirdieBook reads GeoTIFF, ASC, XYZ, LAS and LAZ, also inside a ZIP.") }
            if coarsestSpacing > 2.5 {
                lines.append(String(format: "These heights are %.0f m apart. That is fine for elevation changes, but too coarse for the slopes of greens. Look for 1 m or finer.", coarsestSpacing))
            }
            if !assumedSystems.isEmpty {
                lines.append("The files do not say which map grid they use. From the place of the course, it is \(assumedSystems.sorted().joined(separator: " or ")).")
            }
            lines += failures.prefix(5).map { "\($0.name): \($0.reason)" }
            if failures.count > 5 { lines.append("\(failures.count - 5) more files could not be read.") }
            return lines.joined(separator: "\n\n")
        }
    }

    private struct PlacedFile {
        let file: ElevationFile
        let system: CoordinateSystem
        let metresPerHeight: Double
        /// Metres between its heights. Nil for loose points.
        let spacing: Double?
    }

    private struct Problem: LocalizedError { let errorDescription: String? }

    /// Extra ground around the course, so that a green that is moved or added later is covered too.
    private static let margin = 150.0

    static func run(_ urls: [URL], for course: GolfCourse, in folder: CourseFolder, progress: @escaping (String) -> Void) throws -> Report {
        guard let courseArea = try checkedArea(of: course) else {
            throw Problem(errorDescription: "Draw the holes or import them first. BirdieBook then knows which ground it needs.")
        }
        let size = metresPerDegree(at: courseArea.midY)
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("BirdieBook-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: work) }
        var report = Report()
        progress("Looking at the files…")
        let place = GeographicPoint(latitude: courseArea.midY, longitude: courseArea.midX)
        var files: [PlacedFile] = [], tiles = TerrainTile.load(from: folder)
        for url in elevationFiles(in: urls, unpackingInto: work, report: &report) {
            do {
                let file = try ElevationFile(url)
                guard let system = file.system ?? CoordinateSystem.likelySystem(forFileCovering: file.bounds, near: place) else {
                    report.elsewhere.append(file.name)
                    continue
                }
                let tile = TerrainTile(name: file.name, systemCode: system.code, bounds: file.bounds)
                let area = LocalMapping(over: courseArea) { system.position(of: GeographicPoint(latitude: $0.y, longitude: $0.x)) }
                    .map { boundingArea(of: courseArea, through: $0) } ?? .null
                // A neighbour that is not needed still shows how the tiles are laid out.
                let reach = system.metresPerUnit.map { 20_000 / $0 } ?? 0.2
                if file.bounds.insetBy(dx: -reach, dy: -reach).intersects(area) {
                    tiles.removeAll { $0.name == tile.name || ($0.systemCode == tile.systemCode && $0.bounds == tile.bounds) }
                    tiles.append(tile)
                }
                guard file.bounds.intersects(area) else {
                    report.elsewhere.append(file.name)
                    continue
                }
                if file.system == nil { report.assumedSystems.insert("\(system.name) (EPSG:\(system.code))") }
                let columnWidth: Double? = switch file.contents {
                case let .tiff(tiff): tiff.columnWidth
                case let .grid(grid): grid.columnWidth
                case .text, .pointCloud: nil
                }
                let spacing = columnWidth.map { $0 * (system.metresPerUnit ?? size.latitude) }
                report.coarsestSpacing = max(report.coarsestSpacing, spacing ?? 0)
                files.append(PlacedFile(file: file, system: system, metresPerHeight: file.metresPerHeight ?? system.metresPerUnit ?? 1, spacing: spacing))
            } catch {
                report.failures.append((url.lastPathComponent, error.localizedDescription))
            }
        }
        guard !files.isEmpty else {
            // Remembered, because the neighbours show which tile is the right one.
            if !report.elsewhere.isEmpty { try TerrainTile.save(tiles, to: folder) }
            return report
        }

        let spacing = files.map { max($0.spacing ?? 1, 0.25) }.min()!
        let old = try? Terrain.load(from: folder)
        var grid = TerrainGrid(covering: courseArea, spacing: spacing, extending: old)
        for (index, placed) in files.enumerated() where placed.spacing != nil {
            progress("Reading \(placed.file.name) (\(index + 1) of \(files.count))…")
            do {
                try grid.addRaster(placed.file, system: placed.system, metresPerHeight: placed.metresPerHeight, courseArea: courseArea)
                report.usedCount += 1
            } catch {
                report.failures.append((placed.file.name, error.localizedDescription))
                tiles.removeAll { $0.name == placed.file.name }
            }
        }
        // All points go into one surface together, so that there is no seam where tiles meet.
        if files.contains(where: { $0.spacing == nil }) {
            var surface = GroundPoints(grid: grid, area: courseArea)
            for (index, placed) in files.enumerated() where placed.spacing == nil {
                progress("Reading \(placed.file.name) (\(index + 1) of \(files.count))…")
                do {
                    try surface.add(placed.file, system: placed.system, metresPerHeight: placed.metresPerHeight, near: place)
                    report.usedCount += 1
                } catch {
                    report.failures.append((placed.file.name, error.localizedDescription))
                    tiles.removeAll { $0.name == placed.file.name }
                }
            }
            progress("Making the ground surface…")
            surface.fill(&grid)
        }
        if report.usedCount > 0 {
            progress("Saving…")
            if let old { grid.fillGaps(from: old) }
            try grid.write(to: folder)
        }
        try TerrainTile.save(tiles, to: folder)
        return report
    }

    /// The elevation files among what was chosen, also in folders and ZIP files.
    static func elevationFiles(in urls: [URL], unpackingInto work: URL, report: inout Report) -> [URL] {
        var result: [URL] = [], waiting = urls
        while !waiting.isEmpty {
            let url = waiting.removeFirst()
            let kind = url.pathExtension.lowercased()
            if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                let contents = FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])?.compactMap { $0 as? URL } ?? []
                // What lies loose in a folder may be anything, so only files that can hold heights are tried.
                waiting += contents.filter { ElevationFile.extensions.union(["zip"]).contains($0.pathExtension.lowercased()) }
            } else if kind == "zip" {
                let target = work.appendingPathComponent(UUID().uuidString)
                let unpacker = Process()
                unpacker.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
                unpacker.arguments = ["-x", "-k", url.path, target.path]
                unpacker.standardError = FileHandle.nullDevice
                do {
                    try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
                    try unpacker.run()
                    unpacker.waitUntilExit()
                } catch {}
                if FileManager.default.fileExists(atPath: target.path), unpacker.terminationStatus == 0 {
                    waiting.append(target)
                } else {
                    report.failures.append((url.lastPathComponent, "The ZIP file could not be unpacked. It may not have been downloaded completely."))
                }
            } else {
                result.append(url)
            }
        }
        return result.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    static func metresPerDegree(at latitude: Double) -> (latitude: Double, longitude: Double) {
        let projection = LocalMetreProjection(origin: GeographicPoint(latitude: latitude, longitude: 0))
        let corner = projection.metres(from: GeographicPoint(latitude: latitude + 1, longitude: 1))
        return (corner.y, corner.x)
    }

    /// The area of the course, unless a stray shape makes it too large to work with.
    static func checkedArea(of course: GolfCourse) throws -> CGRect? {
        guard let area = area(of: course) else { return nil }
        let size = metresPerDegree(at: area.midY)
        guard area.width * size.longitude < 15_000, area.height * size.latitude < 15_000 else {
            throw Problem(errorDescription: "The holes of this course lie more than 15 km apart. Check for a shape in the wrong place.")
        }
        return area
    }

    /// Longitudes and latitudes of the course with some ground around it. Nil before anything has been drawn.
    private static func area(of course: GolfCourse) -> CGRect? {
        let points = course.holes.flatMap(\.playedGround)
        guard !points.isEmpty else { return nil }
        let area = boundingBox(of: points.map { CGPoint(x: $0.longitude, y: $0.latitude) })
        let size = metresPerDegree(at: area.midY)
        return area.insetBy(dx: -margin / size.longitude, dy: -margin / size.latitude)
    }

    /// The area that holds a rectangle after a conversion, which may turn it a little.
    static func boundingArea(of area: CGRect, through mapping: LocalMapping) -> CGRect {
        boundingBox(of: [area.minX, area.midX, area.maxX].flatMap { x in
            [area.minY, area.midY, area.maxY].map { y in let p = mapping(x, y); return CGPoint(x: p.x, y: p.y) }
        })
    }
}

extension GolfHole {
    /// Every corner of what the player walks and plays on. Lakes and woods can reach far beyond it.
    var playedGround: [GeographicPoint] { shapes.filter { !$0.kind.isSurroundings }.flatMap(\.points) + (myTee.map { [$0] } ?? []) }
}

/// The terrain being made: heights on a grid of longitudes and latitudes.
struct TerrainGrid {
    fileprivate(set) var columnCount: Int
    fileprivate(set) var rowCount: Int
    let westEdge: Double
    let northEdge: Double
    let degreesPerColumn: Double
    let degreesPerRow: Double
    fileprivate var heights: [Float]

    /// Keeps the points of the old terrain where it is fine enough, so that its heights stay exactly what they were.
    init(covering area: CGRect, spacing: Double, extending old: Terrain?) {
        let size = TerrainImport.metresPerDegree(at: area.midY)
        var area = area
        if let old {
            area = area.union(CGRect(x: old.westEdge, y: old.northEdge - Double(old.rowCount) * old.degreesPerRow,
                                     width: Double(old.columnCount) * old.degreesPerColumn, height: Double(old.rowCount) * old.degreesPerRow))
        }
        if let old, max(old.degreesPerRow * size.latitude, old.degreesPerColumn * size.longitude) <= spacing * 1.25 {
            (degreesPerColumn, degreesPerRow) = (old.degreesPerColumn, old.degreesPerRow)
            westEdge = old.westEdge - ((old.westEdge - area.minX) / degreesPerColumn - 1e-6).rounded(.up) * degreesPerColumn
            northEdge = old.northEdge + ((area.maxY - old.northEdge) / degreesPerRow - 1e-6).rounded(.up) * degreesPerRow
        } else {
            (degreesPerColumn, degreesPerRow) = (spacing / size.longitude, spacing / size.latitude)
            (westEdge, northEdge) = (area.minX, area.maxY)
        }
        columnCount = Int(((area.maxX - westEdge) / degreesPerColumn - 1e-6).rounded(.up))
        rowCount = Int(((northEdge - area.minY) / degreesPerRow - 1e-6).rounded(.up))
        heights = Array(repeating: .nan, count: columnCount * rowCount)
    }

    fileprivate func longitude(_ column: Int) -> Double { westEdge + (Double(column) + 0.5) * degreesPerColumn }
    fileprivate func latitude(_ row: Int) -> Double { northEdge - (Double(row) + 0.5) * degreesPerRow }

    /// The columns and rows that lie in an area of longitudes and latitudes.
    fileprivate func indices(in area: CGRect) -> (columns: Range<Int>, rows: Range<Int>) {
        let left = max(Int((area.minX - westEdge) / degreesPerColumn), 0), right = min(Int((area.maxX - westEdge) / degreesPerColumn) + 1, columnCount)
        let top = max(Int((northEdge - area.maxY) / degreesPerRow), 0), bottom = min(Int((northEdge - area.minY) / degreesPerRow) + 1, rowCount)
        return (left..<max(left, right), top..<max(top, bottom))
    }

    /// Gives every point in the rows that has no height yet the one that is worked out for it.
    fileprivate mutating func fill(columns: Range<Int>, rows: Range<Int>, _ height: (_ column: Int, _ row: Int) -> Float) {
        let columnCount = columnCount
        withoutActuallyEscaping(height) { height in
            heights.withUnsafeMutableBufferPointer { heights in
                nonisolated(unsafe) let heights = heights, height = height
                DispatchQueue.concurrentPerform(iterations: rows.count) { index in
                    let row = rows.lowerBound + index
                    for column in columns where heights[row * columnCount + column].isNaN { heights[row * columnCount + column] = height(column, row) }
                }
            }
        }
    }

    fileprivate mutating func addRaster(_ file: ElevationFile, system: CoordinateSystem, metresPerHeight: Double, courseArea: CGRect) throws {
        guard let mapping = LocalMapping(over: courseArea, { system.position(of: GeographicPoint(latitude: $0.y, longitude: $0.x)) }) else { return }
        let raster: ElevationRaster? = switch file.contents {
        case let .tiff(tiff): try tiff.raster(covering: TerrainImport.boundingArea(of: courseArea, through: mapping))
        case let .grid(grid): grid
        case .text, .pointCloud: nil
        }
        guard let raster else { return }
        let grid = self, area = indices(in: courseArea)
        fill(columns: area.columns, rows: area.rows) { column, row in
            let position = mapping(grid.longitude(column), grid.latitude(row))
            let height = raster.height(x: position.x, y: position.y)
            return ElevationRaster.isHeight(Double(height), inMetres: metresPerHeight) ? height * Float(metresPerHeight) : .nan
        }
    }

    fileprivate mutating func fillGaps(from old: Terrain) {
        let grid = self
        let shiftedColumn = (old.westEdge - westEdge) / degreesPerColumn, shiftedRow = (northEdge - old.northEdge) / degreesPerRow
        let isAligned = old.degreesPerColumn == degreesPerColumn && old.degreesPerRow == degreesPerRow
        fill(columns: 0..<columnCount, rows: 0..<rowCount) { column, row in
            if isAligned {
                let oldColumn = column - Int(shiftedColumn.rounded()), oldRow = row - Int(shiftedRow.rounded())
                guard (0..<old.columnCount).contains(oldColumn), (0..<old.rowCount).contains(oldRow) else { return .nan }
                return old.height(column: oldColumn, row: oldRow).map(Float.init) ?? .nan
            }
            return old.elevation(latitude: grid.latitude(row), longitude: grid.longitude(column)).map(Float.init) ?? .nan
        }
    }

    /// Writes the ENVI format, which other mapping software can open too.
    func write(to folder: CourseFolder) throws {
        let header = """
            ENVI
            samples = \(columnCount)
            lines = \(rowCount)
            bands = 1
            header offset = 0
            file type = ENVI Standard
            data type = 4
            interleave = bsq
            byte order = 0
            map info = {Geographic Lat/Lon, 1, 1, \(westEdge), \(northEdge), \(degreesPerColumn), \(degreesPerRow), WGS-84}
            data ignore value = -9999

            """
        let data = heights.map { $0.isNaN ? -9999 : $0 }.withUnsafeBufferPointer { Data(buffer: $0) }
        try data.write(to: folder.url.appendingPathComponent("terrain.bin"), options: .atomic)
        try Data(header.utf8).write(to: folder.url.appendingPathComponent("terrain.hdr"), options: .atomic)
    }
}

/// Measured points, added up per grid cell, and the smooth ground through them.
private struct GroundPoints {
    /// Sums over the points in a cell, with x, y and height from the middle of the cell: 1, x, y, xx, xy, yy, z, xz, yz.
    private typealias Sums = SIMD16<Float>
    private let grid: TerrainGrid
    private let columns: Range<Int>
    private let rows: Range<Int>
    private let cellWidth: Double
    private let cellHeight: Double
    private let area: CGRect
    private var cells: [Sums]
    /// Heights are added up from here, to keep the numbers small and precise.
    private var baseHeight: Double?

    init(grid: TerrainGrid, area: CGRect) {
        self.area = area
        self.grid = grid
        (columns, rows) = grid.indices(in: area)
        let size = TerrainImport.metresPerDegree(at: area.midY)
        cellWidth = grid.degreesPerColumn * size.longitude
        cellHeight = grid.degreesPerRow * size.latitude
        cells = Array(repeating: .zero, count: columns.count * rows.count)
    }

    mutating func add(_ file: ElevationFile, system: CoordinateSystem, metresPerHeight: Double, near place: GeographicPoint) throws {
        guard let forward = LocalMapping(over: area, { system.position(of: GeographicPoint(latitude: $0.y, longitude: $0.x)) }) else { return }
        let fileArea = TerrainImport.boundingArea(of: area, through: forward)
        let backward = LocalMapping(over: fileArea) { position in
            system.geographicPoint(at: position, near: place).map { CGPoint(x: $0.longitude, y: $0.latitude) }
        }
        guard let backward else { return }
        let west = grid.westEdge + Double(columns.lowerBound) * grid.degreesPerColumn, north = grid.northEdge - Double(rows.lowerBound) * grid.degreesPerRow
        let columnCount = columns.count, rowCount = rows.count
        var base = baseHeight
        var added = cells
        cells = [] // So that the sums are not copied.
        defer { cells = added; baseHeight = base }
        func add(_ px: Double, _ py: Double, _ height: Double) {
            guard ElevationRaster.isHeight(height, inMetres: metresPerHeight) else { return }
            let place = backward(px, py)
            let column = (place.x - west) / grid.degreesPerColumn, row = (north - place.y) / grid.degreesPerRow
            guard column >= 0, row >= 0, column < Double(columnCount), row < Double(rowCount) else { return }
            let start = base ?? height * metresPerHeight
            base = start
            let x = Float((column - column.rounded(.down) - 0.5) * cellWidth), y = Float((row - row.rounded(.down) - 0.5) * cellHeight)
            let z = Float(height * metresPerHeight - start)
            added[Int(row) * columnCount + Int(column)] += Sums(1, x, y, x * x, x * y, y * y, z, x * z, y * z, 0, 0, 0, 0, 0, 0, 0)
        }
        switch file.contents {
        case let .pointCloud(url): try PointCloud.forEachGroundPoint(in: url, inside: fileArea, add)
        case let .text(points): for point in points { add(point.x, point.y, point.z) }
        case .tiff, .grid: break
        }
    }

    /// Puts a plane through the points around every place on the grid, the nearest counting most. Looks further where there are few.
    func fill(_ grid: inout TerrainGrid) {
        guard let baseHeight else { return }
        let columnCount = columns.count, rowCount = rows.count, width = Float(cellWidth), height = Float(cellHeight)
        cells.withUnsafeBufferPointer { cells in
            grid.fill(columns: columns, rows: rows) { gridColumn, gridRow in
                let column = gridColumn - columns.lowerBound, row = gridRow - rows.lowerBound
                for radius in [2, 4, 8, 16] {
                    var count: Float = 0, w: Float = 0, sx: Float = 0, sy: Float = 0, sxx: Float = 0, sxy: Float = 0, syy: Float = 0
                    var sz: Float = 0, sxz: Float = 0, syz: Float = 0
                    let spread = 2 / Float(radius * radius)
                    for r in max(row - radius, 0)...min(row + radius, rowCount - 1) {
                        for c in max(column - radius, 0)...min(column + radius, columnCount - 1) {
                            let s = cells[r * columnCount + c]
                            guard s[0] > 0 else { continue }
                            let steps = Float((r - row) * (r - row) + (c - column) * (c - column))
                            guard steps <= Float(radius * radius) + 1 else { continue }
                            let weight = exp(-steps * spread), dx = Float(c - column) * width, dy = Float(r - row) * height
                            count += s[0]
                            w += weight * s[0]
                            sx += weight * (s[1] + s[0] * dx)
                            sy += weight * (s[2] + s[0] * dy)
                            sxx += weight * (s[3] + 2 * dx * s[1] + s[0] * dx * dx)
                            sxy += weight * (s[4] + dx * s[2] + dy * s[1] + s[0] * dx * dy)
                            syy += weight * (s[5] + 2 * dy * s[2] + s[0] * dy * dy)
                            sz += weight * s[6]
                            sxz += weight * (s[7] + dx * s[6])
                            syz += weight * (s[8] + dy * s[6])
                        }
                    }
                    guard count >= 6 else { continue }
                    let mx = sx / w, my = sy / w, mz = sz / w
                    // A little stiffness keeps the plane from tipping over when all points lie on one side or in a row.
                    let stiffness = 0.02 * Float(radius * radius) * width * height
                    let a = sxx / w - mx * mx + stiffness, b = sxy / w - mx * my, d = syy / w - my * my + stiffness
                    let e = sxz / w - mx * mz, f = syz / w - my * mz, determinant = a * d - b * b
                    return Float(baseHeight) + mz - (mx * (d * e - b * f) + my * (a * f - b * e)) / determinant
                }
                return .nan // Water, or beyond the edge of the data.
            }
        }
    }
}
