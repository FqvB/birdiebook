import AppKit
import MapKit

/// The piece of ground behind a page drawing, given by the corners of the drawing.
struct SatelliteArea: Hashable {
    let corners: [GeographicPoint]
}

/// A satellite photo and where three of its points are on the ground, so that it can be turned and scaled to fit a page.
struct SatelliteImage: @unchecked Sendable {
    private let image: CGImage
    private let size: CGSize
    private let references: [(ground: GeographicPoint, image: CGPoint)]

    @MainActor private static var loadedImages: [Source: SatelliteImage] = [:]

    private struct Source: Hashable {
        let area: SatelliteArea
        let esriRelease: Int?
    }

    /// Loads a photo from Apple Maps, or from a release of Esri's world map.
    @MainActor static func load(_ area: SatelliteArea, esriRelease: Int?) async throws -> SatelliteImage {
        let source = Source(area: area, esriRelease: esriRelease)
        if let image = loadedImages[source] { return image }
        let projection = LocalMetreProjection(origin: area.corners[0])
        let bounds = boundingBox(of: area.corners.map(projection.metres))
        let middle = projection.geographicPoint(fromMetres: CGPoint(x: bounds.midX, y: bounds.midY))
        let referencePoints = [CGPoint(x: bounds.midX, y: bounds.midY), CGPoint(x: bounds.maxX, y: bounds.midY), CGPoint(x: bounds.midX, y: bounds.maxY)]
            .map(projection.geographicPoint)
        let satelliteImage: SatelliteImage
        if let esriRelease {
            let corners = bounds.insetBy(dx: -0.02 * bounds.width, dy: -0.02 * bounds.height).corners.map(projection.geographicPoint)
            let photo = try await EsriImagery.shared.image(of: corners, pixelsPerMetre: min(6, 1400 / max(bounds.width, bounds.height)), release: esriRelease)
            let height = Double(photo.image.height)
            satelliteImage = SatelliteImage(image: try compressed(photo.image), size: CGSize(width: Double(photo.image.width), height: height), references: referencePoints.map {
                let pixel = EsriImagery.Tile.pixel(of: $0, zoom: photo.zoom)
                return (ground: $0, image: CGPoint(x: pixel.x - photo.origin.x, y: height - (pixel.y - photo.origin.y)))
            })
        } else {
            satelliteImage = try await loadFromAppleMaps(bounds, middle: middle, referencePoints)
        }
        loadedImages[source] = satelliteImage
        return satelliteImage
    }

    @MainActor private static func loadFromAppleMaps(_ bounds: CGRect, middle: GeographicPoint, _ referencePoints: [GeographicPoint]) async throws -> SatelliteImage {
        let options = MKMapSnapshotter.Options()
        options.preferredConfiguration = MKImageryMapConfiguration()
        // A little extra keeps the drawing filled when the map is rounded to a slightly different area.
        options.region = MKCoordinateRegion(center: middle.coordinate, latitudinalMeters: bounds.height * 1.1,
                                            longitudinalMeters: bounds.width * 1.1)
        // Apple Maps does not zoom in beyond about 4 points per metre, and 700 points is sharp enough for print.
        let pointsPerMetre = min(4, 700 / max(bounds.width, bounds.height))
        options.size = CGSize(width: bounds.width * 1.1 * pointsPerMetre, height: bounds.height * 1.1 * pointsPerMetre)

        let snapshot = try await MKMapSnapshotter(options: options).start()
        guard let photo = snapshot.image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            throw CourseError(errorDescription: "The satellite image could not be read.")
        }
        return SatelliteImage(image: try compressed(photo), size: snapshot.image.size,
                              references: referencePoints.map { (ground: $0, image: snapshot.point(for: $0.coordinate)) })
    }

    /// A JPEG is stored in the PDF as it is. Without it, a book takes hundreds of megabytes.
    private static func compressed(_ photo: CGImage) throws -> CGImage {
        guard let jpeg = NSBitmapImageRep(cgImage: photo).representation(using: .jpeg, properties: [.compressionFactor: 0.8]),
              let provider = CGDataProvider(data: jpeg as CFData),
              let image = CGImage(jpegDataProviderSource: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else {
            throw CourseError(errorDescription: "The satellite image could not be read.")
        }
        return image
    }

    /// Turns metres on the ground into positions in the photo, in points from its bottom left corner.
    func transformFromGround(_ projection: LocalMetreProjection) -> CGAffineTransform {
        Self.transform(references.map { projection.metres(from: $0.ground) }).inverted().concatenating(Self.transform(references.map(\.image)))
    }

    /// The colours of the photo from the top left, as lightness, green to red and blue to yellow (CIELAB).
    func pixels() -> (colours: [SIMD3<Float>], width: Int, height: Int, scale: Double)? {
        let width = image.width, height = image.height
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        guard let colourSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: &bytes, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: colourSpace, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let linear = (0...255).map { value -> Float in
            let share = Float(value) / 255
            return share <= 0.04045 ? share / 12.92 : pow((share + 0.055) / 1.055, 2.4)
        }
        func curve(_ value: Float) -> Float { value > 0.008856 ? cbrtf(value) : 7.787 * value + 16 / 116 }
        let colours = (0..<width * height).map { index -> SIMD3<Float> in
            let red = linear[Int(bytes[index * 4])], green = linear[Int(bytes[index * 4 + 1])], blue = linear[Int(bytes[index * 4 + 2])]
            let x = curve((0.4124 * red + 0.3576 * green + 0.1805 * blue) / 0.9505)
            let y = curve(0.2126 * red + 0.7152 * green + 0.0722 * blue)
            let z = curve((0.0193 * red + 0.1192 * green + 0.9505 * blue) / 1.089)
            return SIMD3(116 * y - 16, 500 * (x - y), 200 * (y - z))
        }
        return (colours, width, height, Double(width) / size.width)
    }

    /// Takes the unit square to three points: its corner, the end of its bottom side and the end of its left side.
    private static func transform(_ points: [CGPoint]) -> CGAffineTransform {
        CGAffineTransform(a: points[1].x - points[0].x, b: points[1].y - points[0].y,
                          c: points[2].x - points[0].x, d: points[2].y - points[0].y, tx: points[0].x, ty: points[0].y)
    }

    func draw(in context: CGContext, pagePosition: (GeographicPoint) -> CGPoint) {
        context.saveGState()
        context.concatenate(Self.transform(references.map(\.image)).inverted()
            .concatenating(Self.transform(references.map { pagePosition($0.ground) })))
        context.draw(image, in: CGRect(origin: .zero, size: size))
        context.restoreGState()
    }
}
