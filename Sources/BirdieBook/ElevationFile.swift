import CoreGraphics
import Foundation
import LASzip

/// One downloaded file with heights: a grid (GeoTIFF or ASC), or loose points (LAS, LAZ or XYZ).
struct ElevationFile {
    enum Contents {
        case tiff(GeoTIFF)
        case grid(ElevationRaster)
        case text([SIMD3<Double>])
        case pointCloud(URL)
    }

    /// What people download it as. Everything else that lies next to it, such as previews and descriptions, is left alone.
    static let extensions: Set = ["tif", "tiff", "asc", "xyz", "txt", "csv", "las", "laz"]

    let name: String
    /// In the units of its map grid.
    let bounds: CGRect
    /// Nil when the file does not say which system it uses.
    let system: CoordinateSystem?
    /// Nil when the file does not say in which unit the heights are.
    let metresPerHeight: Double?
    let contents: Contents

    private struct Problem: LocalizedError { let errorDescription: String? }

    init(_ url: URL) throws {
        name = url.lastPathComponent
        let start = try FileHandle(forReadingFrom: url).read(upToCount: 512) ?? Data()
        if start.starts(with: Data("LASF".utf8)) {
            let header = try PointCloud.header(of: url)
            (bounds, system, metresPerHeight, contents) = (header.bounds, header.system, header.metresPerHeight, .pointCloud(url))
        } else if start.starts(with: [0x49, 0x49]) || start.starts(with: [0x4D, 0x4D]) {
            let tiff = try GeoTIFF(Data(contentsOf: url, options: .mappedIfSafe))
            bounds = tiff.bounds
            system = CoordinateSystem(code: tiff.systemCode)
            metresPerHeight = Self.metres(verticalUnit: tiff.verticalUnitCode, verticalSystem: tiff.verticalCode, unitName: tiff.heightUnitName)
                ?? CoordinateSystem.metresPerHeightUnit(ofCompound: tiff.systemCode)
            contents = .tiff(tiff)
        } else {
            let definition = try? String(contentsOf: url.deletingPathExtension().appendingPathExtension("prj"), encoding: .utf8)
            let stated = definition.map(StatedSystem.init(wellKnownText:))
            (system, metresPerHeight) = (stated?.system, stated?.metresPerHeight)
            let text = try Data(contentsOf: url, options: .mappedIfSafe)
            if String(decoding: start, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasPrefix("ncols") {
                let grid = try Self.readGrid(text)
                bounds = CGRect(x: grid.firstCentre.x - grid.columnWidth / 2,
                                y: grid.firstCentre.y - (Double(grid.rowCount) - 0.5) * grid.rowHeight,
                                width: Double(grid.columnCount) * grid.columnWidth, height: Double(grid.rowCount) * grid.rowHeight)
                contents = .grid(grid)
            } else {
                let points = Self.readPoints(text)
                guard points.count >= 100 else {
                    throw Problem(errorDescription: "BirdieBook found no heights in it. It reads GeoTIFF, ASC, XYZ, LAS and LAZ.")
                }
                let x = points.lazy.map(\.x), y = points.lazy.map(\.y)
                let area = CGRect(x: x.min()!, y: y.min()!, width: x.max()! - x.min()!, height: y.max()! - y.min()!)
                if let grid = Self.grid(of: points, in: area) {
                    bounds = area.insetBy(dx: -grid.columnWidth / 2, dy: -grid.rowHeight / 2)
                    contents = .grid(grid)
                } else {
                    bounds = area
                    contents = .text(points)
                }
            }
        }
        guard bounds.width > 0, bounds.height > 0, bounds.minX.isFinite, bounds.maxY.isFinite else {
            throw Problem(errorDescription: "The file does not say where on the map it belongs.")
        }
    }

    /// Metres per unit for the EPSG codes of vertical units and systems, or for a unit in words.
    static func metres(verticalUnit: Int, verticalSystem: Int, unitName: String?) -> Double? {
        let foot = 0.3048, surveyFoot = 1200.0 / 3937
        if let factor = [9001: 1, 9002: foot, 9003: surveyFoot][verticalUnit] { return factor }
        if let factor = [5703: 1, 6360: surveyFoot, 8228: foot, 5702: surveyFoot][verticalSystem] { return factor }
        guard let unitName = unitName?.lowercased() else { return nil }
        if unitName.contains("us") || unitName.contains("survey") { return surveyFoot }
        if unitName.hasPrefix("f") { return foot }
        return unitName.hasPrefix("m") ? 1 : nil
    }

    // MARK: Text

    /// Calls back with each run of characters that is not a separator, and whether it is the last one on its line.
    private static func forEachField(in text: Data, _ body: (UnsafePointer<CChar>, _ length: Int, _ endsLine: Bool) -> Bool) {
        // A zero at the end, so that reading a number always stops.
        var bytes = [UInt8](text)
        bytes.append(0)
        bytes.withUnsafeBufferPointer { bytes in
            bytes.withMemoryRebound(to: CChar.self) { characters in
                func separates(_ byte: UInt8) -> Bool { byte <= 32 || byte == 44 || byte == 59 }
                var index = 0
                let end = bytes.count - 1
                while index < end {
                    while index < end, separates(bytes[index]) { index += 1 }
                    let start = index
                    while index < end, !separates(bytes[index]) { index += 1 }
                    guard index > start else { return }
                    var next = index
                    while next < end, separates(bytes[next]), bytes[next] != 10, bytes[next] != 13 { next += 1 }
                    let endsLine = next == end || bytes[next] == 10 || bytes[next] == 13
                    guard body(characters.baseAddress! + start, index - start, endsLine) else { return }
                }
            }
        }
    }

    private static func number(_ characters: UnsafePointer<CChar>, _ length: Int) -> Double? {
        var end: UnsafeMutablePointer<CChar>?
        let value = strtod(characters, &end)
        return end == UnsafeMutablePointer(mutating: characters) + length && value.isFinite ? value : nil
    }

    private static func readGrid(_ text: Data) throws -> ElevationRaster {
        var header: [String: Double] = [:], key: String?
        var heights: [Float] = []
        var columnCount = 0, rowCount = 0, nodata = -9999.0
        forEachField(in: text) { characters, length, _ in
            if heights.isEmpty, key == nil, number(characters, length) == nil, characters.pointee >= 65 {
                key = String(decoding: UnsafeRawBufferPointer(start: characters, count: length), as: UTF8.self).lowercased()
                return true
            }
            if let name = key {
                header[name] = number(characters, length)
                key = nil
                return true
            }
            if heights.isEmpty {
                columnCount = Int(header["ncols"] ?? 0)
                rowCount = Int(header["nrows"] ?? 0)
                nodata = header["nodata_value"] ?? nodata
                guard columnCount > 0, rowCount > 0, columnCount < 1 << 20, rowCount < 1 << 20, columnCount * rowCount <= text.count else { return false }
                heights.reserveCapacity(columnCount * rowCount)
            }
            let value = number(characters, length)
            heights.append(value == nil || value == nodata ? .nan : Float(value!))
            return heights.count < columnCount * rowCount
        }
        let width = header["cellsize"] ?? header["dx"] ?? 0, height = header["cellsize"] ?? header["dy"] ?? 0
        guard columnCount > 0, heights.count == columnCount * rowCount, width > 0, height > 0,
              let x = header["xllcenter"] ?? header["xllcorner"].map({ $0 + width / 2 }),
              let y = header["yllcenter"] ?? header["yllcorner"].map({ $0 + height / 2 })
        else { throw Problem(errorDescription: "The ASC grid is damaged or was not downloaded completely.") }
        return ElevationRaster(columnCount: columnCount, rowCount: rowCount, firstCentre: CGPoint(x: x, y: y + Double(rowCount - 1) * height),
                               columnWidth: width, rowHeight: height, heights: heights)
    }

    /// Most XYZ files are a grid written out point by point. Nil when the points lie anywhere.
    private static func grid(of points: [SIMD3<Double>], in area: CGRect) -> ElevationRaster? {
        func step(_ axis: Int) -> Double? {
            zip(points, points.dropFirst()).lazy.map { abs($1[axis] - $0[axis]) }.filter { $0 > 1e-7 }.min()
        }
        guard let width = step(0), let height = step(1), area.width / width < 1e5, area.height / height < 1e5 else { return nil }
        let columnCount = Int((area.width / width).rounded()) + 1, rowCount = Int((area.height / height).rounded()) + 1
        guard columnCount > 1, rowCount > 1, columnCount * rowCount <= max(points.count * 8, 1000) else { return nil }
        var heights = [Float](repeating: .nan, count: columnCount * rowCount)
        for point in points {
            let column = (point.x - area.minX) / width, row = (area.maxY - point.y) / height
            guard abs(column - column.rounded()) < 0.05, abs(row - row.rounded()) < 0.05 else { return nil }
            if ElevationRaster.isHeight(point.z, inMetres: 0.3) { heights[Int(row.rounded()) * columnCount + Int(column.rounded())] = Float(point.z) }
        }
        return ElevationRaster(columnCount: columnCount, rowCount: rowCount, firstCentre: CGPoint(x: area.minX, y: area.maxY),
                               columnWidth: width, rowHeight: height, heights: heights)
    }

    /// Lines that start with x, y and height. Other lines, such as a header, are skipped.
    private static func readPoints(_ text: Data) -> [SIMD3<Double>] {
        var points: [SIMD3<Double>] = [], point = SIMD3<Double>(), field = 0
        points.reserveCapacity(text.count / 24)
        forEachField(in: text) { characters, length, endsLine in
            if field < 3, let value = number(characters, length) {
                point[field] = value
                field += 1
                if field == 3 { points.append(point) }
            } else if field < 3 {
                field = 4 // Not a line of numbers.
            }
            if endsLine { field = 0 }
            return true
        }
        return points
    }
}

/// What the "well-known text" that comes with some files says about its system.
struct StatedSystem {
    var system: CoordinateSystem?
    var metresPerHeight: Double?

