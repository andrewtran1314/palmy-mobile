import XCTest
import GRDB
@testable import PalmyCore

final class DatabaseTests: XCTestCase {
    func testMigrationCreatesAllTables() throws {
        let db = try PalmyDatabase(path: nil)
        let tables = try db.queue.read { db in
            try String.fetchAll(db, sql: "SELECT name FROM sqlite_master WHERE type = 'table'")
        }
        for table in ["item", "attachment", "extractedField", "reminder", "aiJob", "extractionRun", "tag", "itemTag"] {
            XCTAssertTrue(tables.contains(table), "missing table \(table)")
        }
    }

    func testItemRoundTripPreservesEveryField() throws {
        let db = try PalmyDatabase(path: nil)
        var item = Item(
            id: UUID(),
            createdAt: Date(timeIntervalSince1970: 1_700_000_000),
            updatedAt: Date(timeIntervalSince1970: 1_700_000_100),
            deletedAt: nil,
            deviceId: "device-1",
            source: .camera,
            kind: .bill,
            title: "Hóa đơn điện",
            summary: "Electricity bill",
            rawText: "EVN ...",
            language: "vi",
            status: .captured,
            contentHash: "abc123",
            duplicateOf: nil
        )
        try db.queue.write { db in try item.insert(db) }
        let fetched = try db.queue.read { db in try Item.fetchOne(db, key: item.id) }
        XCTAssertEqual(fetched, item)

        item.deletedAt = Date(timeIntervalSince1970: 1_700_000_200)
        item.duplicateOf = UUID()
        try db.queue.write { db in try item.update(db) }
        let fetched2 = try db.queue.read { db in try Item.fetchOne(db, key: item.id) }
        XCTAssertEqual(fetched2, item)
    }

    func testEveryTableHasSyncColumns() throws {
        let db = try PalmyDatabase(path: nil)
        let tables = ["item", "attachment", "extractedField", "reminder", "aiJob", "extractionRun", "tag", "itemTag"]
        try db.queue.read { db in
            for table in tables {
                let columns = try Row.fetchAll(db, sql: "PRAGMA table_info(\(table))")
                    .compactMap { $0["name"] as String? }
                for col in ["id", "createdAt", "updatedAt", "deletedAt", "deviceId"] {
                    XCTAssertTrue(columns.contains(col), "\(table) missing column \(col)")
                }
            }
        }
    }
}
