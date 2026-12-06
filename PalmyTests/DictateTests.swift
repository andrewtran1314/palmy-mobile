@testable import Palmy
import XCTest

/// Clipboard composition for dictate-anywhere: email puts the subject on
/// the first line so a paste into any compose window carries it; other
/// styles are just the text.
final class DictateTests: XCTestCase {
    func testClipboardEmailPutsSubjectFirst() {
        let out = DictateComposer.clipboardText(subject: "Friday sync",
                                                text: "Hi Mai, can we move it?")
        XCTAssertEqual(out, "Subject: Friday sync\n\nHi Mai, can we move it?")
    }

    func testClipboardNoSubjectIsPlainText() {
        XCTAssertEqual(DictateComposer.clipboardText(subject: nil, text: "hey"),
                       "hey")
    }

    func testClipboardEmptySubjectIsPlainText() {
        XCTAssertEqual(DictateComposer.clipboardText(subject: "  ", text: "hey"),
                       "hey")
    }

    func testStyleRawValuesMatchWorkerVocabulary() {
        XCTAssertEqual(DictateStyle.email.apiValue, "email")
        XCTAssertEqual(DictateStyle.bullets.apiValue, "bullets")
        XCTAssertEqual(DictateStyle.message.apiValue, "message")
        XCTAssertEqual(DictateStyle.note.apiValue, "note")
    }
}
