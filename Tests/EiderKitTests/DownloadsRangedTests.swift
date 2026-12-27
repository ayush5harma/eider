import CryptoKit
import XCTest
@testable import EiderCore

/// Downloads split into byte ranges (`RangedTransfer`), against the stub network.
final class DownloadsRangedTests: XCTestCase {
    private typealias Reply = StubURLProtocol.Reply

    private let url = URL(string: "https://cdn.example.com/app.ipa")!
    private let body = Data((0..<8000).map { UInt8(truncatingIfNeeded: $0 &* 7 &+ $0 / 251) })
    private var paths: EiderPaths!

    override func setUpWithError() throws {
        StubURLProtocol.reset()
        paths = try CatalogFixtures.temporaryHome()
    }

    override func tearDown() { StubURLProtocol.reset() }

    // MARK: A server that serves ranges

    /// The default is a well-behaved server; a test overrides `ranged` to misbehave.
    /// `ranged` gets the requested bounds and how many times that start was asked for before.
    private func serve(
        _ data: Data, etag: String? = "\"v1\"", acceptRanges: Bool = true,
        ranged: (@Sendable (_ range: ClosedRange<Int>, _ seen: Int) -> Reply?)? = nil
    ) {
        let counter = Counter()
        StubURLProtocol.handler = { request in
            var headers = Self.octets
            if let etag { headers["ETag"] = etag }
            guard let range = Self.range(of: request, total: data.count) else {
                if acceptRanges { headers["Accept-Ranges"] = "bytes" }
                return Reply(headers: headers, chunks: [data])
            }
            if let reply = ranged?(range, counter.next(range.upperBound)) { return reply }
            return Self.partial(data, range, etag: etag)
        }
    }

    /// Without a type URLSession holds a response back until it has 512 bytes to sniff.
    private static let octets = ["Content-Type": "application/octet-stream"]

    private static func partial(_ data: Data, _ range: ClosedRange<Int>, etag: String? = "\"v1\"",
                                total: Int? = nil, hang: Bool = false) -> Reply {
        var headers = octets
        headers["Content-Range"] = "bytes \(range.lowerBound)-\(range.upperBound)/\(total ?? data.count)"
        if let etag { headers["ETag"] = etag }
        return Reply(status: 206, headers: headers, chunks: [data.subdata(in: range.lowerBound..<range.upperBound + 1)], hang: hang)
    }

    private static func range(of request: URLRequest, total: Int) -> ClosedRange<Int>? {
        guard let header = request.value(forHTTPHeaderField: "Range") else { return nil }
        let bounds = header.dropFirst("bytes=".count).split(separator: "-", omittingEmptySubsequences: false)
        guard let first = Int(bounds[0]) else { return nil }
        return first...(Int(bounds[1]) ?? total - 1)
    }

    private var ranges: [ClosedRange<Int>] {
        StubURLProtocol.requests.compactMap { Self.range(of: $0, total: body.count) }
    }

    // MARK: Helpers

    private func tuning(_ change: (inout RangeTuning) -> Void = { _ in }) -> RangeTuning {
        var tuning = RangeTuning()
        tuning.parts = 8
        tuning.smallestFile = 4000
        tuning.smallestPart = 500
        tuning.idleTimeout = 0.5
        tuning.retryDelay = 0.01
        change(&tuning)
        return tuning
    }

    private func manager(maxBytes: Int64 = 1 << 20, _ tuning: RangeTuning? = nil) -> DownloadManager {
        DownloadManager(paths: paths, configuration: StubURLProtocol.configuration(), maxBytes: maxBytes,
                        ranged: tuning ?? self.tuning())
    }

    private func app(sha256: String? = nil) -> (CatalogApp, CatalogVersion) {
        let release = CatalogVersion(version: "1.0", downloadURL: url, sha256: sha256)
        return (CatalogApp(bundleID: "com.example.app", name: "App", versions: [release]), release)
    }

