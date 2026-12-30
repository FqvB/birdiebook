import CoreGraphics
import Foundation

/// Everything measured on a hole, in metres. Values are nil when a shape they need is missing.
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

    /// How far a shot has to carry. The real carry adds 1 m for each metre uphill and takes off 1 m for each metre downhill.
    struct Carry {
        let flat: Double
        let real: Double?
    }

    struct Shot {
        let start: CGPoint
        let end: CGPoint
        let carry: Carry
        /// What it takes to clear each hazard on the line. The carry is nil when the shot lands in the hazard.
        let hazards: [(name: String, carryToClear: Carry?)]
    }

    let projection: LocalMetreProjection
    let shots: [Shot]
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
        shots = Self.shots(of: hole, hazards: self.hazards, projection: projection, terrain: terrain)
        targets = hole.shapes.filter { $0.kind == .target }.map { shape in
            let position = projection.metres(from: shape.points[0])
            return Target(label: shape.label, position: position, green: green?.frontMiddleBackDistances(from: position),
                          elevationChangeToGreen: elevationChangeToGreen(from: shape.points[0]))
        }
        hasTerrain = terrain != nil
        elevationChangeFromTeeToGreen = elevationChangeToGreen(from: hole.myTee)
    }

    private static func shots(of hole: GolfHole, hazards: [Hazard], projection: LocalMetreProjection, terrain: Terrain?) -> [Shot] {
        guard let myTee = hole.myTee, let shotPlan = hole.firstShape(ofKind: .shotPlan) else { return [] }
        let spots = ([myTee] + shotPlan.points).map(projection.metres)
        func elevation(at position: CGPoint) -> Double? { terrain?.elevation(at: projection.geographicPoint(fromMetres: position)) }

        return zip(spots, spots.dropFirst()).compactMap { start, end in
            let length = distanceBetween(start, end)
            guard length > 0.01 else { return nil }
            let direction = CGPoint(x: (end.x - start.x) / length, y: (end.y - start.y) / length)
            func carry(_ distance: Double) -> Carry {
                let landing = CGPoint(x: start.x + direction.x * distance, y: start.y + direction.y * distance)
                guard let startHeight = elevation(at: start), let landingHeight = elevation(at: landing) else {
                    return Carry(flat: distance, real: nil)
                }
                return Carry(flat: distance, real: distance + landingHeight - startHeight)
            }
            let crossedHazards = hazards.compactMap { hazard -> (name: String, carryToClear: Carry?)? in
                if hazard.polygon.contains(end) { return (hazard.name, nil) }
                let farEdge = hazard.polygon.crossingDistances(from: start, direction: direction).filter { $0 < length }.max()
                return farEdge.map { (hazard.name, carry($0)) }
            }
            return Shot(start: start, end: end, carry: carry(length), hazards: crossedHazards)
        }
    }
}

/// The size of the green seen from where it is approached. Approximate, because it depends on how the outline was drawn.
struct GreenSize {
    let length: Double
    let width: Double

    init?(of hole: GolfHole) {
        guard let bounds = GreenSurface(hole: hole, terrain: nil)?.bounds else { return nil }
        length = bounds.height
        width = bounds.width
    }

    var text: String { String(format: "≈ %.0f × %.0f m", length, width) }
}

extension CourseShape {
    /// From the first point to the last, along every point between them.
    var length: Double {
        let positions = points.map(LocalMetreProjection(origin: points[0]).metres)
        return zip(positions, positions.dropFirst()).reduce(0) { $0 + distanceBetween($1.0, $1.1) }
    }
}
