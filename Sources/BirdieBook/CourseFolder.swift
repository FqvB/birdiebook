import Foundation

/// One course: a folder in courses/ named after it, with its shapes, terrain and exported books.
struct CourseFolder: Hashable {
    let url: URL

    var name: String { url.lastPathComponent }
    var exportsURL: URL { url.appendingPathComponent("exports") }
    private var courseURL: URL { url.appendingPathComponent("course.json") }

    /// The downloaded app keeps its courses in Documents. An app built with build_app.sh uses the project folder,
    /// which the script writes into it, and `swift run` uses the current directory.
    private static let library: URL = {
        if let projectFolder = Bundle.main.object(forInfoDictionaryKey: "BirdieBookFolder") as? String {
            return URL(fileURLWithPath: projectFolder).appendingPathComponent("courses")
        }
        if Bundle.main.bundleURL.pathExtension == "app" { return URL.documentsDirectory.appendingPathComponent("BirdieBook") }
        return URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("courses")
    }()

    static func all() -> [CourseFolder] {
        let contents = try? FileManager.default.contentsOfDirectory(at: library, includingPropertiesForKeys: [.isDirectoryKey],
                                                                    options: .skipsHiddenFiles)
        return (contents ?? [])
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            .map(CourseFolder.init)
            .filter(\.holdsCourse)
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Other folders, such as downloaded elevation files, can lie among the courses.
    private var holdsCourse: Bool {
        let files = try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)
        return (files ?? []).contains { $0.lastPathComponent == "course.json" || $0.pathExtension == "geojson" }
    }

    /// The name itself, or with a number when there already is a course called that.
    static func unusedName(like name: String) -> String {
        // The name comes from a file, so it may hold what a folder name cannot.
        let cleaned = name.components(separatedBy: CharacterSet(charactersIn: "/:").union(.controlCharacters)).joined(separator: " ")
            .trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: ".")))
        let base = cleaned.isEmpty ? "Course" : String(cleaned.prefix(100))
        let candidates = sequence(first: 1) { $0 + 1 }.lazy.map { $0 == 1 ? base : "\(base) \($0)" }
        return candidates.first { !FileManager.default.fileExists(atPath: library.appendingPathComponent($0).path) } ?? base
    }

    static func create(named name: String, _ course: GolfCourse) throws -> CourseFolder {
        guard !name.isEmpty, !name.hasPrefix("."), !name.contains("/"), !name.contains(":") else {
            throw CourseError(errorDescription: "“\(name)” cannot be used as a folder name.")
        }
        let folder = CourseFolder(url: library.appendingPathComponent(name))
        guard !FileManager.default.fileExists(atPath: folder.url.path) else {
            throw CourseError(errorDescription: "There is already a course called “\(name)”.")
        }
        try FileManager.default.createDirectory(at: folder.url, withIntermediateDirectories: true)
        try folder.save(course)
        return folder
    }

    /// Reads course.json. The first time, it is made from the .geojson file in the folder.
    func load() throws -> GolfCourse {
        if FileManager.default.fileExists(atPath: courseURL.path) {
            let course = try JSONDecoder().decode(GolfCourse.self, from: Data(contentsOf: courseURL))
            guard !course.holes.isEmpty, course.holes.map(\.number) == Array(1...course.holes.count) else {
                throw CourseError(errorDescription: "The holes in course.json are not numbered in order from 1.")
            }
            return course
        }
        let files = try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)
        guard let importURL = files.first(where: { $0.pathExtension == "geojson" }) else {
            throw CourseError(errorDescription: "The folder “\(name)” has no course.json and no .geojson file.")
        }
        let importedCourse = try GolfCourse(importingGeoJSONFrom: importURL)
        try save(importedCourse)
        return importedCourse
    }

    func save(_ course: GolfCourse) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(course).write(to: courseURL, options: .atomic)
    }
}

struct CourseError: LocalizedError {
    var errorDescription: String?
}
