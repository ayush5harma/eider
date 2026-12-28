import CZsign
import Foundation

/// Libraries added to and removed from an app before it is signed: files
/// copied into Frameworks, load commands written with zsign's Mach-O code
/// (through the shim). zsign signs every Mach-O in the bundle afterwards, so
/// whatever signature an injected file came with is replaced.
struct Injector {
    let app: AppBundle
    let path: SigningOptions.InjectionPath

    /// One library as it will sit in the app.
    struct Library {
        let source: URL
        /// The name in Frameworks: "Tweak.dylib" or "Tweak.framework".
        let name: String
        /// The Mach-O inside Frameworks: "Tweak.dylib" or "Tweak.framework/Tweak".
        let binary: String
    }

    /// Checks a file the person picked, before anything in the app changes.
    static func library(at source: URL) throws -> Library {
        let name = source.lastPathComponent
        guard FileManager.default.fileExists(atPath: source.path) else {
            throw SigningError.injectionNotFound(name)
        }
        switch source.pathExtension.lowercased() {
        case "dylib":
            return Library(source: source, name: name, binary: name)
        case "framework":
            let executable = AppBundle.info(at: source)?["CFBundleExecutable"] as? String
                ?? source.deletingPathExtension().lastPathComponent
            guard FileManager.default.fileExists(atPath: source.appendingPathComponent(executable).path) else {
                throw SigningError.injectionNotFound("\(name)/\(executable)")
            }
            return Library(source: source, name: name, binary: "\(name)/\(executable)")
        default:
            throw SigningError.unsupportedInjection(name)
        }
    }

    /// Copies the library into Frameworks and loads it from the main
    /// executable and, when asked, from every extension that survived.
    /// Returns the main executable's load path.
    @discardableResult
    func inject(_ library: Library, intoExtensions extensions: [AppBundle.Nested]) throws -> String {
        let frameworks = app.url.appendingPathComponent("Frameworks", isDirectory: true)
        try FileManager.default.createDirectory(at: frameworks, withIntermediateDirectories: true)
        let destination = frameworks.appendingPathComponent(library.name)
        if FileManager.default.fileExists(atPath: destination.path) {
            try FileManager.default.removeItem(at: destination)
        }
        try FileManager.default.copyItem(at: library.source, to: destination)
        try AppBundle.makeWritable(destination)

        let mainPath: String
        switch path {
        case .executablePath: mainPath = "@executable_path/Frameworks/\(library.binary)"
        case .rpath: mainPath = "@rpath/\(library.binary)"
        }
        try Self.addLoadCommand(mainPath, to: app.executableURL)
        for bundle in extensions {
            guard let executable = bundle.executable else { continue }
            // An extension runs from its own folder, so the path climbs back
            // to the app's Frameworks; its run paths may not include it.
            let depth = bundle.relativePath.split(separator: "/").count
            let loadPath = "@executable_path/" + String(repeating: "../", count: depth) + "Frameworks/\(library.binary)"
            try Self.addLoadCommand(loadPath, to: app.url.appendingPathComponent(bundle.relativePath).appendingPathComponent(executable))
        }
        return mainPath
    }

    /// Load paths that look injected: a bundle-relative path to a .dylib.
    /// Apps link their own code as frameworks, and the one .dylib family
    /// apps still ship is the Swift runtime of apps built before iOS 12.2.
    static func injectedLoadPaths(in dylibs: [String]) -> [String] {
        dylibs.filter { path in
            path.hasPrefix("@") && path.hasSuffix(".dylib")
                && !(path as NSString).lastPathComponent.hasPrefix("libswift")
        }
    }

    /// Removes the injected load commands from the main executable and
    /// deletes the files they point at inside the app.
    func removeInjected() throws -> [String] {
        let paths = Self.injectedLoadPaths(in: try MachOFile(url: app.executableURL).dylibs)
        guard !paths.isEmpty else { return [] }
        try Self.removeLoadCommands(paths, from: app.executableURL)
        for path in paths {
            guard let file = file(for: path) else { continue }
            try? FileManager.default.removeItem(at: file)
        }
        return paths
    }

    /// The file a bundle-relative load path names, nil outside the app.
    private func file(for loadPath: String) -> URL? {
        let rest: String
        if loadPath.hasPrefix("@executable_path/") {
            rest = String(loadPath.dropFirst("@executable_path/".count))
        } else if loadPath.hasPrefix("@loader_path/") {
            rest = String(loadPath.dropFirst("@loader_path/".count))
        } else if loadPath.hasPrefix("@rpath/") {
            rest = "Frameworks/" + loadPath.dropFirst("@rpath/".count)
        } else {
            return nil
        }
        guard let relative = AppBundle.safeRelativePath(rest) else { return nil }
        return app.url.appendingPathComponent(relative)
    }

    static func addLoadCommand(_ loadPath: String, to executable: URL) throws {
        var errorPointer: UnsafeMutablePointer<CChar>?
        defer { eider_string_free(errorPointer) }
        let result = executable.path.withCString { path in
            loadPath.withCString { eider_macho_add_dylib(path, $0, &errorPointer) }
        }
        guard result == 0 else {
            let reason = errorPointer.map { String(cString: $0) } ?? "The load command could not be added."
            throw SigningError.injectionFailed("\(executable.lastPathComponent): \(reason)")
        }
    }

    static func removeLoadCommands(_ loadPaths: [String], from executable: URL) throws {
        var errorPointer: UnsafeMutablePointer<CChar>?
        defer { eider_string_free(errorPointer) }
        let copies = loadPaths.map { strdup($0) }
        defer { copies.forEach { free($0) } }
        let result = executable.path.withCString { path in
            copies.map { UnsafePointer($0) }.withUnsafeBufferPointer { buffer in
                eider_macho_remove_dylibs(path, buffer.baseAddress, buffer.count, &errorPointer)
            }
        }
        guard result == 0 else {
            let reason = errorPointer.map { String(cString: $0) } ?? "The load commands could not be removed."
            throw SigningError.injectionFailed("\(executable.lastPathComponent): \(reason)")
        }
    }
}
