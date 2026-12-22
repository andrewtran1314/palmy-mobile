import Foundation

public struct ExtractionResult: Codable, Sendable {
    public var schemaVersion: Int
    public var kind: ItemKind
    public var title: String
    public var summary: String
    public var language: String
    public var fields: [FieldDraft]
    /// Optional AI topic tags; missing → [].
    public var tags: [String]
    /// Optional: the user's own text tidied (diacritics/spelling fixed) —
    /// only returned for typed/dictated notes, never for scanned documents.
    public var cleanedText: String?
    /// Optional bge-m3 vectors computed by the proxy ("summary" + rawText chunks).
    public var vectors: [ExtractionVector]?
    /// Optional recurring-charge hint — feeds "Track as subscription".
    public var recurring: RecurringInfo?
    /// Meetings only: 3–5 suggested ask questions generated with the
    /// default summary. Stored as the hidden `ask.suggestions` field.
    public var askSuggestions: [String]?

    public init(schemaVersion: Int, kind: ItemKind, title: String, summary: String,
                language: String, fields: [FieldDraft], tags: [String] = [],
                cleanedText: String? = nil) {
        self.schemaVersion = schemaVersion
        self.kind = kind
        self.title = title
        self.summary = summary
        self.language = language
        self.fields = fields
        self.tags = tags
        self.cleanedText = cleanedText
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try c.decode(Int.self, forKey: .schemaVersion)
        kind = try c.decode(ItemKind.self, forKey: .kind)
        title = try c.decode(String.self, forKey: .title)
        summary = try c.decode(String.self, forKey: .summary)
        language = try c.decode(String.self, forKey: .language)
        fields = try c.decode([FieldDraft].self, forKey: .fields)
        tags = try c.decodeIfPresent([String].self, forKey: .tags) ?? []
        cleanedText = try c.decodeIfPresent(String.self, forKey: .cleanedText)
        vectors = try c.decodeIfPresent([ExtractionVector].self, forKey: .vectors)
        recurring = try c.decodeIfPresent(RecurringInfo.self, forKey: .recurring)
        askSuggestions = try c.decodeIfPresent([String].self, forKey: .askSuggestions)
    }
}

public struct ExtractionVector: Codable, Sendable {
    public var kind: String
    public var index: Int
    public var values: [Double]

    public init(kind: String, index: Int, values: [Double]) {
        self.kind = kind
        self.index = index
        self.values = values
    }
}

/// {"cycle":"week"|"month"|"year","vendor","amount","currency"} from the proxy.
public struct RecurringInfo: Codable, Sendable, Equatable {
    public var cycle: String
    public var vendor: String
    public var amount: String
    public var currency: String

    public init(cycle: String, vendor: String, amount: String, currency: String) {
        self.cycle = cycle
        self.vendor = vendor
        self.amount = amount
        self.currency = currency
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        cycle = try c.decode(String.self, forKey: .cycle)
        vendor = try c.decode(String.self, forKey: .vendor)
        currency = try c.decode(String.self, forKey: .currency)
        if let s = try? c.decode(String.self, forKey: .amount) {
            amount = s
        } else if let n = try? c.decode(Double.self, forKey: .amount) {
            amount = n.truncatingRemainder(dividingBy: 1) == 0
                ? String(Int(n)) : String(n)
        } else {
            amount = ""
        }
    }
}

public struct FieldDraft: Codable, Sendable, Equatable {
    public var key: String
    public var value: String
    public var valueType: FieldValueType
    public var confidence: Double

    public init(key: String, value: String, valueType: FieldValueType, confidence: Double) {
        self.key = key
        self.value = value
        self.valueType = valueType
        self.confidence = confidence
    }
}

public enum DocumentFieldPolicy {
    public static func isFinancial(_ kind: ItemKind) -> Bool {
        kind == .bill || kind == .receipt
    }

