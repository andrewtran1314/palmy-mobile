import Foundation
import PalmyCore

/// One chat message in the Ask Palmy conversation (in-memory, per session).
struct ChatMessage: Identifiable {
    enum Role { case user, palmy }
    let id = UUID()
    let role: Role
    var text: String
    var sources: [Item] = []
    var totalResults = 0
    var offline = false
    /// Model-suggested next questions — rendered as tap-to-send chips.
    var followups: [String] = []
}

enum AnswerSummary {
    /// "I found {n} {noun}{period}." (+ optional " · {sum} in total"),
    /// or the zero-results line. Pure so it is unit-testable.
    static func text(count: Int, kind: ItemKind?, dateRange: ClosedRange<Date>?,
                     items: [Item], fieldsByItem: [UUID: [ExtractedField]],
                     calendar: Calendar = .current) -> String {
        if count == 0 {
            return String(localized: "I couldn't find anything for that. Try different words, or check the spelling.")
        }
        var s = String(localized: "I found \(count) \(noun(count: count, kind: kind))\(period(dateRange, calendar: calendar))")
        if let total = totalLine(items: items, fieldsByItem: fieldsByItem) {
            s += String(localized: " — \(total) in total")
        }
        return s + "."
    }

    static func noun(count: Int, kind: ItemKind?) -> String {
        switch (kind, count == 1) {
        case (.bill, true): return String(localized: "bill")
        case (.bill, false): return String(localized: "bills")
        case (.receipt, true): return String(localized: "receipt")
        case (.receipt, false): return String(localized: "receipts")
        case (.travel, true): return String(localized: "trip")
        case (.travel, false): return String(localized: "trips")
        case (.document, true): return String(localized: "document")
        case (.document, false): return String(localized: "documents")
        case (.meeting, true): return String(localized: "meeting")
        case (.meeting, false): return String(localized: "meetings")
        case (.note, true): return String(localized: "note")
        case (.note, false): return String(localized: "notes")
        default: return count == 1 ? String(localized: "item") : String(localized: "items")
        }
    }

    /// " from November" when the range is exactly one calendar month,
    /// " between {d MMM} and {d MMM}" for other ranges, "" when unset.
    static func period(_ range: ClosedRange<Date>?, calendar: Calendar = .current) -> String {
        guard let range else { return "" }
        let lower = range.lowerBound
        let upperInclusive = range.upperBound.addingTimeInterval(-1)
        let lComp = calendar.dateComponents([.year, .month, .day], from: lower)
        let uComp = calendar.dateComponents([.year, .month, .day], from: upperInclusive)
        if lComp.year == uComp.year && lComp.month == uComp.month,
           lComp.day == 1,
           let next = calendar.date(byAdding: .month, value: 1, to: calendar.startOfDay(for: lower)),
           calendar.startOfDay(for: next) == calendar.startOfDay(for: range.upperBound) {
            return String(localized: " from \(lower.formatted(.dateTime.month(.wide)))")
        }
        return String(localized: " between \(lower.formatted(.dateTime.day().month(.abbreviated))) and \(upperInclusive.formatted(.dateTime.day().month(.abbreviated)))")
    }

    /// "{sum} {symbol}" when every item has a parseable amount in one currency.
    static func totalLine(items: [Item], fieldsByItem: [UUID: [ExtractedField]]) -> String? {
        guard !items.isEmpty else { return nil }
        var sum = Decimal(0)
        var currency: String?
        for item in items {
            guard let raw = fieldsByItem[item.id]?.value("amount")?.value,
                  let amount = ValueParsers.money(raw),
                  let cur = currencySymbol(raw) else { return nil }
            if currency == nil { currency = cur }
            guard currency == cur else { return nil }
            sum += amount
        }
        let nf = NumberFormatter()
        nf.numberStyle = .decimal
        nf.groupingSeparator = ","
        nf.maximumFractionDigits = 2
        guard let formatted = nf.string(from: sum as NSDecimalNumber) else { return nil }
        return "\(formatted) \(currency!)"
    }

    /// First currency marker found in the string ("89,000 ₫" → "₫").
    static func currencySymbol(_ raw: String) -> String? {
        let lower = raw.lowercased()
        if lower.contains("₫") || lower.contains("đ") || lower.contains("vnd") { return "₫" }
        if lower.contains("$") || lower.contains("usd") { return "$" }
        if lower.contains("€") || lower.contains("eur") { return "€" }
        return "₫" // bare number defaults to VND
    }
}
