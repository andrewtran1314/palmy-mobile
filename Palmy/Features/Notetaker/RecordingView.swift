import PalmyCore
import SwiftUI

/// Full-screen recording: minimize chevron (keeps recording), big tabular
/// timer, voice-reactive glow + live level waveform, rolling transcript,
/// Pause/Resume · Mute · Stop. MeetingSession owns the recorder, the Live
/// Activity and the finish flow.
struct RecordingView: View {
    let recorder: MeetingRecorder
    let title: String
    let onMinimize: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var confirmStop = false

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

            ZStack {
                waveform
            }
            .frame(height: 28)

            if recorder.audioWarning || recorder.offlineHint {
                Text(recorder.audioWarning
                     ? "Some audio couldn't be saved on this iPhone."
                     : "Recording offline. Palmy will transcribe after you stop and reconnect.")
                    .font(PalmyFont.body)
                    .foregroundStyle(PalmyTheme.fgMuted)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, PalmyTheme.Spacing.lg)
                    .accessibilityIdentifier("offlineTranscribeHint")
            }

            // Rolling transcript — last few lines, auto-scrolling. The
            // follow is instant (no stacked scroll animations at partial
            // cadence) and releases when the user scrolls up.
            LiveTranscriptView(
                maxHeight: 200,
                tick: recorder.viewState.lines.map(\.segment.text).joined() + recorder.viewState.liveLine
            ) {
                ForEach(recorder.viewState.lines) { line in
                    Text("\(MeetingTranscript.stamp(line.segment.seconds)) \(line.segment.text)")
                        .font(PalmyFont.body)
                        .foregroundStyle(line.isTentative ? PalmyTheme.fgMuted : PalmyTheme.fg)
                        .accessibilityIdentifier("meetingLiveSegment")
                        .id(line.id)
                        .transition(reduceMotion ? .identity : .opacity)
                }
                if !recorder.viewState.liveLine.isEmpty {
                    Text(recorder.viewState.liveLine)
                        .font(PalmyFont.body)
                        .foregroundStyle(PalmyTheme.fgMuted)
                        .id("live")
                }
            }

            Spacer()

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
            .padding(.bottom, 40)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // bg first, then the voice-reactive glow above it but under the
        // content (Reduce Motion: static low intensity).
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
        // Dismiss once the session saved the meeting (recorder torn down in
        // the session — this fires only while the cover is still up).
        .onChange(of: recorder.phase) { _, phase in
            if phase == .stopped { onMinimize() }
        }
        .alert("Stop and save this meeting?", isPresented: $confirmStop) {
            Button("Stop and save", role: .destructive) {
                recorder.stop()
            }
            Button("Keep recording", role: .cancel) {}
        }
        .meetingInactivityAlert(confirmStop ? nil : recorder)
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
