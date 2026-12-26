import Foundation

public struct ReminderDraft: Sendable {
    public var title: String
    public var anchorFieldKey: String?
    public var offsetSeconds: Int?
    public var fireAt: Date?

    public init(title: String, anchorFieldKey: String?, offsetSeconds: Int?, fireAt: Date?) {
        self.title = title
        self.anchorFieldKey = anchorFieldKey
        self.offsetSeconds = offsetSeconds
        self.fireAt = fireAt
    }
}

/// Natural-language subscription parse ("Netflix 260k/tháng ngày 15").
/// Fields are nil when the text gave no clue — the form stays editable.
public struct SubscriptionDraft: Sendable {
    public var name: String
    public var amount: Decimal?
    public var currency: String?
    public var cycle: SubscriptionCycle
    public var intervalCount: Int?
    /// Next charge date resolved by the model; nil = user picks.
    public var nextRenewal: Date?
    public var trialEndsAt: Date?

    public init(name: String, amount: Decimal?, currency: String?,
                cycle: SubscriptionCycle, intervalCount: Int?,
                nextRenewal: Date?, trialEndsAt: Date?) {
        self.name = name
        self.amount = amount
        self.currency = currency
        self.cycle = cycle
        self.intervalCount = intervalCount
        self.nextRenewal = nextRenewal
        self.trialEndsAt = trialEndsAt
    }
}

public enum ProviderError: Error, Sendable {
    case unauthorized
    case rateLimited(retryAfter: TimeInterval?)
    /// 402 quota_exceeded — the weekly plan cap; `resetsAt` is the next
    /// Monday 00:00 in the requester's time zone.
    case quotaExceeded(kind: String, resetsAt: Date?)
    case invalidResponse
    case server(status: Int)
    case offline
}

public protocol ExtractionProvider: Sendable {
    /// `knownTags` biases the model toward the user's existing tags.
    /// `purpose`: "backfill" re-extracts don't count against the weekly
    /// quota; nil (a fresh read) does. `meetingDate` anchors meeting
    /// action-item due dates ("by Friday") — meetings only.
    func extract(text: String, locale: Locale, source: ItemSource?,
                 knownTags: [String], purpose: String?,
                 meetingDate: Date?) async throws -> ExtractionResult
    func parseQuery(_ text: String, now: Date, timeZone: TimeZone) async throws -> SearchQuery
    func parseReminder(_ text: String, now: Date, timeZone: TimeZone) async throws -> ReminderDraft
    /// "Netflix 260k/tháng ngày 15" → prefilled renewal form. Default
    /// impl throws offline so stubs/dicts don't all need it.
    func parseSubscription(_ text: String, now: Date, timeZone: TimeZone) async throws -> SubscriptionDraft
}

public struct OCRResult: Sendable, Equatable {
    public var text: String
    public var confidence: Double
    public init(text: String, confidence: Double) {
        self.text = text
        self.confidence = confidence
    }
}

public extension ExtractionProvider {
    func extract(text: String, locale: Locale, source: ItemSource?) async throws -> ExtractionResult {
        try await extract(text: text, locale: locale, source: source,
                          knownTags: [], purpose: nil, meetingDate: nil)
    }
    func extract(text: String, locale: Locale, source: ItemSource?,
                 knownTags: [String]) async throws -> ExtractionResult {
        try await extract(text: text, locale: locale, source: source,
                          knownTags: knownTags, purpose: nil, meetingDate: nil)
    }
    func parseSubscription(_ text: String, now: Date, timeZone: TimeZone) async throws -> SubscriptionDraft {
        throw ProviderError.offline
    }
}

public protocol OCRProvider: Sendable {
    func recognize(_ image: Data) async throws -> OCRResult
}

public struct OCRRouter: OCRProvider {
    let onDevice: OCRProvider
    let cloud: OCRProvider
    let threshold: Double

    public init(onDevice: OCRProvider, cloud: OCRProvider, threshold: Double = 0.6) {
        self.onDevice = onDevice
        self.cloud = cloud
        self.threshold = threshold
    }

    public func recognize(_ image: Data) async throws -> OCRResult {
        let result = try await onDevice.recognize(image)
        if result.confidence >= threshold {
            return result
        }
        do {
            return try await cloud.recognize(image)
        } catch {
            return result
        }
    }
}

public struct ProxyExtractionProvider: ExtractionProvider, EmbeddingProvider {
    let baseURL: URL
    let deviceToken: @Sendable () async -> String
    let sessionToken: @Sendable () -> String?
    let clientKey: String?
    let session: URLSession

    public init(baseURL: URL, deviceToken: @escaping @Sendable () async -> String,
                session: URLSession, clientKey: String? = nil,
                sessionToken: @escaping @Sendable () -> String? = { nil }) {
        self.baseURL = baseURL
        self.deviceToken = deviceToken
        self.sessionToken = sessionToken
        self.clientKey = clientKey
        self.session = session
    }

