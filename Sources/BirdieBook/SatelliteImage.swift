import AppKit
import MapKit

/// The piece of ground behind a page drawing, given by the corners of the drawing.
struct SatelliteArea: Hashable {
    let corners: [GeographicPoint]
}

/// An Apple Maps photo and where three of its points are on the ground, so that it can be turned and scaled to fit a page.
struct SatelliteImage {
    private let image: CGImage
    private let size: CGSize
    private let references: [(ground: GeographicPoint, image: CGPoint)]

    @MainActor private static var loadedImages: [SatelliteArea: SatelliteImage] = [:]

    @MainActor static func load(_ area: SatelliteArea) async throws -> SatelliteImage {
        if let image = loadedImages[area] { return image }
        let projection = LocalMetreProjection(origin: area.corners[0])
        let bounds = boundingBox(of: area.corners.map(projection.metres))
        let middle = projection.geographicPoint(fromMetres: CGPoint(x: bounds.midX, y: bounds.midY))
        let options = MKMapSnapshotter.Options()
        options.preferredConfiguration = MKImageryMapConfiguration()
        // A little extra keeps the drawing filled when the map is rounded to a slightly different area.
        options.region = MKCoordinateRegion(center: middle.coordinate, latitudinalMeters: bounds.height * 1.1,
                                            longitudinalMeters: bounds.width * 1.1)
        // Apple Maps does not zoom in beyond about 4 points per metre, and 700 points is sharp enough for print.
        let pointsPerMetre = min(4, 700 / max(bounds.width, bounds.height))
        options.size = CGSize(width: bounds.width * 1.1 * pointsPerMetre, height: bounds.height * 1.1 * pointsPerMetre)

        let snapshot = try await MKMapSnapshotter(options: options).start()
        // A JPEG is stored in the PDF as it is. Without it, a book takes hundreds of megabytes.
        guard let photo = snapshot.image.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let jpeg = NSBitmapImageRep(cgImage: photo).representation(using: .jpeg, properties: [.compressionFactor: 0.8]),
              let provider = CGDataProvider(data: jpeg as CFData),
              let image = CGImage(jpegDataProviderSource: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else {
            throw CourseError(errorDescription: "The satellite image could not be read.")
        }
        let references = [CGPoint(x: bounds.midX, y: bounds.midY), CGPoint(x: bounds.maxX, y: bounds.midY), CGPoint(x: bounds.midX, y: bounds.maxY)]
            .map(projection.geographicPoint)
            .map { (ground: $0, image: snapshot.point(for: $0.coordinate)) }
        let satelliteImage = SatelliteImage(image: image, size: snapshot.image.size, references: references)
        loadedImages[area] = satelliteImage
        return satelliteImage
    }

    func draw(in context: CGContext, pagePosition: (GeographicPoint) -> CGPoint) {
        func transform(_ points: [CGPoint]) -> CGAffineTransform {
            CGAffineTransform(a: points[1].x - points[0].x, b: points[1].y - points[0].y,
                              c: points[2].x - points[0].x, d: points[2].y - points[0].y, tx: points[0].x, ty: points[0].y)
        }
        context.saveGState()
        context.concatenate(transform(references.map(\.image)).inverted().concatenating(transform(references.map { pagePosition($0.ground) })))
        context.draw(image, in: CGRect(origin: .zero, size: size))
        context.restoreGState()
    }
}
