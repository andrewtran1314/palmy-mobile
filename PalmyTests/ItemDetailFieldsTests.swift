import XCTest
import Foundation
import GRDB
import PalmyCore
@testable import Palmy

final class ItemDetailFieldsTests: XCTestCase {
    private func makeEnv() throws -> AppEnvironment {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        return AppEnvironment(testBaseDirectory: base)
    }

    private func makeItem(env: AppEnvironment, kind: ItemKind,
                          source: ItemSource) -> Item {
        Item(id: UUID(), createdAt: env.now(), updatedAt: env.now(),
             deletedAt: nil, deviceId: env.deviceId, source: source,
             kind: kind, title: "Standup", summary: "", rawText: "hello",
             language: "en", status: .ready, contentHash: nil,
             duplicateOf: nil)
    }

    private func seed(item: Item, keys: [String], env: AppEnvironment) async throws {
        let fields = keys.map {
            ExtractedField(id: UUID(), createdAt: env.now(), updatedAt: env.now(),
                           deletedAt: nil, deviceId: item.deviceId, itemId: item.id,
                           key: $0, value: $0 == "flightAt" ? "2026-12-20T14:05" : "v",
                           valueType: $0 == "flightAt" ? .dateTime : .text,
                           confidence: 1, origin: .ai)
        }
        try await env.repo.setFields(itemId: item.id, fields)
    }

    private func waitForObservation() async {
        let exp = expectation(description: "observation")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { exp.fulfill() }
        await fulfillment(of: [exp], timeout: 3)
    }

    /// Meeting items stash summary caches as `summary.<style>` plus meeting
    /// bookkeeping — the Details card must never render them.
    @MainActor
    func testMeetingDisplayRowsHideInternalFields() async throws {
        let env = try makeEnv()
        let item = makeItem(env: env, kind: .meeting, source: .meeting)
        try await env.repo.insert(item, attachments: [])
        try await seed(item: item, keys: [
            "summary.default", "summary.todo", "summary.email",
            "summary.style", "actionItem", "decision", "meeting",
            "durationSeconds", "originalText", "userEdited",
            "dismissedTags", "recurring", "vendor",
        ], env: env)

        let vm = ItemDetailViewModel(item: item, db: env.db, repo: env.repo)
        vm.start()
        await waitForObservation()

        XCTAssertTrue(vm.displayRows.isEmpty,
                      "internal keys leaked into Details: \(vm.displayRows.map { $0.field.key })")
    }

    @MainActor
    func testScannedTravelItemShowsItsVisibleField() async throws {
        let env = try makeEnv()
        let item = makeItem(env: env, kind: .travel, source: .camera)
        try await env.repo.insert(item, attachments: [])
        try await seed(item: item, keys: ["flightAt", "summary.todo"], env: env)
        let vm = ItemDetailViewModel(item: item, db: env.db, repo: env.repo)
        vm.start()
        await waitForObservation()
        XCTAssertEqual(vm.displayRows.map { $0.field.key }, ["flightAt"])
    }

    @MainActor
    func testPlainTextNoteHidesAIFlightField() async throws {
        let env = try makeEnv()
        let item = makeItem(env: env, kind: .note, source: .text)
        try await env.repo.insert(item, attachments: [])
        try await seed(item: item, keys: ["flightAt"], env: env)
        let vm = ItemDetailViewModel(item: item, db: env.db, repo: env.repo)
        vm.start()
        await waitForObservation()
        XCTAssertTrue(vm.usesNoteLayout)
        XCTAssertTrue(vm.fields.contains { $0.key == "flightAt" })
        XCTAssertTrue(vm.displayRows.isEmpty)
    }

    @MainActor
    func testSavedDocumentHidesLegacyFieldsAndKeepsUserDate() async throws {
        let env = try makeEnv()
        var item = makeItem(env: env, kind: .document, source: .camera)
        item.summary = "The translated video collection costs 120K."
        try await env.repo.insert(item, attachments: [])
        try await seed(item: item, keys: ["amount", "currency", "vendor", "recurring", "issuedAt"], env: env)
        let vm = ItemDetailViewModel(item: item, db: env.db, repo: env.repo)
        vm.start()
        await waitForObservation()

        XCTAssertEqual(vm.fields.count, 5)
        XCTAssertNil(vm.amount)
        XCTAssertNil(vm.recurringHint)
        XCTAssertFalse(vm.hasDateField)
        XCTAssertTrue(vm.displayRows.isEmpty)
        XCTAssertEqual(vm.bodyText, item.summary)
        XCTAssertEqual(vm.makeSubscription().amount, "")
        try await vm.addDateField(key: "dueDate", date: env.now().addingTimeInterval(7 * 86400))
        await waitForObservation()
        XCTAssertEqual(vm.displayRows.map { $0.field.key }, ["dueDate"])
    }

    @MainActor
    func testReceiptStillShowsAmountAndCurrency() async throws {
        let env = try makeEnv()
        let item = makeItem(env: env, kind: .receipt, source: .camera)
        try await env.repo.insert(item, attachments: [])
        try env.repo.setFields(itemId: item.id, [
            ExtractedField(id: UUID(), createdAt: env.now(), updatedAt: env.now(), deletedAt: nil,
                           deviceId: env.deviceId, itemId: item.id, key: "amount", value: "120000",
                           valueType: .money, confidence: 1, origin: .ai),
            ExtractedField(id: UUID(), createdAt: env.now(), updatedAt: env.now(), deletedAt: nil,
                           deviceId: env.deviceId, itemId: item.id, key: "currency", value: "VND",
                           valueType: .text, confidence: 1, origin: .ai),
        ])
        let vm = ItemDetailViewModel(item: item, db: env.db, repo: env.repo)
        vm.start()
        await waitForObservation()
        XCTAssertEqual(vm.amount, "120000")
        XCTAssertEqual(vm.displayRows.map { $0.field.key }, ["currency"])
    }
}
