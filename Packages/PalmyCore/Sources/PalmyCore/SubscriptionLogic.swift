import Foundation

/// Pure renewal math for subscriptions — no db access, fully testable.
public enum SubscriptionLogic {

    /// Advance `from` by one cycle interval, honoring the month-end anchor:
    /// a sub anchored on day 31 lands on 28/29/30 in short months and comes
    /// back to 31 when the month allows.
    public static func advance(from date: Date, cycle: SubscriptionCycle,
                               interval: Int, anchorDay: Int,
                               calendar: Calendar = .init(identifier: .gregorian)) -> Date {
        let n = max(1, interval)
        switch cycle {
        case .week:
            return calendar.date(byAdding: .day, value: 7 * n, to: date) ?? date
        case .year:
            // Yearly: keep month+anchor day (leap Feb 29 -> Feb 28 on off-years).
            let c = calendar.dateComponents([.year, .month], from: date)
            let year = (c.year ?? 2000) + n
            return clampedDay(year: year, month: c.month ?? 1, day: anchorDay,
                              calendar: calendar) ?? date
        case .month, .custom:
            // Monthly: total months ahead, keep the anchor day clamped.
            let c = calendar.dateComponents([.year, .month], from: date)
            let total = ((c.year ?? 2000) * 12 + (c.month ?? 1) - 1) + n
            let year = total / 12
            let month = total % 12 + 1
            return clampedDay(year: year, month: month, day: anchorDay,
                              calendar: calendar) ?? date
        }
    }

    /// Auto-advance: skip renewals that already passed (keeps the latest).
    public static func advancePast(_ sub: Subscription, now: Date,
                                   calendar: Calendar = .init(identifier: .gregorian)) -> Subscription? {
        guard sub.status == .active else { return nil }
        var d = sub.nextRenewal
        var changed = false
        var guardCount = 0
        while calendar.startOfDay(for: d) < calendar.startOfDay(for: now) && guardCount < 500 {
            d = advance(from: d, cycle: sub.cycle, interval: sub.intervalCount,
                        anchorDay: sub.anchorDay, calendar: calendar)
            changed = true
            guardCount += 1
        }
        guard changed else { return nil }
        var s = sub
        s.nextRenewal = d
        return s
    }

    /// Decimal amount parsed locale-free ("1.250.000" or "1250000.00" both read).
    public static func parseAmount(_ s: String) -> Decimal {
        let cleaned = s
            .replacingOccurrences(of: "[^0-9,.-]", with: "", options: .regularExpression)
        let dots = cleaned.filter { $0 == "." }.count
        let commas = cleaned.filter { $0 == "," }.count
        var work = cleaned
        if dots > 1 {
            // repeated separator is a thousands group: "1.250.000" -> 1250000
            work = work.replacingOccurrences(of: ".", with: "")
        } else if commas > 1 {
            work = work.replacingOccurrences(of: ",", with: "")
        } else if dots == 1 && commas == 1 {
            // last separator is the decimal mark, the other groups
            if cleaned.lastIndex(of: ",")! > cleaned.lastIndex(of: ".")! {
                work = work.replacingOccurrences(of: ".", with: "")
            } else {
                work = work.replacingOccurrences(of: ",", with: "")
            }
        }
        return Decimal(string: work.replacingOccurrences(of: ",", with: ".")) ?? 0
    }

    /// Normalised monthly cost (no FX — totals stay per currency).
    public static func monthlyEquivalent(_ sub: Subscription) -> Decimal {
        let amount = parseAmount(sub.amount)
        let n = Decimal(max(1, sub.intervalCount))
        switch sub.cycle {
        case .week: return amount / n * (Decimal(52) / 12)
        case .year: return amount / (12 * n)
        case .month, .custom: return amount / n
        }
    }

    public static func yearlyEquivalent(_ sub: Subscription) -> Decimal {
        monthlyEquivalent(sub) * 12
    }

    /// Per-currency totals for the header ("≈ X / month · Y / year").
    /// Returns ordered [(currency, monthly, yearly)].
    public static func totals(_ subs: [Subscription]) -> [(currency: String, monthly: Decimal, yearly: Decimal)] {
        var map: [String: Decimal] = [:]
        var order: [String] = []
        for s in subs where s.status == .active {
            if map[s.currency] == nil { order.append(s.currency) }
            map[s.currency, default: 0] += monthlyEquivalent(s)
        }
        return order.sorted().map { (currency: $0, monthly: map[$0]!, yearly: map[$0]! * 12) }
    }

    /// Step back one cycle — the inverse of `advance`, same anchor clamp.
    public static func retreat(from date: Date, cycle: SubscriptionCycle,
                               interval: Int, anchorDay: Int,
                               calendar: Calendar = .init(identifier: .gregorian)) -> Date {
        let n = max(1, interval)
        switch cycle {
        case .week:
            return calendar.date(byAdding: .day, value: -7 * n, to: date) ?? date
        case .year:
            let c = calendar.dateComponents([.year, .month], from: date)
            return clampedDay(year: (c.year ?? 2000) - n, month: c.month ?? 1,
                              day: anchorDay, calendar: calendar) ?? date
        case .month, .custom:
            let c = calendar.dateComponents([.year, .month], from: date)
            let total = ((c.year ?? 2000) * 12 + (c.month ?? 1) - 1) - n
            return clampedDay(year: total / 12, month: total % 12 + 1,
                              day: anchorDay, calendar: calendar) ?? date
        }
    }

