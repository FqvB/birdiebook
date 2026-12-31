import CoreGraphics
import Foundation

/// Finds the trees and woods beside the holes in LiDAR data: everything that stands high above the ground and is not a building.
///
/// Point clouds usually say which points are plants. Where they do not, and in surface models (DSM), roofs are told apart
/// from trees by their shape: a roof is smooth and a crown is not.
struct TreeFinder {
    struct Result {
        /// By hole number. Trees between two holes belong to both, as the same shape.
        var shapes: [Int: [CourseShape]] = [:]
        /// Holes that none of the files reach.
        var holesWithoutData: [Int] = []
        var report = TerrainImport.Report()

        /// In words, for the person who chose the files.
        func summary(treeCount: Int, woodsCount: Int) -> String {
            var lines: [String] = []
            if treeCount + woodsCount > 0 {
                lines.append("Added \(treeCount == 1 ? "1 tree" : "\(treeCount) trees") and \(woodsCount == 1 ? "1 wood" : "\(woodsCount) woods"). "
                    + "Check them against the satellite image, because the data can be some years old. Undo takes them all away again.")
            } else if report.usedCount > 0 {
                lines.append("No new trees found beside the holes. If you chose a terrain model (DTM), it only has the bare ground: choose a point cloud or a surface model (DSM) instead.")
            }
            if !holesWithoutData.isEmpty {
                lines.append("The files do not reach \(holesWithoutData.count == 1 ? "hole" : "holes") \(holesWithoutData.map(String.init).joined(separator: ", ")).")
            }
            var problems = report
            problems.usedCount = 0
            if report.usedCount == 0 || !report.elsewhere.isEmpty || !report.failures.isEmpty { lines.append(problems.summary) }
            return lines.joined(separator: "\n\n")
        }
    }

    private struct Problem: LocalizedError { let errorDescription: String? }

    /// Metres. Lower plants do not matter for a shot, and are often reeds or hedges.
    private static let lowestTree: Float = 3
    /// Metres. Birds and clouds are measured too.
    private static let highestTree: Float = 80
    /// How far the heights around a place differ from their middle one, in metres. Less than this is a roof.
    private static let leastCrownRoughness: Float = 0.2
    private static let smallestCrownArea = 5
    /// Metres. Narrower than twice this is a row of trees, not a wood.
    private static let woodsHalfWidth = 10
    private static let smallestWoodsArea = 1500
    private static let smallestClearingArea = 150

