import SwiftUI
import PalmyCore

/// v3 Voice capture sheet: listening mascot + live transcript + preview slip.
struct VoiceCaptureView: View {
    @Environment(AppEnvironment.self) private var env
    /// Hold-to-talk: a take already recorded while the mic was held — the sheet
    /// opens straight into the parsed preview + Save instead of listening.
    var take: (transcript: String, seconds: Double)?
    let onSave: (ReminderDraft, String, Double) -> Void   // draft + transcript + seconds
    let onEdit: (String) -> Void
    let onCancel: () -> Void

    @State private var transcriber = SpeechTranscriber()
    @State private var vietnamese = true
    @State private var draft: ReminderDraft?
    /// The fire date the user can edit in the preview slip.
    @State private var editedFire: Date?
    @State private var fallbackNote: String?
    @State private var stopped = false
    @State private var askPermissions = true

    var body: some View {
        VStack(spacing: 0) {
            Capsule().fill(PalmyTheme.border).frame(width: 36, height: 5)
                .padding(.top, 10)
            ZStack {
                ForEach(0..<3, id: \.self) { i in
                    Circle()
                        .strokeBorder(PalmyTheme.accent, lineWidth: 2)
                        .frame(width: 148 + CGFloat(i) * 36, height: 148 + CGFloat(i) * 36)
                        .opacity(max(0.10, 0.20 + Double(transcriber.level) * 0.15 - Double(i) * 0.05))
                        .scaleEffect(0.9 + CGFloat(transcriber.level) * 0.18 + CGFloat(i) * 0.02)
                        .animation(.easeOut(duration: 0.25), value: transcriber.level)
                }
                PalmyMascot(state: .listening, size: 120)
            }
            .padding(.top, 26)
            transcriptBlock
            if stopped { previewSlip }
            languageChip
            Spacer(minLength: 8)
            controls
        }
        .background(PalmyTheme.surface)
        .onAppear {
            transcriber.locale = Locale(identifier: vietnamese ? "vi-VN" : "en-US")
            if let take {
                // Hold-to-talk finished take: skip listening, parse the transcript.
                askPermissions = false
                stopped = true
                parseTranscript(take.transcript)
            } else if env.speechPermissionsGranted || transcriber.isFake {
                askPermissions = false
                transcriber.start()
            }
        }
        .onDisappear { transcriber.stop() }
        .onChange(of: transcriber.isRunning) { _, running in
            // Fake stream finished → auto-finish for screenshots.
            if transcriber.isFake && !running && !stopped && !askPermissions {
                finishListening()
            }
        }
    }

    /// Transcript shown in the preview/save path (hold take or live take).
    private var effectiveTranscript: String {
        take?.transcript ?? transcriber.transcript
    }

