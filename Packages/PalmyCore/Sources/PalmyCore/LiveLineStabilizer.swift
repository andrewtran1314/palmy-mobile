import Foundation

/// Smooths the live (non-final) hypothesis before it reaches the view.
///
/// Streaming STT revises the current utterance in place — normal revisions
/// extend the text or rewrite its tail. A *radical* rewrite (very little
/// shared prefix, e.g. a provider momentarily detecting the wrong language)
/// would flash on screen as the correct line being erased and replaced.
///
/// Rule: revisions that keep enough normalized leading text show
/// immediately; a radical rewrite is held until roughly the same candidate
/// repeats `requiredRepeats` results in a row. A one-off glitch never
/// flashes; a persistent rewrite (real new speech direction) still lands
/// within a fraction of a second.
public struct LiveLineStabilizer {
    /// Normalized leading-character overlap (of the shorter string) required
    /// for an update to show immediately instead of being held.
    public let prefixThreshold: Double
    /// Consecutive similar candidates required before a held rewrite shows.
    public let requiredRepeats: Int

    public init(prefixThreshold: Double = 0.55, requiredRepeats: Int = 3) {
        self.prefixThreshold = prefixThreshold
        self.requiredRepeats = max(1, requiredRepeats)
    }

    private var shown = ""
    private var candidate = ""
    private var candidateRepeats = 0

    /// Feed one interim hypothesis; returns the text to display.
    @discardableResult
    public mutating func update(_ hypothesis: String) -> String {
        let h = hypothesis.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !h.isEmpty else { reset(); return "" }
        if h == shown { candidate = ""; candidateRepeats = 0; return shown }
        if shown.isEmpty || Self.prefixOverlap(h, shown) >= prefixThreshold {
            shown = h
            candidate = ""
            candidateRepeats = 0
            return shown
        }
        // Radical rewrite — hold until the candidate stabilizes.
        if candidate.isEmpty || Self.prefixOverlap(h, candidate) < prefixThreshold {
            candidate = h
            candidateRepeats = 1
        } else {
            candidateRepeats += 1
        }
        if candidateRepeats >= requiredRepeats {
            shown = h
            candidate = ""
            candidateRepeats = 0
        }
        return shown
    }

    /// The line committed or the stream ended — start over.
    public mutating func reset() {
        shown = ""
        candidate = ""
        candidateRepeats = 0
    }

    /// Longest common prefix of the diacritic-and-case-folded strings, as a
    /// fraction of the shorter one. Accented rewrites ("toi se" → "tôi sẽ")
    /// count as the same text so they always show immediately.
    static func prefixOverlap(_ a: String, _ b: String) -> Double {
        let fa = a.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
        let fb = b.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
        let shorter = min(fa.count, fb.count)
        guard shorter > 0 else { return 0 }
        var n = 0
        for (ca, cb) in zip(fa, fb) {
            guard ca == cb else { break }
            n += 1
        }
        return Double(n) / Double(shorter)
    }
}
