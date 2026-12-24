#if canImport(FoundationModels)
import Foundation
import FoundationModels

/// Apple's on-device model (iOS 26+, Apple Intelligence devices only).
/// Used strictly as a degraded fallback when the cloud path can't run —
/// offline or the backend is erroring. Cloud stays the default.
@available(iOS 26.0, macOS 26.0, *)
public enum OnDeviceLLM {

    public static var isAvailable: Bool {
        if case .available = SystemLanguageModel.default.availability { return true }
        return false
    }

    /// Plain-text completion; ~4k-token context, so callers chunk first.
    public static func respond(instructions: String, to prompt: String) async throws -> String {
        let session = LanguageModelSession(instructions: instructions)
        let response = try await session.respond(to: prompt)
        return response.content.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Short title for a note or meeting transcript, in the content's own
    /// language. nil when the input is empty or the model returns junk.
    public static func title(for text: String) async throws -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let out = try await respond(
            instructions: "Give this content a short title (under 60 characters) in its own language. Return only the title — no quotes, no trailing period, no commentary.",
            to: String(trimmed.prefix(4_000)))
        let title = out.trimmingCharacters(in: .whitespacesAndNewlines)
        return title.isEmpty ? nil : String(title.prefix(80))
    }

    /// Degraded meeting summary: chunked condense + one reduce pass.
    /// Returns nil when the transcript is empty.
    public static func meetingSummary(transcript: String) async throws -> String? {
        let text = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let lines = text.components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        guard !lines.isEmpty else { return nil }

        // Chunk by characters so each pass fits the small context window.
        var chunks: [[String]] = []
        var current: [String] = []
        var chars = 0
        for line in lines {
            if chars + line.utf16.count > 6_000, !current.isEmpty {
                chunks.append(current); current = []; chars = 0
            }
            current.append(line); chars += line.utf16.count
        }
        if !current.isEmpty { chunks.append(current) }

        let condense = "Condense this part of a meeting transcript into a few short bullets in the transcript's language. Timestamped lines look like \"[mm:ss] text\". Keep names, numbers, dates and decisions verbatim; remove fillers and transcription noise. Return only the bullets, each starting with \"- \"."
        var notes: [String] = []
        for chunk in chunks {
            let out = try await respond(instructions: condense, to: chunk.joined(separator: "\n"))
            if !out.isEmpty { notes.append(out) }
        }
        guard !notes.isEmpty else { return nil }
        if notes.count == 1 { return notes[0] }

        return try await respond(
            instructions: "Merge these partial meeting notes into one short summary in the same language: a few bullets starting with \"- \", no headings, no commentary.",
            to: notes.joined(separator: "\n"))
    }

    /// Degraded meeting Q&A: answer from retrieved transcript windows.
    public static func meetingAnswer(question: String,
                                     windows: [(start: Int, text: String)],
                                     history: [(q: String, a: String)]) async throws -> String? {
        var prompt = "Transcript excerpts:\n"
        var chars = prompt.utf16.count
        for w in windows {
            let block = "[\(w.start / 60):\(String(format: "%02d", w.start % 60))] \(w.text)\n"
            if chars + block.utf16.count > 8_000 { break }
            prompt += block; chars += block.utf16.count
        }
        for turn in history.suffix(4) {
            prompt += "Previous question: \(turn.q)\nPrevious answer: \(turn.a)\n"
        }
        prompt += "Question: \(question)"
        let out = try await respond(
            instructions: "Answer the user's question about their meeting using only the transcript excerpts and previous answers above. Reply in the question's language. Be direct and short — one or two short paragraphs, no preamble. If the excerpts don't contain the answer, say so plainly.",
            to: prompt)
        return out.isEmpty ? nil : out
    }
}
#endif
