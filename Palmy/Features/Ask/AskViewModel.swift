import Foundation
import Observation
import GRDB
import PalmyCore

/// Drives Ask Palmy, using local keyword search when AI parsing is unavailable.
@Observable
final class AskViewModel {
    typealias QueryParser = (String, Date, TimeZone, [String]) async throws -> SearchQuery
    /// `(question, digest, history) -> result` — POST /v1/ask transport,
    /// language already bound by the caller.
    typealias ArchiveAsker = (String, ArchiveAskDigest, [MeetingAskTurn]) async throws -> ArchiveAskResult

    private(set) var messages: [ChatMessage] = []
    private(set) var thinking = false
    private(set) var fieldsByItem: [UUID: [ExtractedField]] = [:]
    var showsQuotaPrompt: Bool { quotaPrompt == .visible }

    private enum QuotaPrompt { case eligible, visible, dismissed }
    private enum Fallback { case offline, keyword }

    private var quotaPrompt: QuotaPrompt = .eligible
    private let parseQuery: QueryParser
    /// When set (production), questions go through archive Q&A; the
    /// parse→search path below stays as the offline/error fallback.
    private let askArchive: ArchiveAsker?
    private let isOnline: () -> Bool
    private let index: SearchIndex
    private let repo: ItemRepository
    private let now: () -> Date
    private let calendar: Calendar
    /// DEBUG `-PalmyFakeAsk <question>`: canned parseQuery for screenshots.
    private let fakeQuestion: String?
    /// Real question sent on open (Library's "Ask Palmy: <query>" row).
    private let initialQuestion: String?

