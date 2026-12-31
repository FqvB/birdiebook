import CoreGraphics
import Foundation

/// Finds the edge of a bunker, lake or green in a satellite photo, starting from one place inside it.
///
/// Every pixel gets a level: how far the colour has to be allowed to differ from the starting place before a spreading
/// stain reaches that pixel. The outline at a level is the edge of everything that has been reached.
struct ColourOutline: Sendable {
    /// What is known about the size of each kind of shape, in metres and square metres.
    private struct Limits {
        let photoWidth: Double
        let area: ClosedRange<Double>
        /// Parts narrower than twice this are cut off, so that the outline does not leak along a path or a mown strip.
        let narrowestHalfWidth: Double
        let pointAccuracy: Double
        /// Evens out grain, mowing stripes and ripples.
        let blurRadius: Double
    }

    private static func limits(for kind: CourseShapeKind) -> Limits? {
        switch kind {
        case .bunker: Limits(photoWidth: 70, area: 6...2500, narrowestHalfWidth: 0.5, pointAccuracy: 0.25, blurRadius: 0.2)
        case .green: Limits(photoWidth: 100, area: 80...2000, narrowestHalfWidth: 3, pointAccuracy: 0.4, blurRadius: 0.4)
        case .water: Limits(photoWidth: 500, area: 40...120_000, narrowestHalfWidth: 2, pointAccuracy: 1, blurRadius: 0.6)
        default: nil
        }
    }

    static func canFind(_ kind: CourseShapeKind) -> Bool { limits(for: kind) != nil }

    /// The part of the ground to load a photo of.
    static func photoArea(for kind: CourseShapeKind, around place: GeographicPoint) -> SatelliteArea? {
        guard let limits = limits(for: kind) else { return nil }
        let half = limits.photoWidth / 2
        let projection = LocalMetreProjection(origin: place)
        return SatelliteArea(corners: CGRect(x: -half, y: -half, width: 2 * half, height: 2 * half).corners.map(projection.geographicPoint))
    }

    private static let levelCount = 80
    /// The levels that can be chosen by hand, and the one to start from when no edge stands out.
    static let choosableLevels = 5...(levelCount - 1)
    static let middleLevel = 22

    private let limits: Limits
    private let width: Int
    private let height: Int
    private let pixelsPerMetre: Double
    private let colours: [SIMD3<Float>]
    private let levels: [UInt8]
    private let start: Int
    private let projection: LocalMetreProjection
    /// Turns positions in pixels into metres on the ground.
    private let toGround: CGAffineTransform

    /// Nil when the photo cannot be read. This takes a moment, so it is not meant for the main thread.
    init?(kind: CourseShapeKind, start place: GeographicPoint, photo: SatelliteImage) {
        guard let limits = Self.limits(for: kind), let pixels = photo.pixels() else { return nil }
        self.limits = limits
        width = pixels.width
        height = pixels.height
        projection = LocalMetreProjection(origin: place)
        // Rows are counted from the top of the photo, but photo positions from the bottom.
        let toPixels = photo.transformFromGround(projection)
            .concatenating(CGAffineTransform(scaleX: pixels.scale, y: -pixels.scale))
            .concatenating(CGAffineTransform(translationX: 0, y: Double(pixels.height)))
        toGround = toPixels.inverted()
        pixelsPerMetre = hypot(toPixels.a, toPixels.b)

        let startPixel = CGPoint.zero.applying(toPixels)
        let column = Int(startPixel.x), row = Int(startPixel.y)
        guard (3..<width - 3).contains(column), (3..<height - 3).contains(row) else { return nil }
        start = row * width + column
        colours = Self.blurred(pixels.colours, width: width, height: height, radius: max(1, Int((limits.blurRadius * pixelsPerMetre).rounded())))
        levels = Self.levels(colours, width: width, height: height, start: start)
    }

    // MARK: Outlines

