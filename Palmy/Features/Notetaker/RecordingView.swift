import PalmyCore
import SwiftUI

/// Full-screen recording: minimize chevron (keeps recording), big tabular
/// timer, voice-reactive glow + live level waveform, rolling transcript,
/// Pause/Resume · Mute · Stop. MeetingSession owns the recorder, the Live
/// Activity and the finish flow.
struct RecordingView: View {
    let recorder: MeetingRecorder
    let title: String
    let meetingSession: MeetingSession
    let onMinimize: () -> Void
    let onDiscard: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var confirmStop = false
    @State private var liveAsk: MeetingAskViewModel?

    /// "Speaker N" when line `i` starts a new speaker run — nil mid-run,
    /// for unknown speakers, or when the meeting only ever had one speaker.
    private func speakerLabel(at i: Int, in lines: [RecorderViewState.Line],
                              ordinals: [Int: Int]) -> String? {
        let s = lines[i].segment.speaker
        guard s != (i > 0 ? lines[i - 1].segment.speaker : nil),
              let s, let n = ordinals[s] else { return nil }
        return "Speaker \(n)"
    }

    private func speakerTag(_ text: String) -> some View {
        Text(text)
            .font(PalmyFont.caption.weight(.semibold))
            .foregroundStyle(PalmyTheme.fgMuted)
            .padding(.top, 2)
    }

