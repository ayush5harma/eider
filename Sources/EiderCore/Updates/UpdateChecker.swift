import Foundation

/// What update matching reads of an installed app. The Mac library's
/// `InstalledApp` carries Mac engine types (install options), so the matching
/// is written against this instead, and the iOS app conforms its own record.
public protocol InstalledRecord: Sendable {
    var bundleID: String { get }
    var name: String { get }
    var version: String { get }
    var build: String { get }
    /// The source recorded by an install that predates `origin`.
    var sourceURL: URL? { get }
    var origin: InstallOrigin? { get }
}

/// A newer version of an installed app that a source offers. EiderKit names
/// the Mac instance `AvailableUpdate`.
public struct UpdateOffer<Installed: InstalledRecord>: Sendable, Identifiable {
    public var id: String { installed.bundleID }

    public let installed: Installed
    /// The source the new version comes from.
    public let sourceURL: URL
    /// That source's name, for the Updates list and `eider list`.
    public let sourceName: String
    /// The entry offering it, as the source lists it: `app.bundleID` is the
    /// listed id, which may differ from `installed.bundleID` (see InstallOrigin).
    public let app: CatalogApp
    public let version: CatalogVersion

    public init(installed: Installed, sourceURL: URL, sourceName: String = "", app: CatalogApp, version: CatalogVersion) {
        self.installed = installed
        self.sourceURL = sourceURL
        self.sourceName = sourceName
        self.app = app
        self.version = version
    }

    /// Where an update installed from here comes from.
    public var origin: InstallOrigin { InstallOrigin(sourceURL: sourceURL, entryID: app.bundleID, entryName: app.name) }
}

extension UpdateOffer: Equatable where Installed: Equatable {}
extension UpdateOffer: Codable where Installed: Codable {}

/// Compares what is installed with what the sources offer. Pure: the caller
/// passes both lists, so the CLI, the app and the tests all use one rule.
public enum UpdateChecker {
    /// One entry per installed app that has a newer version in the catalog, in
    /// the order of `installed`.
    ///
    /// The candidates for an app are, in order of preference:
    /// 1. the entry it was installed from (`origin`), when that source is still
    ///    added and still lists the entry: the only way to match an entry whose
    ///    listed id differs from the IPA's real one. The entry is the one with
    ///    the recorded id AND name: a tweak source lists many different apps
    ///    under one id (`CatalogMerge`), and YTKACE must not be offered
    ///    YouTubeOLED's version. Entries whose name differs only in its release
    ///    number are later or earlier releases of that entry (`ReleaseName`) and
    ///    count too. An origin from before names were recorded
    ///    (0.1.4 to 0.1.6) takes the id's only entry, or else the one named
    ///    like the installed app;
    /// 2. for an entry written before origins existed, the entries with its
    ///    bundle id in the source it recorded (`sourceURL`), chosen the same way;
    /// 3. otherwise the entries with its bundle id in any source, but only in a
    ///    source that lists one name under that id: where several apps share it,
    ///    nothing says which of them this is, and a different app is not an update.
    ///    One EXACT name, releases not counted as one: this is a guess from the id
    ///    alone, and reading names loosely would make it in more sources.
    /// Another source's higher number is the owner's call to take, not an
    /// update, so a known origin is never widened. The offer is the candidate
    /// version that ranks highest (`CatalogVersion.ranksAbove`), and only when it
    /// ranks above the installed version: a hash or a label never does. Among
    /// candidates of one app version the highest release in the name wins, and at
    /// the installed app version a higher release than the recorded name's is an
    /// update by itself. A lower app version is never offered, whatever its name says.
    public static func updates<Installed: InstalledRecord>(installed: [Installed], catalog: [SourcedApp]) -> [UpdateOffer<Installed>] {
        // One pass over the catalog, not one per installed app: a 17k-app source
        // times a full library was the cost. Grouping keeps catalog order per id.
        let index = Index(catalog)
        return installed.compactMap { update(for: $0, candidates: index.candidates(for: $0)) }
    }

    public static func update<Installed: InstalledRecord>(for app: Installed, in catalog: [SourcedApp]) -> UpdateOffer<Installed>? {
        update(for: app, candidates: Index(catalog).candidates(for: app))
    }

    /// Whether any source lists the app at all, by origin or by bundle id.
    public static func isListed(_ app: some InstalledRecord, in catalog: [SourcedApp]) -> Bool {
        !Index(catalog).candidates(for: app).isEmpty
    }

    private struct Index {
        struct Key: Hashable {
            let sourceURL: URL
            let entryID: String
        }

        let byID: [String: [SourcedApp]]
        /// Every entry a source lists under one id: several when they are different apps.
        let byEntry: [Key: [SourcedApp]]

        init(_ catalog: [SourcedApp]) {
            byID = Dictionary(grouping: catalog, by: \.app.bundleID)
            byEntry = Dictionary(grouping: catalog) { Key(sourceURL: $0.sourceURL, entryID: $0.app.bundleID) }
        }

