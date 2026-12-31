import MapKit
import SwiftUI

/// Lays Esri's photos over those of Apple Maps, below everything that is drawn on the map.
///
/// SwiftUI's map cannot show photos from elsewhere, so this reaches for the AppKit map inside it.
struct EsriMapLayer: NSViewRepresentable {
    /// Nil shows Apple Maps.
    let release: Int?

    func makeNSView(context: Context) -> LayerView { LayerView() }
    func updateNSView(_ view: LayerView, context: Context) { view.show(release) }

    final class LayerView: NSView {
        private var release: Int?
        private var overlay: EsriOverlay?
        private weak var map: MKMapView?
        private var delegate: MapDelegate?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            update()
        }

        func show(_ release: Int?) {
            self.release = release
            update()
        }

        private func update(attemptsLeft: Int = 20) {
            guard let content = window?.contentView, release != nil || overlay != nil else { return }
            guard let map = map?.window === window ? map : ZoomForwarder.ForwardingView.map(in: content) else {
                // The map can come into the window a moment later than this view.
                if attemptsLeft > 0 {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in self?.update(attemptsLeft: attemptsLeft - 1) }
                }
                return
            }
            if self.map !== map { overlay = nil }
            self.map = map
            guard overlay?.release != release else { return }
            if let overlay { map.removeOverlay(overlay) }
            overlay = nil
            guard let release else { return }
            if let original = map.delegate as? MKMapViewDelegate & NSObject, !(original is MapDelegate) {
                delegate = MapDelegate(original)
                map.delegate = delegate
            }
            let overlay = EsriOverlay(release: release)
            map.insertOverlay(overlay, at: 0, level: .aboveRoads)
            self.overlay = overlay
        }
    }

    /// Draws the photos and leaves everything else to the delegate that SwiftUI gave the map.
    private final class MapDelegate: NSObject, MKMapViewDelegate {
        private let original: MKMapViewDelegate & NSObject

        init(_ original: MKMapViewDelegate & NSObject) { self.original = original }

        override func responds(to selector: Selector!) -> Bool { super.responds(to: selector) || original.responds(to: selector) }
        override func forwardingTarget(for selector: Selector!) -> Any? { original }

        func mapView(_ map: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            if let overlay = overlay as? EsriOverlay { return EsriOverlayRenderer(overlay) }
            return original.mapView?(map, rendererFor: overlay) ?? MKOverlayRenderer(overlay: overlay)
        }
    }
}

/// A tile overlay only because that is the kind that can keep Apple's own photo from being drawn below it.
private final class EsriOverlay: MKTileOverlay {
    let release: Int

    init(release: Int) {
        self.release = release
        super.init(urlTemplate: nil)
        canReplaceMapContent = true
    }

    override func loadTile(at path: MKTileOverlayPath, result: @escaping (Data?, Error?) -> Void) { result(nil, nil) }
}

/// Draws the photo of one release. Until a tile has been loaded, the same place in a coarser tile takes its place.
///
/// MapKit has a renderer for tiles, but that leaves gaps while zooming, through which the photo of Apple Maps shows.
private final class EsriOverlayRenderer: MKOverlayRenderer {
    private typealias Tile = EsriImagery.Tile
    /// Coarse enough for a hole to be a few tiles, which are loaded first. Coarser ones often show a photo from another date.
    private static let previewZoom = 16

    private let release: Int
    private let images = NSCache<NSString, CGImage>()
    private let lock = NSLock()
    private var tilesBeingLoaded: Set<Tile> = []

    init(_ overlay: EsriOverlay) {
        release = overlay.release
        images.countLimit = 800
        super.init(overlay: overlay)
    }

    /// MapKit calls this on several threads at once.
    override func draw(_ mapRect: MKMapRect, zoomScale: MKZoomScale, in context: CGContext) {
        context.setFillColor(gray: 0.3, alpha: 1)
        context.fill(rect(for: mapRect))
        context.interpolationQuality = .high
        context.setShouldAntialias(false) // Would leave thin lines between the tiles.
        // At zoom level 20, a pixel of a tile is as wide as a map point.
        let sharpest = 20 + Int(log2(zoomScale * contentScaleFactor).rounded())
        let zoom = min(max(sharpest, EsriImagery.coarsestZoom), EsriImagery.finestZoom)
        for tile in tiles(in: mapRect, zoom: zoom) {
            if let image = image(of: tile) {
                draw(image, of: tile, in: context)
                continue
            }
            let coarserTiles = sequence(first: tile) { $0.zoom > EsriImagery.coarsestZoom ? $0.parent : nil }.dropFirst()
            if let (coarser, image) = coarserTiles.lazy.compactMap({ tile in self.image(of: tile).map { (tile, $0) } }).first {
                context.saveGState()
                context.clip(to: rect(for: Self.mapRect(of: tile)))
                draw(image, of: coarser, in: context)
                context.restoreGState()
            }
            if let preview = coarserTiles.first(where: { $0.zoom == Self.previewZoom }) { load(preview) }
            load(tile)
        }
    }

    private func draw(_ image: CGImage, of tile: Tile, in context: CGContext) {
        let area = rect(for: Self.mapRect(of: tile))
        // Map points are counted downwards, but images are drawn upwards.
        context.saveGState()
        context.translateBy(x: area.minX, y: area.maxY)
        context.scaleBy(x: 1, y: -1)
        context.draw(image, in: CGRect(origin: .zero, size: area.size))
        context.restoreGState()
    }

    private func load(_ tile: Tile) {
        let isNew = lock.withLock { image(of: tile) == nil && tilesBeingLoaded.insert(tile).inserted }
        guard isNew else { return }
        Task { [weak self, release] in
            var data: Data?
            for _ in 1...2 where data == nil { data = try? await EsriImagery.shared.imageData(of: tile, release: release) }
            self?.finish(tile, data.flatMap { NSBitmapImageRep(data: $0)?.cgImage })
        }
    }

    private func finish(_ tile: Tile, _ image: CGImage?) {
        if let image { images.setObject(image, forKey: Self.key(tile)) }
        lock.withLock { _ = tilesBeingLoaded.remove(tile) }
        guard image != nil else { return }
        setNeedsDisplay(Self.mapRect(of: tile))
        // MapKit forgets the request when it is still busy drawing that place, which happens with tiles stored on this Mac.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in self?.setNeedsDisplay(Self.mapRect(of: tile)) }
    }

    private func image(of tile: Tile) -> CGImage? { images.object(forKey: Self.key(tile)) }
    private static func key(_ tile: Tile) -> NSString { "\(tile.zoom)/\(tile.column)/\(tile.row)" as NSString }

    private static func width(atZoom zoom: Int) -> Double { MKMapRect.world.width / pow(2, Double(zoom)) }

    private static func mapRect(of tile: Tile) -> MKMapRect {
        let width = width(atZoom: tile.zoom)
        return MKMapRect(x: Double(tile.column) * width, y: Double(tile.row) * width, width: width, height: width)
    }

    private func tiles(in mapRect: MKMapRect, zoom: Int) -> [Tile] {
        let width = Self.width(atZoom: zoom), last = (1 << zoom) - 1
        func range(_ low: Double, _ high: Double) -> ClosedRange<Int> {
            let first = min(max(Int(low / width), 0), last)
            return first...min(max(Int((high / width).rounded(.up)) - 1, first), last)
        }
        return range(mapRect.minY, mapRect.maxY).flatMap { row in
            range(mapRect.minX, mapRect.maxX).map { Tile(zoom: zoom, column: $0, row: row) }
        }
    }
}