    /// Every renewal date of a sub inside [start, end). Walks backward from
    /// nextRenewal first so past occurrences are included (needed for the
    /// this-month / YTD figures); bounded so a pathological cycle can't hang.
    public static func renewalsBetween(_ sub: Subscription, from start: Date, to end: Date,
                                       calendar: Calendar = .init(identifier: .gregorian)) -> [Date] {
        guard sub.status == .active, end > start else { return [] }
        var d = sub.nextRenewal
        var guardCount = 0
        // Walk back to at-or-before start, then forward to the first
        // renewal inside the window.
        while d > start && guardCount < 2000 {
            d = retreat(from: d, cycle: sub.cycle, interval: sub.intervalCount,
                        anchorDay: sub.anchorDay, calendar: calendar)
            guardCount += 1
        }
        while d < start && guardCount < 2000 {
            d = advance(from: d, cycle: sub.cycle, interval: sub.intervalCount,
                        anchorDay: sub.anchorDay, calendar: calendar)
            guardCount += 1
        }
        var out: [Date] = []
        while d < end && guardCount < 2000 {
            out.append(d)
            d = advance(from: d, cycle: sub.cycle, interval: sub.intervalCount,
                        anchorDay: sub.anchorDay, calendar: calendar)
            guardCount += 1
        }
        return out
    }

    /// Dashboard numbers for one currency: scheduled spend this month and
    /// this calendar year, renewals due in the next 30 days, a 12-month
    /// projection for the chart, and a per-category monthly breakdown.
    public struct SpendForecast: Sendable {
        public var currency: String
        public var thisMonth: Decimal
        public var thisYear: Decimal
        public var next30Days: Decimal
        /// 12 entries — [0] is the current calendar month.
        public var monthly: [Decimal]
        /// Monthly-normalized spend per category, largest first.
        public var categories: [(category: SubscriptionCategory, monthly: Decimal)]
        /// Active subscriptions in these currencies had no FX rate — they're
        /// excluded from the figures (surfaced as a footnote, not hidden).
        public var missingCurrencies: Set<String>
    }

    /// All active subs are converted into `currency`. Same-currency subs
    /// always convert (factor 1); others need a rate — without `rates` (or a
    /// missing pair) they're skipped and reported via `missingCurrencies`.
    public static func forecast(_ subs: [Subscription], currency: String, now: Date,
                                calendar: Calendar = .init(identifier: .gregorian),
                                rates: ExchangeRates? = nil) -> SpendForecast {
        var missing: Set<String> = []
        var converted: [(sub: Subscription, factor: Decimal)] = []
        for s in subs where s.status == .active {
            if s.currency == currency {
                converted.append((s, 1))
            } else if let rates, let factor = rates.convert(1, from: s.currency, to: currency) {
                converted.append((s, factor))
            } else {
                missing.insert(s.currency)
            }
        }
        let comps = calendar.dateComponents([.year], from: now)
        let monthStart = calendar.date(from: calendar.dateComponents([.year, .month], from: now))!
        let yearStart = calendar.date(from: DateComponents(year: comps.year ?? 2000, month: 1, day: 1))!
        let yearEnd = calendar.date(byAdding: .year, value: 1, to: yearStart)!
        let windowEnd = calendar.date(byAdding: .month, value: 12, to: monthStart)!
        let in30 = now.addingTimeInterval(30 * 86400)

        var monthly = [Decimal](repeating: 0, count: 12)
        var yearTotal: Decimal = 0
        var next30: Decimal = 0
        var catMap: [SubscriptionCategory: Decimal] = [:]
        for (s, factor) in converted {
            let amount = parseAmount(s.amount) * factor
            catMap[SubscriptionCategory.infer(s.name), default: 0] += monthlyEquivalent(s) * factor
            for r in renewalsBetween(s, from: yearStart, to: windowEnd, calendar: calendar) {
                if r < yearEnd { yearTotal += amount }
                if r >= monthStart,
                   let m = calendar.dateComponents([.month], from: monthStart, to: r).month,
                   m < 12 {
                    monthly[m] += amount
                }
                if r >= now && r < in30 { next30 += amount }
            }
        }
        return SpendForecast(
            currency: currency, thisMonth: monthly[0], thisYear: yearTotal,
            next30Days: next30, monthly: monthly,
            categories: catMap.sorted { $0.value > $1.value }.map { ($0.key, $0.value) },
            missingCurrencies: missing)
    }

    /// Renewal fire dates for notifications: remindDaysBefore at remindHour
    /// plus renewal-day at remindHour; trials: 1 day before trial end.
    public static func reminderDates(_ sub: Subscription, now: Date,
                                     calendar: Calendar = .init(identifier: .gregorian)) -> [(fireAt: Date, kind: String)] {
        var out: [(Date, String)] = []
        guard sub.status == .active else { return out }
        let dayStart = calendar.startOfDay(for: sub.nextRenewal)
        let atHour = { (day: Date) -> Date in
            calendar.date(bySettingHour: sub.remindHour, minute: 0, second: 0, of: day) ?? day
        }
        if let warn = calendar.date(byAdding: .day, value: -sub.remindDaysBefore, to: dayStart), atHour(warn) > now {
            out.append((atHour(warn), "warn"))
        }
        if atHour(dayStart) > now {
            out.append((atHour(dayStart), "renewal"))
        }
        if let trial = sub.trialEndsAt {
            let tDay = calendar.startOfDay(for: trial)
            if let warn = calendar.date(byAdding: .day, value: -1, to: tDay), atHour(warn) > now {
                out.append((atHour(warn), "trial"))
            }
        }
        return out
    }

    private static func clampedDay(year: Int, month: Int, day: Int,
                                   calendar: Calendar) -> Date? {
        var dc = DateComponents(year: year, month: month, day: 1)
        guard let first = calendar.date(from: dc),
              let range = calendar.range(of: .day, in: .month, for: first) else { return nil }
        dc.day = min(day, range.count)
        return calendar.date(from: dc)
    }
}
