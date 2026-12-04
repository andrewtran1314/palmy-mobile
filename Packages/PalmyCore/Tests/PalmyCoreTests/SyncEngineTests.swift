import XCTest
import Foundation
import GRDB
@testable import PalmyCore

final class SyncEngineTests: XCTestCase {

    final class FakeTransport: SyncTransport, @unchecked Sendable {
        var pushed: [[SyncedRecord]] = []
        var pullPages: [PullReply] = []
        var pulls = 0
        var uploads: [(id: String, thumb: Bool, bytes: Int)] = []
        var failWith: SyncError?

        func push(_ records: [SyncedRecord]) async throws -> PushReply {
            if let failWith { throw failWith }
            pushed.append(records)
            return PushReply(applied: records.map(\.id), stale: [])
        }
        func pull(cursor: Int64, limit: Int) async throws -> PullReply {
            defer { pulls += 1 }
            return pullPages.isEmpty
                ? PullReply(records: [], nextCursor: cursor, hasMore: false)
                : pullPages.removeFirst()
        }
        func putFile(attachmentId: String, thumb: Bool, data: Data,
                     mime: String, sha256: String) async throws {
            uploads.append((attachmentId, thumb, data.count))
        }
        func getFile(attachmentId: String, thumb: Bool) async throws -> Data {
            Data([0xDE, 0xAD])
        }
    }

    private func makeStack() async throws -> (SyncEngine, PalmyDatabase,
                                            ItemRepository, FakeTransport, URL) {
        let db = try PalmyDatabase(path: nil)
        let repo = ItemRepository(db: db)
        let t = FakeTransport()
        let filesDir = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
        let engine = SyncEngine(db: db, repo: repo, transport: t,
                                filesDir: filesDir, deviceId: "dev")
        return (engine, db, repo, t, filesDir)
    }

    private static func item(title: String = "t", updated: Date = Date(),
                      deleted: Date? = nil) -> Item {
        Item(id: UUID(), createdAt: updated, updatedAt: updated,
             deletedAt: deleted, deviceId: "dev", source: .text, kind: .note,
             title: title, summary: "", rawText: "x", language: nil,
             status: .ready, contentHash: nil, duplicateOf: nil)
    }

    private static func record(id: UUID, tbl: String = "item",
                        updatedMs: Int64, deletedMs: Int64? = nil) -> SyncedRecord {
        let i = Self.item(updated: Date(timeIntervalSince1970: Double(updatedMs) / 1000),
                     deleted: deletedMs.map { Date(timeIntervalSince1970: Double($0) / 1000) })
        var withId = i
        withId.id = id
        return SyncEngine.payload(tbl: tbl, model: withId, id: id,
                                  updatedMs: updatedMs,
                                  deletedAt: deletedMs.map {
                                      Date(timeIntervalSince1970: Double($0) / 1000) },
                                  deviceId: "other-dev")
    }

    func testDirtyThenPushedThenClean() async throws {
        let (engine, db, repo, t, _) = try await makeStack()
        let i = Self.item()
        try await db.queue.write { d in try i.insert(d) }

        var dirty = try await engine.dirtyRecords()
        XCTAssertEqual(dirty.count, 1)
        XCTAssertEqual(dirty[0].tbl, "item")

        _ = try await engine.sync()
        XCTAssertEqual(t.pushed.count, 1)
        XCTAssertEqual(t.pushed[0].count, 1)

        dirty = try await engine.dirtyRecords()
        XCTAssertEqual(dirty.count, 0, "meta rows stop the echo")
    }

    func testSoftDeletedRowPushes() async throws {
        let (engine, db, _, t, _) = try await makeStack()
        let i = Self.item(deleted: Date())
        try await db.queue.write { d in try i.insert(d) }
        _ = try await engine.sync()
        let rec = try XCTUnwrap(t.pushed.first?.first)
        XCTAssertNotNil(rec.deletedAt, "tombstones propagate")
    }

