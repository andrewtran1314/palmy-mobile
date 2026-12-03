import Foundation
import Observation
import GRDB
import PalmyCore

/// Drives the Ask Palmy conversation: online parseQuery → SearchIndex,
/// offline → keyword fallback with an "Offline —" line.
@Observable
final class AskViewModel {
    private(set) var messages: [ChatMessage] = []
    private(set) var thinking = false
    private(set) var fieldsByItem: [UUID: [ExtractedField]] = [:]

    private let provider: any ExtractionProvider
    private let index: SearchIndex
    private let repo: ItemRepository
    private let now: () -> Date
    private let calendar: Calendar
    /// DEBUG `-PalmyFakeAsk <question>`: canned parseQuery for screenshots.
    private let fakeQuestion: String?

    init(provider: any ExtractionProvider, index: SearchIndex, repo: ItemRepository,
         now: @escaping () -> Date = Date.init, calendar: Calendar = .current,
         fakeQuestion: String? = nil) {
        self.provider = provider
        self.index = index
        self.repo = repo
        self.now = now
        self.calendar = calendar
        self.fakeQuestion = fakeQuestion
    }

    /// Seed a Palmy message, e.g. the Palmy-says bubble text that opened Ask.
    func seedPalmyMessage(_ text: String) {
        guard messages.isEmpty else { return }
        messages.append(ChatMessage(role: .palmy, text: text))
    }

    /// The fake ask auto-send: fires once, when the launch arg is set.
    func autoSendIfRequested() {
        guard let fakeQuestion, messages.isEmpty else { return }
        Task { await send(fakeQuestion) }
    }

    func send(_ text: String) async {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !thinking else { return }
        messages.append(ChatMessage(role: .user, text: trimmed))
        thinking = true
        defer { thinking = false }

        let query: SearchQuery
        var offline = false
        if fakeQuestion != nil {
            query = Self.stubQuery(now: now(), calendar: calendar)
        } else {
            do {
                query = try await provider.parseQuery(trimmed, now: now(), timeZone: calendar.timeZone)
            } catch {
                query = SearchQuery(keywords: trimmed)
                offline = true
            }
        }

        let results = (try? index.search(query)) ?? []
        var fields: [UUID: [ExtractedField]] = [:]
        for item in results {
            fields[item.id] = (try? repo.fields(itemId: item.id)) ?? []
        }
        fieldsByItem.merge(fields) { _, new in new }

        let answer = AnswerSummary.text(count: results.count, kind: query.kind,
                                        dateRange: query.dateRange,
                                        items: results, fieldsByItem: fields,
                                        calendar: calendar)
        let body = offline
            ? String(localized: "Offline — searched by keyword.") + "\n" + answer : answer
        messages.append(ChatMessage(role: .palmy, text: body,
                                    sources: results,
                                    totalResults: results.count, offline: offline))
    }

    /// Canned query for `-PalmyFakeAsk`: receipts in November, keyword "coffee".
    static func stubQuery(now: Date, calendar: Calendar = .current) -> SearchQuery {
        var comps = calendar.dateComponents([.year, .month], from: now)
        comps.month = 11
        let start = calendar.date(from: comps)!
        let end = calendar.date(byAdding: .month, value: 1, to: start)!
        return SearchQuery(keywords: "coffee", kind: .receipt, dateRange: start...end)
    }
}
