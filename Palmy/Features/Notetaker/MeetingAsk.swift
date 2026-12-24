import PalmyCore
import SwiftUI
import UIKit

/// Shared "Ask about meetings" plumbing: the composer pill, the ask view
/// model (on-device window retrieval + /v1/meeting/ask) and the half-sheet
/// that shows the answer with citations back into the transcript.
@Observable
@MainActor
final class MeetingAskViewModel: Identifiable {
    let id = UUID()

    enum Scope {
        /// All meetings — the Notetaker ask bar.
        case allMeetings
        /// One meeting's transcript — the detail composer.
        case meeting(UUID)
        case liveRecording
    }

    enum Phase: Equatable {
        case idle, thinking, answered, failed, quotaExceeded, offline, waitingForTranscript
    }

    /// One Q&A in the (in-memory) conversation.
    struct Round: Identifiable {
        let id = UUID()
        let question: String
        let result: MeetingAskResult
        /// Window meetingIds sent as context — "Save to notes" falls back
        /// to the top one when the answer has no citations.
        let contextMeetingIds: [String]
    }

    private(set) var rounds: [Round] = []
    private(set) var phase: Phase = .idle
    /// Words of the latest answer revealed so far (progressive reveal).
    private(set) var revealedWords = 0
    /// meetingId (uuidString) → title / createdAt, for citation labels.
    private(set) var meetingTitles: [String: String] = [:]
    private(set) var meetingDates: [String: Date] = [:]
    /// The in-flight question — its bubble shows instantly on send.
    private(set) var pendingQuestion: String?
    /// Streamed answer text accumulating in the live bubble; non-empty from
    /// the first delta until `done` lands.
    private(set) var streamedAnswer = ""
    /// Last question sent — "Try again" resends it.
    private(set) var lastQuestion: String?

    private let env: AppEnvironment
    private let scope: Scope
    private struct LiveSnapshot: Sendable {
        let recordingId: UUID
        let title: String
        let segments: [MeetingSegment]

        nonisolated func candidates() -> CandidateSnapshot {
            .init(titles: [recordingId.uuidString: title], dates: [:],
                  windows: MeetingAskViewModel.liveWindows(segments, recordingId: recordingId), catalog: [])
        }
    }
    private let liveTranscript: (() -> LiveSnapshot?)?
    private var requestTask: Task<Void, Never>?
    private var revealTask: Task<Void, Never>?

    init(env: AppEnvironment, scope: Scope) {
        self.env = env
        self.scope = scope
        self.liveTranscript = nil
    }

    init(env: AppEnvironment, recorder: MeetingRecorder, title: String) {
        self.env = env
        scope = .liveRecording
        liveTranscript = { [weak recorder] in
            guard let recorder, recorder.phase == .recording || recorder.phase == .paused else { return nil }
            return .init(recordingId: recorder.recordingId, title: title, segments: recorder.askSegments)
        }
    }

    nonisolated static func liveWindows(_ segments: [MeetingSegment], recordingId: UUID)
        -> [(meetingId: UUID, start: Int, text: String)] {
        var windows: [(meetingId: UUID, start: Int, text: String)] = []
        var buffer: [String] = []
        var start = 0
        var size = 0
        func flush() {
            guard !buffer.isEmpty else { return }
            windows.append((recordingId, start, buffer.joined(separator: "\n")))
            buffer.removeAll(keepingCapacity: true)
            size = 0
        }
        for segment in segments.sorted(by: { $0.seconds < $1.seconds }) {
            let line = segment.text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            guard !line.isEmpty else { continue }
            let stamp = MeetingTranscript.stamp(segment.seconds) + " "
            let limit = 1_100 - stamp.utf16.count
            var text = ""
            var units = 0
            func appendLine() {
                guard units > 0 else { return }
                let length = stamp.utf16.count + units + 1
                if buffer.count == 4 || size + length > 1_100 { flush() }
                if buffer.isEmpty { start = segment.seconds }
                buffer.append(stamp + text)
                size += length
                units = 0
                text.removeAll(keepingCapacity: true)
            }
            if line.utf16.count < limit {
                text = line
                units = line.utf16.count
            } else {
                for character in line {
                    let length = String(character).utf16.count
                    if units + length >= limit { appendLine() }
                    text.append(character)
                    units += length
                }
            }
            appendLine()
        }
        flush()
        return windows
    }

    static func pickLiveWindows(_ windows: [(meetingId: UUID, start: Int, text: String)], question: String)
        -> [(meetingId: UUID, start: Int, text: String)] {
        guard windows.count > 10, let latest = windows.last else { return windows }
        let older = MeetingRetrieval.topWindows(Array(windows.dropLast().reversed()),
                                               query: question, maxWindows: 9)
        return older + [latest]
    }

    /// Everything one ask needs from local storage — built off the main
    /// actor (ItemRepository calls are queue-safe).
    struct CandidateSnapshot {
        var titles: [String: String]
        var dates: [String: Date]
        var windows: [(meetingId: UUID, start: Int, text: String)]
        var catalog: [MeetingCatalogEntry]
    }

