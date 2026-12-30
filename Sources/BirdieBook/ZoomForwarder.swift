import MapKit
import SwiftUI

/// Passes scrolling and pinching on to the map when the cursor is over something that lies on top of it.
/// Without this, the map does not zoom while the cursor is on a point or a side of a shape.
struct ZoomForwarder: NSViewRepresentable {
    func makeNSView(context: Context) -> ForwardingView { ForwardingView() }
    func updateNSView(_ view: ForwardingView, context: Context) {}

    final class ForwardingView: NSView {
        private var monitor: Any?
        private weak var map: MKMapView?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = window == nil ? nil : NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .magnify, .smartMagnify]) { [weak self] event in
                self?.forward(event) == true ? nil : event
            }
        }

        /// Returns false when the event reaches the map by itself or is not meant for it.
        func forward(_ event: NSEvent) -> Bool {
            guard let window, event.window === window, bounds.contains(convert(event.locationInWindow, from: nil)),
                  let content = window.contentView else { return false }
            map = map?.window === window ? map : Self.map(in: content)
            guard let map, content.hitTest(event.locationInWindow)?.isDescendant(of: map) != true else { return false }
            switch event.type {
            case .scrollWheel: map.scrollWheel(with: event)
            case .magnify: map.magnify(with: event)
            default: map.smartMagnify(with: event)
            }
            return true
        }

        private static func map(in view: NSView) -> MKMapView? {
            (view as? MKMapView) ?? view.subviews.lazy.compactMap(map).first
        }
    }
}
