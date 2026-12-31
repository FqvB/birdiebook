import Foundation

/// Ground heights in metres, read from the terrain.bin and terrain.hdr that an import writes.
struct Terrain {
    /// Who to credit for the data, from terrain_credit.txt.
    let credit: String?
    private let heights: Data
    let columnCount: Int
    let rowCount: Int
    let westEdge: Double
    let northEdge: Double
    let degreesPerColumn: Double
    let degreesPerRow: Double
    private let nodataValue: Float

    static let creditFileName = "terrain_credit.txt"
    static let fileNames = ["terrain.bin", "terrain.hdr", "terrain_tiles.json", creditFileName]

    /// Returns nil when the course has no terrain yet.
    static func load(from folder: CourseFolder) throws -> Terrain? {
        let binaryURL = folder.url.appendingPathComponent("terrain.bin")
        guard FileManager.default.fileExists(atPath: binaryURL.path) else { return nil }
        let header = try String(contentsOf: folder.url.appendingPathComponent("terrain.hdr"), encoding: .utf8)
        let credit = try? String(contentsOf: folder.url.appendingPathComponent(creditFileName), encoding: .utf8)
        let trimmedCredit = credit?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return try Terrain(header: header, heights: Data(contentsOf: binaryURL, options: .mappedIfSafe),
                           credit: trimmedCredit.isEmpty ? nil : trimmedCredit)
    }

    private init(header: String, heights: Data, credit: String?) throws {
        var fields: [String: String] = [:]
        for line in header.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if parts.count == 2 { fields[parts[0].lowercased()] = parts[1] }
        }
        let mapInformation = (fields["map info"] ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "{} "))
            .split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        let mapNumbers = mapInformation.dropFirst().prefix(6).compactMap(Double.init)
        guard let columnCount = fields["samples"].flatMap(Int.init), let rowCount = fields["lines"].flatMap(Int.init),
              fields["bands"] == "1", fields["data type"] == "4", fields["byte order"] == "0", fields["header offset"] == "0",
              let nodataValue = fields["data ignore value"].flatMap(Float.init),
              mapInformation.first == "Geographic Lat/Lon", mapNumbers.count == 6
        else { throw CourseError(errorDescription: "terrain.hdr is not in the format that BirdieBook writes.") }
        guard heights.count == columnCount * rowCount * MemoryLayout<Float>.size else {
            throw CourseError(errorDescription: "terrain.bin does not have the size that terrain.hdr gives.")
        }
        self.heights = heights
        self.credit = credit
        self.columnCount = columnCount
        self.rowCount = rowCount
        self.nodataValue = nodataValue
        degreesPerColumn = mapNumbers[4]
        degreesPerRow = mapNumbers[5]
        // The header ties the outer corner of a pixel, counted from 1, to a position.
        westEdge = mapNumbers[2] - (mapNumbers[0] - 1) * degreesPerColumn
        northEdge = mapNumbers[3] + (mapNumbers[1] - 1) * degreesPerRow
    }

    func height(column: Int, row: Int) -> Double? {
        let offset = (row * columnCount + column) * MemoryLayout<Float>.size
        let value = heights.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: Float.self) }
        return value == nodataValue || !value.isFinite ? nil : Double(value)
    }

    func elevation(at point: GeographicPoint) -> Double? {
        elevation(latitude: point.latitude, longitude: point.longitude)
    }

    /// Bilinear interpolation between the four nearest pixel centres. Nil outside the data and beside gaps.
    func elevation(latitude: Double, longitude: Double) -> Double? {
        let column = (longitude - westEdge) / degreesPerColumn - 0.5
        let row = (northEdge - latitude) / degreesPerRow - 0.5
        guard column >= 0, row >= 0, column < Double(columnCount - 1), row < Double(rowCount - 1) else { return nil }
        let left = Int(column), top = Int(row)
        guard let topLeft = height(column: left, row: top), let topRight = height(column: left + 1, row: top),
              let bottomLeft = height(column: left, row: top + 1), let bottomRight = height(column: left + 1, row: top + 1)
        else { return nil }
        let across = column - Double(left), down = row - Double(top)
        let topHeight = topLeft + (topRight - topLeft) * across
        let bottomHeight = bottomLeft + (bottomRight - bottomLeft) * across
        return topHeight + (bottomHeight - topHeight) * down
    }
}