    private var transcriptBlock: some View {
        VStack(spacing: 0) {
            if askPermissions {
                Text("Palmy turns what you say into notes and reminders, on your iPhone.")
                    .font(PalmyFont.body)
                    .foregroundStyle(PalmyTheme.fgMuted)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
            } else if let take {
                Text(take.transcript)
                    .font(PalmyFont.bvp(PalmyFont.BVP.semibold, size: 24))
                    .foregroundStyle(PalmyTheme.fg)
                    .lineLimit(3)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 24)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    Text(transcriber.finalText)
                        .font(PalmyFont.bvp(PalmyFont.BVP.semibold, size: 24))
                        .foregroundStyle(PalmyTheme.fg)
                    if !transcriber.unfinalText.isEmpty {
                        Text(transcriber.unfinalText)
                            .font(PalmyFont.bvp(PalmyFont.BVP.semibold, size: 24))
                            .foregroundStyle(PalmyTheme.fgMuted)
                    }
                }
                .lineLimit(3)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 24)
            }
        }
        .frame(minHeight: 100, alignment: .top)
        .padding(.top, 14)
    }

    @ViewBuilder private var previewSlip: some View {
        if let draft {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 10) {
                    PalmyIcon(.reminders, size: 18).foregroundStyle(PalmyTheme.accent)
                    if draft.fireAt != nil || draft.anchorFieldKey != nil {
                        Text("Reminder · \((draft.title.isEmpty ? "Reminder" : draft.title))")
                    } else {
                        Text("Note · \((draft.title.isEmpty ? String(effectiveTranscript.prefix(40)) : draft.title))")
                    }
                    Spacer()
                }
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(PalmyTheme.fg)
                if editedFire != nil {
                    EditableDateRow(date: Binding(
                        get: { editedFire ?? Date() },
                        set: { editedFire = $0 }))
                        .padding(.leading, 28)
                }
            }
            .padding(12)
            .palmyCard()
            .padding(.horizontal, 24)
            .padding(.top, 10)
            if draft.anchorFieldKey != nil && draft.fireAt == nil {
                Text("Open the bill to add a reminder to it.")
                    .font(PalmyFont.caption)
                    .foregroundStyle(PalmyTheme.fgMuted)
                    .padding(.top, 6)
            }
        } else if let fallbackNote {
            Text(fallbackNote)
                .font(PalmyFont.caption)
                .foregroundStyle(PalmyTheme.fgMuted)
                .padding(.top, 6)
        }
    }

    private var languageChip: some View {
        Button {
            vietnamese.toggle()
            transcriber.locale = Locale(identifier: vietnamese ? "vi-VN" : "en-US")
            if transcriber.isRunning { transcriber.stop(); transcriber.start() }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "globe").font(.system(size: 12))
                Text(vietnamese ? String(localized: "Tiếng Việt") : String(localized: "English"))
                    .font(.system(size: 13, weight: .semibold))
            }
            .foregroundStyle(PalmyTheme.fg)
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background(PalmyTheme.accentSoft, in: RoundedRectangle(cornerRadius: 12))
        }
        .padding(.top, 14)
        .accessibilityLabel("Dictation language")
    }

    private var controls: some View {
        VStack(spacing: 10) {
            if !stopped {
                Button { finishListening() } label: {
                    Text(askPermissions ? String(localized: "Allow mic & speech") : String(localized: "Done"))
                        .font(PalmyFont.bvp(PalmyFont.BVP.bold, size: 17))
                        .foregroundStyle(PalmyTheme.onAccent)
                        .frame(maxWidth: .infinity, minHeight: 52)
                        .background(PalmyTheme.accent, in: RoundedRectangle(cornerRadius: PalmyTheme.Radius.card))
                }
            } else {
                Button { save() } label: {
                    Text("Save")
                        .font(PalmyFont.bvp(PalmyFont.BVP.bold, size: 17))
                        .foregroundStyle(PalmyTheme.onAccent)
                        .frame(maxWidth: .infinity, minHeight: 52)
                        .background(PalmyTheme.accent, in: RoundedRectangle(cornerRadius: PalmyTheme.Radius.card))
                }
                Button { onEdit(effectiveTranscript) } label: {
                    Text("Edit")
                        .font(PalmyFont.body.weight(.semibold))
                        .foregroundStyle(PalmyTheme.fg)
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
            }
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 22)
    }

    private func finishListening() {
        if askPermissions {
            Task {
                askPermissions = false
                let ok = await SpeechTranscriber.requestPermissions()
                env.speechPermissionsGranted = ok
                if ok { transcriber.start() }
            }
            return
        }
        transcriber.stop()
        stopped = true
        let text = transcriber.transcript
        guard !text.isEmpty else { fallbackNote = "Nothing heard."; return }
        parseTranscript(text)
    }

    /// Parse a finished transcript into the reminder draft preview.
    private func parseTranscript(_ text: String) {
        Task {
            if transcriber.isFake {
                // DEBUG: canned parse so screenshots show the reminder slip.
                let cal = Calendar.current
                let day = cal.startOfDay(for: env.now()).addingTimeInterval(8 * 86400)
                draft = ReminderDraft(title: "Pay internet", anchorFieldKey: nil,
                                      offsetSeconds: nil,
                                      fireAt: day.addingTimeInterval(9 * 3600))
                editedFire = draft?.fireAt
            } else if let d = try? await env.extraction.parseReminder(text, now: env.now(), timeZone: .current) {
                draft = d
                editedFire = d.fireAt
            } else {
                fallbackNote = String(localized: "Couldn't reach Palmy — saving as a note.")
            }
        }
    }

    private func save() {
        var d = draft ?? ReminderDraft(title: "", anchorFieldKey: nil, offsetSeconds: nil, fireAt: nil)
        if let editedFire { d.fireAt = editedFire }
        onSave(d, effectiveTranscript, take?.seconds ?? transcriber.recordedSeconds)
    }
}
