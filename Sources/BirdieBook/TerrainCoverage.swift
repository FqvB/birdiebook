import CoreGraphics
import Foundation

/// An imported file: its name and the square of ground it covers, in the units of its map grid.
struct TerrainTile: Codable {
    var name: String
    var systemCode: Int
    var bounds: CGRect

    private static func url(in folder: CourseFolder) -> URL { folder.url.appendingPathComponent("terrain_tiles.json") }

    static func load(from folder: CourseFolder) -> [TerrainTile] {
        (try? JSONDecoder().decode([TerrainTile].self, from: Data(contentsOf: url(in: folder)))) ?? []
    }

    static func save(_ tiles: [TerrainTile], to folder: CourseFolder) throws {
        try JSONEncoder().encode(tiles).write(to: url(in: folder), options: .atomic)
    }
}

/// Which tiles the course needs, which of them are there, and which greens have heights.
struct TerrainCoverage {
    struct Tile: Identifiable {
        let id: String
        /// What the file is called, or probably is called when it is missing.
        let name: String?
        let corners: [GeographicPoint]
        /// The middle in the units of the map grid, to find a missing tile on the website it comes from.
        let middle: String
        let holes: [Int]
        let isImported: Bool
    }

    /// The tiles under the course, and imported ones beside it.
    private(set) var tiles: [Tile] = []
    private(set) var greensWithHeights: [Int] = []
    private(set) var greensWithoutHeights: [Int] = []
    var missingTiles: [Tile] { tiles.filter { !$0.isImported } }

    init(course: GolfCourse, terrain: Terrain?, imported: [TerrainTile]) {
        for hole in course.holes {
            guard let green = hole.firstShape(ofKind: .green) else { continue }
            if let terrain, Self.ground(of: green, around: 5).allSatisfy({ terrain.elevation(at: $0) != nil }) {
                greensWithHeights.append(hole.number)
            } else {
                greensWithoutHeights.append(hole.number)
            }
        }
        let needed: [(Int, [GeographicPoint])] = course.holes.map { hole in
            let shapes = hole.shapes.filter { !$0.kind.isSurroundings }
            return (hole.number, shapes.flatMap { Self.ground(of: $0, around: $0.kind == .green ? 5 : 0) } + (hole.myTee.map { [$0] } ?? []))
        }
        guard let start = needed.first(where: { !$0.1.isEmpty })?.1.first, let layout = TileLayout(imported),
              let system = CoordinateSystem(code: layout.systemCode) else { return }

        var holes: [TileLayout.Cell: Set<Int>] = [:], cellsWithGaps: Set<TileLayout.Cell> = []
        for (number, points) in needed {
            for point in points {
                let cell = layout.cell(at: system.position(of: point))
                holes[cell, default: []].insert(number)
                if terrain?.elevation(at: point) == nil { cellsWithGaps.insert(cell) }
            }
        }
        let importedCells = Dictionary(layout.tiles.map { (layout.cell(at: CGPoint(x: $0.bounds.midX, y: $0.bounds.midY)), $0.name) }) { first, _ in first }
        for cell in Set(holes.keys).union(importedCells.keys).sorted(by: { ($1.row, $0.column) < ($0.row, $1.column) }) {
            let area = layout.area(of: cell)
            let corners = [CGPoint(x: area.minX, y: area.minY), CGPoint(x: area.maxX, y: area.minY), CGPoint(x: area.maxX, y: area.maxY), CGPoint(x: area.minX, y: area.maxY)]
                .compactMap { system.geographicPoint(at: $0, near: start) }
            guard corners.count == 4 else { continue }
            // Older courses have terrain without a list of the files it came from.
            let isImported = importedCells[cell] != nil || !cellsWithGaps.contains(cell)
            let digits = system.metresPerUnit == nil ? 4 : 0
            tiles.append(Tile(id: "\(cell.column) \(cell.row)", name: importedCells[cell] ?? layout.expectedName(of: cell), corners: corners,
                              middle: String(format: "%.\(digits)f, %.\(digits)f", area.midX, area.midY),
                              holes: (holes[cell] ?? []).sorted(), isImported: isImported))
        }
    }

    /// Points no more than 10 m apart along the outline, and at a distance around it.
    private static func ground(of shape: CourseShape, around distance: Double) -> [GeographicPoint] {
        guard let origin = shape.points.first else { return [] }
        let projection = LocalMetreProjection(origin: origin), points = shape.points.map(projection.metres)
        let ends = shape.kind.isPolygon ? Array(points.dropFirst()) + [points[0]] : Array(points.dropFirst())
        var line = Array(points.suffix(1))
        for (start, end) in zip(points, ends) {
            for part in stride(from: 0.0, to: 1.0, by: 10 / max(distanceBetween(start, end), 10)) {
                line.append(CGPoint(x: start.x + (end.x - start.x) * part, y: start.y + (end.y - start.y) * part))
            }
        }
        let offsets = distance == 0 ? [CGPoint.zero]
            : [CGPoint(x: distance, y: 0), CGPoint(x: -distance, y: 0), CGPoint(x: 0, y: distance), CGPoint(x: 0, y: -distance)]
        return line.flatMap { point in offsets.map { projection.geographicPoint(fromMetres: CGPoint(x: point.x + $0.x, y: point.y + $0.y)) } }
    }
}

/// The regular squares that a mapping agency cuts its data into, worked out from the tiles that are there.
struct TileLayout {
    struct Cell: Hashable { var column: Int, row: Int }

    let systemCode: Int
    /// The tiles of the most common size. A file of another size comes from another source.
    let tiles: [TerrainTile]
    private let origin: CGPoint
    private let size: CGSize

