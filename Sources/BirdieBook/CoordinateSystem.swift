import CoreGraphics
import Foundation

/// A national or worldwide map grid, such as EPSG:3763, that elevation files give their positions in.
struct CoordinateSystem {
    let code: Int
    let name: String
    /// The part of the world it is made for, in degrees.
    let area: CGRect
    /// Metres per unit of its coordinates. Nil when those are degrees.
    let metresPerUnit: Double?
    /// Based on WGS 84 or something that is the same to within a metre or two.
    private let isModern: Bool
    private let project: (_ latitude: Double, _ longitude: Double) -> (x: Double, y: Double)
    private let datumShift: DatumShift?

    /// Easting and northing, or longitude and latitude, in the units of the system.
    func position(of point: GeographicPoint) -> CGPoint {
        var latitude = point.latitude * .pi / 180, longitude = point.longitude * .pi / 180
        if let datumShift { (latitude, longitude) = datumShift.fromWGS84(latitude: latitude, longitude: longitude) }
        let position = project(latitude, longitude)
        return CGPoint(x: position.x, y: position.y)
    }

    /// The place that has this position, searched for from a point in the neighbourhood. Nil when it is too far away.
    func geographicPoint(at position: CGPoint, near start: GeographicPoint) -> GeographicPoint? {
        var point = start
        let step = 1e-5
        for _ in 0..<20 {
            let here = self.position(of: point)
            let north = self.position(of: GeographicPoint(latitude: point.latitude + step, longitude: point.longitude))
            let east = self.position(of: GeographicPoint(latitude: point.latitude, longitude: point.longitude + step))
            let a = (east.x - here.x) / step, b = (north.x - here.x) / step, c = (east.y - here.y) / step, d = (north.y - here.y) / step
            let determinant = a * d - b * c
            guard determinant != 0, determinant.isFinite else { return nil }
            let x = position.x - here.x, y = position.y - here.y
            let longitudeChange = (d * x - b * y) / determinant, latitudeChange = (a * y - c * x) / determinant
            point.longitude += longitudeChange
            point.latitude += latitudeChange
            guard abs(point.latitude) < 90, abs(point.longitude) < 540 else { return nil }
            if abs(longitudeChange) + abs(latitudeChange) < 1e-9 { return point }
        }
        return nil
    }

    // MARK: The table

