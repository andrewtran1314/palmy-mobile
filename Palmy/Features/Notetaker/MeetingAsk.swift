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
    }

    enum Phase: Equatable {
        case idle, thinking, answered, failed, quotaExceeded, offline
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
    /// meetingId (uuidString) → title, for citation labels.
    private(set) var meetingTitles: [String: String] = [:]

    private let env: AppEnvironment
    private let scope: Scope
    private var revealTask: Task<Void, Never>?

    init(env: AppEnvironment, scope: Scope) {
        self.env = env
        self.scope = scope
    }

    /// Transcript windows of the in-scope meetings, once per ask.
    private func candidates() -> [(meetingId: UUID, start: Int, text: String)] {
        let items: [Item]
        switch scope {
        case .allMeetings:
            items = (try? env.repo.meetingItems()) ?? []
        case .meeting(let id):
            items = (try? env.repo.item(id: id)).map { [$0] } ?? []
        }
        var titles: [String: String] = [:]
        var out: [(meetingId: UUID, start: Int, text: String)] = []
        for item in items where !item.rawText.isEmpty {
            titles[item.id.uuidString] = item.title
            for w in MeetingRetrieval.windows(from: item.rawText) {
                out.append((item.id, w.start, w.text))
            }
        }
        meetingTitles = titles
        return out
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
        if !env.isOnline {
            phase = .offline
            return
        }
        phase = .thinking
        Task {
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-PalmyFakeMeetingAsk") {
                let all = candidates()
                let picked = MeetingRetrieval.topWindows(all, query: q)
                let cite = picked.first.map {
                    MeetingAskResult.Citation(
                        meetingId: $0.meetingId.uuidString,
                        start: $0.start,
                        quote: $0.text.components(separatedBy: "\n").first ?? $0.text)
                }
                let result = MeetingAskResult(
                    answer: "The team agreed to ship the beta on Friday, with Linh owning the onboarding flow and Duy taking the crash fixes.",
                    citations: cite.map { [$0] } ?? [],
                    followups: ["Who owns the launch email?", "What slipped to next week?"],
                    actionItems: [MeetingActionItem(title: "Send the beta invite list", owner: nil, dueDate: nil)])
                appendRound(question: q, result: result,
                            contextMeetingIds: picked.map { $0.meetingId.uuidString })
                return
            }
            #endif
            let all = candidates()
            var pool = all
            if let ids = await topMeetingIds(q) {
                let narrowed = all.filter { ids.contains($0.meetingId) }
                if !narrowed.isEmpty { pool = narrowed }
            }
            let picked = MeetingRetrieval.topWindows(pool, query: q)
            let context = picked.map {
                MeetingAskWindow(meetingId: $0.meetingId.uuidString,
                                 start: $0.start, text: $0.text)
            }
            let history = rounds.suffix(4).map {
                MeetingAskTurn(q: $0.question, a: $0.result.answer)
            }
            do {
                let result = try await env.extraction.askMeeting(
                    question: q, context: context, history: history,
                    language: nil, uiLocale: .current)
                appendRound(question: q, result: result,
                            contextMeetingIds: picked.map { $0.meetingId.uuidString })
                await env.refreshUsage()
            } catch let e as ProviderError {
                switch e {
                case .quotaExceeded: phase = .quotaExceeded
                case .offline: phase = .offline
                default: phase = .failed
                }
            } catch {
                phase = env.isOnline ? .failed : .offline
            }
        }
    }

    private func appendRound(question: String, result: MeetingAskResult,
                             contextMeetingIds: [String]) {
        rounds.append(Round(question: question, result: result,
                            contextMeetingIds: contextMeetingIds))
        phase = .answered
        startReveal()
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

/// Sheet payload for the ask "Send as email" action (Email isn't
/// Identifiable; the composer only needs subject + body).
struct AskMailDraft: Identifiable {
    let id = UUID()
    let subject: String
    let body: String
}

/// The composer pill shared by the Notetaker ask bar and the meeting
/// detail composer: TextField + hold-to-talk mic / send arrow.
struct MeetingAskBar: View {
    let placeholder: String
    var enabled = true
    let onSend: (String) -> Void

    @State private var draft = ""
    @State private var listening = false
    @State private var cancelledBySlide = false
    @State private var transcriber = SpeechTranscriber()

    var body: some View {
        HStack(spacing: 8) {
            TextField(LocalizedStringKey(placeholder), text: $draft)
                .font(PalmyFont.body)
                .foregroundStyle(PalmyTheme.fg)
                .submitLabel(.send)
                .onSubmit { send(draft) }
                .disabled(!enabled)
            if listening {
                Text(transcriber.transcript.isEmpty
                     ? String(localized: "Listening…") : transcriber.transcript)
                    .font(PalmyFont.footnote)
                    .foregroundStyle(PalmyTheme.fgMuted)
                    .lineLimit(1)
            }
            ComposerActionButton(
                hasText: !draft.isEmpty,
                label: draft.isEmpty
                    ? String(localized: "Hold to talk") : String(localized: "Send")) {
                if !draft.isEmpty { send(draft) }
            }
            .padding(.trailing, 6)
            .simultaneousGesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { v in
                        guard draft.isEmpty, enabled else { return }
                        if !listening {
                            listening = true
                            cancelledBySlide = false
                            transcriber.start()
                        }
                        if v.translation.width < -80 { cancelledBySlide = true }
                    }
                    .onEnded { _ in
                        guard listening else { return }
                        listening = false
                        transcriber.stop()
                        if !cancelledBySlide {
                            let text = transcriber.transcript
                            if !text.isEmpty { send(text) }
                        }
                    }
            )
            .accessibilityLabel(draft.isEmpty
                ? String(localized: "Hold to talk") : String(localized: "Send"))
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
    var onEmail: (MeetingAskResult.Email) -> Void = { _ in }
    var onUpgrade: () -> Void = {}

    @State private var detent: PresentationDetent = .medium

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 16) {
                        ForEach(vm.rounds) { round in
                            roundView(round, isLatest: round.id == vm.rounds.last?.id)
                        }
                        switch vm.phase {
                        case .thinking:
                            thinkingRow
                        case .failed:
                            stateNote("Couldn't reach Palmy — try again.")
                        case .quotaExceeded:
                            quotaNote
                        case .offline:
                            stateNote("You're offline — connect to ask.")
                        case .idle, .answered:
                            EmptyView()
                        }
                    }
                    .padding(.horizontal, PalmyTheme.Spacing.lg)
                    .padding(.top, PalmyTheme.Spacing.md)
                    .padding(.bottom, 8)
                }
                .scrollDismissesKeyboard(.interactively)
                MeetingAskBar(placeholder: "Ask a follow-up…",
                              enabled: env_online) { vm.ask($0) }
                    .padding(.horizontal, PalmyTheme.Spacing.lg)
                    .padding(.bottom, 12)
            }
            .background(PalmyTheme.bg)
            .navigationTitle("Ask")
            .navigationBarTitleDisplayMode(.inline)
        }
        .presentationDetents([.medium, .large], selection: $detent)
        .presentationDragIndicator(.visible)
    }

    /// Follow-ups disabled while offline mirrors the main composer.
    private var env_online: Bool { vm.phase != .offline }

    // MARK: rounds

    @ViewBuilder
    private func roundView(_ round: MeetingAskViewModel.Round, isLatest: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(round.question)
                .font(PalmyFont.body.weight(.semibold))
                .foregroundStyle(PalmyTheme.fg)
            Text(isLatest ? revealed(round.result.answer) : round.result.answer)
                .font(PalmyFont.body)
                .foregroundStyle(PalmyTheme.fg)
            if !round.result.citations.isEmpty {
                FlowRow(spacing: 6) {
                    ForEach(Array(round.result.citations.enumerated()), id: \.offset) { _, c in
                        Button {
                            detent = .medium
                            onCitation(c)
                        } label: {
                            Text("\(vm.title(for: c.meetingId)) · \(MeetingTranscript.stamp(c.start))")
                                .font(PalmyFont.caption.weight(.medium))
                                .foregroundStyle(PalmyTheme.fg)
                                .padding(.horizontal, 10).padding(.vertical, 6)
                                .background(PalmyTheme.surface, in: Capsule())
                                .overlay(Capsule().strokeBorder(PalmyTheme.border, lineWidth: 0.5))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Open citation at \(MeetingTranscript.stamp(c.start))")
                    }
                }
            }
            actionRow(round)
            if isLatest, !round.result.followups.isEmpty {
                FlowRow(spacing: 6) {
                    ForEach(round.result.followups.prefix(3), id: \.self) { f in
                        Button { vm.ask(f) } label: {
                            Text(f)
                                .font(PalmyFont.caption.weight(.medium))
                                .foregroundStyle(PalmyTheme.fg)
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                                .padding(.horizontal, 12).padding(.vertical, 8)
                                .background(PalmyTheme.surface, in: RoundedRectangle(cornerRadius: 12))
                                .overlay(RoundedRectangle(cornerRadius: 12)
                                    .strokeBorder(PalmyTheme.border, lineWidth: 0.5))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    /// Copy / Share / Remind / Email / Save — one quiet caption row.
    private func actionRow(_ round: MeetingAskViewModel.Round) -> some View {
        HStack(spacing: 16) {
            Button {
                UIPasteboard.general.string = round.result.answer
            } label: { Text("Copy") }
            ShareLink(item: shareText(round)) { Text("Share…") }
            if let a = round.result.actionItems?.first {
                Button { onRemind(a) } label: { Text("Remind me") }
            }
            if round.result.email != nil {
                Button { onEmail(round.result.email!) } label: { Text("Send as email") }
            }
            Button { onSave(round) } label: { Text("Save to notes") }
        }
        .font(PalmyFont.caption.weight(.medium))
        .foregroundStyle(PalmyTheme.fgMuted)
        .buttonStyle(.plain)
    }

    private func shareText(_ round: MeetingAskViewModel.Round) -> String {
        var s = round.question + "\n\n" + round.result.answer
        if !round.result.citations.isEmpty {
            s += "\n\n" + round.result.citations.map {
                "- \(vm.title(for: $0.meetingId)) · \(MeetingTranscript.stamp($0.start)): \($0.quote)"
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

    private var thinkingRow: some View {
        HStack(spacing: 5) {
            ForEach(0..<3, id: \.self) { i in
                Circle()
                    .fill(PalmyTheme.fgMuted)
                    .frame(width: 6, height: 6)
                    .opacity(0.3)
                    .phaseAnimator([0.3, 1.0]) { view, phase in
                        view.opacity(phase)
                    } animation: { _ in
                        .easeInOut(duration: 0.5)
                    }
            }
        }
        .padding(.vertical, 8)
    }

    private func stateNote(_ text: LocalizedStringKey) -> some View {
        Text(text)
            .font(PalmyFont.footnote)
            .foregroundStyle(PalmyTheme.fgMuted)
    }

    private var quotaNote: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Summaries resume Monday, or go unlimited with Pro.")
                .font(PalmyFont.footnote)
                .foregroundStyle(PalmyTheme.fgMuted)
            Button("Upgrade to Pro", action: onUpgrade)
                .font(PalmyFont.caption.weight(.semibold))
                .foregroundStyle(PalmyTheme.accent)
                .buttonStyle(.plain)
        }
    }
}