    static func run(_ urls: [URL], for course: GolfCourse, terrain: Terrain?, progress: @escaping (String) -> Void) throws -> Result {
        guard let courseArea = try TerrainImport.checkedArea(of: course) else {
            throw Problem(errorDescription: "Draw the holes or import them first. BirdieBook then knows where to look for trees.")
        }
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("BirdieBook-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: work) }
        var result = Result()
        progress("Looking at the files…")
        let place = GeographicPoint(latitude: courseArea.midY, longitude: courseArea.midX)
        var canopy = Canopy(area: courseArea, terrain: terrain)
        let clearPlaces = course.holes.flatMap { hole in hole.shapes.filter { [.fairway, .green, .tee].contains($0.kind) }.flatMap(\.points) }
        let urls = TerrainImport.elevationFiles(in: urls, unpackingInto: work, report: &result.report)
        var coveredHoles: Set<Int> = []
        for (index, url) in urls.enumerated() {
            progress("Reading \(url.lastPathComponent) (\(index + 1) of \(urls.count))…")
            do {
                let file = try ElevationFile(url)
                guard let system = file.system ?? CoordinateSystem.likelySystem(forFileCovering: file.bounds, near: place),
                      let toFile = LocalMapping(over: courseArea, { system.position(of: GeographicPoint(latitude: $0.y, longitude: $0.x)) }),
                      file.bounds.intersects(TerrainImport.boundingArea(of: courseArea, through: toFile)) else {
                    result.report.elsewhere.append(file.name)
                    continue
                }
                try canopy.add(file, system: system, toFile: toFile, metresPerHeight: file.metresPerHeight ?? system.metresPerUnit ?? 1,
                               clearPlaces: clearPlaces)
                result.report.usedCount += 1
                for hole in course.holes where hole.firstShape(ofKind: .centreline)?.points.contains(where: {
                    file.bounds.contains(system.position(of: $0))
                }) == true { coveredHoles.insert(hole.number) }
            } catch {
                result.report.failures.append((url.lastPathComponent, error.localizedDescription))
            }
        }
        guard result.report.usedCount > 0 else { return result }
        progress("Finding the trees…")
        let shapes = shapes(in: canopy.heights(), grid: canopy.grid, course: course)
        result.shapes = OpenStreetMapImport.shapes(shapes, beside: course.holes, projection: canopy.grid.projection)
        result.holesWithoutData = course.holes.filter { $0.firstShape(ofKind: .centreline) != nil && !coveredHoles.contains($0.number) }.map(\.number)
        return result
    }

    // MARK: Shapes

    /// - Parameter heights: metres above the ground, one per square metre. Zero where nothing grows.
    private static func shapes(in heights: [Float], grid: MetreGrid, course: GolfCourse) -> [CourseShape] {
        let width = grid.width, height = grid.height
        func resized(_ region: [Bool], by radius: Int, growing: Bool) -> [Bool] {
            ColourOutline.resized(region, width: width, height: height, by: radius, growing: growing)
        }
        func closed(_ region: [Bool], by radius: Int) -> [Bool] { resized(resized(region, by: radius, growing: true), by: radius, growing: false) }
        func opened(_ region: [Bool], by radius: Int) -> [Bool] { resized(resized(region, by: radius, growing: false), by: radius, growing: true) }

        // What has been drawn is kept, and not found a second time. The data can also be older than the course.
        let shapes = course.holes.flatMap(\.shapes)
        var isTaken = [Bool](repeating: false, count: heights.count), isFairway = isTaken
        for shape in shapes where shape.kind == .tree { grid.mark(shape.points[0], radius: shape.treeCrownRadius + 1, in: &isTaken) }
        for shape in shapes where shape.kind == .woods { grid.mark(shape.points, in: &isTaken) }
        isTaken = resized(isTaken, by: 2, growing: true)
        for shape in shapes where [.green, .bunker, .tee].contains(shape.kind) { grid.mark(shape.points, in: &isTaken) }
        for shape in shapes where shape.kind == .fairway { grid.mark(shape.points, in: &isFairway) }

        let isTall = opened(closed(heights.map { $0 > lowestTree }, by: 1), by: 1)
        let isTree = isTall.indices.map { isTall[$0] && !isTaken[$0] }

        // Woods: trees close together, over a wide area.
        let isDense = closed(isTree, by: 4)
        var isWoods = opened(isDense.indices.map { isDense[$0] && !isTaken[$0] && !isFairway[$0] }, by: woodsHalfWidth)
        for clearing in parts(of: isWoods.map { !$0 }, width: width) where clearing.count < smallestClearingArea {
            for index in clearing { isWoods[index] = true }
        }
        var found: [CourseShape] = []
        for part in parts(of: isWoods, width: width) {
            guard part.count >= smallestWoodsArea else {
                for index in part { isWoods[index] = false }
                continue
            }
            let outline = outline(of: part, width: width, height: height)
            if outline.count >= 3 { found.append(CourseShape(kind: .woods, points: outline.map(grid.geographicPoint))) }
        }

        // Single trees: every place belongs to the top that is reached by always going to the highest place nearby.
        let nearWoods = resized(isWoods, by: 3, growing: true)
        // Whole crowns are looked at, so that the rim of a tree that is already drawn does not become another tree.
        let single = isTall.indices.map { isTall[$0] && !nearWoods[$0] }
        let smooth = blurred(heights.indices.map { single[$0] ? max(heights[$0], lowestTree) : 0 }, width: width, height: height)
        var next = Array(heights.indices)
        for row in 2..<height - 2 {
            for column in 2..<width - 2 where single[row * width + column] {
                var best = row * width + column
                for other in (row - 2...row + 2).flatMap({ r in (column - 2...column + 2).map { r * width + $0 } })
                where single[other] && (smooth[other], other) > (smooth[best], best) { best = other }
                next[row * width + column] = best
            }
        }
        var crowns: [Int: (count: Int, x: Int, y: Int, taken: Int)] = [:]
        for index in next.indices where single[index] {
            var top = index
            while next[top] != top { top = next[top] }
            next[index] = top // Shortens the way for the places that come after it.
            let crown = crowns[top] ?? (0, 0, 0, 0)
            crowns[top] = (crown.count + 1, crown.x + index % width, crown.y + index / width, crown.taken + (isTaken[index] ? 1 : 0))
        }
        for (_, crown) in crowns.sorted(by: { $0.key < $1.key }) where crown.count >= smallestCrownArea && crown.taken * 3 < crown.count {
            let middle = CGPoint(x: Double(crown.x) / Double(crown.count) + 0.5, y: Double(crown.y) / Double(crown.count) + 0.5)
            var tree = CourseShape(kind: .tree, points: [grid.geographicPoint(middle)])
            let diameter = 2 * (Double(crown.count) / .pi).squareRoot()
            tree.treeDiameter = (min(max(diameter, CourseEditor.treeDiameters.lowerBound), CourseEditor.treeDiameters.upperBound) * 10).rounded() / 10
            found.append(tree)
        }
        return found
    }

    /// Splits a region into the parts that hang together.
    private static func parts(of region: [Bool], width: Int) -> [[Int]] {
        var isWaiting = region, parts: [[Int]] = []
        for start in region.indices where isWaiting[start] {
            isWaiting[start] = false
            var part = [start], position = 0
            while position < part.count {
                let index = part[position], column = index % width
                position += 1
                for other in [column > 0 ? index - 1 : -1, column < width - 1 ? index + 1 : -1, index - width, index + width]
                where other >= 0 && other < region.count && isWaiting[other] {
                    isWaiting[other] = false
                    part.append(other)
                }
            }
            parts.append(part)
        }
        return parts
    }

    /// The edge of a wood. A shape has no holes, so each clearing is joined to the outside by a cut of one metre.
    private static func outline(of part: [Int], width: Int, height: Int) -> [CGPoint] {
        let columns = part.map { $0 % width }, rows = part.map { $0 / width }
        let left = columns.min()! - 1, top = rows.min()! - 1
        let partWidth = columns.max()! - left + 2, partHeight = rows.max()! - top + 2
        var region = [Bool](repeating: false, count: partWidth * partHeight)
        for (column, row) in zip(columns, rows) { region[(row - top) * partWidth + column - left] = true }
        // The first part is the outside, because it holds the first corner.
        for clearing in parts(of: region.map { !$0 }, width: partWidth).dropFirst() {
            var index = clearing.min()! - partWidth
            while region[index] { region[index] = false; index -= partWidth }
        }
        let edge = ColourOutline.edge(of: region, width: partWidth, height: partHeight)
        return ColourOutline.simplified(ColourOutline.smoothed(edge, radius: 2), accuracy: 1.5).map { CGPoint(x: $0.x + Double(left), y: $0.y + Double(top)) }
    }

    /// Takes the unevenness out of a crown, so that it has one top.
    private static func blurred(_ values: [Float], width: Int, height: Int) -> [Float] {
        var result = values
        for step in [1, width] {
            let source = result
            for index in 2 * step..<max(source.count - 2 * step, 2 * step) {
                result[index] = 0.4 * source[index] + 0.24 * (source[index - step] + source[index + step]) + 0.06 * (source[index - 2 * step] + source[index + 2 * step])
            }
        }
        return result
    }

    /// Takes out what is as smooth as a roof.
    fileprivate static func withoutRoofs(_ heights: [Float], grid: MetreGrid) -> [Float] {
        let width = grid.width, height = grid.height
        var roughness = [Float](repeating: 0, count: heights.count), result = heights
        var near = [Float](repeating: 0, count: 9)
        for row in 1..<height - 1 {
            for column in 1..<width - 1 {
                let index = row * width + column
                for i in 0..<9 { near[i] = heights[index + (i / 3 - 1) * width + i % 3 - 1] }
                near.sort()
                roughness[index] = abs(heights[index] - near[4])
            }
        }
        for row in 0..<height {
            for column in 0..<width where heights[row * width + column] > 0 {
                var sum: Float = 0
                for r in max(row - 2, 0)...min(row + 2, height - 1) {
                    for c in max(column - 2, 0)...min(column + 2, width - 1) { sum += roughness[r * width + c] }
                }
                if sum / 25 < leastCrownRoughness { result[row * width + column] = 0 }
            }
        }
        return result
    }

    fileprivate static func isTreeHeight(_ height: Float) -> Bool { height > 0 && height < highestTree }
}

/// Squares of one metre over the course. Columns count from the west and rows from the north.
struct MetreGrid {
    let projection: LocalMetreProjection
    let width: Int
    let height: Int

