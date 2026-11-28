import Foundation

/// AltStore-format sources, written from the published format description.
enum AltStoreParser {
    static func parse(root: JSONDict, context: inout ParseContext, now: Date) throws -> CatalogSource {
        var apps: [CatalogApp] = []
        for (index, element) in (root.array("apps") ?? []).enumerated() {
            guard let item = element as? JSONDict else {
                context.report(
                    summary: "entries were not objects and were skipped",
                    entry: EntryRef(label: { "app #\(index + 1)" }, example: "app #\(index + 1)")
                ) { "not an object, skipped" }
                continue
            }
            if let app = parseApp(item, index: index + 1, context: &context) {
                apps.append(app)
            }
        }
        guard !apps.isEmpty else { throw CatalogFailure.noUsableApps(warnings: context.warnings) }

        let news = parseNews(root.array("news") ?? [], context: &context)
        return CatalogSource(
            url: context.sourceURL,
            format: .altStore,
            name: root.displayName("name") ?? context.fallbackName,
            identifier: root.displayName("identifier"),
            subtitle: root.displayName("subtitle"),
            description: root.prose("description"),
            iconURL: context.url(root.string("iconURL")),
            headerURL: context.url(root.string("headerURL")),
            website: context.url(root.string("website")),
            tintColor: root.string("tintColor"),
            apps: apps,
            news: news,
            warnings: context.warnings,
            fetchedAt: now,
            notes: context.notes
        )
    }

    // MARK: Apps

    private static func parseApp(_ item: JSONDict, index: Int, context: inout ParseContext) -> CatalogApp? {
        // The id is the source's label for the app, kept as given (see CatalogIdentifier).
        let bundleID = CatalogIdentifier.cleaned(item.string("bundleIdentifier"))
        let givenName = item.displayName("name")
        let entry = EntryRef(
            label: { "app #\(index) (\(bundleID.map(CatalogIdentifier.quoted) ?? givenName ?? "unnamed"))" },
            example: bundleID.map(CatalogIdentifier.quoted) ?? "app #\(index)")
        guard let bundleID else {
            context.report(summary: "entries had no bundle identifier and were skipped", entry: entry) {
                "no bundle identifier, skipped"
            }
            return nil
        }
        guard !CatalogIdentifier.isTooLong(bundleID) else {
            context.report(
                summary: "entries had a bundle identifier longer than \(CatalogIdentifier.maxBytes) bytes and were skipped",
                entry: entry
            ) { "bundle identifier longer than \(CatalogIdentifier.maxBytes) bytes, skipped" }
            return nil
        }
        let versions = parseVersions(of: item, entry: entry, context: &context)
        guard let latest = versions.first else {
            context.report(summary: "entries had no downloadable version and were skipped", entry: entry) {
                "no downloadable version, skipped"
            }
            return nil
        }
        let name = givenName ?? namedByEider(bundleID: bundleID, latest: latest, entry: entry, context: &context)
        return CatalogApp(
            bundleID: bundleID,
            name: name,
            developerName: item.displayName("developerName"),
            subtitle: item.displayName("subtitle"),
            description: item.prose("localizedDescription"),
            iconURL: context.url(item.string("iconURL")),
            tintColor: item.string("tintColor"),
            category: item.displayName("category"),
            screenshots: screenshots(of: item, context: context),
            versions: versions,
            nameIsGenerated: givenName == nil
        )
    }

    /// An entry with no name is listed under one Eider makes up (`FallbackName`) and
    /// the source gets a note, not a warning: nothing is wrong with the entry itself.
    /// An entry with no bundle id or no download never gets here; it is skipped.
    static func namedByEider(
        bundleID: String, latest: CatalogVersion, entry: EntryRef, context: inout ParseContext
    ) -> String {
        let name = FallbackName.make(
            bundleID: bundleID, downloadURL: latest.downloadURL, version: latest.version, build: latest.build)
        context.report(.info, summary: "entries had no name; Eider named them from their file or bundle id", entry: entry) {
            "no name, listed as \"\(name)\""
        }
        return name
    }

