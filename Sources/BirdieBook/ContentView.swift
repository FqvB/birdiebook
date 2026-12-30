import PDFKit
import SwiftUI

struct ContentView: View {
    @ObservedObject var editor: CourseEditor
    @State private var keyboardMonitor: Any?
    @State private var isCreatingCourse = false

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
                        .overlay(alignment: .top) { if editor.activeTool.canFindEdge { edgeBar.padding(8) } }
                case .hole:
                    PagePreview(page: .hole(editor.course.printedVersion(of: editor.hole), editor.terrain, printsCompass: editor.course.printsCompass), editor: editor)
                case .green:
                    PagePreview(page: .green(editor.hole, editor.terrain, printsCompass: editor.course.printsCompass), editor: editor)
                }
            }
        }
        .navigationTitle([editor.folder?.name, "Hole \(editor.selectedHoleNumber)"].compactMap { $0 }.joined(separator: " – "))
        .sheet(isPresented: $isCreatingCourse) { NewCourseSheet(editor: editor) }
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
                Button("Import from OpenStreetMap") {
                    if let mapCentre = editor.mapCentre { Task { await editor.importFromOpenStreetMap(near: mapCentre) } }
                }
                .disabled(!editor.canImport || editor.visiblePage != .map)
                Button("Add trees from OpenStreetMap") { Task { await editor.importTrees() } }
                    .disabled(!editor.canImportTrees)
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

    private var holeDetails: some View {
        VStack(alignment: .leading, spacing: 8) {
            Stepper("Par \(editor.hole.par)", value: Binding(get: { editor.hole.par }, set: editor.setPar), in: 3...6)
            Text("Notes").font(.headline)
            TextEditor(text: Binding(get: { editor.hole.notes }, set: editor.setNotes))
                .frame(height: 90)
                .id(editor.selectedHoleNumber)
            if let shape = editor.selectedShape {
                Text("Selected: \(shape.kind == .shotPlan ? "shot plan" : shape.kind.rawValue)").font(.headline)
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
            ? "Click a shape to select it. Press B to add a bunker."
            : "Drag a point to move it. Drag a side to add a point. Shift-click a point to delete it."
        case .myTee: "Click where you tee off."
        case .target: "Click the target."
        case .shotPlan: "Click where each shot lands, starting with the tee shot. Drag a point to move it. Press Return to finish."
        case .measurement: "Click two points to measure between them, as often as you like. Press Return when you are done."
        case .bunker, .green, .water: edgeInstructions
        case .tree: "Click each tree. Press Return when you are done."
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
            if editor.isImporting {
                ProgressView().controlSize(.small)
                Text("Importing from OpenStreetMap…").foregroundStyle(.secondary)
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
    private var edgeBar: some View {
        HStack {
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
        .padding(.horizontal, 12).padding(.vertical, 6)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
        .contentShape(Rectangle())
        .onTapGesture {} // Clicks beside the controls do not reach the map.
    }

    private var toolRow: some View {
        HStack {
            Picker("Tool", selection: Binding(get: { editor.activeTool }, set: editor.selectTool)) {
                ForEach(EditorTool.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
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
    @State private var loadedImage: (area: SatelliteArea, image: SatelliteImage)?

    private var satelliteArea: SatelliteArea? { editor.course.printsSatelliteImages ? page.satelliteArea : nil }

    var body: some View {
        PDFPreview(data: PDFRenderer.pdf(of: [shownPage])).task(id: satelliteArea) {
            guard let satelliteArea else { return }
            do {
                let image = try await SatelliteImage.load(satelliteArea)
                if !Task.isCancelled { loadedImage = (satelliteArea, image) }
            } catch {
                if !Task.isCancelled { editor.message = "The satellite image could not be loaded.\n\n\(error.localizedDescription)" }
            }
        }
    }

    private var shownPage: BookPage {
        guard let loadedImage, loadedImage.area == satelliteArea else { return page }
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