    /// The definition lines by code. Only the ones that are needed are turned into systems.
    private static let table: (systems: [Int: Substring], compounds: [Int: (horizontal: Int, metresPerHeight: Double)]) = {
        var systems: [Int: Substring] = [:], compounds: [Int: (horizontal: Int, metresPerHeight: Double)] = [:]
        guard let packed = Data(base64Encoded: coordinateSystemTable),
              let data = try? (packed as NSData).decompressed(using: .zlib) as Data else { return (systems, compounds) }
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
            let fields = line.split(separator: "\t", maxSplits: 3, omittingEmptySubsequences: false)
            if fields[0] == "C", let code = Int(fields[1]), let horizontal = Int(fields[2]), let factor = Double(fields[3]) {
                compounds[code] = (horizontal, factor)
            } else if let code = Int(fields[0]) {
                systems[code] = line
            }
        }
        return (systems, compounds)
    }()

    static func metresPerHeightUnit(ofCompound code: Int) -> Double? { table.compounds[code]?.metresPerHeight }

    /// Also takes the code of a compound system, which adds a height to a horizontal one.
    init?(code: Int) {
        guard let line = Self.table.systems[Self.table.compounds[code]?.horizontal ?? code] else { return nil }
        self.init(tableLine: line)
    }

    private init?(tableLine: Substring) {
        let fields = tableLine.split(separator: "\t", omittingEmptySubsequences: false)
        guard fields.count == 7, let code = Int(fields[0]) else { return nil }
        self.code = code
        name = String(fields[1])
        area = Self.area(fields)
        var parameters: [String: String] = [:]
        for part in fields[2].split(separator: " ") {
            let pair = part.split(separator: "=", maxSplits: 1)
            parameters[String(pair[0])] = pair.count == 2 ? String(pair[1]) : ""
        }
        guard let projection = MapProjection(parameters) else { return nil }
        metresPerUnit = projection.metresPerUnit
        project = projection.project
        let shift = (parameters["towgs84"] ?? "").split(separator: ",").compactMap { Double($0) }
        datumShift = shift.count == 7 ? DatumShift(shift, to: projection.ellipsoid) : nil
        isModern = datumShift == nil && abs(projection.ellipsoid.semiMajorAxis - Ellipsoid.wgs84.semiMajorAxis) < 1
    }

    private static func area(_ fields: [Substring]) -> CGRect {
        let edges = fields.suffix(4).compactMap { Double($0) }
        guard edges.count == 4 else { return .null }
        // An area across the 180th meridian has its west edge east of its east edge.
        return CGRect(x: edges[0], y: edges[1], width: edges[2] - edges[0] + (edges[2] < edges[0] ? 360 : 0), height: edges[3] - edges[1])
    }

    /// Many files do not say which system they use. The course is known, so it must be one that puts the file there.
    static func likelySystem(forFileCovering bounds: CGRect, near place: GeographicPoint) -> CoordinateSystem? {
        func distanceOutside(_ area: CGRect) -> Double {
            [0.0, 360].map { turn in
                let x = place.longitude + turn
                return max(area.minX - x, x - area.maxX, area.minY - place.latitude, place.latitude - area.maxY, 0)
            }.min()!
        }
        // Denmark and Norway use one UTM zone for the whole country, far outside the area it is meant for.
        let nearby = table.systems.values.filter { line in
            distanceOutside(area(line.split(separator: "\t", omittingEmptySubsequences: false))) < (line.contains("UTM zone") ? 8 : 0.1)
        }
        /// How far a tile may lie from the course. Its neighbours are recognised too.
        let candidates = nearby.compactMap(CoordinateSystem.init(tableLine:)).filter { system in
            let reach = system.metresPerUnit.map { 10_000 / $0 } ?? 0.1
            // Two Belgian systems are hardly used, and have almost the same numbers as the common one, 31370.
            return ![3447, 31300].contains(system.code) && bounds.insetBy(dx: -reach, dy: -reach).contains(system.position(of: place))
        }
        func rank(_ system: CoordinateSystem) -> (Int, Int, Int, Double, Int) {
            // Gauss-Krüger zones have almost the same numbers as the UTM zones that elevation data uses. Old systems reuse the numbers of modern ones on a shifted datum. Of the rest, the most local one is the likeliest.
            (distanceOutside(system.area) < 0.1 ? 0 : 1, system.name.contains("Gauss-Kruger") ? 1 : 0, system.isModern ? 0 : 1, system.area.width * system.area.height, system.code)
        }
        return candidates.min { rank($0) < rank($1) }
    }
}

private struct Ellipsoid {
    let semiMajorAxis: Double
    let inverseFlattening: Double
    /// The square of the eccentricity.
    var e2: Double { inverseFlattening == 0 ? 0 : (2 - 1 / inverseFlattening) / inverseFlattening }
    static let wgs84 = Ellipsoid(semiMajorAxis: 6378137, inverseFlattening: 298.257223563)
}

/// Moves positions from WGS 84 to the older or local reference of a map grid, through coordinates from the centre of the Earth.
private struct DatumShift {
    private let shift: [Double]
    private let ellipsoid: Ellipsoid

    /// The seven numbers lead from the grid's reference to WGS 84, in metres, arc seconds and parts per million.
    init(_ shift: [Double], to ellipsoid: Ellipsoid) {
        self.shift = shift
        self.ellipsoid = ellipsoid
    }

    func fromWGS84(latitude: Double, longitude: Double) -> (Double, Double) {
        let world = Ellipsoid.wgs84
        let radius = world.semiMajorAxis / (1 - world.e2 * pow(sin(latitude), 2)).squareRoot()
        let scale = 1 + shift[6] * 1e-6, second = Double.pi / 180 / 3600
        let x = (radius * cos(latitude) * cos(longitude) - shift[0]) / scale
        let y = (radius * cos(latitude) * sin(longitude) - shift[1]) / scale
        let z = (radius * (1 - world.e2) * sin(latitude) - shift[2]) / scale
        let rx = shift[3] * second, ry = shift[4] * second, rz = shift[5] * second
        let localX = x + rz * y - ry * z, localY = -rz * x + y + rx * z, localZ = ry * x - rx * y + z
        let distance = hypot(localX, localY), e2 = ellipsoid.e2
        var result = atan2(localZ, distance * (1 - e2))
        for _ in 0..<6 {
            let radius = ellipsoid.semiMajorAxis / (1 - e2 * pow(sin(result), 2)).squareRoot()
            result = atan2(localZ + e2 * radius * sin(result), distance)
        }
        return (result, atan2(localY, localX))
    }
}

