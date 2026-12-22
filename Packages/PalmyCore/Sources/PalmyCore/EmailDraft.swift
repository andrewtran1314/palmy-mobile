import Foundation

public struct EmailDraft: Equatable, Sendable {
    public var subject: String
    public var body: String

    public init(subject: String?, body: String) {
        func removingLabel(_ line: String) -> String {
            line.replacingOccurrences(of: #"^(?:(?:subject|tiêu đề)\s*:\s*)+"#,
                                      with: "", options: [.regularExpression, .caseInsensitive])
                .trimmingCharacters(in: .whitespaces)
        }
        let subjectLine = subject?.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        var cleanSubject = removingLabel(subjectLine)
        var text = body.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        while !text.isEmpty {
            let first = String(text.prefix { !$0.isNewline }).trimmingCharacters(in: .whitespaces)
            let stripped = removingLabel(first)
            let next = text.drop(while: { !$0.isNewline })
            let hasLabel = first != stripped
            guard hasLabel || (!cleanSubject.isEmpty && first == cleanSubject && next.hasPrefix("\n\n")) else { break }
            if cleanSubject.isEmpty { cleanSubject = stripped }
            text = next.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        self.subject = cleanSubject
        self.body = text
    }

    public init(summary: MeetingSummaryResult, fallbackSubject: String) {
        let body = summary.sections.flatMap { section -> [String] in
            let bullets = (section.bullets ?? []).map { "- " + $0 }.joined(separator: "\n")
            return [section.heading, section.paragraph, bullets.isEmpty ? nil : bullets].compactMap { $0 }
        }.joined(separator: "\n\n")
        self.init(subject: summary.emailSubject ?? fallbackSubject, body: body)
    }

    public var shareText: String {
        subject.isEmpty ? body : subject + "\n\n" + body
    }

    public var htmlBody: String {
        body.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
            .replacingOccurrences(of: "\n", with: "<br>")
    }

    public enum MailApp: CaseIterable, Sendable {
        case system, gmail, outlook, spark

        public func composeURL(for draft: EmailDraft) -> URL? {
            let prefix: String
            switch self {
            case .system: prefix = "mailto:"
            case .gmail: prefix = "googlegmail:///co"
            case .outlook: prefix = "ms-outlook://compose"
            case .spark: prefix = "readdle-spark://compose"
            }
            let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
            guard let subject = draft.subject.addingPercentEncoding(withAllowedCharacters: unreserved),
                  let body = draft.body.replacingOccurrences(of: "\n", with: "\r\n")
                    .addingPercentEncoding(withAllowedCharacters: unreserved) else { return nil }
            return URL(string: "\(prefix)?subject=\(subject)&body=\(body)")
        }
    }
}