    public func extract(text: String, locale: Locale, source: ItemSource?,
                        knownTags: [String] = [], purpose: String? = nil,
                        meetingDate: Date? = nil) async throws -> ExtractionResult {
        var body: [String: Any] = ["text": text, "uiLocale": locale.identifier]
        if let source { body["source"] = source.rawValue }
        if let meetingDate {
            body["meetingDate"] = meetingDate.formatted(.iso8601.year().month().day()
                .dateSeparator(.dash))
        }
        if !knownTags.isEmpty { body["knownTags"] = knownTags }
        if let purpose { body["purpose"] = purpose }
        let data = try await post("/v1/extract", body: body)
        do {
            return try JSONDecoder().decode(ExtractionResult.self, from: data)
        } catch {
            throw ProviderError.invalidResponse
        }
    }

    /// Live STT credential: which engine to use plus its token.
    public enum SttCredential: Equatable {
        case deepgram(accessToken: String)
        case soniox(apiKey: String)

        /// Provider name for logs/metrics — never the token.
        public var kind: String {
            switch self {
            case .deepgram: return "deepgram"
            case .soniox: return "soniox"
            }
        }
    }

    /// `POST /v1/stt-token {"providers":[…]}` — the proxy picks the first
    /// configured provider in the list; nil when STT is unconfigured (503)
    /// or any error — callers fall back to on-device recognition.
    public func sttCredential(providers: [String]) async throws -> SttCredential? {
        let data: Data
        do {
            data = try await post("/v1/stt-token", body: ["providers": providers])
        } catch {
            PerfLog.mark("stt credential error \(error)")
            return nil
        }
        struct DTO: Decodable {
            let provider: String?
            let accessToken: String?
            let apiKey: String?
        }
        guard let dto = try? JSONDecoder().decode(DTO.self, from: data) else {
            return nil
        }
        switch dto.provider {
        case "deepgram":
            if let t = dto.accessToken { return .deepgram(accessToken: t) }
        case "soniox":
            if let k = dto.apiKey { return .soniox(apiKey: k) }
        default:
            break
        }
        return nil
    }

    /// Upload reply: either a pollable job id or an already-finished
    /// transcript (Deepgram responds synchronously).
    public enum SttAsyncUpload: Equatable {
        case job(String)
        case done([MeetingSegment])
    }

    /// One utterance in a /v1/stt/async reply. `speaker` is the engine's
    /// diarization label — a numeric string from Soniox, an int from
    /// Deepgram — decoded leniently. Speaker ids are only consistent
    /// within one uploaded file.
    private struct SttAsyncSeg: Decodable {
        let start: Double
        let text: String
        let speaker: Int?

        private enum CodingKeys: String, CodingKey { case start, text, speaker }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            start = try c.decode(Double.self, forKey: .start)
            text = try c.decode(String.self, forKey: .text)
            if let i = try? c.decode(Int.self, forKey: .speaker) {
                speaker = i
            } else if let s = try? c.decode(String.self, forKey: .speaker) {
                speaker = Int(s.filter(\.isNumber))
            } else {
                speaker = nil
            }
        }

