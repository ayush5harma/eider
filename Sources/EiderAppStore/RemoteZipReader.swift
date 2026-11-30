import Foundation
import ZIPFoundation

/// Reads the main app's Info.plist out of a remote IPA with HTTP range requests,
/// for a version's display string and release date without downloading it.
/// Same approach as ipatool's readVersionMetadataFromIPA (appstore_partial_zip.go,
/// majd/ipatool, MIT, 3b02b4c, ipatool PR #472); the ZIP parsing is Eider's own,
/// after PKWARE's APPNOTE (end of central directory, ZIP64 locator and record,
/// central directory headers, local file header).
struct RemoteZipReader {
    let transport: any AppStoreTransport
    let url: URL

    struct AppInfo: Equatable {
        var displayVersion: String
        var releaseDate: Date?
    }

    /// The end of central directory record is within the last 64 KiB plus 22
    /// bytes; the ZIP64 locator and record sit right before it.
    private static let tailLength: Int64 = 128 << 10
    private static let directoryLimit: Int64 = 64 << 20
    private static let plistLimit: Int64 = 16 << 20

    func mainAppInfo() async throws -> AppInfo {
        let (tail, tailStart, size) = try await fetchTail()
        let directory = try await centralDirectory(tail: tail, tailStart: tailStart, size: size)
        guard let entry = Self.entries(in: directory).first(where: {
            IPAPatcher.isMainAppFile($0.name, named: "Info.plist")
        }) else {
            throw AppStoreError.server("The package has no app Info.plist.")
        }
        guard entry.uncompressedSize <= Self.plistLimit, entry.compressedSize <= Self.plistLimit else {
            throw AppStoreError.server("The package's Info.plist is too large to be one.")
        }
        let header = try await range(entry.localHeaderOffset, length: 30)
        guard header.uint32(at: 0) == 0x0403_4B50 else { throw Self.unreadable }
        let dataStart = entry.localHeaderOffset + 30 + Int64(header.uint16(at: 26)) + Int64(header.uint16(at: 28))
        let compressed = entry.compressedSize == 0 ? Data() : try await range(dataStart, length: entry.compressedSize)

        let plistData: Data
        switch entry.method {
        case 0:
            plistData = compressed
        case 8:
            var inflated = Data()
            do {
                _ = try Data.decompress(size: Int64(compressed.count), bufferSize: 64 << 10, skipCRC32: true,
                                        provider: { position, size in
                                            let start = Int(position)
                                            return compressed.subdata(in: start..<min(start + size, compressed.count))
                                        }, consumer: { inflated.append($0) })
            } catch {
                throw Self.unreadable
            }
            plistData = inflated
        default:
            throw AppStoreError.server("The package's Info.plist uses an unsupported compression.")
        }
        guard let info = PlistDictionary(data: plistData) else { throw Self.unreadable }
        guard let version = info.string("CFBundleShortVersionString") ?? info.string("bundleShortVersionString") else {
            throw AppStoreError.server("The package's Info.plist has no display version.")
        }
        return AppInfo(displayVersion: version, releaseDate: Self.releaseDate(info) ?? entry.modified)
    }

    private static let unreadable = AppStoreError.server("Could not read the package's Info.plist from Apple.")

    // MARK: Ranges

    private func fetchTail() async throws -> (Data, Int64, Int64) {
        let response = try await get(range: "bytes=-\(Self.tailLength)")
        guard let contentRange = ContentRange(response.header("Content-Range")), let start = contentRange.start,
              let size = contentRange.total else { throw Self.unreadable }
        return (response.body, start, size)
    }

    private func range(_ start: Int64, length: Int64) async throws -> Data {
        let response = try await get(range: "bytes=\(start)-\(start + length - 1)")
        guard ContentRange(response.header("Content-Range"))?.start == start,
              Int64(response.body.count) == length else { throw Self.unreadable }
        return response.body
    }

    private func get(range: String) async throws -> AppStoreHTTPResponse {
        let request = AppStoreHTTPRequest(url: url, headers: ["Range": range, "Accept-Encoding": "identity",
                                                              "User-Agent": Store.userAgent])
        let response: AppStoreHTTPResponse
        do {
            response = try await transport.send(request)
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw AppStoreError.server("Could not reach Apple: \(error.localizedDescription)")
        }
        // Apple's package host answers ranges with 206 (ipatool relies on it); a 200
        // would be the whole IPA, which this reader refuses rather than keeps.
        guard response.statusCode == 206 else { throw Self.unreadable }
        return response
    }

    // MARK: Central directory

    private func centralDirectory(tail: Data, tailStart: Int64, size: Int64) async throws -> Data {
        guard tail.count >= 22 else { throw Self.unreadable }
        var position = tail.count - 22
        while position >= 0, tail.uint32(at: position) != 0x0605_4B50 { position -= 1 }
        guard position >= 0 else { throw Self.unreadable }

        var directorySize = Int64(tail.uint32(at: position + 12))
        var directoryOffset = Int64(tail.uint32(at: position + 16))
        if directorySize == 0xFFFF_FFFF || directoryOffset == 0xFFFF_FFFF || tail.uint16(at: position + 10) == 0xFFFF {
            // ZIP64: the locator (20 bytes) points at the ZIP64 end of central directory record.
            let locator = position - 20
            guard locator >= 0, tail.uint32(at: locator) == 0x0706_4B50 else { throw Self.unreadable }
            let recordOffset = Int64(tail.uint64(at: locator + 8))
            let record: Data
            if recordOffset >= tailStart, recordOffset + 56 <= tailStart + Int64(tail.count) {
                let start = Int(recordOffset - tailStart)
                record = tail.subdata(in: start..<start + 56)
            } else {
                record = try await range(recordOffset, length: 56)
            }
            guard record.uint32(at: 0) == 0x0606_4B50 else { throw Self.unreadable }
            directorySize = Int64(record.uint64(at: 40))
            directoryOffset = Int64(record.uint64(at: 48))
        }
        guard directorySize > 0, directorySize <= Self.directoryLimit, directoryOffset + directorySize <= size else {
            throw Self.unreadable
        }
        if directoryOffset >= tailStart, directoryOffset + directorySize <= tailStart + Int64(tail.count) {
            let start = Int(directoryOffset - tailStart)
            return tail.subdata(in: start..<start + Int(directorySize))
        }
        return try await range(directoryOffset, length: directorySize)
    }

