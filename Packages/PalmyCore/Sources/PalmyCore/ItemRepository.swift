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
            var item = item
            if item.source == .meeting,
               let title = try ExtractedField.filter(Column("itemId") == item.id
                                                     && Column("key") == MeetingItem.editedTitleKey
                                                     && Column("deletedAt") == nil)
                   .order(Column("updatedAt").desc).fetchOne(db)?.value {
                item.title = title
            }
            try item.update(db)
            try updateSearchIndex(itemId: item.id, db: db)
        }
    }

    public func renameMeeting(id: UUID, title: String, now: Date) throws {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        try db.queue.write { db in
            guard var item = try Item.fetchOne(db, key: id),
                  item.source == .meeting, item.deletedAt == nil else { return }
            let fields = ExtractedField.filter(Column("itemId") == id
                                               && Column("key") == MeetingItem.editedTitleKey
                                               && Column("deletedAt") == nil)
                .order(Column("updatedAt").desc)
            var field = try fields.fetchOne(db)
                ?? ExtractedField(id: UUID(), createdAt: now, updatedAt: now, deletedAt: nil,
                                  deviceId: item.deviceId, itemId: id,
                                  key: MeetingItem.editedTitleKey, value: title,
                                  valueType: .text, confidence: 1, origin: .user)
            field.value = title
            field.updatedAt = now
            try field.save(db)
            item.title = title
            item.updatedAt = now
            try item.update(db)
            try updateSearchIndex(itemId: id, db: db)
        }
    }

    public func replaceMeetingTranscript(itemId: UUID, original: String,
                                         transcript: String, now: Date) throws -> Bool {
        try db.queue.write { db in
            guard var item = try Item.fetchOne(db, key: itemId),
                  item.deletedAt == nil, item.source == .meeting, item.rawText == original
            else { return false }
            item.rawText = transcript
            item.summary = ""
            item.status = .captured
            item.updatedAt = now
            try item.update(db)
            try ExtractedField
                .filter(Column("itemId") == itemId
                        && (Column("origin") == FieldOrigin.ai.rawValue
                            || (Column("key").like("summary.%") && Column("key") != "summary.style")))
                .deleteAll(db)
            try updateSearchIndex(itemId: itemId, db: db)
            return true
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
                .filter(sql: "itemId = ? AND key != ? AND key NOT GLOB ?",
                        arguments: [itemId, MeetingItem.editedTitleKey, PhotoLocation.fieldPrefix + "*"])
                .deleteAll(db)
            for field in fields where field.key != MeetingItem.editedTitleKey && !PhotoLocation.isLocationKey(field.key) {
                try field.insert(db)
            }
            try updateSearchIndex(itemId: itemId, db: db)
        }
    }

    func insertPhotoLocations(itemId: UUID, _ fields: [ExtractedField]) throws {
        try db.queue.write { db in
            for field in fields where field.itemId == itemId && PhotoLocation(field: field) != nil {
                try field.insert(db)
            }
            try updateSearchIndex(itemId: itemId, db: db)
        }
    }

    func updatePhotoAddress(_ previous: ExtractedField, address: String, now: Date) throws {
        let clean = address.components(separatedBy: .newlines).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        try db.queue.write { db in
            guard var current = try ExtractedField.fetchOne(db, key: previous.id),
                  let location = PhotoLocation(field: current), location.address == nil,
                  current.value == previous.value,
                  let item = try Item.fetchOne(db, key: current.itemId), item.deletedAt == nil else { return }
            current.value = "\(location.coordinates)\n\(clean.prefix(240))"
            current.updatedAt = now
            try current.update(db)
            try updateSearchIndex(itemId: current.itemId, db: db)
        }
    }

    public func removePhotoLocations(itemId: UUID, now: Date) throws {
        try db.queue.write { db in
            try db.execute(sql: "UPDATE extractedField SET deletedAt = ?, updatedAt = ? WHERE itemId = ? AND deletedAt IS NULL AND key GLOB ?",
                           arguments: [now, now, itemId, PhotoLocation.fieldPrefix + "*"])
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

    /// Replace an item's vector set (bge-m3, float16-packed). An empty list
    /// clears existing rows — used when an extract returned no vectors.
    public func setItemVectors(itemId: UUID, vectors: [ExtractionVector],
                             model: String, deviceId: String, now: Date) throws {
        try db.queue.write { d in
            try ItemVector
                .filter(Column("itemId") == itemId)
                .deleteAll(d)
            for v in vectors {
                let row = ItemVector(
                    id: UUID(), createdAt: now, updatedAt: now, deletedAt: nil,
                    deviceId: deviceId, itemId: itemId, idx: v.index,
                    kind: v.kind, model: model, vec: ItemVector.pack(v.values))
                try row.insert(d)
            }
            VectorIndex.writeGeneration.bump()
        }
    }

    public func itemVectors(itemId: UUID) throws -> [ItemVector] {
        try db.queue.read { d in
            try ItemVector
                .filter(Column("itemId") == itemId && Column("deletedAt") == nil)
                .order(Column("idx"))
                .fetchAll(d)
        }
    }

    /// Items needing an extract backfill: no stored vectors, or an old-format
    /// summary. Skips user-edited text bodies — the 20/day cap is applied by
    /// the caller.
    public func itemsNeedingBackfill(limit: Int) throws -> [Item] {
        try db.queue.read { d in
            let userEditedIds = Set(try ExtractedField
                .filter(Column("key") == "userEdited" && Column("deletedAt") == nil)
                .fetchAll(d).map(\.itemId))
            let vectoredIds = Set(try ItemVector
                .filter(Column("deletedAt") == nil)
                .fetchAll(d).map(\.itemId))
            return try Item
                .filter(Column("deletedAt") == nil)
                .filter(Column("status") == ItemStatus.ready.rawValue
                        || Column("status") == ItemStatus.needsReview.rawValue)
                .fetchAll(d)
                .filter { !userEditedIds.contains($0.id) && !vectoredIds.contains($0.id) && !$0.rawText.isEmpty }
                .prefix(limit)
                .map { $0 }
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

    public func meetingItems() throws -> [Item] {
        try db.queue.read { d in
            try Item.filter(Column("deletedAt") == nil && Column("kind") == ItemKind.meeting.rawValue)
                .order(Column("createdAt").desc)
                .fetchAll(d)
        }
    }

    public func reminder(id: UUID) throws -> Reminder? {
        try db.queue.read { d in
            try Reminder
                .filter(Column("id") == id && Column("deletedAt") == nil)
                .fetchOne(d)
        }
    }

    /// All live reminders, soonest first — nil fireAt sorts last.
    public func reminders(limit: Int = 48) throws -> [Reminder] {
        try db.queue.read { d in
            try Reminder
                .filter(Column("deletedAt") == nil)
                .order(Column("fireAt").ascNullsLast)
                .limit(limit)
                .fetchAll(d)
        }
    }

    public func saveReminder(_ r: Reminder) throws {
        try db.queue.write { d in
            var x = r
            x.updatedAt = Date()
            try x.save(d)
        }
    }

    public func markBillPaid(id: UUID, now: Date, timeZone: TimeZone = .current) throws {
        try db.queue.write { d in
            guard let item = try Item.fetchOne(d, key: id), item.deletedAt == nil, item.kind == .bill else { return }
            let existing = try ExtractedField.filter(Column("itemId") == id && Column("deletedAt") == nil
                                                     && Column("key") == "paidAt").fetchOne(d)
            if existing == nil {
                let formatter = DateFormatter()
                formatter.calendar = Calendar(identifier: .gregorian)
                formatter.locale = Locale(identifier: "en_US_POSIX")
                formatter.timeZone = timeZone
                formatter.dateFormat = "yyyy-MM-dd"
                let field = ExtractedField(id: UUID(), createdAt: now, updatedAt: now, deletedAt: nil,
                                           deviceId: item.deviceId, itemId: id, key: "paidAt",
                                           value: formatter.string(from: now), valueType: .date, confidence: 1, origin: .user)
                try field.insert(d)
            }
            let reminders = try Reminder.filter(Column("itemId") == id && Column("deletedAt") == nil
                                                 && Column("anchorFieldKey") == "dueDate").fetchAll(d)
            for var reminder in reminders where [.scheduled, .fired, .suggested].contains(reminder.state) {
                reminder.state = .done
                reminder.updatedAt = now
                try reminder.update(d)
            }
            try updateSearchIndex(itemId: id, db: d)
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

    /// Soft-delete an item together with its fields, tags, attachments,
    /// vectors and reminders. Returns the tombstone timestamp — pass it to
    /// `restore` to undo.
    @discardableResult
    public func softDeleteCascade(id: UUID, now: Date = Date()) throws -> Date {
        try db.queue.write { db in
            if var item = try Item.fetchOne(db, key: id) {
                item.deletedAt = now
                try item.update(db)
            }
            var reminders = try Reminder
                .filter(Column("itemId") == id && Column("deletedAt") == nil)
                .fetchAll(db)
            for i in reminders.indices {
                reminders[i].deletedAt = now
                try reminders[i].update(db)
            }
            var attachments = try Attachment
                .filter(Column("itemId") == id && Column("deletedAt") == nil)
                .fetchAll(db)
            for i in attachments.indices {
                attachments[i].deletedAt = now
                try attachments[i].update(db)
            }
            var fields = try ExtractedField
                .filter(Column("itemId") == id && Column("deletedAt") == nil)
                .fetchAll(db)
            for i in fields.indices {
                fields[i].deletedAt = now
                try fields[i].update(db)
            }
            var links = try ItemTag
                .filter(Column("itemId") == id && Column("deletedAt") == nil)
                .fetchAll(db)
            for i in links.indices {
                links[i].deletedAt = now
                try links[i].update(db)
            }
            var vectors = try ItemVector
                .filter(Column("itemId") == id && Column("deletedAt") == nil)
                .fetchAll(db)
            for i in vectors.indices {
                vectors[i].deletedAt = now
                try vectors[i].update(db)
            }
            try db.execute(sql: "DELETE FROM itemSearch WHERE itemId = ?", arguments: [id])
            return try Date.fetchOne(db, sql: "SELECT deletedAt FROM item WHERE id = ?", arguments: [id]) ?? now
        }
    }

    /// Undo of `softDeleteCascade` — restores the item and the rows it
    /// tombstoned at `deletedSince`. Restored rows get a fresh updatedAt so
    /// sync re-pushes them over any tombstone that already left the device.
    public func restore(id: UUID, deletedSince: Date, now: Date = Date()) throws {
        try db.queue.write { db in
            if var item = try Item.fetchOne(db, key: id) {
                item.deletedAt = nil
                item.updatedAt = now
                try item.update(db)
            }
            var reminders = try Reminder
                .filter(Column("itemId") == id && Column("deletedAt") != nil)
                .fetchAll(db)
            for i in reminders.indices where reminders[i].deletedAt! >= deletedSince {
                reminders[i].deletedAt = nil
                reminders[i].updatedAt = now
                try reminders[i].update(db)
            }
            var attachments = try Attachment
                .filter(Column("itemId") == id && Column("deletedAt") != nil)
                .fetchAll(db)
            for i in attachments.indices where attachments[i].deletedAt! >= deletedSince {
                attachments[i].deletedAt = nil
                attachments[i].updatedAt = now
                try attachments[i].update(db)
            }
            var fields = try ExtractedField
                .filter(Column("itemId") == id && Column("deletedAt") != nil)
                .fetchAll(db)
            for i in fields.indices where fields[i].deletedAt! >= deletedSince {
                fields[i].deletedAt = nil
                fields[i].updatedAt = now
                try fields[i].update(db)
            }
            var links = try ItemTag
                .filter(Column("itemId") == id && Column("deletedAt") != nil)
                .fetchAll(db)
            for i in links.indices where links[i].deletedAt! >= deletedSince {
                links[i].deletedAt = nil
                links[i].updatedAt = now
                try links[i].update(db)
            }
            var vectors = try ItemVector
                .filter(Column("itemId") == id && Column("deletedAt") != nil)
                .fetchAll(db)
            for i in vectors.indices where vectors[i].deletedAt! >= deletedSince {
                vectors[i].deletedAt = nil
                vectors[i].updatedAt = now
                try vectors[i].update(db)
            }
            try updateSearchIndex(itemId: id, db: db)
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

    /// Item's live tag links with the tag — for the detail Tags row (origin
    /// matters: AI suggestions vs user tags).
    public func itemTagLinks(itemId: UUID) throws -> [(link: ItemTag, tag: Tag)] {
        try db.queue.read { db in
            let links = try ItemTag
                .filter(Column("itemId") == itemId && Column("deletedAt") == nil)
                .fetchAll(db)
            var out: [(ItemTag, Tag)] = []
            for link in links {
                if let tag = try Tag.fetchOne(db, key: link.tagId), tag.deletedAt == nil {
                    out.append((link, tag))
                }
            }
            return out.sorted { $0.1.name < $1.1.name }
        }
    }

    /// User accepted an AI-suggested tag — it becomes a user tag.
    public func keepTag(itemId: UUID, tagId: UUID, now: Date = Date()) throws {
        try db.queue.write { db in
            if var link = try ItemTag
                .filter(Column("itemId") == itemId && Column("tagId") == tagId
                        && Column("deletedAt") == nil)
                .fetchOne(db) {
                link.origin = .user
                link.updatedAt = now
                try link.update(db)
            }
        }
    }

    /// User dismissed an AI suggestion — the link is soft-deleted and the tag
    /// name is remembered in the item's `dismissedTags` field so re-extraction
    /// won't bring it back.
    public func dismissTag(itemId: UUID, tagId: UUID, name: String,
                           deviceId: String, now: Date = Date()) throws {
        try removeTag(itemId: itemId, tagId: tagId, now: now)
        let existing = (try fields(itemId: itemId))
            .first { $0.key == "dismissedTags" }
        var names = Set((existing?.value ?? "")
            .split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() })
        names.insert(name.lowercased())
        var f = existing ?? ExtractedField(
            id: UUID(), createdAt: now, updatedAt: now, deletedAt: nil,
            deviceId: deviceId, itemId: itemId, key: "dismissedTags",
            value: "", valueType: .text, confidence: 1, origin: .user)
        f.value = names.sorted().joined(separator: ",")
        f.updatedAt = now
        if existing != nil {
            var all = try fields(itemId: itemId)
            if let i = all.firstIndex(where: { $0.id == f.id }) { all[i] = f }
            try setFields(itemId: itemId, all)
        } else {
            try setFields(itemId: itemId, fields(itemId: itemId) + [f])
        }
    }

    /// Rename a tag; if a tag with the new name exists, merge all links into
    /// it and retire the old tag.
    public func renameTag(tagId: UUID, to newName: String,
                          deviceId: String, now: Date = Date()) throws {
        let normalized = newName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalized.isEmpty else { return }
        try db.queue.write { db in
            guard var tag = try Tag.fetchOne(db, key: tagId) else { return }
            if var existing = try Tag
                .filter(Column("name") == normalized && Column("deletedAt") == nil)
                .fetchOne(db), existing.id != tagId {
                // Merge: move live links to the existing tag.
                var links = try ItemTag
                    .filter(Column("tagId") == tagId && Column("deletedAt") == nil)
                    .fetchAll(db)
                for i in links.indices {
                    let dup = try ItemTag
                        .filter(Column("itemId") == links[i].itemId
                                && Column("tagId") == existing.id
                                && Column("deletedAt") == nil)
                        .fetchOne(db) != nil
                    if dup {
                        links[i].deletedAt = now
                    } else {
                        links[i].tagId = existing.id
                    }
                    links[i].updatedAt = now
                    try links[i].update(db)
                    try updateSearchIndex(itemId: links[i].itemId, db: db)
                }
                existing.updatedAt = now
                try existing.update(db)
                tag.deletedAt = now
                tag.updatedAt = now
                try tag.update(db)
            } else {
                tag.name = normalized
                tag.updatedAt = now
                try tag.update(db)
                let ids = try UUID.fetchAll(db, sql: """
                    SELECT itemId FROM itemTag WHERE tagId = ? AND deletedAt IS NULL
                    """, arguments: [tagId])
                for id in ids { try updateSearchIndex(itemId: id, db: db) }
            }
        }
    }

    /// Remove a tag from every item and retire it.
    public func deleteTag(tagId: UUID, now: Date = Date()) throws {
        try db.queue.write { db in
            var links = try ItemTag
                .filter(Column("tagId") == tagId && Column("deletedAt") == nil)
                .fetchAll(db)
            for i in links.indices {
                links[i].deletedAt = now
                links[i].updatedAt = now
                try links[i].update(db)
                try updateSearchIndex(itemId: links[i].itemId, db: db)
            }
            if var tag = try Tag.fetchOne(db, key: tagId) {
                tag.deletedAt = now
                tag.updatedAt = now
                try tag.update(db)
            }
        }
    }

    /// Live tags with use counts, ordered by use — for the All-tags manager.
    public func tagsWithCounts() throws -> [(tag: Tag, count: Int)] {
        try db.queue.read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT tag.id, tag.name, COUNT(itemTag.id) AS uses FROM tag
                JOIN itemTag ON itemTag.tagId = tag.id
                WHERE itemTag.deletedAt IS NULL AND tag.deletedAt IS NULL
                GROUP BY tag.id
                ORDER BY uses DESC, tag.name
                """)
            var out: [(Tag, Int)] = []
            for r in rows {
                let id: UUID = r["id"]
                let count: Int = r["uses"]
                if let tag = try Tag.fetchOne(db, key: id) {
                    out.append((tag, count))
                }
            }
            return out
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

    /// In-transaction variant — SyncEngine applies pull pages in one write.
    func reindex(itemId: UUID, in d: GRDB.Database) throws {
        try updateSearchIndex(itemId: itemId, db: d)
    }

    private func updateSearchIndex(itemId: UUID, db: GRDB.Database) throws {
        try db.execute(sql: "DELETE FROM itemSearch WHERE itemId = ?", arguments: [itemId])
        try db.execute(sql: "DELETE FROM itemSearchTri WHERE itemId = ?", arguments: [itemId])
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
        try db.execute(
            sql: "INSERT INTO itemSearchTri(itemId, text) VALUES (?, ?)",
            arguments: [
                itemId,
                SearchIndex.foldSearchText(
                    [item.title, item.summary, item.rawText, fieldValues, tagNames]
                        .joined(separator: " ")),
            ]
        )
    }

    // MARK: - subscriptions

    public func subscriptions(includeCancelled: Bool = true) throws -> [Subscription] {
        try db.queue.read { d in
            try Subscription.filter(Column("deletedAt") == nil)
                .order(Column("nextRenewal")).fetchAll(d)
        }
    }

    public func save(_ sub: Subscription) throws {
        try db.queue.write { d in try sub.save(d) }
    }

    public func softDeleteSubscription(id: UUID, now: Date) throws {
        try db.queue.write { d in
            if var s = try Subscription.fetchOne(d, key: id) {
                s.deletedAt = now; s.updatedAt = now
                try s.update(d)
            }
            // drop its reminder rows
            try Reminder
                .filter(Column("deletedAt") == nil
                        && Column("anchorFieldKey") == "sub:" + id.uuidString)
                .deleteAll(d)
        }
    }

    /// Auto-advance past renewals on launch/foreground; returns true if any
    /// changed (callers reschedule notifications).
    @discardableResult
    public func advanceSubscriptions(now: Date, calendar: Calendar = .current) throws -> Bool {
        let subs = try subscriptions()
        var changed = false
        for s in subs {
            if let advanced = SubscriptionLogic.advancePast(s, now: now, calendar: calendar) {
                var a = advanced
                a.updatedAt = now
                try save(a)
                changed = true
            }
        }
        return changed
    }

    /// Materialize reminder rows for every active subscription — they ride
    /// the existing planner/notification/Home-Up-next path. Rows are tagged
    /// anchorFieldKey="sub:<id>" so they can be rebuilt on change.
    public func syncSubscriptionReminders(now: Date, deviceId: String,
                                          calendar: Calendar = .current) throws {
        try db.queue.write { d in
            let existing = try Reminder
                .filter(Column("anchorFieldKey").like("sub:%"))
                .fetchAll(d)
            var kept: Set<UUID> = []
            for s in try Subscription.filter(Column("deletedAt") == nil
                                             && Column("status") == "active").fetchAll(d) {
                var dates = Set<Date>()
                for (fireAt, kind) in SubscriptionLogic.reminderDates(s, now: .distantPast, calendar: calendar)
                    .sorted(by: { ($0.fireAt, $0.kind) < ($1.fireAt, $1.kind) }) where dates.insert(fireAt).inserted {
                    let anchor = "sub:" + s.id.uuidString
                    let id = "\(anchor):\(Int(fireAt.timeIntervalSince1970)):\(kind)"
                    if var row = existing.first(where: {
                        !kept.contains($0.id) && ($0.notificationId == id
                            || ($0.deletedAt == nil && $0.notificationId == nil && $0.anchorFieldKey == anchor && $0.fireAt == fireAt))
                    }) {
                        kept.insert(row.id)
                        if row.deletedAt == nil && (row.title != s.name || row.notificationId != id) {
                            row.title = s.name
                            row.notificationId = id
                            row.updatedAt = now
                            try row.update(d)
                        }
                        continue
                    }
                    guard fireAt > now else { continue }
                    // Deterministic id from notificationId: a second device
                    // materializing the same renewal lands on the same row,
                    // so sync converges instead of duplicating reminders.
                    var r = Reminder(id: Self.deterministicUUID(id), createdAt: now,
                                     updatedAt: now, deletedAt: nil,
                                     deviceId: deviceId, itemId: s.itemId,
                                     title: s.name, anchorFieldKey: anchor,
                                     offsetSeconds: nil, fireAt: fireAt,
                                     timeZoneId: calendar.timeZone.identifier,
                                     origin: .suggested, state: .scheduled, notificationId: id)
                    try r.insert(d)
                }
            }
            for var row in existing where row.deletedAt == nil && !kept.contains(row.id) {
                row.deletedAt = now
                row.updatedAt = now
                try row.update(d)
            }
        }
    }

    /// All live vectors for the in-memory VectorIndex.
    public func allItemVectors() throws -> [ItemVector] {
        try db.queue.read { d in
            try ItemVector.filter(Column("deletedAt") == nil)
                .order(Column("itemId"), Column("idx"))
                .fetchAll(d)
        }
    }

    /// UUIDv5-style id derived from a string — same input everywhere, so
    /// rows materialized independently on each device share one id and
    /// merge under sync instead of duplicating.
    static func deterministicUUID(_ s: String) -> UUID {
        var hex = Array(CaptureService.sha256Hex(Data(s.utf8)).prefix(32))
        hex[12] = "5"                                        // version 5
        let v = Int(String(hex[16]), radix: 16) ?? 0
        hex[16] = Array(String(8 + (v & 3), radix: 16))[0]   // variant 10xx
        let h = String(hex)
        return UUID(uuidString:
            "\(h.prefix(8))-\(h.dropFirst(8).prefix(4))-" +
            "\(h.dropFirst(12).prefix(4))-\(h.dropFirst(16).prefix(4))-" +
            "\(h.dropFirst(20))")!
    }
}
