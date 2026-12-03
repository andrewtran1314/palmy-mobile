import XCTest
@testable import PalmyCore

final class SearchTests: XCTestCase {
    private func makeItem(title: String, kind: ItemKind = .bill,
                          createdAt: Date = Date()) -> Item {
        Item(id: UUID(), createdAt: createdAt, updatedAt: createdAt, deletedAt: nil,
             deviceId: "dev", source: .camera, kind: kind, title: title,
             summary: "", rawText: "raw body", language: nil, status: .ready,
             contentHash: nil, duplicateOf: nil)
    }

    func testSearchFindsVietnameseWithoutDiacritics() throws {
        let db = try PalmyDatabase(path: nil)
        let repo = ItemRepository(db: db)
        try repo.insert(makeItem(title: "Hóa đơn điện"), attachments: [])
        let index = SearchIndex(db: db)
        let results = try index.search(SearchQuery(keywords: "hoa don dien"))
        XCTAssertEqual(results.count, 1)
        XCTAssertEqual(results.first?.title, "Hóa đơn điện")
    }

    func testSearchByKindAndDateRange() throws {
        let db = try PalmyDatabase(path: nil)
        let repo = ItemRepository(db: db)
        let index = SearchIndex(db: db)
        let jan10 = Date(timeIntervalSince1970: 1_768_003_200) // 2026-01-10 UTC
        let feb10 = Date(timeIntervalSince1970: 1_770_681_600) // 2026-02-10 UTC
        try repo.insert(makeItem(title: "January bill", kind: .bill, createdAt: jan10), attachments: [])
        try repo.insert(makeItem(title: "February bill", kind: .bill, createdAt: feb10), attachments: [])
        try repo.insert(makeItem(title: "January note", kind: .note, createdAt: jan10), attachments: [])

        var q = SearchQuery(keywords: "")
        q.kind = .bill
        q.dateRange = Date(timeIntervalSince1970: 1_767_916_800)...Date(timeIntervalSince1970: 1_768_694_399) // Jan 2026 UTC
        let results = try index.search(q)
        XCTAssertEqual(results.map(\.title), ["January bill"])
    }

    func testSearchFieldValues() throws {
        let db = try PalmyDatabase(path: nil)
        let repo = ItemRepository(db: db)
        let index = SearchIndex(db: db)
        let item = makeItem(title: "Bill")
        try repo.insert(item, attachments: [])
        let field = ExtractedField(id: UUID(), createdAt: Date(), updatedAt: Date(),
                                   deletedAt: nil, deviceId: "dev", itemId: item.id,
                                   key: "vendor", value: "EVN", valueType: .text,
                                   confidence: 0.9, origin: .ai)
        try repo.setFields(itemId: item.id, [field])

        var q = SearchQuery(keywords: "")
        q.fieldEquals = ["vendor": "EVN"]
        XCTAssertEqual(try index.search(q).count, 1)
        q.fieldEquals = ["vendor": "VNPT"]
        XCTAssertTrue(try index.search(q).isEmpty)

        // FTS covers field values too
        let fts = try index.search(SearchQuery(keywords: "EVN"))
        XCTAssertEqual(fts.count, 1)
    }
}
