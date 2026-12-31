import MapKit
import SwiftUI

/// Adds elevation data to the course and shows which parts of it are still missing.
struct TerrainSheet: View {
    @ObservedObject var editor: CourseEditor
    @Environment(\.dismiss) private var dismiss
    @State private var credit = ""
    @State private var sources = TerrainSource.elsewhere
    @State private var isDropTarget = false
    @State private var asksToRemove = false

    private var isBusy: Bool { editor.terrainProgress != nil }
    private var missingTiles: [TerrainCoverage.Tile] { editor.terrainCoverage?.missingTiles ?? [] }
    private var hasGround: Bool { editor.course.holes.contains { !$0.playedGround.isEmpty } }

    var body: some View {
        HStack(spacing: 0) {
            map
            Divider()
            VStack(alignment: .leading, spacing: 14) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        status
                        if !missingTiles.isEmpty { missingList }
                        if !editor.terrainResult.isEmpty {
                            Text(editor.terrainResult).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                        }
                        Divider()
                        help
                        if editor.terrain != nil { creditField }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                if let progress = editor.terrainProgress {
                    HStack {
                        ProgressView().controlSize(.small)
                        Text(progress).font(.callout).lineLimit(2)
                    }
                }
                HStack {
                    Button("Add files…", action: chooseFiles).disabled(isBusy || !hasGround)
                    if editor.terrain != nil {
                        Button("Remove…", role: .destructive) { asksToRemove = true }.disabled(isBusy)
                    }
                    Spacer()
                    Button("Done") {
                        editor.setTerrainCredit(credit.trimmingCharacters(in: .whitespacesAndNewlines))
                        dismiss()
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(isBusy)
                }
            }
            .padding(16)
            .frame(width: 340)
        }
        .frame(width: 980, height: 620)
        .dropDestination(for: URL.self) { urls, _ in
            guard hasGround, !isBusy else { return false }
            add(urls)
            return true
        } isTargeted: { isDropTarget = $0 }
        .overlay { if isDropTarget { Rectangle().strokeBorder(.tint, lineWidth: 4) } }
        .confirmationDialog("Remove the terrain of this course?", isPresented: $asksToRemove) {
            Button("Move to Trash", role: .destructive) { editor.removeTerrain() }
        } message: {
            Text("The pages lose their slopes and elevation changes until you add terrain again.")
        }
        .onAppear { credit = editor.terrain?.credit ?? "" }
        .task {
            guard let place = editor.course.holes.lazy.compactMap(\.playedGround.first).first ?? editor.course.startingLocation,
                  let country = await TerrainSource.countryCode(of: place) else { return }
            let found = TerrainSource.all(inCountry: country)
            if !found.isEmpty { sources = found }
        }
    }

    private func chooseFiles() {
        let panel = NSOpenPanel()
        panel.title = "Add terrain"
        panel.prompt = "Add"
        panel.message = "Choose GeoTIFF, ASC, XYZ, LAS, LAZ or ZIP files, or a folder with them."
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        if panel.runModal() == .OK { add(panel.urls) }
    }

    private func add(_ urls: [URL]) {
        // A credit that was just typed is kept, because reading the terrain again starts from the saved one.
        editor.setTerrainCredit(credit.trimmingCharacters(in: .whitespacesAndNewlines))
        Task { await editor.importTerrain(from: urls) }
    }

    // MARK: Text

    private static func list(_ holes: [Int]) -> String { (holes.count == 1 ? "hole " : "holes ") + holes.map(String.init).joined(separator: ", ") }

    @ViewBuilder
    private var status: some View {
        let without = editor.terrainCoverage?.greensWithoutHeights ?? [], greenCount = without.count + (editor.terrainCoverage?.greensWithHeights.count ?? 0)
        if !hasGround {
            Label("Draw the holes first", systemImage: "pencil").font(.headline)
            Text("BirdieBook then knows which ground it needs. You can also import the holes from OpenStreetMap in the course menu.")
        } else if editor.terrain == nil {
            Label("No terrain yet", systemImage: "mountain.2").font(.headline)
            Text("Add one tile of the course to begin. The map then shows which others you need.")
        } else if !missingTiles.isEmpty {
            Label(missingTiles.count == 1 ? "1 tile is missing" : "\(missingTiles.count) tiles are missing", systemImage: "exclamationmark.triangle.fill")
                .font(.headline).foregroundStyle(.red)
            if greenCount > 0 { Text("\(greenCount - without.count) of \(greenCount) greens have heights.") }
        } else if !without.isEmpty {
            Label("Some greens have no heights", systemImage: "exclamationmark.triangle.fill").font(.headline).foregroundStyle(.orange)
            Text("The files have gaps at \(Self.list(without)).")
        } else {
            Label("The whole course is covered", systemImage: "checkmark.circle.fill").font(.headline).foregroundStyle(.green)
            if greenCount > 0 { Text(greenCount == 1 ? "The green has heights." : "All \(greenCount) greens have heights.") }
        }
    }

