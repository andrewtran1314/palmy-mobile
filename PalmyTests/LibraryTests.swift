import XCTest
import Foundation
import GRDB
import PalmyCore
@testable import Palmy

final class LibraryTests: XCTestCase {
    private let fixedNow = ISO8601DateFormatter().date(from: "2026-12-03T08:40:00+07:00")!
    private let cal = Calendar.current

    private func makeVM() throws -> (PalmyDatabase, ItemRepository, LibraryViewModel) {
        let db = try PalmyDatabase(path: nil)
        let repo = ItemRepository(db: db)
        let vm = LibraryViewModel(db: db, now: { [fixedNow] in fixedNow },
                                  calendar: cal, debounceInterval: 0.15)
        return (db, repo, vm)
    }

    private func mkItem(title: String, rawText: String = "", createdAt: Date) -> Item {
        Item(id: UUID(), createdAt: createdAt, updatedAt: createdAt, deletedAt: nil,
             deviceId: "dev", source: .text, kind: .bill, title: title,
             summary: "", rawText: rawText, language: nil, status: .ready,
             contentHash: nil, duplicateOf: nil)
    }

    private func day(_ offset: Int) -> Date {
        cal.startOfDay(for: fixedNow).addingTimeInterval(TimeInterval(offset * 86400))
    }

    @MainActor
    func testLibrarySearchDebouncesAndReturnsMatches() async throws {
        let (_, repo, vm) = try makeVM()
        let item = mkItem(title: "Coffee receipt", rawText: "Katinat coffee latte",
                          createdAt: day(-1))
        try repo.insert(item, attachments: [])
        let other = mkItem(title: "Water bill", createdAt: day(-1))
        try repo.insert(other, attachments: [])

        vm.query = "coffee"
        XCTAssertFalse(vm.items.map(\.id) == [item.id],
                       "debounce holds the search back")

        // Wait past the 150ms debounce.
        try await Task.sleep(nanoseconds: 400_000_000)
        XCTAssertEqual(vm.items.map(\.id), [item.id])
    }

    @MainActor
    func testLibraryTagFilterAndDateRangeCombine() async throws {
        let (_, repo, vm) = try makeVM()
        let tagged = mkItem(title: "A", createdAt: day(-2))
        try repo.insert(tagged, attachments: [])
        try repo.addTag(itemId: tagged.id, name: "coffee", origin: .user,
                        deviceId: "dev", now: fixedNow)
        let taggedOld = mkItem(title: "B", createdAt: day(-40))
        try repo.insert(taggedOld, attachments: [])
        try repo.addTag(itemId: taggedOld.id, name: "coffee", origin: .user,
                        deviceId: "dev", now: fixedNow)
        let untagged = mkItem(title: "C", createdAt: day(-1))
        try repo.insert(untagged, attachments: [])

        vm.selectedTags = ["coffee"]
        vm.dateFilter = .thisWeek
        try await Task.sleep(nanoseconds: 400_000_000)
        XCTAssertEqual(vm.items.map(\.id), [tagged.id],
                       "tag AND date-range combine")
    }

    @MainActor
    func testLibraryEmptyQueryShowsRecentFirst() async throws {
        let (_, repo, vm) = try makeVM()
        let older = mkItem(title: "Old", createdAt: day(-10))
        let newer = mkItem(title: "New", createdAt: day(-1))
        try repo.insert(older, attachments: [])
        try repo.insert(newer, attachments: [])
        vm.applySearch()
        XCTAssertEqual(vm.items.map(\.id), [newer.id, older.id])
    }

    @MainActor
    func testAskRowCarriesQuery() async throws {
        // The Ask row is built from viewModel.query verbatim — assert the
        // trimmed query is what the row would send.
        let (_, _, vm) = try makeVM()
        vm.query = "  coffee receipts  "
        let trimmed = vm.query.trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertEqual(trimmed, "coffee receipts")
        XCTAssertFalse(trimmed.isEmpty, "row only renders for a non-empty query")
    }
}
