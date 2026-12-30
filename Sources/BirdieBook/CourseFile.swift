import AppKit
import UniformTypeIdentifiers

/// A course in a single file, to give to someone else or to move to another Mac. Elevation data is left out,
/// because it is far too large.
struct CourseFile: Codable {
    static let fileExtension = "birdiebook"
    private static let currentVersion = 1

    private var version = Self.currentVersion
    var name: String
    var course: GolfCourse

    init(name: String, course: GolfCourse, includingPlan: Bool) {
        self.name = name
        self.course = includingPlan ? course : course.withoutPlan
    }

    init(readingFrom url: URL) throws {
        guard let file = try? JSONDecoder().decode(CourseFile.self, from: Data(contentsOf: url)) else {
            throw CourseError(errorDescription: "\(url.lastPathComponent) is not a BirdieBook course, or it is damaged.")
        }
        guard file.version <= Self.currentVersion else {
            throw CourseError(errorDescription: "\(url.lastPathComponent) was made with a newer version of BirdieBook. Update the app first.")
        }
        // The rest of the app relies on these, so a file from elsewhere is checked before it is used.
        guard file.course.isValid else {
            throw CourseError(errorDescription: "\(url.lastPathComponent) holds shapes or holes that cannot be right, so it was not imported.")
        }
        self = file
    }

    func write(to url: URL) throws {
        try JSONEncoder().encode(self).write(to: url, options: .atomic)
    }
}

extension GolfCourse {
    /// Only the course: no shots, targets, measurements or notes, and each tee back at the start of its centreline.
    var withoutPlan: GolfCourse {
        var course = self
        for index in course.holes.indices {
            course.holes[index].notes = ""
            course.holes[index].shapes.removeAll { !$0.kind.belongsToCourse }
            course.holes[index].myTee = course.holes[index].firstShape(ofKind: .centreline)?.points.first
        }
        return course
    }

    fileprivate var isValid: Bool {
        func isOnEarth(_ point: GeographicPoint) -> Bool { abs(point.latitude) <= 90 && abs(point.longitude) <= 180 }
        return !holes.isEmpty && holes.map(\.number) == Array(1...holes.count) && holes.allSatisfy { hole in
            hole.myTee.map(isOnEarth) ?? true && hole.shapes.allSatisfy { shape in
                shape.points.count >= shape.kind.minimumPointCount && shape.points.allSatisfy(isOnEarth)
                    && (shape.treeDiameter.map { $0 > 0 && $0 < 100 } ?? true) && (shape.playOption ?? 0) >= 0
            }
        } && (startingLocation.map(isOnEarth) ?? true)
    }
}

/// The panels that ask for a file, with a checkbox for what belongs to the player.
@MainActor
enum CourseFilePanel {
    private static let type = UTType(filenameExtension: CourseFile.fileExtension) ?? .json

    static func askWhereToExport(courseNamed name: String) -> (url: URL, includesPlan: Bool)? {
        let panel = NSSavePanel()
        panel.title = "Export course"
        panel.nameFieldStringValue = "\(name).\(CourseFile.fileExtension)"
        panel.allowedContentTypes = [type]
        return ask(panel, checkbox: "Include my shots, targets, measurements, notes and tees")
    }

    static func askWhatToImport() -> (url: URL, includesPlan: Bool)? {
        let panel = NSOpenPanel()
        panel.title = "Import course"
        panel.prompt = "Import"
        panel.allowedContentTypes = [type]
        return ask(panel, checkbox: "Include the shots, targets, measurements, notes and tees in the file")
    }

    private static func ask(_ panel: NSSavePanel, checkbox title: String) -> (url: URL, includesPlan: Bool)? {
        let checkbox = NSButton(checkboxWithTitle: title, target: nil, action: nil)
        checkbox.state = .on
        checkbox.sizeToFit()
        let view = NSView(frame: checkbox.frame.insetBy(dx: -20, dy: -12))
        view.setBoundsOrigin(.zero)
        checkbox.setFrameOrigin(NSPoint(x: 20, y: 12))
        view.addSubview(checkbox)
        panel.accessoryView = view
        // An open panel hides the checkbox behind a button otherwise. This only works once the view is in place.
        (panel as? NSOpenPanel)?.isAccessoryViewDisclosed = true
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        return (url, checkbox.state == .on)
    }
}