    private var missingList: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(missingTiles) { tile in
                VStack(alignment: .leading, spacing: 1) {
                    Text(tile.name ?? "Tile around \(tile.middle)").textSelection(.enabled)
                    Text((tile.name == nil ? "" : "Around \(tile.middle). ") + Self.list(tile.holes).capitalizedFirst)
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if missingTiles.contains(where: { $0.name != nil }) {
                Text("Names are worked out from the tiles you have, so the year or version may differ.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var help: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Where to get it").font(.headline)
            ForEach(sources, id: \.url) { source in
                VStack(alignment: .leading, spacing: 1) {
                    Link(source.website, destination: source.url)
                    Text(source.product).font(.caption).foregroundStyle(.secondary)
                }
            }
            Text("Choose the terrain model (DTM, the bare ground), not the surface model (DSM), which has trees and buildings on it. "
                + "Take 1 m or finer, as GeoTIFF if you can. ASC, XYZ, LAS, LAZ and ZIP work too. Then drop the files here.")
                .font(.callout).foregroundStyle(.secondary)
        }
    }

    private var creditField: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Credit printed in the books").font(.headline)
            TextField("Credit", text: $credit, prompt: Text("Who made the data")).labelsHidden()
            Text("Most agencies ask to be named.").font(.caption).foregroundStyle(.secondary)
        }
    }

    // MARK: Map

    private var map: some View {
        Map(initialPosition: startingPosition) {
            ForEach(editor.terrainCoverage?.tiles ?? []) { tile in
                MapPolygon(coordinates: tile.corners.map(\.coordinate))
                    .foregroundStyle((tile.isImported ? Color.green : .red).opacity(tile.isImported ? 0.12 : 0.3))
                    .stroke(tile.isImported ? .green : .red, lineWidth: 2)
                if !tile.isImported {
                    Annotation("", coordinate: middle(of: tile.corners).coordinate) {
                        Text("Missing").font(.caption.bold()).foregroundStyle(.white)
                            .padding(.horizontal, 6).padding(.vertical, 2).background(.red, in: Capsule())
                    }
                }
            }
            ForEach(editor.course.holes, id: \.number) { hole in
                if let centreline = hole.firstShape(ofKind: .centreline) {
                    MapPolyline(coordinates: centreline.points.map(\.coordinate)).stroke(.white.opacity(0.8), lineWidth: 1.5)
                }
                if let green = hole.firstShape(ofKind: .green) {
                    let hasHeights = editor.terrainCoverage?.greensWithHeights.contains(hole.number) ?? false
                    Annotation("", coordinate: middle(of: green.points).coordinate) {
                        Text("\(hole.number)").font(.caption2.bold()).foregroundStyle(hasHeights ? .black : .white)
                            .frame(width: 20, height: 20).background(hasHeights ? .green : .red, in: Circle())
                    }
                }
            }
        }
        .mapStyle(.imagery)
        .overlay(alignment: .topLeading) {
            if editor.terrainCoverage?.tiles.isEmpty == false {
                HStack(spacing: 12) {
                    Label("Added", systemImage: "square.fill").foregroundStyle(.green)
                    Label("Missing", systemImage: "square.fill").foregroundStyle(.red)
                }
                .font(.caption).padding(6).background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 6)).padding(10)
            }
        }
    }

    private func middle(of points: [GeographicPoint]) -> GeographicPoint {
        let box = boundingBox(of: points.map { CGPoint(x: $0.longitude, y: $0.latitude) })
        return GeographicPoint(latitude: box.midY, longitude: box.midX)
    }

    private var startingPosition: MapCameraPosition {
        let points = editor.course.holes.flatMap(\.playedGround)
        guard !points.isEmpty else {
            guard let place = editor.course.startingLocation else { return .automatic }
            return .region(MKCoordinateRegion(center: place.coordinate, latitudinalMeters: 2500, longitudinalMeters: 2500))
        }
        let box = boundingBox(of: points.map { CGPoint(x: $0.longitude, y: $0.latitude) })
        return .region(MKCoordinateRegion(center: middle(of: points).coordinate,
                                          span: MKCoordinateSpan(latitudeDelta: box.height * 1.3, longitudeDelta: box.width * 1.3)))
    }
}

private extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