    /// The in-scope meetings, newest first.
    nonisolated private func scopedItems() -> [Item] {
        switch scope {
        case .allMeetings:
            return (try? env.repo.meetingItems()) ?? []
        case .meeting(let id):
            return (try? env.repo.item(id: id)).map { [$0] } ?? []
        case .liveRecording:
            return []
        }
    }

    /// Transcript windows of the in-scope meetings, once per ask.
    nonisolated private func candidates() -> CandidateSnapshot {
        var titles: [String: String] = [:]
        var dates: [String: Date] = [:]
        var out: [(meetingId: UUID, start: Int, text: String)] = []
        let items = scopedItems()
        var fields: [UUID: [ExtractedField]] = [:]
        for item in items {
            titles[item.id.uuidString] = item.title
            dates[item.id.uuidString] = item.createdAt
            fields[item.id] = (try? env.repo.fields(itemId: item.id)) ?? []
            if case .meeting = scope,
               let notes = fields[item.id]?.first(where: {
                   $0.key == "notes.user" })?.value,
               !notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                out.append((item.id, 0, "My notes: " + notes))
            }
            guard !item.rawText.isEmpty else { continue }
            for w in MeetingRetrieval.windows(from: item.rawText) {
                out.append((item.id, w.start, w.text))
            }
        }
        // Metadata questions (dates, counts, longest) work even without
        // transcript windows.
        let catalog = MeetingCatalog.build(items: items, fieldsByItem: fields)
        return CandidateSnapshot(titles: titles, dates: dates,
                                 windows: out, catalog: catalog)
    }

    /// In-scope meetings ranked by the vector index so a big library only
    /// sends windows of the relevant meetings. nil → all meetings
    /// (embed failed, offline fallback is keyword-only).
    private func topMeetingIds(_ question: String) async -> Set<UUID>? {
        guard env.isOnline, let sem = env.semanticSearch,
              case .allMeetings = scope else { return nil }
        await sem.reloadIndex()
        guard let qv = try? await sem.embed([question]).first, !qv.isEmpty else { return nil }
        let hits = await sem.index.query(qv, threshold: VectorIndex.defaultThreshold)
        let ids = Set(hits.prefix(6).map(\.itemId))
        return ids.isEmpty ? nil : ids
    }

    func ask(_ raw: String) {
        let q = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, phase != .thinking else { return }
        let live = liveTranscript?()
        if case .liveRecording = scope {
            guard live != nil, q.utf16.count <= 500 else { return }
        }
        lastQuestion = q
        if !env.isOnline {
            pendingQuestion = q
            phase = .offline
            return
        }
        pendingQuestion = q
        if let live, live.segments.isEmpty {
            phase = .waitingForTranscript
            return
        }
        phase = .thinking
        requestTask = Task {
            defer { if !Task.isCancelled { requestTask = nil } }
            let snap = await Task.detached { live?.candidates() ?? self.candidates() }.value
            guard !Task.isCancelled else { return }
            if live != nil && snap.windows.isEmpty {
                phase = .waitingForTranscript
                return
            }
            meetingTitles = snap.titles
            meetingDates = snap.dates
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-PalmyFakeMeetingAsk") {
                // Fake streams like the real SSE endpoint: thinking first,
                // then deltas growing the same live bubble.
                let picked = live == nil ? MeetingRetrieval.topWindows(snap.windows, query: q)
                    : Self.pickLiveWindows(snap.windows, question: q)
                let source = live == nil ? picked.first : picked.last
                let cite = source.map {
                    MeetingAskResult.Citation(
                        meetingId: $0.meetingId.uuidString,
                        start: $0.start,
                        quote: live == nil ? ($0.text.components(separatedBy: "\n").first ?? $0.text)
                            : ($0.text.components(separatedBy: "\n").last
                                .flatMap { MeetingRetrieval.parseLine($0)?.text } ?? $0.text))
                }
                let result = MeetingAskResult(
                    answer: live == nil ? "The team agreed to ship the beta on Friday, with Linh owning the onboarding flow and Duy taking the crash fixes."
                        : source?.text.split(separator: "\n").last.flatMap { MeetingRetrieval.parseLine(String($0))?.text } ?? "",
                    citations: cite.map { [$0] } ?? [],
                    followups: live == nil ? ["Who owns the launch email?", "What slipped to next week?"] : [],
                    actionItems: [MeetingActionItem(title: "Send the beta invite list", owner: nil, dueDate: nil)],
                    email: env.sampleEmailDraft.map { .init(subject: $0.subject, body: $0.body) })
                try? await Task.sleep(nanoseconds: 900_000_000)
                for word in result.answer.components(separatedBy: " ") {
                    guard !Task.isCancelled else { return }
                    streamedAnswer += (streamedAnswer.isEmpty ? "" : " ") + word
                    try? await Task.sleep(nanoseconds: 40_000_000)
                }
                guard !Task.isCancelled else { return }
                finishStream(question: q, result: result,
                             contextMeetingIds: picked.map { $0.meetingId.uuidString })
                return
            }
            #endif
            // Local retrieval off the main actor.
            let tAll = Date()
            PerfLog.mark("ask candidates: \(snap.windows.count) windows, \(PerfLog.ms(tAll))")

            var pool = snap.windows
            // Embed only when narrowing is needed — when every candidate
            // fits the window budget already, send them all (chronological).
            let all = snap.windows
            let totalChars = all.reduce(0) { $0 + $1.text.count }
            var picked: [(meetingId: UUID, start: Int, text: String)]
            if live != nil {
                picked = Self.pickLiveWindows(all, question: q)
            } else if totalChars <= 12_000 || all.count <= 10 {
                picked = all
            } else {
                let tEmbed = Date()
                let ids = await topMeetingIds(q)
                PerfLog.mark("ask embed: \(PerfLog.ms(tEmbed))")
                if let ids {
                    let narrowed = all.filter { ids.contains($0.meetingId) }
                    if !narrowed.isEmpty { pool = narrowed }
                }
                picked = MeetingRetrieval.topWindows(pool, query: q)
            }
            let context = picked.map {
                MeetingAskWindow(meetingId: $0.meetingId.uuidString,
                                 start: $0.start, text: $0.text)
            }
            let history = rounds.suffix(4).map {
                MeetingAskTurn(q: $0.question, a: $0.result.answer)
            }
            let tReq = Date()
            var firstDelta = false
            do {
                var done: MeetingAskResult?
                var errorCode: String?
                for try await ev in env.extraction.askMeetingStream(
                    question: q, context: context, meetings: snap.catalog,
                    history: history, language: AppPrefs.interfaceLanguage, uiLocale: .current) {
                    guard !Task.isCancelled else { return }
                    switch ev {
                    case .delta(let t):
                        if !firstDelta {
                            firstDelta = true
                            PerfLog.mark("ask first delta: \(PerfLog.ms(tReq))")
                        }
                        streamedAnswer += t
                    case .done(let r):
                        done = r
                    case .error(let code):
                        errorCode = code
                    }
                }
                guard !Task.isCancelled else { return }
                if var done {
                    PerfLog.mark("ask done: \(PerfLog.ms(tReq))")
                    if live != nil {
                        done.citations = Self.liveCitations(done.citations, in: context)
                    }
                    finishStream(question: q, result: done,
                                 contextMeetingIds: picked.map { $0.meetingId.uuidString })
                    await env.refreshUsage()
                } else {
                    PerfLog.mark("ask stream ended (\(errorCode ?? "no done")): \(PerfLog.ms(tReq))")
                    streamedAnswer = ""
                    if live == nil,
                       await degradedAnswer(question: q, picked: picked, history: history) {
                        return
                    }
                    phase = .failed
                }
            } catch let e as ProviderError {
                guard !Task.isCancelled else { return }
                PerfLog.mark("ask error: \(e) \(PerfLog.ms(tReq))")
                streamedAnswer = ""
                if live == nil,
                   await degradedAnswer(question: q, picked: picked, history: history) {
                    return
                }
                switch e {
                case .quotaExceeded: phase = .quotaExceeded
                case .offline: phase = .offline
                default: phase = .failed
                }
            } catch {
                guard !Task.isCancelled else { return }
                streamedAnswer = ""
                if live == nil,
                   await degradedAnswer(question: q, picked: picked, history: history) {
                    return
                }
                phase = env.isOnline ? .failed : .offline
            }
        }
    }

    /// Offline / backend-failure fallback: answer from the retrieved
    /// windows with Apple's on-device model (iOS 26+, Apple Intelligence
    /// devices only). Cloud stays the default — this runs only after the
    /// streamed ask failed. Returns true when it produced an answer.
    private func degradedAnswer(
        question q: String,
        picked: [(meetingId: UUID, start: Int, text: String)],
        history: [MeetingAskTurn]
    ) async -> Bool {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *), OnDeviceLLM.isAvailable {
            let windows = picked.map { (start: $0.start, text: $0.text) }
            let hist = history.map { (q: $0.q, a: $0.a) }
            if let answer = try? await OnDeviceLLM.meetingAnswer(
                question: q, windows: windows, history: hist),
               !answer.isEmpty, !Task.isCancelled {
                var result = MeetingAskResult(answer: answer, degraded: true)
                result.citations = picked.prefix(3).map {
                    .init(meetingId: $0.meetingId.uuidString, start: $0.start,
                          quote: $0.text.components(separatedBy: "\n").first ?? $0.text)
                }
                finishStream(question: q, result: result,
                             contextMeetingIds: picked.map { $0.meetingId.uuidString })
                return true
            }
        }
        #endif
        return false
    }

    static func liveCitations(_ citations: [MeetingAskResult.Citation], in context: [MeetingAskWindow])
        -> [MeetingAskResult.Citation] {
        citations.filter { citation in
            guard let start = citation.start, let id = citation.meetingId,
                  !citation.quote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
            return context.contains { $0.meetingId == id && $0.start == start && $0.text.contains(citation.quote) }
        }
    }

    func closeLiveSession() {
        requestTask?.cancel()
        requestTask = nil
        rounds.removeAll()
        pendingQuestion = nil
        lastQuestion = nil
        streamedAnswer = ""
        phase = .idle
    }

    /// "Try again" on an error bubble resends the same question.
    func retry() {
        if let q = lastQuestion { ask(q) }
    }

    /// Citation chip label: "Title · [m:ss]" for windows, "Title · 6 Dec"
    /// for whole-meeting (metadata) citations.
    func citationLabel(_ c: MeetingAskResult.Citation) -> String {
        let t = title(for: c.meetingId)
        if let s = c.start { return "\(t) · \(MeetingTranscript.stamp(s))" }
        if let d = c.meetingId.flatMap({ meetingDates[$0] }) {
            return "\(t) · \(d.formatted(.dateTime.day().month(.abbreviated)))"
        }
        return t
    }

    private func appendRound(question: String, result: MeetingAskResult,
                             contextMeetingIds: [String], streamed: Bool = false) {
        rounds.append(Round(question: question, result: result,
                            contextMeetingIds: contextMeetingIds))
        pendingQuestion = nil
        phase = .answered
        if streamed {
            // Text already streamed in live — skip the word reveal.
            revealedWords = result.answer
                .components(separatedBy: .whitespacesAndNewlines)
                .filter { !$0.isEmpty }.count
        } else {
            startReveal()
        }
    }

    /// `done` of a streamed ask: the live bubble becomes the round.
    private func finishStream(question: String, result: MeetingAskResult,
                              contextMeetingIds: [String]) {
        streamedAnswer = ""
        appendRound(question: question, result: result,
                    contextMeetingIds: contextMeetingIds, streamed: true)
    }

    /// Word-by-word reveal over ~0.9s (instant with Reduce Motion).
    private func startReveal() {
        revealTask?.cancel()
        let words = rounds.last?.result.answer
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }.count ?? 0
        if UIAccessibility.isReduceMotionEnabled || words == 0 {
            revealedWords = words
            return
        }
        revealedWords = 0
        let step = max(1, words / 30)
        revealTask = Task {
            while !Task.isCancelled, revealedWords < words {
                try? await Task.sleep(nanoseconds: 30_000_000)
                revealedWords = min(words, revealedWords + step)
            }
            revealedWords = words
        }
    }

    func title(for meetingId: String?) -> String {
        guard let meetingId, let t = meetingTitles[meetingId], !t.isEmpty else {
            return String(localized: "Meeting")
        }
        return t
    }
}