        var segment: MeetingSegment {
            MeetingSegment(seconds: Int(start), text: text, speaker: speaker)
        }
    }

    /// `POST /v1/stt/async` — upload one deferred segment file; returns the
    /// job id to poll via `sttAsyncStatus`, or finished segments directly.
    public func sttAsyncUpload(_ data: Data, language: String?) async throws -> SttAsyncUpload {
        var headers = ["Content-Type": "audio/mp4"]
        if let language, !language.isEmpty { headers["X-Language"] = language }
        let d = try await requestData("/v1/stt/async", method: "POST",
                                      rawBody: data, headers: headers,
                                      transport: Self.sttAsyncSession)
        struct DTO: Decodable { let jobId: String?; let status: String?;
                                let segments: [SttAsyncSeg]? }
        guard let dto = try? JSONDecoder().decode(DTO.self, from: d) else {
            throw ProviderError.invalidResponse
        }
        if let jobId = dto.jobId { return .job(jobId) }
        if dto.status == "done", let segs = dto.segments {
            return .done(segs.map(\.segment))
        }
        throw ProviderError.invalidResponse
    }

    /// `POST /v1/stt/async/status` — nil segments until "done" arrives with
    /// file-relative `[start, text]` utterances.
    public func sttAsyncStatus(jobId: String) async throws -> SttAsyncStatus {
        let d = try await requestData("/v1/stt/async/status", method: "POST",
                                      rawBody: JSONEncoder().encode(["jobId": jobId]),
                                      headers: ["Content-Type": "application/json"],
                                      transport: Self.sttAsyncSession)
        struct DTO: Decodable { let status: String; let segments: [SttAsyncSeg]? }
        guard let dto = try? JSONDecoder().decode(DTO.self, from: d) else {
            throw ProviderError.invalidResponse
        }
        switch dto.status {
        case "done":
            return .done((dto.segments ?? []).map(\.segment))
        case "error": return .error
        default: return .running
        }
    }

    public func polishSpeech(_ text: String, forCapture: Bool = false,
                             deepseek: Bool = false) async throws -> String {
        struct Reply: Decodable { let text: String }
        var body = forCapture ? ["text": text, "mode": "capture"] : ["text": text]
        if deepseek { body["engine"] = "deepseek" }
        let data = try await requestData(
            "/v1/polish", method: "POST", rawBody: JSONEncoder().encode(body),
            headers: ["Content-Type": "application/json"],
            transport: deepseek ? Self.batchPolishSession
                : forCapture ? Self.capturePolishSession : Self.speechPolishSession)
        guard let reply = try? JSONDecoder().decode(Reply.self, from: data) else {
            throw ProviderError.invalidResponse
        }
        return reply.text
    }

    public func stitchSpeech(_ window: LiveMeetingTranscript.Window) async throws -> SpeechStitchResult {
        struct Body: Encodable {
            let mode = "stitch"
            let text: String
            let previous: String
            let gapMs: Int
            let sameSpeaker: Bool?
        }
        let body = Body(text: window.text, previous: window.previous, gapMs: window.gapMs,
                        sameSpeaker: window.sameSpeaker)
        let data = try await requestData(
            "/v1/polish", method: "POST", rawBody: JSONEncoder().encode(body),
            headers: ["Content-Type": "application/json"], transport: Self.speechPolishSession)
        guard let reply = try? JSONDecoder().decode(SpeechStitchResult.self, from: data) else {
            throw ProviderError.invalidResponse
        }
        return reply
    }

    /// `POST /v1/embed` — bge-m3 vectors. `purpose` "query" counts against
    /// the weekly quota, "index" (item vectors) is free.
    public func embed(_ texts: [String], purpose: String = "query") async throws -> [[Float]] {
        let data = try await post("/v1/embed", body: ["texts": texts, "purpose": purpose])
        struct DTO: Decodable { let vectors: [[Double]] }
        guard let dto = try? JSONDecoder().decode(DTO.self, from: data),
              dto.vectors.count == texts.count else {
            throw ProviderError.invalidResponse
        }
        return dto.vectors.map { $0.map(Float.init) }
    }

    public func parseQuery(_ text: String, now: Date, timeZone: TimeZone) async throws -> SearchQuery {
        try await parseQuery(text, now: now, timeZone: timeZone, photoLocations: [])
    }

    public func parseQuery(_ text: String, now: Date, timeZone: TimeZone, photoLocations: [String]) async throws -> SearchQuery {
        var body: [String: Any] = [
            "mode": "query",
            "text": text,
            "now": ISO8601DateFormatter().string(from: now),
            "timeZone": timeZone.identifier,
        ]
        if !photoLocations.isEmpty { body["photoLocations"] = photoLocations }
        let data = try await post("/v1/parse", body: body)
        struct QueryDTO: Decodable {
            let keywords: String?
            let kind: ItemKind?
            let dateFrom: String?
            let dateTo: String?
            let fieldEquals: [String: String]?
            let offTopic: Bool?
            let photoLocation: String?
        }
        let dto: QueryDTO
        do {
            dto = try JSONDecoder().decode(QueryDTO.self, from: data)
        } catch {
            throw ProviderError.invalidResponse
        }
        var q = SearchQuery(keywords: dto.keywords ?? "", kind: dto.kind,
                            fieldEquals: dto.fieldEquals ?? [:],
                            offTopic: dto.offTopic == true, photoLocation: dto.photoLocation)
        if let from = dto.dateFrom, let to = dto.dateTo {
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = timeZone
            let fmt = DateFormatter()
            fmt.calendar = cal
            fmt.dateFormat = "yyyy-MM-dd"
            if let fromDate = fmt.date(from: from), let toDate = fmt.date(from: to) {
                let start = cal.startOfDay(for: fromDate)
                let end = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: toDate))!
                q.dateRange = start...end
            }
        }
        return q
    }

    public func parseReminder(_ text: String, now: Date, timeZone: TimeZone) async throws -> ReminderDraft {
        let data = try await post("/v1/parse", body: [
            "mode": "reminder",
            "text": text,
            "now": ISO8601DateFormatter().string(from: now),
            "timeZone": timeZone.identifier,
        ])
        struct ReminderDTO: Decodable {
            let title: String
            let anchorFieldKey: String?
            let offsetSeconds: Int?
            let fireAt: String?
        }
        let dto: ReminderDTO
        do {
            dto = try JSONDecoder().decode(ReminderDTO.self, from: data)
        } catch {
            throw ProviderError.invalidResponse
        }
        var fireAt: Date? = nil
        if let fireAtString = dto.fireAt {
            let fmt = ISO8601DateFormatter()
            fmt.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            fireAt = fmt.date(from: fireAtString)
                ?? ISO8601DateFormatter().date(from: fireAtString)
            if fireAt == nil { throw ProviderError.invalidResponse }
        }
        return ReminderDraft(title: dto.title, anchorFieldKey: dto.anchorFieldKey,
                             offsetSeconds: dto.offsetSeconds, fireAt: fireAt)
    }

    /// `POST /v1/parse` mode "subscription" — free like reminder parse.
    public func parseSubscription(_ text: String, now: Date, timeZone: TimeZone) async throws -> SubscriptionDraft {
        let data = try await post("/v1/parse", body: [
            "mode": "subscription",
            "text": text,
            "now": ISO8601DateFormatter().string(from: now),
            "timeZone": timeZone.identifier,
        ])
        struct SubscriptionDTO: Decodable {
            let name: String
            let amount: Double?
            let currency: String?
            let cycle: String
            let intervalCount: Int?
            let nextRenewal: String?
            let trialEndsAt: String?
        }
        guard let dto = try? JSONDecoder().decode(SubscriptionDTO.self, from: data),
              let cycle = SubscriptionCycle(rawValue: dto.cycle) else {
            throw ProviderError.invalidResponse
        }
        let fmt = DateFormatter()
        fmt.calendar = Calendar(identifier: .gregorian)
        fmt.timeZone = timeZone
        fmt.dateFormat = "yyyy-MM-dd"
        func day(_ s: String?) -> Date? { s.flatMap { fmt.date(from: $0) } }
        return SubscriptionDraft(
            name: dto.name,
            amount: dto.amount.map { Decimal($0) },
            currency: dto.currency,
            cycle: cycle,
            intervalCount: dto.intervalCount,
            nextRenewal: day(dto.nextRenewal),
            trialEndsAt: day(dto.trialEndsAt))
    }

    /// `POST /v1/meeting/summarize` — re-render the summary in a chosen
    /// style/tone/length. Counts as one AI use (402 → quotaExceeded).
    public func summarizeMeeting(transcript: String, style: String, tone: String,
                                 length: String, meetingDate: Date?,
                                 uiLocale: Locale,
                                 language: String? = nil,
                                 customFormat: String? = nil) async throws -> MeetingSummaryResult {
        let body = summaryBody(transcript: transcript, style: style, tone: tone, length: length,
                               meetingDate: meetingDate, uiLocale: uiLocale, language: language,
                               customFormat: customFormat)
        let data = try await post("/v1/meeting/summarize", body: body)
        guard let dto = try? JSONDecoder().decode(MeetingSummaryDTO.self, from: data) else {
            throw ProviderError.invalidResponse
        }
        return dto.result
    }

    public func summarizeMeetingStream(
        transcript: String, style: String, tone: String, length: String, meetingDate: Date?,
        uiLocale: Locale, language: String? = nil, customFormat: String? = nil
    ) -> AsyncThrowingStream<MeetingSummaryEvent, Error> {
        var body = summaryBody(transcript: transcript, style: style, tone: tone, length: length,
                               meetingDate: meetingDate, uiLocale: uiLocale, language: language,
                               customFormat: customFormat)
        body["stream"] = true
        return streamEvents("/v1/meeting/summarize", body: body, session: Self.meetingSummarySession,
                            decode: Self.summaryEvent)
    }

    static func summaryEvent(_ frame: SSEFrame) -> MeetingSummaryEvent? {
        switch frame.event {
        case "delta": return (try? JSONDecoder().decode(TextDelta.self, from: Data(frame.data.utf8))).map { .delta($0.t) }
        case "done": return (try? JSONDecoder().decode(MeetingSummaryDTO.self, from: Data(frame.data.utf8))).map { .done($0.result) }
        case "error": return .error(code: streamErrorCode(frame))
        default: return nil
        }
    }

    private func summaryBody(transcript: String, style: String, tone: String, length: String,
                             meetingDate: Date?, uiLocale: Locale, language: String?,
                             customFormat: String?) -> [String: Any] {
        var body: [String: Any] = ["transcript": transcript, "style": style,
                                   "tone": tone, "length": length,
                                   "uiLocale": uiLocale.identifier]
        if let language, !language.isEmpty { body["language"] = language }
        if style == "custom", let customFormat { body["customFormat"] = customFormat }
        if let meetingDate {
            body["meetingDate"] = meetingDate.formatted(.iso8601.year().month().day()
                .dateSeparator(.dash))
        }
        return body
    }

    private struct MeetingSummaryDTO: Decodable {
        struct Action: Decodable {
            let text: String
            let owner: String?
            let due: String?
        }
        let title: String?
        let emailSubject: String?
        let sections: [MeetingSummaryResult.Section]
        let actionItems: [Action]
        let decisions: [String]

        var result: MeetingSummaryResult {
            .init(title: title, emailSubject: emailSubject, sections: sections,
                  actionItems: actionItems.map { .init(title: $0.text, owner: $0.owner, dueDate: $0.due) },
                  decisions: decisions)
        }
    }

    /// `POST /v1/meeting/ask` — Q&A over client-retrieved transcript
    /// windows. 1 AI use (off-topic refusals cost half; 402 → quotaExceeded).
    private struct MeetingAskDTO: Decodable {
        struct C: Decodable { let meetingId: String?; let start: Int?; let quote: String? }
        struct A: Decodable { let text: String; let due: String? }
        struct E: Decodable { let subject: String; let body: String }
        let answer: String
        let citations: [C]?
        let followups: [String]?
        let actionItems: [A]?
        let email: E?
        let offTopic: Bool?

        var result: MeetingAskResult {
            MeetingAskResult(
                answer: answer,
                citations: (citations ?? []).map {
                    .init(meetingId: $0.meetingId, start: $0.start, quote: $0.quote ?? "")
                },
                followups: followups ?? [],
                actionItems: actionItems?.map {
                    MeetingActionItem(title: $0.text, owner: nil, dueDate: $0.due)
                },
                email: email.map { .init(subject: $0.subject, body: $0.body) },
                offTopic: offTopic ?? false)
        }
    }

    private func askBody(question: String, context: [MeetingAskWindow],
                         meetings: [MeetingCatalogEntry],
                         history: [MeetingAskTurn], language: String?,
                         uiLocale: Locale) -> [String: Any] {
        var body: [String: Any] = [
            "question": question,
            "context": context.map { w -> [String: Any] in
                var d: [String: Any] = ["start": w.start, "text": w.text]
                if let id = w.meetingId { d["meetingId"] = id }
                return d
            },
            "meetings": meetings.map { m -> [String: Any] in
                var d: [String: Any] = ["meetingId": m.meetingId, "title": m.title,
                                        "date": m.date]
                if let s = m.durationSeconds { d["durationSeconds"] = s }
                if let s = m.summary { d["summary"] = s }
                return d
            },
            "history": history.map { ["q": $0.q, "a": $0.a] },
            "uiLocale": uiLocale.identifier,
        ]
        if let language, !language.isEmpty { body["language"] = language }
        let fmt = ISO8601DateFormatter()
        fmt.formatOptions = [.withInternetDateTime, .withTimeZone]
        fmt.timeZone = .current
        body["now"] = fmt.string(from: Date())
        body["timeZone"] = TimeZone.current.identifier
        return body
    }

    public func askMeeting(question: String, context: [MeetingAskWindow],
                           meetings: [MeetingCatalogEntry] = [],
                           history: [MeetingAskTurn], language: String? = nil,
                           uiLocale: Locale) async throws -> MeetingAskResult {
        let body = askBody(question: question, context: context,
                           meetings: meetings, history: history,
                           language: language, uiLocale: uiLocale)
        let data = try await post("/v1/meeting/ask", body: body)
        guard let dto = try? JSONDecoder().decode(MeetingAskDTO.self, from: data) else {
            throw ProviderError.invalidResponse
        }
        return dto.result
    }

    /// Streaming variant (`Accept: text/event-stream`): yields `delta` events
    /// as the answer generates, then one `done` with the validated payload
    /// (citations/followups/actionItems/email). `error` carries the server
    /// code; a mid-stream drop finishes the sequence. Same charging as the
    /// JSON path.
    public func askMeetingStream(
        question: String, context: [MeetingAskWindow],
        meetings: [MeetingCatalogEntry] = [],
        history: [MeetingAskTurn], language: String? = nil,
        uiLocale: Locale
    ) -> AsyncThrowingStream<MeetingAskEvent, Error> {
        let body = askBody(question: question, context: context,
                           meetings: meetings, history: history,
                           language: language, uiLocale: uiLocale)
        return streamEvents("/v1/meeting/ask", body: body, session: Self.aiSession) { frame in
            switch frame.event {
            case "delta": return (try? JSONDecoder().decode(TextDelta.self, from: Data(frame.data.utf8))).map { .delta($0.t) }
            case "done": return (try? JSONDecoder().decode(MeetingAskDTO.self, from: Data(frame.data.utf8))).map { .done($0.result) }
            case "error": return .error(code: Self.streamErrorCode(frame))
            default: return nil
            }
        }
    }

    private struct TextDelta: Decodable { let t: String }

    /// `POST /v1/ask` — Q&A over a client-built archive digest
    /// (items/subscriptions/reminders). 1 AI use (off-topic refusals cost
    /// half; 402 → quotaExceeded).
    public func askArchive(question: String, digest: ArchiveAskDigest,
                           history: [MeetingAskTurn], language: String? = nil,
                           uiLocale: Locale) async throws -> ArchiveAskResult {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withTimeZone]
        iso.timeZone = .current
        var body: [String: Any] = [
            "question": question,
            "items": digest.items.map { i -> [String: Any] in
                var d: [String: Any] = ["id": i.id.uuidString, "kind": i.kind,
                                        "title": i.title, "date": i.date]
                if !i.fields.isEmpty { d["fields"] = i.fields }
                if let s = i.snippet { d["snippet"] = s }
                return d
            },
            "subscriptions": digest.subscriptions.map { s -> [String: Any] in
                var d: [String: Any] = ["id": s.id.uuidString, "name": s.name,
                                        "amount": s.amount, "currency": s.currency,
                                        "cycle": s.cycle, "intervalCount": s.intervalCount,
                                        "nextRenewal": s.nextRenewal, "status": s.status]
                if let id = s.itemId { d["itemId"] = id.uuidString }
                return d
            },
            "reminders": digest.reminders.map { r -> [String: Any] in
                var d: [String: Any] = ["id": r.id.uuidString, "title": r.title,
                                        "state": r.state]
                if let id = r.itemId { d["itemId"] = id.uuidString }
                if let f = r.fireAt { d["fireAt"] = f }
                return d
            },
            "history": history.map { ["q": $0.q, "a": $0.a] },
            "uiLocale": uiLocale.identifier,
            "now": iso.string(from: Date()),
            "timeZone": TimeZone.current.identifier,
        ]
        if let language, !language.isEmpty { body["language"] = language }
        let data = try await post("/v1/ask", body: body)
        struct DTO: Decodable {
            let answer: String
            let itemIds: [String]?
            let followups: [String]?
            let offTopic: Bool?
        }
        guard let dto = try? JSONDecoder().decode(DTO.self, from: data) else {
            throw ProviderError.invalidResponse
        }
        return ArchiveAskResult(
            answer: dto.answer,
            itemIds: (dto.itemIds ?? []).compactMap(UUID.init(uuidString:)),
            followups: dto.followups ?? [],
            offTopic: dto.offTopic ?? false)
    }

    private static func streamErrorCode(_ frame: SSEFrame) -> String {
        struct StreamError: Decodable { let code: String }
        return (try? JSONDecoder().decode(StreamError.self, from: Data(frame.data.utf8)))?.code ?? "unknown"
    }

    private func streamEvents<Event: Sendable>(
        _ path: String, body: [String: Any], session: URLSession, decode: @escaping @Sendable (SSEFrame) -> Event?
    ) -> AsyncThrowingStream<Event, Error> {
        let raw = try? JSONSerialization.data(withJSONObject: body)
        return AsyncThrowingStream { continuation in
            func yield(_ frame: SSEFrame) {
                if let event = decode(frame) { continuation.yield(event) }
            }
            let task = Task {
                defer { continuation.finish() }
                let request = await makeRequest(
                    path, method: "POST", rawBody: raw,
                    headers: ["Content-Type": "application/json",
                              "Accept": "text/event-stream"])
                let bytes: URLSession.AsyncBytes
                let response: URLResponse
                do {
                    (bytes, response) = try await session.bytes(for: request)
                } catch let e as URLError {
                    switch e.code {
                    case .notConnectedToInternet, .timedOut, .networkConnectionLost,
                         .cannotConnectToHost:
                        continuation.finish(throwing: ProviderError.offline)
                    default:
                        continuation.finish(throwing: e)
                    }
                    return
                }
                guard let http = response as? HTTPURLResponse else {
                    continuation.finish(throwing: ProviderError.invalidResponse)
                    return
                }
                guard (200..<300).contains(http.statusCode) else {
                    var data = Data()
                    do { for try await b in bytes { data.append(b) } } catch {}
                    continuation.finish(throwing: Self.httpError(http, data: data))
                    return
                }
                if http.mimeType == "application/json" {
                    do {
                        var data = Data()
                        for try await b in bytes { data.append(b) }
                        yield(SSEFrame(event: "done", data: String(decoding: data, as: UTF8.self)))
                    } catch {
                        continuation.finish(throwing: error)
                    }
                    return
                }
                var parser = SSEParser()
                do {
                    // Not `bytes.lines`: it drops empty lines, and SSE frames
                    // end on an empty line — every event would merge into one.
                    var line = Data()
                    for try await b in bytes {
                        guard b == UInt8(ascii: "\n") else { line.append(b); continue }
                        if line.last == UInt8(ascii: "\r") { line.removeLast() }
                        let l = String(decoding: line, as: UTF8.self)
                        line.removeAll(keepingCapacity: true)
                        for frame in parser.feed(l + "\n") {
                            yield(frame)
                        }
                    }
                    if !line.isEmpty {
                        for frame in parser.feed(String(decoding: line, as: UTF8.self) + "\n") {
                            yield(frame)
                        }
                    }
                } catch {
                    continuation.finish(throwing: error)
                    return
                }
                if let frame = parser.finish() {
                    yield(frame)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    public func refineMeetingNotes(_ text: String, mode: MeetingNotesRefinement,
                                   interfaceLanguage: String, now: Date,
                                   timeZone: TimeZone) async throws -> MeetingNotesRefinement.Result {
        let date = DateFormatter()
        date.locale = Locale(identifier: "en_US_POSIX")
        date.calendar = Calendar(identifier: .gregorian)
        date.timeZone = timeZone
        date.dateFormat = "yyyy-MM-dd"
        let data = try await post("/v1/meeting/refine", body: [
            "text": text, "mode": mode.rawValue, "uiLocale": interfaceLanguage,
            "localDate": date.string(from: now),
        ])
        guard let result = try? JSONDecoder().decode(MeetingNotesRefinement.Result.self, from: data) else {
            throw ProviderError.invalidResponse
        }
        return result
    }

    /// `POST /v1/format` — style a dictated take (message/email/note/bullets).
    /// Keeps the input language; email may add a subject. 1 AI use
    /// (402 → quotaExceeded).
    public func formatDictation(text: String, style: String, tone: String,
                                language: String? = nil,
                                uiLocale: Locale) async throws -> (text: String, subject: String?) {
        var body: [String: Any] = ["text": text, "style": style, "tone": tone,
                                   "uiLocale": uiLocale.identifier]
        if let language, !language.isEmpty { body["language"] = language }
        let data = try await post("/v1/format", body: body)
        struct DTO: Decodable { let text: String; let subject: String? }
        guard let dto = try? JSONDecoder().decode(DTO.self, from: data) else {
            throw ProviderError.invalidResponse
        }
        return (dto.text, dto.subject)
    }

    public func reviseEmail(_ draft: EmailDraft, instruction: String, tone: String) async throws -> EmailDraft {
        let data = try await post("/v1/format", body: [
            "style": "email", "tone": tone, "instruction": instruction,
            "subject": draft.subject, "text": draft.body,
        ])
        struct DTO: Decodable { let text: String; let subject: String }
        guard let dto = try? JSONDecoder().decode(DTO.self, from: data) else {
            throw ProviderError.invalidResponse
        }
        let revised = EmailDraft(subject: dto.subject, body: dto.text)
        guard !revised.subject.isEmpty, !revised.body.isEmpty else { throw ProviderError.invalidResponse }
        return revised
    }

    /// `GET /v1/usage` — plan + weekly meters for the requester's subject.
    public func usage() async throws -> UsageStatus {
        let data = try await requestData("/v1/usage", method: "GET", body: nil)
        do {
            return try JSONDecoder().decode(UsageStatus.self, from: data)
        } catch {
            throw ProviderError.invalidResponse
        }
    }

    /// `POST /v1/usage/voice` — report a finished dictation take.
    /// Best-effort: callers ignore errors.
    public func reportVoice(words: Int, seconds: Int) async {
        _ = try? await requestData("/v1/usage/voice", method: "POST",
                                   body: ["words": words, "seconds": seconds])
    }

    /// `GET /v1/referral` — my share code + referral stats. Needs a session.
    public func referral() async throws -> ReferralStatus {
        let data = try await requestData("/v1/referral", method: "GET", body: nil)
        guard let dto = try? JSONDecoder().decode(ReferralStatus.self, from: data) else {
            throw ProviderError.invalidResponse
        }
        return dto
    }

    /// `POST /v1/referral/redeem` — enter a friend's code once. 404 =
    /// unknown code, 409 = own code or already redeemed.
    public func redeemReferral(code: String) async throws {
        _ = try await requestData("/v1/referral/redeem", method: "POST",
                                  body: ["code": code])
    }

    /// `POST /v1/share` — snapshot the meeting into a public link.
    /// Transcript is opt-in; the default link is summary-only. `isPrivate`
    /// mints a 6-digit PIN — viewers must enter it once to open the page.
    public func createShare(itemId: UUID, includeTranscript: Bool = false,
                            isPrivate: Bool = false) async throws -> MeetingShare {
        let data = try await requestData("/v1/share", method: "POST",
                                         body: ["itemId": itemId.uuidString.lowercased(),
                                                "transcript": includeTranscript,
                                                "private": isPrivate])
        guard let dto = try? JSONDecoder().decode(MeetingShare.self, from: data) else {
            throw ProviderError.invalidResponse
        }
        return dto
    }

    /// `GET /v1/shares` — the caller's live links (for revoke UI).
    public func listShares() async throws -> [ShareRef] {
        let data = try await requestData("/v1/shares", method: "GET", body: nil)
        struct DTO: Decodable { let shares: [ShareRef] }
        guard let dto = try? JSONDecoder().decode(DTO.self, from: data) else {
            throw ProviderError.invalidResponse
        }
        return dto.shares
    }

    /// `DELETE /v1/share/:id` — revoke a link (owner only).
    public func deleteShare(id: String) async throws {
        _ = try await requestData("/v1/share/\(id)", method: "DELETE", body: nil)
    }

    /// `POST /v1/plan/refresh` — the Worker pulls the RevenueCat
    /// subscriber and upserts the plan. Needs a session.
    public func refreshPlan() async throws -> String {
        let data = try await requestData("/v1/plan/refresh", method: "POST", body: [:])
        struct DTO: Decodable { let plan: String }
        guard let dto = try? JSONDecoder().decode(DTO.self, from: data) else {
            throw ProviderError.invalidResponse
        }
        return dto.plan
    }

    private func post(_ path: String, body: [String: Any]) async throws -> Data {
        try await requestData(path, method: "POST", body: body)
    }

    private func requestData(_ path: String, method: String,
                             body: [String: Any]?) async throws -> Data {
        let raw = body.flatMap { try? JSONSerialization.data(withJSONObject: $0) }
        return try await requestData(path, method: method, rawBody: raw,
                                     headers: ["Content-Type": "application/json"])
    }

    /// Dedicated session for AI calls: 30 s per request, 45 s total for a
    /// streamed response.
    private static let aiSession: URLSession = {
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 30
        c.timeoutIntervalForResource = 45
        return URLSession(configuration: c)
    }()

    private static let meetingSummarySession: URLSession = {
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 120
        c.timeoutIntervalForResource = 240
        return URLSession(configuration: c)
    }()

    private static let speechPolishSession = makePolishSession(timeout: 2.5)
    private static let capturePolishSession = makePolishSession(timeout: 3.5)
    /// Post-meeting DeepSeek batches rewrite whole chunks — far beyond the
    /// 2.5s live-polish budget, but still bounded so a hang can't wedge
    /// the deferred transcriber.
    private static let batchPolishSession = makePolishSession(timeout: 30)
    /// Async-STT upload + status polling must stay bounded — the shared
    /// session's 7-day resource timeout let a stalled request wedge the
    /// whole deferred queue behind one item.
    private static let sttAsyncSession: URLSession = {
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 45
        c.timeoutIntervalForResource = 120
        return URLSession(configuration: c)
    }()

    private static func makePolishSession(timeout: TimeInterval) -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = timeout
        config.allowsConstrainedNetworkAccess = false
        return URLSession(configuration: config)
    }

    private func makeRequest(_ path: String, method: String,
                             rawBody: Data?,
                             headers: [String: String]) async -> URLRequest {
        var request = URLRequest(url: baseURL.appendingPathComponent(path))
        request.httpMethod = method
        for (k, v) in headers { request.setValue(v, forHTTPHeaderField: k) }
        request.setValue(await deviceToken(), forHTTPHeaderField: "X-Device-Token")
        // Quota weeks are keyed on the requester's local Monday boundary.
        request.setValue(TimeZone.current.identifier, forHTTPHeaderField: "X-Time-Zone")
        if let token = sessionToken(), !token.isEmpty {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        if let clientKey, !clientKey.isEmpty {
            request.setValue(clientKey, forHTTPHeaderField: "X-Palmy-Key")
        }
        request.httpBody = rawBody
        return request
    }

    private func requestData(_ path: String, method: String,
                             rawBody: Data?,
                             headers: [String: String], transport: URLSession? = nil) async throws -> Data {
        let request = await makeRequest(path, method: method, rawBody: rawBody,
                                        headers: headers)

        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await (transport ?? session).data(for: request)
        } catch let e as URLError {
            switch e.code {
            case .notConnectedToInternet, .timedOut, .networkConnectionLost, .cannotConnectToHost:
                throw ProviderError.offline
            default:
                throw e
            }
        }
        guard let http = response as? HTTPURLResponse else {
            throw ProviderError.invalidResponse
        }
        guard (200..<300).contains(http.statusCode) else {
            throw Self.httpError(http, data: data)
        }
        return data
    }

    private static func httpError(_ http: HTTPURLResponse, data: Data) -> Error {
        switch http.statusCode {
        case 401:
            return ProviderError.unauthorized
        case 402:
            struct Quota: Decodable { let kind: String?; let resetsAt: String? }
            let q = try? JSONDecoder().decode(Quota.self, from: data)
            let resetsAt = q?.resetsAt.flatMap {
                let formatter = ISO8601DateFormatter()
                formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
                return formatter.date(from: $0) ?? ISO8601DateFormatter().date(from: $0)
            }
            return ProviderError.quotaExceeded(kind: q?.kind ?? "ai", resetsAt: resetsAt)
        case 429:
            let retryAfter = http.value(forHTTPHeaderField: "Retry-After").flatMap(TimeInterval.init)
            return ProviderError.rateLimited(retryAfter: retryAfter)
        default:
            return ProviderError.server(status: http.statusCode)
        }
    }
}

/// `GET /v1/usage` reply — plan, week window and both meters.
public struct UsageStatus: Codable, Sendable, Equatable {
    public struct WeekWindow: Codable, Sendable, Equatable {
        public var start: String
        public var resetsAt: String
    }
    public struct AiMeter: Codable, Sendable, Equatable {
        public var used: Int
        public var limit: Int
    }
    public struct VoiceMeter: Codable, Sendable, Equatable {
        public var words: Int
        public var wordLimit: Int
        public var seconds: Int
        public var secondLimit: Int
    }
    public var plan: String
    public var expiresAt: String?
    public var week: WeekWindow
    public var ai: AiMeter
    public var voice: VoiceMeter

    public var isPro: Bool { plan == "pro" }
    /// The closer voice limit drives the meter.
    public var voiceFraction: Double {
        max(Double(voice.words) / Double(max(1, voice.wordLimit)),
            Double(voice.seconds) / Double(max(1, voice.secondLimit)))
    }
}

/// `POST /v1/share` reply — the public link the server minted.
public struct MeetingShare: Codable, Sendable, Equatable {
    public var id: String
    public var url: String
    /// Epoch ms — links die 30 days after creation.
    public var expiresAt: Int?
    /// 6-digit code when the link was created as private — hand it to viewers.
    public var pin: String?

    public init(id: String, url: String, expiresAt: Int? = nil, pin: String? = nil) {
        self.id = id
        self.url = url
        self.expiresAt = expiresAt
        self.pin = pin
    }
}

/// `GET /v1/shares` row — a live link, for the revoke UI.
public struct ShareRef: Codable, Sendable, Equatable {
    public var id: String
    public var itemId: String
    public var createdAt: Int
    public var expiresAt: Int?
    /// Present when the link is private — the owner needs it to hand out.
    public var pin: String?

    public init(id: String, itemId: String, createdAt: Int, expiresAt: Int? = nil,
                pin: String? = nil) {
        self.id = id
        self.itemId = itemId
        self.createdAt = createdAt
        self.expiresAt = expiresAt
        self.pin = pin
    }
}

/// `GET /v1/referral` reply — my share code, join count and the bonus the
/// server already folds into my weekly limits.
public struct ReferralStatus: Codable, Sendable, Equatable {
    public struct Bonus: Codable, Sendable, Equatable {
        public var ai: Int
        public var voiceWords: Int
        public var voiceSeconds: Int

        public init(ai: Int, voiceWords: Int, voiceSeconds: Int) {
            self.ai = ai
            self.voiceWords = voiceWords
            self.voiceSeconds = voiceSeconds
        }
    }
    public var code: String
    public var joined: Int
    public var bonus: Bonus
    public var perFriend: Bonus
    public var maxFriends: Int

    public init(code: String, joined: Int, bonus: Bonus, perFriend: Bonus, maxFriends: Int) {
        self.code = code
        self.joined = joined
        self.bonus = bonus
        self.perFriend = perFriend
        self.maxFriends = maxFriends
    }

    /// `AB12CD34` → `AB12-CD34` — grouped for humans.
    public var prettyCode: String {
        code.count == 8 ? "\(code.prefix(4))-\(code.suffix(4))" : code
    }
}
