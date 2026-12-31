import CoreGraphics
import Foundation

/// Finds a course in OpenStreetMap and turns its holes, greens, tees, fairways, bunkers and water into shapes.
enum OpenStreetMapImport {
    private static let searchRadius = 2500.0
    private static let treeDistanceFromCentreline = 60.0
    private static let treeSpacingInRows = 7.0

    private struct Response: Decodable {
        let elements: [Element]
    }

    private struct Element: Decodable {
        struct Position: Decodable { let lat, lon: Double }
        struct Member: Decodable {
            let role: String?
            let geometry: [Position]?
        }
        let tags: [String: String]?
        /// The position of a single point, such as a tree.
        let lat, lon: Double?
        let geometry: [Position]?
        let members: [Member]?

        /// The lines of a way, or the joined outer edges of a relation.
        var lines: [[GeographicPoint]] {
            func points(_ positions: [Position]) -> [GeographicPoint] {
                positions.map { GeographicPoint(latitude: $0.lat, longitude: $0.lon) }
            }
            if let geometry { return [points(geometry)] }
            var pieces = (members ?? []).filter { $0.role != "inner" }.compactMap(\.geometry).map(points).filter { $0.count > 1 }
            var joinedLines: [[GeographicPoint]] = []
            while var line = pieces.popLast() {
                while line.first != line.last,
                      let nextIndex = pieces.firstIndex(where: { $0.first == line.last || $0.last == line.last }) {
                    let next = pieces.remove(at: nextIndex)
                    line += (next.first == line.last ? next : next.reversed()).dropFirst()
                }
                joinedLines.append(line)
            }
            return joinedLines
        }

        var polygons: [[GeographicPoint]] {
            lines.filter { $0.count >= 4 && $0.first == $0.last }.map { Array($0.dropLast()) }
        }

        var shapeKind: CourseShapeKind? {
            switch tags?["golf"] {
            case "tee": .tee
            case "fairway": .fairway
            case "green": .green
            case "bunker": .bunker
            case "water_hazard", "lateral_water_hazard": .water
            default: tags?["natural"] == "water" ? .water : nil
            }
        }
    }

    private struct HoleLine {
        let number: Int
        let par: Int?
        var points: [GeographicPoint]
        var line: Polyline
    }

    /// Returns holes 1 to `holeCount`. Holes that are not in OpenStreetMap stay empty.
    static func holes(ofCourseNamed courseName: String, near location: GeographicPoint, holeCount: Int) async throws -> [GolfHole] {
        let elements = try await download(near: location)
        let projection = LocalMetreProjection(origin: location)
        func metrePolygon(_ points: [GeographicPoint]) -> Polygon { Polygon(points: points.map(projection.metres)) }

        var polygons: [(kind: CourseShapeKind, points: [GeographicPoint], polygon: Polygon)] = []
        for element in elements {
            guard let kind = element.shapeKind else { continue }
            polygons += element.polygons.map { (kind, $0, metrePolygon($0)) }
        }
        let greens = polygons.filter { $0.kind == .green }

        var allHoleLines: [HoleLine] = []
        for element in elements where element.tags?["golf"] == "hole" {
            guard let number = element.tags?["ref"].flatMap(Int.init), var points = element.lines.first, points.count >= 2 else { continue }
            // Hole lines should run from tee to green, but some are drawn the other way round.
            func distanceToGreen(_ point: GeographicPoint) -> Double {
                greens.map { $0.polygon.nearestAndFarthestDistance(from: projection.metres(from: point)).nearest }.min() ?? 0
            }
            if distanceToGreen(points[0]) == 0, distanceToGreen(points[points.count - 1]) > 30 { points.reverse() }
            allHoleLines.append(HoleLine(number: number, par: element.tags?["par"].flatMap(Int.init), points: points,
                                         line: Polyline(points: points.map(projection.metres))))
        }

        let courses = elements.filter { $0.tags?["leisure"] == "golf_course" }.map { element in
            (matchingWordCount: distinctiveWords(in: courseName).intersection(distinctiveWords(in: element.tags?["name"] ?? "")).count,
             boundary: element.polygons.map(metrePolygon))
        }
        let chosenHoleLines = chooseHoles(from: allHoleLines, courses: courses, holeCount: holeCount)

        var holes = (1...holeCount).map { GolfHole(number: $0) }
        for (number, holeLine) in chosenHoleLines {
            holes[number - 1].par = holeLine.par ?? 4
            holes[number - 1].myTee = holeLine.points[0]
            holes[number - 1].shapes = [CourseShape(kind: .centreline, points: holeLine.points)]
            let end = holeLine.line.points[holeLine.line.points.count - 1]
            func distanceFromEnd(_ green: Polygon) -> Double { green.nearestAndFarthestDistance(from: end).nearest }
            if let green = greens.min(by: { distanceFromEnd($0.polygon) < distanceFromEnd($1.polygon) }),
               distanceFromEnd(green.polygon) < 40 {
                holes[number - 1].shapes.append(CourseShape(kind: .green, points: green.points))
            }
        }
        for (kind, points, polygon) in polygons where kind != .green {
            let shape = CourseShape(kind: kind, points: points)
            if kind == .water {
                // The same shape goes on every hole it lies beside, so that editing it changes all of them.
                for (number, holeLine) in chosenHoleLines
                where polygon.points.contains(where: { holeLine.line.distance(to: $0) < 50 })
                    || holeLine.line.points.contains(where: polygon.contains) {
                    holes[number - 1].shapes.append(shape)
                }
            } else {
                // Compared with every hole nearby, so that a neighbouring course keeps its own bunkers.
                let middle = polygon.centroid
                guard let nearest = allHoleLines.min(by: { $0.line.distance(to: middle) < $1.line.distance(to: middle) }),
                      nearest.line.distance(to: middle) < 60,
                      let chosen = chosenHoleLines[nearest.number], chosen.points == nearest.points else { continue }
                holes[nearest.number - 1].shapes.append(shape)
            }
        }
        for (number, trees) in trees(in: elements, beside: chosenHoleLines.mapValues(\.line), projection: projection) {
            holes[number - 1].shapes += trees
        }
        return holes
    }

