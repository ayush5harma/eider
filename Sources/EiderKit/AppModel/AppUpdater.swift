import EiderCore
import Foundation

/// A release's app archive: where it is and what it must hash to.
public struct AppUpdateAsset: Equatable, Sendable {
    public let url: URL
    /// Lowercase hex, from the release list GitHub serves.
    public let sha256: String
    public let size: Int64?

    public init(url: URL, sha256: String, size: Int64? = nil) {
        self.url = url
        self.sha256 = sha256
        self.size = size
    }
}

public enum AppUpdateState: Equatable, Sendable {
    case idle
    case downloading(fraction: Double?)
    case verifying
    case installing
    /// The new version is in place at `bundle`; the running process is still the old one.
    case installed(version: String, bundle: URL)
    case failed(String)

    public var isWorking: Bool {
        switch self {
        case .downloading, .verifying, .installing: return true
        case .idle, .installed, .failed: return false
        }
    }
}

public enum AppUpdateFailure: Error, Equatable, CustomStringConvertible {
    case notAnAppBundle(String)
    case translocated
    case folderNotWritable(String)
    case hashMismatch(expected: String, actual: String)
    case unpackFailed(String)
    case unexpectedContents(String)
    case wrongApp(String)
    case wrongVersion(expected: String, found: String)
    case signatureInvalid(String)
    case replaceFailed(String)

    public var description: String {
        switch self {
        case .notAnAppBundle(let path):
            return "This copy of Eider is not inside an app bundle (\(path)), so it cannot replace itself. Update it the way it was installed."
        case .translocated:
            return "macOS is running Eider from a temporary read-only copy. Move Eider.app to the Applications folder, open it from there and try again."
        case .folderNotWritable(let path):
            return "Eider cannot write to \(path). Move Eider.app to a folder you own, or update it by hand."
        case .hashMismatch(let expected, let actual):
            return "The download does not match the checksum GitHub lists for it (expected \(expected.prefix(12))..., got \(actual.prefix(12))...). Nothing was changed."
        case .unpackFailed(let reason):
            return "The update archive could not be unpacked: \(reason)"
        case .unexpectedContents(let found):
            return "The update archive should hold Eider.app and nothing else, but holds \(found). Nothing was changed."
        case .wrongApp(let found):
            return "The update archive holds a different app (\(found)). Nothing was changed."
        case .wrongVersion(let expected, let found):
            return "The update archive holds version \(found), not \(expected). Nothing was changed."
        case .signatureInvalid(let reason):
            return "The new Eider's signature does not verify: \(reason). Nothing was changed."
        case .replaceFailed(let reason):
            return "The new version could not be put in place: \(reason)"
        }
    }
}

/// Replaces the running Eider.app with a newer release: download, check the
/// checksum, unpack, check it is Eider at the expected version with a valid
/// signature, move the old bundle to the Trash and the new one into its place.
///
/// What this can and cannot promise: Eider is ad hoc signed, so there is no
/// developer identity to pin. The checks tie the archive to what GitHub lists
/// for the release (the address is github.com over https, and the SHA-256 is
/// the one GitHub recorded at upload), which is the same trust as downloading
/// the zip from the release page by hand.
public struct AppUpdater: Sendable {
    public static let bundleIdentifier = "io.github.ayush5harma.Eider"
    /// Eider-0.1.19.zip is 6.7 MB; the cap only stops a runaway answer.
    public static let maxBytes: Int64 = 300 * 1024 * 1024

    public typealias Fetch = @Sendable (_ asset: AppUpdateAsset, _ version: String, _ progress: @escaping @Sendable (Double?) -> Void) async throws -> URL
    public typealias SignatureCheck = @Sendable (_ bundle: URL) throws -> Void
    public typealias TrashMove = @Sendable (_ bundle: URL) throws -> URL?

    private let fetch: Fetch
    private let checkSignature: SignatureCheck
    private let trash: TrashMove

    public init(
        paths: EiderPaths = EiderPaths(),
        fetch: Fetch? = nil,
        checkSignature: @escaping SignatureCheck = AppUpdater.codesignVerify,
        trash: @escaping TrashMove = AppUpdater.moveToTrash
    ) {
        self.fetch = fetch ?? Self.download(into: paths)
        self.checkSignature = checkSignature
        self.trash = trash
    }

    /// The app bundle that holds `executable`: the app's own binary
    /// (`Eider.app/Contents/MacOS/Eider`) or the command line tool inside it
    /// (`Eider.app/Contents/Resources/cli/bin/eider`). Nil for a tool installed
    /// from the tarball, which has no bundle to replace.
    public static func enclosingBundle(of executable: URL) -> URL? {
        var url = executable.resolvingSymlinksInPath().standardizedFileURL
        while url.path != "/" {
            if url.pathExtension == "app",
               FileManager.default.fileExists(atPath: url.appendingPathComponent("Contents/Info.plist").path) {
                return url
            }
            url.deleteLastPathComponent()
        }
        return nil
    }

