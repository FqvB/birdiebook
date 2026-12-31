import AppKit
import CryptoKit

/// Replaces the app with the latest release on GitHub.
///
/// A new version is downloaded and checked first. It takes the place of this one when the app restarts or quits, so
/// that work is never interrupted.
@MainActor
final class Updater: ObservableObject {
    private struct Release: Decodable {
        struct Asset: Decodable {
            let name: String
            let browser_download_url: URL
            /// Such as "sha256:6389a7…".
            let digest: String?
        }
        let tag_name: String
        let assets: [Asset]

        var version: String { tag_name.hasPrefix("v") ? String(tag_name.dropFirst()) : tag_name }
    }

    static let installsAutomaticallyKey = "installsUpdatesAutomatically"
    private static let latestReleaseURL = URL(string: "https://api.github.com/repos/FqvB/birdiebook/releases/latest")!
    private static let downloadPage = "github.com/FqvB/birdiebook/releases"

    /// A checked copy of the new version, waiting next to the app on the same disk.
    @Published private(set) var waitingUpdate: (version: String, application: URL)?
    @Published var asksToRestart = false
    @Published private(set) var status = ""
    @Published private(set) var isChecking = false

    static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String

    /// Only the downloaded app can be replaced. One built from the code belongs to that code and keeps its courses there.
    static let canUpdate = Bundle.main.bundleURL.pathExtension == "app" && version != nil
        && Bundle.main.object(forInfoDictionaryKey: "BirdieBookFolder") == nil

    func checkWhenOpened() async {
        guard UserDefaults.standard.object(forKey: Self.installsAutomaticallyKey) as? Bool ?? true else { return }
        await check()
    }

    func check() async {
        guard Self.canUpdate, let currentVersion = Self.version, !isChecking else { return }
        if waitingUpdate != nil {
            asksToRestart = true
            return
        }
        isChecking = true
        defer { isChecking = false }
        status = "Checking…"
        do {
            var request = URLRequest(url: Self.latestReleaseURL, cachePolicy: .reloadIgnoringLocalCacheData)
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            let (data, response) = try await URLSession.shared.data(for: request)
            try Self.checkResponse(response)
            let release = try JSONDecoder().decode(Release.self, from: data)
            guard Self.isVersion(release.version, newerThan: currentVersion) else {
                status = "BirdieBook is up to date."
                return
            }
            guard let asset = release.assets.first(where: { $0.name.hasSuffix(".dmg") }) else {
                throw CourseError(errorDescription: "Version \(release.version) has no disk image.")
            }
            guard FileManager.default.isWritableFile(atPath: Bundle.main.bundleURL.deletingLastPathComponent().path) else {
                throw CourseError(errorDescription: "Version \(release.version) is available, but BirdieBook cannot replace itself here. "
                    + "Move it to Applications, or download the new version from \(Self.downloadPage).")
            }
            status = "Downloading version \(release.version)…"
            let (download, downloadResponse) = try await URLSession.shared.download(from: asset.browser_download_url)
            defer { try? FileManager.default.removeItem(at: download) }
            try Self.checkResponse(downloadResponse)
            let application = try await Task.detached {
                try Self.checkedApplication(in: download, digest: asset.digest, version: release.version)
            }.value
            waitingUpdate = (release.version, application)
            status = "Version \(release.version) is installed when BirdieBook quits."
            asksToRestart = true
        } catch {
            status = "The update failed. \(error.localizedDescription)"
        }
    }

    func restart() {
        guard install() else { return }
        // Waits until this copy has quit, because macOS would otherwise bring it to the front instead of opening the new one.
        let opener = Process()
        opener.executableURL = URL(fileURLWithPath: "/bin/sh")
        opener.arguments = ["-c", "while kill -0 \"$1\" 2> /dev/null; do sleep 0.2; done; open \"$2\"", "sh",
                            String(ProcessInfo.processInfo.processIdentifier), Bundle.main.bundlePath]
        try? opener.run()
        // An open sheet, such as the question that led here, would keep the app from quitting.
        for window in NSApp.windows {
            if let sheet = window.attachedSheet { window.endSheet(sheet) }
        }
        NSApp.terminate(nil)
    }

