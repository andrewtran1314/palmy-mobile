import Foundation
import PalmyCore

/// `asSpoken` uses the live transcript; the rest go through `POST /v1/format`.
enum DictateStyle: String, CaseIterable, Identifiable {
    case asSpoken, message, email, note, bullets
    var id: String { rawValue }

    var label: String {
        switch self {
        case .asSpoken: return String(localized: "As spoken")
        case .message:  return String(localized: "Message")
        case .email:    return String(localized: "Email")
        case .note:     return String(localized: "Note")
        case .bullets:  return String(localized: "Bullets")
        }
    }

    /// Value sent to the Worker (same vocabulary as the meeting styles).
    var apiValue: String { rawValue }
}

enum EmailTone: String, CaseIterable, Identifiable {
    case neutral, formal, friendly, concise
    var id: String { rawValue }

    var label: String {
        switch self {
        case .neutral:  return String(localized: "Neutral")
        case .formal:   return String(localized: "Formal")
        case .friendly: return String(localized: "Friendly")
        case .concise:  return String(localized: "Concise")
        }
    }
}

/// Pure clipboard composition — unit-tested.
enum DictateComposer {
    /// Email results put the subject on the first line so a paste into any
    /// mail compose carries it; everything else is just the text.
    static func clipboardText(subject: String?, text: String) -> String {
        if let subject, !subject.trimmingCharacters(in: .whitespaces).isEmpty {
            return "Subject: \(subject)\n\n\(text)"
        }
        return text
    }
}
