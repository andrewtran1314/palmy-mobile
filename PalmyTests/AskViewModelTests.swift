import XCTest
import PalmyCore
@testable import Palmy

@MainActor
final class AskViewModelTests: XCTestCase {
    private func makeModel(isOnline: @escaping () -> Bool = { true },
                           parseQuery: @escaping AskViewModel.QueryParser) throws -> AskViewModel {
        let db = try PalmyDatabase(path: nil)
        let repo = ItemRepository(db: db)
        let now = Date()
        for title in ["Coffee receipt", "Train ticket"] {
            let item = Item(id: UUID(), createdAt: now, updatedAt: now, deletedAt: nil,
                            deviceId: "test", source: .text, kind: .note, title: title,
                            summary: "", rawText: title, language: "en", status: .ready,
                            contentHash: nil, duplicateOf: nil)
            try repo.insert(item, attachments: [])
        }
        return AskViewModel(parseQuery: parseQuery, isOnline: isOnline,
                            index: SearchIndex(db: db), repo: repo, now: { now })
    }

    func testAIQuotaFallsBackToKeywordsAndDismissalLastsForTheConversation() async throws {
        let parse: AskViewModel.QueryParser = { _, _, _, _ in
            throw ProviderError.quotaExceeded(kind: "ai", resetsAt: nil)
        }
        let vm = try makeModel(parseQuery: parse)
        await vm.send("coffee")
        XCTAssertTrue(vm.showsQuotaPrompt)
        XCTAssertEqual(vm.messages.last?.sources.map(\.title), ["Coffee receipt"])
        XCTAssertEqual(vm.messages.last?.offline, false)
        XCTAssertTrue(vm.messages.last!.text.hasPrefix(String(localized: "Searched by keyword.")))

        vm.dismissQuotaPrompt()
        await vm.send("train")
        XCTAssertFalse(vm.showsQuotaPrompt)
        XCTAssertEqual(vm.messages.last?.sources.map(\.title), ["Train ticket"])

        let newConversation = try makeModel(parseQuery: parse)
        await newConversation.send("coffee")
        XCTAssertTrue(newConversation.showsQuotaPrompt)
    }

    func testOfflineSearchDoesNotCallAIOrSuggestAnUpgrade() async throws {
        let vm = try makeModel(isOnline: { false }) { _, _, _, _ in
            XCTFail("An offline search should not contact the proxy")
            return SearchQuery()
        }
        await vm.send("coffee")
        XCTAssertFalse(vm.showsQuotaPrompt)
        XCTAssertEqual(vm.messages.last?.offline, true)
        XCTAssertTrue(vm.messages.last!.text.hasPrefix(String(localized: "Offline — searched by keyword.")))
        XCTAssertEqual(vm.messages.last?.sources.map(\.title), ["Coffee receipt"])
    }

    func testOtherFailuresNeverClaimOfflineOrSuggestAnUpgradeWhenConnected() async throws {
        let errors: [ProviderError] = [.server(status: 502), .rateLimited(retryAfter: nil), .offline,
                                      .quotaExceeded(kind: "voice", resetsAt: nil)]
        for error in errors {
            let vm = try makeModel { _, _, _, _ in throw error }
            await vm.send("coffee")
            XCTAssertFalse(vm.showsQuotaPrompt, "\(error)")
            XCTAssertEqual(vm.messages.last?.offline, false)
            XCTAssertEqual(vm.messages.last?.sources.map(\.title), ["Coffee receipt"])
        }
    }

    func testSuccessfulAIQueryClearsTheBannerWithoutRearmingIt() async throws {
        let vm = try makeModel { text, _, _, _ in
            if text == "train" { return SearchQuery(keywords: text) }
            throw ProviderError.quotaExceeded(kind: "ai", resetsAt: nil)
        }
        await vm.send("coffee")
        XCTAssertTrue(vm.showsQuotaPrompt)
        await vm.send("train")
        XCTAssertFalse(vm.showsQuotaPrompt)
        XCTAssertFalse(vm.messages.last!.text.hasPrefix(String(localized: "Searched by keyword.")))
        await vm.send("coffee")
        XCTAssertFalse(vm.showsQuotaPrompt)
    }
}