    private func run(_ manager: DownloadManager? = nil, sha256: String? = nil) async throws -> [DownloadEvent] {
        let pair = app(sha256: sha256)
        var events: [DownloadEvent] = []
        for try await event in (manager ?? self.manager()).download(pair.1, of: pair.0) { events.append(event) }
        return events
    }

    private func failure(_ work: () async throws -> [DownloadEvent]) async -> DownloadFailure? {
        do {
            _ = try await work()
            XCTFail("expected a failure")
            return nil
        } catch {
            return error as? DownloadFailure
        }
    }

    private func sha(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private var destination: URL { paths.downloads.appendingPathComponent("com.example.app-1.0.ipa") }
    private var part: URL { DownloadManager.partFile(for: destination, url: url) }
    private var sidecar: URL { part.appendingPathExtension("ranges") }

    private func exists(_ file: URL) -> Bool { FileManager.default.fileExists(atPath: file.path) }

    private func assertDownloaded(_ data: Data, file: StaticString = #filePath, line: UInt = #line) throws {
        XCTAssertEqual(try Data(contentsOf: destination), data, file: file, line: line)
        XCTAssertFalse(exists(part), "no .part left", file: file, line: line)
        XCTAssertFalse(exists(sidecar), "no sidecar left", file: file, line: line)
    }

    private func record() throws -> RangeRecord {
        try JSONDecoder().decode(RangeRecord.self, from: Data(contentsOf: sidecar))
    }

    private func waitUntil(timeout: TimeInterval = 5, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline { return XCTFail("timed out") }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    /// A run cancelled while every part of the 8 x 1000 byte file holds its first 400 bytes.
    private func interrupt(sha256: String? = nil) async throws {
        serve(body) { [body] range, _ in
            var reply = Self.partial(body, range, hang: true)
            reply.chunks = [body.subdata(in: range.lowerBound..<range.lowerBound + 400)]
            return reply
        }
        let pair = app(sha256: sha256)
        let stream = manager(tuning { $0.idleTimeout = 30 }).download(pair.1, of: pair.0)
        let consumer = Task {
            for try await _ in stream {}
        }
        // Each part counts its bytes right after writing them, with no suspension between.
        try await waitUntil {
            guard let held = try? Data(contentsOf: part), held.count == 8000 else { return false }
            return (0..<8).allSatisfy { held[$0 * 1000..<$0 * 1000 + 400] == body[$0 * 1000..<$0 * 1000 + 400] }
        }
        consumer.cancel()
        _ = try? await consumer.value
        try await waitUntil { (try? record().parts.map(\.done)) == Array(repeating: 400, count: 8) }
        StubURLProtocol.reset()
    }

    // MARK: Splitting

    func testALargeFileIsFetchedAsRangesThatJoinToTheWholeFile() async throws {
        serve(body)
        let events = try await run(sha256: sha(body))

        XCTAssertNil(StubURLProtocol.requests.first?.value(forHTTPHeaderField: "Range"), "the first request is today's")
        XCTAssertEqual(ranges.sorted { $0.lowerBound < $1.lowerBound },
                       (0..<8).map { $0 * 1000...$0 * 1000 + 999 })
        for request in StubURLProtocol.requests.dropFirst() {
            XCTAssertEqual(request.url, url)
            XCTAssertEqual(request.value(forHTTPHeaderField: "If-Range"), "\"v1\"")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Accept-Encoding"), "identity")
        }
        XCTAssertEqual(events.first, .started(expectedBytes: 8000))
        XCTAssertEqual(events.last, .finished(file: destination, sha256: sha(body)))
        try assertDownloaded(body)
    }

    func testProgressOnlyGrowsAndEndsAtTheTotal() async throws {
        serve(body)
        let received = try await run().compactMap { event -> Int64? in
            if case .progress(let received, let expected) = event {
                XCTAssertEqual(expected, 8000)
                return received
            }
            return nil
        }
        XCTAssertEqual(received, received.sorted())
        XCTAssertEqual(received.last, 8000)
    }

    func testTheFirstStreamIsDroppedOnceTheFileIsSplit() async throws {
        serve(body)
        let whole = StubURLProtocol.handler!
        StubURLProtocol.handler = { request in
            var reply = whole(request)
            if request.value(forHTTPHeaderField: "Range") == nil {
                (reply.headers["Content-Length"], reply.chunks, reply.hang) = ("8000", [], true)
            }
            return reply
        }
        _ = try await run()
        try await waitUntil { StubURLProtocol.stopCount == 9 }
        try assertDownloaded(body)
    }

    func testPartsAreNeverSmallerThanTheSmallestPart() async throws {
        serve(body)
        _ = try await run(manager(tuning { $0.smallestPart = 3000 }))
        XCTAssertEqual(ranges.sorted { $0.lowerBound < $1.lowerBound }, [0...3999, 4000...7999])
        try assertDownloaded(body)
    }

    func testTheShippedNumbers() {
        let shipped = RangeTuning()
        XCTAssertEqual(shipped.parts, 16)
        XCTAssertEqual(shipped.count(for: 4 << 20), 8, "the smallest file that is split")
        XCTAssertEqual(shipped.count(for: 12_357_590), 16)
        XCTAssertEqual(shipped.count(for: 8 << 30), 16)
    }

    func testASmallFileTakesTheSingleStream() async throws {
        serve(body.prefix(3999))
        _ = try await run()
        XCTAssertEqual(StubURLProtocol.requests.count, 1)
        try assertDownloaded(Data(body.prefix(3999)))
    }

    func testAServerThatDoesNotOfferRangesOrAValidatorTakesTheSingleStream() async throws {
        for (etag, acceptRanges) in [("\"v1\"", false), (nil, true), ("W/\"weak\"", true)] as [(String?, Bool)] {
            StubURLProtocol.reset()
            paths = try CatalogFixtures.temporaryHome()
            serve(body, etag: etag, acceptRanges: acceptRanges)
            _ = try await run()
            XCTAssertEqual(StubURLProtocol.requests.count, 1, "\(String(describing: etag)) \(acceptRanges)")
            try assertDownloaded(body)
        }
    }

    func testAFileOverTheCapIsRefusedBeforeAnyPart() async {
        serve(body)
        let error = await failure { try await run(manager(maxBytes: 7999)) }
        XCTAssertEqual(error, .sizeCapExceeded(limit: 7999))
        XCTAssertEqual(StubURLProtocol.requests.count, 1)
        XCTAssertFalse(exists(part))
    }

    func testAPartThatSendsMoreThanItWasAskedForIsCutToItsRange() async throws {
        serve(body) { [body] range, _ in
            var reply = Self.partial(body, range)
            reply.chunks = [body.subdata(in: range.lowerBound..<body.count)]
            return reply
        }
        _ = try await run()
        try assertDownloaded(body)
    }

    // MARK: Falling back

    private func assertFallsBack(ranged: @escaping @Sendable (ClosedRange<Int>, Int) -> Reply?,
                                 file: StaticString = #filePath, line: UInt = #line) async throws {
        serve(body, ranged: ranged)
        _ = try await run()
        let plain = StubURLProtocol.requests.filter { $0.value(forHTTPHeaderField: "Range") == nil }
        XCTAssertEqual(plain.count, 2, "the probe, then one stream", file: file, line: line)
        try assertDownloaded(body, file: file, line: line)
    }

    func testA200InsteadOf206FallsBackToOneStream() async throws {
        try await assertFallsBack { [body] range, _ in
            range.lowerBound == 3000 ? Reply(headers: ["ETag": "\"v1\""], chunks: [body]) : nil
        }
    }

    func testAChangedTotalFallsBackToOneStream() async throws {
        try await assertFallsBack { [body] range, _ in
            range.lowerBound == 3000 ? Self.partial(body, range, total: 9000) : nil
        }
    }

    /// GitHub's release host answered 206 to a wrong If-Range (measured 2026-12-27),
    /// so the validator on each part is what keeps old and new bytes apart.
    func testAChangedValidatorOnA206FallsBackToOneStream() async throws {
        try await assertFallsBack { [body] range, _ in
            range.lowerBound == 3000 ? Self.partial(body, range, etag: "\"v2\"") : nil
        }
    }

    func testARefusedRangeFallsBackToOneStream() async throws {
        try await assertFallsBack { range, _ in range.lowerBound == 3000 ? Reply(status: 416) : nil }
    }

    // MARK: Stalls, retries, giving up

    func testAStalledPartIsCutAndResumedFromItsLastByteThroughTheOriginalAddress() async throws {
        let signed = URL(string: "https://signed.example.net/asset?token=1")!
        serve(body) { [body] range, _ in
            guard range.lowerBound == 3000 else { return nil }
            var reply = Self.partial(body, range, hang: true)
            reply.chunks = [body.subdata(in: 3000..<3300)]
            return reply
        }
        let files = StubURLProtocol.handler!
        StubURLProtocol.handler = { [url] request in
            request.url == url ? Reply(status: 302, redirectTo: signed) : files(request)
        }
        _ = try await run()

        let retry = StubURLProtocol.requests.filter { $0.value(forHTTPHeaderField: "Range") == "bytes=3300-3999" }
        XCTAssertEqual(retry.map(\.url), [url, signed], "the retry asks the original address again")
        try assertDownloaded(body)
    }

    func testAPartThatKeepsMakingSomeProgressIsNotGivenUp() async throws {
        serve(body) { [body] range, _ in
            guard 3000...3999 ~= range.lowerBound else { return nil }
            var reply = Self.partial(body, range)
            reply.chunks = [body.subdata(in: range.lowerBound..<min(range.lowerBound + 100, 4000))]
            return reply
        }
        _ = try await run()
        XCTAssertEqual(ranges.filter { $0.upperBound == 3999 }.count, 10, "more tries than a barren part gets")
        try assertDownloaded(body)
    }

    func testAPartWithNoNewByteInFiveTriesFailsAndTheOthersAreKeptForTheNextRun() async throws {
        serve(body) { range, _ in range.lowerBound == 3000 ? Reply(status: 500) : nil }
        // Waits long enough for the other parts to finish first.
        let error = await failure { try await run(manager(tuning { $0.retryDelay = 0.1 })) }

        XCTAssertEqual(error, .httpStatus(500))
        XCTAssertEqual(ranges.filter { $0.lowerBound == 3000 }.count, 5)
        XCTAssertFalse(exists(destination))
        XCTAssertEqual(try record().parts.map(\.done), [1000, 1000, 1000, 0, 1000, 1000, 1000, 1000])

        StubURLProtocol.reset()
        serve(body)
        _ = try await run()
        XCTAssertEqual(StubURLProtocol.requests.count, 1, "no probe, only the missing range")
        XCTAssertEqual(ranges, [3000...3999])
        try assertDownloaded(body)
    }

    func testAPartThatOnlyStallsFailsAsANetworkError() async {
        serve(body) { [body] range, _ in
            guard range.lowerBound == 3000 else { return nil }
            var reply = Self.partial(body, range, hang: true)
            (reply.headers["Content-Length"], reply.chunks) = ("1000", [])
            return reply
        }
        let error = await failure { try await run(manager(tuning { $0.idleTimeout = 0.1 })) }
        XCTAssertEqual(error?.code, "download.network")
        XCTAssertEqual(ranges.filter { $0.lowerBound == 3000 }.count, 5)
    }

    /// Two connections are allowed: the other six are turned away for as long as those
    /// two are busy, which is far longer than five quick tries.
    func testAServerThatRefusesExtraConnectionsIsFollowedWithFewerOfThem() async throws {
        let oneEnded = Flag()
        serve(body) { [body] range, seen in
            if range.lowerBound >= 2000 { return oneEnded.isSet ? nil : Reply(status: 429) }
            guard seen == 0 else {
                oneEnded.set()
                return nil
            }
            var reply = Self.partial(body, range, hang: true)
            reply.chunks = [body.subdata(in: range.lowerBound..<range.lowerBound + 600)]
            return reply
        }
        _ = try await run()
        try assertDownloaded(body)
    }

    // MARK: Resume

    func testACancelledDownloadKeepsItsPartsAndALaterRunAsksOnlyForTheRest() async throws {
        try await interrupt()
        XCTAssertTrue(exists(part))
        serve(body)
        let events = try await run()

        XCTAssertEqual(StubURLProtocol.requests.count, 8, "no probe")
        XCTAssertEqual(ranges.sorted { $0.lowerBound < $1.lowerBound },
                       (0..<8).map { $0 * 1000 + 400...$0 * 1000 + 999 })
        XCTAssertEqual(StubURLProtocol.requests.first?.value(forHTTPHeaderField: "If-Range"), "\"v1\"")
        XCTAssertEqual(events.first, .started(expectedBytes: 8000))
        try assertDownloaded(body)
    }

    func testAResumeThatFindsAnotherFileStartsCleanAndMaySplitAgain() async throws {
        try await interrupt()
        let newer = Data(body.reversed())
        serve(newer, etag: "\"v2\"")
        _ = try await run()

        let plain = StubURLProtocol.requests.filter { $0.value(forHTTPHeaderField: "Range") == nil }
        XCTAssertEqual(plain.count, 1)
        XCTAssertEqual(StubURLProtocol.requests.filter { $0.value(forHTTPHeaderField: "If-Range") == "\"v2\"" }.count, 8)
        try assertDownloaded(newer)
    }

    func testPartsAreNotResumedWhenTheRecordNoLongerMatches() async throws {
        let breakages: [(String, () throws -> Void)] = [
            ("the source now declares a checksum", {}),
            ("the part file is short", { try Data(count: 100).write(to: self.part) }),
            ("the record is unreadable", { try Data("{".utf8).write(to: self.sidecar) }),
        ]
        for (name, breakIt) in breakages {
            StubURLProtocol.reset()
            paths = try CatalogFixtures.temporaryHome()
            try await interrupt()
            try breakIt()
            serve(body)
            _ = try await run(sha256: name.hasPrefix("the source") ? sha(body) : nil)
            XCTAssertNil(StubURLProtocol.requests.first?.value(forHTTPHeaderField: "Range"), name)
            try assertDownloaded(body)
        }
    }

    /// A build without ranges ignores the sidecar, starts the `.part` over and writes its
    /// own validator file; the sidecar is then out of date.
    func testASingleStreamLeftoverBeatsAnOlderSidecar() async throws {
        try await interrupt()
        try body.prefix(1200).write(to: part)
        try Data("\"v1\"".utf8).write(to: part.appendingPathExtension("validator"))
        serve(body)
        _ = try await run()
        XCTAssertEqual(StubURLProtocol.requests.first?.value(forHTTPHeaderField: "Range"), "bytes=1200-")
        try assertDownloaded(body)
    }

    func testAPartialRangedFileCarriesNoValidatorFile() async throws {
        try await interrupt()
        XCTAssertFalse(exists(part.appendingPathExtension("validator")),
                       "so a build without ranges starts over instead of appending to a full-size file")
    }

    // MARK: Integrity

    func testAHashMismatchDiscardsTheWholeSplitDownload() async {
        serve(body)
        let wrong = String(repeating: "0", count: 64)
        let error = await failure { try await run(sha256: wrong) }
        XCTAssertEqual(error, .hashMismatch(expected: wrong, actual: sha(body)))
        XCTAssertFalse(exists(destination))
        XCTAssertFalse(exists(part))
        XCTAssertFalse(exists(sidecar))
    }
}

private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    var isSet: Bool { lock.withLock { value } }
    func set() { lock.withLock { value = true } }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var counts: [Int: Int] = [:]

    func next(_ key: Int) -> Int {
        lock.withLock {
            defer { counts[key, default: 0] += 1 }
            return counts[key, default: 0]
        }
    }
}
