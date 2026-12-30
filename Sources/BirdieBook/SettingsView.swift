import SwiftUI

/// What is set once and then left alone, kept out of the main window.
struct SettingsView: View {
    static let showsGreenSizeKey = "showsGreenSize"

    @ObservedObject var editor: CourseEditor
    @ObservedObject var updater: Updater
    @AppStorage(Updater.installsAutomaticallyKey) private var installsUpdatesAutomatically = true
    @AppStorage(Self.showsGreenSizeKey) private var showsGreenSize = true

    var body: some View {
        Form {
            Section {
                Toggle("Satellite images", isOn: Binding(get: { editor.course.printsSatelliteImages }, set: editor.setPrintsSatelliteImages))
                Toggle("Compass", isOn: Binding(get: { editor.course.printsCompass }, set: editor.setPrintsCompass))
                Toggle("My measurements", isOn: Binding(get: { editor.course.printsMeasurements }, set: editor.setPrintsMeasurements))
            } header: {
                Text("Printed pages of \(editor.folder?.name ?? "this course")")
            } footer: {
                Text("Each course remembers its own choice.").foregroundStyle(.secondary)
            }
            .disabled(editor.folder == nil)
            Section("Map") {
                Toggle("Length and width of the green", isOn: $showsGreenSize)
                Toggle("Find edges of bunkers, greens and water by colour", isOn: $editor.findsEdges)
            }
            if Updater.canUpdate, let version = Updater.version {
                Section("Version \(version)") {
                    Toggle("Install updates automatically", isOn: $installsUpdatesAutomatically)
                    HStack {
                        Text(updater.status).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Button("Check now") { Task { await updater.check() } }.disabled(updater.isChecking)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 440)
        .fixedSize(horizontal: false, vertical: true)
    }
}