/// The composer pill shared by the Notetaker ask bar and the meeting
/// detail composer: TextField + hold-to-talk mic / send arrow.
struct MeetingAskBar: View {
    let placeholder: String
    var enabled = true
    var prominentAction = true
    let onSend: (String) -> Void

    @State private var draft = ""
    @State private var listening = false
    /// Quick-tap latched the mic — keeps recording until tapped again.
    @State private var latched = false
    @State private var touchDown: Date?
    @State private var cancelledBySlide = false
    /// Waits out the last polish jobs before auto-sending a dictated question.
    @State private var settleTask: Task<Void, Never>?
    @State private var transcriber = SpeechTranscriber()
    @Environment(AppEnvironment.self) private var env

    var body: some View {
        HStack(spacing: 8) {
            TextField(LocalizedStringKey(placeholder), text: $draft)
                .font(PalmyFont.body)
                .foregroundStyle(PalmyTheme.fg)
                .submitLabel(.send)
                .onSubmit { send(draft) }
                .disabled(!enabled)
            if listening {
                Group {
                    if transcriber.finalText.isEmpty && transcriber.unfinalText.isEmpty {
                        Text(String(localized: "Listening…"))
                            .foregroundStyle(PalmyTheme.fgMuted)
                    } else {
                        Text(transcriber.finalText).foregroundStyle(PalmyTheme.fgMuted)
                            + Text(transcriber.unfinalText.isEmpty ? ""
                                   : " " + transcriber.unfinalText)
                            .foregroundStyle(PalmyTheme.fgMuted.opacity(0.6))
                    }
                }
                .font(PalmyFont.footnote)
                .lineLimit(1)
            }
            ComposerActionButton(
                hasText: !draft.isEmpty,
                label: latched ? String(localized: "Stop")
                    : (draft.isEmpty
                       ? String(localized: "Hold to talk") : String(localized: "Send")),
                isProminent: prominentAction, recording: latched) {
                if !draft.isEmpty { send(draft) }
            }
            .padding(.trailing, 6)
            .simultaneousGesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { v in
                        guard draft.isEmpty, enabled else { return }
                        if !listening {
                            touchDown = Date()
                            listening = true
                            cancelledBySlide = false
                            transcriber.locale = .current
                            transcriber.canStream = {
                                env.isOnline && !env.meetingConnectionConstrained
                            }
                            transcriber.streamProviders = ["soniox", "deepgram"]
                            transcriber.tokenFetcher = { p in
                                try? await env.extraction.sttCredential(providers: p)
                            }
                            transcriber.onCloudUsage = { words, seconds in
                                env.reportVoiceUsage(words: words, seconds: seconds)
                            }
                            transcriber.polishOperation = { text in
                                try await env.polishSpeech(text)
                            }
                            transcriber.start()
                        }
                        if v.translation.width < -80 { cancelledBySlide = true }
                    }
                    .onEnded { _ in
                        defer { touchDown = nil }
                        guard listening else { return }
                        // A quick tap (< ~0.3s) latches the mic on — a plain
                        // tap used to start+stop within milliseconds and look
                        // like the button did nothing. Tap again to finish.
                        let quickTap = touchDown
                            .map { Date().timeIntervalSince($0) < 0.3 } ?? true
                        if quickTap, !latched, !cancelledBySlide {
                            latched = true
                            return
                        }
                        latched = false
                        listening = false
                        let cancelled = cancelledBySlide
                        cancelledBySlide = false
                        transcriber.stop(allowPolishCompletion: true)
                        if !cancelled {
                            // Let in-flight polish (uh/um cleanup, spelling)
                            // land before the question auto-sends.
                            settleTask = Task { @MainActor in
                                await transcriber.finishPolishing(grace: .milliseconds(650))
                                guard !Task.isCancelled else { return }
                                let text = transcriber.transcript
                                if !text.isEmpty { send(text) }
                            }
                        }
                    }
            )
            .accessibilityLabel(latched ? String(localized: "Stop")
                : (draft.isEmpty
                   ? String(localized: "Hold to talk") : String(localized: "Send")))
        }
        .padding(.leading, 16)
        .frame(height: 56)
        .background(PalmyTheme.surface, in: Capsule())
        .overlay(Capsule().strokeBorder(PalmyTheme.border, lineWidth: 0.5))
        .opacity(enabled ? 1 : 0.6)
    }

    private func send(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        draft = ""
        settleTask?.cancel()
        settleTask = nil
        if listening {
            latched = false
            listening = false
            transcriber.stop()
        }
        onSend(t)
    }
}

