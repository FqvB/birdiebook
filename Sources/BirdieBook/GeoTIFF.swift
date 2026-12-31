import Compression
import CoreGraphics
import Foundation

/// Heights on a regular grid in the units of a map grid. NaN where there are none.
struct ElevationRaster {
    let columnCount: Int
    let rowCount: Int
    /// The middle of the first value, which is the most north-western one.
    let firstCentre: CGPoint
    let columnWidth: Double
    let rowHeight: Double
    let heights: [Float]

    /// Bilinear between the four nearest values. In the outer half of an edge value, that value itself.
    func height(x: Double, y: Double) -> Float {
        let column = (x - firstCentre.x) / columnWidth, row = (firstCentre.y - y) / rowHeight
        guard column >= -0.501, row >= -0.501, column <= Double(columnCount) - 0.499, row <= Double(rowCount) - 0.499 else { return .nan }
        let u = min(max(column, 0), Double(columnCount - 1)), v = min(max(row, 0), Double(rowCount - 1))
        let left = Int(u), top = Int(v), right = min(left + 1, columnCount - 1), bottom = min(top + 1, rowCount - 1)
        let across = Float(u - Double(left)), down = Float(v - Double(top))
        return heights.withUnsafeBufferPointer { h in
            let above = h[top * columnCount + left] * (1 - across) + h[top * columnCount + right] * across
            let below = h[bottom * columnCount + left] * (1 - across) + h[bottom * columnCount + right] * across
            return above * (1 - down) + below * down
        }
    }

    /// Numbers that stand for "no height" in one file or another, and nowhere on Earth is this high or deep.
    static func isHeight(_ value: Double, inMetres factor: Double = 1) -> Bool { value * factor > -1000 && value * factor < 9500 }
}

/// Reads the elevation grids that mapping agencies publish: one value per pixel, in strips or tiles, with the usual lossless compressions.
struct GeoTIFF {
    let columnCount: Int
    let rowCount: Int
    /// The outer edges, in the units of the map grid.
    let bounds: CGRect
    /// The codes the file gives for its horizontal and vertical system. Zero or less when it names none.
    let systemCode: Int
    let verticalCode: Int
    let verticalUnitCode: Int
    /// The unit of the heights in words, when GDAL wrote one.
    let heightUnitName: String?

    private let data: Data
    private let isLittleEndian: Bool
    private let bitsPerSample: Int
    private let sampleFormat: Int
    private let samplesPerPixel: Int
    private let isPlanar: Bool
    private let compression: Int
    private let predictor: Int
    private let blockWidth: Int
    private let blockHeight: Int
    private let blockOffsets: [Int]
    private let blockSizes: [Int]
    private let nodata: Double?

    var columnWidth: Double { bounds.width / Double(columnCount) }
    var rowHeight: Double { bounds.height / Double(rowCount) }

    private struct Problem: LocalizedError { let errorDescription: String? }
    private static let damaged = Problem(errorDescription: "The file is damaged or was not downloaded completely.")

