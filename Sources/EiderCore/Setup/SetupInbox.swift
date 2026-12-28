import Foundation

/// The setup file's life in Documents: read into memory, deleted, then imported,
/// with the result written beside where it was. Deleted first because it holds a
/// certificate password, and nothing after that point can then leave it behind.
public enum SetupInbox {
    public static let fileName = "EiderSetup.json"
    public static let resultFileName = "EiderSetup.result.json"
    /// A certificate and profile are some tens of KB.
    public static let maxBytes = 4 * 1024 * 1024

    /// nil when there is no setup file, in which case nothing is touched.
    public static func run(
        in directory: URL, ownBundleID: String, target: some SetupTarget, now: Date = Date()
    ) async -> SetupResult? {
        guard let taken = take(directory.appendingPathComponent(fileName)) else { return nil }
        // An earlier import's result must not be read as this one's.
        let resultFile = directory.appendingPathComponent(resultFileName)
        try? FileManager.default.removeItem(at: resultFile)

        let result: SetupResult
        do {
            let file = try SetupFile(data: try taken.get())
            result = await SetupImporter.importing(file, ownBundleID: ownBundleID, into: target, now: now)
        } catch {
            result = SetupResult(importedAt: now, error: error.localizedDescription)
        }
        try? encoded(result).write(to: resultFile, options: .atomic)
        return result
    }

    static func encoded(_ result: SetupResult) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(result)
    }

    /// The file's bytes, with the file gone afterwards whether or not they could be read.
    private static func take(_ url: URL) -> Result<Data, SetupFailure>? {
        let manager = FileManager.default
        // Does not follow a symlink, so a link is seen as one.
        guard let attributes = try? manager.attributesOfItem(atPath: url.path) else { return nil }
        let type = attributes[.type] as? FileAttributeType
        guard type != .typeDirectory else { return nil }

        let read: Result<Data, SetupFailure>
        if type != .typeRegular {
            read = .failure(.notAFile)
        } else {
            read = bounded(url)
        }
        do {
            try manager.removeItem(at: url)
        } catch {
            try? Data().write(to: url)
            return .failure(.undeletable)
        }
        return read
    }

    /// Never more than the cap in memory, whatever the file grows to while it is read.
    private static func bounded(_ url: URL) -> Result<Data, SetupFailure> {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return .failure(.unreadableFile) }
        defer { try? handle.close() }
        var data = Data()
        do {
            while data.count <= maxBytes, let chunk = try handle.read(upToCount: maxBytes + 1 - data.count), !chunk.isEmpty {
                data.append(chunk)
            }
        } catch {
            return .failure(.unreadableFile)
        }
        return data.count > maxBytes ? .failure(.tooLarge) : .success(data)
    }
}
