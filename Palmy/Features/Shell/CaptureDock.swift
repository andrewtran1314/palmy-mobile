import SwiftUI

/// v5 bottom capture dock: a centered capsule hugging three touch points —
/// camera · marigold mic · + menu. No visible labels.
/// Mic: tap opens the voice sheet; hold ≥0.3 s starts hold-to-talk
/// (release finishes the take inside the sheet).
struct CaptureDock: View {
    var onScan: () -> Void = {}
    var onMic: () -> Void = {}
    /// Hold-to-talk: fires when the press crosses 0.3 s …
    var onVoiceHoldStart: () -> Void = {}
    /// … and when the finger lifts (the voice sheet then finishes the take).
    var onVoiceHoldEnd: () -> Void = {}
    var onType: () -> Void = {}
    var onPhotos: () -> Void = {}
    var onFiles: () -> Void = {}
    var onPaste: () -> Void = {}

    @State private var holding = false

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

    private var mic: some View {
        Button(action: onMic) {
            PalmyIcon(.mic, size: 28)
                .foregroundStyle(PalmyTheme.onAccent)
                .frame(width: 56, height: 56)
                .background(PalmyTheme.accent, in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Voice capture")
        .accessibilityHint("Tap to dictate, hold to talk")
        .onLongPressGesture(minimumDuration: 0.3, maximumDistance: .infinity) {
            holding = true
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            onVoiceHoldStart()
        } onPressingChanged: { pressing in
            if !pressing, holding {
                holding = false
                onVoiceHoldEnd()
            }
        }
    }
}