    private static func parseVersions(of app: JSONDict, entry: EntryRef, context: inout ParseContext) -> [CatalogVersion] {
        var versions: [CatalogVersion] = []
        for (index, element) in (app.array("versions") ?? []).enumerated() {
            guard let item = element as? JSONDict else { continue }
            if let version = parseVersion(item, flat: false, entry: entry.version(index + 1), context: &context) {
                versions.append(version)
            }
        }
        // The flat form predates `versions`; some sources still ship it alone.
        if versions.isEmpty, let version = parseVersion(app, flat: true, entry: entry, context: &context) {
            versions.append(version)
        }
        return newestFirst(versions)
    }

    private static func parseVersion(
        _ item: JSONDict, flat: Bool, entry: EntryRef, context: inout ParseContext
    ) -> CatalogVersion? {
        guard let download = context.downloadURL(item.string("downloadURL"), entry: entry) else { return nil }
        guard let number = item.displayName("version", "marketingVersion") else {
            context.report(summary: "entries had a version with no version number and were skipped", entry: entry) {
                "no version number, skipped"
            }
            return nil
        }
        var sha256: String?
        if let raw = item.string("sha256") {
            sha256 = LenientJSON.sha256(raw)
            if sha256 == nil {
                context.report(summary: "entries had a sha256 that is not 64 hex characters, ignored", entry: entry) {
                    "sha256 is not 64 hex characters, ignored"
                }
            }
        }
        return CatalogVersion(
            version: number,
            build: item.displayName("buildVersion"),
            date: context.dates.parse(flat ? item["versionDate"] : item["date"]),
            notes: flat ? item.prose("versionDescription") : item.prose("localizedDescription"),
            downloadURL: download,
            size: item.int64("size").flatMap { $0 > 0 ? $0 : nil },
            minOSVersion: item.displayName("minOSVersion"),
            maxOSVersion: item.displayName("maxOSVersion"),
            sha256: sha256
        )
    }

    /// Sources list newest first, so source order is kept unless every version
    /// carries a date, in which case the dates decide (ties keep source order).
    private static func newestFirst(_ versions: [CatalogVersion]) -> [CatalogVersion] {
        guard versions.count > 1, versions.allSatisfy({ $0.date != nil }) else { return versions }
        return versions.enumerated()
            .sorted { lhs, rhs in
                let (left, right) = (lhs.element.date ?? .distantPast, rhs.element.date ?? .distantPast)
                return left == right ? lhs.offset < rhs.offset : left > right
            }
            .map(\.element)
    }

    // MARK: Screenshots

    /// `screenshots` is an array of strings, an array of `{imageURL, ...}`, or
    /// an object keyed by device holding either; `screenshotURLs` is the older
    /// array of strings. All are flattened, in that order, without repeats.
    private static func screenshots(of app: JSONDict, context: ParseContext) -> [URL] {
        let raw = screenshotStrings(app["screenshots"]) + screenshotStrings(app["screenshotURLs"])
        var seen = Set<URL>()
        return raw.compactMap { context.url($0) }.filter { seen.insert($0).inserted }
    }

    private static func screenshotStrings(_ value: Any?) -> [String] {
        switch value {
        case let list as [Any]:
            return list.flatMap { element -> [String] in
                if let text = element as? String { return [text] }
                guard let object = element as? JSONDict else { return [] }
                return [object.string("imageURL", "url", "image")].compactMap { $0 }
            }
        case let byDevice as JSONDict:
            let order = ["iphone": 0, "ipad": 1]
            let keys = byDevice.keys.sorted { (order[$0] ?? 2, $0) < (order[$1] ?? 2, $1) }
            return keys.flatMap { screenshotStrings(byDevice[$0]) }
        default:
            return []
        }
    }

    // MARK: News

    private static func parseNews(_ list: [Any], context: inout ParseContext) -> [CatalogNews] {
        var news: [CatalogNews] = []
        for (index, element) in list.enumerated() {
            guard let item = element as? JSONDict,
                  let identifier = item.displayName("identifier"), let title = item.displayName("title")
            else {
                context.report(
                    summary: "news items lacked an identifier or a title and were skipped",
                    entry: EntryRef(label: { "news #\(index + 1)" }, example: "news #\(index + 1)")
                ) { "needs an identifier and a title, skipped" }
                continue
            }
            news.append(CatalogNews(
                identifier: identifier,
                title: title,
                caption: item.prose("caption"),
                date: context.dates.parse(item["date"]),
                url: context.url(item.string("url")),
                imageURL: context.url(item.string("imageURL")),
                appID: item.string("appID"),
                tintColor: item.string("tintColor")
            ))
        }
        return news
    }
}
