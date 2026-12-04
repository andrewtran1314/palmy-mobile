import SwiftUI

/// v6 save bar: one full-width capsule — [camera] [placeholder field] [mic].
/// Every tap point opens the capture session: camera → document scanner then
/// session, field → session with the keyboard up, mic → session listening.
/// Mic hold ≥0.3 s = hold-to-talk; the shared transcriber lives in RootView so
/// presenting the session sheet can't kill the take. Slide left >80pt cancels.
struct CaptureDock: View {
    var onScan: () -> Void = {}
    var onField: () -> Void = {}
    var onMic: () -> Void = {}
    /// Hold-to-talk: fires when the press crosses 0.3 s …
    var onVoiceHoldStart: () -> Void = {}
    /// … on every horizontal move while held (slide-left cancel zone) …
    var onVoiceHoldMove: (CGFloat) -> Void = { _ in }
    /// … and when the finger lifts (`cancelled` = slid left past 80pt).
    var onVoiceHoldEnd: (Bool) -> Void = { _ in }

    @State private var pressStart: Date?
    @State private var holding = false
    @State private var holdTask: Task<Void, Never>?

    var body: some View {
        HStack(spacing: 10) {
            Button(action: onScan) {
                PalmyIcon(.camera, size: 22)
            }
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
            .accessibilityLabel("Camera")

            Button(action: onField) {
                Text("Save something for Palmy…")
                    .font(PalmyFont.body)
                    .foregroundStyle(PalmyTheme.fgMuted)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Save something for Palmy")

            mic
        }
        .padding(.leading, 6)
        .padding(.trailing, 6)
        .padding(.vertical, 6)
        .background(PalmyTheme.surface, in: Capsule())
        .overlay(Capsule().strokeBorder(PalmyTheme.border, lineWidth: 0.5))
        .shadow(color: PalmyTheme.fg.opacity(0.06), radius: 1, x: 0, y: 1)
    }

    /// A plain view + DragGesture(minimumDistance: 0) — Button + onLongPressGesture
    /// proved unreliable (the button eats the touch and the long-press never fires).
    private var mic: some View {
        PalmyIcon(.mic, size: 24)
            .foregroundStyle(PalmyTheme.onAccent)
            .frame(width: 48, height: 48)
            .background(holding ? PalmyTheme.accentFoot : PalmyTheme.accent,
                        in: Circle())
            .accessibilityLabel("Voice capture")
            .accessibilityHint("Tap to dictate, hold to talk")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction(.default) { onMic() }
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { v in
                        if pressStart == nil {
                            pressStart = Date()
                            holdTask = Task { @MainActor in
                                try? await Task.sleep(nanoseconds: 300_000_000)
                                guard !Task.isCancelled, pressStart != nil, !holding
                                else { return }
                                holding = true
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                onVoiceHoldStart()
                            }
                        }
                        if holding { onVoiceHoldMove(v.translation.width) }
                    }
                    .onEnded { v in
                        holdTask?.cancel()
                        holdTask = nil
                        pressStart = nil
                        if holding {
                            holding = false
                            onVoiceHoldEnd(v.translation.width < -80)
                        } else {
                            onMic()
                        }
                    }
            )
    }
}
