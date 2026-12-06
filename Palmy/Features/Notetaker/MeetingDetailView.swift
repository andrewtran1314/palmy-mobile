import MessageUI
import NaturalLanguage
import PalmyCore
import SwiftUI

/// Meeting detail: header, styled summary (picker + tone/length, AI regen
/// with per-style field cache), action items with "Remind me", decisions,
/// collapsible timestamped transcript, share + delete.
struct MeetingDetailView: View {
    let itemId: UUID
    let onDeleted: () -> Void
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss

    @State private var item: Item?
    @State private var notes = MeetingNotes(fields: [])
    @State private var doneActions: Set<Int> = []
    @State private var showTranscript = false
    @State private var confirmDelete = false
    @State private var transcriptSearch = ""
    @State private var style = "default"
    @State private var tone = "neutral"
    @State private var length = "short"
    @State private var styled: MeetingSummaryResult?
    @State private var generating = false
    @State private var quotaPaused = false
    @State private var copiedToast = false
    @State private var showMail = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: PalmyTheme.Spacing.lg) {
                header
                summarySection
                if !notes.actionItems.isEmpty { actionItems }
                if !notes.decisions.isEmpty { section("Decisions", lines: notes.decisions) }
                transcript
            }
            .padding(PalmyTheme.Spacing.lg)
        }
        .background(PalmyTheme.bg)
        .overlay(alignment: .top) {
            if copiedToast {
                Text("Copied")
                    .font(PalmyFont.footnote.weight(.semibold))
                    .foregroundStyle(PalmyTheme.onAccent)
                    .padding(.horizontal, 14)
                    .frame(height: 34)
                    .background(PalmyTheme.accent, in: Capsule())
                    .padding(.top, 8)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .animation(.easeOut(duration: 0.2), value: copiedToast)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button { copySummary() } label: {
                        Label("Copy summary", systemImage: "doc.on.doc")
                    }
                    Button { copyTranscript() } label: {
                        Label("Copy full transcript", systemImage: "text.alignleft")
                    }
                    if let shareText { ShareLink(item: shareText) { Label("Share…", systemImage: "square.and.arrow.up") } }
                    Button { sendEmail() } label: {
                        Label("Send as email", systemImage: "envelope")
                    }
                    Divider()
                    Button(role: .destructive) { confirmDelete = true } label: {
                        Label("Delete", systemImage: "trash")
                    }
                } label: { Image(systemName: "ellipsis.circle") }
            }
        }
        .onAppear(perform: load)
        .sheet(isPresented: $showMail) {
            if let item {
                MailComposer(subject: styled?.emailSubject ?? item.title,
                             body: emailBody()) { showMail = false }
                    .ignoresSafeArea()
            }
        }
        .alert("Delete this meeting?", isPresented: $confirmDelete) {
            Button("Delete", role: .destructive) {
                if let item { try? env.repo.softDelete(id: item.id) }
                dismiss()
                onDeleted()
            }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Weekly AI limit reached", isPresented: $quotaPaused) {
            Button("Upgrade to Pro") {
                NotificationCenter.default.post(name: .palmyOpenPaywall, object: nil)
            }
            Button("Later", role: .cancel) {}
        } message: {
            Text("Summaries resume Monday, or go unlimited with Pro.")
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(item?.title.isEmpty == false ? item!.title : String(localized: "Meeting"))
                .font(PalmyFont.title)
                .foregroundStyle(PalmyTheme.fg)
            Text(metaLine)
                .font(PalmyFont.footnote)
                .foregroundStyle(PalmyTheme.fgMuted)
        }
    }

    private var metaLine: String {
        var parts = [item?.createdAt.formatted(.dateTime.weekday(.wide).day().month(.wide).hour().minute()) ?? ""]
        if let raw = fieldsValue("durationSeconds"), let s = Int(raw) {
            parts.append(String(format: "%d:%02d", s / 60, s % 60))
        }
        return parts.joined(separator: " · ")
    }

    // MARK: Summary (styled)

    private var summarySection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Summary")
                    .font(PalmyFont.caption)
                    .foregroundStyle(PalmyTheme.fgMuted)
                if generating {
                    ProgressView().controlSize(.mini)
                }
                Spacer()
                stylePicker
                optionsMenu
            }
            if let s = styled {
                styledBody(s)
            } else if generating {
                // Skeleton while the first styled version is on the wire.
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(0..<3, id: \.self) { i in
                        RoundedRectangle(cornerRadius: 4)
                            .fill(PalmyTheme.surface)
                            .frame(height: 14)
                            .frame(maxWidth: i == 2 ? 180 : .infinity)
                    }
                }
            } else if !summaryLines.isEmpty {
                ForEach(summaryLines, id: \.self) { line in
                    Text(line.hasPrefix("- ") ? String(line.dropFirst(2)) : line)
                        .font(PalmyFont.body)
                        .foregroundStyle(PalmyTheme.fg)
                }
            }
        }
    }

    private var stylePicker: some View {
        Menu {
            ForEach(SettingsView.summaryStyles, id: \.0) { id, label in
                Button {
                    if id != style { selectStyle(id) }
                } label: {
                    if id == style { Label(label, systemImage: "checkmark") }
                    else { Text(label) }
                }
            }
        } label: {
            Text(styleName(style))
                .font(PalmyFont.caption.weight(.semibold))
                .foregroundStyle(PalmyTheme.accent)
        }
        .accessibilityIdentifier("summaryStylePicker")
    }

    private var optionsMenu: some View {
        Menu {
            Menu(String(localized: "Tone · \(toneName(tone))")) {
                ForEach(["neutral", "formal", "friendly"], id: \.self) { t in
                    Button(toneName(t)) {
                        if t != tone { tone = t; regenerate() }
                    }
                }
            }
            Menu(String(localized: "Length · \(lengthName(length))")) {
                ForEach(["short", "detailed"], id: \.self) { l in
                    Button(lengthName(l)) {
                        if l != length { length = l; regenerate() }
                    }
                }
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(PalmyTheme.fgMuted)
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .accessibilityIdentifier("summaryOptions")
    }

    @ViewBuilder
    private func styledBody(_ s: MeetingSummaryResult) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if let subj = s.emailSubject {
                Text(subj)
                    .font(PalmyFont.body.weight(.semibold))
                    .foregroundStyle(PalmyTheme.fg)
            }
            ForEach(Array(s.sections.enumerated()), id: \.offset) { _, sec in
                VStack(alignment: .leading, spacing: 4) {
                    if let h = sec.heading {
                        Text(h)
                            .font(PalmyFont.footnote.weight(.semibold))
                            .foregroundStyle(PalmyTheme.fg)
                    }
                    if let p = sec.paragraph {
                        Text(p)
                            .font(PalmyFont.body)
                            .foregroundStyle(PalmyTheme.fg)
                    }
                    ForEach(sec.bullets ?? [], id: \.self) { b in
                        Text(b)
                            .font(PalmyFont.body)
                            .foregroundStyle(PalmyTheme.fg)
                    }
                }
            }
            if generating {
                // New version in flight — subtle shimmer over the old one.
                ProgressView().controlSize(.mini)
            }
        }
        .opacity(generating ? 0.5 : 1)
    }

    private var summaryLines: [String] {
        (item?.summary ?? "")
            .split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    private func styleName(_ id: String) -> String {
        SettingsView.summaryStyles.first(where: { $0.0 == id })?.1
            ?? String(localized: "Default")
    }
    private func toneName(_ id: String) -> String {
        switch id {
        case "formal": return String(localized: "Formal")
        case "friendly": return String(localized: "Friendly")
        default: return String(localized: "Neutral")
        }
    }
    private func lengthName(_ id: String) -> String {
        id == "detailed" ? String(localized: "Detailed") : String(localized: "Short")
    }

    /// Style picked: render the cached `summary.<style>` instantly when it
    /// exists, otherwise regenerate with AI (1 AI use).
    private func selectStyle(_ id: String) {
        style = id
        upsertField(key: "summary.style", value: id)
        if let cached = cachedSummary(id) {
            styled = cached
        } else {
            regenerate()
        }
    }

    private func regenerate() {
        guard let item, !item.rawText.isEmpty, !generating else { return }
        generating = true
        let transcript = item.rawText
        let meetingDate = item.createdAt
        Task {
            do {
                let result = try await env.extraction.summarizeMeeting(
                    transcript: transcript, style: style, tone: tone,
                    length: length, meetingDate: meetingDate,
                    uiLocale: Locale.current,
                    language: meetingLanguage(of: item))
                styled = result
                if let data = try? JSONEncoder().encode(result),
                   let json = String(data: data, encoding: .utf8) {
                    upsertField(key: "summary.\(style)", value: json)
                }
                await env.refreshUsage()
            } catch let e as ProviderError {
                if case .quotaExceeded = e { quotaPaused = true }
            } catch {}
            generating = false
        }
    }

    private func cachedSummary(_ id: String) -> MeetingSummaryResult? {
        guard let raw = fieldsValue("summary.\(id)"),
              let data = raw.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(MeetingSummaryResult.self, from: data)
    }

    /// The transcript's language: what the original extract detected, else
    /// on-device recognition over the transcript, else the dictation
    /// language it was recorded with. Short transcripts make the model guess
    /// wrong without this anchor.
    private func meetingLanguage(of item: Item) -> String? {
        if let lang = item.language, !lang.isEmpty { return lang }
        if let dom = NLLanguageRecognizer.dominantLanguage(for: item.rawText) {
            return dom.rawValue
        }
        let dictation = AppPrefs.dictationLocale
        return dictation.isEmpty ? nil : dictation
    }

    /// Replace-or-append one field on the item (setFields is wholesale).
    private func upsertField(key: String, value: String) {
        guard let item else { return }
        let now = env.now()
        var fields = ((try? env.repo.fields(itemId: item.id)) ?? [])
            .filter { $0.key != key }
        fields.append(ExtractedField(
            id: UUID(), createdAt: now, updatedAt: now, deletedAt: nil,
            deviceId: env.deviceId, itemId: item.id, key: key, value: value,
            valueType: .text, confidence: 1, origin: .user))
        try? env.repo.setFields(itemId: item.id, fields)
        notes = MeetingNotes(fields: fields)
    }

    // MARK: Action items / decisions / transcript

    private func section(_ title: LocalizedStringKey, lines: [String]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(PalmyFont.caption)
                .foregroundStyle(PalmyTheme.fgMuted)
            ForEach(lines, id: \.self) { line in
                Text(line.hasPrefix("- ") ? String(line.dropFirst(2)) : line)
                    .font(PalmyFont.body)
                    .foregroundStyle(PalmyTheme.fg)
            }
        }
    }

    private var actionItems: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Action items")
                .font(PalmyFont.caption)
                .foregroundStyle(PalmyTheme.fgMuted)
            ForEach(Array(notes.actionItems.enumerated()), id: \.offset) { i, a in
                HStack(alignment: .top, spacing: 10) {
                    Button {
                        if doneActions.contains(i) { doneActions.remove(i) }
                        else { doneActions.insert(i) }
                    } label: {
                        Image(systemName: doneActions.contains(i) ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(doneActions.contains(i) ? PalmyTheme.accent : PalmyTheme.fgMuted)
                    }
                    .buttonStyle(.plain)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(a.title)
                            .font(PalmyFont.body)
                            .foregroundStyle(doneActions.contains(i) ? PalmyTheme.fgMuted : PalmyTheme.fg)
                            .strikethrough(doneActions.contains(i))
                        Text([a.owner, a.dueDate].compactMap { $0 }.joined(separator: " · "))
                            .font(PalmyFont.caption)
                            .foregroundStyle(PalmyTheme.fgMuted)
                    }
                    Spacer()
                    Button { remindMe(a) } label: {
                        Text("Remind me")
                            .font(PalmyFont.caption)
                            .foregroundStyle(PalmyTheme.accent)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var transcript: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { showTranscript.toggle() } label: {
                HStack {
                    Text("Transcript")
                        .font(PalmyFont.caption)
                        .foregroundStyle(PalmyTheme.fgMuted)
                    Spacer()
                    Image(systemName: showTranscript ? "chevron.up" : "chevron.down")
                        .font(.system(size: 10))
                        .foregroundStyle(PalmyTheme.fgMuted)
                }
            }
            .buttonStyle(.plain)
            if showTranscript {
                TextField("Search transcript", text: $transcriptSearch)
                    .font(PalmyFont.footnote)
                    .padding(.horizontal, 10)
                    .frame(height: 34)
                    .background(PalmyTheme.surface, in: RoundedRectangle(cornerRadius: 8))
                ForEach(filteredTranscript, id: \.self) { line in
                    Text(line)
                        .font(PalmyFont.footnote)
                        .foregroundStyle(PalmyTheme.fg)
                }
            }
        }
    }

    private var filteredTranscript: [String] {
        let lines = (item?.rawText ?? "").split(separator: "\n").map(String.init)
        let q = transcriptSearch.trimmingCharacters(in: .whitespaces).lowercased()
        if q.isEmpty { return lines }
        return lines.filter { $0.lowercased().contains(q) }
    }

    // MARK: Share

    /// Summary in the current style — structured when generated, else the
    /// item's default summary.
    private var summaryText: String {
        if let styled { return styled.plainText() }
        return item?.summary ?? ""
    }

    private var shareText: String? {
        guard let item else { return nil }
        var s = item.title + "\n" + (summaryText.isEmpty ? "" : summaryText + "\n")
        if !notes.actionItems.isEmpty {
            s += "\nTo-dos:\n" + notes.actionItems.map { "- \($0.title)" }.joined(separator: "\n")
        }
        s += "\n\n" + item.rawText
        return s
    }

    private func copySummary() {
        guard let item else { return }
        UIPasteboard.general.string = item.title + "\n\n" + summaryText
        flashCopied()
    }

    private func copyTranscript() {
        UIPasteboard.general.string = item?.rawText ?? ""
        flashCopied()
    }

    private func flashCopied() {
        copiedToast = true
        Task {
            try? await Task.sleep(nanoseconds: 1_600_000_000)
            copiedToast = false
        }
    }

    private func sendEmail() {
        // Mail not configured → fall back to the share sheet via ShareLink
        // (kept visible regardless), else open the composer.
        if MFMailComposeViewController.canSendMail() {
            showMail = true
        } else if let body = (item?.title ?? "") as String?,
              let url = URL(string: "mailto:?subject=\(body.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "")&body=\((summaryText + "\n\n" + (item?.rawText ?? "")).addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "")"),
              UIApplication.shared.canOpenURL(url) {
            UIApplication.shared.open(url)
        }
    }

    /// HTML body for Mail — light formatting matching the styled summary.
    private func emailBody() -> String {
        var out = ""
        if let s = styled {
            for sec in s.sections {
                if let h = sec.heading { out += "<h3>\(h)</h3>" }
                if let p = sec.paragraph { out += "<p>\(p)</p>" }
                if let b = sec.bullets, !b.isEmpty {
                    out += "<ul>" + b.map { "<li>\($0)</li>" }.joined() + "</ul>"
                }
            }
        } else {
            out = summaryText.split(separator: "\n").map { "<p>\($0)</p>" }.joined()
        }
        return out
    }

    private func fieldsValue(_ key: String) -> String? {
        guard let item else { return nil }
        return (try? env.repo.fields(itemId: item.id))?
            .first(where: { $0.key == key })?.value
    }

    private func remindMe(_ a: MeetingActionItem) {
        guard let item else { return }
        let r = a.reminder(itemId: item.id, deviceId: env.deviceId,
                           now: env.now(),
                           timeZoneId: TimeZone.current.identifier,
                           hour: AppPrefs.reminderMinutes / 60)
        try? env.repo.saveReminder(r)
        Task { await env.rescheduleNotifications() }
    }

    private func load() {
        item = try? env.repo.item(id: itemId)
        let fields = (try? env.repo.fields(itemId: itemId)) ?? []
        notes = MeetingNotes(fields: fields)
        style = fields.first(where: { $0.key == "summary.style" })?.value
            ?? AppPrefs.summaryStyle
        tone = AppPrefs.summaryTone
        length = AppPrefs.summaryLength
        styled = cachedSummary(style)
        #if DEBUG
        // `-PalmySummaryStyle todo` forces a regen in that style so each
        // of the five styles can be screenshotted on the same meeting.
        if let i = ProcessInfo.processInfo.arguments.firstIndex(of: "-PalmySummaryStyle"),
           ProcessInfo.processInfo.arguments.indices.contains(i + 1) {
            selectStyle(ProcessInfo.processInfo.arguments[i + 1])
        }
        #endif
    }
}

/// `MFMailComposeViewController` wrapper — subject = emailSubject or title,
/// body = the current style (light HTML).
struct MailComposer: UIViewControllerRepresentable {
    let subject: String
    let body: String
    let onDone: () -> Void

    func makeUIViewController(context: Context) -> MFMailComposeViewController {
        let vc = MFMailComposeViewController()
        vc.setSubject(subject)
        vc.setMessageBody(body, isHTML: true)
        vc.mailComposeDelegate = context.coordinator
        return vc
    }

    func updateUIViewController(_ vc: MFMailComposeViewController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(onDone: onDone) }

    final class Coordinator: NSObject, MFMailComposeViewControllerDelegate {
        let onDone: () -> Void
        init(onDone: @escaping () -> Void) { self.onDone = onDone }
        func mailComposeController(_ c: MFMailComposeViewController,
                                   didFinishWith result: MFMailComposeResult,
                                   error: Error?) {
            onDone()
        }
    }
}
