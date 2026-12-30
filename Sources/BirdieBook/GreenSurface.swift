import CoreGraphics
import Foundation

/// The smoothed ground of a green and 5 m around it, on a grid turned so that the approach direction points up.
/// Positions are in metres from the middle of the green: x to the right, y away from the player.
struct GreenSurface {
    static let nodeSpacing = 0.5
    private static let shownDistanceAroundGreen = 5.0
    /// Extra ground beyond what is shown, so that smoothing has neighbours at the edge.
    private static let smoothingPadding = 3.0
    private static let smoothingDistance = 1.0

    let outline: Polygon
    let columnCount: Int
    let rowCount: Int
    private let projection: LocalMetreProjection
    private let orientation: PageOrientation
    private let gridOrigin: CGPoint
    private var heights: [Double?]
    private(set) var isShown: [Bool]

    /// Depth along the approach direction and width across it.
    var bounds: CGRect { boundingBox(of: outline.points) }

    /// Nil when the hole has no green.
    init?(hole: GolfHole, terrain: Terrain?) {
        guard let green = hole.firstShape(ofKind: .green) else { return nil }
        let roughProjection = LocalMetreProjection(origin: green.points[0])
        let middle = Polygon(points: green.points.map(roughProjection.metres)).centroid
        let projection = LocalMetreProjection(origin: roughProjection.geographicPoint(fromMetres: middle))

        // The approach comes from the last bend at least 30 m short of the green, otherwise from the tee.
        let centreline = hole.firstShape(ofKind: .centreline)?.points.map(projection.metres) ?? []
        let approachStart = centreline.dropFirst().last { distanceBetween($0, .zero) >= 30 }
            ?? hole.myTee.map(projection.metres) ?? centreline.first ?? CGPoint(x: 0, y: -1)
        let orientation = PageOrientation(from: approachStart, towards: .zero)
        let outline = Polygon(points: green.points.map { orientation.rotated(projection.metres(from: $0)) })

        let padding = Self.shownDistanceAroundGreen + Self.smoothingPadding
        let area = boundingBox(of: outline.points).insetBy(dx: -padding, dy: -padding)
        let columnCount = Int((area.width / Self.nodeSpacing).rounded(.up)) + 1
        let rowCount = Int((area.height / Self.nodeSpacing).rounded(.up)) + 1
        self.projection = projection
        self.orientation = orientation
        self.outline = outline
        self.columnCount = columnCount
        self.rowCount = rowCount
        gridOrigin = area.origin
        heights = Array(repeating: nil, count: columnCount * rowCount)
        isShown = Array(repeating: false, count: columnCount * rowCount)

        guard let terrain else { return }
        for row in 0..<rowCount {
            for column in 0..<columnCount {
                heights[row * columnCount + column] = terrain.elevation(at: geographicPoint(at: position(column, row)))
            }
        }
        smoothHeights()
        for row in 1..<(rowCount - 1) {
            for column in 1..<(columnCount - 1) where gradient(column, row) != nil {
                let node = position(column, row)
                isShown[row * columnCount + column] = outline.contains(node)
                    || outline.distanceToEdge(from: node) <= Self.shownDistanceAroundGreen
            }
        }
    }

    func position(_ column: Int, _ row: Int) -> CGPoint {
        CGPoint(x: gridOrigin.x + Double(column) * Self.nodeSpacing, y: gridOrigin.y + Double(row) * Self.nodeSpacing)
    }

    var north: CGPoint { orientation.rotated(CGPoint(x: 0, y: 1)) }

    func position(of point: GeographicPoint) -> CGPoint { orientation.rotated(projection.metres(from: point)) }

    private func geographicPoint(at position: CGPoint) -> GeographicPoint {
        projection.geographicPoint(fromMetres: orientation.unrotated(position))
    }

    func height(_ column: Int, _ row: Int) -> Double? { heights[row * columnCount + column] }
    func isShown(_ column: Int, _ row: Int) -> Bool { isShown[row * columnCount + column] }

    /// Gaussian smoothing along rows and then columns. Gaps stay gaps and do not affect their neighbours.
    private mutating func smoothHeights() {
        let deviation = Self.smoothingDistance / Self.nodeSpacing
        let radius = Int(3 * deviation)
        let weights = (-radius...radius).map { exp(-Double($0 * $0) / (2 * deviation * deviation)) }
        for (columnStep, rowStep) in [(1, 0), (0, 1)] {
            let original = heights
            for row in 0..<rowCount {
                for column in 0..<columnCount where original[row * columnCount + column] != nil {
                    var weightedSum = 0.0, weightSum = 0.0
                    for offset in -radius...radius {
                        let otherColumn = column + offset * columnStep, otherRow = row + offset * rowStep
                        guard (0..<columnCount).contains(otherColumn), (0..<rowCount).contains(otherRow),
                              let height = original[otherRow * columnCount + otherColumn] else { continue }
                        weightedSum += height * weights[offset + radius]
                        weightSum += weights[offset + radius]
                    }
                    heights[row * columnCount + column] = weightedSum / weightSum
                }
            }
        }
    }

    /// Rise per metre to the right and away from the player. It points uphill.
    private func gradient(_ column: Int, _ row: Int) -> CGPoint? {
        guard height(column, row) != nil,
              let left = height(column - 1, row), let right = height(column + 1, row),
              let below = height(column, row - 1), let above = height(column, row + 1) else { return nil }
        return CGPoint(x: (right - left) / (2 * Self.nodeSpacing), y: (above - below) / (2 * Self.nodeSpacing))
    }

