import Accelerate
import Foundation
import GRDB

/// Query-side embeddings through `POST /v1/embed` on the proxy.
public protocol EmbeddingProvider: Sendable {
    func embed(_ texts: [String], purpose: String) async throws -> [[Float]]
}

/// In-memory cosine index over every stored itemVector. bge-m3 vectors are
/// unit-normalised, so the dot product IS the cosine — one vDSP call per row.
public actor VectorIndex {
    /// bge-m3 score floor for "Related by meaning" hits.
    public static let defaultThreshold: Float = 0.50

    private var matrix: [Float] = []   // row-major, one row per stored vector
    private var rowItems: [UUID] = []
    public private(set) var dims = 0

    public init() {}

    /// Bumped on every itemVector write (pull apply or local re-embed) so the
    /// in-memory index reloads only when actually stale.
    public static let writeGeneration = VectorWriteGeneration()

    public final class VectorWriteGeneration: @unchecked Sendable {
        private var lock = NSLock()
        private var value = 0
        public func bump() { lock.lock(); value += 1; lock.unlock() }
        public var current: Int { lock.lock(); defer { lock.unlock() }; return value }
    }

    private var loadedGeneration = -1

    /// True when itemVector rows changed since the last `reload` — callers
    /// can skip an expensive re-read when false.
    public var isStale: Bool {
        loadedGeneration != Self.writeGeneration.current
    }

    /// Replace the index from live itemVector rows.
    public func reload(repo: ItemRepository) async throws {
        let rows = try repo.allItemVectors()
        var flat: [Float] = []
        var items: [UUID] = []
        var d = 0
        for row in rows {
            let floats = row.floats()
            if d == 0 { d = floats.count }
            guard floats.count == d else { continue }
            flat.append(contentsOf: floats)
            items.append(row.itemId)
        }
        matrix = flat
        rowItems = items
        dims = d
        loadedGeneration = Self.writeGeneration.current
    }

    public var isEmpty: Bool { rowItems.isEmpty }

    /// Best score per item (max over its vectors), ≥ threshold, sorted desc.
    public func query(_ qv: [Float], threshold: Float = defaultThreshold) -> [(itemId: UUID, score: Float)] {
        guard dims > 0, qv.count == dims else { return [] }
        var best: [UUID: Float] = [:]
        matrix.withUnsafeBufferPointer { buf in
            guard let base = buf.baseAddress else { return }
            qv.withUnsafeBufferPointer { qb in
                for (row, itemId) in rowItems.enumerated() {
                    var dot: Float = 0
                    vDSP_dotpr(base + row * dims, 1, qb.baseAddress!, 1, &dot, vDSP_Length(dims))
                    if dot >= threshold && dot > (best[itemId] ?? 0) {
                        best[itemId] = dot
                    }
                }
            }
        }
        return best.sorted { $0.value > $1.value }
            .map { (itemId: $0.key, score: $0.value) }
    }
}

/// Local LRU cache of query embeddings — a hit means zero network calls.
/// Backed by the `queryVectorCache` table, at most `maxEntries` rows.
public struct QueryVectorCache: Sendable {
    public static let maxEntries = 500

    let db: PalmyDatabase
    public init(db: PalmyDatabase) { self.db = db }

    /// Stable key: folded, lowercased, diacritic-free, whitespace-collapsed.
    public static func normalize(_ query: String) -> String {
        SearchIndex.foldSearchText(query)
            .folding(options: [.diacriticInsensitive, .caseInsensitive],
                     locale: nil)
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
    }

    public func vector(for query: String) throws -> [Float]? {
        let hash = Self.normalize(query)
        guard !hash.isEmpty else { return nil }
        return try db.queue.read { d in
            guard let blob = try Data.fetchOne(
                d, sql: "SELECT vec FROM queryVectorCache WHERE hash = ?",
                arguments: [hash]) else { return nil }
            return blob.withUnsafeBytes { raw in
                raw.bindMemory(to: UInt16.self).map { Float(Float16(bitPattern: $0)) }
            }
        }
    }

    public func store(_ query: String, vector: [Float], now: Date = Date()) throws {
        let hash = Self.normalize(query)
        guard !hash.isEmpty, !vector.isEmpty else { return }
        var blob = Data()
        for v in vector {
            var bits = Float16(v).bitPattern
            withUnsafeBytes(of: &bits) { blob.append(contentsOf: $0) }
        }
        try db.queue.write { d in
            try d.execute(
                sql: "INSERT OR REPLACE INTO queryVectorCache(hash, vec, createdAt) VALUES (?, ?, ?)",
                arguments: [hash, blob, now])
            // LRU: drop the oldest rows beyond the cap.
            try d.execute(sql: """
                DELETE FROM queryVectorCache WHERE hash NOT IN (
                    SELECT hash FROM queryVectorCache ORDER BY createdAt DESC LIMIT ?)
                """, arguments: [Self.maxEntries])
        }
    }
}
