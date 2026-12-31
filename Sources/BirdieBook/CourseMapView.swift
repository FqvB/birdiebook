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
        case .shotPlan: .cyan
        case .measurement: .pink
        case .tree, .woods: Color(red: 0.55, green: 0.9, blue: 0.2)
        }
    }
}

struct CourseMapView: View {
    @ObservedObject var editor: CourseEditor
    @AppStorage(SettingsView.showsGreenSizeKey) private var showsGreenSize = true
    @State private var cameraPosition = MapCameraPosition.automatic
    /// Changes whenever the camera moves, so that the drag handles are placed again.
    @State private var visibleRegion: MKCoordinateRegion?
    @State private var mapProxy: MapProxy?
    @State private var currentDrag: (point: DraggablePoint, cursor: CGPoint)?

    private static let mapSpace = NamedCoordinateSpace.named("courseMap")

    var body: some View {
        MapReader { mapProxy in
            // Without a limit of its own, the map stops zooming in at about 290 m from the ground.
            Map(position: $cameraPosition, bounds: MapCameraBounds(minimumDistance: 60)) {
                ForEach(editor.hole.shapes) { shape in mapContent(for: shape) }
                shotLines
                shotDistances
                measuredDistances
                greenSize
                drawingInProgress
            }
            .mapStyle(.imagery)
            .onMapCameraChange(frequency: .continuous) { change in
                self.mapProxy = mapProxy
                visibleRegion = change.region
                editor.mapCentre = GeographicPoint(change.region.center)
            }
            .onTapGesture(coordinateSpace: Self.mapSpace) { location in
                if let coordinate = mapProxy.convert(location, from: Self.mapSpace) {
                    editor.handleMapClick(at: GeographicPoint(coordinate))
                }
            }
        }
        // Outside MapReader, because what is inside it can miss its last update: a handle or label that should be gone
        // would stay on screen and still take the mouse.
        .overlay {
            ZStack {
                if visibleRegion != nil, let mapProxy { dragHandles(mapProxy) }
                distanceMeter
            }
        }
        .background(ZoomForwarder())
        .background(EsriMapLayer(release: editor.course.esriRelease))
        .coordinateSpace(Self.mapSpace)
        .clipped()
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
            MapCircle(center: coordinates[0], radius: shape.treeCrownRadius)
                .foregroundStyle(shape.kind.mapColour.opacity(0.45))
                .stroke(shape.kind.mapColour, lineWidth: isSelected ? 3 : 1)
        case .shotPlan: EmptyMapContent() // Drawn shot by shot, because options can share some.
        case .centreline, .measurement:
            MapPolyline(coordinates: coordinates).stroke(shape.kind.mapColour, lineWidth: isSelected ? 4 : 2)
        default:
            MapPolygon(coordinates: coordinates)
                .foregroundStyle(shape.kind.mapColour.opacity(0.2))
                .stroke(shape.kind.mapColour, lineWidth: isSelected ? 4 : 2)
        }
    }

    /// Each option in its own colour. The shots they have in common are one white line, from which they branch off.
    @MapContentBuilder
    private var shotLines: some MapContent {
        if let measurements = shotPlanMeasurements {
            let selectedLetter = measurements.plans.first { $0.id == editor.selectedShapeID }?.option.letter
            ForEach(Array(measurements.labelledShots.enumerated()), id: \.offset) { _, item in
                let isShared = item.options.count > 1
                let isSelected = item.options.contains { $0.letter == selectedLetter }
                MapPolyline(coordinates: [item.shot.start, item.shot.end].map { measurements.projection.geographicPoint(fromMetres: $0).coordinate })
                    .stroke(isShared ? .white : Color(item.options[0].brightColour),
                            style: StrokeStyle(lineWidth: isSelected ? 4 : 3, dash: isShared ? [] : item.options[0].dashes.map { $0 * 1.5 }))
            }
        }
        if let branchStart = editor.branchStart, let spot = branchStart.points.last {
            Annotation("", coordinate: spot.coordinate) {
                Circle().stroke(Color(PlayOption(index: editor.activePlayOption).brightColour), lineWidth: 4).frame(width: 22, height: 22)
                    .allowsHitTesting(false)
            }
        }
    }

    /// The distance of each shot, and what it would have to carry on flat ground.
    @MapContentBuilder
    private var shotDistances: some MapContent {
        if let measurements = shotPlanMeasurements {
            ForEach(Array(measurements.labelledShots.enumerated()), id: \.offset) { _, item in
                let shot = item.shot
                let middle = CGPoint(x: (shot.start.x + shot.end.x) / 2, y: (shot.start.y + shot.end.y) / 2)
                Annotation("", coordinate: measurements.projection.geographicPoint(fromMetres: middle).coordinate) {
                    VStack(spacing: 0) {
                        Text((item.letters.isEmpty ? "" : item.letters + "  ") + String(format: "%.0f m", shot.carry.distance)).bold()
                        if let necessaryFlat = shot.carry.necessaryFlat {
                            Text(String(format: "necessary flat %.0f", necessaryFlat)).font(.caption2)
                        }
                    }
                    .font(.caption).padding(.horizontal, 5).padding(.vertical, 2)
                    .foregroundStyle(item.letters.count == 1 ? Color(item.options[0].brightColour) : .white).background(.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 5))
                    .allowsHitTesting(false)
                }
            }
        }
    }

    @MapContentBuilder
    private var measuredDistances: some MapContent {
        ForEach(editor.hole.shapes.filter { $0.kind == .measurement }) { shape in
            let start = shape.points[0], end = shape.points[1]
            Annotation("", coordinate: CLLocationCoordinate2D(latitude: (start.latitude + end.latitude) / 2,
                                                             longitude: (start.longitude + end.longitude) / 2)) {
                mapLabel(String(format: "%.0f m", shape.length))
            }
        }
    }

    /// Beside the green, so that the green itself stays visible.
    @MapContentBuilder
    private var greenSize: some MapContent {
        if showsGreenSize, let size = GreenSize(of: editor.hole),
           let east = editor.hole.firstShape(ofKind: .green)?.points.max(by: { $0.longitude < $1.longitude }) {
            Annotation("", coordinate: east.coordinate, anchor: .leading) {
                mapLabel(size.text).padding(.leading, 10)
            }
        }
    }

    private func mapLabel(_ text: String) -> some View {
        Text(text).font(.caption.bold()).padding(.horizontal, 5).padding(.vertical, 2)
            .foregroundStyle(.white).background(.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 5))
            .allowsHitTesting(false)
    }

    private var shotPlanMeasurements: HoleMeasurements? {
        editor.hole.shotPlans.isEmpty ? nil : HoleMeasurements(hole: editor.hole, terrain: editor.terrain)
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
        if !hidesDrawnPoints(mapProxy) {
            if let kind = editor.activeTool.drawnShapeKind {
                sides(of: editor.pointsBeingDrawn, kind: kind, isDrawn: true, mapProxy) { .drawnSide(newPointIndex: $0) }
            }
            // Also the first end of a measurement.
            ForEach(Array(editor.pointsBeingDrawn.enumerated()), id: \.offset) { pointIndex, point in
                pointHandle(for: .drawnPoint(pointIndex: pointIndex), at: point, mapProxy) { editor.deleteDrawnPoint(at: pointIndex) }
            }
        }
        if let shape = editor.selectedShape {
            sides(of: shape.points, kind: shape.kind, isDrawn: false, mapProxy) { .shapeSide(shapeID: shape.id, newPointIndex: $0) }
        }
        ForEach(shapesWithHandles) { shape in
            ForEach(shape.points.indices, id: \.self) { pointIndex in
                pointHandle(for: .shapePoint(shapeID: shape.id, pointIndex: pointIndex), at: shape.points[pointIndex], mapProxy,
                            size: shape.kind == .tree ? 5 : 10, // A larger dot would hide a small tree.
                            branch: shape.kind == .shotPlan ? { editor.branch(from: shape.id, afterShots: pointIndex + 1) } : nil) {
                    editor.deletePoint(at: pointIndex, inShape: shape.id)
                }
            }
        }
        if let myTee = editor.hole.myTee {
            handle(for: .myTee, at: myTee, mapProxy) {
                Image(systemName: "figure.golf").font(.caption).padding(4).background(.yellow, in: Circle())
                    .foregroundStyle(.black).help("My tee")
            }
            .allowsHitTesting(editor.activeTool == .select || editor.activeTool == .shotPlan)
        }
    }

    /// The many points of an edge found by colour would cover that edge until the map is zoomed in far enough.
    private func hidesDrawnPoints(_ mapProxy: MapProxy) -> Bool {
        guard editor.colourOutline != nil else { return false }
        let positions = editor.pointsBeingDrawn.compactMap { mapProxy.convert($0.coordinate, to: Self.mapSpace) }
        let length = Polygon(points: positions).edges.reduce(0) { $0 + distanceBetween($1.start, $1.end) }
        return length < 18 * Double(positions.count)
    }

    /// The selected shape and, outside course editing, always the shot plans, so that shots can be tried out without selecting the line first.
    private var shapesWithHandles: [CourseShape] {
        let shotPlans = editor.activeTool == .select && !editor.isEditingCourse ? editor.hole.shotPlans.filter { $0.id != editor.selectedShapeID } : []
        return shotPlans + [editor.selectedShape].compactMap { $0 } // The selected one last, so that it lies on top.
    }

    /// Follows the cursor while an end of a shot is dragged.
    @ViewBuilder
    private var distanceMeter: some View {
        if let currentDrag, let lines = distances(at: currentDrag.point) {
            GeometryReader { map in
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(lines, id: \.self) { Text($0) }
                }
                .font(.callout.bold().monospacedDigit()).padding(.horizontal, 8).padding(.vertical, 4)
                .foregroundStyle(.white).background(.black.opacity(0.8), in: RoundedRectangle(cornerRadius: 6))
                .fixedSize()
                // Above the cursor, or below it at the top of the map, and never past the sides.
                .position(x: min(max(currentDrag.cursor.x, 100), map.size.width - 100),
                          y: currentDrag.cursor.y + (currentDrag.cursor.y < 70 ? 45 : -40))
            }
            .allowsHitTesting(false)
        }
    }

    /// The shot that lands on a point and the one that leaves it, or the distance left to the green after the last shot.
    private func distances(at point: DraggablePoint) -> [String]? {
        if case let .shapePoint(shapeID, _) = point,
           let measurement = editor.hole.shapes.first(where: { $0.id == shapeID && $0.kind == .measurement }) {
            return [String(format: "%.0f m", measurement.length)]
        }
        guard let measurements = shotPlanMeasurements else { return nil }
        let landedShotCount: Int
        var plan = measurements.plans.first { $0.id == editor.activePlan?.id } ?? measurements.plans[0]
        switch point {
        case .myTee: landedShotCount = 0
        case let .shapePoint(shapeID, pointIndex), let .shapeSide(shapeID, pointIndex):
            guard let draggedPlan = measurements.plans.first(where: { $0.id == shapeID }) else { return nil }
            plan = draggedPlan
            landedShotCount = pointIndex + 1
        case .drawnPoint, .drawnSide: return nil
        }
        guard landedShotCount <= plan.shots.count else { return nil }
        func text(_ shotIndex: Int) -> String {
            let carry = plan.shots[shotIndex].carry
            return String(format: "Shot %d: %.0f m", shotIndex + 1, carry.distance)
                + (carry.necessaryFlat.map { String(format: ", necessary flat %.0f", $0) } ?? "")
        }
        var lines: [String] = []
        if landedShotCount > 0 { lines.append(text(landedShotCount - 1)) }
        if landedShotCount < plan.shots.count {
            lines.append(text(landedShotCount))
        } else if let green = measurements.green, let end = plan.shots.last?.end, !green.contains(end) {
            lines.append(String(format: "To green: %.0f m", distanceBetween(end, green.centroid)))
        }
        return lines
    }

    /// The sides of a shape. Dragging one adds a point there, and so does clicking the dot in its middle.
    @ViewBuilder
    private func sides(of points: [GeographicPoint], kind: CourseShapeKind, isDrawn: Bool, _ mapProxy: MapProxy,
                       draggablePoint: @escaping (_ newPointIndex: Int) -> DraggablePoint) -> some View {
        // The first shot starts at my tee, which is not one of the points of the plan.
        let start = kind == .shotPlan ? [editor.hole.myTee].compactMap { $0 } : []
        let corners = start + points
        // An outline that is still being clicked has no last side yet.
        let isClosed = kind.isPolygon && (!isDrawn || editor.colourOutline != nil)
        let sideCount = kind.isSinglePoint || kind == .measurement ? 0 : (isClosed ? corners.count : max(corners.count - 1, 0))
        ForEach(0..<sideCount, id: \.self) { index in
            let newPointIndex = index + 1 - start.count
            if let first = mapProxy.convert(corners[index].coordinate, to: Self.mapSpace),
               let second = mapProxy.convert(corners[(index + 1) % corners.count].coordinate, to: Self.mapSpace) {
                let line = Path { path in
                    path.move(to: first)
                    path.addLine(to: second)
                }
                let middle = CGPoint(x: (first.x + second.x) / 2, y: (first.y + second.y) / 2)
                Color.clear
                    .contentShape(line.strokedPath(StrokeStyle(lineWidth: 12)))
                    .onTapGesture(coordinateSpace: Self.mapSpace) { location in
                        // A click on a line still counts as a click on the map.
                        if let coordinate = mapProxy.convert(location, from: Self.mapSpace) { editor.handleMapClick(at: GeographicPoint(coordinate)) }
                    }
                    .gesture(dragGesture(for: draggablePoint(newPointIndex), mapProxy))
                if !isDrawn, distanceBetween(first, second) > 20 {
                    Circle().fill(.white.opacity(0.45)).stroke(.black.opacity(0.6), lineWidth: 1).frame(width: 8, height: 8)
                        .contentShape(Circle())
                        .onTapGesture {
                            if let coordinate = mapProxy.convert(middle, from: Self.mapSpace), let shape = editor.selectedShape {
                                editor.insertPoint(GeographicPoint(coordinate), at: newPointIndex, inShape: shape.id)
                            }
                        }
                        .gesture(dragGesture(for: draggablePoint(newPointIndex), mapProxy))
                        .help("Drag or click to add a point")
                        .position(middle)
                }
            }
        }
    }

    private func pointHandle(for draggablePoint: DraggablePoint, at point: GeographicPoint, _ mapProxy: MapProxy, size: CGFloat = 10,
                             branch: (() -> Void)? = nil, delete: @escaping () -> Void) -> some View {
        handle(for: draggablePoint, at: point, mapProxy) {
            Circle().fill(.white).stroke(.black, lineWidth: 1).frame(width: size, height: size)
                .contextMenu {
                    if let branch { Button("Branch off from here", action: branch) }
                    Button("Delete point", action: delete)
                }
                .help(branch != nil && editor.activeTool == .shotPlan ? "Click to branch off from here. Drag to move." : "")
        } onClick: {
            if editor.activeTool == .shotPlan { branch?() }
        } onShiftClick: {
            delete()
        }
    }

    @ViewBuilder
    private func handle(for draggablePoint: DraggablePoint, at point: GeographicPoint, _ mapProxy: MapProxy,
                        @ViewBuilder content: () -> some View, onClick: @escaping () -> Void = {},
                        onShiftClick: @escaping () -> Void = {}) -> some View {
        if let position = mapProxy.convert(point.coordinate, to: Self.mapSpace) {
            content()
                .padding(4) // Makes small dots easier to grab.
                .contentShape(Circle())
                .gesture(dragGesture(for: draggablePoint, mapProxy))
                .simultaneousGesture(TapGesture().modifiers(.shift).onEnded(onShiftClick))
                .simultaneousGesture(TapGesture().onEnded {
                    // This gesture also takes clicks with a key held down.
                    if NSApp.currentEvent?.modifierFlags.contains(.shift) != true { onClick() }
                })
                .position(position)
        }
    }

    private func dragGesture(for draggablePoint: DraggablePoint, _ mapProxy: MapProxy) -> some Gesture {
        DragGesture(minimumDistance: 2, coordinateSpace: Self.mapSpace)
            .onChanged { drag in
                if let coordinate = mapProxy.convert(drag.location, from: Self.mapSpace) {
                    editor.drag(draggablePoint, to: GeographicPoint(coordinate))
                    currentDrag = (draggablePoint, drag.location)
                }
            }
            .onEnded { _ in
                editor.endDrag()
                currentDrag = nil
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