/// Half-sheet answer view over the meeting list or a meeting detail:
/// progressive answer, citation chips into the transcript, follow-ups,
/// Copy / Share / Remind / Email / Save to notes.
struct MeetingAskSheet: View {
    @Bindable var vm: MeetingAskViewModel
    /// Push the cited meeting + scroll/highlight its transcript.
    let onCitation: (MeetingAskResult.Citation) -> Void
    /// "Save to notes" on the round (most-cited meeting resolved by caller).
    var onSave: (MeetingAskViewModel.Round) -> Void = { _ in }
    var onRemind: (MeetingActionItem) -> Void = { _ in }
    var onUpgrade: () -> Void = {}
    var liveRecorder: MeetingRecorder? = nil

    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicType
    @State private var liveDraft = ""
    @State private var presentedEmail: AskEmail?
    @State private var revisedEmails: [UUID: AskEmail] = [:]
    @FocusState private var liveComposerFocused: Bool

    private struct AskEmail: Identifiable {
        let id: UUID
        let draft: EmailDraft
        var tone: EmailTone = .neutral
    }

    @State private var detent: PresentationDetent = .medium
    /// One-shot icon→check feedback after Copy/Save ("small toast").
    @State private var feedback: Feedback?
    private enum Feedback { case copied, saved }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if let liveRecorder {
                    liveStatus(liveRecorder)
                    Divider()
                }
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 12) {
                            if let liveRecorder, vm.rounds.isEmpty, vm.pendingQuestion == nil {
                                liveIntroduction(liveRecorder)
                            }
                            ForEach(vm.rounds) { round in
                                UserBubble(text: round.question)
                                    .id("\(round.id)-q")
                                palmyBubble(round, isLatest: round.id == vm.rounds.last?.id)
                                    .id(round.id)
                            }
                            if let q = vm.pendingQuestion {
                                UserBubble(text: q)
                                    .transition(.opacity.combined(with: .move(edge: .bottom)))
                            }
                            switch vm.phase {
                            case .thinking where !vm.streamedAnswer.isEmpty:
                                // First delta landed — the live bubble
                                // replaces the thinking one in place.
                                PalmyBubble {
                                    Text(vm.streamedAnswer)
                                }
                                .id("thinking")
                            case .thinking:
                                ThinkingBubble(captions: [
                                    String(localized: "Reading the transcript…"),
                                    String(localized: "Finding the right moments…"),
                                    String(localized: "Writing the answer…"),
                                ]).id("thinking")
                            case .failed:
                                errorBubble("Couldn't reach Palmy — try again.")
                            case .quotaExceeded:
                                if liveRecorder != nil {
                                    errorBubble("You've reached your weekly AI limit.")
                                } else { quotaBubble }
                            case .offline:
                                errorBubble("You're offline — connect to ask.")
                            case .waitingForTranscript:
                                errorBubble("Waiting for the first transcribed words.")
                            case .idle, .answered:
                                EmptyView()
                            }
                            Color.clear.frame(height: 1).id("askBottom")
                        }
                        .padding(.horizontal, PalmyTheme.Spacing.lg)
                        .padding(.top, PalmyTheme.Spacing.md)
                        .padding(.bottom, 8)
                    }
                    .scrollDismissesKeyboard(.interactively)
                    .animation(PalmyTheme.spring, value: vm.rounds.count)
                    .animation(PalmyTheme.spring, value: vm.pendingQuestion != nil)
                    .onChange(of: vm.rounds.count) { _, _ in scrollBottom(proxy) }
                    .onChange(of: vm.revealedWords) { _, _ in scrollBottom(proxy) }
                    .onChange(of: vm.streamedAnswer) { _, _ in scrollBottom(proxy) }
                    .onChange(of: vm.phase) { _, _ in scrollBottom(proxy) }
                    .onChange(of: vm.pendingQuestion != nil) { _, _ in scrollBottom(proxy) }
                    .onAppear {
                        if liveRecorder != nil && !vm.rounds.isEmpty {
                            proxy.scrollTo("askBottom", anchor: .bottom)
                        }
                    }
                }
                followupChips
                if let liveRecorder {
                    liveComposer(liveRecorder)
                } else {
                    MeetingAskBar(placeholder: "Ask a follow-up…",
                                  enabled: env_online) { vm.ask($0) }
                        .padding(.horizontal, PalmyTheme.Spacing.lg)
                        .padding(.bottom, 12)
                }
            }
            .background(PalmyTheme.bg)
            .navigationTitle(liveRecorder == nil ? Text("Ask") : Text("Ask this meeting"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if liveRecorder != nil {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Done") { dismiss() }.accessibilityIdentifier("closeLiveMeetingAsk")
                    }
                }
            }
        }
        .presentationDetents([.medium, .large], selection: $detent)
        .presentationDragIndicator(.visible)
        .sheet(item: $presentedEmail) { email in
            EmailDraftSheet(draft: email.draft, tone: email.tone) { draft, tone in
                revisedEmails[email.id] = AskEmail(id: email.id, draft: draft, tone: tone)
            }
        }
        .onAppear {
            if liveRecorder != nil && dynamicType.isAccessibilitySize { detent = .large }
        }
        .onChange(of: liveComposerFocused) { _, focused in
            if focused { detent = .large }
        }
    }

    private func liveStatus(_ recorder: MeetingRecorder) -> some View {
        HStack(spacing: 8) {
            Circle()
                .fill(recorder.phase == .recording ? PalmyTheme.accent : PalmyTheme.fgMuted)
                .frame(width: 7, height: 7)
                .accessibilityHidden(true)
            if recorder.phase == .paused {
                Text("Recording paused")
            } else if recorder.muted {
                Text("Microphone muted")
            } else {
                Text("Still recording")
            }
            Spacer()
            if recorder.phase == .recording, let start = recorder.startedAt {
                Text(timerInterval: start.addingTimeInterval(-recorder.accumulatedSeconds)...Date.distantFuture,
                     countsDown: false)
                    .multilineTextAlignment(.trailing)
                    .frame(width: 72, alignment: .trailing)
            } else {
                Text(Duration.seconds(Int(recorder.accumulatedSeconds)), format: .time(pattern: .minuteSecond))
            }
        }
        .font(PalmyFont.footnote.weight(.semibold).monospacedDigit())
        .foregroundStyle(PalmyTheme.fgMuted)
        .padding(.horizontal, PalmyTheme.Spacing.lg)
        .padding(.vertical, 12)
        .background(PalmyTheme.surface)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("liveMeetingAskStatus")
    }

    private func liveIntroduction(_ recorder: MeetingRecorder) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Ask about what’s been said")
                .font(PalmyFont.headline)
                .foregroundStyle(PalmyTheme.fg)
            Text("Answers use only the transcript from this recording so far. This chat isn’t saved with the meeting.")
                .font(PalmyFont.body)
                .foregroundStyle(PalmyTheme.fgMuted)
            if let notice = liveAvailability(recorder) {
                Text(notice)
                    .font(PalmyFont.footnote.weight(.semibold))
                    .foregroundStyle(PalmyTheme.fgMuted)
                    .accessibilityIdentifier("liveAskUnavailable")
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    livePrompt(String(localized: "What have we decided so far?"))
                    livePrompt(String(localized: "What are the next steps?"))
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .palmyCard()
    }

    private func livePrompt(_ question: String) -> some View {
        Button {
            liveComposerFocused = false
            vm.ask(question)
        } label: {
            Text(question).font(PalmyFont.body.weight(.medium))
                .foregroundStyle(PalmyTheme.fg)
                .padding(.horizontal, 12)
                .frame(minHeight: 44)
                .background(PalmyTheme.bg, in: RoundedRectangle(cornerRadius: PalmyTheme.Radius.control))
        }
        .buttonStyle(.plain)
    }

    private func liveAvailability(_ recorder: MeetingRecorder) -> LocalizedStringKey? {
        if recorder.offlineHint && !recorder.hasAskTranscript {
            return "Palmy will transcribe this recording after you stop and reconnect."
        }
        if !env.isOnline { return "You're offline — connect to ask." }
        if !recorder.hasAskTranscript { return "Waiting for the first transcribed words." }
        return nil
    }

    private func liveComposer(_ recorder: MeetingRecorder) -> some View {
        let draft = liveDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let enabled = liveAvailability(recorder) == nil && vm.phase != .thinking
        let sendEnabled = enabled && !draft.isEmpty && draft.utf16.count <= 500
        func send() {
            guard sendEnabled else { return }
            liveComposerFocused = false
            liveDraft = ""
            vm.ask(draft)
        }
        return VStack(alignment: .leading, spacing: 6) {
            if !vm.rounds.isEmpty, let notice = liveAvailability(recorder), vm.phase != .offline {
                Text(notice).font(PalmyFont.footnote).foregroundStyle(PalmyTheme.fgMuted)
            } else if recorder.offlineHint && recorder.hasAskTranscript {
                Text("New audio will be transcribed after you stop.")
                    .font(PalmyFont.footnote).foregroundStyle(PalmyTheme.fgMuted)
            }
            if draft.utf16.count > 500 {
                Text("Keep your question to 500 characters.")
                    .font(PalmyFont.footnote).foregroundStyle(PalmyTheme.danger)
            }
            HStack(spacing: 8) {
                TextField("Type a question…", text: $liveDraft,
                          prompt: Text("Type a question…").foregroundStyle(PalmyTheme.fgMuted))
                    .font(PalmyFont.body)
                    .foregroundStyle(PalmyTheme.fg)
                    .focused($liveComposerFocused)
                    .submitLabel(.send)
                    .onSubmit(send)
                    .accessibilityIdentifier("liveMeetingQuestion")
                ComposerActionButton(hasText: true, label: String(localized: "Send"),
                                     isProminent: sendEnabled, action: send)
                    .disabled(!sendEnabled)
                    .accessibilityIdentifier("sendLiveMeetingQuestion")
            }
            .padding(.leading, 16)
            .padding(.trailing, 6)
            .frame(minHeight: 56)
            .background(PalmyTheme.surface, in: Capsule())
            .overlay(Capsule().strokeBorder(PalmyTheme.border, lineWidth: 0.5))
        }
        .padding(.horizontal, PalmyTheme.Spacing.lg)
        .padding(.vertical, 8)
    }

    private func scrollBottom(_ proxy: ScrollViewProxy) {
        withAnimation(.easeOut(duration: 0.2)) {
            proxy.scrollTo("askBottom", anchor: .bottom)
        }
    }

    /// Follow-ups disabled while offline mirrors the main composer.
    private var env_online: Bool { vm.phase != .offline }

    // MARK: rounds

    /// Palmy's turn: answer (progressive on the latest round), citation
    /// chips, then the compact icon action row.
    @ViewBuilder
    private func palmyBubble(_ round: MeetingAskViewModel.Round, isLatest: Bool) -> some View {
        PalmyBubble {
            Text(isLatest ? revealed(round.result.answer) : round.result.answer)
                .font(PalmyFont.body)
                .foregroundStyle(PalmyTheme.fg)
            if round.result.degraded {
                Text("Answered on-device — reconnect for a fuller answer")
                    .font(PalmyFont.caption)
                    .foregroundStyle(PalmyTheme.fgMuted)
            }
            if liveRecorder != nil {
                liveSources(round.result.citations)
                iconButton(feedback == .copied ? .checkCircle : .docs, label: "Copy") {
                    UIPasteboard.general.string = round.result.answer
                    flash(.copied)
                }
            } else {
                if !round.result.citations.isEmpty {
                    FlowRow(spacing: 6) {
                        ForEach(Array(round.result.citations.enumerated()), id: \.offset) { _, c in
                            Button {
                                detent = .medium
                                onCitation(c)
                            } label: {
                                Text(vm.citationLabel(c))
                                    .font(PalmyFont.caption.weight(.medium))
                                    .foregroundStyle(PalmyTheme.fg)
                                    .padding(.horizontal, 10).padding(.vertical, 6)
                                    .background(PalmyTheme.surface, in: Capsule())
                                    .overlay(Capsule().strokeBorder(PalmyTheme.border, lineWidth: 0.5))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(c.start != nil
                                ? "Open citation at \(MeetingTranscript.stamp(c.start!))"
                                : "Open \(vm.title(for: c.meetingId))")
                        }
                    }
                }
                actionRow(round)
            }
        }
        .transition(.opacity.combined(with: .move(edge: .bottom)))
    }

    @ViewBuilder
    private func liveSources(_ citations: [MeetingAskResult.Citation]) -> some View {
        if !citations.isEmpty {
            DisclosureGroup("Transcript excerpts") {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(citations.enumerated()), id: \.offset) { _, cite in
                        if let start = cite.start, !cite.quote.isEmpty {
                            Text("\(MeetingTranscript.stamp(start))  \(cite.quote)")
                                .font(PalmyFont.footnote)
                                .foregroundStyle(PalmyTheme.fgMuted)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 8)
            }
            .font(PalmyFont.footnote.weight(.semibold))
            .tint(PalmyTheme.fg)
            .accessibilityIdentifier("liveAskSources")
        }
    }

    /// Follow-up chips — only under the latest answer, horizontally
    /// scrollable just above the composer.
    @ViewBuilder private var followupChips: some View {
        if vm.phase == .answered,
           let last = vm.rounds.last, !last.result.followups.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(last.result.followups.prefix(3), id: \.self) { f in
                        Button { vm.ask(f) } label: {
                            Text(f)
                                .font(PalmyFont.caption.weight(.medium))
                                .foregroundStyle(PalmyTheme.fg)
                                .lineLimit(1)
                                .padding(.horizontal, 12).padding(.vertical, 8)
                                .background(PalmyTheme.surface, in: Capsule())
                                .overlay(Capsule().strokeBorder(PalmyTheme.border, lineWidth: 0.5))
                        }
                        .buttonStyle(.plain)
                        .frame(minHeight: liveRecorder == nil ? 36 : 44)
                        .disabled(liveRecorder.map { liveAvailability($0) != nil } ?? false)
                    }
                }
                .padding(.horizontal, PalmyTheme.Spacing.lg)
                .padding(.vertical, 4)
            }
        }
    }

    /// Copy / Share / Remind / Email / Save — compact icon row, 44pt
    /// targets, icon swaps to a check for a beat after Copy/Save.
    private func actionRow(_ round: MeetingAskViewModel.Round) -> some View {
        HStack(spacing: 4) {
            iconButton(feedback == .copied ? .checkCircle : .docs,
                       label: "Copy") {
                UIPasteboard.general.string = round.result.answer
                flash(.copied)
            }
            ShareLink(item: shareText(round)) {
                PalmyIcon(.share, size: 18, tint: PalmyTheme.fgMuted)
                    .frame(width: 36, height: 36)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Share")
            if let a = round.result.actionItems?.first {
                iconButton(.bell, label: "Remind me") { onRemind(a) }
            }
            if let email = round.result.email {
                iconButton(.send, label: "Send as email") {
                    presentedEmail = revisedEmails[round.id] ?? AskEmail(
                        id: round.id, draft: EmailDraft(subject: email.subject, body: email.body))
                }
            }
            iconButton(feedback == .saved ? .checkCircle : .documentAdd,
                       label: "Save to notes") {
                onSave(round)
                flash(.saved)
            }
        }
    }

    private func iconButton(_ icon: PalmyIconName, label: LocalizedStringKey,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            PalmyIcon(icon, size: 18, tint: PalmyTheme.fgMuted)
                .frame(width: liveRecorder == nil ? 36 : 44, height: liveRecorder == nil ? 36 : 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private func flash(_ f: Feedback) {
        feedback = f
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            if feedback == f { feedback = nil }
        }
    }

    private func shareText(_ round: MeetingAskViewModel.Round) -> String {
        var s = round.question + "\n\n" + round.result.answer
        if !round.result.citations.isEmpty {
            s += "\n\n" + round.result.citations.map {
                "- \(vm.citationLabel($0)): \($0.quote)"
            }.joined(separator: "\n")
        }
        return s
    }

    private func revealed(_ answer: String) -> String {
        let words = answer.components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
        if vm.revealedWords >= words.count { return answer }
        return words.prefix(vm.revealedWords).joined(separator: " ") + "…"
    }

    /// Errors and offline read like any Palmy message, with a retry.
    private func errorBubble(_ text: LocalizedStringKey) -> some View {
        PalmyBubble {
            Text(text)
                .font(PalmyFont.body)
                .foregroundStyle(PalmyTheme.fg)
            Button("Try again") { vm.retry() }
                .font(PalmyFont.caption.weight(.semibold))
                .foregroundStyle(PalmyTheme.fg)
                .frame(minHeight: liveRecorder == nil ? 36 : 44)
                .disabled(liveRecorder.map { liveAvailability($0) != nil } ?? false)
                .padding(.horizontal, 14)
                .overlay(Capsule().strokeBorder(PalmyTheme.border, lineWidth: 0.5))
                .buttonStyle(.plain)
        }
    }

    private var quotaBubble: some View {
        PalmyBubble {
            Text("Summaries resume Monday, or go unlimited with Pro.")
                .font(PalmyFont.body)
                .foregroundStyle(PalmyTheme.fg)
            HStack(spacing: 12) {
                Button("Upgrade to Pro", action: onUpgrade)
                    .font(PalmyFont.caption.weight(.semibold))
                    .foregroundStyle(PalmyTheme.accent)
                    .frame(minHeight: 36)
                    .buttonStyle(.plain)
                Button("Try again") { vm.retry() }
                    .font(PalmyFont.caption.weight(.semibold))
                    .foregroundStyle(PalmyTheme.fg)
                    .frame(minHeight: 36)
                    .buttonStyle(.plain)
            }
        }
    }
}
