import AppKit
import CoreGraphics

/// Satellite photos of any place on earth from different years, from Esri's World Imagery Wayback archive.
///
/// Esri publishes a new version of its world map every few weeks. Most versions change nothing at a given place, so the
/// ones worth choosing from have to be looked up for each place.
actor EsriImagery {
    static let shared = EsriImagery()
    static let credit = "Esri, Vantor, Earthstar Geographics and the GIS User Community"

    /// One version of the world map.
    struct Release: Sendable {
        let number: Int
        let published: Date
        fileprivate let metadata: URL
    }

    /// A photo of one place, with the newest release that shows it.
    struct Photo: Identifiable, Equatable, Sendable {
        let release: Int
        /// When the photo was taken. Nil when Esri did not say.
        let taken: Date?
        let published: Date

        var id: Int { release }
        var name: String {
            taken.map { Self.format($0, "d MMM yyyy") } ?? "Published \(Self.format(published, "MMM yyyy"))"
        }

        private static func format(_ date: Date, _ pattern: String) -> String {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_GB")
            formatter.timeZone = .gmt
            formatter.dateFormat = pattern
            return formatter.string(from: date)
        }
    }

    /// What there is to see of one place.
    struct History: Sendable {
        /// All different photos, newest first.
        let photos: [Photo]
        /// The releases that changed something here, newest first, with the photo each of them brought.
        fileprivate let changes: [(published: Date, photo: Photo)]

        fileprivate init(_ releases: [Release], dates: [Int: Date]) {
            // The same photo is often published again with other colours. The newest is usually the best.
            var photos: [Photo] = [], changes: [(published: Date, photo: Photo)] = []
            for release in releases {
                let taken = dates[release.number]
                let known = taken == nil ? nil : photos.first { $0.taken == taken }
                let photo = known ?? Photo(release: release.number, taken: taken, published: release.published)
                if known == nil { photos.append(photo) }
                changes.append((release.published, photo))
            }
            self.photos = photos.sorted { $0.taken ?? $0.published > $1.taken ?? $1.published }
            self.changes = changes
        }

        /// The photo of this place in a release, which may have been chosen for another place.
        fileprivate func photo(publishedBy date: Date) -> Photo? { changes.first { $0.published <= date }?.photo }
    }

    /// A square of the world map in Web Mercator, counted from the north-west corner.
    struct Tile: Hashable, Sendable {
        let zoom: Int, column: Int, row: Int
        static let size = 256

        var parent: Tile { Tile(zoom: zoom - 1, column: column / 2, row: row / 2) }

        /// Where a place lies on the world map at a zoom level, in pixels from the north-west corner.
        static func pixel(of point: GeographicPoint, zoom: Int) -> CGPoint {
            let width = Double(size) * pow(2, Double(zoom))
            let latitude = min(max(point.latitude, -85), 85) * .pi / 180
            return CGPoint(x: (point.longitude + 180) / 360 * width, y: (1 - asinh(tan(latitude)) / .pi) / 2 * width)
        }

        static func containing(_ point: GeographicPoint, zoom: Int) -> Tile {
            let pixel = pixel(of: point, zoom: zoom)
            return Tile(zoom: zoom, column: Int(pixel.x) / size, row: Int(pixel.y) / size)
        }
    }

    private struct ReleaseTile: Hashable { let release: Int, tile: Tile }

    private static let archive = "https://wayback.maptiles.arcgis.com/arcgis/rest/services/World_Imagery"
    private static let releaseList = URL(string: "https://s3-us-west-2.amazonaws.com/config.maptiles.arcgis.com/waybackconfig.json")!
    /// Tiles of about 150 m, small enough to tell the photos of one hole apart.
    private static let lookupZoom = 17
    /// Below this, the photo is too coarse to be of use.
    static let coarsestZoom = 12
    /// Above this, Esri fills the map with other photos, which do not change with the release. In Latvia that is one from
    /// 2016, whatever date was chosen.
    static let finestZoom = 19

    private let session: URLSession = {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 15
        // Each tile takes the server about half a second, so many are asked for at the same time.
        configuration.httpMaximumConnectionsPerHost = 20
        configuration.urlCache = URLCache(memoryCapacity: 50_000_000, diskCapacity: 400_000_000, directory: nil)
        return URLSession(configuration: configuration)
    }()
    private var loadedReleases: [Release]?
    private var loadedChanges: [Tile: [Release]] = [:]
    /// Kept going when nobody waits for them any more, because the answer is likely to be needed again.
    private var dateLookups: [URL: Task<Date?, Never>] = [:]
    /// Tiles that Esri does not have, so that the tiles inside them are not asked for either.
    private var missingTiles: Set<ReleaseTile> = []

    // MARK: Which photos there are

    /// The photos of a place. They come at once, and again with every date that is found, because Esri can take long to give those.
    nonisolated func histories(at point: GeographicPoint) -> AsyncThrowingStream<History, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let changes = try await changes(at: Tile.containing(point, zoom: Self.lookupZoom))
                    await withTaskGroup(of: (Int, Date?).self) { group in
                        for release in changes { group.addTask { (release.number, await self.dateTaken(release, at: point)) } }
                        var dates: [Int: Date] = [:]
                        continuation.yield(History(changes, dates: dates))
                        for await (number, date) in group where date != nil {
                            dates[number] = date
                            continuation.yield(History(changes, dates: dates))
                        }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func changes(at tile: Tile) async throws -> [Release] {
        if let changes = loadedChanges[tile] { return changes }
        let releases = try await releases()
        // Looked up in parts at the same time, because each answer only tells where to look next.
        let partLength = 25
        let changes = try await withThrowingTaskGroup(of: [Release].self) { group in
            for start in stride(from: 0, to: releases.count, by: partLength) {
                group.addTask { try await self.changes(of: tile, in: releases, indices: start..<min(start + partLength, releases.count)) }
            }
            var found: [Int: Release] = [:]
            for try await part in group { for release in part { found[release.number] = release } }
            return found.values.sorted { $0.published > $1.published }
        }
        loadedChanges[tile] = changes
        return changes
    }

    /// The releases in which a tile changed, starting from each of some positions in the list.
    private func changes(of tile: Tile, in releases: [Release], indices: Range<Int>) async throws -> [Release] {
        struct Answer: Decodable { let data: [Int], select: [Int]? }
        var changes: [Release] = []
        var index = indices.lowerBound
        while index < indices.upperBound {
            let url = URL(string: "\(Self.archive)/MapServer/tilemap/\(releases[index].number)/\(tile.zoom)/\(tile.row)/\(tile.column)")!
            let answer = try JSONDecoder().decode(Answer.self, from: await storedData(from: url))
            // Esri names the release in which this place last changed, and everything in between looks the same.
            let first = releases[index...].firstIndex { $0.number == answer.select?.first } ?? index
            if answer.data.first == 1 { changes.append(releases[first]) }
            index = first + 1
        }
        return changes
    }

    func photo(shownBy release: Int, in history: History) async throws -> Photo? {
        guard let published = try await releases().first(where: { $0.number == release })?.published else { return nil }
        return history.photo(publishedBy: published)
    }

    private func releases() async throws -> [Release] {
        if let loadedReleases { return loadedReleases }
        struct Entry: Decodable { let itemTitle: String, metadataLayerUrl: URL }
        let entries = try JSONDecoder().decode([String: Entry].self, from: await data(from: Self.releaseList))
        // The titles look like "World Imagery (Wayback 2026-12-17)".
        let releases = entries.compactMap { number, entry -> Release? in
            guard let number = Int(number), let day = entry.itemTitle.range(of: #"\d{4}-\d{2}-\d{2}"#, options: .regularExpression),
                  let published = try? Date("\(entry.itemTitle[day])T00:00:00Z", strategy: .iso8601) else { return nil }
            return Release(number: number, published: published, metadata: entry.metadataLayerUrl)
        }.sorted { $0.published > $1.published }
        guard !releases.isEmpty else { throw CourseError(errorDescription: "Esri's list of satellite photos was not understood.") }
        loadedReleases = releases
        return releases
    }

    private func dateTaken(_ release: Release, at point: GeographicPoint) async -> Date? {
        struct Answer: Decodable {
            struct Feature: Decodable { let attributes: Attributes }
            struct Attributes: Decodable { let SRC_DATE2: Double? }
            let features: [Feature]
        }
        // Layer 0 holds the dates for zoom level 23, layer 1 those for 22, and so on.
        var url = release.metadata.appendingPathComponent("\(23 - Self.lookupZoom)/query")
        url.append(queryItems: [
            URLQueryItem(name: "f", value: "json"), URLQueryItem(name: "outFields", value: "SRC_DATE2"),
            URLQueryItem(name: "geometry", value: "\(point.longitude),\(point.latitude)"), URLQueryItem(name: "inSR", value: "4326"),
            URLQueryItem(name: "geometryType", value: "esriGeometryPoint"), URLQueryItem(name: "spatialRel", value: "esriSpatialRelIntersects"),
            URLQueryItem(name: "returnGeometry", value: "false"),
        ])
        let lookup = dateLookups[url] ?? Task { [url] in
            // This server often does not answer the first time.
            for _ in 1...3 {
                guard let data = try? await storedData(from: url, timeout: 8), let answer = try? JSONDecoder().decode(Answer.self, from: data) else { continue }
                return answer.features.first?.attributes.SRC_DATE2.map { Date(timeIntervalSince1970: $0 / 1000) }
            }
            return nil
        }
        dateLookups[url] = lookup
        let date = await lookup.value
        if date == nil { dateLookups[url] = nil } // It may come through the next time.
        return date
    }

    // MARK: Tiles

    /// A tile as an image file. Where there is no photo this sharp, it is an enlarged part of a coarser one.
    func imageData(of tile: Tile, release: Int) async throws -> Data {
        var source = tile
        while source.zoom > Self.finestZoom { source = source.parent }
        while true {
            if let data = try await storedData(of: source, release: release) {
                return source == tile ? data : try Self.part(tile, of: source, data)
            }
            guard source.zoom > Self.coarsestZoom else { throw CourseError(errorDescription: "Esri has no satellite photo of this place.") }
            source = source.parent
        }
    }

    /// Nil when Esri does not have the tile.
    private func storedData(of tile: Tile, release: Int) async throws -> Data? {
        let ancestors = sequence(first: tile) { $0.zoom > Self.coarsestZoom ? $0.parent : nil }
        if ancestors.contains(where: { missingTiles.contains(ReleaseTile(release: release, tile: $0)) }) { return nil }
        let url = URL(string: "\(Self.archive)/WMTS/1.0.0/default028mm/MapServer/tile/\(release)/\(tile.zoom)/\(tile.row)/\(tile.column)")!
        // A tile of a release never changes, so a stored one is always good.
        let request = URLRequest(url: url, cachePolicy: .returnCacheDataElseLoad)
        let (data, response) = try await session.data(for: request)
        switch (response as? HTTPURLResponse)?.statusCode {
        case 200: return data
        case 404:
            missingTiles.insert(ReleaseTile(release: release, tile: tile))
            return nil
        case let code: throw CourseError(errorDescription: "Esri answered with error \(code ?? 0).")
        }
    }

    private static func part(_ tile: Tile, of ancestor: Tile, _ data: Data) throws -> Data {
        let count = 1 << (tile.zoom - ancestor.zoom)
        let width = Double(Tile.size) / Double(count)
        guard let image = NSBitmapImageRep(data: data)?.cgImage,
              let context = CGContext(data: nil, width: Tile.size, height: Tile.size, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw CourseError(errorDescription: "The satellite image could not be read.")
        }
        let left = Double(tile.column - ancestor.column * count) * width, top = Double(tile.row - ancestor.row * count) * width
        // The whole ancestor is drawn enlarged, so that neighbouring parts blend into each other. Core Graphics counts from the bottom.
        context.interpolationQuality = .high
        context.scaleBy(x: CGFloat(count), y: CGFloat(count))
        context.draw(image, in: CGRect(x: -left, y: top + width - Double(Tile.size), width: Double(Tile.size), height: Double(Tile.size)))
        guard let result = context.makeImage(),
              let jpeg = NSBitmapImageRep(cgImage: result).representation(using: .jpeg, properties: [.compressionFactor: 0.9]) else {
            throw CourseError(errorDescription: "The satellite image could not be read.")
        }
        return jpeg
    }

    /// One photo of an area, with the place of its top left corner on the world map in pixels of that zoom level.
    func image(of points: [GeographicPoint], pixelsPerMetre: Double, release: Int) async throws -> (image: CGImage, origin: CGPoint, zoom: Int) {
        let metresPerPixel = 156_543.034 * cos(points[0].latitude * .pi / 180)
        let zoom = min(max(Int(log2(metresPerPixel * pixelsPerMetre).rounded(.up)), Self.coarsestZoom), Self.finestZoom)
        let area = boundingBox(of: points.map { Tile.pixel(of: $0, zoom: zoom) }).integral
        let size = Tile.size
        guard let context = CGContext(data: nil, width: Int(area.width), height: Int(area.height), bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw CourseError(errorDescription: "The satellite image could not be read.")
        }
        let tiles = (Int(area.minY) / size...Int(area.maxY) / size).flatMap { row in
            (Int(area.minX) / size...Int(area.maxX) / size).map { Tile(zoom: zoom, column: $0, row: row) }
        }
        try await withThrowingTaskGroup(of: (Tile, Data).self) { group in
            for tile in tiles { group.addTask { (tile, try await self.imageData(of: tile, release: release)) } }
            for try await (tile, data) in group {
                guard let image = NSBitmapImageRep(data: data)?.cgImage else { throw CourseError(errorDescription: "The satellite image could not be read.") }
                context.draw(image, in: CGRect(x: Double(tile.column * size) - area.minX, y: area.maxY - Double((tile.row + 1) * size),
                                               width: Double(size), height: Double(size)))
            }
        }
        guard let image = context.makeImage() else { throw CourseError(errorDescription: "The satellite image could not be read.") }
        return (image, area.origin, zoom)
    }

    /// For what never changes once it has been published.
    private func storedData(from url: URL, timeout: TimeInterval = 15) async throws -> Data {
        try await data(from: url, policy: .returnCacheDataElseLoad, timeout: timeout)
    }

    private func data(from url: URL, policy: URLRequest.CachePolicy = .useProtocolCachePolicy, timeout: TimeInterval = 15) async throws -> Data {
        let (data, response) = try await session.data(for: URLRequest(url: url, cachePolicy: policy, timeoutInterval: timeout))
        guard let status = (response as? HTTPURLResponse)?.statusCode, status == 200 else {
            throw CourseError(errorDescription: "Esri answered with error \((response as? HTTPURLResponse)?.statusCode ?? 0).")
        }
        return data
    }
}