    public static func allowsAutomaticField(_ key: String, type: FieldValueType, kind: ItemKind) -> Bool {
        if isFinancial(kind) {
            switch (key, type) {
            case ("amount", .money), ("currency", .text), ("vendor", .text),
                 ("dueDate", .date), ("issuedAt", .date), ("billingPeriod", .text):
                return true
            default: return false
            }
        }
        guard kind == .travel else { return false }
        if key == "flightAt" { return type == .dateTime }
        return type == .text && ["flightNumber", "bookingCode", "flightTimezone", "from", "to", "location"].contains(key)
    }

    static func checked(_ result: ExtractionResult, source: ItemSource, text: String) -> ExtractionResult {
        var checked = result
        if source == .meeting {
            checked.recurring = nil
            return checked
        }
        if checked.kind == .meeting || (isFinancial(checked.kind) && !hasTransactionEvidence(text)) {
            checked.kind = .document
        }
        checked.fields = checked.fields.filter { allowsAutomaticField($0.key, type: $0.valueType, kind: checked.kind) }
        if !isFinancial(checked.kind) { checked.recurring = nil }
        return checked
    }

    private static func hasTransactionEvidence(_ text: String) -> Bool {
        let heading = /^(?:(?:(?:tax|sales|payment|purchase|subscription|electricity|water|gas|phone|internet|utility)\s+)?(?:invoice|receipt|bill)|hoa don(?:\s+(?:gia tri gia tang|ban hang|tien dien|tien nuoc|dien tu))?|bien lai(?:\s+thu tien)?|phieu thu)(?:\s*(?:(?:no\.?|so|[:#-])\s*)?[a-z]*[0-9][a-z0-9\/-]*)?$/
        let settlement = /^(?:grand total|total (?:due|paid)|amount (?:due|paid)|balance due|tong (?:tien )?thanh toan|tong so tien phai tra|so tien (?:phai tra|phai thanh toan|da thanh toan))\s*[:=\-]?\s*(?:[a-z]{3}\s*|[$€£₫]\s*)?[0-9]/
        let lines = text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "vi"))
            .replacingOccurrences(of: "đ", with: "d")
            .split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return lines.prefix(6).contains { $0.firstMatch(of: heading) != nil }
            || lines.contains { $0.firstMatch(of: settlement) != nil }
    }
}

public enum ValueParsers {
    private static var utcGregorian: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        return cal
    }

    public static func money(_ s: String) -> Decimal? {
        var t = s
        for token in ["vnđ", "vnd", "usd", "eur", "đ", "₫", "$", "€"] {
            t = t.replacingOccurrences(of: token, with: " ", options: .caseInsensitive)
        }
        let allowed = CharacterSet(charactersIn: "0123456789.,")
        guard let range = t.rangeOfCharacter(from: allowed.inverted.inverted) else { return nil }
        // Extract the longest run containing at least one digit
        var numeric = ""
        var started = false
        for ch in t {
            if allowed.contains(ch.unicodeScalars.first!) {
                numeric.append(ch)
                if ch.isNumber { started = true }
            } else if started {
                break
            }
        }
        _ = range
        numeric = numeric.trimmingCharacters(in: CharacterSet(charactersIn: ".,"))
        guard numeric.contains(where: { $0.isNumber }) else { return nil }

        let hasDot = numeric.contains(".")
        let hasComma = numeric.contains(",")

        var decimalSep: Character? = nil
        if hasDot && hasComma {
            let lastDot = numeric.lastIndex(of: ".")!
            let lastComma = numeric.lastIndex(of: ",")!
            let lastSep = max(lastDot, lastComma)
            let digitsAfter = numeric.distance(from: numeric.index(after: lastSep), to: numeric.endIndex)
            if (1...2).contains(digitsAfter) {
                decimalSep = numeric[lastSep]
            }
        } else if hasDot || hasComma {
            let sep: Character = hasDot ? "." : ","
            let groups = numeric.split(separator: sep, omittingEmptySubsequences: false)
            let groupsAfter = groups.dropFirst()
            let allThreeDigits = !groupsAfter.isEmpty && groupsAfter.allSatisfy {
                $0.count == 3 && $0.allSatisfy(\.isNumber)
            }
            if allThreeDigits {
                // grouping separator
            } else if groups.count == 2 {
                decimalSep = sep
            } else {
                return nil
            }
        }

        var normalized = ""
        for ch in numeric {
            if ch == decimalSep {
                normalized.append(".")
            } else if ch == "." || ch == "," {
                continue // grouping
            } else {
                normalized.append(ch)
            }
        }
        guard normalized.first != "." && normalized.last != "." else { return nil }
        return Decimal(string: normalized)
    }

    public static func date(_ s: String, locale: Locale, now: Date) -> (date: Date, ambiguous: Bool)? {
        let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
        let cal = utcGregorian

        if let m = trimmed.wholeMatch(of: /(\d{4})-(\d{1,2})-(\d{1,2})/) {
            return build(year: Int(m.1)!, month: Int(m.2)!, day: Int(m.3)!, ambiguous: false, cal: cal)
        }
        if let m = trimmed.wholeMatch(of: /(\d{1,2})[\/\-\.](\d{1,2})[\/\-\.](\d{4})/) {
            let a = Int(m.1)!, b = Int(m.2)!, year = Int(m.3)!
            let isUS = locale.identifier.hasPrefix("en_US")
            if isUS && a <= 12 {
                let ambiguous = b <= 12 && a != b
                return build(year: year, month: a, day: b, ambiguous: ambiguous, cal: cal)
            }
            return build(year: year, month: b, day: a, ambiguous: false, cal: cal)
        }
        if let m = trimmed.wholeMatch(
            of: /[Nn]gày\s*(\d{1,2})\s*tháng\s*(\d{1,2})(?:\s*năm\s*(\d{4}))?/) {
            let day = Int(m.1)!, month = Int(m.2)!
            var year = m.3.map { Int($0)! } ?? cal.component(.year, from: now)
            if m.3 == nil {
                if let candidate = cal.date(from: DateComponents(year: year, month: month, day: day)),
                   candidate < cal.startOfDay(for: now) {
                    year += 1
                }
            }
            return build(year: year, month: month, day: day, ambiguous: false, cal: cal)
        }
        return nil
    }

    private static func build(year: Int, month: Int, day: Int, ambiguous: Bool,
                              cal: Calendar) -> (date: Date, ambiguous: Bool)? {
        guard (1...31).contains(day), (1...12).contains(month) else { return nil }
        guard let d = cal.date(from: DateComponents(year: year, month: month, day: day)),
              cal.component(.day, from: d) == day else { return nil }
        return (d, ambiguous)
    }
}

public struct ExtractionValidator: Sendable {
    public var reviewThreshold: Double