    /// Trees for a course that already has its hole lines, by hole number.
    static func trees(for holes: [GolfHole]) async throws -> [Int: [CourseShape]] {
        let centrelines = holes.compactMap { hole in hole.firstShape(ofKind: .centreline).map { (hole.number, $0.points) } }
        let points = centrelines.flatMap(\.1)
        guard !points.isEmpty else { return [:] }
        let middle = GeographicPoint(latitude: points.map(\.latitude).reduce(0, +) / Double(points.count),
                                     longitude: points.map(\.longitude).reduce(0, +) / Double(points.count))
        let projection = LocalMetreProjection(origin: middle)
        let lines = Dictionary(uniqueKeysWithValues: centrelines.map { ($0.0, Polyline(points: $0.1.map(projection.metres))) })
        return trees(in: try await download(near: middle), beside: lines, projection: projection)
    }

    private static func trees(in elements: [Element], beside lines: [Int: Polyline],
                              projection: LocalMetreProjection) -> [Int: [CourseShape]] {
        var shapes: [CourseShape] = []
        for element in elements {
            switch element.tags?["natural"] ?? element.tags?["landuse"] {
            case "tree":
                guard let latitude = element.lat, let longitude = element.lon else { continue }
                shapes.append(CourseShape(kind: .tree, points: [GeographicPoint(latitude: latitude, longitude: longitude)]))
            case "tree_row":
                for (start, end) in element.lines.flatMap({ zip($0, $0.dropFirst()) }) {
                    let length = distanceBetween(projection.metres(from: start), projection.metres(from: end))
                    let treeCount = max(1, Int(length / treeSpacingInRows))
                    shapes += (0..<treeCount).map { index in
                        let fraction = (Double(index) + 0.5) / Double(treeCount)
                        return CourseShape(kind: .tree, points: [GeographicPoint(
                            latitude: start.latitude + fraction * (end.latitude - start.latitude),
                            longitude: start.longitude + fraction * (end.longitude - start.longitude))])
                    }
                }
            case "wood", "forest":
                shapes += element.polygons.map { CourseShape(kind: .woods, points: $0) }
            default:
                continue
            }
        }
        return Self.shapes(shapes, beside: lines, projection: projection)
    }

    static func shapes(_ shapes: [CourseShape], beside holes: [GolfHole], projection: LocalMetreProjection) -> [Int: [CourseShape]] {
        let lines = holes.compactMap { hole in
            hole.firstShape(ofKind: .centreline).map { (hole.number, Polyline(points: $0.points.map(projection.metres))) }
        }
        return Self.shapes(shapes, beside: Dictionary(uniqueKeysWithValues: lines), projection: projection)
    }

