import Foundation

/// The catalog flattened for Browse: sorted by name once, with the text a search
/// looks at folded (case and diacritics removed) once. Built off the main actor
/// when the catalog changes; a query then costs one substring search per word
/// per app instead of a locale-aware sort of the whole catalog, and the matches
/// are ranked (see `Rank`) so the app whose name is the query comes first.
public final class BrowseIndex: Sendable {
    public static let empty = BrowseIndex([])

    /// Between fields, so a word cannot match across the end of one and the
    /// start of the next. U+001F is not whitespace, so no typed word holds it.
    private static let fieldSeparator: Character = "\u{1F}"

    /// Sorted by name, case-insensitively and by the user's locale.
    public let entries: [SourcedApp]
    /// Every entry by its `id`, whatever the filter shows.
    public let byID: [String: SourcedApp]

    private let keys: [String]
    /// Folded name and bundle id per entry, for ranking the matches.
    private let names: [String]
    private let bundleIDs: [String]
    private let sourceSlot: [Int32]
    private let slotOfSource: [URL: Int32]

    public init(_ catalog: [SourcedApp]) {
        // A stable sort, as the one it replaces was: equal names keep catalog order.
        let order = catalog.indices.sorted { lhs, rhs in
            switch catalog[lhs].app.name.localizedCaseInsensitiveCompare(catalog[rhs].app.name) {
            case .orderedAscending: true
            case .orderedDescending: false
            case .orderedSame: lhs < rhs
            }
        }
        var slots: [URL: Int32] = [:]
        var entries: [SourcedApp] = []
        var keys: [String] = []
        var names: [String] = []
        var bundleIDs: [String] = []
        var sourceSlot: [Int32] = []
        entries.reserveCapacity(catalog.count)
        keys.reserveCapacity(catalog.count)
        sourceSlot.reserveCapacity(catalog.count)
        for index in order {
            let entry = catalog[index]
            entries.append(entry)
            keys.append(Self.key(for: entry.app))
            names.append(Self.fold(entry.app.name))
            bundleIDs.append(Self.fold(entry.app.bundleID))
            let url = entry.sourceURL
            let slot: Int32
            if let known = slots[url] {
                slot = known
            } else {
                slot = Int32(slots.count)
                slots[url] = slot
            }
            sourceSlot.append(slot)
        }
        // First in catalog order wins, as the linear search it replaces did.
        var byID: [String: SourcedApp] = [:]
        byID.reserveCapacity(catalog.count)
        for entry in catalog where byID[entry.id] == nil { byID[entry.id] = entry }
        self.entries = entries
        self.byID = byID
        self.keys = keys
        self.names = names
        self.bundleIDs = bundleIDs
        self.sourceSlot = sourceSlot
        self.slotOfSource = slots
    }

    /// The entries the filter lets through. Every word must match the name,
    /// bundle id, developer or subtitle, ignoring case and accents. With search
    /// text they come best `Rank` first, in `entries` (name) order within a rank;
    /// a source choice alone keeps name order.
    public func results(for filter: BrowseFilter) -> [SourcedApp] {
        if filter.isUnfiltered { return entries }
        let words = filter.words.map(Self.fold)
        if words.contains(where: { $0.contains(Self.fieldSeparator) }) { return [] }
        var wantedSlot: Int32?
        if let source = filter.source {
            guard let slot = slotOfSource[source] else { return [] }
            wantedSlot = slot
        }
        // One bucket per rank, filled in name order: a stable sort in one pass.
        var buckets = Array(repeating: [SourcedApp](), count: Rank.allCases.count)
        for index in entries.indices {
            if let wantedSlot, sourceSlot[index] != wantedSlot { continue }
            let key = keys[index]
            if words.allSatisfy({ key.range(of: $0, options: .literal) != nil }) {
                let rank = words.isEmpty ? .exactName : Self.rank(words: words, name: names[index], bundleID: bundleIDs[index])
                buckets[rank.rawValue].append(entries[index])
            }
        }
        return buckets.flatMap { $0 }
    }

    /// How well an app that matches every word matches it, best first. A name
    /// that merely holds the text ("Fishing" for "ish") comes after the app
    /// named by it and after a bundle id that names it.
    enum Rank: Int, CaseIterable {
        case exactName, namePrefix, nameWordPrefix, bundleID, nameContains, otherField
    }

    /// `words` and the fields are folded already; the words count as one
    /// phrase, joined by single spaces, for the exact and prefix ranks.
    static func rank(words: [String], name: String, bundleID: String) -> Rank {
        let phrase = words.joined(separator: " ")
        let nameWords = Self.words(of: name)
        let normalizedName = nameWords.joined(separator: " ")
        if name == phrase || normalizedName == phrase { return .exactName }
        if name.hasPrefix(phrase) || normalizedName.hasPrefix(phrase) { return .namePrefix }
        if words.allSatisfy({ word in nameWords.contains { $0.hasPrefix(word) } }) { return .nameWordPrefix }
        let components = bundleID.split(separator: ".")
        if bundleID.hasPrefix(phrase) || words.allSatisfy({ word in components.contains { $0.hasPrefix(word) } }) {
            return .bundleID
        }
        if words.allSatisfy({ name.range(of: $0, options: .literal) != nil }) { return .nameContains }
        return .otherField
    }

    /// The name's words: runs of letters and digits, so "Retro-Delta" and
    /// "Retro Delta" both have a word starting "delta".
    private static func words(of text: String) -> [String] {
        text.split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    private static func key(for app: CatalogApp) -> String {
        [app.name, app.bundleID, app.developerName, app.subtitle]
            .map { fold($0 ?? "") }
            .joined(separator: String(fieldSeparator))
    }

    private static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }
}