    init?(_ imported: [TerrainTile]) {
        // Tiles often reach a little over their edge, and point clouds end at their last point, so sizes are rounded to usual ones.
        func usualSize(_ size: Double) -> Double {
            [100, 125, 200, 250, 500, 625, 1000, 1250, 1500, 2000, 2500, 3000, 4000, 5000, 6250, 7500, 10000, 20000, 25000, 50000].first { abs(size - $0) <= $0 * 0.03 } ?? size
        }
        let groups = Dictionary(grouping: imported) { "\($0.systemCode) \(usualSize($0.bounds.width)) \(usualSize($0.bounds.height))" }
        guard let (_, tiles) = groups.max(by: { ($0.value.count, $1.key) < ($1.value.count, $0.key) }), let first = tiles.first else { return nil }
        self.tiles = tiles
        systemCode = first.systemCode
        size = CGSize(width: usualSize(first.bounds.width), height: usualSize(first.bounds.height))
        /// The layout usually counts from zero. Where it does not, it counts from the first tile.
        func start(_ middle: Double, _ size: Double) -> Double {
            let edge = middle - size / 2
            let step = [size, size / 2, 100, 10, 1].first { size >= $0 && abs(remainder(edge, $0)) <= size * 0.02 }
            return step.map { (edge / $0).rounded() * $0 } ?? edge
        }
        origin = CGPoint(x: start(first.bounds.midX, size.width), y: start(first.bounds.midY, size.height))
    }

    func cell(at position: CGPoint) -> Cell {
        Cell(column: Int(((position.x - origin.x) / size.width).rounded(.down)), row: Int(((position.y - origin.y) / size.height).rounded(.down)))
    }

    func area(of cell: Cell) -> CGRect {
        CGRect(x: origin.x + Double(cell.column) * size.width, y: origin.y + Double(cell.row) * size.height, width: size.width, height: size.height)
    }

    /// Agencies number their tiles by place, so the name of a missing one follows from the others. Nil when the names show no such pattern.
    func expectedName(of cell: Cell) -> String? {
        let named = tiles.map { tile in
            (cell: self.cell(at: CGPoint(x: tile.bounds.midX, y: tile.bounds.midY)), parts: Self.numbersAndText(in: (tile.name as NSString).deletingPathExtension))
        }
        guard let first = named.first, named.allSatisfy({ $0.parts.count == first.parts.count }) else { return nil }
        var result = "", followsColumn = false, followsRow = false
        for index in first.parts.indices {
            let values = named.map { $0.parts[index] }
            guard Int(values[0]) != nil else {
                // Text that differs between tiles follows some other system.
                guard values.allSatisfy({ $0 == values[0] }) else { return nil }
                result += values[0]
                continue
            }
            guard let number = expectedNumber(values, cells: named.map(\.cell), at: cell, &followsColumn, &followsRow) else { return nil }
            result += number
        }
        return followsColumn && followsRow ? result : nil
    }

    /// One number in the name: the same in all, a place along one side, or two such places written together.
    private func expectedNumber(_ values: [String], cells: [Cell], at cell: Cell, _ followsColumn: inout Bool, _ followsRow: inout Bool) -> String? {
        let length = values[0].count
        if values.allSatisfy({ $0.count == length }), length >= 4, length % 2 == 0 {
            let halves = [values.map { String($0.prefix(length / 2)) }, values.map { String($0.suffix(length / 2)) }]
            let matches = halves.map { place($0, cells: cells, at: cell) }
            if let first = matches[0], let second = matches[1], first.isColumn != second.isColumn {
                (followsColumn, followsRow) = (true, true)
                return first.text + second.text
            }
        }
        if let match = place(values, cells: cells, at: cell) {
            if match.isColumn { followsColumn = true } else { followsRow = true }
            return match.text
        }
        return values.allSatisfy { $0 == values[0] } ? values[0] : nil
    }

    private func place(_ values: [String], cells: [Cell], at cell: Cell) -> (text: String, isColumn: Bool)? {
        let numbers = values.compactMap(Int.init)
        guard numbers.count == values.count, values[0].count >= 2 else { return nil }
        for isColumn in [true, false] {
            let steps = cells.map { isColumn ? $0.column : $0.row }, step = isColumn ? cell.column : cell.row
            let start = isColumn ? origin.x : origin.y, length = isColumn ? size.width : size.height
            for unit in [1.0, 10, 100, 1000, 10000] where length.truncatingRemainder(dividingBy: unit) == 0 {
                for edge in [0.0, 1] {
                    // The number is the coordinate of an edge itself, or counts along with it from elsewhere.
                    func coordinate(_ step: Int) -> Int { Int(((start + (Double(step) + edge) * length) / unit).rounded()) }
                    let isCoordinate = zip(numbers, steps).allSatisfy { $0 == coordinate($1) }
                    let countsAlong = Set(steps).count > 1 && zip(numbers, steps).allSatisfy { $0 - numbers[0] == coordinate($1) - coordinate(steps[0]) }
                    guard isCoordinate || countsAlong else { continue }
                    let number = numbers[0] + coordinate(step) - coordinate(steps[0])
                    guard number >= 0 else { return nil }
                    let digits = String(number)
                    return (String(repeating: "0", count: max(values[0].count - digits.count, 0)) + digits, isColumn)
                }
            }
        }
        return nil
    }

    private static func numbersAndText(in name: String) -> [String] {
        var parts: [String] = []
        for character in name {
            if let last = parts.last?.last, (last.isASCII && last.isNumber) == (character.isASCII && character.isNumber) {
                parts[parts.count - 1].append(character)
            } else {
                parts.append(String(character))
            }
        }
        return parts
    }
}
