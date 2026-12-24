import GRDB
import PalmyCore
import SwiftUI

/// Meeting history, cross-meeting ask, and the entry point to recording.
struct NotetakerView: View {
    let overdue: Int
    let showsMeetingAction: Bool
    let onMenu: () -> Void
    let onBell: () -> Void
    @Environment(AppEnvironment.self) private var env
    @Environment(MeetingSession.self) private var session
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @State private var meetings: [Item] = []
    @State private var fieldsByItem: [UUID: [ExtractedField]] = [:]
    @State private var quotaPausedItems: Set<UUID> = []
    @State private var setup = false
    @State private var detailItemId: UUID?
    /// Citation → detail: deep-scroll to this transcript offset on open.
    @State private var detailFocusSeconds: Int?
    @State private var askVM: MeetingAskViewModel?
    /// Non-nil presents the answer sheet (.sheet(item:) — never a blank).
    @State private var presentedAskVM: MeetingAskViewModel?

    var body: some View {
        VStack(spacing: 0) {
            MainTabHeader(overdue: overdue, onMenu: onMenu, onBell: onBell) {
                Text("Notetaker")
                    .font(PalmyFont.largeTitle)
                    .foregroundStyle(PalmyTheme.fg)
            }
            if !meetings.isEmpty {
                MeetingAskBar(placeholder: "Ask about your meetings…", prominentAction: false) { q in
                    openAsk(q)
                }
                .padding(.horizontal, PalmyTheme.Spacing.lg)
                .padding(.top, PalmyTheme.Spacing.sm)
                .accessibilityIdentifier("meetingAskBar")
            }
            if meetings.isEmpty && !session.active {
                emptyState
            } else {
                List {
                    if session.active { recordingNowRow }
                    ForEach(days, id: \.0) { day, items in
                        Section {
                            ForEach(items) { item in
                                meetingRow(item)
                                    .contentShape(Rectangle())
                                    .onTapGesture { detailItemId = item.id }
                            }
                        } header: {
                            Text(day).font(PalmyFont.caption)
                                .foregroundStyle(PalmyTheme.fgMuted)
                                .textCase(nil)
                        }
                    }
                }
                .listStyle(.insetGrouped)
                .scrollContentBackground(.hidden)
            }
            if showsMeetingAction && session.recorder == nil {
                Button { setup = true } label: {
                    HStack(spacing: PalmyTheme.Spacing.sm) {
                        PalmyIcon(.soundwave, size: 22, tint: PalmyTheme.onAccent)
                        Text("New meeting")
                    }
                }
                .buttonStyle(MeetingPrimaryButtonStyle())
                .padding(.horizontal, PalmyTheme.Spacing.lg)
                .padding(.vertical, PalmyTheme.Spacing.sm)
                .accessibilityIdentifier("newMeeting")
            }
        }
        .background(PalmyTheme.bg)
        .alert("Couldn't import this audio", isPresented: Bindable(session).importFailed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("The file couldn't be read or contains no audio.")
        }
        .onAppear {
            reload()
        }
        .task {
            let observation = ValueObservation.tracking { db in
                let jobs = try AIJob.summaryJobs.fetchAll(db)
                let latest = Dictionary(jobs.map { ($0.itemId, $0) }, uniquingKeysWith: { first, _ in first })
                return Set(latest.values.filter(\.isAIQuotaPaused).map(\.itemId))
            }
            do {
                for try await paused in observation.values(in: env.db.queue) { quotaPausedItems = paused }
            } catch {}
        }
        // Refresh when the session saved a meeting (stop from the screen,
        // the pill, or auto-stop).
        .onChange(of: session.active) { _, active in
            if !active { reload() }
        }
        .onChange(of: session.presented) { _, presented in
            if !presented { reload() }
        }
        .onChange(of: session.savedCount) { _, _ in
            reload()
            // Stop lands on the meeting's detail while the summary bakes.
            if let id = session.lastSavedId { detailItemId = id }
        }
        .onAppear {
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-PalmyOpenMeeting") {
                detailItemId = meetings.first?.id
            }
            if ProcessInfo.processInfo.arguments.contains("-PalmyAutoMeeting"),
               !session.presented, !session.active {
                session.begin(title: defaultTitle, language: AppPrefs.meetingSpeechLanguage)
            }
            if let i = ProcessInfo.processInfo.arguments.firstIndex(of: "-PalmyImportAudio"),
               ProcessInfo.processInfo.arguments.indices.contains(i + 1) {
                session.importAudio(URL(fileURLWithPath: ProcessInfo.processInfo.arguments[i + 1]),
                                    language: AppPrefs.meetingSpeechLanguage)
            }
            #endif
        }
        .sheet(isPresented: $setup) {
            MeetingSetupSheet(defaultTitle: defaultTitle,
                              onStart: { title, language in
                                  guard session.recorder == nil else { return }
                                  session.begin(title: title, language: language)
                              },
                              onImport: { url, language in
                                  session.importAudio(url, language: language)
                              })
            .presentationDetents(dynamicTypeSize.isAccessibilitySize ? [.large] : [.height(360), .large])
            .presentationDragIndicator(.visible)
        }
        // Closing the sheet ends the conversation — nothing kept in memory.
        .sheet(item: $presentedAskVM, onDismiss: { askVM = nil }) { vm in
            MeetingAskSheet(vm: vm,
                            onCitation: openCitation,
                            onSave: saveAnswer,
                            onRemind: remindAbout,
                            onUpgrade: {
                                NotificationCenter.default.post(
                                    name: .palmyOpenPaywall, object: nil)
                            })
        }
        .navigationDestination(item: $detailItemId) { id in
            MeetingDetailView(itemId: id,
                              focusSeconds: detailItemId == id ? detailFocusSeconds : nil) {
                detailItemId = nil; detailFocusSeconds = nil; reload()
            }
        }
    }

    private var emptyState: some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(spacing: PalmyTheme.Spacing.md) {
                    PalmyMascot(state: .listening, size: 120)
                    Text("Record a meeting — Palmy keeps the transcript, summary and to-dos.")
                        .font(PalmyFont.body)
                        .foregroundStyle(PalmyTheme.fgMuted)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 300)
                }
                .padding(PalmyTheme.Spacing.lg)
                .frame(maxWidth: .infinity, minHeight: proxy.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    // MARK: cross-meeting ask

    private func openAsk(_ question: String) {
        if askVM == nil {
            askVM = MeetingAskViewModel(env: env, scope: .allMeetings)
        }
        presentedAskVM = askVM
        askVM?.ask(question)
    }

    /// Citation tap: close the sheet, push the meeting, land on the line.
    private func openCitation(_ c: MeetingAskResult.Citation) {
        guard let raw = c.meetingId, let id = UUID(uuidString: raw) else { return }
        presentedAskVM = nil
        detailFocusSeconds = c.start
        detailItemId = id
    }

    /// "Save to notes" → the most-cited meeting (top context window when
    /// the answer carried no citations).
    private func saveAnswer(_ round: MeetingAskViewModel.Round) {
        var counts: [String: Int] = [:]
        for c in round.result.citations {
            if let id = c.meetingId { counts[id, default: 0] += 1 }
        }
        let target = counts.max(by: { $0.value < $1.value })?.key
            ?? round.contextMeetingIds.first
        guard let raw = target, let id = UUID(uuidString: raw),
              let item = try? env.repo.item(id: id) else { return }
        appendSavedAnswer(round, to: item)
        reload()
    }

    private func appendSavedAnswer(_ round: MeetingAskViewModel.Round, to item: Item) {
        let now = env.now()
        var fields = ((try? env.repo.fields(itemId: item.id)) ?? [])
        var saved = MeetingItem.savedAnswers(from: fields)
        saved.append(MeetingSavedAnswer(q: round.question, a: round.result.answer,
                                        citations: round.result.citations,
                                        savedAt: now.timeIntervalSince1970))
        fields = fields.filter { $0.key != "ask.saved" }
        fields.append(ExtractedField(
            id: UUID(), createdAt: now, updatedAt: now, deletedAt: nil,
            deviceId: env.deviceId, itemId: item.id, key: "ask.saved",
            value: MeetingItem.savedAnswersJSON(saved),
            valueType: .text, confidence: 1, origin: .user))
        try? env.repo.setFields(itemId: item.id, fields)
    }

    /// Remind me on an ask action item — anchored to the meeting the
    /// answer leaned on most (same rule as "Save to notes").
    private func remindAbout(_ a: MeetingActionItem) {
        let target = askVM?.rounds.last?.result.citations
            .compactMap(\.meetingId)
            .first.flatMap(UUID.init(uuidString:))
            ?? meetings.first?.id
        guard let id = target else { return }
        let r = a.reminder(itemId: id, deviceId: env.deviceId,
                           now: env.now(),
                           timeZoneId: TimeZone.current.identifier,
                           hour: AppPrefs.reminderMinutes / 60)
        try? env.repo.saveReminder(r)
        Task { await env.rescheduleNotifications() }
    }

    /// In-progress meeting pinned at the top — reopens the recording screen.
    private var recordingNowRow: some View {
        Button { session.presented = true } label: {
            HStack(spacing: PalmyTheme.Spacing.md) {
                Circle()
                    .fill(session.recorder?.phase == .paused ? PalmyTheme.fgMuted : PalmyTheme.danger)
                    .frame(width: 8, height: 8)
                    .accessibilityHidden(true)
                Text("Recording now…")
                    .font(PalmyFont.body.weight(.semibold))
                    .foregroundStyle(PalmyTheme.fg)
                Spacer()
                if let rec = session.recorder {
                    if rec.phase == .paused {
                        Text(String(format: "%d:%02d", Int(rec.elapsed) / 60, Int(rec.elapsed) % 60))
                            .font(PalmyFont.footnote)
                            .foregroundStyle(PalmyTheme.fgMuted)
                            .tabular()
                    } else if let started = rec.startedAt {
                        Text(timerInterval: started...Date.distantFuture, countsDown: false)
                            .font(PalmyFont.footnote)
                            .foregroundStyle(PalmyTheme.fgMuted)
                    }
                }
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("recordingNow")
    }

    private var days: [(String, [Item])] {
        let cal = Calendar.current
        var order: [String] = []
        var map: [String: [Item]] = [:]
        for m in meetings {
            let key = cal.isDateInToday(m.createdAt) ? String(localized: "Today")
                : cal.isDateInYesterday(m.createdAt) ? String(localized: "Yesterday")
                : m.createdAt.formatted(.dateTime.weekday(.wide).day().month(.abbreviated))
            if map[key] == nil { order.append(key) }
            map[key, default: []].append(m)
        }
        return order.map { ($0, map[$0]!) }
    }

    private var defaultTitle: String {
        String(localized: "Meeting · ") + Date().formatted(.dateTime.hour().minute())
    }

    private func meetingRow(_ item: Item) -> some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 10).fill(PalmyTheme.accentSoft)
                PalmyIcon(.soundwave, size: 20, tint: PalmyTheme.accent)
            }
            .frame(width: 40, height: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title.isEmpty ? defaultTitle : item.title)
                    .font(PalmyFont.body.weight(.semibold))
                    .foregroundStyle(PalmyTheme.fg)
                    .lineLimit(1)
                Text(firstSummaryLine(item))
                    .font(PalmyFont.footnote)
                    .foregroundStyle(PalmyTheme.fgMuted)
                    .lineLimit(1)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text(item.createdAt.formatted(.dateTime.hour().minute()))
                    .font(PalmyFont.footnote)
                    .foregroundStyle(PalmyTheme.fgMuted)
                if let d = duration(item) {
                    Text(d).font(PalmyFont.caption).foregroundStyle(PalmyTheme.fgMuted).tabular()
                }
            }
        }
    }

    /// Honest state under an empty summary: failed, quota-paused, or
    /// still being read — never "reading" forever.
    private func firstSummaryLine(_ item: Item) -> String {
        let s = item.summary.split(separator: "\n").first.map(String.init) ?? ""
        if !s.isEmpty { return s }
        if MeetingItem.hasTranscriptionPending(fieldsByItem[item.id] ?? []) {
            return env.canRunDeferredTranscription
                ? String(localized: "Transcribing…")
                : String(localized: "Transcribing when you're back online…")
        }
        if quotaPausedItems.contains(item.id) {
            return String(localized: "Summary paused")
        }
        if item.status == .failed {
            return String(localized: "Couldn't summarize")
        }
        return String(localized: "Palmy is reading this…")
    }

    private func duration(_ item: Item) -> String? {
        guard let raw = fieldsByItem[item.id]?.first(where: { $0.key == "durationSeconds" })?.value,
              let s = Int(raw) else { return nil }
        return String(format: "%d:%02d", s / 60, s % 60)
    }

    private func reload() {
        meetings = (try? env.repo.meetingItems()) ?? []
        fieldsByItem = [:]
        for m in meetings {
            fieldsByItem[m.id] = (try? env.repo.fields(itemId: m.id)) ?? []
        }
    }
}
