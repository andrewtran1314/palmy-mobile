import XCTest
@testable import PalmyCore

final class VectorSearchTests: XCTestCase {
    private func makeItem(title: String, raw: String) -> Item {
        Item(id: UUID(), createdAt: Date(), updatedAt: Date(), deletedAt: nil,
             deviceId: "dev", source: .camera, kind: .note, title: title,
             summary: "", rawText: raw, language: nil, status: .ready,
             contentHash: nil, duplicateOf: nil)
    }

    private func insertVector(_ repo: ItemRepository, itemId: UUID,
                              values: [Double]) async throws {
        try await repo.db.queue.write { d in
            try ItemVector(id: UUID(), createdAt: Date(), updatedAt: Date(),
                           deletedAt: nil, deviceId: "d", itemId: itemId, idx: 0,
                           kind: "summary", model: "t",
                           vec: ItemVector.pack(values)).insert(d)
        }
    }

    // MARK: - VectorIndex

    func testVectorIndexRanksByCosine() async throws {
        let dim = 8
        let a = UUID()  // aligned with the query
        let b = UUID()  // near-orthogonal
        let db = try PalmyDatabase(path: nil)
        let repo = ItemRepository(db: db)
        let qa = [Double](repeating: 0.35, count: dim)
        let qb: [Double] = [0.6, 0.2, 0.2, 0.2, 0.2, 0.2, 0.2, 0.2]
        try await insertVector(repo, itemId: a, values: qa)
        try await insertVector(repo, itemId: b, values: qb)
        let index = VectorIndex()
        try await index.reload(repo: repo)
        let norm = qa.map(Float.init)
        let mag = sqrt(norm.map { $0 * $0 }.reduce(0, +))
        let q = norm.map { $0 / mag }
        let hits = await index.query(q, threshold: 0.1)
        XCTAssertEqual(hits.count, 2)
        XCTAssertEqual(hits.first?.itemId, a)
        XCTAssertGreaterThan(hits[0].score, hits[1].score)
    }

    func testVectorIndexThresholdFiltersOrthogonal() async throws {
        let db = try PalmyDatabase(path: nil)
        let repo = ItemRepository(db: db)
        try await insertVector(repo, itemId: UUID(), values: [0, 1, 0, 0])
        let index = VectorIndex()
        try await index.reload(repo: repo)
        let hits = await index.query([1, 0, 0, 0],
                                     threshold: VectorIndex.defaultThreshold)
        XCTAssertTrue(hits.isEmpty)
    }

    // MARK: - QueryVectorCache

    func testQueryVectorCacheRoundTripAndNormalize() throws {
        let db = try PalmyDatabase(path: nil)
        let cache = QueryVectorCache(db: db)
        XCTAssertNil(try cache.vector(for: "nothing stored"))
        let vec: [Float] = [0.5, -0.25, 1.0]
        try cache.store("Điện  Thoại  ", vector: vec)
        // same semantic query in different case/spacing hits the same row
        let hit = try cache.vector(for: "dien thoai")
        XCTAssertNotNil(hit)
        for (a, b) in zip(hit!, vec) {
            XCTAssertEqual(Double(a), Double(b), accuracy: 0.01)
        }
    }

    // MARK: - trigram FTS

    func testJapaneseSubstringSearch() throws {
        let db = try PalmyDatabase(path: nil)
        let repo = ItemRepository(db: db)
        try repo.insert(makeItem(title: "レシート", raw: "セブン-イレブン 合計 ¥1,280"), attachments: [])
        let index = SearchIndex(db: db)
        let hits = try index.search(SearchQuery(keywords: "イレブン"))
        XCTAssertEqual(hits.count, 1)
        XCTAssertEqual(hits.first?.title, "レシート")
    }

    func testThaiSubstringSearch() throws {
        let db = try PalmyDatabase(path: nil)
        let repo = ItemRepository(db: db)
        try repo.insert(makeItem(title: "ใบเสร็จ", raw: "ร้านกาแฟ ยอดรวม 120 บาท"), attachments: [])
        let index = SearchIndex(db: db)
        let hits = try index.search(SearchQuery(keywords: "กาแฟ"))
        XCTAssertEqual(hits.count, 1)
    }

    func testNeedsTrigramRouting() {
        XCTAssertTrue(SearchIndex.needsTrigram("セブン"))
        XCTAssertTrue(SearchIndex.needsTrigram("กาแฟ"))
        XCTAssertFalse(SearchIndex.needsTrigram("hoa don"))
        XCTAssertFalse(SearchIndex.needsTrigram("ab"))          // <3 chars
    }
}
