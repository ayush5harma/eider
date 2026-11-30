import Foundation
import ZIPFoundation

/// Adds what the App Store adds when it installs an app: iTunesMetadata.plist at
/// the archive root and the account's sinf (the FairPlay licence) inside the app.
/// Ported from ipatool's applyPatches/writeMetadata (appstore_download.go) and
/// ReplicateSinf (appstore_replicate_sinf.go), majd/ipatool, MIT, 3b02b4c.
///
/// ipatool writes a new archive; ZIPFoundation's update mode appends the entries
/// where the central directory was and rewrites only the directory, so a
/// multi-GB IPA is neither copied nor read into memory. The encrypted binaries
/// are not touched.
enum IPAPatcher {
    struct Result: Equatable {
        var bundleID: String?
        var displayVersion: String?
    }

    /// Writing into the package failed (a full disk, say). The package itself is
    /// fine and ZIPFoundation rolls the archive back, so the download is kept.
    struct WriteFailure: Error {
        var error: AppStoreError
    }

    /// Info.plist and Manifest.plist are a few KB; anything this big is not one.
    private static let plistLimit = 16 << 20

    static func patch(_ ipa: URL, metadata: Data, sinfs: [Data]) throws -> Result {
        let archive: Archive
        do {
            archive = try Archive(url: ipa, accessMode: .update)
        } catch {
            throw AppStoreError.server("The downloaded package is not a readable IPA.")
        }
        // The main app's own Info.plist, Payload/<Name>.app/Info.plist; not a watch
        // app's or an extension's further down.
        guard let infoEntry = archive.first(where: { isMainAppFile($0.path, named: "Info.plist") }),
              let info = PlistDictionary(data: try read(infoEntry, from: archive)) else {
            throw AppStoreError.server("The downloaded package has no app Info.plist.")
        }
        let appDirectory = String(infoEntry.path.dropLast("Info.plist".count))

        // Apple's legacy iOS apps can predate CFBundleSupportedPlatforms; only a
        // declaration without iPhoneOS means another platform (ipatool's validatePackagePlatform).
        if let platforms = info.array("CFBundleSupportedPlatforms") as? [String], !platforms.contains("iPhoneOS") {
            throw AppStoreError.unavailable("This package is not an iPhone or iPad app.")
        }

        var sinfPaths: [String] = []
        if let manifestEntry = archive[appDirectory + "SC_Info/Manifest.plist"],
           let manifest = PlistDictionary(data: try read(manifestEntry, from: archive)),
           let paths = manifest.array("SinfPaths") as? [String], !paths.isEmpty {
            // One sinf per SinfPaths entry, in order; a mismatch means the answer is for another package.
            guard paths.count == sinfs.count else {
                throw AppStoreError.server("Apple sent \(sinfs.count) sinf(s) for a package that expects \(paths.count).")
            }
            sinfPaths = paths
        } else if !sinfs.isEmpty {
            guard let executable = info.string("CFBundleExecutable") else {
                throw AppStoreError.server("The app's Info.plist names no executable to place the sinf beside.")
            }
            sinfPaths = ["SC_Info/\(executable).sinf"]
        }
        for (path, sinf) in zip(sinfPaths, sinfs) {
            guard isSafeRelativePath(path) else {
                throw AppStoreError.server("The package's Manifest.plist names an unsafe sinf path.")
            }
            try write(sinf, to: appDirectory + path, in: archive)
        }
        try write(metadata, to: "iTunesMetadata.plist", in: archive)
        return Result(bundleID: info.string("CFBundleIdentifier"), displayVersion: info.string("CFBundleShortVersionString"))
    }

    static func isMainAppFile(_ path: String, named name: String) -> Bool {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        return parts.count == 3 && parts[0] == "Payload" && parts[1].hasSuffix(".app") && parts[1].count > 4
            && parts[2] == name
    }

    private static func isSafeRelativePath(_ path: String) -> Bool {
        !path.isEmpty && !path.hasPrefix("/")
            && !path.split(separator: "/", omittingEmptySubsequences: false).contains { $0.isEmpty || $0 == ".." || $0 == "." }
    }

    private static func read(_ entry: Entry, from archive: Archive) throws -> Data {
        guard entry.type == .file, entry.uncompressedSize <= plistLimit, entry.compressedSize <= plistLimit else {
            throw AppStoreError.server("\(entry.path) in the package is not a property list.")
        }
        var data = Data()
        do {
            _ = try archive.extract(entry) { data.append($0) }
        } catch {
            throw AppStoreError.server("Could not read \(entry.path) from the package.")
        }
        return data
    }

    /// Adds `data` at `path`. An entry already there with other contents is removed
    /// first; ZIPFoundation's remove copies the archive, but Apple's packages ship
    /// without these entries, so that path is for a re-run on a patched file.
    private static func write(_ data: Data, to path: String, in archive: Archive) throws {
        do {
            if let existing = archive[path] {
                // A sinf or metadata file is small; compare only one that could be ours.
                if existing.type == .file, existing.uncompressedSize == Int64(data.count),
                   existing.compressedSize <= plistLimit {
                    var current = Data()
                    _ = try archive.extract(existing) { current.append($0) }
                    if current == data { return }
                }
                try archive.remove(existing)
            }
            try archive.addEntry(with: path, type: .file, uncompressedSize: Int64(data.count),
                                 compressionMethod: .deflate) { position, size in
                let start = Int(position)
                return data.subdata(in: start..<min(start + size, data.count))
            }
        } catch {
            throw WriteFailure(error: .server("Could not write \(path) into the package: \(error.localizedDescription)"))
        }
    }
}
