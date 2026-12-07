import Foundation
import GRDB

public final class PalmyDatabase: Sendable {
    public let queue: DatabaseQueue

    public init(path: String?) throws {
        if let path {
            queue = try DatabaseQueue(path: path)
        } else {
            queue = try DatabaseQueue()
        }
        try Self.migrator.migrate(queue)
    }

    public static var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1") { db in
            try db.create(table: "item") { t in
                t.primaryKey("id", .text)
                t.column("createdAt", .datetime).notNull()
                t.column("updatedAt", .datetime).notNull()
                t.column("deletedAt", .datetime)
                t.column("deviceId", .text).notNull()
                t.column("source", .text).notNull()
                t.column("kind", .text).notNull()
                t.column("title", .text).notNull()
                t.column("summary", .text).notNull()
                t.column("rawText", .text).notNull()
                t.column("language", .text)
                t.column("status", .text).notNull()
                t.column("contentHash", .text)
                t.column("duplicateOf", .text)
            }
            try db.create(table: "attachment") { t in
                t.primaryKey("id", .text)
                t.column("createdAt", .datetime).notNull()
                t.column("updatedAt", .datetime).notNull()
                t.column("deletedAt", .datetime)
                t.column("deviceId", .text).notNull()
                t.column("itemId", .text).notNull().indexed()
                t.column("localPath", .text).notNull()
                t.column("mime", .text).notNull()
                t.column("byteSize", .integer).notNull()
                t.column("sha256", .text).notNull()
                t.column("pageIndex", .integer).notNull()
                t.column("thumbnailPath", .text)
                t.column("remoteKey", .text)
            }
            try db.create(table: "extractedField") { t in
                t.primaryKey("id", .text)
                t.column("createdAt", .datetime).notNull()
                t.column("updatedAt", .datetime).notNull()
                t.column("deletedAt", .datetime)
                t.column("deviceId", .text).notNull()
                t.column("itemId", .text).notNull().indexed()
                t.column("key", .text).notNull()
                t.column("value", .text).notNull()
                t.column("valueType", .text).notNull()
                t.column("confidence", .double).notNull()
                t.column("origin", .text).notNull()
            }
            try db.create(table: "reminder") { t in
                t.primaryKey("id", .text)
                t.column("createdAt", .datetime).notNull()
                t.column("updatedAt", .datetime).notNull()
                t.column("deletedAt", .datetime)
                t.column("deviceId", .text).notNull()
                t.column("itemId", .text).indexed()
                t.column("title", .text).notNull()
                t.column("anchorFieldKey", .text)
                t.column("offsetSeconds", .integer)
                t.column("fireAt", .datetime)
                t.column("timeZoneId", .text).notNull()
                t.column("origin", .text).notNull()
                t.column("state", .text).notNull()
                t.column("notificationId", .text)
            }
            try db.create(table: "aiJob") { t in
                t.primaryKey("id", .text)
                t.column("createdAt", .datetime).notNull()
                t.column("updatedAt", .datetime).notNull()
                t.column("deletedAt", .datetime)
                t.column("deviceId", .text).notNull()
                t.column("itemId", .text).notNull().indexed()
                t.column("type", .text).notNull()
                t.column("state", .text).notNull()
                t.column("attempts", .integer).notNull()
                t.column("lastError", .text)
                t.column("nextAttemptAt", .datetime).notNull()
            }
            try db.create(table: "extractionRun") { t in
                t.primaryKey("id", .text)
                t.column("createdAt", .datetime).notNull()
                t.column("updatedAt", .datetime).notNull()
                t.column("deletedAt", .datetime)
                t.column("deviceId", .text).notNull()
                t.column("itemId", .text).notNull().indexed()
                t.column("model", .text).notNull()
                t.column("schemaVersion", .integer).notNull()
                t.column("tokensIn", .integer).notNull()
                t.column("tokensOut", .integer).notNull()
                t.column("costEstimate", .double).notNull()
            }
            try db.create(table: "tag") { t in
                t.primaryKey("id", .text)
                t.column("createdAt", .datetime).notNull()
                t.column("updatedAt", .datetime).notNull()
                t.column("deletedAt", .datetime)
                t.column("deviceId", .text).notNull()
                t.column("name", .text).notNull().unique()
            }
            try db.create(table: "itemTag") { t in
                t.primaryKey("id", .text)
                t.column("createdAt", .datetime).notNull()
                t.column("updatedAt", .datetime).notNull()
                t.column("deletedAt", .datetime)
                t.column("deviceId", .text).notNull()
                t.column("itemId", .text).notNull().indexed()
                t.column("tagId", .text).notNull().indexed()
            }
        }
        migrator.registerMigration("v2") { db in
            try db.execute(sql: """
                CREATE VIRTUAL TABLE itemSearch USING fts5(
                    itemId UNINDEXED,
                    title,
                    summary,
                    rawText,
                    fieldValues,
                    tokenize = 'unicode61 remove_diacritics 2'
                )
                """)
        }
        migrator.registerMigration("v3") { db in
            // Tag links keep who added them so AI re-extraction only replaces its own.
            try db.alter(table: "itemTag") { t in
                t.add(column: "origin", .text).notNull().defaults(to: FieldOrigin.ai.rawValue)
            }
            // Rebuild the FTS table with a tags column and re-index everything.
            try db.execute(sql: "DROP TABLE itemSearch")
            try db.execute(sql: """
                CREATE VIRTUAL TABLE itemSearch USING fts5(
                    itemId UNINDEXED,
                    title,
                    summary,
                    rawText,
                    fieldValues,
                    tags,
                    tokenize = 'unicode61 remove_diacritics 2'
                )
                """)
            for item in try Item.fetchAll(db) where item.deletedAt == nil {
                let fieldValues = try String.fetchAll(
                    db,
                    sql: "SELECT value FROM extractedField WHERE itemId = ? AND deletedAt IS NULL",
                    arguments: [item.id]
                ).joined(separator: " ")
                let tagNames = try String.fetchAll(
                    db,
                    sql: """
                        SELECT tag.name FROM tag
                        JOIN itemTag ON itemTag.tagId = tag.id
                        WHERE itemTag.itemId = ? AND itemTag.deletedAt IS NULL
                          AND tag.deletedAt IS NULL
                        """,
                    arguments: [item.id]
                ).joined(separator: " ")
                try db.execute(
                    sql: """
                        INSERT INTO itemSearch(itemId, title, summary, rawText, fieldValues, tags)
                        VALUES (?, ?, ?, ?, ?, ?)
                        """,
                    arguments: [
                        item.id,
                        SearchIndex.foldSearchText(item.title),
                        SearchIndex.foldSearchText(item.summary),
                        SearchIndex.foldSearchText(item.rawText),
                        SearchIndex.foldSearchText(fieldValues),
                        SearchIndex.foldSearchText(tagNames),
                    ]
                )
            }
        }
        migrator.registerMigration("v4") { db in
            // Per-row watermark: what the cloud already has.
            try db.create(table: "syncMeta") { t in
                t.column("tbl", .text).notNull()
                t.column("id", .text).notNull()
                t.column("syncedUpdatedAt", .double).notNull()
                t.primaryKey(["tbl", "id"])
            }
            // Pull cursor + misc sync bookkeeping.
            try db.create(table: "syncState") { t in
                t.column("key", .text).notNull().primaryKey()
                t.column("value", .text).notNull()
            }
        }
        migrator.registerMigration("v5") { db in
            try db.create(table: "itemVector") { t in
                t.primaryKey("id", .text)
                t.column("createdAt", .datetime).notNull()
                t.column("updatedAt", .datetime).notNull()
                t.column("deletedAt", .datetime)
                t.column("deviceId", .text).notNull()
                t.column("itemId", .text).notNull().indexed()
                t.column("idx", .integer).notNull()
                t.column("kind", .text).notNull()
                t.column("model", .text).notNull()
                t.column("dim", .integer).notNull()
                t.column("vec", .blob).notNull()
                t.uniqueKey(["itemId", "kind", "idx"])
            }
        }
        migrator.registerMigration("v6") { db in
            // Trigram mirror for CJK/kana/Thai substring queries.
            try db.execute(sql: """
                CREATE VIRTUAL TABLE itemSearchTri USING fts5(
                    itemId UNINDEXED,
                    text,
                    tokenize = 'trigram'
                )
                """)
            try db.execute(sql: """
                INSERT INTO itemSearchTri(itemId, text)
                SELECT itemId, title || ' ' || summary || ' ' || rawText
                       || ' ' || fieldValues || ' ' || tags
                FROM itemSearch
                """)
            // LRU query-embedding cache (hash → float16 blob).
            try db.create(table: "queryVectorCache") { t in
                t.primaryKey("hash", .text)
                t.column("createdAt", .datetime).notNull()
                t.column("vec", .blob).notNull()
            }
        }
        migrator.registerMigration("v7") { db in
            try db.create(table: "subscription") { t in
                t.primaryKey("id", .text)
                t.column("createdAt", .datetime).notNull()
                t.column("updatedAt", .datetime).notNull()
                t.column("deletedAt", .datetime)
                t.column("deviceId", .text).notNull()
                t.column("name", .text).notNull()
                t.column("amount", .text).notNull()
                t.column("currency", .text).notNull()
                t.column("cycle", .text).notNull()
                t.column("intervalCount", .integer).notNull().defaults(to: 1)
                t.column("anchorDay", .integer).notNull().defaults(to: 1)
                t.column("nextRenewal", .datetime).notNull()
                t.column("trialEndsAt", .datetime)
                t.column("remindDaysBefore", .integer).notNull().defaults(to: 3)
                t.column("remindHour", .integer).notNull().defaults(to: 9)
                t.column("notes", .text).notNull().defaults(to: "")
                t.column("status", .text).notNull()
                t.column("itemId", .text)
            }
        }
        migrator.registerMigration("v8") { db in
            // Remote ids that lost a UNIQUE natural-key merge to a local row
            // (e.g. a same-named tag created on another device). Records that
            // reference the remote id are rewritten to the local winner on
            // apply so cross-device duplicates converge instead of dropping.
            try db.create(table: "syncAlias") { t in
                t.primaryKey(["tbl", "remoteId"])
                t.column("tbl", .text).notNull()
                t.column("remoteId", .text).notNull()
                t.column("localId", .text).notNull()
            }
        }
        return migrator
    }
}
