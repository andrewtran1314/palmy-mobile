import PalmyCore
import SwiftUI

/// Full-screen recording: big tabular timer, live level waveform, rolling
/// transcript, Pause/Resume · Mute · Stop. The Live Activity mirrors it.
struct RecordingView: View {
    let recorder: MeetingRecorder
    let title: String
    let onFinish: (MeetingRecorder) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var activity = MeetingActivity()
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

            waveform

            // Rolling transcript — last few lines, auto-scrolling.
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(Array(recorder.segments.enumerated()), id: \.offset) { i, seg in
                            Text("\(MeetingTranscript.stamp(seg.seconds)) \(seg.text)")
                                .font(PalmyFont.body)
                                .foregroundStyle(PalmyTheme.fg)
                                .id(i)
                        }
                        if !recorder.liveLine.isEmpty {
                            Text(recorder.liveLine)
                                .font(PalmyFont.body)
                                .foregroundStyle(PalmyTheme.fgMuted)
                                .id("live")
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, PalmyTheme.Spacing.lg)
                }
                .onChange(of: recorder.segments.count) { _, _ in scrollBottom(proxy) }
                .onChange(of: recorder.liveLine) { _, _ in scrollBottom(proxy) }
            }
            .frame(maxHeight: 200)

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
        .background(PalmyTheme.bg)
        .onAppear {
            if recorder.phase == .idle { recorder.start() }
            activity.start(title: title, startedAt: recorder.startedAt ?? Date())
        }
        .task {
            while !Task.isCancelled {
                activity.update(recorder: recorder)
                try? await Task.sleep(nanoseconds: 3_000_000_000)
            }
        }
        // Push every state change immediately — pause/resume from the app UI,
        // Live Activity commands, or the silence/max-length auto-stop.
        .onChange(of: recorder.phase) { _, phase in
            switch phase {
            case .stopped:
                activity.saving()
                activity.finish(durationSeconds: Int(recorder.elapsed), todoCount: 0)
                onFinish(recorder)
                dismiss()
            default:
                activity.update(recorder: recorder)
            }
        }
        .onDisappear { activity.cancel() }
        .alert("Stop and save this meeting?", isPresented: $confirmStop) {
            Button("Stop and save", role: .destructive) {
                // onChange(of: recorder.phase) does saving→ready + onFinish.
                recorder.stop()
            }
            Button("Keep recording", role: .cancel) {}
        }
    }

    private var elapsedText: String {
        let s = Int(recorder.elapsed)
        return String(format: "%d:%02d", s / 60, s % 60)
    }

    private var waveform: some View {
        HStack(spacing: 3) {
            ForEach(0..<24, id: \.self) { i in
                RoundedRectangle(cornerRadius: 2)
                    .fill(PalmyTheme.accent)
                    .frame(width: 4,
                           height: 6 + CGFloat(recorder.level) * 18
                               * CGFloat(abs(i - 12) < 6 ? 1 : 0.5))
            }
        }
        .frame(height: 28)
        .animation(.easeOut(duration: 0.15), value: recorder.level)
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

    private func scrollBottom(_ proxy: ScrollViewProxy) {
        withAnimation { proxy.scrollTo("live", anchor: .bottom) }
    }
}