    init(area: CGRect) {
        projection = LocalMetreProjection(origin: GeographicPoint(latitude: area.maxY, longitude: area.minX))
        let corner = projection.metres(from: GeographicPoint(latitude: area.minY, longitude: area.maxX))
        width = max(Int(corner.x), 8)
        height = max(Int(-corner.y), 8)
    }

    func position(of point: GeographicPoint) -> CGPoint {
        let metres = projection.metres(from: point)
        return CGPoint(x: metres.x, y: -metres.y)
    }

    func geographicPoint(_ position: CGPoint) -> GeographicPoint { projection.geographicPoint(fromMetres: CGPoint(x: position.x, y: -position.y)) }

    func index(of point: GeographicPoint) -> Int? {
        let position = position(of: point)
        guard position.x >= 0, position.y >= 0, position.x < Double(width), position.y < Double(height) else { return nil }
        return Int(position.y) * width + Int(position.x)
    }

    fileprivate func mark(_ corners: [GeographicPoint], in region: inout [Bool]) {
        let polygon = Polygon(points: corners.map(position))
        for row in 0..<height {
            let y = Double(row) + 0.5
            let crossings = polygon.edges.compactMap { start, end in
                (start.y > y) != (end.y > y) ? (end.x - start.x) * (y - start.y) / (end.y - start.y) + start.x : nil
            }.sorted()
            for pair in stride(from: 0, to: crossings.count - 1, by: 2) {
                let first = max(Int((crossings[pair] - 0.5).rounded(.up)), 0), last = min(Int((crossings[pair + 1] - 0.5).rounded(.down)), width - 1)
                if first <= last { for column in first...last { region[row * width + column] = true } }
            }
        }
    }