    public init(reviewThreshold: Double = 0.7) {
        self.reviewThreshold = reviewThreshold
    }

    public func validate(_ r: ExtractionResult, now: Date) -> (fields: [FieldDraft], status: ItemStatus) {
        let locale = Locale(identifier: r.language == "vi" ? "vi_VN" : "en_US")
        var needsReview = false
        var fields = r.fields

        for i in fields.indices {
            let f = fields[i]
            switch f.valueType {
            case .money:
                if ValueParsers.money(f.value) == nil {
                    fields[i].confidence = min(f.confidence, 0.3)
                }
            case .date, .dateTime:
                if let parsed = ValueParsers.date(f.value, locale: locale, now: now) {
                    if parsed.ambiguous {
                        fields[i].confidence = min(fields[i].confidence, 0.5)
                    }
                } else {
                    fields[i].confidence = min(fields[i].confidence, 0.3)
                }
            case .text:
                break
            }
            if f.key == "dueDate",
               let parsed = ValueParsers.date(f.value, locale: locale, now: now),
               parsed.date < now.addingTimeInterval(-365 * 24 * 3600) {
                needsReview = true
            }
            if fields[i].confidence < reviewThreshold {
                needsReview = true
            }
        }

        if fields.isEmpty && [.bill, .receipt, .travel].contains(r.kind) {
            needsReview = true
        }

        return (fields, needsReview ? .needsReview : .ready)
    }
}
