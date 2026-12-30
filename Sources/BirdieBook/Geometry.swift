import CoreGraphics
import Foundation

/// Converts between degrees and metres east (x) and north (y) of an origin.
struct LocalMetreProjection {
    let origin: GeographicPoint
    private let metresPerDegreeOfLatitude: Double
    private let metresPerDegreeOfLongitude: Double

    init(origin: GeographicPoint) {
        self.origin = origin
        let latitudeInRadians = origin.latitude * .pi / 180
        metresPerDegreeOfLatitude = 111132.92 - 559.82 * cos(2 * latitudeInRadians) + 1.175 * cos(4 * latitudeInRadians)
        metresPerDegreeOfLongitude = 111412.84 * cos(latitudeInRadians) - 93.5 * cos(3 * latitudeInRadians)
    }

    func metres(from point: GeographicPoint) -> CGPoint {
        CGPoint(x: (point.longitude - origin.longitude) * metresPerDegreeOfLongitude,
                y: (point.latitude - origin.latitude) * metresPerDegreeOfLatitude)
    }

    func geographicPoint(fromMetres point: CGPoint) -> GeographicPoint {
        GeographicPoint(latitude: origin.latitude + point.y / metresPerDegreeOfLatitude,
                        longitude: origin.longitude + point.x / metresPerDegreeOfLongitude)
    }
}

func distanceBetween(_ first: CGPoint, _ second: CGPoint) -> Double {
    hypot(second.x - first.x, second.y - first.y)
}

func closestPoint(to point: CGPoint, onSegmentFrom start: CGPoint, to end: CGPoint) -> CGPoint {
    let direction = CGPoint(x: end.x - start.x, y: end.y - start.y)
    let lengthSquared = direction.x * direction.x + direction.y * direction.y
    guard lengthSquared > 0 else { return start }
    let projection = ((point.x - start.x) * direction.x + (point.y - start.y) * direction.y) / lengthSquared
    let fraction = min(max(projection, 0), 1)
    return CGPoint(x: start.x + fraction * direction.x, y: start.y + fraction * direction.y)
}

struct Polyline {
    var points: [CGPoint]

    func distance(to point: CGPoint) -> Double {
        zip(points, points.dropFirst())
            .map { distanceBetween(point, closestPoint(to: point, onSegmentFrom: $0, to: $1)) }
            .min() ?? .infinity
    }

    /// Length from a starting point to the end of the line, joining it at the nearest segment.
    func length(startingFrom start: CGPoint) -> Double? {
        let nearestSegment = points.indices.dropLast().min { first, second in
            distanceBetween(start, closestPoint(to: start, onSegmentFrom: points[first], to: points[first + 1]))
                < distanceBetween(start, closestPoint(to: start, onSegmentFrom: points[second], to: points[second + 1]))
        }
        guard let nearestSegment else { return nil }
        let path = [start] + points[(nearestSegment + 1)...]
        return zip(path, path.dropFirst()).map(distanceBetween).reduce(0, +)
    }
}

struct Polygon {
    var points: [CGPoint]

    var edges: [(start: CGPoint, end: CGPoint)] {
        points.indices.map { (points[$0], points[($0 + 1) % points.count]) }
    }

    private var signedArea: Double {
        edges.map { $0.start.x * $0.end.y - $0.end.x * $0.start.y }.reduce(0, +) / 2
    }

    var area: Double { abs(signedArea) }

    var centroid: CGPoint {
        guard area > 0.01, let anchor = points.first else { return points.first ?? .zero }
        var sum = CGPoint.zero
        for edge in edges {
            // Measured from the first point so that large coordinates do not cost precision.
            let start = CGPoint(x: edge.start.x - anchor.x, y: edge.start.y - anchor.y)
            let end = CGPoint(x: edge.end.x - anchor.x, y: edge.end.y - anchor.y)
            let cross = start.x * end.y - end.x * start.y
            sum.x += (start.x + end.x) * cross
            sum.y += (start.y + end.y) * cross
        }
        return CGPoint(x: anchor.x + sum.x / (6 * signedArea), y: anchor.y + sum.y / (6 * signedArea))
    }

    func contains(_ point: CGPoint) -> Bool {
        var isInside = false
        for (start, end) in edges where (start.y > point.y) != (end.y > point.y) {
            if point.x < (end.x - start.x) * (point.y - start.y) / (end.y - start.y) + start.x { isInside.toggle() }
        }
        return isInside
    }

    func distanceToEdge(from point: CGPoint) -> Double {
        edges.map { distanceBetween(point, closestPoint(to: point, onSegmentFrom: $0.start, to: $0.end)) }.min() ?? .infinity
    }

    /// Straight-line distance from a point to the nearest and farthest part of the edge.
    func nearestAndFarthestDistance(from point: CGPoint) -> (nearest: Double, farthest: Double) {
        (contains(point) ? 0 : distanceToEdge(from: point), points.map { distanceBetween(point, $0) }.max() ?? 0)
    }

    /// Distances from a point to every place where a ray from it crosses the edge. The direction has length 1.
    func crossingDistances(from point: CGPoint, direction: CGPoint) -> [Double] {
        edges.compactMap { start, end in
            let sideOfStart = direction.x * (start.y - point.y) - direction.y * (start.x - point.x)
            let sideOfEnd = direction.x * (end.y - point.y) - direction.y * (end.x - point.x)
            guard (sideOfStart > 0) != (sideOfEnd > 0) else { return nil }
            let fraction = sideOfStart / (sideOfStart - sideOfEnd)
            let crossing = CGPoint(x: start.x + fraction * (end.x - start.x), y: start.y + fraction * (end.y - start.y))
            let distance = (crossing.x - point.x) * direction.x + (crossing.y - point.y) * direction.y
            return distance >= 0 ? distance : nil
        }
    }

    /// Distances to where the line from a point through the centre enters and leaves the polygon.
    func frontMiddleBackDistances(from point: CGPoint) -> (front: Double, middle: Double, back: Double)? {
        let centre = centroid
        let distanceToCentre = distanceBetween(point, centre)
        guard distanceToCentre > 0.01 else { return nil }
        let direction = CGPoint(x: (centre.x - point.x) / distanceToCentre, y: (centre.y - point.y) / distanceToCentre)
        let crossings = (contains(point) ? [0] : []) + crossingDistances(from: point, direction: direction)
        guard let front = crossings.min(), let back = crossings.max() else { return nil }
        return (front, (front + back) / 2, back)
    }
}