    init(wellKnownText text: String) {
        // The code of a system stands at the very end of its own brackets.
        func block(_ keywords: [String]) -> Substring? {
            for keyword in keywords {
                guard let start = text.range(of: keyword + "[") else { continue }
                var depth = 0, isQuoted = false
                for index in text[start.lowerBound...].indices {
                    switch text[index] {
                    case "\"": isQuoted.toggle()
                    case "[" where !isQuoted: depth += 1
                    case "]" where !isQuoted:
                        depth -= 1
                        if depth == 0 { return text[start.lowerBound...index] }
                    default: break
                    }
                }
            }
            return nil
        }
        func lastNumber(in block: Substring, after pattern: String) -> Double? {
            block.range(of: pattern, options: .regularExpression).flatMap { range in
                Double(block[range].drop { $0 != "," }.filter { $0.isNumber || $0 == "." })
            }
        }
        let horizontal = block(["PROJCS", "PROJCRS"]) ?? block(["GEOGCS", "GEOGCRS", "GEODCRS"])
        if let horizontal, let code = lastNumber(in: horizontal, after: #"(AUTHORITY|ID)\["EPSG",\s*"?\d+"?\]\s*\]$"#) {
            system = CoordinateSystem(code: Int(code))
        }
        if let vertical = block(["VERT_CS", "VERTCRS"]) {
            metresPerHeight = lastNumber(in: vertical, after: #"UNIT\["[^"]*",\s*[0-9.]+"#)
        }
    }
}

/// LAS and LAZ: millions of measured points, each with the kind of thing it was measured on.
enum PointCloud {
    private struct Problem: LocalizedError { let errorDescription: String? }