        func candidates(for app: some InstalledRecord) -> [SourcedApp] {
            if let origin = app.origin {
                let listed = byEntry[Key(sourceURL: origin.sourceURL, entryID: origin.entryID)] ?? []
                let exact = origin.entryName.map { releases(among: listed, of: $0, appVersion: app.version) }
                    ?? pick(listed, installedName: app.name)
                if !exact.isEmpty { return exact }
            } else if let recorded = app.sourceURL {
                let exact = pick(byEntry[Key(sourceURL: recorded, entryID: app.bundleID)] ?? [], installedName: app.name)
                if !exact.isEmpty { return exact }
            }
            return (byID[app.bundleID] ?? []).filter(listsOneName)
        }

        /// The entries among `listed` (all under one id in one source) that are the entry
        /// named `name` or another release of it.
        private func releases(among listed: [SourcedApp], of name: String, appVersion: String) -> [SourcedApp] {
            let key = CatalogApp.nameKey(name)
            let family = ReleaseName(name, appVersion: appVersion).family
            return listed.filter { $0.app.nameKey == key || releaseName(of: $0.app).family == family }
        }

        /// With no name recorded, the only entry among `listed`, or the one the installed
        /// app is named like.
        private func pick(_ listed: [SourcedApp], installedName: String) -> [SourcedApp] {
            if listed.count == 1 { return listed }
            let key = CatalogApp.nameKey(installedName)
            return listed.filter { $0.app.nameKey == key }
        }

        /// Whether the entry's source lists a single name under its id.
        private func listsOneName(_ entry: SourcedApp) -> Bool {
            let key = entry.app.nameKey
            return (byEntry[Key(sourceURL: entry.sourceURL, entryID: entry.app.bundleID)] ?? []).allSatisfy { $0.app.nameKey == key }
        }
    }

    /// A candidate's newest version, and how the release in its name stands against
    /// the recorded name's; nil when the two cannot be compared.
    private struct Candidate {
        let sourced: SourcedApp
        let version: CatalogVersion
        let name: ReleaseName
        let nameOrder: ComparisonResult?

        /// Highest app version, then (among names comparable with the recorded one,
        /// which go first) highest release in the name, then the date.
        func ranksAbove(_ other: Candidate) -> Bool {
            let order = version.numberOrder(to: other.version)
            if order != .orderedSame { return order == .orderedDescending }
            if (nameOrder == nil) != (other.nameOrder == nil) { return nameOrder != nil }
            if nameOrder != nil, let names = name.compare(to: other.name), names != .orderedSame { return names == .orderedDescending }
            return version.ranksAbove(other.version)
        }
    }

    private static func update<Installed: InstalledRecord>(for app: Installed, candidates: [SourcedApp]) -> UpdateOffer<Installed>? {
        let recorded = app.origin?.entryName.map { ReleaseName($0, appVersion: app.version) }
        let all = candidates.compactMap { sourced -> Candidate? in
            guard let newest = newestVersion(of: sourced.app) else { return nil }
            let name = releaseName(of: sourced.app)
            // Another source's names say nothing about the recorded one.
            let order = sourced.sourceURL == app.origin?.sourceURL ? recorded.flatMap { name.compare(to: $0) } : nil
            return Candidate(sourced: sourced, version: newest, name: name, nameOrder: order)
        }
        guard let best = highest(all) else { return nil }
        if AppVersion.isNewer(version: best.version.version, build: best.version.build, than: app.version, build: app.build) {
            return offer(best, for: app)
        }
        return highest(all.filter { $0.nameOrder == .orderedDescending && isSameVersion($0.version, as: app) }).map { offer($0, for: app) }
    }

    /// The first of the highest-ranking candidates.
    private static func highest(_ candidates: [Candidate]) -> Candidate? {
        candidates.reduce(nil) { best, candidate in
            guard let best else { return candidate }
            return candidate.ranksAbove(best) ? candidate : best
        }
    }

    /// Two labels compare as equal ("nightly", "beta") without being one version, so
    /// only numbers, or the same label, count.
    private static func isSameVersion(_ version: CatalogVersion, as app: some InstalledRecord) -> Bool {
        guard AppVersion.isDottedNumeric(version.version) || version.version == app.version else { return false }
        return version.numberOrder(to: CatalogVersion(version: app.version, build: app.build, downloadURL: version.downloadURL)) == .orderedSame
    }

    private static func offer<Installed: InstalledRecord>(_ candidate: Candidate, for app: Installed) -> UpdateOffer<Installed> {
        UpdateOffer(
            installed: app, sourceURL: candidate.sourced.sourceURL, sourceName: candidate.sourced.source.name,
            app: candidate.sourced.app, version: candidate.version)
    }

    private static func releaseName(of app: CatalogApp) -> ReleaseName {
        ReleaseName(app.name, appVersion: newestVersion(of: app)?.version)
    }

    /// Does not trust the order a source lists versions in.
    public static func newestVersion(of app: CatalogApp) -> CatalogVersion? {
        app.versions.reduce(nil) { best, candidate in
            guard let best else { return candidate }
            return candidate.ranksAbove(best) ? candidate : best
        }
    }
}
