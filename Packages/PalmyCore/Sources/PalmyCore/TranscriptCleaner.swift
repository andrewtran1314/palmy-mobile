import Foundation

/// Local, deterministic voice-transcript tidy: strip fillers, collapse
/// whitespace, capitalise, terminate punctuation. The raw text is kept
/// separately as the item's `originalText` field.
public enum TranscriptCleaner {
    /// Whole-word fillers. Vietnamese fillers are common dictation debris;
    /// "like"-as-filler detection is out of scope.
    private static let fillers: Set<String> = [
        "ờ", "à", "ừ", "ừm", "ờm",
        "um", "uh", "erm",
    ]
    /// Multi-word fillers removed as phrases.
    private static let phrases: [String] = ["thì là", "kiểu như"]

    public static func clean(_ text: String) -> String {
        var t = text
        for phrase in phrases {
            t = t.replacingOccurrences(of: "\\b\(phrase)\\b", with: " ",
                                       options: [.regularExpression, .caseInsensitive])
        }
        let words = t.components(separatedBy: .whitespacesAndNewlines).filter { w in
            guard !w.isEmpty else { return false }
            let bare = w.lowercased().trimmingCharacters(in: .punctuationCharacters)
            return !fillers.contains(bare)
        }
        t = words.joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return "" }
        t = t.prefix(1).uppercased() + t.dropFirst()
        if let last = t.last, !".!?…".contains(last) { t += "." }
        return t
    }
}
