import Foundation
import GRDB

public struct SearchQuery: Sendable {
    public var keywords: String
    public var kind: ItemKind?
    /// Filters on the item's effective date: first present of dueDate,
    /// issuedAt, flightAt (local date part), else createdAt.
    public var dateRange: ClosedRange<Date>?
    /// AND filter — item must carry every tag.
    public var tags: [String]
    public var fieldEquals: [String: String]

    public init(keywords: String = "", kind: ItemKind? = nil,
                dateRange: ClosedRange<Date>? = nil, tags: [String] = [],
                fieldEquals: [String: String] = [:]) {
        self.keywords = keywords
        self.kind = kind
        self.dateRange = dateRange
        self.tags = tags
        self.fieldEquals = fieldEquals
    }
}

public struct SearchIndex: Sendable {
    let db: PalmyDatabase

    public init(db: PalmyDatabase) {
        self.db = db
    }

    public func search(_ q: SearchQuery) throws -> [Item] {
        try db.queue.read { db in
            var sql = "SELECT item.* FROM item"
            var conditions: [String] = ["item.deletedAt IS NULL"]
            var arguments = StatementArguments()

            let keywords = q.keywords.trimmingCharacters(in: .whitespacesAndNewlines)
            if !keywords.isEmpty {
                sql += " JOIN itemSearch ON itemSearch.itemId = item.id"
                conditions.append("itemSearch MATCH ?")
                arguments += [SearchIndex.ftsPattern(for: keywords)]
            }
            if let kind = q.kind {
                conditions.append("item.kind = ?")
                arguments += [kind.rawValue]
            }
            if let range = q.dateRange {
                // Effective date = first present of dueDate/issuedAt/flightAt
                // (local date part), else createdAt.
                conditions.append("""
                    date(COALESCE(
                        (SELECT ef.value FROM extractedField ef
                          WHERE ef.itemId = item.id AND ef.deletedAt IS NULL
                            AND ef.key = 'dueDate' LIMIT 1),
                        (SELECT ef.value FROM extractedField ef
                          WHERE ef.itemId = item.id AND ef.deletedAt IS NULL
                            AND ef.key = 'issuedAt' LIMIT 1),
                        (SELECT ef.value FROM extractedField ef
                          WHERE ef.itemId = item.id AND ef.deletedAt IS NULL
                            AND ef.key = 'flightAt' LIMIT 1),
                        item.createdAt)) BETWEEN date(?) AND date(?)
                    """)
                let f = DateFormatter()
                f.locale = Locale(identifier: "en_US_POSIX")
                f.dateFormat = "yyyy-MM-dd"
                arguments += [f.string(from: range.lowerBound), f.string(from: range.upperBound)]
            }
            for tag in q.tags {
                conditions.append("""
                    EXISTS (SELECT 1 FROM itemTag it JOIN tag t ON t.id = it.tagId
                            WHERE it.itemId = item.id AND it.deletedAt IS NULL
                              AND t.deletedAt IS NULL AND t.name = ?)
                    """)
                arguments += [tag.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()]
            }
            for (key, value) in q.fieldEquals.sorted(by: { $0.key < $1.key }) {
                conditions.append("""
                    EXISTS (SELECT 1 FROM extractedField ef
                            WHERE ef.itemId = item.id AND ef.deletedAt IS NULL
                              AND ef.key = ? AND ef.value = ?)
                    """)
                arguments += [key, value]
            }
            sql += " WHERE " + conditions.joined(separator: " AND ")
            sql += " ORDER BY item.createdAt DESC"
            return try Item.fetchAll(db, sql: sql, arguments: arguments)
        }
    }

    /// `unicode61 remove_diacritics` does not fold `đ` (U+0111) — it is a
    /// distinct letter, not d+diacritic — so fold it before indexing/querying.
    public static func foldSearchText(_ s: String) -> String {
        s.replacingOccurrences(of: "đ", with: "d")
            .replacingOccurrences(of: "Đ", with: "D")
    }

    static func ftsPattern(for keywords: String) -> String {
        foldSearchText(keywords)
            .split(whereSeparator: { $0.isWhitespace })
            .map { "\"\($0.replacingOccurrences(of: "\"", with: ""))\"*" }
            .joined(separator: " ")
    }
}
