import Foundation

/// Moves one URL into a `.part` file, resuming where the file left off when the
/// server honours a Range request and starting over when it does not. A large file
/// from a server that offers ranges is handed to `RangedTransfer`.
struct PartTransfer {
    let transfer: HTTPTransfer
    let maxBytes: Int64
    /// What the source published, lower case: a split `.part` is resumed only under the same one.
    var sha256: String?
    /// How to split; its requests run in sessions of their own.
    let ranged: RangedTransfer
    let emit: @Sendable (DownloadEvent) -> Void

    private enum Outcome {
        case complete
        case restart
        case split(total: Int64, validator: String)
    }

    private enum Start {
        case fresh(total: Int64?)
        case resume(total: Int64?)
        case restart
    }

    static let progressInterval: TimeInterval = 0.1

    /// Returns once `part` holds the complete body. A transfer that is cancelled
    /// throws CancellationError and leaves the `.part` for the next run.
    ///
    /// A split `.part` is resumed from its sidecar; one the server no longer matches
    /// is started clean. A split that fails that way in a fresh download finishes on
    /// one stream.
    ///
    /// A `.part` is resumed only with the validator (ETag or Last-Modified) its first
    /// response carried, sent as `If-Range`: a server whose file changed answers 200
    /// with the new bytes instead of 206, so old and new content are never joined.
    /// A part with no validator is started over.
    func run(url: URL, part: URL) async throws {
        if let record = RangeRecord.resumable(for: part, sha256: sha256, maxBytes: maxBytes, maxParts: ranged.tuning.parts) {
            emit(.started(expectedBytes: record.total))
            if try await split(url: url, part: part, record: record) { return }
        } else if FileManager.default.fileExists(atPath: RangeRecord.file(for: part).path) {
            // Without a usable record the bytes of a split file mean nothing. A validator
            // file means a single stream owns the `.part` now, and only the record goes.
            if Self.savedValidator(for: part) == nil { Self.discard(part) }
            try? FileManager.default.removeItem(at: RangeRecord.file(for: part))
        }
        var offset = fileSize(part)
        var validator = Self.savedValidator(for: part)
        if offset > 0, validator == nil { Self.discard(part); offset = 0 }
        var maySplit = true
        for _ in 0..<3 {
            switch try await attempt(url: url, part: part, offset: offset, validator: validator, maySplit: maySplit) {
            case .complete:
                return
            case .restart:
                Self.discard(part)
            case .split(let total, let validator):
                Self.discard(part)
                let record = RangeRecord(total: total, validator: validator, sha256: sha256,
                                         count: ranged.tuning.count(for: total))
                emit(.started(expectedBytes: total))
                if try await split(url: url, part: part, record: record) { return }
                maySplit = false
            }
            (offset, validator) = (0, nil)
        }
        throw DownloadFailure.network("the server would not start a fresh download")
    }

    /// False when the server would not serve the ranges, with the parts thrown away.
    private func split(url: URL, part: URL, record: RangeRecord) async throws -> Bool {
        do {
            try await ranged.run(url: url, part: part, record: record)
            return true
        } catch is RangedTransfer.Unusable {
            Self.discard(part)
            return false
        }
    }

    // MARK: Validator

    private static func validatorFile(for part: URL) -> URL { part.appendingPathExtension("validator") }

    static func savedValidator(for part: URL) -> String? {
        guard let text = try? String(contentsOf: validatorFile(for: part), encoding: .utf8) else { return nil }
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }

    static func discard(_ part: URL, keepingPart: Bool = false) {
        if !keepingPart { try? FileManager.default.removeItem(at: part) }
        try? FileManager.default.removeItem(at: validatorFile(for: part))
        try? FileManager.default.removeItem(at: RangeRecord.file(for: part))
    }

    /// A strong ETag, else Last-Modified. A weak ETag cannot be used in If-Range.
    static func validator(of response: HTTPURLResponse) -> String? {
        if let tag = response.value(forHTTPHeaderField: "ETag")?.trimmingCharacters(in: .whitespaces),
           tag.hasPrefix("\""), tag.count >= 2 { return tag }
        let modified = response.value(forHTTPHeaderField: "Last-Modified")?.trimmingCharacters(in: .whitespaces)
        return modified?.isEmpty == false ? modified : nil
    }

    private func saveValidator(of response: HTTPURLResponse, for part: URL) {
        guard let value = Self.validator(of: response) else {
            try? FileManager.default.removeItem(at: Self.validatorFile(for: part))
            return
        }
        try? Data(value.utf8).write(to: Self.validatorFile(for: part), options: .atomic)
    }