    func slopePercent(_ column: Int, _ row: Int) -> Double? {
        gradient(column, row).map { 100 * hypot($0.x, $0.y) }
    }

    /// Smoothed height anywhere on the grid.
    private func height(at position: CGPoint) -> Double? {
        let column = (position.x - gridOrigin.x) / Self.nodeSpacing, row = (position.y - gridOrigin.y) / Self.nodeSpacing
        let left = Int(column), bottom = Int(row)
        guard column >= 0, row >= 0, left + 1 < columnCount, bottom + 1 < rowCount,
              let bottomLeft = height(left, bottom), let bottomRight = height(left + 1, bottom),
              let topLeft = height(left, bottom + 1), let topRight = height(left + 1, bottom + 1) else { return nil }
        let across = column - Double(left), up = row - Double(bottom)
        return (bottomLeft * (1 - across) + bottomRight * across) * (1 - up) + (topLeft * (1 - across) + topRight * across) * up
    }

    /// Downhill arrows every 2 m, left out where the ground is flatter than 0.5 %.
    /// Each arrow is checked: one that would not end lower than it starts is counted instead of returned.
    func downhillArrows() -> (arrows: [(start: CGPoint, end: CGPoint)], rejectedCount: Int) {
        let step = Int(2 / Self.nodeSpacing), halfLength = 0.65
        var arrows: [(start: CGPoint, end: CGPoint)] = [], rejectedCount = 0
        for row in stride(from: 0, to: rowCount, by: step) {
            for column in stride(from: 0, to: columnCount, by: step) where isShown(column, row) {
                guard let uphill = gradient(column, row) else { continue }
                let steepness = hypot(uphill.x, uphill.y)
                guard steepness >= 0.005 else { continue }
                let middle = position(column, row)
                let offset = CGPoint(x: -uphill.x / steepness * halfLength, y: -uphill.y / steepness * halfLength)
                let start = CGPoint(x: middle.x - offset.x, y: middle.y - offset.y)
                let end = CGPoint(x: middle.x + offset.x, y: middle.y + offset.y)
                if let startHeight = height(at: start), let endHeight = height(at: end), endHeight < startHeight {
                    arrows.append((start, end))
                } else {
                    rejectedCount += 1
                }
            }
        }
        return (arrows, rejectedCount)
    }

    /// Contour pieces found with marching squares. `level` counts steps of 10 cm.
    func contourSegments() -> [(level: Int, start: CGPoint, end: CGPoint)] {
        var segments: [(level: Int, start: CGPoint, end: CGPoint)] = []
        for row in 0..<(rowCount - 1) {
            for column in 0..<(columnCount - 1) {
                let corners = [(column, row), (column + 1, row), (column + 1, row + 1), (column, row + 1)]
                let cornerHeights = corners.compactMap { height($0.0, $0.1) }
                guard corners.allSatisfy({ isShown($0.0, $0.1) }), cornerHeights.count == 4,
                      let lowest = cornerHeights.min(), let highest = cornerHeights.max() else { continue }
                let firstLevel = Int((lowest * 10).rounded(.up)), lastLevel = Int((highest * 10).rounded(.down))
                guard firstLevel <= lastLevel else { continue }
                for level in firstLevel...lastLevel {
                    let levelHeight = Double(level) / 10
                    var crossings: [CGPoint] = []
                    for side in 0..<4 {
                        let next = (side + 1) % 4
                        let startHeight = cornerHeights[side], endHeight = cornerHeights[next]
                        guard (startHeight >= levelHeight) != (endHeight >= levelHeight) else { continue }
                        let fraction = (levelHeight - startHeight) / (endHeight - startHeight)
                        let start = position(corners[side].0, corners[side].1), end = position(corners[next].0, corners[next].1)
                        crossings.append(CGPoint(x: start.x + fraction * (end.x - start.x), y: start.y + fraction * (end.y - start.y)))
                    }
                    // Two crossings make one line, and four, in a saddle, make two.
                    for index in stride(from: 0, to: crossings.count - 1, by: 2) {
                        segments.append((level, crossings[index], crossings[index + 1]))
                    }
                }
            }
        }
        return segments
    }

    /// The highest and lowest smoothed points on the green itself. Nil when any of the green has no terrain.
    func highestAndLowest() -> (highest: (position: CGPoint, height: Double), lowest: (position: CGPoint, height: Double))? {
        var nodes: [(position: CGPoint, height: Double)] = []
        for row in 0..<rowCount {
            for column in 0..<columnCount where outline.contains(position(column, row)) {
                guard isShown(column, row), let height = height(column, row) else { return nil }
                nodes.append((position(column, row), height))
            }
        }
        guard let highest = nodes.max(by: { $0.height < $1.height }),
              let lowest = nodes.min(by: { $0.height < $1.height }) else { return nil }
        return (highest, lowest)
    }

    static func printHighestAndLowestPoint(of hole: GolfHole, terrain: Terrain) {
        guard let surface = GreenSurface(hole: hole, terrain: terrain), let points = surface.highestAndLowest() else {
            print("Green \(hole.number): no terrain data")
            return
        }
        for (name, point) in [("highest", points.highest), ("lowest", points.lowest)] {
            let location = surface.geographicPoint(at: point.position)
            print(String(format: "Green %d %@ point: %.2f m at %.6f, %.6f", hole.number, name, point.height,
                         location.latitude, location.longitude))
        }
        let arrows = surface.downhillArrows()
        print("Green \(hole.number) arrows: \(arrows.arrows.count) run downhill, \(arrows.rejectedCount) did not and were left out")
    }
}