    /// The level with the sharpest edge and the most compact outline, because a leak makes an outline long and ragged.
    /// Nil when no outline has a likely size.
    func bestLevel() -> Int? {
        var best: (level: Int, score: Double)?
        var previousArea = 0
        for level in Self.choosableLevels {
            guard let region = region(at: level) else { continue }
            let area = region.reduce(0) { $0 + ($1 ? 1 : 0) }
            let squareMetres = Double(area) / (pixelsPerMetre * pixelsPerMetre)
            if squareMetres > limits.area.upperBound || touchesEdge(region) { break }
            guard squareMetres >= limits.area.lowerBound else { continue }
            if Double(area) < Double(previousArea) * 1.01 { continue }
            previousArea = area
            let outline = Polygon(points: Self.smoothed(Self.edge(of: region, width: width, height: height), radius: smoothingRadius))
            let length = outline.edges.reduce(0) { $0 + distanceBetween($1.start, $1.end) }
            let compactness = 4 * .pi * outline.area / (length * length) // 1 for a circle.
            let score = sharpness(ofEdgeOf: region) * compactness
            if score > (best?.score ?? 0) { best = (level, score) }
        }
        return best?.level
    }

    private var smoothingRadius: Int { max(1, Int((0.4 * pixelsPerMetre).rounded())) }

    func points(at level: Int) -> [GeographicPoint]? {
        guard let region = region(at: level) else { return nil }
        let edge = Self.smoothed(Self.edge(of: region, width: width, height: height), radius: smoothingRadius)
        let points = Self.simplified(edge, accuracy: limits.pointAccuracy * pixelsPerMetre)
        return points.count >= 3 ? points.map { projection.geographicPoint(fromMetres: $0.applying(toGround)) } : nil
    }

    /// Everything reached at a level, without narrow side branches and holes.
    private func region(at level: Int) -> [Bool]? {
        let reached = levels.map { $0 <= level }
        let radius = max(1, Int((limits.narrowestHalfWidth * pixelsPerMetre).rounded()))
        let core = withoutHoles(reached)
        let shrunk = resized(core, by: radius, growing: false)
        // The part around the start, or the nearest part when the start lies close to the edge.
        guard let seed = nearestPixel(to: start, in: shrunk, within: 3 * radius) else { return nil }
        let grown = resized(connectedPart(of: shrunk, containing: seed), by: radius, growing: true)
        return zip(grown, core).map { $0 && $1 }
    }

    private func touchesEdge(_ region: [Bool]) -> Bool {
        (0..<width).contains { region[$0] || region[(height - 1) * width + $0] }
            || (0..<height).contains { region[$0 * width] || region[$0 * width + width - 1] }
    }

    /// The average change of colour across the edge.
    private func sharpness(ofEdgeOf region: [Bool]) -> Double {
        let reach = max(2, Int((0.4 * pixelsPerMetre).rounded()))
        var sum = 0.0, count = 0.0
        for row in reach..<height - reach {
            for column in reach..<width - reach {
                let index = row * width + column
                guard region[index], !(region[index - 1] && region[index + 1] && region[index - width] && region[index + width]) else { continue }
                let across = Self.difference(colours[index - reach], colours[index + reach])
                let along = Self.difference(colours[index - reach * width], colours[index + reach * width])
                sum += Double(hypotf(across, along))
                count += 1
            }
        }
        return count > 0 ? sum / count : 0
    }

    // MARK: Colours

    /// Lightness counts for less than hue, because light and shade change it within one bunker.
    private static func difference(_ first: SIMD3<Float>, _ second: SIMD3<Float>) -> Float {
        let difference = (first - second) * SIMD3(0.7, 1, 1)
        return (difference * difference).sum().squareRoot()
    }

