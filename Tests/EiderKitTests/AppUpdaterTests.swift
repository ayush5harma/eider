import EiderCore
@testable import EiderKit
import XCTest

/// The updater against real bundles, real archives (ditto, as the release
/// script makes them) and real file moves, in a temporary folder. The download
/// is a local file and the Trash is a folder, so nothing leaves the test.
final class AppUpdaterTests: XCTestCase {
    private var root: URL!
    private var trashFolder: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("eider-updater-\(UUID().uuidString)", isDirectory: true)
        trashFolder = root.appendingPathComponent("Trash", isDirectory: true)
        try FileManager.default.createDirectory(at: trashFolder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: Fixtures

    /// A bundle with an Info.plist and a marker file that says which build it is.
    @discardableResult
    private func makeApp(in folder: URL, named name: String = "Eider.app", version: String,
                         identifier: String = AppUpdater.bundleIdentifier, marker: String) throws -> URL {
        let app = folder.appendingPathComponent(name, isDirectory: true)
        let contents = app.appendingPathComponent("Contents", isDirectory: true)
        try FileManager.default.createDirectory(at: contents.appendingPathComponent("MacOS"), withIntermediateDirectories: true)
        let plist: [String: Any] = ["CFBundleIdentifier": identifier, "CFBundleShortVersionString": version, "CFBundleExecutable": "Eider"]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            .write(to: contents.appendingPathComponent("Info.plist"))
        try Data(marker.utf8).write(to: contents.appendingPathComponent("MacOS/Eider"))
        return app
    }

    /// The archive of a bundle, made the way Scripts/release.sh makes it.
    private func archive(_ app: URL, as name: String = "update.zip") throws -> (file: URL, sha256: String) {
        let zip = root.appendingPathComponent(name)
        let result = try ProcessRunner.run("/usr/bin/ditto", ["-c", "-k", "--keepParent", app.path, zip.path])
        XCTAssertTrue(result.succeeded, result.errorLine)
        return (zip, try Hashing.sha256(ofFileAt: zip))
    }

    private func updater(serving file: URL, signatureIsValid: Bool = true, trashFails: Bool = false) -> AppUpdater {
        let trashFolder = trashFolder!
        return AppUpdater(
            fetch: { _, _, progress in
                progress(0.5)
                // The updater deletes what it downloaded, so each run gets its own copy.
                let copy = file.deletingLastPathComponent().appendingPathComponent("download-\(UUID().uuidString).zip")
                try FileManager.default.copyItem(at: file, to: copy)
                return copy
            },
            checkSignature: { _ in if !signatureIsValid { throw AppUpdateFailure.signatureInvalid("test") } },
            trash: { bundle in
                if trashFails { throw CocoaError(.fileWriteNoPermission) }
                let target = trashFolder.appendingPathComponent(bundle.lastPathComponent)
                try FileManager.default.moveItem(at: bundle, to: target)
                return target
            })
    }

    private func marker(of app: URL) -> String? {
        try? String(contentsOf: app.appendingPathComponent("Contents/MacOS/Eider"), encoding: .utf8)
    }

    private func installed(in folder: URL) throws -> URL {
        let apps = folder.appendingPathComponent("Applications", isDirectory: true)
        try FileManager.default.createDirectory(at: apps, withIntermediateDirectories: true)
        return try makeApp(in: apps, version: "0.1.0", marker: "old")
    }

    private func staged(version: String = "0.2.0", identifier: String = AppUpdater.bundleIdentifier) throws -> URL {
        let stage = root.appendingPathComponent("stage-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: true)
        return try makeApp(in: stage, version: version, identifier: identifier, marker: "new")
    }

    // MARK: Tests

    func testAnUpdateReplacesTheBundleAndKeepsTheOldOneInTheTrash() async throws {
        let current = try installed(in: root)
        let (zip, sha) = try archive(try staged())
        let states = StateLog()
        try await updater(serving: zip).install(
            version: "0.2.0", asset: AppUpdateAsset(url: URL(string: "https://github.com/x")!, sha256: sha), replacing: current
        ) { states.add($0) }

        XCTAssertEqual(marker(of: current), "new", "the new build is at the old path")
        XCTAssertEqual(marker(of: trashFolder.appendingPathComponent("Eider.app")), "old", "the old build went to the Trash")
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: current.deletingLastPathComponent().path)
        XCTAssertEqual(leftovers, ["Eider.app"], "no work folder is left beside the app")
        XCTAssertEqual(states.all.last, .installed(version: "0.2.0", bundle: current))
        XCTAssertTrue(states.all.contains(.verifying) && states.all.contains(.installing))
        let downloads = try FileManager.default.contentsOfDirectory(atPath: root.path).filter { $0.hasPrefix("download-") }
        XCTAssertEqual(downloads, [], "the downloaded archive is removed")
    }

    func testADownloadThatDoesNotMatchItsChecksumChangesNothing() async throws {
        let current = try installed(in: root)
        let (zip, _) = try archive(try staged())
        let wrong = String(repeating: "0", count: 64)
        await assertFails(updater(serving: zip), version: "0.2.0", sha: wrong, replacing: current) {
            guard case .hashMismatch(let expected, _) = $0 else { return false }
            return expected == wrong
        }
        XCTAssertEqual(marker(of: current), "old")
    }

    func testAnArchiveOfAnotherAppOrVersionIsRefused() async throws {
        let current = try installed(in: root)
        let (other, otherSHA) = try archive(try staged(identifier: "com.example.other"), as: "other.zip")
        await assertFails(updater(serving: other), version: "0.2.0", sha: otherSHA, replacing: current) { $0 == .wrongApp("com.example.other") }

        let (older, olderSHA) = try archive(try staged(version: "0.1.5"), as: "older.zip")
        await assertFails(updater(serving: older), version: "0.2.0", sha: olderSHA, replacing: current) {
            $0 == .wrongVersion(expected: "0.2.0", found: "0.1.5")
        }

        let stage = root.appendingPathComponent("renamed", isDirectory: true)
        try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: true)
        let renamed = try makeApp(in: stage, named: "Other.app", version: "0.2.0", marker: "new")
        let (wrongName, wrongNameSHA) = try archive(renamed, as: "renamed.zip")
        await assertFails(updater(serving: wrongName), version: "0.2.0", sha: wrongNameSHA, replacing: current) { $0 == .unexpectedContents("Other.app") }

        XCTAssertEqual(marker(of: current), "old")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: trashFolder.path), [], "nothing was moved to the Trash")
    }

    func testABadSignatureIsRefusedBeforeAnythingMoves() async throws {
        let current = try installed(in: root)
        let (zip, sha) = try archive(try staged())
        await assertFails(updater(serving: zip, signatureIsValid: false), version: "0.2.0", sha: sha, replacing: current) {
            $0 == .signatureInvalid("test")
        }
        XCTAssertEqual(marker(of: current), "old")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: current.deletingLastPathComponent().path), ["Eider.app"])
    }

    func testWhenTheOldVersionCannotBeMovedTheUpdateStopsAndItStays() async throws {
        let current = try installed(in: root)
        let (zip, sha) = try archive(try staged())
        await assertFails(updater(serving: zip, trashFails: true), version: "0.2.0", sha: sha, replacing: current) {
            if case .replaceFailed = $0 { return true } else { return false }
        }
        XCTAssertEqual(marker(of: current), "old")
    }

    /// The real check: a bundle nobody signed fails `codesign --verify`, and an
    /// ad hoc signed one passes (Eider's releases are ad hoc signed).
    func testTheRealSignatureCheckTellsSignedFromUnsigned() throws {
        let app = try staged()
        XCTAssertThrowsError(try AppUpdater.codesignVerify(app)) { error in
            guard case AppUpdateFailure.signatureInvalid = error else { return XCTFail("got \(error)") }
        }
        let sign = try ProcessRunner.run("/usr/bin/codesign", ["--force", "--sign", "-", app.path])
        XCTAssertTrue(sign.succeeded, sign.errorLine)
        XCTAssertNoThrow(try AppUpdater.codesignVerify(app))
        // A change after signing must be caught.
        try Data("tampered".utf8).write(to: app.appendingPathComponent("Contents/MacOS/Eider"))
        XCTAssertThrowsError(try AppUpdater.codesignVerify(app))
    }

    func testRefusalsThatNeedNoDownload() throws {
        XCTAssertThrowsError(try AppUpdater.checkReplaceable(URL(fileURLWithPath: "/usr/local/bin/eider"))) {
            XCTAssertEqual($0 as? AppUpdateFailure, .notAnAppBundle("/usr/local/bin/eider"))
        }
        let translocated = URL(fileURLWithPath: "/private/var/folders/xx/T/AppTranslocation/ABC/d/Eider.app")
        XCTAssertThrowsError(try AppUpdater.checkReplaceable(translocated)) {
            XCTAssertEqual($0 as? AppUpdateFailure, .translocated)
        }
        XCTAssertThrowsError(try AppUpdater.checkReplaceable(URL(fileURLWithPath: "/System/Applications/Eider.app"))) {
            XCTAssertEqual($0 as? AppUpdateFailure, .folderNotWritable("/System/Applications"))
        }
    }

    func testTheEnclosingBundleOfTheAppAndOfTheToolInsideIt() throws {
        let app = try makeApp(in: root, version: "0.1.0", marker: "x").resolvingSymlinksInPath()
        XCTAssertEqual(AppUpdater.enclosingBundle(of: app.appendingPathComponent("Contents/MacOS/Eider"))?.path, app.path)
        XCTAssertEqual(AppUpdater.enclosingBundle(of: app.appendingPathComponent("Contents/Resources/cli/bin/eider"))?.path, app.path)
        XCTAssertNil(AppUpdater.enclosingBundle(of: URL(fileURLWithPath: "/usr/local/bin/eider")), "a tool from the tarball has no app")
    }

    // MARK: Helpers

    private func assertFails(
        _ updater: AppUpdater, version: String, sha: String, replacing bundle: URL,
        file: StaticString = #filePath, line: UInt = #line, _ matches: (AppUpdateFailure) -> Bool
    ) async {
        do {
            try await updater.install(version: version, asset: AppUpdateAsset(url: URL(string: "https://github.com/x")!, sha256: sha), replacing: bundle)
            XCTFail("the update should have been refused", file: file, line: line)
        } catch let failure as AppUpdateFailure {
            XCTAssertTrue(matches(failure), "unexpected failure: \(failure)", file: file, line: line)
        } catch {
            XCTFail("unexpected error: \(error)", file: file, line: line)
        }
    }
}

private final class StateLog: @unchecked Sendable {
    private let lock = NSLock()
    private var states: [AppUpdateState] = []
    func add(_ state: AppUpdateState) { lock.withLock { states.append(state) } }
    var all: [AppUpdateState] { lock.withLock { states } }
}
