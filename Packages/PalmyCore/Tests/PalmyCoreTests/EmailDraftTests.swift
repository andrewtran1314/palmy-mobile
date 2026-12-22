import Foundation
import XCTest
@testable import PalmyCore

final class EmailDraftTests: XCTestCase {
    func testNormalizesBilingualSubjectPrefixesAndPreservesParagraphs() {
        let draft = EmailDraft(subject: "Subject: Tiêu đề: Kế hoạch\r\nBcc: unwanted",
                               body: "Tiêu đề: Kế hoạch\r\n\r\nChào Mai,\r\n\r\nGửi bản mới.\r\n\r\nTrân trọng,")
        XCTAssertEqual(draft.subject, "Kế hoạch")
        XCTAssertEqual(draft.body, "Chào Mai,\n\nGửi bản mới.\n\nTrân trọng,")
    }

    func testRecapUsesSectionsNotMetadataAndEscapesHTML() {
        let draft = EmailDraft(summary: MeetingSummaryResult(
            title: "Meeting title", emailSubject: "Review",
            sections: [
                .init(heading: nil, paragraph: "Hi team,", bullets: nil),
                .init(heading: "R&D", paragraph: nil, bullets: ["Review <a> & \"B\""]),
                .init(heading: nil, paragraph: "Best regards,", bullets: nil),
            ], actionItems: [], decisions: ["Separate metadata"]),
            fallbackSubject: "Fallback")
        XCTAssertEqual(draft.subject, "Review")
        XCTAssertEqual(draft.body, "Hi team,\n\nR&D\n\n- Review <a> & \"B\"\n\nBest regards,")
        XCTAssertEqual(draft.htmlBody, "Hi team,<br><br>R&amp;D<br><br>- Review &lt;a&gt; &amp; &quot;B&quot;<br><br>Best regards,")
    }

    func testAllMailAppLinksEncodeReservedBytesAndPreserveCRLF() throws {
        let draft = EmailDraft(subject: "A&B = C++", body: "Xin chào,\n\na=b+c & d?")
        for app in EmailDraft.MailApp.allCases {
            let url = try XCTUnwrap(app.composeURL(for: draft))
            let parts = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
            XCTAssertEqual(parts.percentEncodedQuery, "subject=A%26B%20%3D%20C%2B%2B&body=Xin%20ch%C3%A0o%2C%0D%0A%0D%0Aa%3Db%2Bc%20%26%20d%3F")
            XCTAssertEqual(parts.queryItems, [
                URLQueryItem(name: "subject", value: "A&B = C++"),
                URLQueryItem(name: "body", value: "Xin chào,\r\n\r\na=b+c & d?"),
            ])
        }
    }
}