    /// Opens the file, and closes it again however the work ends.
    private static func withReader<Result>(_ url: URL, _ body: (laszip_POINTER, laszip_header) throws -> Result) throws -> Result {
        var pointer: laszip_POINTER?
        guard laszip_create(&pointer) == 0, let reader = pointer else { throw Problem(errorDescription: "The file could not be opened.") }
        defer { laszip_destroy(reader) }
        var isCompressed: laszip_BOOL = 0
        var header: UnsafeMutablePointer<laszip_header>?
        guard laszip_open_reader(reader, url.path, &isCompressed) == 0, laszip_get_header_pointer(reader, &header) == 0, let header else {
            throw Problem(errorDescription: "The point cloud is damaged or was not downloaded completely.")
        }
        defer { laszip_close_reader(reader) }
        return try body(reader, header.pointee)
    }

    static func header(of url: URL) throws -> (bounds: CGRect, system: CoordinateSystem?, metresPerHeight: Double?) {
        try withReader(url) { _, header in
            var system: CoordinateSystem?, metresPerHeight: Double?
            for index in 0..<Int(header.number_of_variable_length_records) {
                guard let record = header.vlrs?[index], let data = record.data else { continue }
                let bytes = Data(bytes: data, count: Int(record.record_length_after_header))
                if record.record_id == 2112 {
                    let stated = StatedSystem(wellKnownText: String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self))
                    system = stated.system ?? system
                    metresPerHeight = stated.metresPerHeight ?? metresPerHeight
                } else if record.record_id == 34735 {
                    // The same keys as in a GeoTIFF.
                    let numbers = stride(from: 0, to: bytes.count - 1, by: 2).map { Int(bytes[$0]) | Int(bytes[$0 + 1]) << 8 }
                    var keys: [Int: Int] = [:]
                    for start in stride(from: 4, to: numbers.count - 3, by: 4) where numbers[start + 1] == 0 { keys[numbers[start]] = numbers[start + 3] }
                    let code = keys[3072] ?? keys[2048] ?? 0
                    system = system ?? CoordinateSystem(code: code)
                    metresPerHeight = metresPerHeight ?? CoordinateSystem.metresPerHeightUnit(ofCompound: code)
                        ?? ElevationFile.metres(verticalUnit: keys[4099] ?? 0, verticalSystem: keys[4096] ?? 0, unitName: nil)
                }
            }
            let bounds = CGRect(x: header.min_x, y: header.min_y, width: header.max_x - header.min_x, height: header.max_y - header.min_y)
            return (bounds, system, metresPerHeight)
        }
    }

