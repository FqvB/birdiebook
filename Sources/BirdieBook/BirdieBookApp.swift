import SwiftUI

@main
struct BirdieBookApp: App {
    @NSApplicationDelegateAdaptor(ApplicationDelegate.self) private var applicationDelegate
    @StateObject private var editor = CourseEditor()

    init() {
        // `swift run BirdieBook --export` writes both books without opening a window.
        guard CommandLine.arguments.contains("--export") else { return }
        do {
            let course = try CourseFile.loadOrImport()
            for book in Book.allCases { try book.export(course).forEach { print($0.path) } }
            exit(0)
        } catch {
            print("Export failed: \(error.localizedDescription)")
            exit(1)
        }
    }

    var body: some Scene {
        Window("BirdieBook", id: "main") {
            ContentView(editor: editor).frame(minWidth: 1000, minHeight: 700)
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
