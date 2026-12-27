import XCTest
@testable import EiderCore

/// Opt-in: `EIDER_LIVE_DOWNLOAD=1 swift test --filter DownloadsLive`.
/// Fetches one public release file from GitHub on a single stream and then in
/// ranges, and prints both speeds. The single stream is given 90 seconds.
final class DownloadsLiveTests: XCTestCase {
    private let url = URL(string: "https://github.com/ayush5harma/hub/releases/download/v3.3/Hub-3.3.ipa")!
    private let sha256 = "b066123eb83dfad81b03c440ffcd630e990ce1db651286c77c5d4b17cb6343bb"

    func testOneStreamAgainstRanges() async throws {
        try XCTSkipIf(ProcessInfo.processInfo.environment["EIDER_LIVE_DOWNLOAD"] != "1", "set EIDER_LIVE_DOWNLOAD=1 to run")
        var single = RangeTuning()
        single.smallestFile = .max
        try await measure("one stream", single, limit: 90)
        try await measure("ranges", RangeTuning(), limit: 900)
    }

    private func measure(_ name: String, _ tuning: RangeTuning, limit: UInt64) async throws {
        let paths = try CatalogFixtures.temporaryHome()
        defer { try? FileManager.default.removeItem(at: paths.downloads.deletingLastPathComponent()) }
        let release = CatalogVersion(version: "3.3", downloadURL: url, sha256: sha256)
        let app = CatalogApp(bundleID: "com.example.live", name: "Live", versions: [release])
        let manager = DownloadManager(paths: paths, configuration: .ephemeral, maxBytes: 1 << 30, ranged: tuning)

        let start = Date()
        let transfer = Task { () -> (received: Int64, hash: String?) in
            var received: Int64 = 0
            var hash: String?
            for try await event in manager.download(release, of: app) {
                if case .progress(let bytes, _) = event { received = bytes }
                if case .finished(_, let found) = event { hash = found }
            }
            return (received, hash)
        }
        let timer = Task {
            try await Task.sleep(nanoseconds: limit * 1_000_000_000)
            transfer.cancel()
        }
        defer { timer.cancel() }
        let result = try await transfer.value
        let seconds = Date().timeIntervalSince(start)
        print(String(format: "LIVE %@: %lld bytes in %.1f s = %.0f KB/s, ", name, result.received, seconds,
                     Double(result.received) / seconds / 1000)
            + (result.hash == sha256 ? "sha256 matched" : "not finished"))
        if let hash = result.hash { XCTAssertEqual(hash, sha256) }
    }
}
