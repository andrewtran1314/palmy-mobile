import GRDB
import MessageUI
import NaturalLanguage
import PalmyCore
import SwiftUI

/// Meeting detail: header, styled summary (picker + tone/length, AI regen
/// with per-style field cache), action items with "Remind me", decisions,
/// collapsible timestamped transcript, share + delete.
struct MeetingDetailView: View {
    let itemId: UUID
    /// Citation deep-link: expand the transcript and land on this offset.
    var focusSeconds: Int? = nil
    let onDeleted: () -> Void
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss

    @State private var item: Item?
    @State private var notes = MeetingNotes(fields: [])
    @State private var doneActions: Set<Int> = []
    @State private var tab: MeetingTab = .transcript
    @State private var pagerGeneration = 0
    @State private var highlightedLine: Int?
    @State private var notesDraft = ""
    @State private var notesSaveTask: Task<Void, Never>?
    @State private var notesRefinement: MeetingNotesRefinementRequest?
    @State private var transcriptPageW: CGFloat = 320
    @FocusState private var notesEditing: Bool
    @Namespace private var tabNamespace
    @Environment(MeetingSession.self) private var session
    @State private var confirmDelete = false
    @State private var confirmRetranscription = false
    @State private var retranscribing = false
    @State private var retranscriptionFailed = false
    @State private var observedFields: [ExtractedField] = []
    @State private var transcriptSearch = ""
    @State private var style = "default"
    @State private var tone = "neutral"
    @State private var length = "short"
    @State private var styled: MeetingSummaryResult?
    @State private var generating = false
    @State private var quotaPaused = false
    @State private var copiedToast = false
    @State private var showMail = false
    @State private var askVM: MeetingAskViewModel?
    /// Non-nil presents the answer sheet (.sheet(item:) — never a blank).
    @State private var presentedAskVM: MeetingAskViewModel?
    @State private var askMail: AskMailDraft?
    @State private var jobError: String?
    @State private var jobFailed = false