    private static func blurred(_ colours: [SIMD3<Float>], width: Int, height: Int, radius: Int) -> [SIMD3<Float>] {
        var result = colours
        for (step, lineStep, length, lineCount) in [(1, width, width, height), (width, 1, height, width)] {
            let source = result
            for line in 0..<lineCount {
                var sum = SIMD3<Float>.zero, count: Float = 0
                for position in 0..<min(radius, length) { sum += source[line * lineStep + position * step]; count += 1 }
                for position in 0..<length {
                    if position + radius < length { sum += source[line * lineStep + (position + radius) * step]; count += 1 }
                    if position - radius - 1 >= 0 { sum -= source[line * lineStep + (position - radius - 1) * step]; count -= 1 }
                    result[line * lineStep + position * step] = sum / count
                }
            }
        }
        return result
    }

    private static func levels(_ colours: [SIMD3<Float>], width: Int, height: Int, start: Int) -> [UInt8] {
        // The middle colour of a small square, so that one odd pixel does not decide.
        var startColour = SIMD3<Float>.zero
        for row in -2...2 { for column in -2...2 { startColour += colours[start + row * width + column] / 25 } }
        var levels = [UInt8](repeating: .max, count: colours.count)
        var waiting: [[Int]] = Array(repeating: [], count: levelCount)
        levels[start] = 0
        waiting[0] = [start]
        for level in 0..<levelCount {
            while let index = waiting[level].popLast() {
                let column = index % width
                for next in [column > 0 ? index - 1 : -1, column < width - 1 ? index + 1 : -1, index - width, index + width]
                where next >= 0 && next < colours.count && levels[next] == .max {
                    // The root gives finer levels to small differences, which is where a green ends and its surroundings begin.
                    let nextLevel = max(level, Int(10 * difference(colours[next], startColour).squareRoot()))
                    guard nextLevel < levelCount else { continue }
                    levels[next] = UInt8(nextLevel)
                    waiting[nextLevel].append(next)
                }
            }
        }
        return levels
    }

    // MARK: Regions

    private func resized(_ region: [Bool], by radius: Int, growing: Bool) -> [Bool] {
        Self.resized(region, width: width, height: height, by: radius, growing: growing)
    }

    /// Grows or shrinks a region by a number of pixels in every direction.
    static func resized(_ region: [Bool], width: Int, height: Int, by radius: Int, growing: Bool) -> [Bool] {
        // Squared distance to the nearest pixel of the other sort, first along the rows and then across them.
        let far = width + height
        var distances = [Int](repeating: far, count: region.count)
        for row in 0..<height {
            var last = far
            for column in 0..<width {
                last = region[row * width + column] == growing ? 0 : last + 1
                distances[row * width + column] = last
            }
            last = far
            for column in (0..<width).reversed() {
                last = region[row * width + column] == growing ? 0 : last + 1
                distances[row * width + column] = min(distances[row * width + column], last)
            }
        }
        var result = region
        for row in 0..<height {
            for column in 0..<width where region[row * width + column] != growing {
                for offset in max(-radius, -row)...min(radius, height - 1 - row) {
                    let distance = distances[(row + offset) * width + column]
                    if distance * distance + offset * offset <= radius * radius {
                        result[row * width + column] = growing
                        break
                    }
                }
            }
        }
        return result
    }

    private func withoutHoles(_ region: [Bool]) -> [Bool] {
        let outside = region.map { !$0 }
        var isOutside = [Bool](repeating: false, count: region.count)
        let border = (0..<width).flatMap { [$0, (height - 1) * width + $0] } + (0..<height).flatMap { [$0 * width, $0 * width + width - 1] }
        spread(from: border, in: outside, marking: &isOutside)
        return isOutside.map { !$0 }
    }

    private func connectedPart(of region: [Bool], containing seed: Int) -> [Bool] {
        var part = [Bool](repeating: false, count: region.count)
        spread(from: [seed], in: region, marking: &part)
        return part
    }

