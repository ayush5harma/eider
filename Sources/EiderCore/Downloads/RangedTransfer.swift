import Foundation

/// The numbers behind splitting a download; tests shrink them.
struct RangeTuning: Sendable {
    /// GitHub's release host limits each connection (8 to 45 KB/s), not the line,
    /// which gave other hosts 4 to 5 MB/s. Measured 2026-12-27: 8 ranges together
    /// 224 KB/s in one run and 125 KB/s in another; 16 together 291 KB/s. More than
    /// 16 has not been tried: measure before raising this.
    var parts = 16
    /// Below this the file stays on one stream: even at the slow host's rate the
    /// gain is about two minutes, and on any other host under a second.
    var smallestFile: Int64 = 4 << 20
    /// A part is never tinier than this (about 17 s at 30 KB/s), so a small file
    /// does not open 16 connections that are mostly handshake.
    var smallestPart: Int64 = 512 << 10
    /// Seconds without a byte before one part's connection is cut. A healthy one at
    /// 8 KB/s delivers every few seconds at worst, while one of the release host's
    /// four addresses gave nothing in 8 s (2026-12-27). Covers the redirect and TLS too.
    var idleTimeout: TimeInterval = 20
    /// Multiplied by the number of tries in a row that brought nothing.
    var retryDelay: TimeInterval = 1
    var barrenTries = 5

    func count(for total: Int64) -> Int {
        Int(max(1, min(Int64(parts), total / smallestPart)))
    }
}

/// The sidecar beside a split `.part` (`.part.ranges`): what a later run needs to
/// know that the bytes on disk still belong to the file it is about to ask for.
struct RangeRecord: Codable, Equatable {
    struct Part: Codable, Equatable {
        var start: Int64
        /// One past the last byte.
        var end: Int64
        var done: Int64
        var isComplete: Bool { start + done >= end }
    }

    var total: Int64
    var validator: String
    /// The checksum the source declared, lower case; nil when it declares none.
    var sha256: String?
    var parts: [Part]

    init(total: Int64, validator: String, sha256: String?, count: Int) {
        (self.total, self.validator, self.sha256) = (total, validator, sha256)
        let length = total / Int64(count)
        parts = (0..<count).map { index in
            let start = Int64(index) * length
            return Part(start: start, end: index == count - 1 ? total : start + length, done: 0)
        }
    }

    static func file(for part: URL) -> URL { part.appendingPathExtension("ranges") }

    /// The record for `part`, when its bytes can be built on. A validator file means
    /// a single stream has written the `.part` since, so the record is out of date.
    static func resumable(for part: URL, sha256: String?, maxBytes: Int64, maxParts: Int) -> RangeRecord? {
        guard PartTransfer.savedValidator(for: part) == nil,
              let data = try? Data(contentsOf: file(for: part)),
              let record = try? JSONDecoder().decode(RangeRecord.self, from: data),
              record.sha256 == sha256, !record.validator.isEmpty,
              record.total > 0, record.total <= maxBytes,
              (1...maxParts).contains(record.parts.count),
              (try? FileManager.default.attributesOfItem(atPath: part.path)[.size] as? Int64) == record.total
        else { return nil }
        var next: Int64 = 0
        for piece in record.parts {
            guard piece.start == next, piece.end > piece.start, piece.end <= record.total,
                  piece.done >= 0, piece.done <= piece.end - piece.start
            else { return nil }
            next = piece.end
        }
        // All done but never renamed: fetched again, so the server is asked once more.
        guard next == record.total, record.parts.contains(where: { !$0.isComplete }) else { return nil }
        return record
    }
}

/// Fetches one file as byte ranges, each on its own connection, into one
/// preallocated `.part`. Every try asks the original address, so a signed redirect
/// is never older than the request that uses it.
struct RangedTransfer {
    let configuration: URLSessionConfiguration
    let tuning: RangeTuning
    let emit: @Sendable (DownloadEvent) -> Void

    /// The server will not give ranges of the file the record describes; the caller
    /// throws the parts away.
    struct Unusable: Error {}

