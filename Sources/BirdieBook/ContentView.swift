import PDFKit
import SwiftUI

struct ContentView: View {
    @ObservedObject var editor: CourseEditor
    @State private var keyboardMonitor: Any?
    @State private var isCreatingCourse = false
    @State private var isShowingTerrain = false

    var body: some View {
        HStack(spacing: 0) {
            sidebar.frame(width: 260)
            Divider()
            VStack(spacing: 0) {
                pageRow.padding(8)
                switch editor.visiblePage {
                case .map:
                    toolRow.padding([.horizontal, .bottom], 8)
                    CourseMapView(editor: editor)
                        .overlay(alignment: .top) { toolOptions.padding(8) }
                        .overlay(alignment: .bottom) { floatingBar { ImageryBar(editor: editor) }.padding(8).disabled(editor.folder == nil) }
                case .hole:
                    PagePreview(page: .hole(editor.course.printedVersion(of: editor.hole), editor.terrain, printsCompass: editor.course.printsCompass), editor: editor)
                case .green:
                    PagePreview(page: .green(editor.hole, editor.terrain, printsCompass: editor.course.printsCompass), editor: editor)
                }
            }
        }
        .navigationTitle([editor.folder?.name, "Hole \(editor.selectedHoleNumber)"].compactMap { $0 }.joined(separator: " – "))
        .sheet(isPresented: $isCreatingCourse) { NewCourseSheet(editor: editor) }
        .sheet(isPresented: $isShowingTerrain) { TerrainSheet(editor: editor) }
        .alert("BirdieBook", isPresented: Binding(get: { editor.message != nil },
                                                  set: { if !$0 { editor.message = nil } })) {
        } message: {
            Text(editor.message ?? "")
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in editor.finishDrawing() }
        .onAppear {
            isCreatingCourse = editor.folder == nil
            keyboardMonitor = keyboardMonitor ?? NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                editor.handleKeyDown(event) ? nil : event
            }
        }
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            Menu(editor.folder?.name ?? "No course") {
                ForEach(CourseFolder.all(), id: \.self) { folder in
                    Button(folder.name) { editor.open(folder) }
                }
                Divider()
                Button("New course…") { isCreatingCourse = true }
                Button("Import course…") {
                    if let answer = CourseFilePanel.askWhatToImport() { editor.importCourse(from: answer.url, includingPlan: answer.includesPlan) }
                }
                Button("Export course…") {
                    guard let folder = editor.folder, let answer = CourseFilePanel.askWhereToExport(courseNamed: folder.name) else { return }
                    editor.exportCourse(to: answer.url, includingPlan: answer.includesPlan)
                }
                .disabled(!editor.canExportCourse)
                Divider()
                Button("Import from OpenStreetMap") {
                    if let mapCentre = editor.mapCentre { Task { await editor.importFromOpenStreetMap(near: mapCentre) } }
                }
                .disabled(!editor.canImport || editor.visiblePage != .map)
                Button("Add trees from OpenStreetMap") { Task { await editor.importTrees() } }
                    .disabled(!editor.canImportTrees)
                Button("Add trees from LiDAR…", action: chooseTreeFiles)
                    .disabled(!editor.canFindTrees)
            }
            .padding(12)
            List(selection: Binding(get: { editor.selectedHoleNumber }, set: { if let number = $0 { editor.selectHole(number) } })) {
                ForEach(editor.course.holes, id: \.number) { hole in
                    HStack {
                        Text("Hole \(hole.number)")
                        Spacer()
                        Text("Par \(hole.par)").foregroundStyle(.secondary)
                    }
                    .tag(Optional(hole.number))
                }
            }
            Divider()
            holeDetails.padding(12)
        }
    }

    private func chooseTreeFiles() {
        let panel = NSOpenPanel()
        panel.title = "Add trees from LiDAR"
        panel.prompt = "Find trees"
        panel.message = "Choose LAS or LAZ point clouds, or a surface model (DSM) if the course has terrain. ZIP files and folders work too."
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        guard panel.runModal() == .OK else { return }
        let urls = panel.urls
        Task { await editor.findTrees(in: urls) }
    }

    private var holeDetails: some View {
        VStack(alignment: .leading, spacing: 8) {
            Stepper("Par \(editor.hole.par)", value: Binding(get: { editor.hole.par }, set: editor.setPar), in: 3...6)
            Text("Notes").font(.headline)
            TextEditor(text: Binding(get: { editor.hole.notes }, set: editor.setNotes))
                .frame(height: 90)
                .id(editor.selectedHoleNumber)
            if let shape = editor.selectedShape {
                Text("Selected: \(shape.kind == .shotPlan ? "shot plan" : (shape.kind == .tee ? "tee box" : shape.kind.rawValue))").font(.headline)
                if shape.kind == .measurement { Text(String(format: "%.1f m", shape.length)) }
                if shape.kind == .green, let size = GreenSize(of: editor.hole) { Text("Length × width \(size.text)") }
                if shape.kind == .target {
                    TextField("Label", text: Binding(get: { shape.label }, set: editor.setLabelOfSelectedShape))
                }
                Button("Delete shape", role: .destructive, action: editor.deleteSelectedShape)
            }
            Text(instructions).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var instructions: String {
        switch editor.activeTool {
        case .select: editor.selectedShape == nil
            ? (editor.isEditingCourse ? "Click a shape to select it. Press B to add a bunker or T to add trees."
                : "Press S to plan shots or M to measure. To change greens, bunkers and the rest of the course, turn on Edit course.")
            : "Drag a point to move it. Drag a side to add a point. Shift-click a point to delete it."
        case .myTee: "Click where you tee off."
        case .target: "Click the target."
        case .shotPlan: "Click where the next shot lands. Drag a landing spot to move it, or click one to branch off with another option from there."
        case .measurement: "Click two points to measure between them, as often as you like. Press Return when you are done."
        case .bunker, .green, .water: edgeInstructions
        case .teeBox: "Click around a tee box, then press Return. Add as many as you like, and press Return again when you are done."
        case .tree: "Click each tree. The slider changes the last one and sets the size of the next. Press Return when you are done."
        default: "Click each point, then press Return to finish. Escape cancels."
        }
    }

    private var edgeInstructions: String {
        if editor.colourOutline != nil {
            return editor.pointsBeingDrawn.isEmpty
                ? "Nothing found at this tolerance. Move the slider, or click another place."
                : "Set the tolerance until the line follows the edge, then press Return. Zoom in to drag single points."
        }
        return editor.findsEdges && editor.pointsBeingDrawn.isEmpty
            ? "Click once inside it. The edge is found by colour."
            : "Click each point, then press Return to finish. Escape cancels."
    }

    private var pageRow: some View {
        HStack {
            Picker("View", selection: Binding(get: { editor.visiblePage }, set: editor.show)) {
                ForEach(VisiblePage.allCases, id: \.self) { Text($0.rawValue) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            Button("Undo", systemImage: "arrow.uturn.backward", action: editor.undo)
                .labelStyle(.iconOnly).help("Undo (⌘Z)").disabled(!editor.canUndo)
            Button("Redo", systemImage: "arrow.uturn.forward", action: editor.redo)
                .labelStyle(.iconOnly).help("Redo (⇧⌘Z)").disabled(!editor.canRedo)
            if editor.visiblePage == .map {
                Toggle(editor.isEditingCourse ? "Editing course" : "Edit course", systemImage: "pencil", isOn: Binding(get: { editor.isEditingCourse }, set: editor.setEditingCourse))
                    .toggleStyle(.button).labelStyle(.titleAndIcon).tint(.orange)
                    .help("Change greens, bunkers, water, trees and the rest of the course")
            }
            Button("Terrain", systemImage: "mountain.2") {
                editor.finishDrawing()
                editor.openTerrain()
                isShowingTerrain = true
            }
            .labelStyle(.titleAndIcon)
            .help("Add LiDAR or other elevation data, for the slopes of greens and elevation changes")
            .disabled(editor.folder == nil)
            if editor.isImporting {
                ProgressView().controlSize(.small)
                Text(editor.treeProgress ?? "Importing from OpenStreetMap…").foregroundStyle(.secondary).lineLimit(1)
            }
            if editor.isExporting {
                ProgressView().controlSize(.small)
                Text("Exporting…").foregroundStyle(.secondary)
            }
            Spacer()
            Text("Export").foregroundStyle(.secondary)
            ForEach(Book.allCases, id: \.self) { book in
                Button(book.rawValue) { editor.export(book) }.disabled(editor.isExporting)
            }
            SettingsLink { Label("Settings", systemImage: "gearshape") }.labelStyle(.iconOnly).help("Settings")
        }
    }

    /// Floats above the map, so that the map does not move when it appears.
    @ViewBuilder
    private var toolOptions: some View {
        if editor.activeTool.canFindEdge {
            floatingBar { edgeOptions }
        } else if editor.activeTool == .shotPlan {
            floatingBar { shotOptions }
        } else if editor.activeTool == .tree || editor.selectedShape?.kind == .tree {
            floatingBar { treeOptions }
        }
    }

    private func floatingBar(@ViewBuilder content: () -> some View) -> some View {
        HStack(content: content)
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
            .onTapGesture {} // Clicks beside the controls do not reach the map.
    }

    @ViewBuilder
    private var shotOptions: some View {
        ForEach(editor.playOptions, id: \.index) { option in
            let isActive = option.index == editor.activePlayOption
            Button { editor.selectPlayOption(option.index) } label: {
                HStack(spacing: 5) {
                    Circle().fill(Color(option.brightColour)).frame(width: 10, height: 10)
                    Text(option.letter).bold(isActive)
                }
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(isActive ? AnyShapeStyle(.selection) : AnyShapeStyle(.quaternary), in: Capsule())
            }
            .buttonStyle(.plain)
        }
        Menu("Add option", systemImage: "plus") {
            Button("From the tee") { if let next = editor.nextPlayOption { editor.selectPlayOption(next) } }
            if let plan = editor.activePlan {
                ForEach(plan.points.indices, id: \.self) { index in
                    Button("After shot \(index + 1) of \(PlayOption(index: editor.activePlayOption).letter)") {
                        editor.branch(from: plan.id, afterShots: index + 1)
                    }
                }
            }
        }
        .fixedSize()
        .disabled(editor.nextPlayOption == nil)
        .help("Plan another way to play this hole. You can also click a landing spot to branch off there.")
        if let branchStart = editor.branchStart {
            Text("\(PlayOption(index: editor.activePlayOption).letter) branches off after shot \(branchStart.points.count) of \(branchStart.letter)."
                + " Click where it lands next.")
        }
        if let plan = editor.selectedShape, plan.kind == .shotPlan {
            TextField("Name", text: Binding(get: { plan.label }, set: editor.setLabelOfSelectedShape), prompt: Text("Name, such as On in 2"))
                .textFieldStyle(.roundedBorder).labelsHidden().frame(width: 170).id(plan.id)
        }
        Button("Done") { editor.selectTool(.select) }
    }

    @ViewBuilder
    private var treeOptions: some View {
        let diameter = editor.selectedShape.map { 2 * $0.treeCrownRadius } ?? editor.treeDiameter
        Text("Tree size")
        Slider(value: Binding(get: { diameter }, set: editor.setTreeDiameter), in: CourseEditor.treeDiameters) { editor.resizeTree(isStarting: $0) }
            .frame(width: 220)
        Text(String(format: "%.0f m", diameter)).monospacedDigit().frame(width: 40, alignment: .trailing)
    }

    @ViewBuilder
    private var edgeOptions: some View {
        Toggle("Find edge by colour", isOn: $editor.findsEdges)
        if editor.isFindingEdge { ProgressView().controlSize(.small) }
        if editor.colourOutline != nil {
            Text("Tolerance").padding(.leading, 8)
            Slider(value: Binding(get: { editor.edgeTolerance }, set: editor.setEdgeTolerance),
                   in: Double(ColourOutline.choosableLevels.lowerBound)...Double(ColourOutline.choosableLevels.upperBound)) {
            } minimumValueLabel: { Image(systemName: "minus") } maximumValueLabel: { Image(systemName: "plus") }
                .frame(width: 260)
            Button("Done", action: editor.finishDrawing).disabled(editor.pointsBeingDrawn.isEmpty)
        }
    }

    private var toolRow: some View {
        HStack {
            Picker("Tool", selection: Binding(get: { editor.activeTool }, set: editor.selectTool)) {
                ForEach(editor.availableTools) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize(horizontal: !editor.isEditingCourse, vertical: false)
            Spacer(minLength: 0)
        }
    }
}

struct NewCourseSheet: View {
    @ObservedObject var editor: CourseEditor
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var holeCount = 18
    @State private var isSearching = false

    var body: some View {
        Form {
            TextField("Course name", text: $name, prompt: Text("Full name, such as Royal Melbourne Golf Club"))
            Picker("Holes", selection: $holeCount) {
                Text("9").tag(9)
                Text("18").tag(18)
            }
            HStack {
                if isSearching { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Create") {
                    isSearching = true
                    Task {
                        await editor.createCourse(named: name.trimmingCharacters(in: .whitespaces), holeCount: holeCount)
                        dismiss()
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || isSearching)
            }
        }
        .padding(20)
        .frame(width: 380)
    }
}

/// A page as it will be printed. The satellite image appears once it has been downloaded.
struct PagePreview: View {
    let page: BookPage
    /// Observed, because the page itself stays the same when satellite images are turned on.
    @ObservedObject var editor: CourseEditor
    @State private var loadedImage: (source: Source, image: SatelliteImage)?

    private struct Source: Hashable {
        let area: SatelliteArea
        let esriRelease: Int?
    }

    private var source: Source? {
        guard editor.course.printsSatelliteImages, let area = page.satelliteArea else { return nil }
        return Source(area: area, esriRelease: editor.course.esriRelease)
    }

    var body: some View {
        PDFPreview(data: PDFRenderer.pdf(of: [shownPage])).task(id: source) {
            guard let source else { return }
            do {
                let image = try await SatelliteImage.load(source.area, esriRelease: source.esriRelease)
                if !Task.isCancelled { loadedImage = (source, image) }
            } catch {
                if !Task.isCancelled { editor.message = "The satellite image could not be loaded.\n\n\(error.localizedDescription)" }
            }
        }
    }

    private var shownPage: BookPage {
        guard let loadedImage, loadedImage.source == source else { return page }
        return page.withSatelliteImage(loadedImage.image)
    }
}

struct PDFPreview: NSViewRepresentable {
    let data: Data

    func makeNSView(context: Context) -> PDFView {
        let view = PDFView()
        view.displayMode = .singlePage // Fits the whole page instead of its width.
        view.autoScales = true
        return view
    }

    func updateNSView(_ view: PDFView, context: Context) {
        view.document = PDFDocument(data: data)
    }
}
