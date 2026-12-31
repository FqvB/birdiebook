import AppKit
import MapKit
import SwiftUI

enum EditorTool: String, CaseIterable, Identifiable {
    case select = "Select"
    case myTee = "My tee"
    case teeBox = "Tee box"
    case centreline = "Centreline"
    case fairway = "Fairway"
    case green = "Green"
    case bunker = "Bunker"
    case water = "Water"
    case tree = "Tree"
    case woods = "Woods"
    case target = "Target"
    case shotPlan = "Shots"
    case measurement = "Measure"

    var id: Self { self }

    /// The kind of multi-point shape this tool draws, if any.
    var drawnShapeKind: CourseShapeKind? {
        switch self {
        case .select, .myTee, .target, .tree, .measurement, .shotPlan: nil
        case .teeBox: .tee
        case .centreline: .centreline
        case .fairway: .fairway
        case .green: .green
        case .bunker: .bunker
        case .water: .water
        case .woods: .woods
        }
    }

    /// Tools that change the course itself, which are only there while the course is being edited.
    var editsCourse: Bool { drawnShapeKind != nil || self == .tree }
    var canFindEdge: Bool { drawnShapeKind.map(ColourOutline.canFind) ?? false }
}

enum VisiblePage: String, CaseIterable {
    case map = "Map"
    case hole = "Hole page"
    case green = "Green page"
}

/// A point on the map that can be dragged.
enum DraggablePoint: Hashable {
    case myTee
    case shapePoint(shapeID: UUID, pointIndex: Int)
    /// A point of the shape that is still being drawn.
    case drawnPoint(pointIndex: Int)
    /// A side that gets a new point when it is dragged. The index is that of the new point.
    case shapeSide(shapeID: UUID, newPointIndex: Int)
    case drawnSide(newPointIndex: Int)
}

