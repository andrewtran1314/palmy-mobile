import XCTest
@testable import PalmyCore

final class NoteFormatterTests: XCTestCase {
    func testParagraphs() {
        let blocks = NoteFormatter.blocks(from: "  hello world. \n\nsecond line")
        XCTAssertEqual(blocks, [.paragraph("Hello world."), .paragraph("Second line")])
    }

    func testBullets() {
        let blocks = NoteFormatter.blocks(from: "- milk\n* eggs\n• bread\n+ coffee\n- [ ] task")
        // Bullets keep their case — only paragraphs are capitalized.
        let expected: [NoteFormatter.Block] = [.bullet("milk"), .bullet("eggs"),
            .bullet("bread"), .bullet("coffee"), .bullet("task")]
        XCTAssertEqual(blocks, expected)
    }

    func testNumbered() {
        let blocks = NoteFormatter.blocks(from: "1. first\n2) second")
        XCTAssertEqual(blocks, [.numbered(1, "first"), .numbered(2, "second")])
    }

    func testMarkdownStripped() {
        let blocks = NoteFormatter.blocks(from: "## **Bold** heading\n\n```\ncode\n```\n\nplain")
        XCTAssertEqual(blocks, [.paragraph("Bold heading"), .paragraph("Code"), .paragraph("Plain")])
    }

    func testBlankLinesCollapsed() {
        let blocks = NoteFormatter.blocks(from: "a\n\n\n\n\nb")
        XCTAssertEqual(blocks, [.paragraph("A"), .paragraph("B")])
    }

    func testTitle() {
        XCTAssertEqual(NoteFormatter.title("  my note. "), "My note")
        XCTAssertEqual(NoteFormatter.title(String(repeating: "x", count: 100)).count, 80)
        XCTAssertTrue(NoteFormatter.title(String(repeating: "x", count: 100)).hasSuffix("…"))
    }

    func testPreview() {
        XCTAssertEqual(NoteFormatter.previewWithMarkers(from: "para\n- item\n1. step"),
                       "Para • item 1. step")
    }

    func testEmpty() {
        XCTAssertEqual(NoteFormatter.blocks(from: "  \n "), [])
        XCTAssertEqual(NoteFormatter.title(""), "")
    }

    func testVerbatimNoteKeepsLineBreaksIdentifiersAndChecklistState() {
        let text = "eBay pickup\r\nRack **A-007**\r\n\r\n- 2 kg rice\n- [x] confirm\n\n`PIN_0042`\n021. shelf code"
        XCTAssertEqual(NoteFormatter.verbatimBlocks(from: text), [
            .paragraph("eBay pickup\nRack **A-007**"),
            .bullet("2 kg rice"),
            .bullet("[x] confirm"),
            .paragraph("`PIN_0042`\n021. shelf code"),
        ])
        XCTAssertEqual(NoteFormatter.noteTitle(from: text), "eBay pickup")
    }
}