    var body: some View {
        VStack(spacing: PalmyTheme.Spacing.lg) {
            Text(title)
                .font(PalmyFont.footnote)
                .foregroundStyle(PalmyTheme.fgMuted)
                .lineLimit(1)
                .padding(.top, PalmyTheme.Spacing.lg)

            Text(elapsedText)
                .font(.system(size: 56, weight: .light).monospacedDigit())
                .foregroundStyle(PalmyTheme.fg)
                .contentTransition(.numericText())
                .accessibilityIdentifier("recordingElapsed")

            ZStack {
                waveform
            }
            .frame(height: 28)

            if recorder.audioWarning || (recorder.offlineHint && !offlineOnly) {
                Text(recorder.audioWarning
                     ? "Some audio couldn't be saved on this iPhone."
                     : "Recording offline. Palmy will transcribe after you stop and reconnect.")
                    .font(PalmyFont.body)
                    .foregroundStyle(PalmyTheme.fgMuted)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, PalmyTheme.Spacing.lg)
                    .accessibilityIdentifier("offlineTranscribeHint")
            }

            if offlineOnly {
                // Offline from the start — no live text will arrive, so
                // the transcript slot becomes a calm recording state.
                VStack(spacing: 10) {
                    Image(systemName: "icloud.slash")
                        .font(.system(size: 26, weight: .light))
                        .foregroundStyle(PalmyTheme.fgMuted)
                    Text("Recording offline")
                        .font(PalmyFont.body.weight(.semibold))
                        .foregroundStyle(PalmyTheme.fg)
                    Text("Palmy will transcribe this recording after you stop and reconnect.")
                        .font(PalmyFont.footnote)
                        .foregroundStyle(PalmyTheme.fgMuted)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .frame(height: 200)
                .transition(.opacity)
                .accessibilityIdentifier("recordingOfflineState")
            } else {
            // Rolling transcript — last few lines, auto-scrolling. The
            // follow is instant (no stacked scroll animations at partial
            // cadence) and releases when the user scrolls up.
            LiveTranscriptView(
                maxHeight: 200,
                tick: (recorder.viewState.lines.map(\.segment.text) + [recorder.viewState.liveLine])
                    .joined(separator: "\n")
            ) {
                let lines = recorder.viewState.lines
                let ordinals = MeetingTranscript.speakerOrdinals(
                    lines.map(\.segment.speaker) + [recorder.viewState.liveSpeaker])
                ForEach(Array(lines.enumerated()), id: \.element.id) { i, line in
                    if let label = speakerLabel(at: i, in: lines, ordinals: ordinals) {
                        speakerTag(label)
                    }
                    Text("\(MeetingTranscript.stamp(line.segment.seconds)) \(line.segment.text)")
                        .font(PalmyFont.body)
                        .foregroundStyle(line.isTentative ? PalmyTheme.fgMuted : PalmyTheme.fg)
                        .accessibilityIdentifier("meetingLiveSegment")
                        .id(line.id)
                        .transition(reduceMotion ? .identity : .opacity)
                }
                if !recorder.viewState.liveLine.isEmpty {
                    if let s = recorder.viewState.liveSpeaker,
                       let n = ordinals[s], s != lines.last?.segment.speaker {
                        speakerTag("Speaker \(n)")
                    }
                    Text(recorder.viewState.liveLine)
                        .font(PalmyFont.body)
                        .foregroundStyle(PalmyTheme.fgMuted)
                        .id("live")
                }
            }
            }

            Spacer()

            VStack(spacing: 12) {
                if !offlineOnly {
                Button { liveAsk = meetingSession.askWhileRecording() } label: {
                    HStack(spacing: 8) {
                        PalmyIcon(.notes, size: 18)
                        Text("Ask this meeting").font(PalmyFont.body.weight(.semibold))
                    }
                    .foregroundStyle(PalmyTheme.fg)
                    .padding(.horizontal, 16)
                    .frame(minHeight: 44)
                    .background(PalmyTheme.surface, in: Capsule())
                    .overlay(Capsule().strokeBorder(PalmyTheme.border, lineWidth: 0.5))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("openLiveMeetingAsk")
                }
                recordingControls
            }
            .padding(.bottom, 40)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            ZStack {
                PalmyTheme.bg
                ListeningGlow(level: recorder.viewState.level, flat: flat)
            }
        }
        .overlay(alignment: .topLeading) {
            Button(action: onMinimize) {
                Image(systemName: "chevron.down")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(PalmyTheme.fg)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.leading, 8)
            .accessibilityIdentifier("minimizeRecording")
        }
        .gesture(
            DragGesture(minimumDistance: 24).onEnded { v in
                if v.translation.height > 60, abs(v.translation.height) > abs(v.translation.width) {
                    onMinimize()
                }
            }
        )
        .onAppear {
            recorder.visible = true
            recorder.becameVisible()
            if recorder.phase == .idle { recorder.start() }
        }
        .onDisappear {
            recorder.visible = false
        }
        .onChange(of: scenePhase) { _, phase in
            recorder.visible = phase == .active
            if phase == .active { recorder.becameVisible() }
        }
        .onChange(of: recorder.phase) { _, phase in
            if phase == .stopped {
                liveAsk = nil
                onMinimize()
            }
        }
        .sheet(item: $liveAsk) { model in
            MeetingAskSheet(vm: model, onCitation: { _ in }, liveRecorder: recorder)
                .meetingInactivityAlert(recorder)
        }
        .alert("Stop this recording?", isPresented: $confirmStop) {
            Button("Stop and save") { recorder.stop() }
            Button("Discard recording", role: .destructive, action: onDiscard)
            Button("Keep recording", role: .cancel) {}
        } message: {
            Text("Discarding deletes this recording. Cloud transcription time already used still counts.")
        }
        .meetingInactivityAlert(confirmStop || liveAsk != nil ? nil : recorder)
    }

    private var recordingControls: some View {
        HStack(spacing: PalmyTheme.Spacing.lg) {
            controlButton(recorder.phase == .paused ? "play.fill" : "pause.fill",
                          label: recorder.phase == .paused
                              ? String(localized: "Resume") : String(localized: "Pause")) {
                recorder.phase == .paused ? recorder.resume() : recorder.pause()
            }
            .accessibilityIdentifier("pauseResume")

            Button { confirmStop = true } label: {
                ZStack {
                    Circle().fill(PalmyTheme.danger)
                    Image(systemName: "stop.fill")
                        .font(.system(size: 26))
                        .foregroundStyle(.white)
                }
                .frame(width: 72, height: 72)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("stopRecording")

            controlButton(recorder.muted ? "mic.slash.fill" : "mic.fill",
                          label: String(localized: "Mute mic"),
                          active: recorder.muted) {
                recorder.toggleMute()
            }
            .accessibilityIdentifier("muteMic")
        }
    }

    /// Offline with nothing streamed yet — the transcript slot shows a
    /// recording-offline state instead of an empty live view.
    private var offlineOnly: Bool {
        recorder.offlineHint && recorder.viewState.lines.isEmpty
            && recorder.viewState.liveLine.isEmpty
    }

    /// Flat bars/glow while muted or paused.
    private var flat: Bool {
        recorder.muted || recorder.phase == .paused
    }

    private var elapsedText: String {
        let s = Int(recorder.viewState.elapsed)
        return String(format: "%d:%02d", s / 60, s % 60)
    }

    @ViewBuilder private var waveform: some View {
        if reduceMotion {
            // Simple level meter instead of animated bars.
            RoundedRectangle(cornerRadius: 3)
                .fill(PalmyTheme.accent)
                .frame(width: 6 + CGFloat(flat ? 0 : recorder.viewState.level) * 120, height: 6)
                .frame(width: 140)
        } else {
            HStack(spacing: 3) {
                ForEach(Array(recorder.viewState.levels.enumerated()), id: \.offset) { _, lv in
                    RoundedRectangle(cornerRadius: 2)
                        .fill(PalmyTheme.accent)
                        .frame(width: 4, height: 6 + CGFloat(flat ? 0 : lv) * 20)
                }
            }
            .animation(.easeOut(duration: 0.1), value: recorder.viewState.levels)
        }
    }

    private func controlButton(_ systemName: String, label: String,
                               active: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 6) {
                ZStack {
                    Circle().fill(active ? PalmyTheme.accent : PalmyTheme.surface)
                        .overlay(Circle().strokeBorder(PalmyTheme.border, lineWidth: 1))
                    Image(systemName: systemName)
                        .font(.system(size: 20))
                        .foregroundStyle(active ? PalmyTheme.onAccent : PalmyTheme.fg)
                }
                .frame(width: 52, height: 52)
                Text(label)
                    .font(PalmyFont.caption)
                    .foregroundStyle(PalmyTheme.fgMuted)
            }
        }
        .buttonStyle(.plain)
    }

}