    fileprivate func mark(_ middle: GeographicPoint, radius: Double, in region: inout [Bool]) {
        let middle = position(of: middle)
        let rows = max(Int(middle.y - radius), 0)..<max(min(Int(middle.y + radius) + 1, height), max(Int(middle.y - radius), 0))
        let columns = max(Int(middle.x - radius), 0)..<max(min(Int(middle.x + radius) + 1, width), max(Int(middle.x - radius), 0))
        for row in rows {
            for column in columns where hypot(Double(column) + 0.5 - middle.x, Double(row) + 0.5 - middle.y) <= radius { region[row * width + column] = true }
        }
    }
}

/// How high things stand above the ground, gathered from all files.
private struct Canopy {
    let grid: MetreGrid
    private let area: CGRect
    private let terrain: Terrain?
    /// The highest point of what the files call plants, and of what they do not name.
    private var plants: [Float]
    private var unnamed: [Float]
    private var groundSums: [Float]
    private var groundCounts: [Float]
    /// Metres above the ground, from surface models.
    private var modelled: [Float]

    private struct Problem: LocalizedError { let errorDescription: String? }

    init(area: CGRect, terrain: Terrain?) {
        self.area = area
        self.terrain = terrain
        grid = MetreGrid(area: area)
        let count = grid.width * grid.height
        plants = Array(repeating: -.infinity, count: count)
        unnamed = plants
        groundSums = Array(repeating: 0, count: count)
        groundCounts = groundSums
        modelled = groundSums
    }