/// The map projections that elevation data is published in, after EPSG Guidance Note 7-2.
private struct MapProjection {
    let ellipsoid: Ellipsoid
    let metresPerUnit: Double?
    /// From radians on the ellipsoid to the units of the system.
    let project: (_ latitude: Double, _ longitude: Double) -> (x: Double, y: Double)

    init?(_ parameters: [String: String]) {
        func number(_ name: String) -> Double? { parameters[name].flatMap(Double.init) }
        func angle(_ name: String) -> Double { (number(name) ?? 0) * .pi / 180 }
        guard let semiMajorAxis = number("a"), let inverseFlattening = number("rf") else { return nil }
        let ellipsoid = Ellipsoid(semiMajorAxis: semiMajorAxis, inverseFlattening: inverseFlattening)
        self.ellipsoid = ellipsoid
        guard parameters["proj"] != "longlat" else {
            metresPerUnit = nil
            project = { ($1 * 180 / .pi, $0 * 180 / .pi) }
            return
        }
        let units = ["m": 1, "ft": 0.3048, "us-ft": 1200.0 / 3937]
        guard let unit = number("to_meter") ?? units[parameters["units"] ?? "m"] else { return nil }
        metresPerUnit = unit

        var centralMeridian = angle("lon_0"), scale = number("k") ?? number("k_0") ?? 1
        var falseEasting = number("x_0") ?? 0, falseNorthing = number("y_0") ?? 0
        let originLatitude = angle("lat_0")
        let plane: (Double, Double) -> (Double, Double)
        switch parameters["proj"] {
        case "utm":
            guard let zone = number("zone") else { return nil }
            (centralMeridian, scale) = ((zone * 6 - 183) * .pi / 180, 0.9996)
            (falseEasting, falseNorthing) = (500_000, parameters["south"] == nil ? 0 : 10_000_000)
            plane = Self.transverseMercator(ellipsoid, originLatitude: 0)
        case "tmerc": plane = Self.transverseMercator(ellipsoid, originLatitude: originLatitude)
        case "lcc":
            let first = parameters["lat_1"] == nil ? originLatitude : angle("lat_1")
            plane = Self.lambertConformal(ellipsoid, originLatitude: originLatitude, parallels: (first, parameters["lat_2"] == nil ? first : angle("lat_2")))
        case "aea": plane = Self.albers(ellipsoid, originLatitude: originLatitude, parallels: (angle("lat_1"), angle("lat_2")))
        case "laea": plane = Self.lambertEqualArea(ellipsoid, originLatitude: originLatitude)
        case "merc":
            if parameters["lat_ts"] != nil { scale = Self.parallelRadius(ellipsoid, angle("lat_ts")) }
            plane = { (ellipsoid.semiMajorAxis * $1, ellipsoid.semiMajorAxis * Self.isometricLatitude(ellipsoid, $0)) }
        case "stere":
            guard abs(abs(originLatitude) - .pi / 2) < 1e-9 else { return nil }
            plane = Self.polarStereographic(ellipsoid, isNorth: originLatitude > 0, trueLatitude: parameters["lat_ts"] == nil ? nil : angle("lat_ts"))
        case "sterea": plane = Self.obliqueStereographic(ellipsoid, originLatitude: originLatitude)
        case "somerc": plane = Self.swiss(ellipsoid, originLatitude: originLatitude)
        case "krovak": plane = Self.krovak(ellipsoid, originLatitude: originLatitude, tilt: angle("alpha"))
        case "omerc":
            centralMeridian = angle("lonc")
            plane = Self.obliqueMercator(ellipsoid, originLatitude: originLatitude, azimuth: angle("alpha"), rotation: angle("gamma"),
                                         startsAtCentre: parameters["no_uoff"] == nil, scale: scale)
            scale = 1
        default: return nil
        }
        project = { [centralMeridian, scale, falseEasting, falseNorthing] latitude, longitude in
            let fromMeridian = remainder(longitude - centralMeridian, 2 * .pi)
            let position = plane(latitude, fromMeridian)
            return ((position.0 * scale + falseEasting) / unit, (position.1 * scale + falseNorthing) / unit)
        }
    }

    // MARK: Projections, each from latitude and longitude from the central meridian to metres

    private static func isometricLatitude(_ ellipsoid: Ellipsoid, _ latitude: Double) -> Double {
        let e = ellipsoid.e2.squareRoot()
        return atanh(sin(latitude)) - e * atanh(e * sin(latitude))
    }

