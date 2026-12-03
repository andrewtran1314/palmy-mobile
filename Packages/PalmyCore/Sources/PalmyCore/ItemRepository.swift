import Foundation
import GRDB

public struct ItemRepository: Sendable {
    let db: PalmyDatabase

    public init(db: PalmyDatabase) {
        self.db = db
    }

    public func insert(_ item: Item, attachments: [Attachment]) throws {
        try db.queue.write { db in
            try item.insert(db)
            for attachment in attachments {
                try attachment.insert(db)
            }
            try updateSearchIndex(itemId: item.id, db: db)
        }
    }

    public func update(_ item: Item) throws {
        try db.queue.write { db in
            try item.update(db)
            try updateSearchIndex(itemId: item.id, db: db)
        }
    }

    public func item(id: UUID) throws -> Item? {
        try db.queue.read { db in
            try Item
                .filter(Column("id") == id && Column("deletedAt") == nil)
                .fetchOne(db)
        }
    }

    public func items(status: ItemStatus) throws -> [Item] {
        try db.queue.read { db in
            try Item
                .filter(Column("status") == status.rawValue && Column("deletedAt") == nil)
                .order(Column("createdAt").desc)
                .fetchAll(db)
        }
    }

    public func recent(limit: Int) throws -> [Item] {
        try db.queue.read { db in
            try Item
                .filter(Column("deletedAt") == nil)
                .order(Column("createdAt").desc)
                .limit(limit)
                .fetchAll(db)
        }
    }

    public func setFields(itemId: UUID, _ fields: [ExtractedField]) throws {
        try db.queue.write { db in
            try ExtractedField
                .filter(Column("itemId") == itemId)
                .deleteAll(db)
            for field in fields {
                try field.insert(db)
            }
            try updateSearchIndex(itemId: itemId, db: db)
        }
    }

    public func fields(itemId: UUID) throws -> [ExtractedField] {
        try db.queue.read { db in
            try ExtractedField
                .filter(Column("itemId") == itemId && Column("deletedAt") == nil)
                .order(Column("key"))
                .fetchAll(db)
        }
    }

    public func attachments(itemId: UUID) throws -> [Attachment] {
        try db.queue.read { db in
            try Attachment
                .filter(Column("itemId") == itemId && Column("deletedAt") == nil)
                .order(Column("pageIndex"))
                .fetchAll(db)
        }
    }

    public func item(contentHash: String) throws -> Item? {
        try db.queue.read { db in
            try Item
                .filter(Column("contentHash") == contentHash && Column("deletedAt") == nil)
                .fetchOne(db)
        }
    }

    public func softDelete(id: UUID) throws {
        try db.queue.write { db in
            if var item = try Item.fetchOne(db, key: id) {
                item.deletedAt = Date()
                try item.update(db)
            }
            try db.execute(sql: "DELETE FROM itemSearch WHERE itemId = ?", arguments: [id])
        }
    }

    public func deleteAllData() throws -> [String] {
        try db.queue.write { db in
            let paths = try String.fetchAll(db, sql: "SELECT localPath FROM attachment")
            for table in ["item", "attachment", "extractedField", "reminder",
                          "aiJob", "extractionRun", "tag", "itemTag", "itemSearch"] {
                try db.execute(sql: "DELETE FROM \(table)")
            }
            return paths
        }
    }

    private func updateSearchIndex(itemId: UUID, db: GRDB.Database) throws {
        try db.execute(sql: "DELETE FROM itemSearch WHERE itemId = ?", arguments: [itemId])
        guard let item = try Item.fetchOne(db, key: itemId), item.deletedAt == nil else { return }
        let fieldValues = try String.fetchAll(
            db,
            sql: "SELECT value FROM extractedField WHERE itemId = ? AND deletedAt IS NULL",
            arguments: [itemId]
        ).joined(separator: " ")
        try db.execute(
            sql: "INSERT INTO itemSearch(itemId, title, summary, rawText, fieldValues) VALUES (?, ?, ?, ?, ?)",
            arguments: [
                itemId,
                SearchIndex.foldSearchText(item.title),
                SearchIndex.foldSearchText(item.summary),
                SearchIndex.foldSearchText(item.rawText),
                SearchIndex.foldSearchText(fieldValues),
            ]
        )
    }
}
