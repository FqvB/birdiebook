import PDFKit
import SwiftUI

struct ContentView: View {
    @ObservedObject var editor: CourseEditor
    @State private var keyboardMonitor: Any?

    var body: some View {
        HStack(spacing: 0) {
            sidebar.frame(width: 260)
            Divider()
            VStack(spacing: 0) {
                pageRow.padding(8)
                if editor.isShowingHolePage {
                    PDFPreview(data: PDFRenderer.pdf(of: [.hole(editor.hole)]))
                } else {
                    toolRow.padding([.horizontal, .bottom], 8)
                    CourseMapView(editor: editor)
                }
            }
        }
        .navigationTitle("Hole \(editor.selectedHoleNumber)")
        .alert("BirdieBook", isPresented: Binding(get: { editor.errorMessage != nil },
                                                  set: { if !$0 { editor.errorMessage = nil } })) {
        } message: {
            Text(editor.errorMessage ?? "")
        }
        .onAppear {
            keyboardMonitor = keyboardMonitor ?? NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                editor.handleKeyDown(event) ? nil : event
            }
        }
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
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
                Text("Selected: \(shape.kind.rawValue)").font(.headline)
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
        case .select: "Click a shape to select it, then drag its points. Press B to add a bunker."
        case .myTee: "Click where you tee off."
        case .target: "Click the target."
        default: "Click each point, then press Return to finish. Escape cancels."
        }
    }

    private var pageRow: some View {
        HStack {
            Picker("View", selection: Binding(get: { editor.isShowingHolePage }, set: editor.showHolePage)) {
                Text("Map").tag(false)
                Text("Hole page").tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            Spacer()
            Text("Export").foregroundStyle(.secondary)
            ForEach(Book.allCases, id: \.self) { book in
                Button(book.rawValue) { editor.export(book) }
            }
        }
    }

    private var toolRow: some View {
        HStack {
            Picker("Tool", selection: Binding(get: { editor.activeTool }, set: editor.selectTool)) {
                ForEach(EditorTool.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            Spacer()
            Button("Undo", systemImage: "arrow.uturn.backward", action: editor.undo).disabled(!editor.canUndo)
        }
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