    func testPullAppliesLWWAndWritesMeta() async throws {
        let (engine, db, repo, t, _) = try await makeStack()
        let id = UUID()
        // Local copy is older → remote wins.
        var old = Self.item(title: "old", updated: Date(timeIntervalSince1970: 100))
        old.id = id
        let local = old
        try await db.queue.write { d in try local.insert(d) }

        t.pullPages = [PullReply(records: [
            Self.record(id: id, updatedMs: 200_000)], nextCursor: 7, hasMore: false)]
        _ = try await engine.sync()

        let fetched = try await db.queue.read { d in try Item.fetchOne(d, key: id) }
        XCTAssertEqual(Int64((fetched?.updatedAt.timeIntervalSince1970 ?? 0) * 1000),
                       200_000)
        // meta written → the pulled row never pushes back
        let dirty = try await engine.dirtyRecords()
        XCTAssertTrue(dirty.isEmpty)
        let cursor = try await db.queue.read { d in
            try String.fetchOne(d, sql: "SELECT value FROM syncState WHERE key='pullCursor'") }
        XCTAssertEqual(cursor, "7")
    }

    func testPullSkipsOlderRemote() async throws {
        let (engine, db, _, t, _) = try await makeStack()
        let id = UUID()
        var newer = Self.item(title: "new", updated: Date(timeIntervalSince1970: 300))
        newer.id = id
        let local = newer
        try await db.queue.write { d in try local.insert(d) }

        t.pullPages = [PullReply(records: [
            Self.record(id: id, updatedMs: 200_000)], nextCursor: 3, hasMore: false)]
        _ = try await engine.sync()

        let fetched = try await db.queue.read { d in try Item.fetchOne(d, key: id) }
        XCTAssertEqual(fetched?.title, "new", "older remote must not overwrite")
    }

    func testPullPaginates() async throws {
        let (engine, _, _, t, _) = try await makeStack()
        t.pullPages = [
            PullReply(records: [Self.record(id: UUID(), updatedMs: 100)],
                      nextCursor: 1, hasMore: true),
            PullReply(records: [Self.record(id: UUID(), updatedMs: 200)],
                      nextCursor: 2, hasMore: false),
        ]
        _ = try await engine.sync()
        XCTAssertEqual(t.pulls, 2)
    }

    func testAttachmentUploadsFileAndThumbAndStampsRemoteKey() async throws {
        let (engine, db, repo, t, filesDir) = try await makeStack()
        let i = Self.item()
        let dir = filesDir.appendingPathComponent(i.id.uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data([1, 2, 3, 4]).write(to: dir.appendingPathComponent("0.jpg"))
        try Data([9]).write(to: dir.appendingPathComponent("0-thumb.jpg"))
        let a = Attachment(id: UUID(), createdAt: Date(), updatedAt: Date(),
                           deletedAt: nil, deviceId: "dev", itemId: i.id,
                           localPath: "\(i.id.uuidString)/0.jpg", mime: "image/jpeg",
                           byteSize: 4, sha256: "x", pageIndex: 0,
                           thumbnailPath: "\(i.id.uuidString)/0-thumb.jpg",
                           remoteKey: nil)
        try await db.queue.write { d in try i.insert(d); try a.insert(d) }

        _ = try await engine.sync()
        XCTAssertEqual(t.uploads.count, 2) // file + thumb
        let after = try await db.queue.read { d in try Attachment.fetchOne(d, key: a.id) }
        XCTAssertEqual(after?.remoteKey, a.id.uuidString)
    }

    func testSessionInvalidNotifies() async throws {
        final class Flag: @unchecked Sendable { var value = false }
        let flag = Flag()
        let (_, db, _, t, _) = try await makeStack()
        let engine = SyncEngine(db: db, repo: ItemRepository(db: db), transport: t,
                                filesDir: FileManager.default.temporaryDirectory,
                                deviceId: "dev",
                                onSessionInvalid: { flag.value = true })
        t.failWith = .sessionInvalid
        try await db.queue.write { d in try Self.item().insert(d) }
        _ = try? await engine.sync()
        XCTAssertTrue(flag.value)
    }
}
