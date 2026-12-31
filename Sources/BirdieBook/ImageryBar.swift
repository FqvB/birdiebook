import SwiftUI

/// Chooses whose satellite photo the map shows and, for Esri, from when. Small, because it always lies on the map.
struct ImageryBar: View {
    @ObservedObject var editor: CourseEditor
    /// The photos of the place that was looked up last, newest first.
    @State private var photos: [EsriImagery.Photo] = []
    @State private var shownPhoto: EsriImagery.Photo?
    @State private var isOpeningEsri = false
    @State private var isLoading = false
    @State private var problem: String?
    @State private var attempt = 0

    private struct Lookup: Equatable {
        let folder: CourseFolder?
        let hole: Int
        let release: Int?
        let isOpeningEsri: Bool
        let attempt: Int
    }

    private var release: Int? { editor.course.esriRelease }
    private var showsEsri: Bool { release != nil || isOpeningEsri }

    var body: some View {
        HStack(spacing: 4) {
            if showsEsri {
                // The arrows stay in place whatever is between them, so that they can be clicked again and again.
                step("Older photo", "chevron.left", by: 1)
                sourceMenu.frame(width: 190)
                step("Newer photo", "chevron.right", by: -1)
                if let problem {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).help(problem)
                    Button("Try again") { attempt += 1 }.controlSize(.small)
                }
            } else {
                sourceMenu
            }
        }
        .task(id: Lookup(folder: editor.folder, hole: editor.selectedHoleNumber, release: release, isOpeningEsri: isOpeningEsri, attempt: attempt)) {
            await lookUp()
        }
        .onChange(of: editor.folder) { isOpeningEsri = false }
    }

    private var sourceMenu: some View {
        Menu(title) {
            Toggle("Apple Maps", isOn: Binding(get: { !showsEsri }, set: { _ in
                isOpeningEsri = false
                editor.setEsriRelease(nil)
            }))
            if photos.isEmpty || !showsEsri {
                Toggle("Esri, with a choice of dates", isOn: Binding(get: { showsEsri }, set: { _ in isOpeningEsri = true }))
            } else {
                Section("Photos: \(EsriImagery.credit)") {
                    ForEach(photos) { photo in
                        Toggle(photo.name, isOn: Binding(get: { photo == shownPhoto }, set: { _ in show(photo) }))
                    }
                }
            }
        }
        .menuStyle(.borderlessButton).fixedSize()
        .overlay(alignment: .leading) { if isLoading { ProgressView().controlSize(.mini).offset(x: -18) } }
        .help(showsEsri ? "Satellite photo from \(EsriImagery.credit). Choose another date if shadows or clouds are in the way."
            : "Which satellite photo to show. Choose another one if shadows or clouds are in the way.")
    }

    private var title: String {
        guard showsEsri else { return "Apple Maps" }
        return "Esri" + (shownPhoto.map { ", \($0.name.prefix(1).lowercased() + $0.name.dropFirst())" } ?? "")
    }

    private func step(_ name: String, _ symbol: String, by offset: Int) -> some View {
        let target = photos.firstIndex { $0 == shownPhoto }.map { $0 + offset }
        return Button { if let target { show(photos[target]) } } label: {
            Label(name, systemImage: symbol).frame(width: 24, height: 20).contentShape(Rectangle())
        }
            .labelStyle(.iconOnly).buttonStyle(.borderless).help(name)
            .disabled(target.map { !photos.indices.contains($0) } ?? true)
    }

    private func show(_ photo: EsriImagery.Photo) {
        shownPhoto = photo
        editor.setEsriRelease(photo.release)
    }

    /// Repeated for every hole, because one course can lie on the edge of two photos.
    private func lookUp() async {
        problem = nil
        isLoading = false
        guard showsEsri else { return }
        guard let place = editor.imageryPlace else {
            problem = "Move the map to the course first."
            return
        }
        isLoading = true
        do {
            for try await history in EsriImagery.shared.histories(at: place) {
                guard let release else {
                    guard let newest = history.photos.first else { throw CourseError(errorDescription: "Esri has no photo of this place.") }
                    // This starts the lookup again, now with a photo to look for.
                    show(newest)
                    return
                }
                let photo = try await EsriImagery.shared.photo(shownBy: release, in: history)
                guard !Task.isCancelled else { return }
                photos = history.photos
                shownPhoto = photo
                isOpeningEsri = false
            }
            if !Task.isCancelled { isLoading = false }
        } catch {
            guard !Task.isCancelled else { return }
            isLoading = false
            photos = []
            shownPhoto = nil
            problem = "The photos from Esri could not be looked up. \(error.localizedDescription)"
        }
    }
}
