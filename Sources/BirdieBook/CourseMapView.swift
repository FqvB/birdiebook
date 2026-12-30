import MapKit
import SwiftUI

extension GeographicPoint {
    var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: latitude, longitude: longitude) }

    init(_ coordinate: CLLocationCoordinate2D) {
        self.init(latitude: coordinate.latitude, longitude: coordinate.longitude)
    }
}

extension CourseShapeKind {
    var mapColour: Color {
        switch self {
        case .tee: .mint
        case .centreline: .white
        case .fairway: .green
        case .green: .yellow
        case .bunker: .orange
        case .water: .blue
        case .target: .red
        case .tree, .woods: Color(red: 0.55, green: 0.9, blue: 0.2)
        }
    }
}

struct CourseMapView: View {
    @ObservedObject var editor: CourseEditor
    @State private var cameraPosition = MapCameraPosition.automatic
    /// Changes whenever the camera moves, so that the drag handles are placed again.
    @State private var visibleRegion: MKCoordinateRegion?

    private static let mapSpace = NamedCoordinateSpace.named("courseMap")

    var body: some View {
        MapReader { mapProxy in
            ZStack {
                Map(position: $cameraPosition) {
                    ForEach(editor.hole.shapes) { shape in mapContent(for: shape) }
                    drawingInProgress
                }
                .mapStyle(.imagery)
                .onMapCameraChange(frequency: .continuous) { change in
                    visibleRegion = change.region
                    editor.mapCentre = GeographicPoint(change.region.center)
                }
                .onTapGesture(coordinateSpace: Self.mapSpace) { location in
                    if let coordinate = mapProxy.convert(location, from: Self.mapSpace) {
                        editor.handleMapClick(at: GeographicPoint(coordinate))
                    }
                }
                if visibleRegion != nil { dragHandles(mapProxy) }
            }
            .coordinateSpace(Self.mapSpace)
            .clipped()
        }
        .onAppear(perform: zoomToSelectedHole)
        .onChange(of: editor.selectedHoleNumber) { zoomToSelectedHole() }
        .onChange(of: editor.folder) { zoomToSelectedHole() }
        .onChange(of: editor.isImporting) { if !editor.isImporting { zoomToSelectedHole() } }
    }

    @MapContentBuilder
    private func mapContent(for shape: CourseShape) -> some MapContent {
        let coordinates = shape.points.map(\.coordinate)
        let isSelected = shape.id == editor.selectedShapeID
        switch shape.kind {
        case .target:
            Annotation(shape.label, coordinate: coordinates[0]) {
                Image(systemName: "scope").foregroundStyle(.red).allowsHitTesting(false)
            }
        case .tree:
            MapCircle(center: coordinates[0], radius: CourseShape.treeCrownRadius)
                .foregroundStyle(shape.kind.mapColour.opacity(0.45))
                .stroke(shape.kind.mapColour, lineWidth: isSelected ? 3 : 1)
        case .centreline:
            MapPolyline(coordinates: coordinates).stroke(shape.kind.mapColour, lineWidth: isSelected ? 4 : 2)
        default:
            MapPolygon(coordinates: coordinates)
                .foregroundStyle(shape.kind.mapColour.opacity(0.2))
                .stroke(shape.kind.mapColour, lineWidth: isSelected ? 4 : 2)
        }
    }

    @MapContentBuilder
    private var drawingInProgress: some MapContent {
        if let kind = editor.activeTool.drawnShapeKind {
            let coordinates = editor.pointsBeingDrawn.map(\.coordinate)
            if coordinates.count >= 3, kind.isPolygon {
                MapPolygon(coordinates: coordinates).foregroundStyle(kind.mapColour.opacity(0.35))
            }
            if coordinates.count >= 2 {
                MapPolyline(coordinates: coordinates).stroke(kind.mapColour, lineWidth: 3)
            }
        }
    }

    // MARK: Handles

