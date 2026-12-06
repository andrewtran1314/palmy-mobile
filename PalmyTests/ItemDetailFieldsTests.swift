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
                           key: $0, value: "v", valueType: .text,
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
    func testVisibleFieldStillRenders() async throws {
        let env = try makeEnv()
        let item = makeItem(env: env, kind: .note, source: .text)
        try await env.repo.insert(item, attachments: [])
        try await seed(item: item, keys: ["flightAt", "summary.todo"], env: env)
        let vm = ItemDetailViewModel(item: item, db: env.db, repo: env.repo)
        vm.start()
        await waitForObservation()
        XCTAssertEqual(vm.displayRows.map { $0.field.key }, ["flightAt"])
    }
}
