import SwiftUI
import PalmyCore

/// Parses "remind me to…" via parseReminder; offline → manual date picker.
@Observable
final class ReminderComposerViewModel {
    private(set) var draft: ReminderDraft?
    private(set) var offline = false
    /// Always-visible date row value — the parse pre-fills it, the user edits it.
    private(set) var editableDate: Date
    private var pickedDate = false
    private let provider: any ExtractionProvider
    private let now: () -> Date
    private let timeZone: TimeZone

    init(provider: any ExtractionProvider, now: @escaping () -> Date = Date.init,
         timeZone: TimeZone = .current) {
        self.provider = provider
        self.now = now
        self.timeZone = timeZone
        self.editableDate = Self.defaultDate(now())
    }

    static func defaultDate(_ now: Date) -> Date {
        Date(timeIntervalSince1970: ceil(now.timeIntervalSince1970 / 60) * 60 + 3600)
    }

    func setDate(_ date: Date) {
        pickedDate = true
        editableDate = date
    }

    func clearInference() {
        draft = nil
        offline = false
        if !pickedDate { editableDate = Self.defaultDate(now()) }
    }

    /// Online parse; any error flips to manual mode (offline = true).
    func parse(_ text: String) async {
        offline = false
        do {
            let result = try await provider.parseReminder(text, now: now(), timeZone: timeZone)
            guard !Task.isCancelled else { return }
            draft = result
            if let fire = result.fireAt, fire > now() {
                if !pickedDate { editableDate = fire }
            }
        } catch {
            guard !Task.isCancelled else { return }
            draft = nil
            offline = true
        }
    }
}

struct ReminderComposerView: View {
    @Environment(AppEnvironment.self) private var env
    let onSave: (String, Date) -> Void
    let onCancel: () -> Void

    @State private var viewModel: ReminderComposerViewModel?
    @State private var text = ""
    @State private var parsing = false
    @State private var parsedText: String?
    @State private var parseTask: Task<Void, Never>?
    @State private var transcriber = SpeechTranscriber(locale: .current)
    @State private var recording = false
    @State private var finishing = false
    @State private var voiceTask: Task<Void, Never>?
    @State private var micDenied = false
    @State private var noSpeech = false

