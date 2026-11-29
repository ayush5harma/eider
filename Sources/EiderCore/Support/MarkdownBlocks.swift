import Foundation

/// One block of release notes or a description written in Markdown.
/// The text of each block is still inline Markdown (bold, links, code), which
/// the app turns into styled text itself; `AttributedString(markdown:)` alone
/// keeps block structure only as presentation intents, which a SwiftUI `Text`
/// ignores, so headings and bullets ran together (iTorrent's notes showed
/// "## What's new:" and "* " literally on the owner's iPad, 2026-11-29).
public enum MarkdownBlock: Equatable, Sendable {
    case heading(level: Int, text: String)
    case bullet(depth: Int, text: String)
    case numbered(depth: Int, number: String, text: String)
    /// Consecutive lines keep their line breaks: most sources write plain text
    /// whose single newlines are meant.
    case paragraph(String)
}

public enum MarkdownBlocks {
    /// Nesting beyond this reads as noise in a narrow column.
    public static let maxDepth = 3

    /// One pass over the lines, no regular expressions: notes are parsed while
    /// a page draws, and some sources ship thousands of lines of them.
    public static func parse(_ text: String) -> [MarkdownBlock] {
        var blocks: [MarkdownBlock] = []
        var paragraph: [Substring] = []

        func flushParagraph() {
            guard !paragraph.isEmpty else { return }
            blocks.append(.paragraph(paragraph.joined(separator: "\n")))
            paragraph.removeAll()
        }

        // "\r\n" is one Character in Swift, so a split on "\n" alone keeps it whole.
        for rawLine in text.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "\n" || $0 == "\r\n" }) {
            let line = rawLine.hasSuffix("\r") ? rawLine.dropLast() : rawLine
            let indent = indentWidth(of: line)
            let content = line.drop { $0 == " " || $0 == "\t" }
            let trimmed = content.trimmingCharacters(in: .whitespaces)

            if trimmed.isEmpty {
                flushParagraph()
                continue
            }
            if isRule(trimmed) {
                flushParagraph()
                continue
            }
            if let heading = heading(in: trimmed) {
                flushParagraph()
                blocks.append(heading)
                continue
            }
            let depth = min(indent / 2, maxDepth)
            if let item = listItem(in: content, depth: depth) {
                flushParagraph()
                // A marker with nothing after it draws nothing.
                if let item = item { blocks.append(item) }
                continue
            }
            // An indented line right after a list item continues that item.
            if indent > 0, paragraph.isEmpty, let last = blocks.last, let merged = appending(trimmed, to: last) {
                blocks[blocks.count - 1] = merged
                continue
            }
            paragraph.append(Substring(trimmed))
        }
        flushParagraph()
        return blocks
    }

    /// Two spaces or one tab per nesting level: notes typed by hand use either.
    private static func indentWidth(of line: Substring) -> Int {
        var width = 0
        for character in line {
            if character == " " { width += 1 } else if character == "\t" { width += 2 } else { break }
        }
        return width
    }

    /// `---`, `***`, `___` (three or more of one character, spaces allowed).
    private static func isRule(_ line: String) -> Bool {
        let marks = line.filter { $0 != " " }
        guard marks.count >= 3, let first = marks.first, "-*_".contains(first) else { return false }
        return marks.allSatisfy { $0 == first }
    }

    /// `#` to `######`, then a space; closing hashes are dropped.
    private static func heading(in line: String) -> MarkdownBlock? {
        let hashes = line.prefix { $0 == "#" }.count
        guard (1...6).contains(hashes) else { return nil }
        let rest = line.dropFirst(hashes)
        guard rest.first == " " else { return nil }
        var title = rest.trimmingCharacters(in: .whitespaces)
        while title.hasSuffix("#") { title.removeLast() }
        title = title.trimmingCharacters(in: .whitespaces)
        return title.isEmpty ? nil : .heading(level: hashes, text: title)
    }

    /// nil when the line is not a list item; `.some(nil)` for a bare marker.
    private static func listItem(in content: Substring, depth: Int) -> MarkdownBlock?? {
        guard let first = content.first else { return nil }
        if "*-+\u{2022}".contains(first) {
            let rest = content.dropFirst()
            guard rest.isEmpty || rest.first == " " || rest.first == "\t" else { return nil }
            let text = rest.trimmingCharacters(in: .whitespaces)
            return .some(text.isEmpty ? nil : .bullet(depth: depth, text: text))
        }
        let digits = content.prefix { $0.isASCII && $0.isNumber }
        guard (1...9).contains(digits.count) else { return nil }
        let rest = content.dropFirst(digits.count)
        guard let mark = rest.first, mark == "." || mark == ")" else { return nil }
        let after = rest.dropFirst()
        guard after.first == " " || after.first == "\t" else { return nil }
        let text = after.trimmingCharacters(in: .whitespaces)
        return .some(text.isEmpty ? nil : .numbered(depth: depth, number: "\(digits).", text: text))
    }

    private static func appending(_ line: String, to block: MarkdownBlock) -> MarkdownBlock? {
        switch block {
        case .bullet(let depth, let text): .bullet(depth: depth, text: text + " " + line)
        case .numbered(let depth, let number, let text): .numbered(depth: depth, number: number, text: text + " " + line)
        case .heading, .paragraph: nil
        }
    }
}