    mutating func add(_ file: ElevationFile, system: CoordinateSystem, toFile: LocalMapping, metresPerHeight: Double, clearPlaces: [GeographicPoint]) throws {
        switch file.contents {
        case let .pointCloud(url): try addPoints(of: url, system: system, toFile: toFile, metresPerHeight: metresPerHeight)
        case let .tiff(tiff):
            if let raster = try tiff.raster(covering: TerrainImport.boundingArea(of: area, through: toFile)) {
                try addSurface(raster, system: system, toFile: toFile, metresPerHeight: metresPerHeight, clearPlaces: clearPlaces)
            }
        case let .grid(raster): try addSurface(raster, system: system, toFile: toFile, metresPerHeight: metresPerHeight, clearPlaces: clearPlaces)
        case .text: throw Problem(errorDescription: "Its points are not sorted into ground and trees. Use LAS or LAZ, or a surface model (DSM).")
        }
    }

    private mutating func addPoints(of url: URL, system: CoordinateSystem, toFile: LocalMapping, metresPerHeight: Double) throws {
        let fileArea = TerrainImport.boundingArea(of: area, through: toFile), middle = GeographicPoint(latitude: area.midY, longitude: area.midX)
        guard let backward = LocalMapping(over: fileArea, { position in
            system.geographicPoint(at: position, near: middle).map { CGPoint(x: $0.longitude, y: $0.latitude) }
        }) else { return }
        var filePlants = [Float](repeating: -.infinity, count: plants.count), fileUnnamed = filePlants
        var sums = groundSums, counts = groundCounts, plantCount = 0, groundCount = 0, pointCount = 0
        let grid = grid
        try PointCloud.forEachPoint(in: url, inside: fileArea) { x, y, height, kind in
            guard ElevationRaster.isHeight(height, inMetres: metresPerHeight) else { return }
            let place = backward(x, y)
            guard let index = grid.index(of: GeographicPoint(latitude: place.y, longitude: place.x)) else { return }
            let metres = Float(height * metresPerHeight)
            pointCount += 1
            switch kind {
            case 2, 8:
                sums[index] += metres
                counts[index] += 1
                groundCount += 1
            case 4, 5:
                filePlants[index] = max(filePlants[index], metres)
                plantCount += 1
            case 0, 1: fileUnnamed[index] = max(fileUnnamed[index], metres)
            default: break // Buildings, water, wires, bridges and errors. Low plants do not matter.
            }
        }
        guard groundCount > 0 || terrain != nil || pointCount == 0 else {
            throw Problem(errorDescription: "Its points are not sorted into ground and trees. Add the terrain of the course first, or download a classified point cloud.")
        }
        (groundSums, groundCounts) = (sums, counts)
        // Many agencies only name the ground and leave trees among the rest.
        if plantCount * 1000 > pointCount {
            for index in plants.indices { plants[index] = max(plants[index], filePlants[index]) }
        } else {
            for index in unnamed.indices { unnamed[index] = max(unnamed[index], fileUnnamed[index]) }
        }
    }