@MainActor
final class CourseEditor: ObservableObject {
    @Published private(set) var folder: CourseFolder?
    @Published private(set) var course = GolfCourse(holeCount: 18)
    @Published private(set) var terrain: Terrain?
    @Published private(set) var selectedHoleNumber = 1
    @Published private(set) var activeTool = EditorTool.select
    @Published private(set) var pointsBeingDrawn: [GeographicPoint] = []
    @Published private(set) var visiblePage = VisiblePage.map
    @Published var selectedShapeID: UUID?
    /// Off, so that the course is not changed by accident while planning how to play it.
    @Published private(set) var isEditingCourse = false
    /// The way to play the hole that new shots are added to.
    @Published private(set) var activePlayOption = 0
    /// The first shots of an option that branches off from another one, until it gets a shot of its own.
    @Published private(set) var branchStart: (letter: String, points: [GeographicPoint])?
    @Published private(set) var treeDiameter = UserDefaults.standard.object(forKey: CourseEditor.treeDiameterKey) as? Double
        ?? CourseShape.typicalTreeDiameter
    nonisolated static let treeDiameters = 2.0...24.0
    /// Bunkers, greens and water are outlined from one click inside them, instead of a click at every point.
    @Published var findsEdges = UserDefaults.standard.object(forKey: CourseEditor.findsEdgesKey) as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(findsEdges, forKey: Self.findsEdgesKey)
            stopFindingEdge()
        }
    }
    /// The edge that was found by colour and can still be made larger or smaller. Its points are those being drawn.
    @Published private(set) var colourOutline: ColourOutline?
    @Published private(set) var edgeTolerance = Double(ColourOutline.middleLevel)
    @Published private(set) var isFindingEdge = false
    private var edgeTask: Task<Void, Never>?
    @Published private(set) var isImporting = false
    @Published private(set) var isExporting = false
    @Published var message: String?
    /// The middle of the visible map, used when importing by hand.
    var mapCentre: GeographicPoint?

    /// Earlier versions of the course with the hole that was being edited, newest last.
    @Published private var undoHistory: [CourseVersion] = []
    @Published private var redoHistory: [CourseVersion] = []
    /// The same for the shape that is being drawn.
    @Published private var drawingUndoHistory: [Drawing] = []
    @Published private var drawingRedoHistory: [Drawing] = []

    private typealias CourseVersion = (holeNumber: Int, holes: [GolfHole])
    private typealias Drawing = (points: [GeographicPoint], colourOutline: ColourOutline?, tolerance: Double)

    /// Stays false when course.json could not be read, so that a damaged file is never overwritten.
    private var isSavingAllowed = false
    private var isDragging = false
    /// The same landing spot in other options, which moves along with the one being dragged.
    private var sharedSpots: [(shapeID: UUID, pointIndex: Int)] = []

    private static let findsEdgesKey = "findsEdges"
    private static let treeDiameterKey = "treeDiameter"
    private static let lastCourseKey = "lastCourseName"

    init() {
        let folders = CourseFolder.all()
        let lastName = UserDefaults.standard.string(forKey: Self.lastCourseKey)
        if let folder = folders.first(where: { $0.name == lastName }) ?? folders.first { open(folder) }
    }

    // MARK: Courses

    func open(_ newFolder: CourseFolder) {
        finishDrawing()
        undoHistory = []
        redoHistory = []
        selectedShapeID = nil
        isSavingAllowed = false
        folder = newFolder
        terrain = nil
        course = GolfCourse(holeCount: 18)
        selectedHoleNumber = 1
        do {
            course = try newFolder.load()
            isSavingAllowed = true
            isEditingCourse = course.holes.allSatisfy(\.shapes.isEmpty)
            UserDefaults.standard.set(newFolder.name, forKey: Self.lastCourseKey)
        } catch {
            message = "\(newFolder.name) could not be loaded, so nothing will be saved.\n\n\(error.localizedDescription)"
        }
        do {
            terrain = try Terrain.load(from: newFolder)
        } catch {
            message = "The terrain of \(newFolder.name) could not be loaded.\n\n\(error.localizedDescription)"
        }
    }

    /// Looks the course up by name, opens the map on it and imports what OpenStreetMap has.
    func createCourse(named name: String, holeCount: Int) async {
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = name
        request.resultTypes = .pointOfInterest // Leaves out streets and towns with a similar name.
        let foundPlace = try? await MKLocalSearch(request: request).start().mapItems.first
        let foundCoordinate = foundPlace?.placemark.coordinate
        do {
            open(try CourseFolder.create(
                named: name, GolfCourse(holeCount: holeCount, startingLocation: foundCoordinate.map(GeographicPoint.init))))
            if let foundCoordinate {
                await importFromOpenStreetMap(near: GeographicPoint(foundCoordinate))
                let placeName = [foundPlace?.name, foundPlace?.placemark.country].compactMap { $0 }.joined(separator: ", ")
                message = "Found \(placeName).\n\n\(message ?? "")"
            } else {
                message = "\(name) was not found on the map. Move the map to it, then choose Import from OpenStreetMap in the course menu."
            }
        } catch {
            message = error.localizedDescription
        }
    }

    // MARK: Terrain

    /// What the terrain window shows while files are read, and what came of it.
    @Published private(set) var terrainProgress: String?
    @Published private(set) var terrainResult = ""
    @Published private(set) var terrainCoverage: TerrainCoverage?

    func openTerrain() {
        terrainResult = ""
        updateTerrainCoverage()
    }

    private func updateTerrainCoverage() {
        terrainCoverage = folder.map { TerrainCoverage(course: course, terrain: terrain, imported: TerrainTile.load(from: $0)) }
    }

    func importTerrain(from urls: [URL]) async {
        guard let folder, terrainProgress == nil, !urls.isEmpty else { return }
        terrainProgress = "Looking at the files…"
        terrainResult = ""
        defer { terrainProgress = nil }
        do {
            let course = course
            let report = try await Task.detached(priority: .userInitiated) {
                try TerrainImport.run(urls, for: course, in: folder) { text in Task { @MainActor in if self.terrainProgress != nil { self.terrainProgress = text } } }
            }.value
            guard self.folder == folder else { return }
            terrain = try Terrain.load(from: folder)
            terrainResult = report.summary
        } catch {
            terrainResult = error.localizedDescription
        }
        updateTerrainCoverage()
    }

    /// The files go to the Trash, so that they can be put back.
    func removeTerrain() {
        guard let folder else { return }
        do {
            for name in Terrain.fileNames {
                let url = folder.url.appendingPathComponent(name)
                if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.trashItem(at: url, resultingItemURL: nil) }
            }
            terrainResult = "The terrain is in the Trash."
        } catch {
            terrainResult = "The terrain could not be removed. \(error.localizedDescription)"
        }
        terrain = try? Terrain.load(from: folder)
        updateTerrainCoverage()
    }

    func setTerrainCredit(_ credit: String) {
        guard let folder, terrain != nil, credit != terrain?.credit ?? "" else { return }
        do {
            try Data(credit.utf8).write(to: folder.url.appendingPathComponent(Terrain.creditFileName), options: .atomic)
            terrain = try Terrain.load(from: folder)
        } catch {
            terrainResult = "The credit could not be saved. \(error.localizedDescription)"
        }
    }

    // MARK: Course files

    var canExportCourse: Bool { folder != nil && isSavingAllowed }

    func exportCourse(to url: URL, includingPlan: Bool) {
        finishDrawing()
        guard canExportCourse, let folder else { return }
        do {
            var url = url
            if url.pathExtension.lowercased() != CourseFile.fileExtension {
                // Importing only offers files with this ending. The panel has not asked about replacing this other name.
                url.appendPathExtension(CourseFile.fileExtension)
                guard !FileManager.default.fileExists(atPath: url.path) else {
                    throw CourseError(errorDescription: "There is already a file called “\(url.lastPathComponent)” there. Choose another name.")
                }
            }
            try CourseFile(name: folder.name, course: course, includingPlan: includingPlan).write(to: url)
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } catch {
            message = "The course could not be exported.\n\n\(error.localizedDescription)"
        }
    }

    /// Always makes a new course, so that nothing of an existing one is ever replaced.
    func importCourse(from url: URL, includingPlan: Bool) {
        do {
            let file = try CourseFile(readingFrom: url)
            let name = CourseFolder.unusedName(like: file.name)
            open(try CourseFolder.create(named: name, includingPlan ? file.course : file.course.withoutPlan))
            message = "Imported “\(name)” as a new course.\n\nElevation data is not part of the file. Press Terrain to add it. Without it, the pages have no "
                + "slopes or elevation changes."
        } catch {
            message = "The course could not be imported.\n\n\(error.localizedDescription)"
        }
    }

    /// Only an empty course can be imported into, so that nothing drawn is ever replaced.
    var canImport: Bool { folder != nil && isSavingAllowed && !isImporting && course.holes.allSatisfy(\.shapes.isEmpty) }

    func importFromOpenStreetMap(near location: GeographicPoint) async {
        guard canImport, let importFolder = folder else { return }
        isImporting = true
        defer { isImporting = false }
        do {
            let importedHoles = try await OpenStreetMapImport.holes(
                ofCourseNamed: importFolder.name, near: location, holeCount: course.holes.count)
            guard folder == importFolder, course.holes.allSatisfy(\.shapes.isEmpty) else { return }
            let foundHoles = importedHoles.filter { !$0.shapes.isEmpty }
            guard !foundHoles.isEmpty else {
                message = "OpenStreetMap has no numbered holes here. If this is the wrong place, move the map and choose "
                    + "Import from OpenStreetMap in the course menu. Otherwise, draw the holes yourself."
                return
            }
            recordUndo()
            for hole in importedHoles {
                let notes = course.holes[hole.number - 1].notes
                course.holes[hole.number - 1] = hole
                course.holes[hole.number - 1].notes = notes
            }
            save()
            let shapes = importedHoles.flatMap(\.shapes)
            let greenCount = shapes.filter { $0.kind == .green }.count, bunkerCount = shapes.filter { $0.kind == .bunker }.count
            message = "Imported \(foundHoles.count) of \(course.holes.count) holes, with \(greenCount) greens and \(bunkerCount) bunkers. "
                + "Check them against the satellite image before you rely on them."
        } catch {
            message = "The import from OpenStreetMap failed.\n\n\(error.localizedDescription)"
        }
    }

    var hole: GolfHole { course.holes[selectedHoleNumber - 1] }
    var selectedShape: CourseShape? { hole.shapes.first { $0.id == selectedShapeID } }
    var canUndo: Bool { !drawingUndoHistory.isEmpty || !undoHistory.isEmpty }
    var canRedo: Bool { !drawingRedoHistory.isEmpty || (drawingUndoHistory.isEmpty && !redoHistory.isEmpty) }

    /// Trees already drawn are never mixed with imported ones.
    var canImportTrees: Bool {
        let shapes = course.holes.flatMap(\.shapes)
        return folder != nil && isSavingAllowed && !isImporting && shapes.contains { $0.kind == .centreline }
            && !shapes.contains { $0.kind == .tree || $0.kind == .woods }
    }

    func importTrees() async {
        guard canImportTrees, let importFolder = folder else { return }
        isImporting = true
        defer { isImporting = false }
        do {
            let trees = try await OpenStreetMapImport.trees(for: course.holes)
            guard folder == importFolder else { return }
            guard !trees.isEmpty else {
                message = "OpenStreetMap has no trees here. You can add them yourself with the Tree and Woods tools."
                return
            }
            recordUndo()
            for (holeNumber, shapes) in trees { course.holes[holeNumber - 1].shapes += shapes }
            save()
            message = "Added trees to \(trees.count) of \(course.holes.count) holes. OpenStreetMap rarely has all of them, so add what is missing."
        } catch {
            message = "The trees could not be imported.\n\n\(error.localizedDescription)"
        }
    }

    /// What is being done while trees are looked for in LiDAR data.
    @Published private(set) var treeProgress: String?

    /// Unlike the trees of OpenStreetMap, these are only added where none have been drawn.
    var canFindTrees: Bool {
        folder != nil && isSavingAllowed && !isImporting && course.holes.contains { $0.firstShape(ofKind: .centreline) != nil }
    }

    func findTrees(in urls: [URL]) async {
        guard canFindTrees, let importFolder = folder, !urls.isEmpty else { return }
        isImporting = true
        treeProgress = "Looking at the files…"
        defer { isImporting = false; treeProgress = nil }
        do {
            let course = course, terrain = terrain
            let result = try await Task.detached(priority: .userInitiated) {
                try TreeFinder.run(urls, for: course, terrain: terrain) { text in
                    Task { @MainActor in if self.treeProgress != nil { self.treeProgress = text } }
                }
            }.value
            guard folder == importFolder else { return }
            let shapes = Dictionary(result.shapes.values.joined().map { ($0.id, $0.kind) }, uniquingKeysWith: { kind, _ in kind }).values
            if !shapes.isEmpty {
                recordUndo()
                for (holeNumber, shapes) in result.shapes { self.course.holes[holeNumber - 1].shapes += shapes }
                save()
            }
            message = result.summary(treeCount: shapes.filter { $0 == .tree }.count, woodsCount: shapes.filter { $0 == .woods }.count)
        } catch {
            message = "The trees could not be found.\n\n\(error.localizedDescription)"
        }
    }

    // MARK: Changing the course

    private func changeHole(recordingUndo: Bool = true, _ change: (inout GolfHole) -> Void) {
        if recordingUndo { recordUndo() }
        change(&course.holes[selectedHoleNumber - 1])
        save()
    }

    private func recordUndo() {
        undoHistory.append((selectedHoleNumber, course.holes))
        redoHistory = []
    }

    private var drawing: Drawing { (pointsBeingDrawn, colourOutline, edgeTolerance) }

    private func recordDrawingUndo() {
        drawingUndoHistory.append(drawing)
        drawingRedoHistory = []
    }

    private func save() {
        guard isSavingAllowed, let folder else { return }
        do {
            try folder.save(course)
        } catch {
            message = "course.json could not be saved.\n\n\(error.localizedDescription)"
        }
    }

    /// Notes stay out of the undo history because the text field has its own undo.
    func setNotes(_ notes: String) { changeHole(recordingUndo: false) { $0.notes = notes } }
    func setPrintsCompass(_ printsCompass: Bool) {
        course.printsCompass = printsCompass
        save()
    }

    func setPrintsSatelliteImages(_ printsSatelliteImages: Bool) {
        course.printsSatelliteImages = printsSatelliteImages
        save()
    }

    /// Nil shows Apple Maps.
    func setEsriRelease(_ release: Int?) {
        course.esriRelease = release
        save()
    }

    /// The place whose satellite photos can be chosen: the middle of the hole, or of the map while nothing is drawn yet.
    var imageryPlace: GeographicPoint? {
        let points = hole.shapes.filter { !$0.kind.isSurroundings }.flatMap(\.points) + [hole.myTee].compactMap { $0 }
        guard !points.isEmpty else { return mapCentre ?? course.startingLocation }
        let area = boundingBox(of: points.map { CGPoint(x: $0.longitude, y: $0.latitude) })
        return GeographicPoint(latitude: area.midY, longitude: area.midX)
    }

    func setPrintsMeasurements(_ printsMeasurements: Bool) {
        course.printsMeasurements = printsMeasurements
        save()
    }

    func setPar(_ par: Int) { changeHole { $0.par = par } }

    func setLabelOfSelectedShape(_ label: String) {
        guard let index = hole.shapes.firstIndex(where: { $0.id == selectedShapeID }) else { return }
        redoHistory = [] // Redoing an older change would bring back the older label.
        changeHole(recordingUndo: false) { $0.shapes[index].label = label }
    }

    func deleteSelectedShape() {
        guard selectedShape != nil else { return }
        changeHole { [selectedShapeID] hole in hole.shapes.removeAll { $0.id == selectedShapeID } }
        selectedShapeID = nil
    }

    /// Takes back the last change to the shape being drawn, otherwise the last change to the course.
    func undo() {
        if let previous = drawingUndoHistory.popLast() {
            drawingRedoHistory.append(drawing)
            restore(previous)
        } else if let previous = undoHistory.popLast() {
            redoHistory.append((previous.holeNumber, course.holes))
            restore(previous)
        }
    }

    func redo() {
        guard canRedo else { return }
        if let next = drawingRedoHistory.popLast() {
            drawingUndoHistory.append(drawing)
            restore(next)
        } else if let next = redoHistory.popLast() {
            undoHistory.append((next.holeNumber, course.holes))
            restore(next)
        }
    }

    private func restore(_ drawing: Drawing) {
        stopFindingEdge()
        pointsBeingDrawn = drawing.points
        colourOutline = drawing.colourOutline
        edgeTolerance = drawing.tolerance
    }

    private func restore(_ version: CourseVersion) {
        let selectedShapeID = selectedShapeID, tool = activeTool, playOption = activePlayOption
        let staysOnHole = version.holeNumber == selectedHoleNumber
        selectHole(version.holeNumber)
        if staysOnHole {
            activeTool = tool
            activePlayOption = playOption
        }
        var holes = version.holes
        for index in holes.indices { holes[index].notes = course.holes[index].notes }
        course.holes = holes
        if activeTool == .shotPlan {
            self.selectedShapeID = activePlan?.id
        } else if let shape = hole.shapes.first(where: { $0.id == selectedShapeID }), isEditingCourse || !shape.kind.belongsToCourse {
            self.selectedShapeID = selectedShapeID
        }
        save()
    }

    // MARK: Pages

    func show(_ page: VisiblePage) {
        selectTool(.select)
        visiblePage = page
    }

    func export(_ book: Book) {
        finishDrawing()
        guard let folder, !isExporting else { return }
        isExporting = true
        Task {
            defer { isExporting = false }
            do {
                NSWorkspace.shared.activateFileViewerSelecting(try await book.export(course, folder: folder, terrain: terrain))
            } catch {
                message = "\(book.rawValue) could not be exported.\n\n\(error.localizedDescription)"
            }
        }
    }

    // MARK: Tools

    func selectHole(_ number: Int) {
        branchStart = nil
        finishDrawing()
        selectedShapeID = nil
        activeTool = .select
        activePlayOption = 0
        selectedHoleNumber = number
    }

    var availableTools: [EditorTool] { EditorTool.allCases.filter { isEditingCourse || !$0.editsCourse } }

    func setEditingCourse(_ isEditing: Bool) {
        finishDrawing()
        isEditingCourse = isEditing
        guard !isEditing else { return }
        if activeTool.editsCourse { activeTool = .select }
        if selectedShape?.kind.belongsToCourse == true { selectedShapeID = nil }
    }

    func selectTool(_ tool: EditorTool) {
        guard isEditingCourse || !tool.editsCourse else { return }
        branchStart = nil
        finishDrawing()
        let selectedPlan = selectedShape?.kind == .shotPlan ? selectedShape : nil
        selectedShapeID = nil
        guard tool != .shotPlan || hole.myTee != nil else {
            message = "Set your tee on this hole first, because the shot plan starts there."
            return
        }
        activeTool = tool
        if tool == .shotPlan { selectPlayOption((selectedPlan ?? activePlan ?? hole.shotPlans.first)?.playOption ?? 0) }
    }

    // MARK: Shots

    var activePlan: CourseShape? { hole.shotPlans.first { ($0.playOption ?? 0) == activePlayOption } }

    /// The options that have shots, and the one that is about to get its first.
    var playOptions: [PlayOption] {
        Set(hole.shotPlans.map { $0.playOption ?? 0 } + [activePlayOption]).sorted().map(PlayOption.init)
    }

    /// Nil when every option is taken, or when the active one is still empty.
    var nextPlayOption: Int? {
        guard activePlan != nil else { return nil }
        return (0..<PlayOption.largestCount).first { index in !playOptions.contains { $0.index == index } }
    }

    /// Starts another option that has its first shots in common with this plan. The next click is where it goes its own way.
    func branch(from planID: UUID, afterShots shotCount: Int) {
        guard let plan = hole.shotPlans.first(where: { $0.id == planID }), (1...plan.points.count).contains(shotCount) else { return }
        if activeTool != .shotPlan { selectTool(.shotPlan) }
        selectPlayOption(plan.playOption ?? 0)
        guard let next = nextPlayOption else {
            message = "This hole already has \(PlayOption.largestCount) options. Delete one to add another."
            return
        }
        selectPlayOption(next)
        branchStart = (PlayOption(index: plan.playOption ?? 0).letter, Array(plan.points.prefix(shotCount)))
    }

    /// The plan is selected, so that its points can be dragged and it can be named.
    func selectPlayOption(_ index: Int) {
        branchStart = nil
        activePlayOption = index
        selectedShapeID = activePlan?.id
    }

    /// Every shot is saved at once, so the next one always starts where the last one landed.
    private func addShot(landingAt clickedPoint: GeographicPoint) {
        // Options often share a tee shot, so a click close to where another one lands means the same spot.
        let projection = LocalMetreProjection(origin: clickedPoint)
        let sharedPoint = hole.shotPlans.filter { $0.id != activePlan?.id }.flatMap(\.points)
            .map { (point: $0, distance: distanceBetween(projection.metres(from: $0), .zero)) }
            .filter { $0.distance < 5 }.min { $0.distance < $1.distance }?.point
        let point = sharedPoint ?? clickedPoint
        if let activePlan, let index = hole.shapes.firstIndex(where: { $0.id == activePlan.id }) {
            changeHole { $0.shapes[index].points.append(point) }
        } else {
            let points = (branchStart?.points ?? []) + [point]
            changeHole { $0.shapes.append(CourseShape(kind: .shotPlan, points: points, playOption: activePlayOption)) }
            branchStart = nil
        }
        selectedShapeID = activePlan?.id
    }

    // MARK: Trees

    /// Changes the selected tree, and the size of the next ones.
    func setTreeDiameter(_ diameter: Double) {
        treeDiameter = diameter.rounded()
        UserDefaults.standard.set(treeDiameter, forKey: Self.treeDiameterKey)
        if let index = hole.shapes.firstIndex(where: { $0.id == selectedShapeID && $0.kind == .tree }) {
            course.holes[selectedHoleNumber - 1].shapes[index].treeDiameter = treeDiameter
        }
    }

    /// Called when the size slider is taken and let go, so that one drag is one step to undo.
    func resizeTree(isStarting: Bool) {
        guard selectedShape?.kind == .tree else { return }
        if isStarting { recordUndo() } else { save() }
    }

    func handleMapClick(at point: GeographicPoint) {
        NSApp.keyWindow?.makeFirstResponder(nil) // Leave the notes field so that B and Return reach the map.
        switch activeTool {
        case .select:
            selectedShapeID = shape(at: point)?.id
        case .myTee:
            changeHole { $0.myTee = point }
            activeTool = .select
        case .target:
            let targetCount = hole.shapes.filter { $0.kind == .target }.count
            let target = CourseShape(kind: .target, points: [point], label: "Target \(targetCount + 1)")
            changeHole { $0.shapes.append(target) }
            activeTool = .select
            selectedShapeID = target.id
        case .tree: // The tool stays active, so that a row of trees takes one click each.
            let tree = CourseShape(kind: .tree, points: [point], treeDiameter: treeDiameter)
            changeHole { $0.shapes.append(tree) }
            selectedShapeID = tree.id // So that the slider changes the tree that was just added.
        case .shotPlan:
            addShot(landingAt: point)
        case .measurement: // Stays active too. The new line is selected, so that its ends can be dragged.
            addDrawnPoint(point)
            guard pointsBeingDrawn.count == 2 else { return }
            let measurement = CourseShape(kind: .measurement, points: pointsBeingDrawn)
            clearDrawing()
            changeHole { $0.shapes.append(measurement) }
            selectedShapeID = measurement.id
        case .bunker, .green, .water:
            // Points already clicked one by one are never replaced.
            if findsEdges, pointsBeingDrawn.isEmpty || colourOutline != nil { findEdge(around: point) } else { addDrawnPoint(point) }
        default:
            addDrawnPoint(point)
        }
    }

    private func addDrawnPoint(_ point: GeographicPoint) {
        recordDrawingUndo()
        selectedShapeID = nil
        pointsBeingDrawn.append(point)
    }

    private func clearDrawing() {
        stopFindingEdge()
        pointsBeingDrawn = []
        drawingUndoHistory = []
        drawingRedoHistory = []
        isDragging = false
    }

    // MARK: Finding edges

    private func findEdge(around place: GeographicPoint) {
        guard let kind = activeTool.drawnShapeKind, let area = ColourOutline.photoArea(for: kind, around: place) else { return }
        recordDrawingUndo()
        stopFindingEdge()
        pointsBeingDrawn = []
        isFindingEdge = true
        edgeTask = Task {
            do {
                let photo = try await SatelliteImage.load(area, esriRelease: course.esriRelease)
                let found = await Task.detached { () -> (outline: ColourOutline, level: Int, points: [GeographicPoint])? in
                    guard let outline = ColourOutline(kind: kind, start: place, photo: photo) else { return nil }
                    let level = outline.bestLevel() ?? ColourOutline.middleLevel
                    return (outline, level, outline.points(at: level) ?? [])
                }.value
                guard !Task.isCancelled else { return }
                isFindingEdge = false
                guard let found else {
                    message = "The satellite image could not be read."
                    return
                }
                colourOutline = found.outline
                edgeTolerance = Double(found.level)
                pointsBeingDrawn = found.points
            } catch {
                guard !Task.isCancelled else { return }
                isFindingEdge = false
                message = "The satellite image could not be loaded.\n\n\(error.localizedDescription)"
            }
        }
    }

    func setEdgeTolerance(_ tolerance: Double) {
        guard let colourOutline, Int(tolerance) != Int(edgeTolerance) else { return }
        edgeTolerance = tolerance
        edgeTask?.cancel()
        edgeTask = Task {
            let points = await Task.detached { Task.isCancelled ? nil : colourOutline.points(at: Int(tolerance)) }.value
            if !Task.isCancelled { pointsBeingDrawn = points ?? [] }
        }
    }

    private func stopFindingEdge() {
        edgeTask?.cancel()
        colourOutline = nil
        isFindingEdge = false
    }

    /// Keeps the shape being drawn if it has enough points, otherwise drops it.
    func finishDrawing() {
        defer { clearDrawing() }
        guard let kind = activeTool.drawnShapeKind, pointsBeingDrawn.count >= kind.minimumPointCount else { return }
        let newShape = CourseShape(kind: kind, points: pointsBeingDrawn)
        changeHole { hole in
            if kind.isLimitedToOnePerHole { hole.shapes.removeAll { $0.kind == kind } }
            hole.shapes.append(newShape)
            if kind == .centreline, hole.myTee == nil { hole.myTee = newShape.points.first }
        }
        selectedShapeID = newShape.id
        // A hole usually has several tee boxes, so that tool stays active for the next one.
        if activeTool != .teeBox { activeTool = .select }
    }

    func cancelDrawing() {
        branchStart = nil
        clearDrawing()
        activeTool = .select
        selectedShapeID = nil
    }

    func drag(_ draggedPoint: DraggablePoint, to location: GeographicPoint) {
        let isStarting = !isDragging
        switch draggedPoint {
        case let .drawnPoint(pointIndex), let .drawnSide(pointIndex):
            // The shape can disappear during the drag, when Return or Escape is pressed.
            guard !pointsBeingDrawn.isEmpty, pointIndex <= pointsBeingDrawn.count else { return }
            if isStarting {
                recordDrawingUndo()
                if case .drawnSide = draggedPoint { pointsBeingDrawn.insert(location, at: pointIndex) }
            }
            isDragging = true
            if pointsBeingDrawn.indices.contains(pointIndex) { pointsBeingDrawn[pointIndex] = location }
            return
        case .myTee, .shapePoint, .shapeSide:
            if isStarting { recordUndo() }
            isDragging = true
        }
        switch draggedPoint {
        case .myTee:
            course.holes[selectedHoleNumber - 1].myTee = location
        case let .shapePoint(shapeID, pointIndex):
            if isStarting { sharedSpots = spotsShared(withPoint: pointIndex, ofShape: shapeID) }
            for spot in [(shapeID, pointIndex)] + sharedSpots { changePoints(ofShape: spot.0) { $0[spot.1] = location } }
        case let .shapeSide(shapeID, newPointIndex):
            changePoints(ofShape: shapeID) { points in
                if isStarting { points.insert(location, at: newPointIndex) } else { points[newPointIndex] = location }
            }
        case .drawnPoint, .drawnSide: break
        }
    }

    private func spotsShared(withPoint pointIndex: Int, ofShape shapeID: UUID) -> [(shapeID: UUID, pointIndex: Int)] {
        guard let plan = hole.shotPlans.first(where: { $0.id == shapeID }) else { return [] }
        return hole.shotPlans.filter { $0.id != shapeID }.flatMap { other in
            other.points.indices.filter { other.points[$0] == plan.points[pointIndex] }.map { (other.id, $0) }
        }
    }

    /// Changes the shape on every hole that has it, because water can belong to several.
    private func changePoints(ofShape shapeID: UUID, _ change: (inout [GeographicPoint]) -> Void) {
        for holeIndex in course.holes.indices {
            for shapeIndex in course.holes[holeIndex].shapes.indices
            where course.holes[holeIndex].shapes[shapeIndex].id == shapeID {
                change(&course.holes[holeIndex].shapes[shapeIndex].points)
            }
        }
    }

    func insertPoint(_ point: GeographicPoint, at pointIndex: Int, inShape shapeID: UUID) {
        recordUndo()
        changePoints(ofShape: shapeID) { $0.insert(point, at: pointIndex) }
        save()
    }

    func deleteDrawnPoint(at pointIndex: Int) {
        guard pointsBeingDrawn.indices.contains(pointIndex) else { return }
        recordDrawingUndo()
        pointsBeingDrawn.remove(at: pointIndex)
    }

    /// Does nothing when the shape would have too few points left.
    func deletePoint(at pointIndex: Int, inShape shapeID: UUID) {
        guard let shape = hole.shapes.first(where: { $0.id == shapeID }), shape.points.indices.contains(pointIndex) else { return }
        if shape.kind == .shotPlan, shape.points.count == 1 {
            changeHole { $0.shapes.removeAll { $0.id == shapeID } }
            selectedShapeID = nil
            return
        }
        guard shape.points.count > shape.kind.minimumPointCount else { return }
        recordUndo()
        changePoints(ofShape: shapeID) { $0.remove(at: pointIndex) }
        save()
    }

    func endDrag() {
        isDragging = false
        save()
    }

    /// The smallest shape under a click, so that a bunker inside a fairway can be picked.
    private func shape(at point: GeographicPoint) -> CourseShape? {
        let projection = LocalMetreProjection(origin: point)
        func metrePoints(_ shape: CourseShape) -> [CGPoint] { shape.points.map(projection.metres) }
        // Either the course or the plans for it, so that neither gets in the way of the other.
        let shapes = hole.shapes.filter { $0.kind.belongsToCourse == isEditingCourse }
        // Lines are easier to hit while the course under them cannot be selected.
        let reach = isEditingCourse ? 3.0 : 8.0

        if let target = shapes.first(where: { shape in
            shape.kind == .target && metrePoints(shape).contains { distanceBetween($0, .zero) < max(reach, 5) }
        }) { return target }
        if let tree = shapes.first(where: { shape in
            shape.kind == .tree && metrePoints(shape).contains { distanceBetween($0, .zero) < shape.treeCrownRadius }
        }) { return tree }

        if let measurement = shapes.first(where: { shape in
            shape.kind == .measurement && Polyline(points: metrePoints(shape)).distance(to: .zero) < reach
        }) { return measurement }

        if !isEditingCourse, let myTee = hole.myTee {
            func distance(_ plan: CourseShape) -> Double { Polyline(points: [projection.metres(from: myTee)] + metrePoints(plan)).distance(to: .zero) }
            if let nearestPlan = hole.shotPlans.min(by: { distance($0) < distance($1) }), distance(nearestPlan) < reach { return nearestPlan }
        }

        let smallestPolygon = shapes
            .filter { $0.kind.isPolygon && Polygon(points: metrePoints($0)).contains(.zero) }
            .min { Polygon(points: metrePoints($0)).area < Polygon(points: metrePoints($1)).area }
        if let smallestPolygon, smallestPolygon.kind != .fairway { return smallestPolygon }

        let centreline = shapes.first {
            $0.kind == .centreline && Polyline(points: metrePoints($0)).distance(to: .zero) < 3
        }
        return centreline ?? smallestPolygon
    }

    // MARK: Keyboard

    /// Returns true when the key was used. Keys typed into a text field are left alone.
    func handleKeyDown(_ event: NSEvent) -> Bool {
        // Keys pressed in the settings window are not meant for the map.
        guard event.window?.identifier?.rawValue.contains("Settings") != true else { return false }
        guard event.window?.attachedSheet == nil, event.window?.sheetParent == nil, !(event.window?.firstResponder is NSText) else { return false }
        let modifiers = event.modifierFlags.intersection([.command, .option, .control])
        let character = event.charactersIgnoringModifiers?.lowercased()

        if modifiers == .command, character == "z" {
            if event.modifierFlags.contains(.shift) { redo() } else { undo() }
            return true
        }
        guard modifiers.isEmpty, visiblePage == .map else { return false }
        switch character {
        case "b":
            selectTool(.bunker)
        case "s":
            selectTool(.shotPlan)
        case "m":
            selectTool(.measurement)
        case "t":
            selectTool(.tree)
        case "\r", "\u{3}":
            if activeTool == .tree || activeTool == .measurement || activeTool == .shotPlan {
                selectTool(.select)
                return true
            }
            guard activeTool.drawnShapeKind != nil else { return false }
            if activeTool == .teeBox, pointsBeingDrawn.isEmpty { selectTool(.select) } else { finishDrawing() }
        case "\u{1B}":
            cancelDrawing()
        case "\u{7F}":
            if activeTool == .shotPlan, branchStart != nil {
                selectPlayOption(hole.shotPlans.first?.playOption ?? 0)
            } else if activeTool == .shotPlan, let activePlan {
                deletePoint(at: activePlan.points.count - 1, inShape: activePlan.id)
            } else if pointsBeingDrawn.isEmpty {
                deleteSelectedShape()
            } else {
                undo()
            }
        default:
            return false
        }
        return true
    }
}