    /// Calls back with every point on the ground inside the area.
    static func forEachGroundPoint(in url: URL, inside area: CGRect, _ body: (_ x: Double, _ y: Double, _ height: Double) -> Void) throws {
        var pointCount = 0, groundCount = 0
        try forEachPoint(in: url, inside: area) { x, y, height, kind in
            pointCount += 1
            guard kind == 2 || kind == 8 else { return } // Ground, and the ground points picked out for a model.
            groundCount += 1
            body(x, y, height)
        }
        guard groundCount > 0 || pointCount == 0 else {
            throw Problem(errorDescription: "Its points are not sorted into ground, trees and buildings. Download a classified point cloud, or the terrain model (DTM).")
        }
    }

    /// Calls back with every point inside the area, and the number that the LAS format gives to what it was measured on.
    static func forEachPoint(in url: URL, inside area: CGRect, _ body: (_ x: Double, _ y: Double, _ height: Double, _ kind: UInt8) -> Void) throws {
        try withReader(url) { reader, header in
            var pointer: UnsafeMutablePointer<laszip_point>?
            guard laszip_get_point_pointer(reader, &pointer) == 0, let point = pointer else { throw Problem(errorDescription: "The points could not be read.") }
            let count = header.number_of_point_records > 0 ? UInt64(header.number_of_point_records) : header.extended_number_of_point_records
            let hasExtendedClasses = header.point_data_format & 0x3F >= 6
            // Compared as the whole numbers in the file, which is much faster than converting every point.
            func whole(_ value: Double, _ offset: Double, _ scale: Double) -> Int32 { Int32(clamping: Int64(min(max((value - offset) / scale, -1e10), 1e10))) }
            let left = whole(area.minX, header.x_offset, header.x_scale_factor), right = whole(area.maxX, header.x_offset, header.x_scale_factor)
            let bottom = whole(area.minY, header.y_offset, header.y_scale_factor), top = whole(area.maxY, header.y_offset, header.y_scale_factor)
            for _ in 0..<count {
                guard laszip_read_point(reader) == 0 else { throw Problem(errorDescription: "The point cloud is damaged or was not downloaded completely.") }
                let p = point.pointee
                guard p.X >= left, p.X <= right, p.Y >= bottom, p.Y <= top, p.withheld_flag == 0, p.extended_classification_flags & 4 == 0 else { continue }
                body(Double(p.X) * header.x_scale_factor + header.x_offset, Double(p.Y) * header.y_scale_factor + header.y_offset,
                     Double(p.Z) * header.z_scale_factor + header.z_offset, hasExtendedClasses ? p.extended_classification : p.classification)
            }
        }
    }
}
