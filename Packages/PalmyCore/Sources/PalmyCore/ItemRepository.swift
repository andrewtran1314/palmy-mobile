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

    // MARK: tags

    public func tags(itemId: UUID) throws -> [Tag] {
        try db.queue.read { db in
            try Tag.fetchAll(db, sql: """
                SELECT tag.* FROM tag
                JOIN itemTag ON itemTag.tagId = tag.id
                WHERE itemTag.itemId = ? AND itemTag.deletedAt IS NULL
                  AND tag.deletedAt IS NULL
                ORDER BY tag.name
                """, arguments: [itemId])
        }
    }

    /// Find-or-create a normalized tag (lowercase, trimmed) and link it.
    @discardableResult
    public func addTag(itemId: UUID, name: String, origin: FieldOrigin,
                       deviceId: String, now: Date = Date()) throws -> Tag {
        let normalized = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return try db.queue.write { db in
            var tag = try Tag.filter(Column("name") == normalized).fetchOne(db)
            if tag == nil {
                tag = Tag(id: UUID(), createdAt: now, updatedAt: now, deletedAt: nil,
                          deviceId: deviceId, name: normalized)
                try tag!.insert(db)
            }
            let exists = try ItemTag
                .filter(Column("itemId") == itemId && Column("tagId") == tag!.id
                        && Column("deletedAt") == nil)
                .fetchOne(db) != nil
            if !exists {
                try ItemTag(id: UUID(), createdAt: now, updatedAt: now, deletedAt: nil,
                            deviceId: deviceId, itemId: itemId, tagId: tag!.id,
                            origin: origin).insert(db)
            }
            try updateSearchIndex(itemId: itemId, db: db)
            return tag!
        }
    }

    /// Replace only the AI-added links — user tags survive re-extraction.
    public func setAITags(itemId: UUID, names: [String],
                          deviceId: String, now: Date = Date()) throws {
        let normalized = Array(Set(names.map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }.filter { !$0.isEmpty }))
        try db.queue.write { db in
            let now_ = now
            var links = try ItemTag
                .filter(Column("itemId") == itemId && Column("deletedAt") == nil
                        && Column("origin") == FieldOrigin.ai.rawValue)
                .fetchAll(db)
            for i in links.indices {
                links[i].deletedAt = now_
                try links[i].update(db)
            }
        }
        for name in normalized {
            try addTag(itemId: itemId, name: name, origin: .ai, deviceId: deviceId, now: now)
        }
    }

    public func removeTag(itemId: UUID, tagId: UUID, now: Date = Date()) throws {
        try db.queue.write { db in
            if var link = try ItemTag
                .filter(Column("itemId") == itemId && Column("tagId") == tagId
                        && Column("deletedAt") == nil)
                .fetchOne(db) {
                link.deletedAt = now
                try link.update(db)
            }
            try updateSearchIndex(itemId: itemId, db: db)
        }
    }

    /// Tag names ordered by use count (for filter chips).
    public func allTags(limit: Int = 8) throws -> [(name: String, count: Int)] {
        try db.queue.read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT tag.name, COUNT(itemTag.id) AS uses FROM tag
                JOIN itemTag ON itemTag.tagId = tag.id
                WHERE itemTag.deletedAt IS NULL AND tag.deletedAt IS NULL
                GROUP BY tag.id
                ORDER BY uses DESC, tag.name
                LIMIT ?
                """, arguments: [limit])
            return rows.map { ($0["name"] as String, $0["uses"] as Int) }
        }
    }

    /// Rebuilds the FTS row for one item — SyncEngine calls this after a pull.
    public func reindex(itemId: UUID) async throws {
        try await db.queue.write { db in
            try updateSearchIndex(itemId: itemId, db: db)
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
        let tagNames = try String.fetchAll(
            db,
            sql: """
                SELECT tag.name FROM tag
                JOIN itemTag ON itemTag.tagId = tag.id
                WHERE itemTag.itemId = ? AND itemTag.deletedAt IS NULL
                  AND tag.deletedAt IS NULL
                """,
            arguments: [itemId]
        ).joined(separator: " ")
        try db.execute(
            sql: """
                INSERT INTO itemSearch(itemId, title, summary, rawText, fieldValues, tags)
                VALUES (?, ?, ?, ?, ?, ?)
                """,
            arguments: [
                itemId,
                SearchIndex.foldSearchText(item.title),
                SearchIndex.foldSearchText(item.summary),
                SearchIndex.foldSearchText(item.rawText),
                SearchIndex.foldSearchText(fieldValues),
                SearchIndex.foldSearchText(tagNames),
            ]
        )
    }
}
