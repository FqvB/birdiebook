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
        private var overlay: EsriTileOverlay?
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
            let overlay = EsriTileOverlay(release: release)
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
            if let overlay = overlay as? EsriTileOverlay { return MKTileOverlayRenderer(tileOverlay: overlay) }
            return original.mapView?(map, rendererFor: overlay) ?? MKOverlayRenderer(overlay: overlay)
        }
    }
}

private final class EsriTileOverlay: MKTileOverlay {
    let release: Int

    init(release: Int) {
        self.release = release
        super.init(urlTemplate: nil)
        // Apple's photo stays below, so that there is no grey while the tiles are on their way.
        canReplaceMapContent = false
        maximumZ = 21
    }

    override func loadTile(at path: MKTileOverlayPath, result: @escaping (Data?, Error?) -> Void) {
        let release = release
        Task {
            let tile = EsriImagery.Tile(zoom: path.z, column: path.x, row: path.y)
            do {
                let data: Data
                do {
                    data = try await EsriImagery.shared.imageData(of: tile, release: release)
                } catch {
                    // The map does not ask again by itself, and one lost answer would leave a hole in the photo.
                    data = try await EsriImagery.shared.imageData(of: tile, release: release)
                }
                result(data, nil)
            } catch {
                result(nil, error)
            }
        }
    }
}