    private func spread(from seeds: [Int], in region: [Bool], marking marked: inout [Bool]) {
        var waiting: [Int] = []
        for seed in seeds where region[seed] && !marked[seed] { marked[seed] = true; waiting.append(seed) }
        while let index = waiting.popLast() {
            let column = index % width
            if column > 0, region[index - 1], !marked[index - 1] { marked[index - 1] = true; waiting.append(index - 1) }
            if column < width - 1, region[index + 1], !marked[index + 1] { marked[index + 1] = true; waiting.append(index + 1) }
            if index >= width, region[index - width], !marked[index - width] { marked[index - width] = true; waiting.append(index - width) }
            if index + width < region.count, region[index + width], !marked[index + width] { marked[index + width] = true; waiting.append(index + width) }
        }
    }

    private func nearestPixel(to index: Int, in region: [Bool], within reach: Int) -> Int? {
        let row = index / width, column = index % width
        var nearest: (index: Int, distance: Int)?
        for otherRow in max(0, row - reach)...min(height - 1, row + reach) {
            for otherColumn in max(0, column - reach)...min(width - 1, column + reach) where region[otherRow * width + otherColumn] {
                let distance = (otherRow - row) * (otherRow - row) + (otherColumn - column) * (otherColumn - column)
                if distance < nearest?.distance ?? .max { nearest = (otherRow * width + otherColumn, distance) }
            }
        }
        return nearest?.index
    }

    // MARK: Edges

    /// Walks once around a region along the sides of its pixels.
    static func edge(of region: [Bool], width: Int, height: Int) -> [CGPoint] {
        func isInside(_ column: Int, _ row: Int) -> Bool {
            (0..<width).contains(column) && (0..<height).contains(row) && region[row * width + column]
        }
        guard let first = region.firstIndex(of: true) else { return [] }
        let startCorner = (column: first % width, row: first / width)
        var corner = startCorner, direction = (column: 1, row: 0), points: [CGPoint] = []
        repeat {
            points.append(CGPoint(x: corner.column, y: corner.row))
            corner = (corner.column + direction.column, corner.row + direction.row)
            // The region stays on the right-hand side. Rows count downwards.
            func pixel(_ side: Int) -> Bool {
                let right = (column: -direction.row * side, row: direction.column * side)
                return isInside(corner.column + (direction.column + right.column - 1) / 2, corner.row + (direction.row + right.row - 1) / 2)
            }
            if !pixel(1) {
                direction = (-direction.row, direction.column)
            } else if pixel(-1) {
                direction = (direction.row, -direction.column)
            }
        } while corner != startCorner && points.count < 8 * (width + height) * 4
        return points
    }

    static func smoothed(_ points: [CGPoint], radius: Int) -> [CGPoint] {
        guard points.count > 2 * radius + 1 else { return points }
        return points.indices.map { index in
            var sum = CGPoint.zero
            for offset in -radius...radius {
                let point = points[(index + offset + points.count) % points.count]
                sum.x += point.x
                sum.y += point.y
            }
            return CGPoint(x: sum.x / Double(2 * radius + 1), y: sum.y / Double(2 * radius + 1))
        }
    }

    /// Leaves out points of a closed line that lie closer to it than the accuracy (Douglas-Peucker).
    static func simplified(_ points: [CGPoint], accuracy: Double) -> [CGPoint] {
        guard points.count > 3 else { return points }
        let opposite = points.indices.max { distanceBetween(points[0], points[$0]) < distanceBetween(points[0], points[$1]) }!
        let closed = points + [points[0]]
        var isKept = [Bool](repeating: false, count: closed.count)
        for index in [0, opposite] { isKept[index] = true }
        var spans = [(0, opposite), (opposite, closed.count - 1)]
        while let (first, last) = spans.popLast() {
            guard last > first + 1 else { continue }
            let line = Polyline(points: [closed[first], closed[last]])
            let farthest = (first + 1..<last).max { line.distance(to: closed[$0]) < line.distance(to: closed[$1]) }!
            guard line.distance(to: closed[farthest]) > accuracy else { continue }
            isKept[farthest] = true
            spans += [(first, farthest), (farthest, last)]
        }
        return points.indices.filter { isKept[$0] }.map { points[$0] }
    }
}
