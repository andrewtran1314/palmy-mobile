import SwiftUI

/// v5 bottom capture dock: a centered capsule hugging three touch points —
/// camera · marigold mic · + menu. No visible labels.
/// Mic: tap opens the voice sheet; hold ≥0.3 s starts hold-to-talk — an inline
/// listening panel (no sheet, so the touch is never cancelled by a modal).
/// Release opens the finished take in the sheet; slide left >80pt cancels.
struct CaptureDock: View {
    var onScan: () -> Void = {}
    var onMic: () -> Void = {}
    /// Hold-to-talk: fires when the press crosses 0.3 s …
    var onVoiceHoldStart: () -> Void = {}
    /// … on every horizontal move while held (for the slide-to-cancel zone) …
    var onVoiceHoldMove: (CGFloat) -> Void = { _ in }
    /// … and when the finger lifts (`cancelled` = slid left past 80pt).
    var onVoiceHoldEnd: (Bool) -> Void = { _ in }
    var onType: () -> Void = {}
    var onPhotos: () -> Void = {}
    var onFiles: () -> Void = {}
    var onPaste: () -> Void = {}

    @State private var pressStart: Date?
    @State private var holding = false
    @State private var holdTask: Task<Void, Never>?

    var body: some View {
        HStack(spacing: 16) {
            Button(action: onScan) {
                PalmyIcon(.camera, size: 24)
            }
            .frame(width: 52, height: 52)
            .contentShape(Rectangle())
            .accessibilityLabel("Camera")

            mic

            Menu {
                Button(action: onType) {
                    Label("Type a note", image: "ic-type")
                }
                Button(action: onPhotos) {
                    Label("Choose photos", image: "ic-photos")
                }
                Button(action: onFiles) {
                    Label("Import file", image: "ic-import")
                }
                Button(action: onPaste) {
                    Label("Paste", image: "ic-paste")
                }
            } label: {
                PalmyIcon(.add, size: 24)
                    .frame(width: 52, height: 52)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Add")
            .accessibilityHint("Type, photos, file or paste")
        }
        .padding(6)
        .background(PalmyTheme.surface, in: Capsule())
        .overlay(Capsule().strokeBorder(PalmyTheme.border, lineWidth: 0.5))
        .shadow(color: PalmyTheme.fg.opacity(0.06), radius: 1, x: 0, y: 1)
    }

    /// A plain view + DragGesture(minimumDistance: 0) — Button + onLongPressGesture
    /// proved unreliable (the button eats the touch and the long-press never fires).
    /// The same gesture reports tap (<0.3 s), hold start, move, release and
    /// slide-left cancel without any modal ever covering the finger.
    private var mic: some View {
        PalmyIcon(.mic, size: 28)
            .foregroundStyle(PalmyTheme.onAccent)
            .frame(width: 56, height: 56)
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