    private func attempt(
        url: URL, part: URL, offset: Int64, validator: String?, maySplit: Bool
    ) async throws -> Outcome {
        var request = URLRequest(url: url)
        // Identity encoding keeps Content-Length and Range in terms of file bytes.
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        if offset > 0, let validator {
            request.setValue("bytes=\(offset)-", forHTTPHeaderField: "Range")
            request.setValue(validator, forHTTPHeaderField: "If-Range")
        }

        var handle: FileHandle?
        defer { try? handle?.close() }
        var received = offset
        var expected: Int64?
        var lastEmitted: Int64 = -1
        var lastEmitTime = Date.distantPast

        for try await event in transfer.events(for: request) {
            switch event {
            case .response(let response):
                switch try classify(response, offset: offset) {
                case .restart:
                    return .restart
                case .fresh(let total):
                    if maySplit, let split = splittable(response, total: total) { return split }
                    (received, expected) = (0, total)
                    saveValidator(of: response, for: part)
                case .resume(let total):
                    expected = total
                }
                try rejectOversize(expected, part: part)
                handle = try open(part, keepingFirst: received)
                emit(.started(expectedBytes: expected))
            case .data(let chunk):
                guard let handle else { throw DownloadFailure.network("data arrived before the response") }
                try handle.write(contentsOf: chunk)
                received += Int64(chunk.count)
                if received > maxBytes {
                    Self.discard(part)
                    throw DownloadFailure.sizeCapExceeded(limit: maxBytes)
                }
                if Date().timeIntervalSince(lastEmitTime) >= Self.progressInterval {
                    emit(.progress(received: received, expected: expected))
                    (lastEmitted, lastEmitTime) = (received, Date())
                }
            }
        }
        // A cancelled consumer ends the loop quietly; it must not look like success.
        try Task.checkCancellation()
        guard handle != nil else { throw DownloadFailure.network("the server sent no response") }
        if lastEmitted != received { emit(.progress(received: received, expected: expected)) }
        if let expected, received != expected {
            throw DownloadFailure.incomplete(received: received, expected: expected)
        }
        return .complete
    }

    private func classify(_ response: HTTPURLResponse, offset: Int64) throws -> Start {
        let length: Int64? = response.expectedContentLength >= 0 ? response.expectedContentLength : nil
        switch response.statusCode {
        case 206 where offset > 0:
            guard let range = Self.contentRange(response), range.start == offset else { return .restart }
            return .resume(total: range.total ?? length.map { offset + $0 })
        case 200:
            return .fresh(total: length)
        case 416 where offset > 0:
            return .restart
        default:
            throw DownloadFailure.httpStatus(response.statusCode)
        }
    }

    /// The whole file is coming and ranges would be worth it: its size is known and
    /// within the cap, the server says it serves bytes, and there is a validator to
    /// hold every range to the same version.
    private func splittable(_ response: HTTPURLResponse, total: Int64?) -> Outcome? {
        guard let total, total >= ranged.tuning.smallestFile, total <= maxBytes, Self.isIdentity(response),
              response.value(forHTTPHeaderField: "Accept-Ranges")?.lowercased().contains("bytes") == true,
              let validator = Self.validator(of: response)
        else { return nil }
        return .split(total: total, validator: validator)
    }

    /// Lengths and ranges count the file's own bytes only when nothing re-encodes them.
    static func isIdentity(_ response: HTTPURLResponse) -> Bool {
        let encoding = response.value(forHTTPHeaderField: "Content-Encoding")?.lowercased() ?? ""
        return encoding.isEmpty || encoding == "identity"
    }

    /// `Content-Range: bytes 1200-2999/3000`; the total may be `*`.
    static func contentRange(_ response: HTTPURLResponse) -> (start: Int64, total: Int64?)? {
        guard let header = response.value(forHTTPHeaderField: "Content-Range"),
              header.lowercased().hasPrefix("bytes ")
        else { return nil }
        let spec = header.dropFirst("bytes ".count).split(separator: "/", omittingEmptySubsequences: false)
        guard spec.count == 2, let start = spec[0].split(separator: "-").first.flatMap({ Int64($0) }) else {
            return nil
        }
        return (start, Int64(spec[1]))
    }

    private func rejectOversize(_ expected: Int64?, part: URL) throws {
        guard let expected, expected > maxBytes else { return }
        Self.discard(part)
        throw DownloadFailure.sizeCapExceeded(limit: maxBytes)
    }

    /// Opens `part` positioned after its first `kept` bytes, dropping anything beyond.
    private func open(_ part: URL, keepingFirst kept: Int64) throws -> FileHandle {
        if !FileManager.default.fileExists(atPath: part.path) {
            guard FileManager.default.createFile(atPath: part.path, contents: nil) else {
                throw DownloadFailure.disk("cannot create \(part.lastPathComponent)")
            }
        }
        let handle = try FileHandle(forWritingTo: part)
        try handle.truncate(atOffset: UInt64(kept))
        try handle.seek(toOffset: UInt64(kept))
        return handle
    }

    private func fileSize(_ url: URL) -> Int64 {
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size]) as? NSNumber
        return size?.int64Value ?? 0
    }
}