    /// Puts the waiting update in the place of this app. If that fails, this app stays as it is.
    @discardableResult
    func install() -> Bool {
        guard let update = waitingUpdate else { return false }
        waitingUpdate = nil
        defer { try? FileManager.default.removeItem(at: update.application.deletingLastPathComponent()) }
        do {
            _ = try FileManager.default.replaceItemAt(Bundle.main.bundleURL, withItemAt: update.application, options: .usingNewMetadataOnly)
            return true
        } catch {
            status = "Version \(update.version) could not be installed. Download it from \(Self.downloadPage). \(error.localizedDescription)"
            return false
        }
    }

    /// A beta, such as 1.4-beta.1, comes before the version it leads up to.
    nonisolated static func isVersion(_ version: String, newerThan current: String) -> Bool {
        let parts = current.split(separator: "-", maxSplits: 1)
        let order = version.compare(String(parts.first ?? ""), options: .numeric)
        return order == .orderedDescending || (order == .orderedSame && parts.count == 2)
    }

    // MARK: Checking the download

    private nonisolated static func checkResponse(_ response: URLResponse) throws {
        guard let response = response as? HTTPURLResponse, response.statusCode != 200 else { return }
        throw CourseError(errorDescription: "GitHub answered with error \(response.statusCode).")
    }

    /// Copies the app out of a disk image, after making sure that it is complete, undamaged and the version it should be.
    private nonisolated static func checkedApplication(in diskImage: URL, digest: String?, version: String) throws -> URL {
        let files = FileManager.default
        let foundDigest = "sha256:" + SHA256.hash(data: try Data(contentsOf: diskImage)).map { String(format: "%02x", $0) }.joined()
        guard digest == foundDigest else { throw CourseError(errorDescription: "The download is damaged.") }

        let volume = files.temporaryDirectory.appendingPathComponent("BirdieBook-\(UUID().uuidString)")
        try files.createDirectory(at: volume, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: volume) }
        try run("/usr/bin/hdiutil", "attach", "-quiet", "-nobrowse", "-readonly", "-noautoopen", "-mountpoint", volume.path, diskImage.path)
        defer { try? run("/usr/bin/hdiutil", "detach", "-quiet", "-force", volume.path) }

        // On the same disk as the app, so that replacing it is a single move.
        let folder = try files.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: Bundle.main.bundleURL, create: true)
        let application = folder.appendingPathComponent("BirdieBook.app")
        do {
            try files.copyItem(at: volume.appendingPathComponent("BirdieBook.app"), to: application)
            try run("/usr/bin/codesign", "--verify", "--strict", "--deep", application.path)
            let information = NSDictionary(contentsOf: application.appendingPathComponent("Contents/Info.plist"))
            guard information?["CFBundleIdentifier"] as? String == Bundle.main.bundleIdentifier,
                  information?["CFBundleShortVersionString"] as? String == version else {
                throw CourseError(errorDescription: "The download is not BirdieBook \(version).")
            }
            let system = ProcessInfo.processInfo.operatingSystemVersion
            if let neededSystem = information?["LSMinimumSystemVersion"] as? String,
               neededSystem.compare("\(system.majorVersion).\(system.minorVersion)", options: .numeric) == .orderedDescending {
                throw CourseError(errorDescription: "Version \(version) needs macOS \(neededSystem).")
            }
            return application
        } catch {
            try? files.removeItem(at: folder)
            throw error
        }
    }

    private nonisolated static func run(_ program: String, _ arguments: String...) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: program)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw CourseError(errorDescription: "The download could not be opened (\(URL(fileURLWithPath: program).lastPathComponent)).")
        }
    }
}
