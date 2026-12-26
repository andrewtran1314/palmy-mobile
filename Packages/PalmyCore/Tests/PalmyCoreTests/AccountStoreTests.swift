import XCTest
import Foundation
import GRDB
@testable import PalmyCore

final class AccountStoreTests: XCTestCase {

    private var base: URL!

    override func setUp() {
        super.setUp()
        base = FileManager.default.temporaryDirectory
            .appendingPathComponent("palmy-storetest-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: base)
        super.tearDown()
    }

    private func storeDir(_ id: String) -> URL {
        AccountStore.storeDir(base: base, accountId: id)
    }

    /// A real (migrated) Palmy db inside `accounts/<id>/` with `titles`
    /// inserted as items; returns the db so callers can keep it open.
    @discardableResult
    private func makeStore(_ id: String, titles: [String] = [],
                           stamp owner: String? = nil) throws -> PalmyDatabase {
        let dir = storeDir(id)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let db = try PalmyDatabase(path: dir.appendingPathComponent("Palmy.sqlite").path)
        for (i, title) in titles.enumerated() {
            let item = Item(id: UUID(), createdAt: Date(), updatedAt: Date(),
                            deletedAt: nil, deviceId: "dev", source: .text,
                            kind: .note, title: title, summary: "", rawText: "r\(i)",
                            language: nil, status: .ready, contentHash: nil,
                            duplicateOf: nil)
            try db.queue.write { d in try item.insert(d) }
        }
        if let owner { AccountStore.stampOwner(dir, owner) }
        return db
    }

    private func itemTitles(_ db: PalmyDatabase) throws -> [String] {
        try db.queue.read { d in
            try String.fetchAll(d, sql: "SELECT title FROM item ORDER BY title")
        }
    }

    // MARK: migrateLegacy

    private func seedLegacy() {
        FileManager.default.createFile(
            atPath: base.appendingPathComponent("Palmy.sqlite").path,
            contents: Data("sqlite".utf8))
        try? FileManager.default.createDirectory(
            at: base.appendingPathComponent("files"), withIntermediateDirectories: true)
        FileManager.default.createFile(
            atPath: base.appendingPathComponent("files/f1.bin").path,
            contents: Data("x".utf8))
    }

    func testMigrateLegacyWithOwnerLandsInAccountDir() {
        seedLegacy()
        let id = AccountStore.migrateLegacy(base: base, ownerId: "u1")
        XCTAssertEqual(id, "u1")
        XCTAssertTrue(AccountStore.hasStore(at: storeDir("u1")))
        XCTAssertEqual(AccountStore.owner(of: storeDir("u1")), "u1")
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: storeDir("u1").appendingPathComponent("files/f1.bin").path))
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: base.appendingPathComponent("Palmy.sqlite").path))
    }

    func testMigrateLegacyWithoutOwnerLandsInUnclaimed() {
        seedLegacy()
        let id = AccountStore.migrateLegacy(base: base, ownerId: nil)
        XCTAssertEqual(id, AccountStore.unclaimedId)
        XCTAssertTrue(AccountStore.hasStore(at: storeDir(AccountStore.unclaimedId)))
        XCTAssertNil(AccountStore.owner(of: storeDir(AccountStore.unclaimedId)))
    }

    func testMigrateLegacyNoLegacyReturnsNil() {
        XCTAssertNil(AccountStore.migrateLegacy(base: base, ownerId: "u1"))
    }

    // MARK: claimUnclaimed

    func testClaimUnclaimedCopiesAndStampsBoth() throws {
        _ = try makeStore(AccountStore.unclaimedId, titles: ["a", "b"])
        try AccountStore.claimUnclaimed(base: base, userId: "u1")
        let dest = storeDir("u1")
        XCTAssertTrue(AccountStore.hasStore(at: dest))
        XCTAssertEqual(AccountStore.owner(of: dest), "u1")
        // Copy (not move): source still holds the db…
        XCTAssertTrue(AccountStore.hasStore(at: storeDir(AccountStore.unclaimedId)))
        // …but is stamped, so it's inert.
        XCTAssertEqual(AccountStore.owner(of: storeDir(AccountStore.unclaimedId)), "u1")
        XCTAssertFalse(AccountStore.unclaimedHasData(base: base))
        let destDb = try PalmyDatabase(
            path: dest.appendingPathComponent("Palmy.sqlite").path)
        XCTAssertEqual(try itemTitles(destDb), ["a", "b"])
    }

    func testClaimUnclaimedThrowsWhenDestinationStoreExists() throws {
        _ = try makeStore(AccountStore.unclaimedId, titles: ["old"])
        _ = try makeStore("u1", titles: ["mine"])
        XCTAssertThrowsError(try AccountStore.claimUnclaimed(base: base, userId: "u1")) {
            XCTAssertEqual($0 as? AccountStore.StoreError, .destinationExists)
        }
        // Destination untouched.
        let destDb = try PalmyDatabase(
            path: storeDir("u1").appendingPathComponent("Palmy.sqlite").path)
        XCTAssertEqual(try itemTitles(destDb), ["mine"])
        XCTAssertNil(AccountStore.owner(of: storeDir(AccountStore.unclaimedId)))
    }

    // MARK: unclaimedHasData / retireClaimedUnclaimed / accountIds

    func testRetireClaimedUnclaimedRenames() throws {
        _ = try makeStore(AccountStore.unclaimedId, titles: ["x"], stamp: "u1")
        AccountStore.retireClaimedUnclaimed(base: base)
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: storeDir(AccountStore.unclaimedId).path))
        let accounts = base.appendingPathComponent("accounts").path
        let names = try FileManager.default.contentsOfDirectory(atPath: accounts)
        XCTAssertTrue(names.contains { $0.hasPrefix("_claimed-u1-") })
        XCTAssertEqual(AccountStore.accountIds(base: base), [])
    }

    func testRetireKeepsUnstampedUnclaimed() throws {
        _ = try makeStore(AccountStore.unclaimedId, titles: ["x"])
        AccountStore.retireClaimedUnclaimed(base: base)
        XCTAssertTrue(AccountStore.hasStore(at: storeDir(AccountStore.unclaimedId)))
    }

    func testAccountIdsExcludesUnderscoreDirs() throws {
        _ = try makeStore("u1")
        for name in ["_unclaimed", "_claimed-u1-1", "_imported-1"] {
            try FileManager.default.createDirectory(
                at: base.appendingPathComponent("accounts/\(name)"),
                withIntermediateDirectories: true)
        }
        XCTAssertEqual(AccountStore.accountIds(base: base), ["u1"])
    }
}
