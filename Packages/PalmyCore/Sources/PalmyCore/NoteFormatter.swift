import Foundation

/// Turns stored note text into display blocks. Raw AI output never renders
/// directly — markdown artifacts are stripped and whitespace normalized.
public enum NoteFormatter {
    public enum Block: Equatable, Sendable {
        case paragraph(String)
        case bullet(String)
        case numbered(Int, String)
    }

    public static func noteTitle(from text: String) -> String {
        let first = text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty } ?? ""
        let value = listMarker(first)?.text ?? first
        return value.count > 80 ? String(value.prefix(79)) + "…" : value
    }

    public static func verbatimBlocks(from text: String) -> [Block] {
        var blocks: [Block] = []
        var lines: [String] = []
        func flush() {
            guard !lines.isEmpty else { return }
            blocks.append(.paragraph(lines.joined(separator: "\n")))
            lines.removeAll()
        }
        for line in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            if line.trimmingCharacters(in: .whitespaces).isEmpty {
                flush()
            } else if let marker = listMarker(String(line), includeChecklists: false) {
                flush()
                switch marker.kind {
                case .bullet: blocks.append(.bullet(marker.text))
                case .numbered(let number): blocks.append(.numbered(number, marker.text))
                }
            } else {
                lines.append(String(line))
            }
        }
        flush()
        return blocks
    }

    public static func notePreview(from text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// Normalize + split into paragraphs/bullets/numbered items.
    public static func blocks(from text: String) -> [Block] {
        var t = text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        // Code fences: drop the fence lines, keep their content.
        t = t.components(separatedBy: "\n")
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("```") }
            .joined(separator: "\n")
        // Collapse 3+ blank lines to 1.
        while t.contains("\n\n\n") {
            t = t.replacingOccurrences(of: "\n\n\n", with: "\n\n")
        }
        t = t.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return [] }

        var blocks: [Block] = []
        var para: [String] = []
        func flushPara() {
            guard !para.isEmpty else { return }
            blocks.append(.paragraph(capitalizeFirst(para.joined(separator: " "))))
            para = []
        }
        for rawLine in t.components(separatedBy: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { flushPara(); continue }
            if let m = listMarker(line) {
                flushPara()
                switch m.kind {
                case .bullet: blocks.append(.bullet(stripInline(m.text)))
                case .numbered(let n): blocks.append(.numbered(n, stripInline(m.text)))
                }
            } else {
                para.append(stripInline(line))
            }
        }
        flushPara()
        return blocks
    }

    /// Display title: trimmed, first letter capitalized, no trailing period,
    /// max 80 chars with an ellipsis.
    public static func title(_ text: String) -> String {
        var t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        while t.hasSuffix(".") { t.removeLast() }
        t = capitalizeFirst(t)
        if t.count > 80 { t = String(t.prefix(79)).trimmingCharacters(in: .whitespaces) + "…" }
        return t
    }

    /// 2-line plain preview for list rows: bullets → "• ", everything flattened.
    public static func preview(from text: String) -> String {
        blocks(from: text).map {
            switch $0 {
            case .paragraph(let s), .bullet(let s): return s
            case .numbered(let n, let s): return "\(n). \(s)"
            }
        }
        .map { $0.hasPrefix("•") ? $0 : $0 }
        .joined(separator: " ")
    }

    /// Same as preview but with bullet markers kept for list display.
    public static func previewWithMarkers(from text: String) -> String {
        blocks(from: text).map {
            switch $0 {
            case .paragraph(let s): return s
            case .bullet(let s): return "• " + s
            case .numbered(let n, let s): return "\(n). " + s
            }
        }.joined(separator: " ")
    }

    // MARK: - internals

    private enum MarkerKind { case bullet; case numbered(Int) }

    private static func listMarker(_ line: String, includeChecklists: Bool = true) -> (kind: MarkerKind, text: String)? {
        let prefixes = (includeChecklists ? ["- [ ] ", "- [x] "] : []) + ["- ", "• ", "* ", "+ ", "· "]
        for prefix in prefixes {
            if line.hasPrefix(prefix) {
                let rest = String(line.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
                if !rest.isEmpty { return (.bullet, rest) }
            }
        }
        // "1." or "1)" numbered lists.
        if let dot = line.firstIndex(where: { $0 == "." || $0 == ")" }),
           dot > line.startIndex,
           line.distance(from: line.startIndex, to: dot) <= 3,
           let n = Int(line[line.startIndex..<dot]), String(n) == line[line.startIndex..<dot],
           line.index(after: dot) < line.endIndex,
           line[line.index(after: dot)] == " " {
            let rest = String(line[line.index(after: dot)...]).trimmingCharacters(in: .whitespaces)
            if !rest.isEmpty { return (.numbered(n), rest) }
        }
        return nil
    }

    /// Strip markdown artifacts the model may emit inside a line.
    private static func stripInline(_ s: String) -> String {
        var t = s
        while t.hasPrefix("#") { t.removeFirst() }
        t = t.replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "__", with: "")
            .replacingOccurrences(of: "`", with: "")
        return t.trimmingCharacters(in: .whitespaces)
    }

    private static func capitalizeFirst(_ s: String) -> String {
        guard let first = s.first else { return s }
        return first.uppercased() + s.dropFirst()
    }
}