    /// On any other error, or cancellation, the `.part` and its record stay.
    func run(url: URL, part: URL, record: RangeRecord) async throws {
        let ledger = RangeLedger(record: record, part: part, emit: emit)
        try ledger.prepare()
        let pending = record.parts.indices.filter { !record.parts[$0].isComplete }
        ledger.workers = pending.count
        do {
            try await withThrowingTaskGroup(of: (Int, Bool).self) { group in
                for index in pending {
                    group.addTask { (index, try await fetch(index, url: url, ledger: ledger)) }
                }
                var deferred: [Int] = []
                while let (index, finished) = try await group.next() {
                    if !finished {
                        deferred.append(index)
                    } else if !deferred.isEmpty {
                        let next = deferred.removeFirst()
                        group.addTask { (next, try await fetch(next, url: url, ledger: ledger)) }
                    } else {
                        ledger.workers -= 1
                    }
                }
            }
            try Task.checkCancellation()
        } catch {
            ledger.save()
            throw error
        }
        ledger.finish()
    }

    /// True when the part is complete. False when the server turned the connection
    /// away while others were being served: the part waits for one of them to end.
    private func fetch(_ index: Int, url: URL, ledger: RangeLedger) async throws -> Bool {
        var barren = 0
        while true {
            try Task.checkCancellation()
            let before = ledger.part(index).done
            var failure: Error?
            do {
                try await attempt(index, url: url, ledger: ledger)
            } catch let error as URLError where error.code != .cancelled {
                failure = error
            } catch TransferError.notHTTP {
                failure = TransferError.notHTTP
            } catch let error as DownloadFailure {
                guard case .httpStatus = error else { throw error }
                failure = error
            }
            // A cancelled stream ends quietly, so this is checked before judging the try.
            try Task.checkCancellation()
            if ledger.part(index).isComplete { return true }
            barren = ledger.part(index).done > before ? 0 : barren + 1
            if case .httpStatus(let status) = failure as? DownloadFailure, status == 429 || status == 503,
               ledger.retireWorker() {
                return false
            }
            if barren >= tuning.barrenTries {
                throw failure ?? DownloadFailure.incomplete(received: ledger.received, expected: ledger.total)
            }
            if barren > 0 {
                try await Task.sleep(nanoseconds: UInt64(tuning.retryDelay * Double(barren) * 1_000_000_000))
            }
        }
    }

    private func attempt(_ index: Int, url: URL, ledger: RangeLedger) async throws {
        let piece = ledger.part(index)
        let from = piece.start + piece.done
        var request = URLRequest(url: url)
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        request.setValue("bytes=\(from)-\(piece.end - 1)", forHTTPHeaderField: "Range")
        request.setValue(ledger.validator, forHTTPHeaderField: "If-Range")

        // A session per try: the release host speaks HTTP/2, where one session would
        // carry every range over one connection and gain nothing, and a retry on a
        // stalled connection would only stall again.
        let own = configuration.copy() as! URLSessionConfiguration
        own.timeoutIntervalForRequest = tuning.idleTimeout
        let transfer = HTTPTransfer(configuration: own)
        defer { transfer.invalidate() }

        var handle: FileHandle?
        defer { try? handle?.close() }
        var position = from

        for try await event in transfer.events(for: request) {
            switch event {
            case .response(let response):
                try check(response, from: from, ledger: ledger)
                handle = try FileHandle(forWritingTo: ledger.file)
                try handle?.seek(toOffset: UInt64(from))
            case .data(let chunk):
                guard let handle else { throw DownloadFailure.network("data arrived before the response") }
                let wanted = chunk.prefix(Int(min(Int64(chunk.count), piece.end - position)))
                try handle.write(contentsOf: wanted)
                position += Int64(wanted.count)
                ledger.add(Int64(wanted.count), to: index)
            }
            if position >= piece.end { return }
        }
    }