    /// The radius of a circle of latitude on an ellipsoid with a semi-major axis of 1.
    private static func parallelRadius(_ ellipsoid: Ellipsoid, _ latitude: Double) -> Double {
        cos(latitude) / (1 - ellipsoid.e2 * pow(sin(latitude), 2)).squareRoot()
    }

    private static func transverseMercator(_ ellipsoid: Ellipsoid, originLatitude: Double) -> (Double, Double) -> (Double, Double) {
        // Krüger's series in the third flattening, accurate to well under a millimetre.
        let f = ellipsoid.inverseFlattening == 0 ? 0 : 1 / ellipsoid.inverseFlattening, n = f / (2 - f)
        let radius = ellipsoid.semiMajorAxis / (1 + n) * (1 + n * n / 4 + pow(n, 4) / 64)
        let terms = [n / 2 - 2 * n * n / 3 + 5 * pow(n, 3) / 16 + 41 * pow(n, 4) / 180, 13 * n * n / 48 - 3 * pow(n, 3) / 5 + 557 * pow(n, 4) / 1440,
                     61 * pow(n, 3) / 240 - 103 * pow(n, 4) / 140, 49561 * pow(n, 4) / 161280]
        func plane(_ latitude: Double, _ longitude: Double) -> (Double, Double) {
            let t = sinh(isometricLatitude(ellipsoid, latitude))
            let north = atan2(t, cos(longitude)), east = asinh(sin(longitude) / hypot(t, cos(longitude)))
            var x = east, y = north
            for (index, term) in terms.enumerated() {
                let multiple = 2 * Double(index + 1)
                x += term * cos(multiple * north) * sinh(multiple * east)
                y += term * sin(multiple * north) * cosh(multiple * east)
            }
            return (radius * x, radius * y)
        }
        let origin = plane(originLatitude, 0).1
        return { let position = plane($0, $1); return (position.0, position.1 - origin) }
    }

    private static func lambertConformal(_ ellipsoid: Ellipsoid, originLatitude: Double,
                                         parallels: (Double, Double)) -> (Double, Double) -> (Double, Double) {
        let m1 = parallelRadius(ellipsoid, parallels.0), m2 = parallelRadius(ellipsoid, parallels.1)
        let q1 = isometricLatitude(ellipsoid, parallels.0), q2 = isometricLatitude(ellipsoid, parallels.1)
        let n = abs(parallels.0 - parallels.1) < 1e-10 ? sin(parallels.0) : log(m1 / m2) / (q2 - q1)
        func radius(_ latitude: Double) -> Double {
            abs(abs(latitude) - .pi / 2) < 1e-12 ? 0 : ellipsoid.semiMajorAxis * m1 / n * exp(n * (q1 - isometricLatitude(ellipsoid, latitude)))
        }
        let originRadius = radius(originLatitude)
        return { (radius($0) * sin(n * $1), originRadius - radius($0) * cos(n * $1)) }
    }

    /// The q of the equal-area projections.
    private static func authalic(_ ellipsoid: Ellipsoid, _ latitude: Double) -> Double {
        let e = ellipsoid.e2.squareRoot(), s = sin(latitude)
        guard e > 0 else { return 2 * s }
        return (1 - ellipsoid.e2) * (s / (1 - ellipsoid.e2 * s * s) + atanh(e * s) / e)
    }

    private static func albers(_ ellipsoid: Ellipsoid, originLatitude: Double, parallels: (Double, Double)) -> (Double, Double) -> (Double, Double) {
        let m1 = parallelRadius(ellipsoid, parallels.0), m2 = parallelRadius(ellipsoid, parallels.1)
        let q1 = authalic(ellipsoid, parallels.0), q2 = authalic(ellipsoid, parallels.1)
        let n = abs(parallels.0 - parallels.1) < 1e-10 ? sin(parallels.0) : (m1 * m1 - m2 * m2) / (q2 - q1)
        let c = m1 * m1 + n * q1
        func radius(_ latitude: Double) -> Double { ellipsoid.semiMajorAxis * max(c - n * authalic(ellipsoid, latitude), 0).squareRoot() / n }
        let originRadius = radius(originLatitude)
        return { (radius($0) * sin(n * $1), originRadius - radius($0) * cos(n * $1)) }
    }

