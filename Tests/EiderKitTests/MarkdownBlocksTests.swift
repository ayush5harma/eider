import EiderCore
import XCTest

final class MarkdownBlocksTests: XCTestCase {
    /// The shape of iTorrent's release notes, which the iOS app showed raw on
    /// the owner's iPad (2026-11-29): a heading line, then star bullets.
    func testHeadingAndStarBullets() {
        let notes = "## What's new:\n* Fixed crash on launch\n* Added **RSS** feeds\n\n## Fixes\n- One\n+ Two"
        XCTAssertEqual(MarkdownBlocks.parse(notes), [
            .heading(level: 2, text: "What's new:"),
            .bullet(depth: 0, text: "Fixed crash on launch"),
            .bullet(depth: 0, text: "Added **RSS** feeds"),
            .heading(level: 2, text: "Fixes"),
            .bullet(depth: 0, text: "One"),
            .bullet(depth: 0, text: "Two"),
        ])
    }

    /// Most sources write plain text with single line breaks they mean: those
    /// stay line breaks inside one paragraph, as the notes looked before.
    func testPlainNotesKeepTheirLineBreaks() {
        XCTAssertEqual(MarkdownBlocks.parse("Bug fixes.\nFaster start.\n\nThanks!"), [
            .paragraph("Bug fixes.\nFaster start."),
            .paragraph("Thanks!"),
        ])
    }

    func testNumberedNestedAndContinuationLines() {
        let notes = "1. First\n2) Second\n  - nested item\n    continues here\n\t* tab nested"
        XCTAssertEqual(MarkdownBlocks.parse(notes), [
            .numbered(depth: 0, number: "1.", text: "First"),
            .numbered(depth: 0, number: "2.", text: "Second"),
            .bullet(depth: 1, text: "nested item continues here"),
            .bullet(depth: 1, text: "tab nested"),
        ])
    }

    /// Emphasis at the start of a line is not a bullet, a lone hash is not a
    /// heading, and rules and empty markers draw nothing.
    func testThingsThatOnlyLookLikeBlocks() {
        let notes = "*Italic line*\n#hashtag\n---\n***\n*\n### Closing ###\r\nlast"
        XCTAssertEqual(MarkdownBlocks.parse(notes), [
            .paragraph("*Italic line*\n#hashtag"),
            .heading(level: 3, text: "Closing"),
            .paragraph("last"),
        ])
    }

    func testDepthIsCapped() {
        XCTAssertEqual(MarkdownBlocks.parse("            - deep"), [.bullet(depth: 3, text: "deep")])
    }

    func testEmptyAndWhitespaceOnly() {
        XCTAssertEqual(MarkdownBlocks.parse(""), [])
        XCTAssertEqual(MarkdownBlocks.parse(" \n\n\t\n"), [])
    }

    /// Long notes are parsed while a page draws: one pass, no regular
    /// expressions. 20,000 lines in well under a second even in a debug build.
    func testLongNotesParseQuickly() {
        let line = "* Item with **bold** and a [link](https://example.com)\n"
        let notes = String(repeating: "## Version\n" + String(repeating: line, count: 9), count: 2_000)
        let start = Date()
        let blocks = MarkdownBlocks.parse(notes)
        XCTAssertEqual(blocks.count, 20_000)
        XCTAssertLessThan(Date().timeIntervalSince(start), 1.0)
    }
}