    /// Refusals that need no download to find out.
    public static func checkReplaceable(_ bundle: URL) throws {
        guard bundle.pathExtension == "app" else { throw AppUpdateFailure.notAnAppBundle(bundle.path) }
        // Gatekeeper runs a quarantined app that was never moved from a randomised
        // read-only mount; replacing that copy would change nothing the person keeps.
        guard !bundle.path.contains("/AppTranslocation/") else { throw AppUpdateFailure.translocated }
        let folder = bundle.deletingLastPathComponent()
        guard FileManager.default.isWritableFile(atPath: folder.path) else {
            throw AppUpdateFailure.folderNotWritable(folder.path)
        }
    }

    /// Returns once the new version is in place at `bundle`. The caller relaunches.
    public func install(
        version: String, asset: AppUpdateAsset, replacing bundle: URL,
        report: @escaping @Sendable (AppUpdateState) -> Void = { _ in }
    ) async throws {
        try Self.checkReplaceable(bundle)
        report(.downloading(fraction: 0))
        let archive = try await fetch(asset, version) { report(.downloading(fraction: $0)) }
        defer { try? FileManager.default.removeItem(at: archive) }

        report(.verifying)
        let actual = try Hashing.sha256(ofFileAt: archive)
        guard actual.lowercased() == asset.sha256.lowercased() else {
            throw AppUpdateFailure.hashMismatch(expected: asset.sha256, actual: actual)
        }
        // Unpacked beside the bundle it replaces: the last step is then a rename
        // on one volume, which cannot leave half an app behind.
        let folder = bundle.deletingLastPathComponent()
        let work = folder.appendingPathComponent(".eider-update-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: work) }
        let fresh = try Self.unpack(archive, into: work)
        try Self.checkIdentity(of: fresh, version: version)
        try checkSignature(fresh)

        report(.installing)
        let trashed: URL?
        do {
            trashed = try trash(bundle)
        } catch {
            throw AppUpdateFailure.replaceFailed("the current version could not be moved to the Trash (\(error.localizedDescription))")
        }
        do {
            try FileManager.default.moveItem(at: fresh, to: bundle)
        } catch {
            // Put the old one back, so a failure never leaves the person without Eider.
            if let trashed { try? FileManager.default.moveItem(at: trashed, to: bundle) }
            throw AppUpdateFailure.replaceFailed(error.localizedDescription)
        }
        report(.installed(version: version, bundle: bundle))
    }

    // MARK: Steps

    static func unpack(_ archive: URL, into work: URL) throws -> URL {
        // ditto is what made the archive (Scripts/release.sh); it keeps symlinks,
        // permissions and extended attributes, which a signature covers.
        let result = try ProcessRunner.run("/usr/bin/ditto", ["-x", "-k", archive.path, work.path])
        guard result.succeeded else { throw AppUpdateFailure.unpackFailed(result.errorLine) }
        let contents = try FileManager.default.contentsOfDirectory(atPath: work.path).filter { $0 != "__MACOSX" }
        guard contents == ["Eider.app"] else {
            throw AppUpdateFailure.unexpectedContents(contents.sorted().joined(separator: ", "))
        }
        return work.appendingPathComponent("Eider.app", isDirectory: true)
    }

    static func checkIdentity(of bundle: URL, version: String) throws {
        let plistURL = bundle.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: plistURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            throw AppUpdateFailure.unexpectedContents("an Eider.app without a readable Info.plist")
        }
        let identifier = plist["CFBundleIdentifier"] as? String ?? "no bundle id"
        guard identifier == bundleIdentifier else { throw AppUpdateFailure.wrongApp(identifier) }
        let found = plist["CFBundleShortVersionString"] as? String ?? "none"
        guard found == version else { throw AppUpdateFailure.wrongVersion(expected: version, found: found) }
    }

    public static let moveToTrash: TrashMove = { try Trash.move($0) }

    public static let codesignVerify: SignatureCheck = { bundle in
        let result = try ProcessRunner.run("/usr/bin/codesign", ["--verify", "--deep", "--strict", bundle.path])
        guard result.succeeded else { throw AppUpdateFailure.signatureInvalid(result.errorLine) }
    }

    /// The live download: Eider's own download path (https on every redirect, a
    /// size cap, a `.part` file, the checksum checked on arrival).
    static func download(into paths: EiderPaths) -> Fetch {
        { asset, version, progress in
            let manager = DownloadManager(paths: paths, maxBytes: maxBytes)
            let release = CatalogVersion(version: version, downloadURL: asset.url, size: asset.size, sha256: asset.sha256)
            let app = CatalogApp(bundleID: bundleIdentifier, name: "Eider", versions: [release])
            var file: URL?
            for try await event in manager.download(release, of: app) {
                switch event {
                case .started(let expected):
                    progress(expected.map { _ in 0 })
                case .progress(let received, let expected):
                    progress((expected ?? asset.size).flatMap { $0 > 0 ? min(1, Double(received) / Double($0)) : nil })
                case .finished(let finished, _):
                    file = finished
                }
            }
            guard let file else { throw CancellationError() }
            return file
        }
    }
}