extension View {
    func meetingInactivityAlert(_ recorder: MeetingRecorder?) -> some View {
        let showing = recorder?.awaitingInactivityResponse == true
        return alert("Still recording?", isPresented: Binding(
            get: { showing }, set: { _ in }
        )) {
            Button("Keep recording", role: .cancel) { recorder?.keepRecordingAfterInactivity() }
                .accessibilityIdentifier("meetingInactivityKeep")
            Button("Stop and save", role: .destructive) { recorder?.stop() }
        } message: {
            Text("If there’s no response or speech, Palmy will stop and save this meeting.")
        }
    }
}

/// Soft voice-reactive field for listening screens: a large blurred accent
/// blob whose scale/opacity breathe with the smoothed level, plus a gentle
/// wash rising from the bottom edge. Flat at level 0; static under Reduce
/// Motion.
struct ListeningGlow: View {
    /// Smoothed level 0…1.
    var level: Float
    /// True when muted/paused — forces the flat look regardless of level.
    var flat: Bool = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var v: CGFloat { flat ? 0 : CGFloat(level) }
    /// Reduce Motion pins a low static intensity.
    private var effective: CGFloat { reduceMotion ? 0.15 : v }

    var body: some View {
        ZStack(alignment: .bottom) {
            Ellipse()
                .fill(PalmyTheme.listeningGlow.opacity(0.18 + 0.17 * effective))
                .frame(width: 340, height: 340)
                .scaleEffect(0.8 + 0.35 * effective)
                .blur(radius: 90)
                .offset(y: -80)
            Ellipse()
                .fill(PalmyTheme.listeningGlow.opacity(0.10 + 0.12 * effective))
                .frame(width: 420, height: 220)
                .blur(radius: 80)
                .offset(y: 90)
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: effective)
    }
}
