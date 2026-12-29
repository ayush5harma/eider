import Foundation

/// An entry's name read as "which app" and "which release of it". A tweak source
/// lists each release of a tweak as an entry of its own with the tweak's version in
/// the name ("Facebook (Plus 1.1.5)", "Facebook (Plus 1.1.6)", both of app version
/// 591.0.0), so the exact name (`CatalogApp.nameKey`) never leads to the next one.
///
/// Only a dotted number is a release. What else a name says tells different builds
/// apart and stays in `family`: a bare number ("iOS 15", "iOS 16"), a word
/// ("NFB+TWI", "no plugins", the "-BETA" after 2.1.0), and two kinds of dotted number:
/// - a platform's ("iOS SDK 16.5");
/// - the app's own version beside the tweak's ("(6.0.1) - v19.20.2", "(5.2.2)
///   Downgraded to 20.21.6"): fastsign.dev lists one tweak release on several app
///   versions that way, and someone on an old iOS picked theirs for a reason.
struct ReleaseName {
    /// `CatalogApp.nameKey` without the release numbers and the empty brackets they leave.
    let family: String
    /// The release numbers, in the name's order.
    let numbers: [String]

    /// `appVersion` is the version of the app the name was listed for.
    init(_ name: String, appVersion: String?) {
        let found = Self.dottedNumbers(in: name)
        let releases = found.count < 2 ? found : found.filter { number in
            appVersion.map { AppVersion.compare(number.text, $0) != .orderedSame } ?? true
        }
        var rest = name
        for number in releases.reversed() { rest.removeSubrange(number.range) }
        let key = Self.tidied(rest)
        // A name that is nothing but a number has only that to go by.
        family = key.isEmpty ? CatalogApp.nameKey(name) : key
        numbers = key.isEmpty ? [] : releases.map(\.text)
    }

    /// How this release's numbers stand against another's of the same family, the first
    /// that differs deciding; nil when the names cannot be compared (another family, or
    /// another count of numbers).
    func compare(to other: ReleaseName) -> ComparisonResult? {
        guard family == other.family, numbers.count == other.numbers.count else { return nil }
        return zip(numbers, other.numbers).lazy.map { AppVersion.compare($0, $1) }.first { $0 != .orderedSame } ?? .orderedSame
    }

    // MARK: Reading

    /// Dotted numbers that stand on their own ("1.1.5", "v2.0", not "ios16.6"), except a platform's.
    private static func dottedNumbers(in name: String) -> [(range: Range<String.Index>, text: String)] {
        var found: [(range: Range<String.Index>, text: String)] = []
        var index = name.startIndex
        var previous: Character?
        while index < name.endIndex {
            let start = index
            var digits = start
            if name[start] == "v" || name[start] == "V" { digits = name.index(after: start) }
            let end = endOfNumber(in: name, from: digits)
            guard end > digits else {
                previous = name[start]
                index = name.index(after: start)
                continue
            }
            let text = String(name[digits..<end])
            let standsAlone = previous.map { !$0.isLetter && !$0.isNumber } ?? true
            if standsAlone, text.contains("."), !namesPlatform(name[..<start]) { found.append((start..<end, text)) }
            previous = name[name.index(before: end)]
            index = end
        }
        return found
    }

    /// Past the digits, and the dots between digits, that start at `start`.
    private static func endOfNumber(in name: String, from start: String.Index) -> String.Index {
        func isDigit(_ index: String.Index) -> Bool { index < name.endIndex && name[index].isASCII && name[index].isNumber }
        var end = start
        while isDigit(end) || (end > start && end < name.endIndex && name[end] == "." && isDigit(name.index(after: end))) {
            end = name.index(after: end)
        }
        return end
    }

    private static func namesPlatform(_ before: Substring) -> Bool {
        let words = before.split { $0.isWhitespace || $0 == "-" || $0 == "(" }
        return words.last.map { ["ios", "ipados", "sdk"].contains($0.lowercased()) } ?? false
    }

    private static func tidied(_ text: String) -> String {
        var key = CatalogApp.nameKey(text)
        while true {
            var next = key
            for (open, close) in [("(", ")"), ("[", "]"), ("{", "}")] {
                next = next.replacingOccurrences(of: open + " ", with: open)
                    .replacingOccurrences(of: " " + close, with: close)
                    .replacingOccurrences(of: open + close, with: "")
            }
            next = CatalogApp.nameKey(next)
            if next == key { return key }
            key = next
        }
    }
}

extension UpdateOffer {
    /// The names of the installed entry and the offered one, when the offer is the same
    /// app version and only the name's release is newer.
    private var releases: (from: ReleaseName, to: ReleaseName)? {
        guard let origin = installed.origin, origin.sourceURL == sourceURL, let entryName = origin.entryName,
              AppVersion.compare(version.version, installed.version) == .orderedSame
        else { return nil }
        let from = ReleaseName(entryName, appVersion: installed.version)
        let to = ReleaseName(app.name, appVersion: version.version)
        return to.compare(to: from) == .orderedDescending ? (from, to) : nil
    }

    /// Whether the app's version stays the same and only the release in the entry's name is newer.
    public var isSameAppVersion: Bool { releases != nil }

    /// "Current -> new" as shown: the app's versions, or, when those are equal, the
    /// numbers that changed in the entries' names (never "591.0.0 -> 591.0.0").
    public var fromText: String { releases.map { Self.changed($0.from, from: $0.to) } ?? installed.version }
    public var toText: String { releases.map { Self.changed($0.to, from: $0.from) } ?? version.version }

    private static func changed(_ name: ReleaseName, from other: ReleaseName) -> String {
        zip(name.numbers, other.numbers).filter { AppVersion.compare($0, $1) != .orderedSame }.map(\.0).joined(separator: ", ")
    }
}
