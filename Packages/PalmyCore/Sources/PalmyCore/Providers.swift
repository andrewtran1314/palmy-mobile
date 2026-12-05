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

public enum ProviderError: Error, Sendable {
    case unauthorized
    case rateLimited(retryAfter: TimeInterval?)
    case invalidResponse
    case server(status: Int)
    case offline
}

public protocol ExtractionProvider: Sendable {
    /// `knownTags` biases the model toward the user's existing tags.
    func extract(text: String, locale: Locale, source: ItemSource?,
                 knownTags: [String]) async throws -> ExtractionResult
    func parseQuery(_ text: String, now: Date, timeZone: TimeZone) async throws -> SearchQuery
    func parseReminder(_ text: String, now: Date, timeZone: TimeZone) async throws -> ReminderDraft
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
        try await extract(text: text, locale: locale, source: source, knownTags: [])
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
    let clientKey: String?
    let session: URLSession

    public init(baseURL: URL, deviceToken: @escaping @Sendable () async -> String,
                session: URLSession, clientKey: String? = nil) {
        self.baseURL = baseURL
        self.deviceToken = deviceToken
        self.clientKey = clientKey
        self.session = session
    }

    public func extract(text: String, locale: Locale, source: ItemSource?,
                        knownTags: [String] = []) async throws -> ExtractionResult {
        var body: [String: Any] = ["text": text, "locale": locale.identifier]
        if let source { body["source"] = source.rawValue }
        if !knownTags.isEmpty { body["knownTags"] = knownTags }
        let data = try await post("/v1/extract", body: body)
        do {
            return try JSONDecoder().decode(ExtractionResult.self, from: data)
        } catch {
            throw ProviderError.invalidResponse
        }
    }

    /// `POST /v1/stt-token` — short-lived Soniox key, or nil when the proxy
    /// has no STT key configured (503) or any error — callers fall back.
    public func sttToken() async throws -> String? {
        let data: Data
        do {
            data = try await post("/v1/stt-token", body: [:])
        } catch {
            return nil
        }
        struct DTO: Decodable { let apiKey: String }
        return (try? JSONDecoder().decode(DTO.self, from: data))?.apiKey
    }

    /// `POST /v1/embed` — bge-m3 query/document vectors.
    public func embed(_ texts: [String]) async throws -> [[Float]] {
        let data = try await post("/v1/embed", body: ["texts": texts])
        struct DTO: Decodable { let vectors: [[Double]] }
        guard let dto = try? JSONDecoder().decode(DTO.self, from: data),
              dto.vectors.count == texts.count else {
            throw ProviderError.invalidResponse
        }
        return dto.vectors.map { $0.map(Float.init) }
    }

    public func parseQuery(_ text: String, now: Date, timeZone: TimeZone) async throws -> SearchQuery {
        let data = try await post("/v1/parse", body: [
            "mode": "query",
            "text": text,
            "now": ISO8601DateFormatter().string(from: now),
            "timeZone": timeZone.identifier,
        ])
        struct QueryDTO: Decodable {
            let keywords: String
            let kind: ItemKind?
            let dateFrom: String?
            let dateTo: String?
            let fieldEquals: [String: String]
        }
        let dto: QueryDTO
        do {
            dto = try JSONDecoder().decode(QueryDTO.self, from: data)
        } catch {
            throw ProviderError.invalidResponse
        }
        var q = SearchQuery(keywords: dto.keywords, kind: dto.kind, fieldEquals: dto.fieldEquals)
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

    private func post(_ path: String, body: [String: Any]) async throws -> Data {
        var request = URLRequest(url: baseURL.appendingPathComponent(path))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(await deviceToken(), forHTTPHeaderField: "X-Device-Token")
        if let clientKey, !clientKey.isEmpty {
            request.setValue(clientKey, forHTTPHeaderField: "X-Palmy-Key")
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await session.data(for: request)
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
        switch http.statusCode {
        case 200..<300:
            return data
        case 401:
            throw ProviderError.unauthorized
        case 429:
            let retryAfter = http.value(forHTTPHeaderField: "Retry-After").flatMap(TimeInterval.init)
            throw ProviderError.rateLimited(retryAfter: retryAfter)
        default:
            throw ProviderError.server(status: http.statusCode)
        }
    }
}
