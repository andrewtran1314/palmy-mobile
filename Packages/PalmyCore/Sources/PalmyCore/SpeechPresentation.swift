import Foundation

public enum SpeechPresentation {
    private static let hesitations = try! NSRegularExpression(
        pattern: #"“[^”]*”|‘[^’]*’|"[^"\n]*"|'[^'\n]*'|\b(?:https?://|www\.)\S+|(?<filler>(?<![\p{L}\p{M}\p{N}_@./'-])(?:um+|uh+|erm+|ưm+|ừm+|ờm+|(?:ậm|ờ|à)[, ]+(?:ậm|ờ|à)(?:[, ]+(?:ậm|ờ|à))*)(?![\p{L}\p{M}\p{N}_@/'-]|\.[\p{L}\p{N}])[,:;…]*)"#,
        options: [.caseInsensitive]
    )

    public static func clean(_ raw: String) -> String {
        let original = raw.precomposedStringWithCanonicalMapping
            .trimmingCharacters(in: .whitespacesAndNewlines)
        var text = original
        let matches = hesitations.matches(in: original, range: NSRange(original.startIndex..., in: original))
        for match in matches.reversed() {
            guard let range = Range(match.range(withName: "filler"), in: text) else { continue }
            text.replaceSubrange(range, with: " ")
        }
        return text.components(separatedBy: .newlines).map { line -> String in
            let line = line
                .replacingOccurrences(of: #"[ \t]+"#, with: " ", options: .regularExpression)
                .replacingOccurrences(of: #" +([,.;:!?…])"#, with: "$1", options: .regularExpression)
                .trimmingCharacters(in: .whitespaces)
            if line.allSatisfy({ $0.isPunctuation }) { return "" }
            return line
        }.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
