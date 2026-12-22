import PalmyCore
import XCTest

final class SpeechPresentationTests: XCTestCase {
    func testEnglishHesitationIsRemovedWithoutChangingNames() {
        XCTAssertEqual(SpeechPresentation.clean("Um, iPhone ships on Friday, uh, at 9:30."),
                       "iPhone ships on Friday, at 9:30.")
        XCTAssertEqual(SpeechPresentation.clean("Send https://example.com?q=um to um@example.com."),
                       "Send https://example.com?q=um to um@example.com.")
    }

    func testVietnameseHesitationAndMixedLanguage() {
        XCTAssertEqual(SpeechPresentation.clean("Ừm, ậm, ờ, à, gửi báo cáo sprint cho Mai."),
                       "gửi báo cáo sprint cho Mai.")
        XCTAssertEqual(SpeechPresentation.clean("Ưm, gửi báo cáo nhé."), "gửi báo cáo nhé.")
        XCTAssertEqual(SpeechPresentation.clean("Ừ, tôi đồng ý. Bạn đến rồi à?"),
                       "Ừ, tôi đồng ý. Bạn đến rồi à?")
    }

    func testKeepsQuotedSpeechAndParagraphs() {
        XCTAssertEqual(SpeechPresentation.clean("She said “uh, no”.\n\n- ờm, Review sprint."),
                       "She said “uh, no”.\n\n- Review sprint.")
        XCTAssertEqual(SpeechPresentation.clean("Um…"), "")
    }
}