    var body: some View {
        VStack(spacing: 0) {
            header
                .padding(.horizontal, PalmyTheme.Spacing.lg)
                .padding(.top, PalmyTheme.Spacing.sm)
            tabBar
                .padding(.top, PalmyTheme.Spacing.md)
            TabView(selection: $tab) {
                thoughtsPage.tag(MeetingTab.thoughts)
                transcriptPage.tag(MeetingTab.transcript)
                summaryPage.tag(MeetingTab.summary)
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .id(pagerGeneration)
        }
        .background(PalmyTheme.bg)
        .safeAreaInset(edge: .bottom) {
            bottomBar
        }
        .onChange(of: tab) { _, newTab in
            if newTab != .thoughts { notesEditing = false }
        }
        .onChange(of: notesEditing) { _, editing in
            if !editing { saveNotesNow() }
        }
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
                    if hasRetainedAudio && !transcriptionPending {
                        Button { confirmRetranscription = true } label: {
                            Label("Re-transcribe audio", systemImage: "waveform")
                        }
                        .disabled(!env.isOnline || env.meetingConnectionConstrained
                                  || session.recorder?.meetingId == itemId
                                  || item?.status == .processing || generating || retranscribing)
                    }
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
        .task(id: itemId) {
            let observation = ValueObservation.tracking { db in
                (try Item.fetchOne(db, key: itemId),
                 try ExtractedField.filter(Column("itemId") == itemId && Column("deletedAt") == nil)
                     .fetchAll(db))
            }
            do {
                for try await (updatedItem, fields) in observation.values(in: env.db.queue) {
                    item = updatedItem
                    observedFields = fields
                    notes = MeetingNotes(fields: fields)
                    styled = cachedSummary(style)
                }
            } catch {}
        }
        .onAppear {
            load()
            notesDraft = notesUser
            if let focusSeconds {
                tab = .transcript
                highlightedLine = lineIndex(for: focusSeconds)
            } else {
                // Granola-style landing: summary when ready, transcript
                // while it's still baking.
                tab = (styled != nil || !summaryLines.isEmpty)
                    ? .summary : .transcript
            }
        }
        .onDisappear { saveNotesNow() }
        .sheet(item: $notesRefinement) { request in
            MeetingNotesRefinementSheet(request: request) { replacement in
                guard notesDraft == request.text else { return }
                notesDraft = replacement
                saveNotesNow()
            } onReminder: { action in
                var reminder = action.reminder(itemId: itemId, deviceId: env.deviceId,
                                               now: env.now(), timeZoneId: TimeZone.current.identifier)
                if let day = reminder.fireAt {
                    let minutes = AppPrefs.reminderMinutes
                    reminder.fireAt = Calendar.current.date(bySettingHour: minutes / 60,
                                                           minute: minutes % 60, second: 0, of: day)
                }
                if let fireAt = reminder.fireAt, fireAt <= env.now() { reminder.fireAt = nil }
                reminder.state = reminder.fireAt == nil ? .suggested : .scheduled
                try env.repo.saveReminder(reminder)
                Task { await env.rescheduleNotifications() }
            }
        }
        .sheet(isPresented: $showMail) {
            if let item {
                MailComposer(subject: styled?.emailSubject ?? item.title,
                             body: emailBody()) { showMail = false }
                    .ignoresSafeArea()
            }
        }
        // Closing the sheet ends the conversation — nothing kept in memory.
        .sheet(item: $presentedAskVM, onDismiss: { askVM = nil }) { vm in
            MeetingAskSheet(vm: vm,
                            onCitation: openCitation,
                            onSave: { round in saveAnswer(round) },
                            onRemind: { remindMe($0) },
                            onEmail: { askMail = AskMailDraft(subject: $0.subject, body: $0.body) },
                            onUpgrade: {
                                NotificationCenter.default.post(
                                    name: .palmyOpenPaywall, object: nil)
                            })
        }
        .sheet(item: $askMail) { mail in
            MailComposer(subject: mail.subject, body: mail.body) { askMail = nil }
                .ignoresSafeArea()
        }
        .alert("Delete this meeting?", isPresented: $confirmDelete) {
            Button("Delete", role: .destructive) {
                if let item, (try? env.repo.softDelete(id: item.id)) != nil {
                    try? FileManager.default.removeItem(at: MeetingAudioTake.directory(
                        for: item.id, in: AccountStore.current))
                }
                dismiss()
                onDeleted()
            }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Re-transcribe audio?", isPresented: $confirmRetranscription) {
            Button("Re-transcribe audio") { retranscribe() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Palmy keeps meeting audio on this iPhone for 7 days after transcription. Re-transcribing sends that audio to update the transcript and summary.")
        }
        .alert("Couldn't re-transcribe audio", isPresented: $retranscriptionFailed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Your transcript hasn't changed. Check your connection and try again.")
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
        guard let created = item?.createdAt else { return "" }
        let day: String
        if Calendar.current.isDateInToday(created) {
            day = String(localized: "Today")
        } else if Calendar.current.isDateInYesterday(created) {
            day = String(localized: "Yesterday")
        } else {
            day = created.formatted(.dateTime.weekday(.wide).day().month(.wide))
        }
        var parts = ["\(day) • \(created.formatted(.dateTime.hour().minute()))"]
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
            } else {
                emptySummaryState
            }
        }
    }

    /// No summary yet — honest state instead of an empty section: failed
    /// (with Retry), quota-paused, or still being read.
    /// Hidden `transcription.pending` marker — audio still being
    /// transcribed, so no settle/summarize copy yet.
    private var transcriptionPending: Bool {
        MeetingItem.hasTranscriptionPending(observedFields)
    }

    private var hasRetainedAudio: Bool {
        MeetingAudioTake.all(for: itemId, in: AccountStore.current)
            .contains { $0.isRetained(at: env.now()) }
    }

    private func retranscribe() {
        retranscribing = true
        Task {
            defer { retranscribing = false }
            do {
                try await env.deferredTranscriber.retranscribe(itemId: itemId, now: env.now())
            } catch {
                retranscriptionFailed = true
            }
        }
    }

    @ViewBuilder
    private var emptySummaryState: some View {
        if transcriptionPending {
            Text(env.isOnline && !env.meetingConnectionConstrained && !env.meetingsForcedOffline
                 ? String(localized: "Transcribing…")
                 : String(localized: "Transcribing when you're back online…"))
                .font(PalmyFont.footnote)
                .foregroundStyle(PalmyTheme.fgMuted)
        } else if item?.status == .failed || jobFailed {
            HStack(spacing: 10) {
                Text("Couldn't summarize")
                    .font(PalmyFont.footnote)
                    .foregroundStyle(PalmyTheme.fgMuted)
                Button("Retry") {
                    Task {
                        jobFailed = false; jobError = nil
                        try? await env.queue.enqueueExtract(itemId: itemId)
                        await env.queue.drain()
                        load()
                    }
                }
                .font(PalmyFont.caption.weight(.semibold))
                .foregroundStyle(PalmyTheme.accent)
                .buttonStyle(.plain)
                .accessibilityIdentifier("summaryRetry")
            }
        } else if jobError?.hasPrefix("quotaExceeded") == true {
            Text("Waiting for your weekly AI quota")
                .font(PalmyFont.footnote)
                .foregroundStyle(PalmyTheme.fgMuted)
        } else if item != nil, !(item?.rawText.isEmpty ?? true) {
            Text("Palmy is reading this…")
                .font(PalmyFont.footnote)
                .foregroundStyle(PalmyTheme.fgMuted)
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

    // MARK: Ask

    /// ask.suggestions chips above the composer.
    @ViewBuilder
    private var askChips: some View {
        let chips = MeetingItem.askSuggestions(
            from: (try? env.repo.fields(itemId: itemId)) ?? [])
        if !chips.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(chips.prefix(5), id: \.self) { chip in
                        Button { ask(chip) } label: {
                            Text(chip)
                                .font(PalmyFont.caption.weight(.medium))
                                .foregroundStyle(PalmyTheme.fg)
                                .lineLimit(1)
                                .padding(.horizontal, 12).padding(.vertical, 8)
                                .background(PalmyTheme.surface, in: Capsule())
                                .overlay(Capsule().strokeBorder(PalmyTheme.border, lineWidth: 0.5))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private func ask(_ q: String) {
        if askVM == nil {
            askVM = MeetingAskViewModel(env: env, scope: .meeting(itemId))
        }
        presentedAskVM = askVM
        askVM?.ask(q)
    }

    /// Citation tap inside the answer sheet: the sheet drops to medium
    /// (handled there), the transcript opens and lands on the line.
    private func openCitation(_ c: MeetingAskResult.Citation) {
        tab = .transcript
        highlightedLine = c.start.flatMap(lineIndex)
    }

    /// First utterance at-or-after `seconds`, else the last one.
    private func lineIndex(for seconds: Int) -> Int? {
        let lines = transcriptLines
        if let i = lines.firstIndex(where: { ($0.seconds ?? 0) >= seconds }) {
            return i
        }
        return lines.indices.last
    }

    /// "Save to notes" → append to the hidden ask.saved field; the row
    /// list shows them under "Saved answers" and they sync like any field.
    private func saveAnswer(_ round: MeetingAskViewModel.Round) {
        guard let item else { return }
        let now = env.now()
        var fields = ((try? env.repo.fields(itemId: item.id)) ?? [])
        var saved = MeetingItem.savedAnswers(from: fields)
        saved.append(MeetingSavedAnswer(q: round.question, a: round.result.answer,
                                        citations: round.result.citations,
                                        savedAt: now.timeIntervalSince1970))
        fields = fields.filter { $0.key != MeetingItem.askSavedKey }
        fields.append(ExtractedField(
            id: UUID(), createdAt: now, updatedAt: now, deletedAt: nil,
            deviceId: env.deviceId, itemId: item.id,
            key: MeetingItem.askSavedKey,
            value: MeetingItem.savedAnswersJSON(saved),
            valueType: .text, confidence: 1, origin: .user))
        try? env.repo.setFields(itemId: item.id, fields)
        notes = MeetingNotes(fields: fields)
    }

    private var savedAnswers: [MeetingSavedAnswer] {
        MeetingItem.savedAnswers(from: (try? env.repo.fields(itemId: itemId)) ?? [])
    }

    private var savedAnswersSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Saved answers")
                .font(PalmyFont.caption)
                .foregroundStyle(PalmyTheme.fgMuted)
            ForEach(Array(savedAnswers.enumerated()), id: \.offset) { _, s in
                VStack(alignment: .leading, spacing: 4) {
                    Text(s.q)
                        .font(PalmyFont.body.weight(.semibold))
                        .foregroundStyle(PalmyTheme.fg)
                    Text(s.a)
                        .font(PalmyFont.body)
                        .foregroundStyle(PalmyTheme.fg)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(PalmyTheme.surfaceRaised, in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(PalmyTheme.border, lineWidth: 0.5))
            }
        }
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

    // MARK: Tabs

    private enum MeetingTab: Int { case thoughts, transcript, summary }

    private var tabBar: some View {
        HStack(spacing: PalmyTheme.Spacing.lg) {
            tabButton(.thoughts, String(localized: "My thoughts"))
            tabButton(.transcript, String(localized: "Transcript"))
            tabButton(.summary, String(localized: "✦ Summary"))
            Spacer()
            if tab == .transcript {
                Button { showTranscriptSearch.toggle() } label: {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(PalmyTheme.fgMuted)
                        .frame(width: 44, height: 34)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("transcriptSearchToggle")
            }
        }
        .padding(.horizontal, PalmyTheme.Spacing.lg)
        .overlay(alignment: .bottom) {
            Rectangle().fill(PalmyTheme.border).frame(height: 0.5)
        }
    }

    @State private var showTranscriptSearch = false

    private func tabButton(_ t: MeetingTab, _ label: String) -> some View {
        Button {
            if abs(tab.rawValue - t.rawValue) > 1 { pagerGeneration += 1 }
            tab = t
        } label: {
            VStack(spacing: 6) {
                Text(label)
                    .font(PalmyFont.body.weight(tab == t ? .semibold : .regular))
                    .foregroundStyle(tab == t ? PalmyTheme.fg : PalmyTheme.fgMuted)
                    .lineLimit(1)
                    .fixedSize()
                ZStack {
                    Capsule().fill(.clear).frame(height: 2)
                    if tab == t {
                        Capsule()
                            .fill(PalmyTheme.fg)
                            .frame(height: 2)
                            .matchedGeometryEffect(id: "tabUnderline",
                                                   in: tabNamespace)
                    }
                }
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(tab == t ? .isSelected : [])
        .accessibilityIdentifier("meetingTab-\(t)")
    }

    /// "My notes" — free text synced as the hidden `notes.user` field,
    /// debounced ~600 ms and flushed on disappear.
    private var thoughtsPage: some View {
        VStack(alignment: .leading, spacing: PalmyTheme.Spacing.sm) {
            if !notesEditing { refinementBar }
            thoughtsEditor
        }
        .padding(.horizontal, PalmyTheme.Spacing.lg)
        .padding(.top, PalmyTheme.Spacing.md)
        .padding(.bottom, PalmyTheme.Spacing.sm)
        .onChange(of: notesDraft) { _, _ in
            notesSaveTask?.cancel()
            notesSaveTask = Task {
                try? await Task.sleep(nanoseconds: 600_000_000)
                guard !Task.isCancelled else { return }
                saveNotesNow()
            }
        }
    }

    private var refinementBar: some View {
        let text = notesDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let tooLong = text.utf16.count > MeetingNotesRefinement.maxInputLength
        return VStack(alignment: .leading, spacing: 4) {
            Menu {
                ForEach(MeetingNotesRefinement.allCases, id: \.self) { mode in
                    Button(mode.label) { notesRefinement = .init(mode: mode, text: notesDraft) }
                        .accessibilityIdentifier("meetingRefine-\(mode.rawValue)")
                }
            } label: {
                HStack(spacing: 8) {
                    Text("Refine with AI").font(PalmyFont.body.weight(.semibold))
                    Image(systemName: "chevron.down").font(.footnote.weight(.semibold))
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, PalmyTheme.Spacing.md)
                .padding(.vertical, PalmyTheme.Spacing.sm)
                .frame(minHeight: 44)
                .foregroundStyle(PalmyTheme.fg)
                .background(PalmyTheme.surface, in: RoundedRectangle(cornerRadius: PalmyTheme.Radius.control))
                .overlay {
                    RoundedRectangle(cornerRadius: PalmyTheme.Radius.control)
                        .strokeBorder(PalmyTheme.border, lineWidth: 0.5)
                }
            }
            .opacity(text.isEmpty || !env.isOnline || tooLong ? 0.55 : 1)
            .disabled(text.isEmpty || !env.isOnline || tooLong)
            .accessibilityIdentifier("meetingRefineMenu")
            if !text.isEmpty && (!env.isOnline || tooLong) {
                Text(tooLong ? "AI can refine up to 4,000 characters at a time." : "Connect to refine notes with AI.")
                    .font(PalmyFont.footnote)
                    .foregroundStyle(PalmyTheme.fgMuted)
            }
        }
    }

    private var thoughtsEditor: some View {
        ZStack(alignment: .topLeading) {
            TextEditor(text: $notesDraft)
                .accessibilityIdentifier("meetingNotesEditor")
                .accessibilityLabel("My thoughts")
                .accessibilityHint("Write your notes here. We'll make a separate summary at the end")
                .font(PalmyFont.body)
                .foregroundStyle(PalmyTheme.fg)
                .tint(PalmyTheme.fg)
                .scrollContentBackground(.hidden)
                .focused($notesEditing)
            if notesDraft.isEmpty {
                Text("Write your notes here. We'll make a separate summary at the end")
                    .font(PalmyFont.body)
                    .foregroundStyle(PalmyTheme.fgMuted)
                    .padding(.top, 8)
                    .padding(.horizontal, 5)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, PalmyTheme.Spacing.md)
        .padding(.vertical, PalmyTheme.Spacing.sm)
        .background(PalmyTheme.surface, in: RoundedRectangle(cornerRadius: PalmyTheme.Radius.card))
        .overlay {
            RoundedRectangle(cornerRadius: PalmyTheme.Radius.card)
                .strokeBorder(notesEditing ? PalmyTheme.fg : PalmyTheme.fgMuted.opacity(0.76),
                              lineWidth: notesEditing ? 1.5 : 0.5)
                .allowsHitTesting(false)
        }
    }

    private var transcriptPage: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    if showTranscriptSearch {
                        TextField("Search transcript", text: $transcriptSearch)
                            .font(PalmyFont.footnote)
                            .padding(.horizontal, 10)
                            .frame(height: 34)
                            .background(PalmyTheme.surface,
                                        in: RoundedRectangle(cornerRadius: 8))
                    }
                    ForEach(filteredTranscript, id: \.offset) { row in
                        VStack(alignment: .leading, spacing: PalmyTheme.Spacing.xs) {
                            if let seconds = row.seconds {
                                Text(MeetingTranscript.stamp(seconds))
                                    .font(PalmyFont.caption.monospacedDigit())
                                    .foregroundStyle(PalmyTheme.fgMuted)
                            }
                            Text(row.text)
                                .font(PalmyFont.body)
                                .foregroundStyle(PalmyTheme.fg)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 10)
                                .frame(maxWidth: transcriptPageW * 0.85,
                                       alignment: .leading)
                                .background(
                                    RoundedRectangle(cornerRadius: 18)
                                        .fill(row.offset == highlightedLine
                                              ? PalmyTheme.accentSoft
                                              : Color.clear)
                                        .padding(-3))
                                .background(PalmyTheme.surface,
                                            in: RoundedRectangle(cornerRadius: 16))
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .id(row.offset)
                    }
                }
                .padding(PalmyTheme.Spacing.lg)
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: {
                transcriptPageW = $0
            }
            .onChange(of: highlightedLine) { _, line in
                if let line {
                    withAnimation { proxy.scrollTo(line, anchor: .center) }
                }
            }
        }
    }

    private var summaryPage: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: PalmyTheme.Spacing.lg) {
                summarySection
                if !notes.actionItems.isEmpty { actionItems }
                if !notes.decisions.isEmpty {
                    section("Decisions", lines: notes.decisions)
                }
                if !savedAnswers.isEmpty { savedAnswersSection }
            }
            .padding(PalmyTheme.Spacing.lg)
        }
    }

    // MARK: Bottom bar

    @ViewBuilder private var bottomBar: some View {
        if tab == .thoughts && notesEditing {
            Button("Done") { notesEditing = false }
                .buttonStyle(MeetingPrimaryButtonStyle())
                .fixedSize(horizontal: true, vertical: false)
                .accessibilityIdentifier("meetingNotesDone")
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.horizontal, PalmyTheme.Spacing.lg)
                .padding(.bottom, PalmyTheme.Spacing.sm)
                .background(PalmyTheme.bg)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                if statusState == nil { askChips }
                HStack(spacing: 10) {
                    if statusState != nil {
                        statusPill
                    } else {
                        MeetingAskBar(placeholder: "Ask about this meeting…",
                                      enabled: env.isOnline) { ask($0) }
                            .layoutPriority(1)
                    }
                    Spacer(minLength: 0)
                    resumeButton
                }
                if statusState == nil && !env.isOnline {
                    Text("You're offline — connect to ask.")
                        .font(PalmyFont.caption)
                        .foregroundStyle(PalmyTheme.fgMuted)
                }
            }
            .padding(.horizontal, PalmyTheme.Spacing.lg)
            .padding(.top, 8)
            .padding(.bottom, 4)
            .background(PalmyTheme.bg)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("meetingAskComposer")
        }
    }

    /// Processing state for the left pill — nil when the meeting is ready
    /// and the ask composer should show instead.
    private var statusState: (label: String, spinner: Bool,
                              retry: Bool)? {
        if retranscribing {
            return (String(localized: "Re-transcribing audio…"), true, false)
        }
        if transcriptionPending {
            return (env.isOnline && !env.meetingConnectionConstrained && !env.meetingsForcedOffline
                    ? String(localized: "Transcribing…")
                    : String(localized: "Transcribing when you're back online…"),
                    true, false)
        }
        if item?.status == .failed || jobFailed {
            return (String(localized: "Couldn't summarize"), false, true)
        }
        if generating
            || (styled == nil && summaryLines.isEmpty
                && !(item?.rawText.isEmpty ?? true)) {
            return (String(localized: "Polishing your summary…"), true, false)
        }
        return nil
    }

    @ViewBuilder
    private var statusPill: some View {
        if let pill = statusState {
            HStack(spacing: 8) {
                if pill.spinner { ProgressView().controlSize(.mini) }
                Text(pill.label)
                    .font(PalmyFont.footnote)
                    .foregroundStyle(PalmyTheme.fgMuted)
                if pill.retry {
                    Button(String(localized: "Retry")) {
                        Task {
                            jobFailed = false; jobError = nil
                            try? await env.queue.enqueueExtract(itemId: itemId)
                            await env.queue.drain()
                            load()
                        }
                    }
                    .font(PalmyFont.footnote.weight(.semibold))
                    .foregroundStyle(PalmyTheme.accent)
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("summaryRetry")
                }
            }
            .padding(.horizontal, 14)
            .frame(height: 40)
            .background(PalmyTheme.surface, in: Capsule())
            .overlay(Capsule().strokeBorder(PalmyTheme.border, lineWidth: 0.5))
        }
    }

    /// Continue recording into this meeting — the session merges the new
    /// segments into this item on stop.
    private var resumeButton: some View {
        Button {
            guard let item else { return }
            let base = Double(fieldsValue("durationSeconds").flatMap(Int.init) ?? 0)
            let language = fieldsValue(MeetingItem.speechLanguageKey)
                .flatMap(MeetingSpeechLanguage.init(rawValue:)) ?? AppPrefs.meetingSpeechLanguage
            session.begin(title: item.title, language: language,
                          resuming: itemId, baseSeconds: base)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "record.circle")
                    .font(.system(size: 14, weight: .semibold))
                Text("Resume")
                    .font(PalmyFont.body.weight(.semibold))
            }
            .foregroundStyle(PalmyTheme.onAccent)
            .padding(.horizontal, 16)
            .frame(height: 40)
            .background(PalmyTheme.accent, in: Capsule())
            .fixedSize()
        }
        .buttonStyle(.plain)
        .disabled(session.active || transcriptionPending || retranscribing)
        .opacity(session.active || transcriptionPending || retranscribing ? 0.5 : 1)
        .accessibilityIdentifier("meetingResume")
    }