    /// Handles sit above the map instead of inside it, so dragging one does not pan the map.
    @ViewBuilder
    private func dragHandles(_ mapProxy: MapProxy) -> some View {
        ForEach(Array(editor.pointsBeingDrawn.enumerated()), id: \.offset) { _, point in
            if let position = mapProxy.convert(point.coordinate, to: Self.mapSpace) {
                Circle().fill(.white).frame(width: 7, height: 7).position(position).allowsHitTesting(false)
            }
        }
        if let shape = editor.selectedShape {
            addPointDots(for: shape, mapProxy)
            ForEach(shape.points.indices, id: \.self) { pointIndex in
                handle(for: .shapePoint(shapeID: shape.id, pointIndex: pointIndex), at: shape.points[pointIndex], mapProxy) {
                    Circle().fill(.white).stroke(.black, lineWidth: 1).frame(width: 10, height: 10)
                        .contextMenu {
                            Button("Delete point") { editor.deletePoint(at: pointIndex, inShape: shape.id) }
                                .disabled(shape.points.count <= shape.kind.minimumPointCount)
                        }
                }
            }
        }
        if let myTee = editor.hole.myTee {
            handle(for: .myTee, at: myTee, mapProxy) {
                Image(systemName: "figure.golf").font(.caption).padding(4).background(.yellow, in: Circle())
                    .foregroundStyle(.black).help("My tee")
            }
            .allowsHitTesting(editor.activeTool == .select)
        }
    }

    /// Dots halfway between points. Clicking one adds a point there. They are hidden where points are close together.
    private func addPointDots(for shape: CourseShape, _ mapProxy: MapProxy) -> some View {
        let segmentCount = shape.kind.isSinglePoint ? 0 : (shape.kind.isPolygon ? shape.points.count : shape.points.count - 1)
        return ForEach(0..<segmentCount, id: \.self) { index in
            let start = shape.points[index], end = shape.points[(index + 1) % shape.points.count]
            let middle = GeographicPoint(latitude: (start.latitude + end.latitude) / 2, longitude: (start.longitude + end.longitude) / 2)
            if let startPosition = mapProxy.convert(start.coordinate, to: Self.mapSpace),
               let endPosition = mapProxy.convert(end.coordinate, to: Self.mapSpace),
               distanceBetween(startPosition, endPosition) > 20 {
                Circle().fill(.white.opacity(0.45)).stroke(.black.opacity(0.6), lineWidth: 1).frame(width: 8, height: 8)
                    .contentShape(Circle())
                    .onTapGesture { editor.insertPoint(middle, at: index + 1, inShape: shape.id) }
                    .help("Add a point")
                    .position(x: (startPosition.x + endPosition.x) / 2, y: (startPosition.y + endPosition.y) / 2)
            }
        }
    }

    @ViewBuilder
    private func handle(for draggablePoint: DraggablePoint, at point: GeographicPoint, _ mapProxy: MapProxy,
                        @ViewBuilder content: () -> some View) -> some View {
        if let position = mapProxy.convert(point.coordinate, to: Self.mapSpace) {
            content()
                .contentShape(Circle())
                .gesture(
                    DragGesture(minimumDistance: 2, coordinateSpace: Self.mapSpace)
                        .onChanged { drag in
                            if let coordinate = mapProxy.convert(drag.location, from: Self.mapSpace) {
                                editor.drag(draggablePoint, to: GeographicPoint(coordinate))
                            }
                        }
                        .onEnded { _ in editor.endDrag() }
                )
                .position(position)
        }
    }

    // MARK: Camera

    private func pointsToShow(of hole: GolfHole) -> [GeographicPoint] {
        hole.shapes.filter { !$0.kind.isSurroundings }.flatMap(\.points) + [hole.myTee].compactMap { $0 }
    }

    private func zoomToSelectedHole() {
        var coordinates = pointsToShow(of: editor.hole)
        // An empty hole opens on the rest of the course.
        if coordinates.isEmpty { coordinates = editor.course.holes.flatMap(pointsToShow) }
        let latitudes = coordinates.map(\.latitude), longitudes = coordinates.map(\.longitude)
        guard let south = latitudes.min(), let north = latitudes.max(),
              let west = longitudes.min(), let east = longitudes.max()
        else {
            cameraPosition = editor.course.startingLocation.map {
                .region(MKCoordinateRegion(center: $0.coordinate, latitudinalMeters: 1500, longitudinalMeters: 1500))
            } ?? .automatic
            return
        }
        cameraPosition = .region(MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: (south + north) / 2, longitude: (west + east) / 2),
            span: MKCoordinateSpan(latitudeDelta: max(north - south, 0.001) * 1.2,
                                   longitudeDelta: max(east - west, 0.001) * 1.2)))
    }
}