    var body: some View {
        NavigationStack {
            ScrollView {
              VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 10) {
                    TextField("Remind me to…", text: $text)
                        .font(PalmyFont.body)
                        .foregroundStyle(PalmyTheme.fg)
                        .submitLabel(.done)
                        .onSubmit { parse() }
                        .disabled(recording || finishing)
                        .accessibilityIdentifier("reminderText")
                    Button { toggleRecording() } label: {
                        PalmyIcon(recording ? .stop : .mic, size: 18,
                                  tint: recording ? PalmyTheme.onAccent : PalmyTheme.fgMuted)
                            .frame(width: 44, height: 44)
                            .background(recording ? PalmyTheme.accent : Color.clear, in: Circle())
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(finishing || parsing || (voiceTask != nil && !recording))
                    .accessibilityLabel(recording ? Text("Stop recording") : Text("Dictate reminder"))
                    .accessibilityIdentifier("reminderMic")
                }
                .padding(.leading, 16).padding(.trailing, 4)
                .background(PalmyTheme.surface, in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(PalmyTheme.border, lineWidth: 0.5).allowsHitTesting(false))

                if recording {
                    let live = transcriber.rawTranscript
                    Text(live.isEmpty ? String(localized: "Listening…") : live)
                        .font(PalmyFont.body)
                        .foregroundStyle(PalmyTheme.fgMuted)
                        .lineLimit(2)
                        .padding(.top, 12)
                        .accessibilityIdentifier("reminderListening")
                } else if micDenied || noSpeech {
                    Text(micDenied ? String(localized: "Microphone is off — type instead.")
                         : String(localized: "No speech detected. Try again or type your reminder."))
                        .font(PalmyFont.footnote)
                        .foregroundStyle(PalmyTheme.fgMuted)
                        .padding(.top, 12)
                }

                if parsing || finishing {
                    ProgressView().tint(PalmyTheme.accent).padding(.top, 16)
                }
                if !finishing {
                    if let vm = viewModel {
                        if vm.offline {
                            Text("Couldn't reach Palmy — pick a time.")
                                .font(PalmyFont.caption)
                                .foregroundStyle(PalmyTheme.fgMuted)
                                .padding(.top, 16)
                        } else if parsedText == trimmedText, !(vm.draft?.fireAt.map { $0 > env.now() } ?? false) {
                            Text("No future time found. Pick one below.")
                                .font(PalmyFont.footnote).foregroundStyle(PalmyTheme.fgMuted)
                                .padding(.top, 16)
                        }
                        EditableDateRow(date: Binding(
                            get: { vm.editableDate },
                            set: { vm.setDate($0) }),
                                        label: "When", earliest: env.now())
                            .padding(12)
                            .palmyCard()
                            .padding(.top, 16)
                        if let resolvedFire, resolvedFire <= env.now() {
                            Text("Choose a time in the future.")
                                .font(PalmyFont.footnote).foregroundStyle(PalmyTheme.danger)
                                .padding(.top, 8)
                        }
                        if !trimmedText.isEmpty && parsedText != trimmedText && !recording && !parsing {
                            Button("Find time in text") { parse() }
                                .font(PalmyFont.footnote.weight(.semibold))
                                .foregroundStyle(PalmyTheme.fg)
                                .frame(minHeight: 44)
                        }
                    }
                }
              }
              .padding(.horizontal, PalmyTheme.Spacing.lg)
              .padding(.top, PalmyTheme.Spacing.md)
            }
            .safeAreaInset(edge: .bottom) {
                Button { save() } label: {
                    Text("Save")
                        .font(PalmyFont.bvp(PalmyFont.BVP.bold, size: 17))
                        .foregroundStyle(PalmyTheme.onAccent)
                        .frame(maxWidth: .infinity, minHeight: 52)
                        .background(canSave ? PalmyTheme.accent : PalmyTheme.fgMuted.opacity(0.3),
                                    in: RoundedRectangle(cornerRadius: PalmyTheme.Radius.card))
                }
                .disabled(!canSave)
                .padding(.horizontal, PalmyTheme.Spacing.lg)
                .padding(.bottom, 8)
                .background(PalmyTheme.bg)
            }
            .background(PalmyTheme.bg)
            .dismissKeyboardOnTap()
            .navigationTitle("New reminder")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Cancel", action: onCancel).foregroundStyle(PalmyTheme.fg)
                }
            }
        }
        .onAppear {
            if viewModel == nil {
                viewModel = ReminderComposerViewModel(provider: env.extraction, now: env.now)
            }
        }
        .onChange(of: transcriber.isRunning) { wasRunning, isRunning in
            if wasRunning && !isRunning && recording { finishRecording() }
        }
        .onChange(of: trimmedText) { _, _ in
            parseTask?.cancel()
            parseTask = nil
            parsing = false
            parsedText = nil
            viewModel?.clearInference()
        }
        .onDisappear {
            parseTask?.cancel()
            voiceTask?.cancel()
            transcriber.stop()
        }
    }

    private var resolvedFire: Date? { viewModel?.editableDate }

    private var trimmedText: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var canSave: Bool {
        (resolvedFire.map { $0 > env.now() } ?? false) && !trimmedText.isEmpty
            && !recording && !finishing && !parsing && voiceTask == nil
    }

    private func toggleRecording() {
        if recording { finishRecording(); return }
        micDenied = false
        noSpeech = false
        voiceTask = Task { @MainActor in
            defer { voiceTask = nil }
            let allowed = transcriber.isFake || env.speechPermissionsGranted
                ? true : await SpeechTranscriber.requestPermissions()
            guard !Task.isCancelled else { return }
            guard allowed else { micDenied = true; return }
            transcriber.canStream = { env.isOnline && !env.meetingConnectionConstrained }
            transcriber.tokenFetcher = { providers in
                try? await env.extraction.sttCredential(providers: providers)
            }
            transcriber.onCloudUsage = { words, seconds in env.reportVoiceUsage(words: words, seconds: seconds) }
            recording = true
            transcriber.start()
        }
    }

    private func finishRecording() {
        recording = false
        finishing = true
        transcriber.stop(allowPolishCompletion: true)
        voiceTask = Task { @MainActor in
            defer { finishing = false; voiceTask = nil }
            await transcriber.finishRecognition()
            guard !Task.isCancelled else { return }
            let spoken = SpeechPresentation.clean(transcriber.rawTranscript)
            guard !spoken.isEmpty else { noSpeech = true; return }
            text = trimmedText.isEmpty ? spoken : "\(trimmedText) \(spoken)"
        }
    }

    private func parse() {
        let t = trimmedText
        guard !t.isEmpty, !parsing else { return }
        parsing = true
        parseTask = Task {
            await viewModel?.parse(t)
            guard !Task.isCancelled else { return }
            parsedText = t
            parsing = false
            parseTask = nil
        }
    }

    private func save() {
        guard canSave, let fire = resolvedFire else { return }
        onSave(trimmedText, fire)
    }
}
