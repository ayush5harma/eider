import Foundation

/// PlayCover source lists: `[{bundleID, name, version, itunesLookup, link, checksum?}]`,
/// bare or wrapped as `{name, data: [...], id?}`. `itunesLookup` is never fetched.
enum PlayCoverParser {
    static func parse(
        list: [Any], wrapper: JSONDict, context: inout ParseContext, now: Date
    ) throws -> CatalogSource {
        var apps: [CatalogApp] = []
        for (index, element) in list.enumerated() {
            guard let item = element as? JSONDict else {
                context.report(
                    summary: "entries were not objects and were skipped",
                    entry: EntryRef(label: { "entry #\(index + 1)" }, example: "entry #\(index + 1)")
                ) { "not an object, skipped" }
                continue
            }
            if let app = parseApp(item, index: index + 1, context: &context) {
                apps.append(app)
            }
        }
        guard !apps.isEmpty else { throw CatalogFailure.noUsableApps(warnings: context.warnings) }

        return CatalogSource(
            url: context.sourceURL,
            format: .playCover,
            name: wrapper.displayName("name") ?? context.fallbackName,
            identifier: wrapper.displayName("id"),
            apps: apps,
            warnings: context.warnings,
            fetchedAt: now,
            notes: context.notes
        )
    }

    private static func parseApp(_ item: JSONDict, index: Int, context: inout ParseContext) -> CatalogApp? {
        // The id is the source's label for the app, kept as given (see CatalogIdentifier).
        let bundleID = CatalogIdentifier.cleaned(item.string("bundleID", "bundleId"))
        let givenName = item.displayName("name")
        let entry = EntryRef(
            label: { "entry #\(index) (\(bundleID.map(CatalogIdentifier.quoted) ?? givenName ?? "unnamed"))" },
            example: bundleID.map(CatalogIdentifier.quoted) ?? "entry #\(index)")
        guard let bundleID else {
            context.report(summary: "entries had no bundle id and were skipped", entry: entry) { "no bundle id, skipped" }
            return nil
        }
        guard !CatalogIdentifier.isTooLong(bundleID) else {
            context.report(
                summary: "entries had a bundle id longer than \(CatalogIdentifier.maxBytes) bytes and were skipped",
                entry: entry
            ) { "bundle id longer than \(CatalogIdentifier.maxBytes) bytes, skipped" }
            return nil
        }
        guard let version = item.displayName("version") else {
            context.report(summary: "entries had no version and were skipped", entry: entry) { "no version, skipped" }
            return nil
        }
        guard let link = context.downloadURL(item.string("link"), entry: entry) else {
            if item.string("link") == nil {
                context.report(summary: "entries had no download link and were skipped", entry: entry) {
                    "no download link, skipped"
                }
            }
            return nil
        }
        let sha256 = checksum(item.string("checksum"), entry: entry, context: &context)
        let release = CatalogVersion(version: version, downloadURL: link, sha256: sha256)
        let name = givenName ?? AltStoreParser.namedByEider(
            bundleID: bundleID, latest: release, entry: entry, context: &context)
        return CatalogApp(bundleID: bundleID, name: name, versions: [release], nameIsGenerated: givenName == nil)
    }

    /// A checksum is only trusted as a SHA-256 when it is 64 hex characters:
    /// PlayCover lists in the wild carry other digests in the same field.
    private static func checksum(_ raw: String?, entry: EntryRef, context: inout ParseContext) -> String? {
        guard let raw else { return nil }
        if let hash = LenientJSON.sha256(raw) { return hash }
        context.report(summary: "entries had a checksum that is not a SHA-256, ignored", entry: entry) {
            "checksum is not a SHA-256, ignored"
        }
        return nil
    }
}