    private static func lambertEqualArea(_ ellipsoid: Ellipsoid, originLatitude: Double) -> (Double, Double) -> (Double, Double) {
        let qPole = authalic(ellipsoid, .pi / 2), a = ellipsoid.semiMajorAxis
        if abs(abs(originLatitude) - .pi / 2) < 1e-9 {
            let side: Double = originLatitude > 0 ? 1 : -1
            return { latitude, longitude in
                let radius = a * max(qPole - side * authalic(ellipsoid, latitude), 0).squareRoot()
                return (radius * sin(longitude), -side * radius * cos(longitude))
            }
        }
        let radius = a * (qPole / 2).squareRoot(), origin = asin(authalic(ellipsoid, originLatitude) / qPole)
        let d = a * parallelRadius(ellipsoid, originLatitude) / (radius * cos(origin))
        return { latitude, longitude in
            let beta = asin(min(max(authalic(ellipsoid, latitude) / qPole, -1), 1))
            let b = radius * (2 / (1 + sin(origin) * sin(beta) + cos(origin) * cos(beta) * cos(longitude))).squareRoot()
            return (b * d * cos(beta) * sin(longitude), b / d * (cos(origin) * sin(beta) - sin(origin) * cos(beta) * cos(longitude)))
        }
    }

    private static func polarStereographic(_ ellipsoid: Ellipsoid, isNorth: Bool, trueLatitude: Double?) -> (Double, Double) -> (Double, Double) {
        let side: Double = isNorth ? 1 : -1, e = ellipsoid.e2.squareRoot()
        func t(_ latitude: Double) -> Double { exp(-isometricLatitude(ellipsoid, side * latitude)) }
        let factor: Double
        if let trueLatitude, abs(abs(trueLatitude) - .pi / 2) > 1e-9 {
            factor = parallelRadius(ellipsoid, trueLatitude) / t(trueLatitude)
        } else {
            factor = 2 / (pow(1 + e, 1 + e) * pow(1 - e, 1 - e)).squareRoot()
        }
        return { latitude, longitude in
            let radius = ellipsoid.semiMajorAxis * factor * t(latitude)
            return (radius * sin(longitude), -side * radius * cos(longitude))
        }
    }

    private static func obliqueStereographic(_ ellipsoid: Ellipsoid, originLatitude: Double) -> (Double, Double) -> (Double, Double) {
        let e2 = ellipsoid.e2, s = sin(originLatitude), w = 1 - e2 * s * s
        let radius = ellipsoid.semiMajorAxis * (1 - e2).squareRoot() / w
        let n = (1 + e2 * pow(cos(originLatitude), 4) / (1 - e2)).squareRoot()
        // On the conformal sphere, latitudes follow from the isometric latitude times n plus a constant.
        let originOnSphere = asin(s / n)
        let constant = atanh(sin(originOnSphere)) - n * isometricLatitude(ellipsoid, originLatitude)
        return { latitude, longitude in
            let onSphere = asin(tanh(n * isometricLatitude(ellipsoid, latitude) + constant)), l = n * longitude
            let b = 1 + sin(onSphere) * sin(originOnSphere) + cos(onSphere) * cos(originOnSphere) * cos(l)
            return (2 * radius * cos(onSphere) * sin(l) / b,
                    2 * radius * (sin(onSphere) * cos(originOnSphere) - cos(onSphere) * sin(originOnSphere) * cos(l)) / b)
        }
    }

    private static func swiss(_ ellipsoid: Ellipsoid, originLatitude: Double) -> (Double, Double) -> (Double, Double) {
        let e2 = ellipsoid.e2, s = sin(originLatitude)
        let radius = ellipsoid.semiMajorAxis * (1 - e2).squareRoot() / (1 - e2 * s * s)
        let n = (1 + e2 * pow(cos(originLatitude), 4) / (1 - e2)).squareRoot(), origin = asin(s / n)
        let constant = atanh(sin(origin)) - n * isometricLatitude(ellipsoid, originLatitude)
        return { latitude, longitude in
            let b = asin(tanh(n * isometricLatitude(ellipsoid, latitude) + constant)), l = n * longitude
            return (radius * atan2(sin(l), sin(origin) * tan(b) + cos(origin) * cos(l)),
                    radius * atanh(cos(origin) * sin(b) - sin(origin) * cos(b) * cos(l)))
        }
    }