    struct DirectoryEntry {
        var name: String
        var method: UInt16
        var compressedSize: Int64
        var uncompressedSize: Int64
        var localHeaderOffset: Int64
        var modified: Date?
    }

    static func entries(in directory: Data) -> [DirectoryEntry] {
        var entries: [DirectoryEntry] = []
        var position = 0
        while position + 46 <= directory.count, directory.uint32(at: position) == 0x0201_4B50 {
            let nameLength = Int(directory.uint16(at: position + 28))
            let extraLength = Int(directory.uint16(at: position + 30))
            let commentLength = Int(directory.uint16(at: position + 32))
            let next = position + 46 + nameLength + extraLength + commentLength
            guard next <= directory.count else { break }
            let nameData = directory.subdata(in: position + 46..<position + 46 + nameLength)
            let extra = directory.subdata(in: position + 46 + nameLength..<position + 46 + nameLength + extraLength)
            var compressed = Int64(directory.uint32(at: position + 20))
            var uncompressed = Int64(directory.uint32(at: position + 24))
            var offset = Int64(directory.uint32(at: position + 42))
            var unixTime: UInt32?
            // Extra fields: 0x0001 holds the ZIP64 values that are 0xFFFFFFFF above, in
            // this order; 0x5455 is the extended timestamp, modification time first.
            var field = 0
            while field + 4 <= extra.count {
                let id = extra.uint16(at: field)
                let length = Int(extra.uint16(at: field + 2))
                let body = field + 4
                guard body + length <= extra.count else { break }
                if id == 0x0001 {
                    var cursor = body
                    if uncompressed == 0xFFFF_FFFF, cursor + 8 <= body + length {
                        uncompressed = Int64(extra.uint64(at: cursor))
                        cursor += 8
                    }
                    if compressed == 0xFFFF_FFFF, cursor + 8 <= body + length {
                        compressed = Int64(extra.uint64(at: cursor))
                        cursor += 8
                    }
                    if offset == 0xFFFF_FFFF, cursor + 8 <= body + length {
                        offset = Int64(extra.uint64(at: cursor))
                    }
                } else if id == 0x5455, length >= 5, extra[extra.startIndex + body] & 1 == 1 {
                    unixTime = extra.uint32(at: body + 1)
                }
                field = body + length
            }
            let modified = unixTime.map { Date(timeIntervalSince1970: TimeInterval($0)) }
                ?? dosDate(date: directory.uint16(at: position + 14), time: directory.uint16(at: position + 12))
            entries.append(DirectoryEntry(name: String(decoding: nameData, as: UTF8.self),
                                          method: directory.uint16(at: position + 10), compressedSize: compressed,
                                          uncompressedSize: uncompressed, localHeaderOffset: offset, modified: modified))
            position = next
        }
        return entries
    }

    /// MS-DOS date and time, read as UTC the way Go's archive/zip reads them, so
    /// a release date matches what ipatool prints for the same package.
    static func dosDate(date: UInt16, time: UInt16) -> Date? {
        var components = DateComponents()
        components.timeZone = TimeZone(identifier: "UTC")
        components.year = 1980 + Int(date >> 9)
        components.month = Int((date >> 5) & 0xF)
        components.day = Int(date & 0x1F)
        components.hour = Int(time >> 11)
        components.minute = Int((time >> 5) & 0x3F)
        components.second = Int(time & 0x1F) * 2
        guard (1...12).contains(components.month ?? 0), (1...31).contains(components.day ?? 0) else { return nil }
        return Calendar(identifier: .gregorian).date(from: components)
    }

    /// `releaseDate` or `ReleaseDate` when the Info.plist has one: a date, an
    /// RFC 3339 or "2006-01-02" string, or seconds since 1970.
    static func releaseDate(_ info: PlistDictionary) -> Date? {
        for key in ["releaseDate", "ReleaseDate"] {
            switch info.values[key] {
            case let date as Date:
                return date
            case let number as NSNumber:
                return Date(timeIntervalSince1970: number.doubleValue)
            case let text as String:
                let text = text.trimmingCharacters(in: .whitespaces)
                if let date = ISO8601DateFormatter().date(from: text) { return date }
                let formatter = DateFormatter()
                formatter.locale = Locale(identifier: "en_US_POSIX")
                formatter.timeZone = TimeZone(identifier: "UTC")
                for format in ["yyyy-MM-dd", "EEEE, MMMM d, yyyy"] {
                    formatter.dateFormat = format
                    if let date = formatter.date(from: text) { return date }
                }
            default:
                continue
            }
        }
        return nil
    }
}

extension Data {
    func uint16(at offset: Int) -> UInt16 {
        let base = startIndex + offset
        return UInt16(self[base]) | UInt16(self[base + 1]) << 8
    }

    func uint32(at offset: Int) -> UInt32 {
        UInt32(uint16(at: offset)) | UInt32(uint16(at: offset + 2)) << 16
    }

    func uint64(at offset: Int) -> UInt64 {
        UInt64(uint32(at: offset)) | UInt64(uint32(at: offset + 4)) << 32
    }
}