    /// Trees between two holes belong to both, as the same shape.
    private static func shapes(_ shapes: [CourseShape], beside lines: [Int: Polyline], projection: LocalMetreProjection) -> [Int: [CourseShape]] {
        lines.mapValues { line in
            shapes.filter { shape in
                let points = shape.points.map(projection.metres)
                return points.contains { line.distance(to: $0) < treeDistanceFromCentreline }
                    || (shape.kind == .woods && line.points.contains(where: Polygon(points: points).contains))
            }
        }.filter { !$0.value.isEmpty }
    }

    private static func distinctiveWords(in name: String) -> Set<String> {
        let plainName = name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        return Set(plainName.split { !$0.isLetter && !$0.isNumber }.map(String.init))
            .subtracting(["golf", "course", "club", "country", "links", "the", "de", "and"])
    }

    /// Several courses can lie side by side, each with a hole 1. This keeps to the course whose name fits best, or the
    /// nearest to the searched location, which is the origin of the metres used here. Inside it, it follows the
    /// shortest walk from each green to the next tee.
    private static func chooseHoles(from holeLines: [HoleLine], courses: [(matchingWordCount: Int, boundary: [Polygon])],
                                    holeCount: Int) -> [Int: HoleLine] {
        func distanceToCourse(_ boundary: [Polygon]) -> Double {
            boundary.map { $0.nearestAndFarthestDistance(from: .zero).nearest }.min() ?? .infinity
        }
        func holesInside(_ boundary: [Polygon]) -> [HoleLine] {
            holeLines.filter { holeLine in
                // Part of a hole can lie outside, for example where it plays over the sea.
                boundary.contains { holeLine.line.points.contains(where: $0.contains) }
            }
        }
        let bestCourse = courses
            .sorted { ($1.matchingWordCount, distanceToCourse($0.boundary)) < ($0.matchingWordCount, distanceToCourse($1.boundary)) }
            .map { holesInside($0.boundary) }.first { !$0.isEmpty }
        let candidates = bestCourse ?? holeLines

        var bestRoute: (holes: [Int: HoleLine], walk: Double) = ([:], .infinity)
        let firstNumber = candidates.map(\.number).filter { $0 >= 1 }.min() ?? 1
        for firstHole in candidates where firstHole.number == firstNumber && firstNumber <= holeCount {
            var route = [firstNumber: firstHole], walk = 0.0
            var lastGreen = firstHole.line.points[firstHole.line.points.count - 1]
            for number in stride(from: firstNumber + 1, through: holeCount, by: 1) {
                guard let next = candidates.filter({ $0.number == number })
                    .min(by: { distanceBetween(lastGreen, $0.line.points[0]) < distanceBetween(lastGreen, $1.line.points[0]) })
                else { continue }
                walk += distanceBetween(lastGreen, next.line.points[0])
                lastGreen = next.line.points[next.line.points.count - 1]
                route[number] = next
            }
            if walk < bestRoute.walk { bestRoute = (route, walk) }
        }
        return bestRoute.holes
    }

    private static func download(near location: GeographicPoint) async throws -> [Element] {
        let area = "(around:\(Int(searchRadius)),\(location.latitude),\(location.longitude))"
        let query = """
        [out:json][timeout:40];
        (nwr["golf"~"^(hole|green|tee|fairway|bunker|water_hazard|lateral_water_hazard)$"]\(area);
        nwr["natural"~"^(water|tree|tree_row|wood)$"]\(area);
        nwr["landuse"="forest"]\(area);
        nwr["leisure"="golf_course"]\(area););
        out geom;
        """
        var form = URLComponents()
        form.queryItems = [URLQueryItem(name: "data", value: query)]
        var request = URLRequest(url: URL(string: "https://overpass-api.de/api/interpreter")!, timeoutInterval: 60)
        request.httpMethod = "POST"
        request.httpBody = form.percentEncodedQuery.map { Data($0.utf8) }
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("BirdieBook", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw CourseError(errorDescription: "OpenStreetMap is busy. Try again in a minute.")
        }
        return try JSONDecoder().decode(Response.self, from: data).elements
    }
}
