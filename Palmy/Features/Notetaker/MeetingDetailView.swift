import GRDB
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize

    @State private var item: Item?
    @State private var notes = MeetingNotes(fields: [])
    @State private var doneActions: Set<Int> = []
    @State private var showSummaryChecklist = false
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
    @State private var confirmGapFill = false
    @State private var gapPromptShown = false
    @State private var retranscribing = false
    @State private var retranscriptionFailed = false
    /// Action-item titles that already have a reminder — the button
    /// flips to a check state instead of creating duplicates.
    @State private var remindedActions: Set<String> = []
    @State private var observedFields: [ExtractedField] = []
    @State private var transcriptSearch = ""
    @State private var style = "default"
    @State private var tone = "neutral"
    @State private var length = "short"
    @State private var styled: MeetingSummaryResult?
    @State private var summaryRequest: SummaryRequest?
    @State private var failedSummaryRequest: SummaryRequest?
    @State private var summaryFailure: SummaryFailure?
    @State private var draftSummaryText = ""
    @State private var queuedSummaryText = ""
    @State private var revealSummaryTask: Task<Void, Never>?
    @State private var editSummaryFormat = false
    private struct SummaryRequest: Identifiable {
        let id = UUID()
        let style: String
        let tone: String
        let length: String
        let customFormat: String?
    }
    private enum SummaryFailure { case offline, interrupted }
    private var generating: Bool { summaryRequest != nil }
    private var canFormatSummary: Bool {
        !(item?.rawText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
            && !transcriptionPending && !retranscribing && !summaryQuotaPaused
    }
    @State private var quotaPaused = false
    @State private var showPlans = false
    @State private var titleEdit: TitleEdit?
    private struct TitleEdit: Identifiable {
        let id = UUID()
        let title: String
    }
    @State private var copiedToast = false
    @State private var showShareSheet = false
    @State private var showMail = false
    @State private var emailOverride: EmailDraft?
    @State private var emailTone: EmailTone?
    @State private var requestedEmailTone: EmailTone?
    @State private var askVM: MeetingAskViewModel?
    /// Non-nil presents the answer sheet (.sheet(item:) — never a blank).
    @State private var presentedAskVM: MeetingAskViewModel?
    @State private var summaryJob: AIJob?
    private var summaryQuotaPaused: Bool { summaryJob?.isAIQuotaPaused == true }
    private var jobFailed: Bool { summaryJob?.state == .failed }

    /// The extract job is parked on a rate-limit/quota retry far in the
    /// future — the item still shows its transcript, but spinning a
    /// "Polishing…" skeleton for hours reads as stuck.
    private var summaryDelayed: Bool {
        guard let job = summaryJob, job.state == .queued,
              styled == nil, summaryLines.isEmpty, !summaryQuotaPaused,
              let err = job.lastError,
              err.hasPrefix("rateLimited") || err.hasPrefix("quotaExceeded")
        else { return false }
        return job.nextAttemptAt > env.now().addingTimeInterval(60)
    }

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
                    Button { showShareSheet = true } label: {
                        Label("Share link…", systemImage: "link")
                    }
                    if let shareText { ShareLink(item: shareText) { Label("Share…", systemImage: "square.and.arrow.up") } }
                    Button { sendEmail() } label: {
                        Label("Send as email", systemImage: "envelope")
                    }
                    .disabled(summaryEmail?.body.isEmpty != false)
                    .accessibilityIdentifier("meetingSummaryEmail")
                    Divider()
                    Button(role: .destructive) { confirmDelete = true } label: {
                        Label("Delete", systemImage: "trash")
                    }
                } label: { Image(systemName: "ellipsis.circle") }
                    .accessibilityIdentifier("meetingMore")
            }
        }
        .task(id: itemId) {
            let observation = ValueObservation.tracking { db in
                (try Item.fetchOne(db, key: itemId),
                 try ExtractedField.filter(Column("itemId") == itemId && Column("deletedAt") == nil)
                     .fetchAll(db),
                 try AIJob.summaryJobs.filter(Column("itemId") == itemId).fetchOne(db))
            }
            do {
                for try await (updatedItem, fields, job) in observation.values(in: env.db.queue) {
                    item = updatedItem
                    observedFields = fields
                    notes = MeetingNotes(fields: fields)
                    if !generating { styled = cachedSummary(style) }
                    summaryJob = job
                }
            } catch {}
        }
        .onChange(of: observedFields) { _, fields in
            maybePromptGapFill(fields)
        }
        .onChange(of: env.isOnline) { _, _ in
            maybePromptGapFill(observedFields)
        }
        .onAppear {
            load()
            notesDraft = notesUser
            if let focusSeconds {
                tab = .transcript
                highlightedLine = lineIndex(for: focusSeconds)
            } else {
                tab = (summaryQuotaPaused || showsSummarySkeleton || styled != nil || !summaryLines.isEmpty)
                    ? .summary : .transcript
            }
        }
        .task(id: summaryRequest?.id) {
            if let request = summaryRequest { await generateSummary(request) }
        }
        .onDisappear {
            saveNotesNow()
            clearSummaryStream()
            summaryRequest = nil
        }
        .navigationDestination(isPresented: $showPlans) {
            PaywallView(onBack: { showPlans = false })
        }
        .sheet(item: $titleEdit) { edit in
            MeetingTitleEditor(title: edit.title) { value in
                try env.repo.renameMeeting(id: itemId, title: value, now: env.now())
                item = try env.repo.item(id: itemId)
            }
        }
        .sheet(isPresented: $editSummaryFormat) {
            CustomSummaryEditor(format: fieldsValue("summary.customFormat")
                                ?? AppPrefs.customSummaryFormat(for: env.storeAccountId)) { format in
                AppPrefs.saveCustomSummaryFormat(format, for: env.storeAccountId)
                if format == fieldsValue("summary.customFormat"), let cached = cachedSummary("custom") {
                    applyCachedSummary(cached, style: "custom")
                } else {
                    beginSummary(style: "custom", customFormat: format)
                }
            }
        }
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
        .sheet(isPresented: $showShareSheet) {
            MeetingShareSheet(itemId: itemId)
                .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $showMail, onDismiss: { requestedEmailTone = nil }) {
            if let draft = summaryEmail {
                EmailDraftSheet(draft: draft, tone: emailTone ?? EmailTone(rawValue: tone) ?? .neutral,
                                selectedTone: requestedEmailTone, asHTML: true) { draft, tone in
                    emailOverride = draft
                    emailTone = tone
                }
            }
        }
        // Closing the sheet ends the conversation — nothing kept in memory.
        .sheet(item: $presentedAskVM, onDismiss: { askVM = nil }) { vm in
            MeetingAskSheet(vm: vm,
                            onCitation: openCitation,
                            onSave: { round in saveAnswer(round) },
                            onRemind: { remindMe($0) },
                            onUpgrade: {
                                NotificationCenter.default.post(
                                    name: .palmyOpenPaywall, object: nil)
                            })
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
        .alert("Some of this meeting wasn't transcribed", isPresented: $confirmGapFill) {
            Button("Re-transcribe audio") {
                clearGapMarker()
                retranscribe()
            }
            Button("Not now", role: .cancel) { clearGapMarker() }
        } message: {
            Text("The connection dropped mid-meeting. Palmy can re-transcribe the saved audio to fill in the gaps and update the summary.")
        }
        .alert("Couldn't re-transcribe audio", isPresented: $retranscriptionFailed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Your transcript hasn't changed. Check your connection and try again.")
        }
        .alert("Weekly AI limit reached", isPresented: $quotaPaused) {
            Button("Upgrade to Pro") { showPlans = true }
            Button("Later", role: .cancel) {}
        } message: {
            Text("Summaries resume Monday, or go unlimited with Pro.")
        }
    }

    private var header: some View {
        let title = item?.title.isEmpty == false ? item!.title : String(localized: "Meeting")
        return VStack(alignment: .leading, spacing: 0) {
            Button {
                titleEdit = TitleEdit(title: title)
            } label: {
                HStack(spacing: PalmyTheme.Spacing.sm) {
                    Text(title)
                        .font(PalmyFont.title)
                        .foregroundStyle(PalmyTheme.fg)
                        .multilineTextAlignment(.leading)
                    Image(systemName: "pencil")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(PalmyTheme.fgMuted)
                        .accessibilityHidden(true)
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(item == nil)
            .accessibilityHint("Edit meeting title")
            .accessibilityIdentifier("meetingEditTitle")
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

    private var showsSummarySkeleton: Bool {
        guard styled == nil, !transcriptionPending, !retranscribing,
              item?.status != .failed, !jobFailed,
              !summaryQuotaPaused, !summaryDelayed else { return false }
        let pending = item?.status == .captured || item?.status == .processing
        return (!generating && pending && summaryLines.isEmpty && !(item?.rawText.isEmpty ?? true))
    }

    private var summarySkeleton: some View {
        let widths: [CGFloat] = [0.46, 1, 0.72, 0.79]
        return GeometryReader { geometry in
            VStack(alignment: .leading, spacing: 11) {
                ForEach(0..<12) { row in
                    RoundedRectangle(cornerRadius: 4)
                        .fill(PalmyTheme.border.opacity(0.62))
                        .frame(width: geometry.size.width * widths[row % widths.count], height: 9)
                }
            }
        }
        .frame(height: 229)
        .accessibilityHidden(true)
    }

    private var summarySection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Summary")
                    .font(PalmyFont.footnote.weight(.semibold))
                    .foregroundStyle(PalmyTheme.fgMuted)
                if generating {
                    Group {
                        if reduceMotion {
                            Image(systemName: "circle.dotted").font(.footnote)
                        } else {
                            ProgressView().controlSize(.mini)
                        }
                    }
                    .foregroundStyle(PalmyTheme.fgMuted)
                    .accessibilityLabel("Writing summary…")
                }
                Spacer()
                stylePicker
                optionsMenu
            }
            if fieldsValue("summary.degraded") != nil {
                Text("Drafted on-device while offline — it will be rewritten once you're back online.")
                    .font(PalmyFont.caption)
                    .foregroundStyle(PalmyTheme.fgMuted)
            }
            if !generating, summaryFailure == nil, canFormatSummary, let preferredStyle {
                Button { selectStyle(preferredStyle) } label: {
                    Text("Use \(styleName(preferredStyle))")
                        .font(PalmyFont.footnote.weight(.semibold))
                        .frame(minHeight: 44, alignment: .leading)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("preferredMeetingSummary")
            }
            if let request = summaryRequest {
                let preview = MeetingSummaryPreview.render(draftSummaryText, email: request.style == "email")
                if preview.emailSubject != nil || !preview.sections.isEmpty {
                    styledBody(preview)
                        .accessibilityElement(children: .contain)
                        .accessibilityIdentifier("streamingMeetingSummary")
                } else {
                    summarySkeleton
                }
            } else if style == "email", let emailOverride {
                Text(emailOverride.shareText)
                    .font(PalmyFont.body)
                    .foregroundStyle(PalmyTheme.fg)
            } else if let s = styled {
                styledBody(s)
            } else if !summaryLines.isEmpty {
                ForEach(summaryLines, id: \.self) { line in
                    if line.hasPrefix("- ") {
                        summaryBulletRow(String(line.dropFirst(2)))
                    } else {
                        Text(line)
                            .font(PalmyFont.body)
                            .foregroundStyle(PalmyTheme.fg)
                    }
                }
            } else {
                emptySummaryState
            }
            if style == "email", !generating, summaryEmail?.body.isEmpty == false {
                Button("Send as email", action: sendEmail)
                    .font(PalmyFont.body.weight(.semibold))
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("meetingRecapEmail")
            }
            if !generating, let failure = summaryFailure {
                HStack {
                    Text(failure == .offline ? "Connect to update the summary." : "Couldn’t finish this summary.")
                        .font(PalmyFont.footnote)
                        .foregroundStyle(PalmyTheme.fgMuted)
                    Spacer(minLength: 8)
                    Button("Try again") {
                        guard let request = failedSummaryRequest else { return }
                        summaryFailure = nil
                        summaryRequest = request
                    }
                    .font(PalmyFont.footnote.weight(.semibold))
                    .foregroundStyle(PalmyTheme.fg)
                    .frame(minHeight: 44)
                }
                .padding(.horizontal, 12)
                .palmyCard()
            }
        }
    }

    private var preferredStyle: String? {
        let preferred = fieldsValue("summary.style") ?? AppPrefs.summaryStyle
        guard preferred != "default", preferred != style,
              SettingsView.summaryStyles.contains(where: { $0.0 == preferred }) else { return nil }
        return preferred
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

    /// First-open prompt for meetings that lost the stream mid-way:
    /// offer a one-shot opt-in re-transcribe while the audio is retained.
    /// Declining (or expired audio) clears the flag for good.
    private func maybePromptGapFill(_ fields: [ExtractedField]) {
        guard !gapPromptShown,
              fields.contains(where: { $0.key == MeetingItem.transcriptionIncompleteKey }),
              !transcriptionPending, !retranscribing,
              session.recorder?.meetingId != itemId else { return }
        if !hasRetainedAudio {
            clearGapMarker()  // nothing left to re-transcribe
            gapPromptShown = true
            return
        }
        // Offline now — keep the flag so the prompt can fire on reconnect.
        guard env.isOnline && !env.meetingConnectionConstrained else { return }
        gapPromptShown = true
        confirmGapFill = true
    }

    private func clearGapMarker() {
        var fields = observedFields
        fields.removeAll { $0.key == MeetingItem.transcriptionIncompleteKey }
        try? env.repo.setFields(itemId: itemId, fields)
    }

    @ViewBuilder
    private var emptySummaryState: some View {
        if transcriptionPending {
            Text(env.canRunDeferredTranscription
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
            Divider()
            let hasCustomSummary = cachedSummary("custom") != nil
            Button {
                if style != "custom" || !hasCustomSummary { selectStyle("custom") }
            } label: {
                Label(hasCustomSummary ? "Custom format" : "Custom…",
                      systemImage: style == "custom" && hasCustomSummary ? "checkmark" : "slider.horizontal.3")
            }
            .accessibilityIdentifier("customMeetingSummaryStyle")
            if hasCustomSummary {
                Button {
                    editSummaryFormat = true
                } label: {
                    Label("Edit custom format…", systemImage: "pencil")
                }
            }
        } label: {
            HStack(spacing: 6) {
                Text(styleName(summaryRequest?.style ?? style))
                    .font(PalmyFont.footnote.weight(.semibold))
                Image(systemName: "chevron.down")
                    .font(.system(size: 10, weight: .semibold))
            }
            .foregroundStyle(PalmyTheme.fg)
            .padding(.horizontal, 12)
            .frame(minHeight: 44)
            .background(PalmyTheme.surface, in: Capsule())
            .overlay(Capsule().strokeBorder(PalmyTheme.border, lineWidth: 0.5))
        }
        .disabled(generating || !canFormatSummary)
        .accessibilityIdentifier("summaryStylePicker")
    }

    private var optionsMenu: some View {
        Menu {
            Menu(String(localized: "Tone · \(style == "email" ? (emailTone?.label ?? toneName(tone)) : toneName(tone))")) {
                ForEach(EmailTone.allCases) { t in
                    Button(t.label) {
                        if style == "email", summaryEmail?.body.isEmpty == false {
                            requestedEmailTone = t
                            sendEmail()
                        } else if t.rawValue != tone {
                            beginSummary(style: style, tone: t.rawValue)
                        }
                    }
                }
            }
            Menu(String(localized: "Length · \(lengthName(length))")) {
                ForEach(["short", "detailed"], id: \.self) { l in
                    Button(lengthName(l)) {
                        if l != length { beginSummary(style: style, length: l) }
                    }
                }
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(PalmyTheme.fgMuted)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .disabled(generating || !canFormatSummary)
        .accessibilityIdentifier("summaryOptions")
    }

    @ViewBuilder
    private func styledBody(_ s: MeetingSummaryResult) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            if let subj = s.emailSubject {
                Text(subj)
                    .font(PalmyFont.body.weight(.semibold))
                    .foregroundStyle(PalmyTheme.fg)
            }
            ForEach(Array(s.sections.enumerated()), id: \.offset) { _, sec in
                VStack(alignment: .leading, spacing: 6) {
                    if let h = sec.heading {
                        Text(h)
                            .font(PalmyFont.body.weight(.semibold))
                            .foregroundStyle(PalmyTheme.fg)
                            .accessibilityAddTraits(.isHeader)
                    }
                    if let p = sec.paragraph {
                        Text(p)
                            .font(PalmyFont.body)
                            .foregroundStyle(PalmyTheme.fg)
                    }
                    ForEach(Array((sec.bullets ?? []).enumerated()), id: \.offset) { _, bullet in
                        summaryBulletRow(bullet)
                    }
                }
            }
        }
    }

    private func summaryBulletRow(_ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("•")
                .font(PalmyFont.body.weight(.semibold))
                .foregroundStyle(PalmyTheme.fgMuted)
                .accessibilityHidden(true)
            Text(text)
                .font(PalmyFont.body)
                .foregroundStyle(PalmyTheme.fg)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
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
        if id == "custom" { return String(localized: "Custom format") }
        return SettingsView.summaryStyles.first(where: { $0.0 == id })?.1
            ?? String(localized: "Default")
    }
    private func toneName(_ id: String) -> String {
        (EmailTone(rawValue: id) ?? .neutral).label
    }
    private func lengthName(_ id: String) -> String {
        id == "detailed" ? String(localized: "Detailed") : String(localized: "Short")
    }

    private func selectStyle(_ id: String) {
        if let cached = cachedSummary(id) {
            applyCachedSummary(cached, style: id)
        } else if id == "custom" {
            editSummaryFormat = true
        } else {
            beginSummary(style: id)
        }
    }

    private func applyCachedSummary(_ result: MeetingSummaryResult, style id: String) {
        guard !generating else { return }
        style = id
        styled = result
        doneActions.removeAll()
        showSummaryChecklist = false
        summaryFailure = nil
        failedSummaryRequest = nil
        upsertField(key: "summary.style", value: id)
    }

    private func beginSummary(style: String, tone: String? = nil, length: String? = nil,
                              customFormat: String? = nil) {
        guard canFormatSummary, !generating else { return }
        let format = customFormat ?? (style == "custom" ? fieldsValue("summary.customFormat") : nil)
        if style == "custom" && (format?.isEmpty ?? true) {
            editSummaryFormat = true
            return
        }
        summaryFailure = nil
        failedSummaryRequest = nil
        summaryRequest = SummaryRequest(style: style, tone: tone ?? self.tone,
                                        length: length ?? self.length, customFormat: format)
    }

    @MainActor
    private func generateSummary(_ request: SummaryRequest) async {
        defer {
            if summaryRequest?.id == request.id {
                clearSummaryStream()
                summaryRequest = nil
            }
        }
        guard let item, canFormatSummary else { return }
        let storeGeneration = env.storeGeneration
        guard env.isOnline else {
            failedSummaryRequest = request
            summaryFailure = .offline
            return
        }
        do {
            var result: MeetingSummaryResult?
            let events = summaryEvents(request, item: item)
            for try await event in events {
                try Task.checkCancellation()
                switch event {
                case .delta(let text):
                    appendSummaryDelta(text)
                case .done(let done):
                    result = done
                case .error:
                    throw ProviderError.invalidResponse
                }
                if result != nil { break }
            }
            guard let result else { throw ProviderError.invalidResponse }
            await revealSummaryTask?.value
            try Task.checkCancellation()
            guard summaryRequest?.id == request.id,
                  env.storeGeneration == storeGeneration,
                  let current = try env.repo.item(id: item.id), current.deletedAt == nil,
                  current.rawText == item.rawText else { return }
            let json = String(decoding: try JSONEncoder().encode(result), as: UTF8.self)
            var values = ["summary.\(request.style)": json, "summary.style": request.style]
            if let format = request.customFormat { values["summary.customFormat"] = format }
            try saveSummaryFields(values, for: item.id)
            style = request.style
            tone = request.tone
            length = request.length
            styled = result
            emailOverride = nil
            emailTone = nil
            doneActions.removeAll()
            showSummaryChecklist = false
            clearSummaryStream()
            summaryRequest = nil
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-PalmyFakeMeetingSummary") { return }
            #endif
            await env.refreshUsage()
        } catch {
            guard !Task.isCancelled else { return }
            if let providerError = error as? ProviderError, case .quotaExceeded = providerError {
                quotaPaused = true
            } else {
                failedSummaryRequest = request
                if let providerError = error as? ProviderError, case .offline = providerError {
                    summaryFailure = .offline
                } else {
                    summaryFailure = .interrupted
                }
            }
        }
    }

    @MainActor
    private func appendSummaryDelta(_ text: String) {
        if reduceMotion {
            draftSummaryText += text
            return
        }
        queuedSummaryText += text
        guard revealSummaryTask == nil else { return }
        revealSummaryTask = Task { @MainActor in
            while !queuedSummaryText.isEmpty && !Task.isCancelled {
                let chunk = queuedSummaryText.prefix(max(4, queuedSummaryText.count / 8))
                draftSummaryText += chunk
                queuedSummaryText.removeFirst(chunk.count)
                do { try await Task.sleep(for: .milliseconds(30)) }
                catch { return }
            }
            revealSummaryTask = nil
        }
    }

    private func clearSummaryStream() {
        revealSummaryTask?.cancel()
        revealSummaryTask = nil
        draftSummaryText = ""
        queuedSummaryText = ""
    }

    private func saveSummaryFields(_ values: [String: String], for id: UUID) throws {
        let now = env.now()
        var fields = try env.repo.fields(itemId: id).filter { values[$0.key] == nil }
        for (key, value) in values {
            fields.append(ExtractedField(id: UUID(), createdAt: now, updatedAt: now, deletedAt: nil,
                                         deviceId: env.deviceId, itemId: id, key: key, value: value,
                                         valueType: .text, confidence: 1, origin: .user))
        }
        try env.repo.setFields(itemId: id, fields)
        observedFields = fields
    }

    private func summaryEvents(_ request: SummaryRequest, item: Item)
        -> AsyncThrowingStream<MeetingSummaryEvent, Error> {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-PalmyFakeMeetingSummary") {
            return Self.fakeSummary(style: request.style, customFormat: request.customFormat)
        }
        #endif
        return env.extraction.summarizeMeetingStream(
            transcript: item.rawText, style: request.style, tone: request.tone, length: request.length,
            meetingDate: item.createdAt, uiLocale: .current, language: meetingLanguage(of: item),
            customFormat: request.customFormat)
    }

    #if DEBUG
    private static func fakeSummary(style: String, customFormat: String?)
        -> AsyncThrowingStream<MeetingSummaryEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                let shouldFail = ProcessInfo.processInfo.arguments.contains("-PalmyFailMeetingSummaryStream")
                let transcript: String
                if style == "email" {
                    transcript = """
                    SUBJECT: Beta launch recap

                    Hi team,

                    The beta will ship on Friday.

                    ## Next steps
                    - Linh will send the onboarding plan.

                    Best regards,
                    """
                } else if style == "daily" {
                    transcript = """
                    ## Outcomes
                    The beta will ship on Friday.

                    ## Progress
                    - Linh owns the onboarding flow.
                    - Duy is handling the crash fixes.

                    ## Blockers
                    - New marketing spend is frozen until February.

                    ## Action items
                    - Own onboarding — Linh
                    - Fix crashes — Duy
                    - Send the deck on Friday.
                    """
                } else {
                    transcript = """
                    ## \(customFormat ?? "Overview")
                    The team kept the Tet campaign and agreed to ship the beta Friday.

                    ## Who owns what
                    - Linh owns onboarding.
                    - Duy owns crash fixes.
                    """
                }
                let chunks = transcript.split(separator: " ", omittingEmptySubsequences: false)
                for (index, raw) in chunks.dropLast().enumerated() {
                    guard !Task.isCancelled else { return }
                    continuation.yield(.delta(String(raw) + " "))
                    try? await Task.sleep(for: .milliseconds(85))
                    if shouldFail && index == 15 {
                        continuation.yield(.error(code: "upstream_error"))
                        continuation.finish()
                        return
                    }
                }
                guard !Task.isCancelled else { return }
                continuation.yield(.delta(String(chunks.last ?? "")))
                var result = MeetingSummaryPreview.render(transcript + "\n", email: style == "email")
                result.actionItems = [
                    .init(title: "Own onboarding", owner: "Linh", dueDate: nil),
                    .init(title: "Fix crashes", owner: "Duy", dueDate: nil),
                ]
                if style == "daily" {
                    result.actionItems.append(.init(title: "Send the deck on Friday", owner: nil, dueDate: nil))
                }
                result.decisions = ["Ship the beta Friday."]
                continuation.yield(.done(result))
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
    #endif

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

    private var summaryActions: [MeetingActionItem] { styled?.actionItems ?? notes.actionItems }
    private var summaryDecisions: [String] { styled?.decisions ?? notes.decisions }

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
            if styled == nil {
                Text("Action items")
                    .font(PalmyFont.caption)
                    .foregroundStyle(PalmyTheme.fgMuted)
            }
            ForEach(Array(summaryActions.enumerated()), id: \.offset) { i, a in
                HStack(alignment: .center, spacing: 8) {
                    Button {
                        if doneActions.contains(i) { doneActions.remove(i) }
                        else { doneActions.insert(i) }
                    } label: {
                        Image(systemName: doneActions.contains(i) ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(doneActions.contains(i) ? PalmyTheme.accent : PalmyTheme.fgMuted)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(doneActions.contains(i) ? "Mark incomplete" : "Mark complete")
                    VStack(alignment: .leading, spacing: 2) {
                        Text(a.title)
                            .font(PalmyFont.body)
                            .foregroundStyle(doneActions.contains(i) ? PalmyTheme.fgMuted : PalmyTheme.fg)
                            .strikethrough(doneActions.contains(i))
                        let metadata = [a.owner, a.dueDate].compactMap { $0 }.joined(separator: " · ")
                        if !metadata.isEmpty {
                            Text(metadata)
                                .font(PalmyFont.caption)
                                .foregroundStyle(PalmyTheme.fgMuted)
                        }
                    }
                    Spacer()
                    let reminded = remindedActions.contains(a.title)
                    Button { remindMe(a) } label: {
                        if reminded {
                            Label("Reminded", systemImage: "checkmark")
                                .font(PalmyFont.footnote.weight(.semibold))
                        } else {
                            Text("Remind me")
                                .font(PalmyFont.footnote.weight(.semibold))
                        }
                    }
                    .foregroundStyle(reminded ? PalmyTheme.fgMuted : PalmyTheme.fg)
                    .frame(minWidth: 44, minHeight: 44)
                    .buttonStyle(.plain)
                    .disabled(reminded)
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
                            if let speaker = row.speaker,
                               speaker != previousSpeaker(before: row.offset) {
                                Text("Speaker \(speaker)")
                                    .font(PalmyFont.caption.weight(.semibold))
                                    .foregroundStyle(PalmyTheme.fgMuted)
                                    .padding(.top, 4)
                            }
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
                if showsSummarySkeleton {
                    summarySkeleton
                } else {
                    if summaryQuotaPaused && !transcriptionPending { summaryQuotaCard }
                    if !summaryQuotaPaused || transcriptionPending || styled != nil || !summaryLines.isEmpty {
                        summarySection
                    }
                    if !generating {
                        if !summaryActions.isEmpty {
                            if styled != nil {
                                DisclosureGroup(isExpanded: $showSummaryChecklist) {
                                    actionItems.padding(.top, 4)
                                } label: {
                                    Text("Task checklist")
                                        .font(PalmyFont.footnote.weight(.semibold))
                                        .foregroundStyle(PalmyTheme.fg)
                                        .frame(minHeight: 44)
                                }
                                .tint(PalmyTheme.fgMuted)
                                .accessibilityIdentifier("summaryTaskChecklist")
                            } else { actionItems }
                        }
                        if !summaryDecisions.isEmpty {
                            section("Decisions", lines: summaryDecisions)
                        }
                    }
                    if !savedAnswers.isEmpty { savedAnswersSection }
                }
            }
            .padding(PalmyTheme.Spacing.lg)
        }
    }

    private var summaryQuotaCard: some View {
        VStack(alignment: .leading, spacing: PalmyTheme.Spacing.sm) {
            Text("Summary paused")
                .font(PalmyFont.headline)
                .foregroundStyle(PalmyTheme.fg)
                .accessibilityIdentifier("meetingSummaryQuota")
            Text("You’ve reached your weekly AI limit. Your transcript is saved, and the summary will resume when your limit resets.")
                .font(PalmyFont.body)
                .foregroundStyle(PalmyTheme.fgMuted)
                .fixedSize(horizontal: false, vertical: true)
            if !env.isPro {
                Button("Upgrade to Pro") { showPlans = true }
                    .buttonStyle(MeetingPrimaryButtonStyle())
                    .padding(.top, PalmyTheme.Spacing.xs)
                    .accessibilityIdentifier("meetingQuotaUpgrade")
            }
        }
        .padding(PalmyTheme.Spacing.lg)
        .frame(maxWidth: .infinity, alignment: .leading)
        .palmyCard()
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
                if statusState == nil && !summaryQuotaPaused { askChips }
                if tab == .summary && showsSummarySkeleton {
                    if typeSize.isAccessibilitySize {
                        VStack(alignment: .trailing, spacing: 8) {
                            statusPill
                            resumeButton
                        }
                    } else {
                        HStack(spacing: 8) {
                            statusPill
                            resumeButton
                        }
                    }
                } else {
                    HStack(spacing: 10) {
                        if statusState != nil {
                            statusPill
                        } else if summaryQuotaPaused {
                            if tab != .summary {
                                Button("Summary paused") { tab = .summary }
                                    .font(PalmyFont.footnote.weight(.semibold))
                                    .foregroundStyle(PalmyTheme.fg)
                                    .padding(.horizontal, 14)
                                    .frame(minHeight: 44)
                                    .background(PalmyTheme.surface, in: Capsule())
                            }
                        } else {
                            MeetingAskBar(placeholder: "Ask about this meeting…",
                                          enabled: env.isOnline) { ask($0) }
                                .layoutPriority(1)
                        }
                        Spacer(minLength: 0)
                        resumeButton
                    }
                }
                if statusState == nil && !summaryQuotaPaused && !env.isOnline {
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
            return (env.canRunDeferredTranscription
                    ? String(localized: "Transcribing…")
                    : String(localized: "Transcribing when you're back online…"),
                    env.canRunDeferredTranscription, false)
        }
        if item?.status == .failed || jobFailed {
            return (String(localized: "Couldn't summarize"), false, true)
        }
        if summaryDelayed {
            return (String(localized: "Palmy will read this later"), false, false)
        }
        if showsSummarySkeleton {
            return (String(localized: "Polishing your summary…"), true, false)
        }
        return nil
    }

    @ViewBuilder
    private var statusPill: some View {
        if let pill = statusState {
            HStack(spacing: 8) {
                if pill.spinner {
                    Group {
                        if reduceMotion {
                            Image(systemName: "circle.dotted").font(.footnote)
                        } else {
                            ProgressView().controlSize(.small)
                        }
                    }
                    .foregroundStyle(PalmyTheme.fgMuted)
                    .accessibilityHidden(true)
                }
                Text(pill.label)
                    .font(PalmyFont.footnote)
                    .foregroundStyle(PalmyTheme.fgMuted)
                    .accessibilityIdentifier("meetingProcessingStatus")
                if pill.retry {
                    Button(String(localized: "Retry")) {
                        Task {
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
            .padding(.vertical, 8)
            .frame(minHeight: 44)
            .frame(maxWidth: tab == .summary && showsSummarySkeleton ? .infinity : nil,
                   alignment: .leading)
            .background(tab == .summary && showsSummarySkeleton
                        ? PalmyTheme.border.opacity(0.6) : PalmyTheme.surface, in: Capsule())
        }
    }

    /// Continue recording into this meeting — the session merges the new
    /// segments into this item on stop.
    private var resumeButton: some View {
        let subdued = tab == .summary && (showsSummarySkeleton || summaryQuotaPaused)
        return Button {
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
            .foregroundStyle(subdued ? PalmyTheme.fg : PalmyTheme.onAccent)
            .padding(.horizontal, 16)
            .frame(minHeight: 44)
            .background(subdued ? PalmyTheme.surface : PalmyTheme.accent, in: Capsule())
            .overlay {
                if subdued { Capsule().strokeBorder(PalmyTheme.border, lineWidth: 1) }
            }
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
    /// scroll to and highlight the right utterance. `Speaker N:` markers
    /// come back as `speaker` and are stripped from the displayed text.
    private var transcriptLines: [(offset: Int, seconds: Int?, text: String, speaker: Int?)] {
        (item?.rawText ?? "").split(separator: "\n").enumerated().map { i, l in
            let s = String(l)
            let parsed = MeetingRetrieval.parseLine(s)
            let marked = parsed.flatMap { MeetingTranscript.speakerLabel(in: $0.text) }
            return (i, parsed?.seconds, marked?.text ?? parsed?.text ?? s, marked?.ordinal)
        }
    }

    /// Speaker of the transcript row right before `offset` — used to tag
    /// only the first line of each speaker run.
    private func previousSpeaker(before offset: Int) -> Int? {
        transcriptLines.last { $0.offset < offset }?.speaker
    }

    private var filteredTranscript: [(offset: Int, seconds: Int?, text: String, speaker: Int?)] {
        let lines = transcriptLines
        let q = transcriptSearch.trimmingCharacters(in: .whitespaces).lowercased()
        if q.isEmpty { return lines }
        return lines.filter { $0.text.lowercased().contains(q) }
    }

    // MARK: Share

    /// Summary in the current style — structured when generated, else the
    /// item's default summary.
    private var summaryText: String {
        if style == "email", let emailOverride { return emailOverride.shareText }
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
        if summaryEmail?.body.isEmpty == false { showMail = true }
    }

    private var summaryEmail: EmailDraft? {
        if let emailOverride { return emailOverride }
        guard let item else { return nil }
        if let styled { return EmailDraft(summary: styled, fallbackSubject: item.title) }
        return EmailDraft(subject: item.title, body: item.summary ?? "")
    }

    private func fieldsValue(_ key: String) -> String? {
        guard let item else { return nil }
        return (try? env.repo.fields(itemId: item.id))?
            .first(where: { $0.key == key })?.value
    }

    private func remindMe(_ a: MeetingActionItem) {
        guard let item, !remindedActions.contains(a.title) else { return }
        var r = a.reminder(itemId: item.id, deviceId: env.deviceId,
                           now: env.now(),
                           timeZoneId: TimeZone.current.identifier,
                           hour: AppPrefs.reminderMinutes / 60)
        // A due time already past today would never fire — nudge it an
        // hour out so the reminder actually lands.
        if let fire = r.fireAt, fire <= env.now() {
            r.fireAt = env.now().addingTimeInterval(3600)
        }
        try? env.repo.saveReminder(r)
        remindedActions.insert(a.title)
        Task { await env.rescheduleNotifications() }
    }

    /// On-device title fallback: while the clock-stamp default still
    /// shows ("Meeting · 20:44"), Apple Intelligence drafts a real one.
    /// Recorded as `meeting.editedTitle` with origin .ai so the cloud
    /// extract's title or any manual rename still overrides it.
    private func maybeOnDeviceTitle() {
        guard let item, item.source == .meeting,
              item.title.range(of: " · \\d{1,2}:\\d{2}$",
                               options: .regularExpression) != nil,
              !observedFields.contains(where: {
                  $0.key == MeetingItem.editedTitleKey }) else { return }
        if #available(iOS 26.0, *), OnDeviceLLM.isAvailable {
            Task { @MainActor in
                guard let title = try? await OnDeviceLLM.title(for: item.rawText),
                      var fresh = try? env.repo.item(id: itemId),
                      fresh.title.range(of: " · \\d{1,2}:\\d{2}$",
                                        options: .regularExpression) != nil
                else { return }
                fresh.title = title
                fresh.updatedAt = env.now()
                guard (try? env.repo.update(fresh)) != nil else { return }
                var fields = (try? env.repo.fields(itemId: itemId)) ?? []
                fields.append(ExtractedField(
                    id: UUID(), createdAt: env.now(), updatedAt: env.now(),
                    deletedAt: nil, deviceId: env.deviceId, itemId: itemId,
                    key: MeetingItem.editedTitleKey, value: title,
                    valueType: .text, confidence: 1, origin: .ai))
                try? env.repo.setFields(itemId: itemId, fields)
                self.item = fresh
            }
        }
    }

    private func load() {
        item = try? env.repo.item(id: itemId)
        let fields = (try? env.repo.fields(itemId: itemId)) ?? []
        observedFields = fields
        notes = MeetingNotes(fields: fields)
        let savedStyle = fields.first(where: { $0.key == "summary.style" })?.value ?? "default"
        tone = AppPrefs.summaryTone
        length = AppPrefs.summaryLength
        styled = cachedSummary(savedStyle)
        style = styled == nil ? "default" : savedStyle
        summaryJob = try? env.db.queue.read { db in
            try AIJob.summaryJobs.filter(Column("itemId") == itemId).fetchOne(db)
        }
        let titles = Set(summaryActions.map(\.title))
        remindedActions = Set((try? env.db.queue.read { db in
            try Reminder.filter(Column("itemId") == itemId
                                && Column("deletedAt") == nil).fetchAll(db)
        })?.map(\.title).filter { titles.contains($0) } ?? [])
        maybeOnDeviceTitle()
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

private struct CustomSummaryEditor: View {
    @Environment(\.dismiss) private var dismiss
    @FocusState private var editing: Bool
    @State var format: String
    let onApply: (String) -> Void

    private var cleaned: String { format.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var count: Int { cleaned.utf16.count }
    private var valid: Bool { (1...500).contains(count) }

    private var examples: [String] {
        [String(localized: "Decisions and next steps"), String(localized: "Risks and owners"),
         String(localized: "Customer feedback and follow-ups")]
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("What should the summary cover?")
                        .font(PalmyFont.title)
                        .foregroundStyle(PalmyTheme.fg)
                        .accessibilityAddTraits(.isHeader)
                    Text("Name the sections and details to include. Palmy will use only what was said in the meeting.")
                        .font(PalmyFont.body)
                        .foregroundStyle(PalmyTheme.fgMuted)
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Format instructions")
                            .font(PalmyFont.footnote.weight(.semibold))
                            .foregroundStyle(PalmyTheme.fg)
                        TextField("Start with decisions, then list action items by owner.",
                                  text: $format, axis: .vertical)
                            .font(PalmyFont.body)
                            .foregroundStyle(PalmyTheme.fg)
                            .lineLimit(4...8)
                            .focused($editing)
                            .accessibilityIdentifier("meetingCustomFormatInput")
                        HStack {
                            if count > 500 {
                                Text("Keep your format to 500 characters.")
                                    .foregroundStyle(PalmyTheme.danger)
                            }
                            Spacer(minLength: 8)
                            Text("\(count) / 500")
                                .monospacedDigit()
                                .foregroundStyle(PalmyTheme.fgMuted)
                        }
                        .font(PalmyFont.footnote)
                    }
                    .padding(16)
                    .palmyCard()

                    VStack(alignment: .leading, spacing: 8) {
                        Text("Start with an example")
                            .font(PalmyFont.footnote.weight(.semibold))
                            .foregroundStyle(PalmyTheme.fgMuted)
                        FlowRow(spacing: 8) {
                            ForEach(examples, id: \.self) { example in
                                Button {
                                    guard !cleaned.components(separatedBy: .newlines).contains(example) else { return }
                                    if cleaned.isEmpty { format = example }
                                    else { format = cleaned + "\n" + example }
                                } label: {
                                    Text(example)
                                        .font(PalmyFont.footnote.weight(.medium))
                                        .foregroundStyle(PalmyTheme.fg)
                                        .padding(.horizontal, 12)
                                        .frame(minHeight: 44)
                                        .background(PalmyTheme.surface, in: Capsule())
                                        .overlay(Capsule().strokeBorder(PalmyTheme.border, lineWidth: 0.5))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    Text("Palmy remembers your last format for next time.")
                        .font(PalmyFont.footnote)
                        .foregroundStyle(PalmyTheme.fgMuted)
                }
                .padding(.horizontal, PalmyTheme.Spacing.lg)
                .padding(.vertical, 12)
            }
            .scrollDismissesKeyboard(.interactively)
            .safeAreaInset(edge: .bottom) {
                Button("Generate summary") {
                    guard valid else { return }
                    editing = false
                    dismiss()
                    onApply(cleaned)
                }
                .buttonStyle(MeetingPrimaryButtonStyle())
                .disabled(!valid)
                .opacity(valid ? 1 : 0.55)
                .accessibilityIdentifier("applyMeetingCustomFormat")
                .padding(.horizontal, PalmyTheme.Spacing.lg)
                .padding(.vertical, 8)
                .background(PalmyTheme.bg)
            }
            .background(PalmyTheme.bg)
            .navigationTitle("Custom format")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
        .presentationDragIndicator(.visible)
    }
}

private struct MeetingTitleEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State var title: String
    @State private var saveFailed = false
    @FocusState private var focused: Bool
    let onSave: (String) throws -> Void

    var body: some View {
        NavigationStack {
            Form {
                TextField("Meeting title", text: $title)
                    .font(PalmyFont.body)
                    .focused($focused)
                    .submitLabel(.done)
                    .onSubmit(save)
                    .accessibilityIdentifier("meetingTitleInput")
            }
            .scrollContentBackground(.hidden)
            .background(PalmyTheme.bg)
            .navigationTitle("Meeting title")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: save)
                        .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .accessibilityIdentifier("meetingTitleSave")
                }
            }
            .alert("Couldn't save the title", isPresented: $saveFailed) {
                Button("OK", role: .cancel) {}
            }
        }
        .presentationDetents([.medium, .large])
        .task { focused = true }
    }

    private func save() {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        do {
            try onSave(trimmed)
            dismiss()
        } catch {
            saveFailed = true
        }
    }
}