    private static func krovak(_ ellipsoid: Ellipsoid, originLatitude: Double, tilt: Double) -> (Double, Double) -> (Double, Double) {
        let e2 = ellipsoid.e2, s = sin(originLatitude), standardParallel = 78.5 * Double.pi / 180
        let a = ellipsoid.semiMajorAxis * (1 - e2).squareRoot() / (1 - e2 * s * s)
        let b = (1 + e2 * pow(cos(originLatitude), 4) / (1 - e2)).squareRoot(), origin = asin(s / b)
        let constant = atanh(sin(origin)) - b * isometricLatitude(ellipsoid, originLatitude)
        let n = sin(standardParallel), startRadius = a / tan(standardParallel)
        return { latitude, longitude in
            let u = asin(tanh(b * isometricLatitude(ellipsoid, latitude) + constant)), v = -b * longitude
            let t = asin(cos(tilt) * sin(u) + sin(tilt) * cos(u) * cos(v)), d = asin(cos(u) * sin(v) / cos(t))
            let radius = startRadius * pow(tan(.pi / 4 + standardParallel / 2) / tan(t / 2 + .pi / 4), n)
            return (-radius * sin(n * d), -radius * cos(n * d))
        }
    }

    private static func obliqueMercator(_ ellipsoid: Ellipsoid, originLatitude: Double, azimuth: Double, rotation: Double,
                                        startsAtCentre: Bool, scale: Double) -> (Double, Double) -> (Double, Double) {
        let e2 = ellipsoid.e2, s = sin(originLatitude), side: Double = originLatitude < 0 ? -1 : 1
        let b = (1 + e2 * pow(cos(originLatitude), 4) / (1 - e2)).squareRoot()
        let a = ellipsoid.semiMajorAxis * b * scale * (1 - e2).squareRoot() / (1 - e2 * s * s)
        let d = max(b * (1 - e2).squareRoot() / (cos(originLatitude) * (1 - e2 * s * s).squareRoot()), 1)
        let root = (d * d - 1).squareRoot(), f = d + root * side
        let h = f * exp(-b * isometricLatitude(ellipsoid, originLatitude)), g = (f - 1 / f) / 2
        let equatorAzimuth = asin(sin(azimuth) / d), startLongitude = -asin(min(max(g * tan(equatorAzimuth), -1), 1)) / b
        let centre = !startsAtCentre ? 0
            : abs(cos(azimuth)) < 1e-9 ? -a * startLongitude : a / b * atan2(root, cos(azimuth)) * side
        return { latitude, longitude in
            let q = h * exp(b * isometricLatitude(ellipsoid, latitude)), l = b * (longitude - startLongitude)
            let sinh = (q - 1 / q) / 2, cosh = (q + 1 / q) / 2
            let u = (-sin(l) * cos(equatorAzimuth) + sinh * sin(equatorAzimuth)) / cosh
            let across = -a * atanh(u) / b
            let along = a * atan2(sinh * cos(equatorAzimuth) + sin(l) * sin(equatorAzimuth), cos(l)) / b - centre
            return (across * cos(rotation) + along * sin(rotation), along * cos(rotation) - across * sin(rotation))
        }
    }
}

/// Stands in for an exact conversion inside a small area, where a curve through 3 × 3 exact points is just as good and far faster.
struct LocalMapping {
    private let area: CGRect
    /// For x and y each: the factors of 1, u, u², v, uv, u²v, v², uv² and u²v², with u and v from -1 to 1.
    private var x = [Double](repeating: 0, count: 9)
    private var y = [Double](repeating: 0, count: 9)

    init?(over area: CGRect, _ convert: (CGPoint) -> CGPoint?) {
        self.area = area
        // The curve through values at -1, 0 and 1 has these factors.
        let factors: [[Double]] = [[0, 1, 0], [-0.5, 0, 0.5], [0.5, -1, 0.5]]
        for row in 0..<3 {
            for column in 0..<3 {
                let node = CGPoint(x: area.midX + Double(column - 1) * area.width / 2, y: area.midY + Double(row - 1) * area.height / 2)
                guard let result = convert(node), result.x.isFinite, result.y.isFinite else { return nil }
                for i in 0..<3 {
                    for j in 0..<3 {
                        x[j * 3 + i] += factors[i][column] * factors[j][row] * result.x
                        y[j * 3 + i] += factors[i][column] * factors[j][row] * result.y
                    }
                }
            }
        }
    }

    func callAsFunction(_ px: Double, _ py: Double) -> (x: Double, y: Double) {
        let u = (px - area.midX) / (area.width / 2), v = (py - area.midY) / (area.height / 2)
        func value(_ f: UnsafeBufferPointer<Double>) -> Double {
            let first = f[0] + u * (f[1] + u * f[2]), second = f[3] + u * (f[4] + u * f[5]), third = f[6] + u * (f[7] + u * f[8])
            return first + v * (second + v * third)
        }
        return (x.withUnsafeBufferPointer(value), y.withUnsafeBufferPointer(value))
    }
}
