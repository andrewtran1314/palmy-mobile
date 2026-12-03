import XCTest
@testable import PalmyCore

final class RepositoryTests: XCTestCase {
    private func makeItem(title: String = "Doc", kind: ItemKind = .document,
                          status: ItemStatus = .ready, createdAt: Date = Date()) -> Item {
        Item(id: UUID(), createdAt: createdAt, updatedAt: createdAt, deletedAt: nil,
             deviceId: "dev", source: .camera, kind: kind, title: title,
             summary: "", rawText: "", language: nil, status: status,
             contentHash: nil, duplicateOf: nil)
    }

    func testSoftDeletedItemNotReturned() throws {
        let db = try PalmyDatabase(path: nil)
        let repo = ItemRepository(db: db)
        let item = makeItem(title: "Secret")
        try repo.insert(item, attachments: [])
        try repo.softDelete(id: item.id)
        let index = SearchIndex(db: db)
        let results = try index.search(SearchQuery(keywords: "Secret"))
        XCTAssertTrue(results.isEmpty)
        XCTAssertNil(try repo.item(id: item.id))
    }

    func testDeleteAllDataEmptiesEveryTableAndReturnsPaths() throws {
        let db = try PalmyDatabase(path: nil)
        let repo = ItemRepository(db: db)
        let item = makeItem()
        let attachment = Attachment(id: UUID(), createdAt: Date(), updatedAt: Date(),
                                    deletedAt: nil, deviceId: "dev", itemId: item.id,
                                    localPath: "/tmp/a.jpg", mime: "image/jpeg",
                                    byteSize: 10, sha256: "x", pageIndex: 0,
                                    thumbnailPath: nil, remoteKey: nil)
        try repo.insert(item, attachments: [attachment])
        let field = ExtractedField(id: UUID(), createdAt: Date(), updatedAt: Date(),
                                   deletedAt: nil, deviceId: "dev", itemId: item.id,
                                   key: "amount", value: "100", valueType: .money,
                                   confidence: 0.9, origin: .ai)
        try repo.setFields(itemId: item.id, [field])

        let paths = try repo.deleteAllData()
        XCTAssertEqual(paths, ["/tmp/a.jpg"])

        try db.queue.read { db in
            for table in ["item", "attachment", "extractedField", "reminder",
                          "aiJob", "extractionRun", "tag", "itemTag", "itemSearch"] {
                let count = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM \(table)")!
                XCTAssertEqual(count, 0, "\(table) not empty")
            }
        }
    }

    func testUpdateAndRecentItems() throws {
        let db = try PalmyDatabase(path: nil)
        let repo = ItemRepository(db: db)
        var item = makeItem(title: "Old")
        try repo.insert(item, attachments: [])
        item.title = "New"
        item.status = .processing
        try repo.update(item)
        let fetched = try repo.item(id: item.id)
        XCTAssertEqual(fetched?.title, "New")
        XCTAssertEqual(fetched?.status, .processing)
        let recent = try repo.recent(limit: 10)
        XCTAssertEqual(recent.map(\.id), [item.id])
    }
}
