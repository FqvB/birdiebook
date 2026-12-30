import Foundation

struct GeographicPoint: Codable, Equatable {
    var latitude: Double
    var longitude: Double
}

enum CourseShapeKind: String, Codable {
    case tee, centreline, fairway, green, bunker, water, target

    var isPolygon: Bool { self != .centreline && self != .target }
    var minimumPointCount: Int { self == .target ? 1 : (self == .centreline ? 2 : 3) }
    /// A hole has a single centreline and a single green, so drawing a new one replaces the old one.
    var isLimitedToOnePerHole: Bool { self == .centreline || self == .green }
}

struct CourseShape: Codable, Identifiable {
    var id = UUID()
    var kind: CourseShapeKind
    /// Polygons are stored open: the last point is not a repeat of the first.
    var points: [GeographicPoint]
    var label = ""
}

struct GolfHole: Codable {
    var number: Int
    var par = 4
    var notes = ""
    var myTee: GeographicPoint?
    var shapes: [CourseShape] = []

    func firstShape(ofKind kind: CourseShapeKind) -> CourseShape? {
        shapes.first { $0.kind == kind }
    }
}

struct GolfCourse: Codable {
    var holes: [GolfHole] = (1...18).map { GolfHole(number: $0) }
}

/// Reads and writes course.json in the current directory, which is the package folder under `swift run`.
enum CourseFile {
    static let folder = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    static let courseURL = folder.appendingPathComponent("course.json")
    static let importURL = folder.appendingPathComponent("millennium_holes.geojson")

    static func loadOrImport() throws -> GolfCourse {
        if FileManager.default.fileExists(atPath: courseURL.path) {
            let course = try JSONDecoder().decode(GolfCourse.self, from: Data(contentsOf: courseURL))
            guard course.holes.map(\.number) == Array(1...18) else {
                throw ImportError(errorDescription: "course.json does not contain holes 1 to 18 in order.")
            }
            return course
        }
        let importedCourse = try importGeoJSON(from: importURL)
        try save(importedCourse)
        return importedCourse
    }

    static func save(_ course: GolfCourse) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(course).write(to: courseURL, options: .atomic)
    }

    struct ImportError: LocalizedError {
        var errorDescription: String?
    }

    private static func importGeoJSON(from url: URL) throws -> GolfCourse {
        let root = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
        guard let features = root?["features"] as? [[String: Any]] else {
            throw ImportError(errorDescription: "\(url.lastPathComponent) is not a GeoJSON feature collection.")
        }
        var course = GolfCourse()
        /// Water listed under several holes shares one id, so that moving a point moves it on all of them.
        var shapeIDs: [String: UUID] = [:]
        for (featureIndex, feature) in features.enumerated() {
            let properties = feature["properties"] as? [String: Any]
            let geometry = feature["geometry"] as? [String: Any]
            guard let holeNumber = properties?["hole"] as? Int, (1...18).contains(holeNumber),
                  let kindName = properties?["kind"] as? String,
                  let kind = kindName == "hole" ? .centreline : CourseShapeKind(rawValue: kindName),
                  let coordinates = (geometry?["coordinates"] as? [[Double]])
                    ?? (geometry?["coordinates"] as? [[[Double]]])?.first,
                  coordinates.allSatisfy({ $0.count >= 2 })
            else {
                throw ImportError(errorDescription: "Feature \(featureIndex) in \(url.lastPathComponent) is not understood.")
            }
            var points = coordinates.map { GeographicPoint(latitude: $0[1], longitude: $0[0]) }
            if kind.isPolygon, points.count > 1, points.first == points.last { points.removeLast() }

            var shape = CourseShape(kind: kind, points: points)
            if kind == .water, let mapIdentifier = properties?["osm_way"] as? String {
                shape.id = shapeIDs[mapIdentifier] ?? shape.id
                shapeIDs[mapIdentifier] = shape.id
            }
            course.holes[holeNumber - 1].shapes.append(shape)
            if kind == .centreline {
                course.holes[holeNumber - 1].myTee = points.first
                course.holes[holeNumber - 1].par = properties?["par"] as? Int ?? 4
            }
        }
        return course
    }
}
