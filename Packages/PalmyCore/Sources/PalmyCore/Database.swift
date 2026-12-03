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
        return migrator
    }
}
