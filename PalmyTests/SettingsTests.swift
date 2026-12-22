import XCTest
import GRDB
import PalmyCore
@testable import Palmy

final class SettingsTests: XCTestCase {

    /// Every key in the app's string catalog has a non-empty Vietnamese value.
    func testEveryEnglishKeyHasVietnameseTranslation() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // PalmyTests
            .deletingLastPathComponent() // repo root
        for rel in ["Palmy/Localizable.xcstrings", "PalmyShare/Localizable.xcstrings"] {
            let data = try Data(contentsOf: root.appendingPathComponent(rel))
            let catalog = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            let strings = try XCTUnwrap(catalog?["strings"] as? [String: Any], rel)
            XCTAssertFalse(strings.isEmpty, rel)
            for (key, entry) in strings {
                let loc = (entry as? [String: Any])?["localizations"]
                    .flatMap { ($0 as? [String: Any])?["vi"] } as? [String: Any]
                let flat = loc?["stringUnit"]
                    .flatMap { ($0 as? [String: Any])?["value"] } as? String
                // Plural keys carry their value inside variations.plural.
                let plural = (loc?["variations"] as? [String: Any])?["plural"]
                    .flatMap { $0 as? [String: Any] }?
                    .values
                    .contains { v in
                        (((v as? [String: Any])?["stringUnit"] as? [String: Any])?["value"] as? String)?.isEmpty == false
                    } ?? false
                XCTAssertFalse((flat?.isEmpty ?? true) && !plural,
                               "\(rel): missing vi for \"\(key)\"")
            }
        }
    }

    /// Delete all → every table empty, attachment files + files dir removed,
    /// all pending notifications cancelled, inbox cleared.
    func testDeleteAllRemovesFilesDbAndCancelsNotifications() async throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let files = base.appendingPathComponent("files", isDirectory: true)
        try fm.createDirectory(at: files, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: base) }

        let db = try PalmyDatabase(path: base.appendingPathComponent("t.sqlite").path)
        let repo = ItemRepository(db: db)
        let item = Item(id: UUID(), createdAt: Date(), updatedAt: Date(), deletedAt: nil,
                        deviceId: "d", source: .text, kind: .note, title: "t",
                        summary: "", rawText: "x", language: nil, status: .ready,
                        contentHash: nil, duplicateOf: nil)
        let attPath = files.appendingPathComponent("a.jpg")
        try Data([0xFF]).write(to: attPath)
        let att = Attachment(id: UUID(), createdAt: Date(), updatedAt: Date(),
                             deletedAt: nil, deviceId: "d", itemId: item.id,
                             localPath: attPath.path, mime: "image/jpeg",
                             byteSize: 1, sha256: "x", pageIndex: 0,
                             thumbnailPath: nil, remoteKey: nil)
        try repo.insert(item, attachments: [att])

        let fake = FakeNotificationCenter()
        fake.pending = ["n1", "n2"].map { .init(id: $0, revision: nil, isReminder: true) }
        let vm = SettingsViewModel(repo: repo, filesDir: files,
                                   notifications: NotificationAdapter(center: fake))

        try await vm.deleteAll()

        XCTAssertTrue(fake.pending.isEmpty)
        XCTAssertEqual(Set(fake.cancelled), ["n1", "n2"])
        XCTAssertFalse(fm.fileExists(atPath: attPath.path))
        // Files dir is recreated, empty.
        XCTAssertTrue(fm.fileExists(atPath: files.path))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: files.path), [])
        let itemCount = try await db.queue.read { try Item.fetchCount($0) }
        let attCount = try await db.queue.read { try Attachment.fetchCount($0) }
        XCTAssertEqual(itemCount, 0)
        XCTAssertEqual(attCount, 0)
        XCTAssertEqual(vm.pendingNotifications, 0)
    }
}
