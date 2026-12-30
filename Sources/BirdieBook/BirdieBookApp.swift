import SwiftUI

@main
struct BirdieBookApp: App {
    @NSApplicationDelegateAdaptor(ApplicationDelegate.self) private var applicationDelegate
    @StateObject private var editor = CourseEditor()
    @StateObject private var updater = Updater()

    init() {
        // `swift run BirdieBook --export` writes the books of every course without opening a window.
        guard CommandLine.arguments.contains("--export") else { return }
        Task { @MainActor in
            do {
                for folder in CourseFolder.all() {
                    let course = try folder.load(), terrain = try Terrain.load(from: folder)
                    for book in Book.allCases { try await book.export(course, folder: folder, terrain: terrain).forEach { print($0.path) } }
                }
                exit(0)
            } catch {
                print("Export failed: \(error.localizedDescription)")
                exit(1)
            }
        }
        RunLoop.main.run()
    }

    var body: some Scene {
        Window("BirdieBook", id: "main") {
            ContentView(editor: editor).frame(minWidth: 1180, minHeight: 700)
                .task { await updater.checkWhenOpened() }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in updater.install() }
                .background(RestartQuestion(updater: updater))
        }
        Settings { SettingsView(editor: editor, updater: updater) }
    }
}

/// A view of its own, because the main view already has an alert.
private struct RestartQuestion: View {
    @ObservedObject var updater: Updater

    var body: some View {
        Color.clear.alert("BirdieBook \(updater.waitingUpdate?.version ?? "") is ready", isPresented: $updater.asksToRestart) {
            Button("Restart now", action: updater.restart)
            Button("When I quit", role: .cancel) {}
        } message: {
            Text("The new version has been downloaded. Your courses are kept.")
        }
    }
}

/// `swift run` starts a bare executable, which macOS treats as a background process until told otherwise.
final class ApplicationDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}