    init(parseQuery: @escaping QueryParser, isOnline: @escaping () -> Bool,
         index: SearchIndex, repo: ItemRepository,
         now: @escaping () -> Date = Date.init, calendar: Calendar = .current,
         fakeQuestion: String? = nil, initialQuestion: String? = nil,
         askArchive: ArchiveAsker? = nil) {
        self.parseQuery = parseQuery
        self.askArchive = askArchive
        self.isOnline = isOnline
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

    func dismissQuotaPrompt() {
        if quotaPrompt == .visible { quotaPrompt = .dismissed }
    }

    func send(_ text: String) async {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !thinking else { return }
        messages.append(ChatMessage(role: .user, text: trimmed))
        thinking = true
        defer { thinking = false }

        // Online + archive asker wired → conversational Q&A over the whole
        // archive. Any failure falls through to the search path.
        if let askArchive, fakeQuestion == nil, isOnline() {
            do {
                let result = try await askArchive(trimmed, buildDigest(for: trimmed), askHistory())
                let sources = result.itemIds.compactMap { try? repo.item(id: $0) }
                    .filter { $0.deletedAt == nil }
                for item in sources where fieldsByItem[item.id] == nil {
                    fieldsByItem[item.id] = (try? repo.fields(itemId: item.id)) ?? []
                }
                messages.append(ChatMessage(role: .palmy, text: result.answer,
                                            sources: sources,
                                            totalResults: sources.count,
                                            followups: result.followups))
                dismissQuotaPrompt()
                return
            } catch {
                if case .quotaExceeded(kind: "ai", resetsAt: _)? = error as? ProviderError,
                   quotaPrompt == .eligible {
                    quotaPrompt = .visible
                }
            }
        }

        let query: SearchQuery
        let fallback: Fallback?
        let place = PhotoLocationQuestion.constraint(in: trimmed)
        let offlineQuery = place.map { SearchQuery(photoLocation: $0) } ?? SearchQuery(keywords: trimmed)
        if fakeQuestion != nil {
            query = Self.stubQuery(now: now(), calendar: calendar)
            fallback = nil
        } else if !isOnline() {
            query = offlineQuery
            fallback = .offline
        } else {
            do {
                let context = (try? index.photoLocationContext(for: trimmed)) ?? []
                query = try await parseQuery(trimmed, now(), calendar.timeZone, context)
                fallback = nil
                dismissQuotaPrompt()
            } catch {
                query = offlineQuery
                switch error as? ProviderError {
                case .quotaExceeded(kind: "ai", resetsAt: _) where quotaPrompt == .eligible:
                    quotaPrompt = .visible
                    fallback = .keyword
                case .offline where !isOnline():
                    fallback = .offline
                default:
                    fallback = .keyword
                }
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

        var answer = AnswerSummary.text(count: results.count, kind: query.kind,
                                        dateRange: query.dateRange, items: results,
                                        fieldsByItem: fields, calendar: calendar)
        if let place = query.photoLocation {
            var seen = Set<String>()
            let places = results.flatMap { (fields[$0.id] ?? []).compactMap(PhotoLocation.init(field:)) }
                .filter { $0.matches(place: place) }
                .map(\.displayText)
                .filter { seen.insert($0).inserted }
            if !places.isEmpty {
                answer += "\n" + String(localized: "Photo locations:") + "\n" + places.prefix(3).joined(separator: "\n")
            }
        }
        let body: String
        switch fallback {
        case .offline:
            body = String(localized: "Offline — searched by keyword.") + "\n" + answer
        case .keyword:
            body = String(localized: "Searched by keyword.") + "\n" + answer
        case nil:
            body = answer
        }
        messages.append(ChatMessage(role: .palmy, text: body,
                                    sources: results,
                                    totalResults: results.count, offline: fallback == .offline))
    }

    /// Previous user→palmy pairs for multi-turn context (last 4).
    private func askHistory() -> [MeetingAskTurn] {
        var turns: [MeetingAskTurn] = []
        var pendingQ: String?
        for m in messages.dropLast() {
            switch m.role {
            case .user:
                pendingQ = m.text
            case .palmy:
                if let q = pendingQ {
                    turns.append(MeetingAskTurn(q: q, a: m.text))
                    pendingQ = nil
                }
            }
        }
        return Array(turns.suffix(4))
    }

    /// The archive digest: query-matched items merged with recent + meeting
    /// items (fields attached), plus every live subscription and reminder.
    /// Retrieval happens on-device; the server only reads this catalog.
    private func buildDigest(for question: String) -> ArchiveAskDigest {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withTimeZone]
        iso.timeZone = calendar.timeZone

        var seen = Set<UUID>()
        var items: [ArchiveAskItem] = []
        func push(_ item: Item) {
            guard item.deletedAt == nil, seen.insert(item.id).inserted,
                  items.count < 32 else { return }
            var fieldMap: [String: String] = [:]
            for f in ((try? repo.fields(itemId: item.id)) ?? []) where f.deletedAt == nil {
                if fieldMap[f.key] == nil { fieldMap[f.key] = String(f.value.prefix(160)) }
            }
            let snippet = item.summary.isEmpty
                ? String(item.rawText.prefix(300))
                : String(item.summary.prefix(300))
            items.append(ArchiveAskItem(
                id: item.id, kind: item.kind.rawValue, title: item.title,
                date: iso.string(from: item.createdAt), fields: fieldMap,
                snippet: snippet.isEmpty ? nil : snippet))
        }
        for item in ((try? index.search(SearchQuery(keywords: question))) ?? []).prefix(10) { push(item) }
        for item in ((try? repo.meetingItems()) ?? []).prefix(8) { push(item) }
        for item in (try? repo.recent(limit: 16)) ?? [] { push(item) }

        let dayFmt = DateFormatter()
        dayFmt.calendar = Calendar(identifier: .gregorian)
        dayFmt.timeZone = calendar.timeZone
        dayFmt.dateFormat = "yyyy-MM-dd"
        let subscriptions = ((try? repo.subscriptions(includeCancelled: false)) ?? []).map {
            ArchiveAskSubscription(
                id: $0.id, itemId: $0.itemId, name: $0.name, amount: $0.amount,
                currency: $0.currency, cycle: $0.cycle.rawValue,
                intervalCount: $0.intervalCount,
                nextRenewal: dayFmt.string(from: $0.nextRenewal),
                status: $0.status.rawValue)
        }
        let live: Set<ReminderState> = [.scheduled, .fired, .suggested]
        let reminders = ((try? repo.reminders(limit: 40)) ?? [])
            .filter { live.contains($0.state) }
            .map {
                ArchiveAskReminder(id: $0.id, itemId: $0.itemId, title: $0.title,
                                   fireAt: $0.fireAt.map { iso.string(from: $0) },
                                   state: $0.state.rawValue)
            }
        return ArchiveAskDigest(items: items, subscriptions: subscriptions,
                                reminders: reminders)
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
