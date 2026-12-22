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
