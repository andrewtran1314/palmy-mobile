import XCTest
@testable import PalmyCore

final class ExtractionTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_780_000_000) // ~2026-06

    private func ymd(_ d: Date) -> String {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let c = cal.dateComponents([.year, .month, .day], from: d)
        return "\(c.year!)-\(c.month!)-\(c.day!)"
    }

    func testMoneyFormats() {
        XCTAssertEqual(ValueParsers.money("1.250.000đ"), Decimal(1_250_000))
        XCTAssertEqual(ValueParsers.money("1,250,000 VND"), Decimal(1_250_000))
        XCTAssertEqual(ValueParsers.money("1250.50"), Decimal(string: "1250.5")!)
        XCTAssertEqual(ValueParsers.money("1.250.000"), Decimal(1_250_000))
        XCTAssertEqual(ValueParsers.money("1,250.50 USD"), Decimal(string: "1250.5")!)
        XCTAssertEqual(ValueParsers.money("$9.99"), Decimal(string: "9.99")!)
        XCTAssertNil(ValueParsers.money("abc"))
        XCTAssertNil(ValueParsers.money(""))
    }

    func testVietnameseDates() {
        let vi = Locale(identifier: "vi_VN")
        var r = ValueParsers.date("05/12/2026", locale: vi, now: now)!
        XCTAssertEqual(ymd(r.date), "2026-12-5")
        XCTAssertFalse(r.ambiguous)

        r = ValueParsers.date("ngày 5 tháng 12 năm 2026", locale: vi, now: now)!
        XCTAssertEqual(ymd(r.date), "2026-12-5")

        r = ValueParsers.date("03/04/2026", locale: vi, now: now)!
        XCTAssertEqual(ymd(r.date), "2026-4-3")
        XCTAssertFalse(r.ambiguous)

        r = ValueParsers.date("2026-12-05", locale: vi, now: now)!
        XCTAssertEqual(ymd(r.date), "2026-12-5")
    }

    func testUSLocaleAmbiguousDates() {
        let us = Locale(identifier: "en_US")
        let r = ValueParsers.date("03/04/2026", locale: us, now: now)!
        XCTAssertEqual(ymd(r.date), "2026-3-4")
        XCTAssertTrue(r.ambiguous)

        let r2 = ValueParsers.date("25/12/2026", locale: us, now: now)!
        XCTAssertEqual(ymd(r2.date), "2026-12-25")
        XCTAssertFalse(r2.ambiguous)
    }

    private func draft(_ key: String, _ value: String, _ type: FieldValueType, _ c: Double) -> FieldDraft {
        FieldDraft(key: key, value: value, valueType: type, confidence: c)
    }

    func testUnparseableAmountLowersConfidence() {
        let v = ExtractionValidator()
        let result = ExtractionResult(schemaVersion: 1, kind: .bill, title: "t",
                                      summary: "", language: "vi",
                                      fields: [draft("amount", "không rõ", .money, 0.95)])
        let (fields, status) = v.validate(result, now: now)
        XCTAssertEqual(fields.first?.confidence, 0.3)
        XCTAssertEqual(status, .needsReview)
    }

    func testDueDateFarInThePastNeedsReview() {
        let v = ExtractionValidator()
        let result = ExtractionResult(schemaVersion: 1, kind: .bill, title: "t",
                                      summary: "", language: "vi",
                                      fields: [draft("dueDate", "01/01/2020", .date, 0.95)])
        let (_, status) = v.validate(result, now: now)
        XCTAssertEqual(status, .needsReview)
    }

    func testAllFieldsConfidentGivesReady() {
        let v = ExtractionValidator()
        let result = ExtractionResult(schemaVersion: 1, kind: .bill, title: "t",
                                      summary: "", language: "vi",
                                      fields: [
                                        draft("amount", "1.250.000", .money, 0.9),
                                        draft("dueDate", "20/12/2026", .date, 0.9),
                                        draft("vendor", "EVN", .text, 0.85),
                                      ])
        let (_, status) = v.validate(result, now: now)
        XCTAssertEqual(status, .ready)
    }

    func testNoFieldsOnDocumentKindNeedsReview() {
        let v = ExtractionValidator()
        let result = ExtractionResult(schemaVersion: 1, kind: .bill, title: "t",
                                      summary: "", language: "vi", fields: [])
        let (_, status) = v.validate(result, now: now)
        XCTAssertEqual(status, .needsReview)
    }
}