    // MARK: Notes field

    private var notesUser: String {
        fieldsValue("notes.user") ?? ""
    }

    private func saveNotesNow() {
        notesSaveTask?.cancel(); notesSaveTask = nil
        let v = notesDraft
        guard v != notesUser else { return }
        upsertField(key: "notes.user", value: v)
    }

    /// Raw transcript lines with parsed [mm:ss] offsets so citations can
    /// scroll to and highlight the right utterance.
    private var transcriptLines: [(offset: Int, seconds: Int?, text: String)] {
        (item?.rawText ?? "").split(separator: "\n").enumerated().map { i, l in
            let s = String(l)
            let parsed = MeetingRetrieval.parseLine(s)
            return (i, parsed?.seconds, parsed?.text ?? s)
        }
    }

    private var filteredTranscript: [(offset: Int, seconds: Int?, text: String)] {
        let lines = transcriptLines
        let q = transcriptSearch.trimmingCharacters(in: .whitespaces).lowercased()
        if q.isEmpty { return lines }
        return lines.filter { $0.text.lowercased().contains(q) }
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
        observedFields = fields
        notes = MeetingNotes(fields: fields)
        style = fields.first(where: { $0.key == "summary.style" })?.value
            ?? AppPrefs.summaryStyle
        tone = AppPrefs.summaryTone
        length = AppPrefs.summaryLength
        styled = cachedSummary(style)
        jobFailed = item?.status == .failed
        Task {
            if let e = try? await env.queue.lastJobError(itemId: itemId) {
                jobError = e.error
                jobFailed = e.state == .failed || (item?.status == .failed)
            }
        }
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
