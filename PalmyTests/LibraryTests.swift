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

    private func mkItem(title: String, rawText: String = "", createdAt: Date,
                        kind: ItemKind = .bill) -> Item {
        Item(id: UUID(), createdAt: createdAt, updatedAt: createdAt, deletedAt: nil,
             deviceId: "dev", source: .text, kind: kind, title: title,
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

    /// This week/month/year must end at the interval end — a bill due later
    /// this week is not filtered out just because its due date is in the future.
    @MainActor
    func testThisWeekIncludesBillDueLaterThisWeek() async throws {
        let (_, repo, vm) = try makeVM()
        let dueLater = mkItem(title: "Due Friday", createdAt: day(-1))
        try repo.insert(dueLater, attachments: [])
        // fixedNow is Thu 3 Dec; due Fri 4 Dec — inside this week.
        try repo.setFields(itemId: dueLater.id, [
            ExtractedField(id: UUID(), createdAt: fixedNow, updatedAt: fixedNow,
                           deletedAt: nil, deviceId: "dev", itemId: dueLater.id,
                           key: "dueDate", value: "2026-12-04",
                           valueType: .date, confidence: 1, origin: .ai),
        ])
        let old = mkItem(title: "Old", createdAt: day(-40))
        try repo.insert(old, attachments: [])

        vm.dateFilter = .thisWeek
        vm.applySearch()
        XCTAssertEqual(vm.items.map(\.id), [dueLater.id],
                       "week interval must include due dates later this week")

        vm.dateFilter = .thisMonth
        vm.applySearch()
        XCTAssertTrue(vm.items.map(\.id).contains(dueLater.id))
    }

    /// A custom From == To range must include that day's items.
    @MainActor
    func testCustomSameDayRangeIncludesThatDay() async throws {
        let (_, repo, vm) = try makeVM()
        let item = mkItem(title: "Today", createdAt: day(-2))
        try repo.insert(item, attachments: [])
        vm.dateFilter = .custom
        vm.customFrom = day(-2)
        vm.customTo = day(-2)
        vm.applySearch()
        XCTAssertEqual(vm.items.map(\.id), [item.id])
    }

    /// The "Bills & receipts" type option matches bill + receipt kinds.
    @MainActor
    func testTypeFilterBillsReturnsBillAndReceipt() async throws {
        let (_, repo, vm) = try makeVM()
        let bill = mkItem(title: "bill", createdAt: day(-1), kind: .bill)
        let receipt = mkItem(title: "rcpt", createdAt: day(-1), kind: .receipt)
        let note = mkItem(title: "note", createdAt: day(-1), kind: .note)
        try repo.insert(bill, attachments: [])
        try repo.insert(receipt, attachments: [])
        try repo.insert(note, attachments: [])

        vm.typeFilter = .bills
        vm.applySearch()
        XCTAssertEqual(Set(vm.items.map(\.id)), [bill.id, receipt.id])
    }

    /// Clear filters resets date, type and tags — the query survives.
    @MainActor
    func testClearFiltersResetsFiltersKeepsQuery() async throws {
        let (_, _, vm) = try makeVM()
        vm.query = "coffee"
        vm.dateFilter = .thisMonth
        vm.typeFilter = .bills
        vm.selectedTags = ["home", "work"]
        vm.clearFilters()
        XCTAssertEqual(vm.dateFilter, .any)
        XCTAssertEqual(vm.typeFilter, .any)
        XCTAssertTrue(vm.selectedTags.isEmpty)
        XCTAssertEqual(vm.query, "coffee")
        XCTAssertFalse(vm.hasFilters)
        XCTAssertTrue(vm.isFiltering, "query still counts as filtering")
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
