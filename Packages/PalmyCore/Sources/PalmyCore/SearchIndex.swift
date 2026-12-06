import Foundation
import GRDB

public struct SearchQuery: Sendable {
    public var keywords: String
    public var kind: ItemKind?
    /// Multi-kind filter (`item.kind IN …`) — applied in addition to `kind`.
    public var kinds: [ItemKind]
    /// Filters on the item's effective date: first present of dueDate,
    /// issuedAt, flightAt (local date part), else createdAt.
    public var dateRange: ClosedRange<Date>?
    /// AND filter — item must carry every tag.
    public var tags: [String]
    public var fieldEquals: [String: String]
    /// Server declined the request as not-a-search (chit-chat, general
    /// questions): Ask shows the "only searches what you've saved" reply.
    public var offTopic: Bool

    public init(keywords: String = "", kind: ItemKind? = nil,
                kinds: [ItemKind] = [],
                dateRange: ClosedRange<Date>? = nil, tags: [String] = [],
                fieldEquals: [String: String] = [:], offTopic: Bool = false) {
        self.keywords = keywords
        self.kind = kind
        self.kinds = kinds
        self.dateRange = dateRange
        self.tags = tags
        self.fieldEquals = fieldEquals
        self.offTopic = offTopic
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
                if SearchIndex.needsTrigram(keywords) {
                    // unicode61 can't tokenise CJK/kana/Thai substrings —
                    // the trigram mirror table answers those queries.
                    sql += " JOIN itemSearchTri ON itemSearchTri.itemId = item.id"
                    conditions.append("itemSearchTri MATCH ?")
                    arguments += [SearchIndex.trigramPattern(for: keywords)]
                } else {
                    sql += " JOIN itemSearch ON itemSearch.itemId = item.id"
                    conditions.append("itemSearch MATCH ?")
                    arguments += [SearchIndex.ftsPattern(for: keywords)]
                }
            }
            if let kind = q.kind {
                conditions.append("item.kind = ?")
                arguments += [kind.rawValue]
            }
            if !q.kinds.isEmpty {
                conditions.append(
                    "item.kind IN (\(q.kinds.map { _ in "?" }.joined(separator: ",")))")
                for k in q.kinds { arguments += [k.rawValue] }
            }
            if let range = q.dateRange {
                // Effective date = first present of dueDate/issuedAt/flightAt
                // (local date part), else createdAt. dueDate/issuedAt are
                // date-only "yyyy-MM-dd" values (compare as-is); flightAt is
                // ISO8601 with an offset and item.createdAt is GRDB UTC text —
                // both need 'localtime' to land on the device-local day.
                conditions.append("""
                    COALESCE(
                        (SELECT substr(ef.value, 1, 10) FROM extractedField ef
                          WHERE ef.itemId = item.id AND ef.deletedAt IS NULL
                            AND ef.key = 'dueDate' LIMIT 1),
                        (SELECT substr(ef.value, 1, 10) FROM extractedField ef
                          WHERE ef.itemId = item.id AND ef.deletedAt IS NULL
                            AND ef.key = 'issuedAt' LIMIT 1),
                        (SELECT date(ef.value, 'localtime') FROM extractedField ef
                          WHERE ef.itemId = item.id AND ef.deletedAt IS NULL
                            AND ef.key = 'flightAt' LIMIT 1),
                        date(item.createdAt, 'localtime')) BETWEEN date(?) AND date(?)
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

    /// True when the query (≥3 chars) contains scripts the unicode61
    /// tokenizer can't substring-match: Japanese kana, CJK, Thai, Hangul.
    public static func needsTrigram(_ query: String) -> Bool {
        let t = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.count >= 3 else { return false }
        return t.unicodeScalars.contains { s in
            switch s.value {
            case 0x3040...0x30FF,          // kana
                 0x4E00...0x9FFF,          // CJK unified
                 0x3400...0x4DBF,          // CJK extension A
                 0x0E00...0x0E7F,          // Thai
                 0xAC00...0xD7AF:          // Hangul syllables
                return true
            default:
                return false
            }
        }
    }

    /// Trigram FTS does substring matching on the whole phrase — one quoted
    /// token, no per-word prefix operators.
    static func trigramPattern(for keywords: String) -> String {
        "\"" + foldSearchText(keywords).replacingOccurrences(of: "\"", with: "") + "\""
    }

    static func ftsPattern(for keywords: String) -> String {
        foldSearchText(keywords)
            .split(whereSeparator: { $0.isWhitespace })
            .map { "\"\($0.replacingOccurrences(of: "\"", with: ""))\"*" }
            .joined(separator: " ")
    }
}
