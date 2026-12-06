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
    /// Real question sent on open (Library's "Ask Palmy: <query>" row).
    private let initialQuestion: String?

    init(provider: any ExtractionProvider, index: SearchIndex, repo: ItemRepository,
         now: @escaping () -> Date = Date.init, calendar: Calendar = .current,
         fakeQuestion: String? = nil, initialQuestion: String? = nil) {
        self.provider = provider
        self.index = index
        self.repo = repo
        self.now = now
        self.calendar = calendar
        self.fakeQuestion = fakeQuestion
        self.initialQuestion = initialQuestion
    }

    /// Seed a Palmy message, e.g. the Palmy-says bubble text that opened Ask.
    func seedPalmyMessage(_ text: String) {
        guard messages.isEmpty else { return }
        messages.append(ChatMessage(role: .palmy, text: text))
    }

    /// Auto-send a question on open: the fake ask (launch arg) or a real
    /// question passed in (Library's "Ask Palmy: <query>" row).
    func autoSendIfRequested() {
        guard let q = fakeQuestion ?? initialQuestion, messages.isEmpty else { return }
        Task { await send(q) }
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

        // The server declines non-archive requests; a fixed reply keeps the
        // boundary honest instead of searching on an empty parse.
        if query.offTopic {
            messages.append(ChatMessage(role: .palmy, text: Self.offTopicReply))
            return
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

    /// Reply when the server flags a request as off-topic.
    static let offTopicReply = String(localized: """
        Palmy can only search what you've saved. Try things like "bills due this week", "receipts from Grab", or "my passport photo".
        """)

    /// Canned query for `-PalmyFakeAsk`: receipts in November, keyword "coffee".
    static func stubQuery(now: Date, calendar: Calendar = .current) -> SearchQuery {
        var comps = calendar.dateComponents([.year, .month], from: now)
        comps.month = 11
        let start = calendar.date(from: comps)!
        let end = calendar.date(byAdding: .month, value: 1, to: start)!
        return SearchQuery(keywords: "coffee", kind: .receipt, dateRange: start...end)
    }
}
