import Foundation

/// The entry a line is about: how to name it in full, and the short form used
/// when many lines of one kind are collapsed into one.
struct EntryRef {
    let label: () -> String
    let example: String

    func version(_ number: Int) -> EntryRef {
        EntryRef(label: { "\(label()) version #\(number)" }, example: example)
    }
}

/// State shared by the format parsers: where the document came from, how to
/// resolve and vet its URLs, and the warnings collected on the way.
///
/// Lines of one kind are collapsed. Measured 2026-11-28: https://repository.apptesters.org
/// has 179 entries with an empty name, which was 179 near-identical lines in the
/// Sources list. A kind seen more than `maxListed` times becomes one line with
/// the count and a few examples; fewer are listed as they happened, since the
/// entry number is then worth having.
struct ParseContext {
    enum Level { case warning, info }

    /// Occurrences of one kind that are still listed one by one.
    static let maxListed = 3

    private struct Bucket {
        let level: Level
        let summary: String
        var lines: [String] = []
        var examples: [String] = []
        var count = 0
    }

    let sourceURL: URL
    let dates = LenientDates()
    private var buckets: [Bucket] = []
    private var bucketIndex: [String: Int] = [:]

    init(sourceURL: URL) {
        self.sourceURL = sourceURL
    }

    /// Problems: entries skipped or values ignored.
    var warnings: [String] { lines(for: .warning) }

    /// Things Eider did that are not problems (an entry it had to name).
    var notes: [String] { lines(for: .info) }

    private func lines(for level: Level) -> [String] {
        buckets.filter { $0.level == level }.flatMap { bucket -> [String] in
            guard bucket.count > Self.maxListed else { return bucket.lines }
            return ["\(bucket.count) \(bucket.summary), e.g. \(bucket.examples.joined(separator: ", "))"]
        }
    }

    /// `summary` completes "<n> ..." for the collapsed line and is what makes two
    /// lines the same kind; `detail` completes "<label>: ..." for a listed one.
    /// Listed lines are built only as far as they are used: 17k entries in one
    /// source made eager strings a measurable share of the parse.
    mutating func report(
        _ level: Level = .warning, summary: String, entry: EntryRef, detail: () -> String
    ) {
        let key = "\(level)|\(summary)"
        let slot: Int
        if let known = bucketIndex[key] {
            slot = known
        } else {
            slot = buckets.count
            bucketIndex[key] = slot
            buckets.append(Bucket(level: level, summary: summary))
        }
        buckets[slot].count += 1
        if buckets[slot].lines.count < Self.maxListed {
            buckets[slot].lines.append("\(entry.label()): \(detail())")
        }
        if buckets[slot].examples.count < Self.maxListed, !buckets[slot].examples.contains(entry.example) {
            buckets[slot].examples.append(entry.example)
        }
    }

    /// A local source may point at local files; a remote one never may.
    var allowFile: Bool { sourceURL.isFileURL }

    /// Only a source the user added by a loopback address may point at loopback.
    var allowLoopback: Bool { URLPolicy.isLoopbackURL(sourceURL) }

    /// Cosmetic URLs (icons, screenshots, links) are dropped without a warning.
    func url(_ raw: String?) -> URL? {
        guard let raw else { return nil }
        return URLPolicy.resolve(raw, against: sourceURL, allowFile: allowFile, allowLoopback: allowLoopback)
    }

    /// A download URL that is present but refused deserves a line, because it
    /// is the reason an app disappears.
    mutating func downloadURL(_ raw: String?, entry: EntryRef) -> URL? {
        guard let raw else { return nil }
        if let url = url(raw) { return url }
        report(summary: "entries had a download address that is not allowed or not valid", entry: entry) {
            "download address not allowed or not valid (\(raw))"
        }
        return nil
    }

    /// Falls back to the host so a source with no name still has a label.
    var fallbackName: String {
        if let host = sourceURL.host, !host.isEmpty { return host }
        let last = sourceURL.deletingPathExtension().lastPathComponent
        return last.isEmpty ? sourceURL.absoluteString : last
    }
}
