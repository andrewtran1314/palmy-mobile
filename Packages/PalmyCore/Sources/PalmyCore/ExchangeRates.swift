import Foundation

/// Monthly FX table for the Renewals dashboard — converts every
/// subscription into the user's display currency. Precision doesn't need
/// to be real-time: the app refreshes when the snapshot is older than
/// `ExchangeRateStore.staleAfter` (30 days) and falls back to the bundled
/// table before first sync or offline.
public struct ExchangeRates: Codable, Sendable, Equatable {
    /// Base of `table` — always "USD": `table[c]` = units of c per 1 USD.
    public var base: String
    /// When this table was fetched — staleness drives the next refresh.
    public var asOf: Date
    public var table: [String: Decimal]

    public init(base: String = "USD", asOf: Date, table: [String: Decimal]) {
        self.base = base
        self.asOf = asOf
        self.table = table
    }

    /// `amount` in `from` → `to`, through the USD pivot. nil when either
    /// side has no rate — callers keep those currencies out of the totals.
    public func convert(_ amount: Decimal, from: String, to: String) -> Decimal? {
        if from == to { return amount }
        guard let f = table[from], let t = table[to], f > 0 else { return nil }
        return amount / f * t
    }

    /// Shipped snapshot (approx. Dec-2025) so first launch and offline
    /// still convert rather than hiding foreign-currency subscriptions.
    /// Numbers just need to be close — the dashboard is an estimate.
    public static let fallback = ExchangeRates(asOf: .distantPast, table: [
        "USD": 1, "VND": 25_400, "EUR": 0.86, "GBP": 0.75, "JPY": 157,
        "KRW": 1_470, "SGD": 1.29, "AUD": 1.52, "BRL": 5.40, "THB": 32.0,
        "CAD": 1.38, "HKD": 7.78, "INR": 85.0, "PHP": 58.0, "TWD": 32.0,
        "CHF": 0.80, "CNY": 7.05, "IDR": 16_200, "MYR": 4.20, "NZD": 1.70,
    ])
}

/// Fetches + caches the FX table from `GET /v1/fx`. UserDefaults is enough —
/// the payload is ~4 KB and only the app (not extensions) reads it.
public struct ExchangeRateStore: @unchecked Sendable {
    static let key = "palmy.fxRates"
    /// Monthly cadence — the Worker's own upstream is edge-cached the same way.
    public static let staleAfter: TimeInterval = 30 * 86_400

    private let defaults: UserDefaults
    private let url: URL
    private let fetcher: @Sendable (URL) async throws -> Data
    private let now: @Sendable () -> Date

    public init(defaults: UserDefaults = .standard,
                url: URL = URL(string: "https://palmy-proxy.andrew-tran131415.workers.dev/v1/fx")!,
                fetcher: @escaping @Sendable (URL) async throws -> Data = {
                    try await URLSession.shared.data(from: $0).0
                },
                now: @escaping @Sendable () -> Date = Date.init) {
        self.defaults = defaults
        self.url = url
        self.fetcher = fetcher
        self.now = now
    }

    /// Last fetched snapshot, or the bundled table when nothing was fetched.
    public var rates: ExchangeRates {
        if let data = defaults.data(forKey: Self.key),
           let r = try? JSONDecoder().decode(ExchangeRates.self, from: data) {
            return r
        }
        return .fallback
    }

    /// Fetches a fresh table when the cached one is older than a month.
    /// Failures keep the current rates — an estimate is still useful.
    @discardableResult
    public func refreshIfStale() async -> ExchangeRates {
        let current = rates
        guard now().timeIntervalSince(current.asOf) > Self.staleAfter else { return current }
        struct Wire: Decodable { let base: String; let asOf: Int; let rates: [String: Double] }
        guard let wire = try? await fetcher(url),
              let w = try? JSONDecoder().decode(Wire.self, from: wire),
              !w.rates.isEmpty else { return current }
        let fresh = ExchangeRates(base: w.base,
                                  asOf: Date(timeIntervalSince1970: TimeInterval(w.asOf) / 1000),
                                  table: w.rates.mapValues { Decimal($0) })
        guard fresh.asOf > current.asOf else { return current }
        if let data = try? JSONEncoder().encode(fresh) {
            defaults.set(data, forKey: Self.key)
        }
        return fresh
    }
}