    /// `If-Range` is sent, but the release host ignores it (a wrong one still got
    /// 206, 2026-12-27), so the validator on each answer is compared as well.
    private func check(_ response: HTTPURLResponse, from: Int64, ledger: RangeLedger) throws {
        switch response.statusCode {
        case 206:
            guard let range = PartTransfer.contentRange(response), range.start == from, range.total == ledger.total,
                  PartTransfer.isIdentity(response), PartTransfer.validator(of: response) == ledger.validator
            else { throw Unusable() }
        case 200, 416:
            throw Unusable()
        default:
            throw DownloadFailure.httpStatus(response.statusCode)
        }
    }
}

/// What the parts of one download share: bytes done, the sidecar, the progress
/// stream and the number of connections still allowed.
final class RangeLedger: @unchecked Sendable {
    let file: URL
    let total: Int64
    let validator: String
    private let emit: @Sendable (DownloadEvent) -> Void
    private let lock = NSLock()
    private let saving = NSLock()
    private var record: RangeRecord
    private var _received: Int64
    private var _workers = 0
    private var lastEmitted: Int64 = -1
    private var lastEmitTime = Date.distantPast
    private var lastSaveTime = Date()

    /// How often the sidecar catches up, which is what a killed process loses.
    private static let saveInterval: TimeInterval = 1

    init(record: RangeRecord, part: URL, emit: @escaping @Sendable (DownloadEvent) -> Void) {
        (self.record, file, total, validator, self.emit) = (record, part, record.total, record.validator, emit)
        _received = record.parts.reduce(0) { $0 + $1.done }
    }

    var received: Int64 { lock.withLock { _received } }

    var workers: Int {
        get { lock.withLock { _workers } }
        set { lock.withLock { _workers = newValue } }
    }

    /// False for the last one standing, which keeps trying.
    func retireWorker() -> Bool {
        lock.withLock {
            guard _workers > 1 else { return false }
            _workers -= 1
            return true
        }
    }

    func part(_ index: Int) -> RangeRecord.Part { lock.withLock { record.parts[index] } }

    /// Record first, then the file at its full size (sparse, so no space is taken twice).
    /// No validator file: a build that knows nothing of ranges then starts over
    /// rather than appending to a file that is already full length.
    func prepare() throws {
        try? FileManager.default.removeItem(at: file.appendingPathExtension("validator"))
        try JSONEncoder().encode(record).write(to: RangeRecord.file(for: file), options: .atomic)
        if !FileManager.default.fileExists(atPath: file.path),
           !FileManager.default.createFile(atPath: file.path, contents: nil) {
            throw DownloadFailure.disk("cannot create \(file.lastPathComponent)")
        }
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        try handle.truncate(atOffset: UInt64(total))
    }

    func add(_ count: Int64, to index: Int) {
        let due: Bool = lock.withLock {
            record.parts[index].done += count
            _received += count
            // Emitted under the lock so that totals cannot arrive out of order.
            let now = Date()
            if now.timeIntervalSince(lastEmitTime) >= PartTransfer.progressInterval {
                emit(.progress(received: _received, expected: total))
                (lastEmitted, lastEmitTime) = (_received, now)
            }
            guard now.timeIntervalSince(lastSaveTime) >= Self.saveInterval else { return false }
            lastSaveTime = now
            return true
        }
        if due { save() }
    }

    /// The bytes are synced before the record that vouches for them is written.
    func save() {
        saving.withLock {
            let snapshot = lock.withLock { record }
            guard let handle = try? FileHandle(forWritingTo: file) else { return }
            defer { try? handle.close() }
            guard (try? handle.synchronize()) != nil,
                  let data = try? JSONEncoder().encode(snapshot) else { return }
            try? data.write(to: RangeRecord.file(for: file), options: .atomic)
        }
    }

    /// Every byte is in: report the total and drop the record.
    func finish() {
        lock.withLock {
            if lastEmitted != _received { emit(.progress(received: _received, expected: total)) }
        }
        saving.withLock { try? FileManager.default.removeItem(at: RangeRecord.file(for: file)) }
    }
}