    init(_ data: Data) throws {
        self.data = data
        let little = data.starts(with: [0x49, 0x49])
        isLittleEndian = little
        func integer(_ offset: Int, _ size: Int) throws -> Int {
            guard offset >= 0, size <= 8, offset <= data.count - size else { throw Self.damaged }
            var value: UInt64 = 0
            for index in 0..<size { value = value << 8 | UInt64(data[data.startIndex + offset + (little ? size - 1 - index : index)]) }
            guard let result = Int(exactly: value) else { throw Self.damaged }
            return result
        }
        // Files over 4 GB use a variant with wider numbers.
        let version = try integer(2, 2), isBig = version == 43
        guard version == 42 || isBig else { throw Self.damaged }
        let wide = isBig ? 8 : 4, entrySize = isBig ? 20 : 12
        let directory = try integer(isBig ? 8 : 4, wide), entryCount = try integer(directory, isBig ? 8 : 2)
        guard entryCount < 4096 else { throw Self.damaged }
        var entries: [Int: (type: Int, count: Int, offset: Int)] = [:]
        let typeSizes = [1: 1, 2: 1, 3: 2, 4: 4, 5: 8, 6: 1, 7: 1, 8: 2, 9: 4, 10: 8, 11: 4, 12: 8, 13: 4, 16: 8, 17: 8, 18: 8]
        for index in 0..<entryCount {
            let entry = directory + (isBig ? 8 : 2) + index * entrySize
            let type = try integer(entry + 2, 2), count = try integer(entry + 4, wide)
            guard let size = typeSizes[type] else { continue }
            guard count <= data.count / size else { throw Self.damaged }
            let place = entry + 4 + wide
            entries[try integer(entry, 2)] = (type, count, count * size <= wide ? place : try integer(place, wide))
        }
        func integers(_ tag: Int) throws -> [Int] {
            guard let entry = entries[tag], let size = typeSizes[entry.type] else { return [] }
            return try (0..<entry.count).map { try integer(entry.offset + $0 * size, size) }
        }
        func doubles(_ tag: Int) throws -> [Double] {
            guard let entry = entries[tag], entry.type == 12 else { return [] }
            return try (0..<entry.count).map { index in
                let place = entry.offset + index * 8
                guard place >= 0, place <= data.count - 8 else { throw Self.damaged }
                let bits = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: place, as: UInt64.self) }
                return Double(bitPattern: little ? UInt64(littleEndian: bits) : UInt64(bigEndian: bits))
            }
        }
        func text(_ tag: Int) throws -> String? {
            guard let entry = entries[tag], entry.type == 2 else { return nil }
            guard entry.offset >= 0, entry.offset <= data.count - entry.count else { throw Self.damaged }
            let start = data.startIndex + entry.offset
            return String(decoding: data[start..<(start + entry.count)].prefix { $0 != 0 }, as: UTF8.self)
        }

        let columnCount = try integers(256).first ?? 0, rowCount = try integers(257).first ?? 0
        guard columnCount > 0, rowCount > 0, columnCount < 1 << 24, rowCount < 1 << 24 else { throw Self.damaged }
        self.columnCount = columnCount
        self.rowCount = rowCount
        bitsPerSample = try integers(258).first ?? 1
        sampleFormat = try integers(339).first ?? 1
        samplesPerPixel = max(try integers(277).first ?? 1, 1)
        isPlanar = try integers(284).first == 2
        compression = try integers(259).first ?? 1
        predictor = try integers(317).first ?? 1
        guard bitsPerSample > 8, bitsPerSample <= 64, bitsPerSample % 8 == 0, samplesPerPixel <= 16 else {
            throw Problem(errorDescription: "This is a picture, not heights. Download the terrain model itself (DTM or DEM), not a shaded or coloured map of it.")
        }
        guard [1, 5, 8, 32946, 32773].contains(compression) else {
            let name = [7: "JPEG", 34887: "LERC", 34925: "LZMA", 50000: "Zstandard", 50001: "WebP"][compression] ?? "number \(compression)"
            throw Problem(errorDescription: "This GeoTIFF is compressed with a method BirdieBook cannot read (\(name)). Choose another format when you download it.")
        }
        let isTiled = entries[322] != nil
        blockWidth = isTiled ? try integers(322).first ?? 0 : columnCount
        blockHeight = isTiled ? try integers(323).first ?? 0 : min(try integers(278).first ?? rowCount, rowCount)
        blockOffsets = try integers(isTiled ? 324 : 273)
        blockSizes = try integers(isTiled ? 325 : 279)
        guard blockWidth > 0, blockHeight > 0, blockWidth <= 1 << 24, blockHeight <= 1 << 24,
              blockWidth.multipliedReportingOverflow(by: blockHeight * 128).partialValue < 1 << 36 else { throw Self.damaged }
        let blockCount = ((columnCount + blockWidth - 1) / blockWidth) * ((rowCount + blockHeight - 1) / blockHeight)
        guard blockOffsets.count >= blockCount, blockSizes.count >= blockCount else { throw Self.damaged }
        nodata = try text(42113).flatMap { Double($0.trimmingCharacters(in: .whitespaces)) }
        heightUnitName = try text(42112).flatMap { metadata in
            metadata.range(of: #"(?<=role="unittype">)[^<]+"#, options: .regularExpression).map { String(metadata[$0]) }
        }

        // The directory of the geographic keys holds four numbers for each: key, place of the value, count and value.
        var keys: [Int: Int] = [:]
        let directoryOfKeys = try integers(34735)
        for start in stride(from: 4, to: directoryOfKeys.count - 3, by: 4) where directoryOfKeys[start + 1] == 0 {
            keys[directoryOfKeys[start]] = directoryOfKeys[start + 3]
        }
        func code(_ key: Int) -> Int { keys[key].flatMap { $0 == 32767 ? nil : $0 } ?? 0 }
        systemCode = keys[1024] == 2 ? code(2048) : code(3072)
        verticalCode = code(4096)
        verticalUnitCode = code(4099)

        let scale = try doubles(33550), tie = try doubles(33922), matrix = try doubles(34264)
        var origin = CGPoint.zero, width = 0.0, height = 0.0
        if scale.count >= 2, tie.count >= 6 {
            (width, height) = (scale[0], scale[1])
            origin = CGPoint(x: tie[3] - tie[0] * width, y: tie[4] + tie[1] * height)
        } else if matrix.count >= 8, matrix[1] == 0, matrix[4] == 0 {
            (width, height, origin) = (matrix[0], -matrix[5], CGPoint(x: matrix[3], y: matrix[7]))
        }
        guard width > 0, height > 0, width.isFinite, height.isFinite, origin.x.isFinite, origin.y.isFinite else {
            throw Problem(errorDescription: "This TIFF does not say where on the map it belongs. Download it as GeoTIFF.")
        }
        // Positions can be those of the middle of a pixel instead of its corner.
        if keys[1025] == 2 { origin.x -= width / 2; origin.y += height / 2 }
        bounds = CGRect(x: origin.x, y: origin.y - Double(rowCount) * height, width: Double(columnCount) * width, height: Double(rowCount) * height)
    }

    /// The part of the grid that covers an area. Only the blocks in it are decompressed, because files can cover 100 km².
    func raster(covering area: CGRect) throws -> ElevationRaster? {
        let area = area.insetBy(dx: -2 * columnWidth, dy: -2 * rowHeight).intersection(bounds)
        guard !area.isNull, area.width > 0, area.height > 0 else { return nil }
        let left = max(Int((area.minX - bounds.minX) / columnWidth), 0), right = min(Int(((area.maxX - bounds.minX) / columnWidth).rounded(.up)), columnCount)
        let top = max(Int((bounds.maxY - area.maxY) / rowHeight), 0), bottom = min(Int(((bounds.maxY - area.minY) / rowHeight).rounded(.up)), rowCount)
        guard left < right, top < bottom else { return nil }
        let width = right - left
        var heights = [Float](repeating: .nan, count: width * (bottom - top))
        let blocksAcross = (columnCount + blockWidth - 1) / blockWidth
        let blocks = (top / blockHeight...(bottom - 1) / blockHeight).flatMap { row in
            (left / blockWidth...(right - 1) / blockWidth).map { (column: $0, row: row) }
        }
        var failed = [Bool](repeating: false, count: blocks.count)
        heights.withUnsafeMutableBufferPointer { heights in
            failed.withUnsafeMutableBufferPointer { failed in
                // Each block writes to pixels of its own.
                nonisolated(unsafe) let heights = heights, failed = failed
                DispatchQueue.concurrentPerform(iterations: blocks.count) { index in
                    let block = blocks[index], number = block.row * blocksAcross + block.column
                    guard blockSizes[number] > 0 else { return } // Left out of the file, because it holds no heights.
                    guard let bytes = decodedBlock(number) else { failed[index] = true; return }
                    let firstRow = max(block.row * blockHeight, top), lastRow = min((block.row + 1) * blockHeight, bottom)
                    let firstColumn = max(block.column * blockWidth, left), lastColumn = min((block.column + 1) * blockWidth, right)
                    let step = isPlanar ? 1 : samplesPerPixel
                    bytes.withUnsafeBytes { bytes in
                        for row in firstRow..<lastRow {
                            let start = (row - block.row * blockHeight) * blockWidth - block.column * blockWidth
                            for column in firstColumn..<lastColumn {
                                let value = value(bytes, (start + column) * step)
                                if value != nodata, value.isFinite, abs(value) < 100_000 {
                                    heights[(row - top) * width + column - left] = Float(value)
                                }
                            }
                        }
                    }
                }
            }
        }
        guard !failed.contains(true) else { throw Self.damaged }
        return ElevationRaster(
            columnCount: width, rowCount: bottom - top,
            firstCentre: CGPoint(x: bounds.minX + (Double(left) + 0.5) * columnWidth, y: bounds.maxY - (Double(top) + 0.5) * rowHeight),
            columnWidth: columnWidth, rowHeight: rowHeight, heights: heights)
    }

    /// Decoded blocks are in the byte order of this Mac.
    private func value(_ bytes: UnsafeRawBufferPointer, _ index: Int) -> Double {
        switch (sampleFormat, bitsPerSample) {
        case (3, 32): Double(bytes.loadUnaligned(fromByteOffset: index * 4, as: Float.self))
        case (3, 64): bytes.loadUnaligned(fromByteOffset: index * 8, as: Double.self)
        case (2, 16): Double(bytes.loadUnaligned(fromByteOffset: index * 2, as: Int16.self))
        case (2, 32): Double(bytes.loadUnaligned(fromByteOffset: index * 4, as: Int32.self))
        case (1, 16): Double(bytes.loadUnaligned(fromByteOffset: index * 2, as: UInt16.self))
        case (1, 32): Double(bytes.loadUnaligned(fromByteOffset: index * 4, as: UInt32.self))
        default: .nan
        }
    }

    // MARK: Decompression

    private func decodedBlock(_ number: Int) -> [UInt8]? {
        let sampleSize = bitsPerSample / 8, step = isPlanar ? 1 : samplesPerPixel, rowSize = blockWidth * step * sampleSize
        // Only the last strip may be shorter than the others.
        let rows = blockWidth == columnCount ? min(blockHeight, rowCount - number * blockHeight) : blockHeight
        let size = rowSize * (rows > 0 ? rows : blockHeight), offset = blockOffsets[number]
        guard offset >= 0, blockSizes[number] <= data.count, offset <= data.count - blockSizes[number] else { return nil }
        let packed = data[(data.startIndex + offset)..<(data.startIndex + offset + blockSizes[number])]
        var bytes: [UInt8]
        switch compression {
        case 1: bytes = Array(packed)
        case 5: bytes = Self.unpackLZW(packed, size: size)
        case 32773: bytes = Self.unpackBits(packed, size: size)
        default:
            // The framework expects the bare stream, without the two bytes before it.
            guard packed.count > 2, let unpacked = Self.inflate(packed.dropFirst(2), size: size) else { return nil }
            bytes = unpacked
        }
        guard bytes.count >= size else { return nil }

        if predictor == 3 {
            // Differences of bytes, with all first bytes of the numbers in a row together, then all second bytes and so on.
            var row = [UInt8](repeating: 0, count: rowSize)
            let valuesPerRow = blockWidth * step
            for start in stride(from: 0, to: size, by: rowSize) {
                for index in step..<max(rowSize, step) { bytes[start + index] &+= bytes[start + index - step] }
                for value in 0..<valuesPerRow {
                    for byte in 0..<sampleSize { row[value * sampleSize + sampleSize - 1 - byte] = bytes[start + byte * valuesPerRow + value] }
                }
                bytes.replaceSubrange(start..<(start + rowSize), with: row)
            }
            return bytes
        }
        if !isLittleEndian {
            for start in stride(from: 0, to: size, by: sampleSize) { bytes[start..<(start + sampleSize)].reverse() }
        }
        if predictor == 2 {
            bytes.withUnsafeMutableBytes { raw in
                func addUp<T: FixedWidthInteger>(_ type: T.Type) {
                    let values = raw.bindMemory(to: type), valuesPerRow = blockWidth * step
                    for start in stride(from: 0, to: size / sampleSize, by: valuesPerRow) {
                        for index in step..<max(valuesPerRow, step) { values[start + index] &+= values[start + index - step] }
                    }
                }
                switch sampleSize {
                case 2: addUp(UInt16.self)
                case 4: addUp(UInt32.self)
                default: addUp(UInt64.self)
                }
            }
        }
        return bytes
    }

    private static func inflate(_ packed: Data, size: Int) -> [UInt8]? {
        var result = [UInt8](repeating: 0, count: size)
        let count = result.withUnsafeMutableBufferPointer { target in
            packed.withUnsafeBytes { source in
                compression_decode_buffer(target.baseAddress!, size, source.bindMemory(to: UInt8.self).baseAddress!, packed.count, nil, COMPRESSION_ZLIB)
            }
        }
        return count == size ? result : nil
    }

    private static func unpackBits(_ packed: Data, size: Int) -> [UInt8] {
        var result: [UInt8] = []
        result.reserveCapacity(size)
        var index = packed.startIndex
        while index < packed.endIndex, result.count < size {
            let control = Int(Int8(bitPattern: packed[index]))
            index += 1
            if control >= 0 {
                let end = min(index + control + 1, packed.endIndex)
                result.append(contentsOf: packed[index..<end])
                index = end
            } else if control > -128, index < packed.endIndex {
                result.append(contentsOf: repeatElement(packed[index], count: 1 - control))
                index += 1
            }
        }
        return result
    }

    private static func unpackLZW(_ packed: Data, size: Int) -> [UInt8] {
        // Every code is a piece of what has been written before, so its place and length there are all that is stored.
        var result = [UInt8](repeating: 0, count: size)
        var starts = [Int](repeating: 0, count: 4098), lengths = [Int](repeating: 0, count: 4098)
        var written = 0, next = 258, width = 9, buffer = 0, bitCount = 0
        var previous: (start: Int, length: Int)?
        packed.withUnsafeBytes { packed in
            result.withUnsafeMutableBufferPointer { result in
                for byte in packed {
                    buffer = (buffer << 8 | Int(byte)) & 0xFF_FFFF
                    bitCount += 8
                    guard bitCount >= width else { continue }
                    bitCount -= width
                    let code = buffer >> bitCount & (1 << width - 1)
                    if code == 257 { return }
                    if code == 256 {
                        (next, width, previous) = (258, 9, nil)
                        continue
                    }
                    let start = written
                    var length = 1
                    if code < 256 {
                        guard written < size else { return }
                        result[written] = UInt8(code)
                    } else {
                        guard let previous, code <= next else { return }
                        // The newest code is the previous piece and its own first byte, which directly follows it.
                        let source = code < next ? starts[code] : previous.start
                        length = code < next ? lengths[code] : previous.length + 1
                        for index in 0..<min(length, size - written) { result[written + index] = result[source + index] }
                    }
                    if let previous, next < 4097 {
                        (starts[next], lengths[next]) = (previous.start, previous.length + 1)
                        next += 1
                        if next + 1 >= 1 << width, width < 12 { width += 1 }
                    }
                    written = min(written + length, size)
                    previous = (start, length)
                    if written == size { return }
                }
            }
        }
        return Array(result.prefix(written))
    }
}
