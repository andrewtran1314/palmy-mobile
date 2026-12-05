import XCTest
@testable import PalmyCore

final class ItemVectorTests: XCTestCase {
    private func makeItem(status: ItemStatus = .ready) -> Item {
        Item(id: UUID(), createdAt: Date(), updatedAt: Date(), deletedAt: nil,
             deviceId: "dev", source: .camera, kind: .document, title: "Doc",
             summary: "S", rawText: "raw text", language: nil, status: status,
             contentHash: nil, duplicateOf: nil)
    }

    func testPackAndFloatsRoundTrip() {
        let values: [Double] = [0.5, -1.25, 3.14, 0]
        let blob = ItemVector.pack(values)
        XCTAssertEqual(blob.count, 8)
        let v = ItemVector(id: UUID(), createdAt: Date(), updatedAt: Date(),
                           deletedAt: nil, deviceId: "d", itemId: UUID(),
                           idx: 0, kind: "summary", model: "bge-m3", vec: blob)
        XCTAssertEqual(v.dim, 4)
        let back = v.floats().map(Double.init)
        for (a, b) in zip(values, back) { XCTAssertEqual(a, b, accuracy: 0.01) }
    }

    func testSetAndFetchItemVectors() throws {
        let db = try PalmyDatabase(path: nil)
        let repo = ItemRepository(db: db)
        let item = makeItem()
        try repo.insert(item, attachments: [])
        let vecs = [
            ExtractionVector(kind: "summary", index: 0, values: Array(repeating: 0.1, count: 1024)),
            ExtractionVector(kind: "rawText", index: 1, values: Array(repeating: 0.2, count: 1024)),
        ]
        try repo.setItemVectors(itemId: item.id, vectors: vecs, model: "bge-m3",
                                deviceId: "dev", now: Date())
        let rows = try repo.itemVectors(itemId: item.id)
        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(rows[0].kind, "summary")
        XCTAssertEqual(rows[0].dim, 1024)
    }

    func testBackfillCandidatesExcludeVectoredAndUserEdited() throws {
        let db = try PalmyDatabase(path: nil)
        let repo = ItemRepository(db: db)
        let a = makeItem()
        let b = makeItem()
        let c = makeItem()
        try repo.insert(a, attachments: [])
        try repo.insert(b, attachments: [])
        try repo.insert(c, attachments: [])
        // a: has vectors → excluded
        try repo.setItemVectors(itemId: a.id,
                                vectors: [ExtractionVector(kind: "summary", index: 0, values: [0.1])],
                                model: "bge-m3", deviceId: "dev", now: Date())
        // b: user-edited → excluded
        try repo.setFields(itemId: b.id, [ExtractedField(
            id: UUID(), createdAt: Date(), updatedAt: Date(), deletedAt: nil,
            deviceId: "dev", itemId: b.id, key: "userEdited", value: "1",
            valueType: .text, confidence: 1, origin: .user)])
        let items = try repo.itemsNeedingBackfill(limit: 10)
        XCTAssertEqual(items.map(\.id), [c.id])
    }
}
