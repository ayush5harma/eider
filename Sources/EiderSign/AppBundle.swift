import Foundation

/// The .app being signed: its Info.plist and those of the apps and
/// extensions inside it, and the changes `SigningOptions` makes to its files.
struct AppBundle {
    struct Nested {
        /// From the .app, such as "PlugIns/Widget.appex".
        let relativePath: String
        let identifier: String
        let executable: String?

        var isExtension: Bool { relativePath.hasSuffix(".appex") }
    }

    let url: URL
    let bundleIdentifier: String
    let executable: String
    /// Nested .app and .appex bundles (extensions, watch apps), any depth.
    let nested: [Nested]

    static let extensionFolders = ["PlugIns", "Extensions"]
    static let watchFolders = ["Watch", "WatchKit", "com.apple.WatchPlaceholder"]

    init(url: URL) throws {
        let url = url.standardizedFileURL.resolvingSymlinksInPath()
        guard let info = Self.info(at: url),
              let identifier = info["CFBundleIdentifier"] as? String, !identifier.isEmpty,
              let executable = info["CFBundleExecutable"] as? String, !executable.isEmpty
        else {
            throw SigningError.notAnApp(path: url.lastPathComponent)
        }
        self.url = url
        bundleIdentifier = identifier
        self.executable = executable
        var nested: [Nested] = []
        let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.isDirectoryKey])
        while let item = enumerator?.nextObject() as? URL {
            guard ["app", "appex"].contains(item.pathExtension),
                  let itemInfo = Self.info(at: item),
                  let nestedIdentifier = itemInfo["CFBundleIdentifier"] as? String
            else { continue }
            nested.append(Nested(
                relativePath: Self.relativePath(of: item, in: url),
                identifier: nestedIdentifier,
                executable: itemInfo["CFBundleExecutable"] as? String))
        }
        self.nested = nested
    }

    var executableURL: URL { url.appendingPathComponent(executable) }

    /// Relative paths the options delete: extension and watch folders and the
    /// person's own list, already validated.
    static func removedPaths(_ options: SigningOptions, files: [String]) -> [String] {
        var paths = files
        if options.removeExtensions { paths += extensionFolders }
        if options.removeWatchApp { paths += watchFolders }
        return paths
    }

    /// The nested bundles left once `removed` are gone.
    func surviving(removing removed: [String]) -> [Nested] {
        nested.filter { bundle in
            !removed.contains { bundle.relativePath == $0 || bundle.relativePath.hasPrefix($0 + "/") }
        }
    }

    /// The identifiers the signed bundles will have: the profile must cover each.
    func finalBundleIdentifiers(options: SigningOptions, removing removed: [String]) -> [String] {
        let main = InfoPlistEdits.nonEmpty(options.bundleIdentifier) ?? bundleIdentifier
        return [main] + surviving(removing: removed).map {
            InfoPlistEdits.renamed($0.identifier, mainIdentifier: bundleIdentifier, options: options)
        }
    }

    // MARK: Changes

    /// Gives the owner write permission on `root` and everything in it; symlinks are left
    /// alone. An IPA may carry files read-only and unpacking keeps their mode: Eider's own ships
    /// OpenSSL.framework/OpenSSL as 0555, and zsign, which maps executables read-write, failed on
    /// it with "Can't parse BundleExecute file!" (measured 2026-12-29).
    static func makeWritable(_ root: URL) throws {
        let manager = FileManager.default
        func add(_ item: URL) throws {
            let attributes = try manager.attributesOfItem(atPath: item.path)
            guard attributes[.type] as? FileAttributeType != .typeSymbolicLink,
                  let mode = (attributes[.posixPermissions] as? NSNumber)?.intValue, mode & 0o200 == 0 else { return }
            try manager.setAttributes([.posixPermissions: mode | 0o200], ofItemAtPath: item.path)
        }
        try add(root)
        guard let contents = manager.enumerator(at: root, includingPropertiesForKeys: nil) else { return }
        for case let item as URL in contents { try add(item) }
    }

    /// Deletes the removed paths and applies every Info.plist change. Paths
    /// that are not there are reported, not fatal.
    func applyEdits(_ options: SigningOptions, removing removed: [String], report: inout SigningReport) throws {
        let fileManager = FileManager.default
        for path in removed {
            let target = url.appendingPathComponent(path)
            if fileManager.fileExists(atPath: target.path) {
                try fileManager.removeItem(at: target)
            } else if !(Self.extensionFolders + Self.watchFolders).contains(path) {
                report.warnings.append("\(path) is not in the app, so there was nothing to remove.")
            }
        }
        try editInfo(at: url) { InfoPlistEdits.applyToMain(&$0, options: options) }
        for bundle in surviving(removing: removed) {
            try editInfo(at: url.appendingPathComponent(bundle.relativePath)) {
                InfoPlistEdits.applyToNested(&$0, mainIdentifier: bundleIdentifier, options: options)
            }
        }
        if options.removeLocalizedDisplayNames {
            removeLocalizedDisplayNames(report: &report)
        }
    }

    /// <language>.lproj/InfoPlist.strings of the main app. Compiled strings
    /// files are binary plists and source ones the old text format; both read
    /// as a dictionary and are written back binary, which iOS reads either way.
    private func removeLocalizedDisplayNames(report: inout SigningReport) {
        let folders = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)) ?? []
        for folder in folders where folder.pathExtension == "lproj" {
            let file = folder.appendingPathComponent("InfoPlist.strings")
            guard let data = try? Data(contentsOf: file) else { continue }
            guard var strings = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
                report.warnings.append("\(folder.lastPathComponent)/InfoPlist.strings could not be read, so its name was kept.")
                continue
            }
            guard InfoPlistEdits.removeLocalizedNames(from: &strings),
                  let updated = try? PropertyListSerialization.data(fromPropertyList: strings, format: .binary, options: 0)
            else { continue }
            try? updated.write(to: file, options: .atomic)
        }
    }

    /// Sets one Info.plist key of the app (`relativePath` nil) or of a nested bundle.
    func setInfoValue(_ value: Any, forKey key: String, inBundle relativePath: String? = nil) throws {
        let bundle = relativePath.map { url.appendingPathComponent($0) } ?? url
        try editInfo(at: bundle) { $0[key] = value }
    }

    private func editInfo(at bundle: URL, _ change: (inout [String: Any]) -> Void) throws {
        let infoURL = bundle.appendingPathComponent("Info.plist")
        var format = PropertyListSerialization.PropertyListFormat.xml
        let data = try Data(contentsOf: infoURL)
        guard var info = try PropertyListSerialization.propertyList(from: data, format: &format) as? [String: Any] else {
            throw SigningError.notAnApp(path: bundle.lastPathComponent)
        }
        let before = NSDictionary(dictionary: info)
        change(&info)
        guard !before.isEqual(to: info) else { return }
        let updated = try PropertyListSerialization.data(fromPropertyList: info, format: format, options: 0)
        try updated.write(to: infoURL, options: .atomic)
    }

    // MARK: Helpers

    /// Letters, digits, hyphens and dots, with no empty component: what iOS
    /// accepts in CFBundleIdentifier.
    static func isValidBundleIdentifier(_ identifier: String) -> Bool {
        let allowed = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-")
        let components = identifier.split(separator: ".", omittingEmptySubsequences: false)
        return !components.contains { $0.isEmpty || !$0.allSatisfy(allowed.contains) }
    }

    /// A path the person typed, made relative and checked to stay inside the
    /// app: no absolute paths, no "..", nothing empty. nil when unusable.
    static func safeRelativePath(_ path: String) -> String? {
        var trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasPrefix("./") { trimmed.removeFirst(2) }
        while trimmed.hasSuffix("/") { trimmed.removeLast() }
        guard !trimmed.isEmpty, !trimmed.hasPrefix("/") else { return nil }
        let components = trimmed.split(separator: "/", omittingEmptySubsequences: false)
        guard !components.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else { return nil }
        return trimmed
    }

    static func info(at bundle: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: bundle.appendingPathComponent("Info.plist")) else { return nil }
        return try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
    }

    private static func relativePath(of item: URL, in root: URL) -> String {
        let rootPath = root.standardizedFileURL.resolvingSymlinksInPath().path
        let itemPath = item.standardizedFileURL.resolvingSymlinksInPath().path
        guard itemPath.hasPrefix(rootPath + "/") else { return item.lastPathComponent }
        return String(itemPath.dropFirst(rootPath.count + 1))
    }
}
