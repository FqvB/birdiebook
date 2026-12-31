import Foundation

struct GeographicPoint: Codable, Hashable {
    var latitude: Double
    var longitude: Double
}

enum CourseShapeKind: String, Codable {
    case tee, centreline, fairway, green, bunker, water, target, tree, woods
    /// The landing spots of the planned shots. The first shot starts at my tee, which is not repeated here.
    case shotPlan
    /// A straight line between two points, for a distance the player wants to know.
    case measurement

    var isSinglePoint: Bool { self == .target || self == .tree }
    var isPolygon: Bool { self != .centreline && self != .shotPlan && self != .measurement && !isSinglePoint }
    /// Surroundings can reach far beyond the hole, so they do not decide what the map and the page show.
    var isSurroundings: Bool { self == .water || self == .tree || self == .woods }
    var minimumPointCount: Int { isPolygon ? 3 : (self == .centreline || self == .measurement ? 2 : 1) }
    /// Drawing a new one of these replaces the old one.
    var isLimitedToOnePerHole: Bool { self == .centreline || self == .green }
    /// The course itself, which can only be changed in course editing. The rest is how a player plans to play it.
    var belongsToCourse: Bool { self != .target && self != .shotPlan && self != .measurement }
}

struct CourseShape: Codable, Identifiable {
    var id = UUID()
    var kind: CourseShapeKind
    /// Polygons are stored open: the last point is not a repeat of the first.
    var points: [GeographicPoint]
    var label = ""

    /// Which way to play the hole a shot plan describes. Nil, as in older course files, means the first.
    var playOption: Int?
    /// The width of a tree in metres. Nil means that only its position is known.
    var treeDiameter: Double?

    static let typicalTreeDiameter = 6.0
    var treeCrownRadius: Double { (treeDiameter ?? Self.typicalTreeDiameter) / 2 }
}

struct GolfHole: Codable {
    var number: Int
    var par = 4
    var notes = ""
    var myTee: GeographicPoint?
    var shapes: [CourseShape] = []

    var shotPlans: [CourseShape] {
        shapes.filter { $0.kind == .shotPlan }.sorted { ($0.playOption ?? 0) < ($1.playOption ?? 0) }
    }

    func firstShape(ofKind kind: CourseShapeKind) -> CourseShape? {
        shapes.first { $0.kind == kind }
    }
}

struct GolfCourse: Codable {
    var holes: [GolfHole]
    /// Where the map opens before anything has been drawn.
    var startingLocation: GeographicPoint?
    /// Nil, as in older course files, means yes.
    private var printsCompassSetting: Bool?
    var printsCompass: Bool {
        get { printsCompassSetting ?? true }
        set { printsCompassSetting = newValue }
    }
    /// Nil, as in older course files, means no.
    private var printsSatelliteImagesSetting: Bool?
    var printsSatelliteImages: Bool {
        get { printsSatelliteImagesSetting ?? false }
        set { printsSatelliteImagesSetting = newValue }
    }
    /// The release of Esri's world map whose satellite photo is shown and printed. Nil, as in older course files, means Apple Maps.
    var esriRelease: Int?
    /// Whom to name for the satellite images on the printed pages, if there are any.
    var satelliteCredit: String? { printsSatelliteImages ? (esriRelease == nil ? "Apple Maps" : EsriImagery.credit) : nil }
    /// Nil, as in older course files, means yes.
    private var printsMeasurementsSetting: Bool?
    var printsMeasurements: Bool {
        get { printsMeasurementsSetting ?? true }
        set { printsMeasurementsSetting = newValue }
    }

    /// A hole with only what belongs on its pages.
    func printedVersion(of hole: GolfHole) -> GolfHole {
        var hole = hole
        if !printsMeasurements { hole.shapes.removeAll { $0.kind == .measurement } }
        return hole
    }

    init(holeCount: Int, startingLocation: GeographicPoint? = nil) {
        holes = (1...holeCount).map { GolfHole(number: $0) }
        self.startingLocation = startingLocation
    }
}

extension GolfCourse {
    init(importingGeoJSONFrom url: URL) throws {
        let root = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
        guard let features = root?["features"] as? [[String: Any]] else {
            throw CourseError(errorDescription: "\(url.lastPathComponent) is not a GeoJSON feature collection.")
        }
        let highestHoleNumber = features.compactMap { ($0["properties"] as? [String: Any])?["hole"] as? Int }.max() ?? 0
        guard (1...99).contains(highestHoleNumber) else {
            throw CourseError(errorDescription: "\(url.lastPathComponent) has no numbered holes.")
        }
        self.init(holeCount: highestHoleNumber)
        /// Water listed under several holes shares one id, so that moving a point moves it on all of them.
        var shapeIDs: [String: UUID] = [:]
        for (featureIndex, feature) in features.enumerated() {
            let properties = feature["properties"] as? [String: Any]
            let geometry = feature["geometry"] as? [String: Any]
            guard let holeNumber = properties?["hole"] as? Int, (1...highestHoleNumber).contains(holeNumber),
                  let kindName = properties?["kind"] as? String,
                  let kind = kindName == "hole" ? .centreline : CourseShapeKind(rawValue: kindName),
                  let coordinates = (geometry?["coordinates"] as? [[Double]])
                    ?? (geometry?["coordinates"] as? [[[Double]]])?.first,
                  coordinates.allSatisfy({ $0.count >= 2 })
            else {
                throw CourseError(errorDescription: "Feature \(featureIndex) in \(url.lastPathComponent) is not understood.")
            }
            var points = coordinates.map { GeographicPoint(latitude: $0[1], longitude: $0[0]) }
            if kind.isPolygon, points.count > 1, points.first == points.last { points.removeLast() }

            var shape = CourseShape(kind: kind, points: points)
            if kind == .water, let mapIdentifier = properties?["osm_way"] as? String {
                shape.id = shapeIDs[mapIdentifier] ?? shape.id
                shapeIDs[mapIdentifier] = shape.id
            }
            holes[holeNumber - 1].shapes.append(shape)
            if kind == .centreline {
                holes[holeNumber - 1].myTee = points.first
                holes[holeNumber - 1].par = properties?["par"] as? Int ?? 4
            }
        }
    }
}