    private mutating func addSurface(_ raster: ElevationRaster, system: CoordinateSystem, toFile: LocalMapping, metresPerHeight: Double,
                                     clearPlaces: [GeographicPoint]) throws {
        guard let terrain else {
            throw Problem(errorDescription: "To find trees in a surface model (DSM), BirdieBook compares it with the bare ground. Add the terrain of the course first.")
        }
        guard raster.columnWidth * (system.metresPerUnit ?? TerrainImport.metresPerDegree(at: area.midY).latitude) < 2.5 else {
            throw Problem(errorDescription: "Its heights are too far apart to see single trees. Look for 1 m or finer.")
        }
        func rise(at point: GeographicPoint) -> Float? {
            let position = toFile(point.longitude, point.latitude), top = raster.height(x: position.x, y: position.y)
            guard ElevationRaster.isHeight(Double(top), inMetres: metresPerHeight), let ground = terrain.elevation(at: point) else { return nil }
            return Float(Double(top) * metresPerHeight - ground)
        }
        // The two can count from a different sea level. Where the course is mown, they should be the same.
        let clearRises = clearPlaces.compactMap(rise).sorted()
        let difference = clearRises.count >= 5 ? clearRises[clearRises.count / 2] : 0
        for index in modelled.indices {
            let place = grid.geographicPoint(CGPoint(x: Double(index % grid.width) + 0.5, y: Double(index / grid.width) + 0.5))
            if let rise = rise(at: place), TreeFinder.isTreeHeight(rise - difference) { modelled[index] = max(modelled[index], rise - difference) }
        }
    }

    /// Metres above the ground, without buildings.
    func heights() -> [Float] {
        var ground = groundCounts.indices.map { groundCounts[$0] > 0 ? groundSums[$0] / groundCounts[$0] : Float.nan }
        if groundCounts.contains(where: { $0 > 0 }) {
            ground = Self.withoutGaps(ground, width: grid.width, height: grid.height)
        } else if let terrain {
            ground = ground.indices.map { index in
                let place = grid.geographicPoint(CGPoint(x: Double(index % grid.width) + 0.5, y: Double(index / grid.width) + 0.5))
                return terrain.elevation(at: place).map(Float.init) ?? .nan
            }
        }
        func rises(_ tops: [Float]) -> [Float] {
            tops.indices.map { index in
                let rise = tops[index] - ground[index]
                return TreeFinder.isTreeHeight(rise) ? rise : 0 // Also when one of the two is missing.
            }
        }
        let named = rises(plants), others = TreeFinder.withoutRoofs(rises(unnamed), grid: grid), surface = TreeFinder.withoutRoofs(modelled, grid: grid)
        return named.indices.map { max(named[$0], others[$0], surface[$0]) }
    }

    /// Fills the ground under trees and buildings from ever larger squares around it.
    private static func withoutGaps(_ values: [Float], width: Int, height: Int) -> [Float] {
        guard width > 1 || height > 1, values.contains(where: \.isNaN) else { return values }
        let halfWidth = (width + 1) / 2, halfHeight = (height + 1) / 2
        var sums = [Float](repeating: 0, count: halfWidth * halfHeight), counts = sums
        for index in values.indices where !values[index].isNaN {
            let half = index / width / 2 * halfWidth + index % width / 2
            sums[half] += values[index]
            counts[half] += 1
        }
        let coarse = withoutGaps(sums.indices.map { counts[$0] > 0 ? sums[$0] / counts[$0] : .nan }, width: halfWidth, height: halfHeight)
        return values.indices.map { index in
            guard values[index].isNaN else { return values[index] }
            // Between the four nearest squares.
            let column = (Float(index % width) - 0.5) / 2, row = (Float(index / width) - 0.5) / 2
            let left = min(max(Int(column.rounded(.down)), 0), halfWidth - 1), top = min(max(Int(row.rounded(.down)), 0), halfHeight - 1)
            let right = min(left + 1, halfWidth - 1), bottom = min(top + 1, halfHeight - 1)
            let across = min(max(column - Float(left), 0), 1), down = min(max(row - Float(top), 0), 1)
            let above = coarse[top * halfWidth + left] * (1 - across) + coarse[top * halfWidth + right] * across
            let below = coarse[bottom * halfWidth + left] * (1 - across) + coarse[bottom * halfWidth + right] * across
            return above * (1 - down) + below * down
        }
    }
}
