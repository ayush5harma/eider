import Foundation

/// A name for an entry whose source left `name` empty.
///
/// Measured 2026-11-28 on https://repository.apptesters.org (10,492 entries): 179 have
/// `"name": ""` with a valid bundle id, version, download address, icon and size (all
/// 179 are com.madarsoft.fitness, one per release), and Feather lists them. Skipping
/// them hid a whole app, so they are listed under a name Eider makes up and marks
/// (`CatalogApp.nameIsGenerated`).
///
/// The download's file name comes first, since it is what the source's author called
/// the build, but those names are mostly release tags: all 179 are
/// `_23.0_Pro_%40thisismanpreets_apptesters.org.ipa` and the like, which is no name at
/// all once the version is gone. So the file name is used only when what is left is a
/// plain word or words; otherwise the last part of the bundle id is (`Fitness`).
enum FallbackName {
    /// Longer than this is a sentence or a slug, not a name.
    private static let maxFileNameLength = 64

    /// File names that say what the file is, not which app: `app.ipa`, `download.ipa`.
    private static let genericFileWords: Set<String> = [
        "app", "apps", "ipa", "download", "file", "release", "decrypted", "install", "latest",
    ]

    /// Never nil: a bundle id with nothing to read in it is the name as it stands.
    static func make(bundleID: String, downloadURL: URL?, version: String?, build: String?) -> String {
        if let downloadURL, let name = fromFileName(downloadURL, version: version, build: build) { return name }
        return fromBundleID(bundleID) ?? bundleID
    }

    // MARK: File name

    static func fromFileName(_ url: URL, version: String?, build: String?) -> String? {
        var stem = DisplayText.sanitized(url.lastPathComponent)
        if stem.lowercased().hasSuffix(".ipa") { stem.removeLast(4) }
        let known = Set([version, build].compactMap { $0?.lowercased() })
        let separators = CharacterSet(charactersIn: "_+- \t")
        let tokens = stem.components(separatedBy: separators)
            .filter { !$0.isEmpty && !known.contains($0.lowercased()) && !isVersionOrBuild($0) }
        // A handle or a host name in the file name (`@thisismanpreets`, `apptesters.org`)
        // marks a release tag, never the app.
        guard !tokens.isEmpty, !tokens.contains(where: isHandleOrHost) else { return nil }
        let name = tokens.joined(separator: " ")
        guard name.count <= maxFileNameLength, tokens.contains(where: { $0.filter(\.isLetter).count >= 3 }),
              !tokens.allSatisfy({ genericFileWords.contains($0.lowercased()) }), !isHash(name)
        else { return nil }
        return name
    }

    /// `1.2.3`, `v2`, `build45`, `b45`, `r7`, `(123)`. A bare integer is kept: it can be
    /// part of a name (`Fallout 4`).
    private static func isVersionOrBuild(_ token: String) -> Bool {
        var rest = Substring(token.lowercased())
        if rest.hasPrefix("("), rest.hasSuffix(")") {
            let inner = rest.dropFirst().dropLast()
            return !inner.isEmpty && inner.allSatisfy { $0.isASCII && $0.isNumber }
        }
        var prefixed = false
        for prefix in ["version", "build", "ver", "v", "b", "r"] where rest.hasPrefix(prefix) {
            rest = rest.dropFirst(prefix.count)
            prefixed = true
            break
        }
        guard let first = rest.first, first.isASCII, first.isNumber, rest.last != ".",
              rest.allSatisfy({ $0.isASCII && ($0.isNumber || $0 == ".") })
        else { return false }
        return prefixed || rest.contains(".")
    }

    private static func isHandleOrHost(_ token: String) -> Bool {
        if token.contains("@") { return true }
        let characters = Array(token)
        return characters.indices.dropFirst().dropLast().contains { index in
            characters[index] == "." && characters[index - 1].isLetter && characters[index + 1].isLetter
        }
    }

    private static func isHash(_ text: String) -> Bool {
        text.count >= 16 && text.allSatisfy(\.isHexDigit)
    }

    // MARK: Bundle id

    /// A last component this generic says nothing, so the one before it comes along.
    private static let genericComponents: Set<String> = ["app", "ios", "iphone", "ipad", "mobile"]

    /// `com.intsig.CamScannerLite` is "Cam Scanner Lite", `tech.miidii.MDBlank` is "MD Blank",
    /// `com.madarsoft.fitness` is "Fitness". Nil when the id has no letters to read.
    static func fromBundleID(_ bundleID: String) -> String? {
        var components = bundleID.split(separator: ".").map(String.init)
        guard var chosen = components.popLast() else { return nil }
        if genericComponents.contains(chosen.lowercased()), let before = components.popLast() {
            chosen = before + " " + chosen
        }
        let words = chosen.split(whereSeparator: { "_- +".contains($0) }).flatMap { splitCamelCase(String($0)) }
        guard words.contains(where: { $0.contains(where: \.isLetter) }) else { return nil }
        return words.map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
    }

    /// Breaks before an upper-case letter that follows a lower-case letter or a digit
    /// (`CamScanner` -> Cam, Scanner) and before the last capital of an acronym that
    /// runs into a word (`MDBlank` -> MD, Blank). Digits stay with their word.
    private static func splitCamelCase(_ word: String) -> [String] {
        let characters = Array(word)
        var words: [String] = []
        var current = ""
        for (index, character) in characters.enumerated() {
            if character.isUppercase, !current.isEmpty {
                let previous = characters[index - 1]
                let next = index + 1 < characters.count ? characters[index + 1] : nil
                let startsWord = previous.isLowercase || previous.isNumber
                    || (previous.isUppercase && next?.isLowercase == true)
                if startsWord {
                    words.append(current)
                    current = ""
                }
            }
            current.append(character)
        }
        if !current.isEmpty { words.append(current) }
        return words
    }
}
