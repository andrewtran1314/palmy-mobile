import SwiftUI

/// Inline listening panel shown above the dock while the mic is held —
/// no sheet is presented, so the press can never be cancelled by a modal.
/// Release → the take opens in VoiceCaptureView for confirmation;
/// slide left >80pt → cancel.
struct HoldToTalkPanel: View {
    let transcriber: SpeechTranscriber
    let cancelling: Bool

    var body: some View {
        HStack(spacing: 12) {
            PalmyMascot(state: .listening, size: 52)
            VStack(alignment: .leading, spacing: 3) {
                Text(transcriber.transcript.isEmpty
                     ? String(localized: "Listening…")
                     : transcriber.transcript)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(PalmyTheme.fg)
                    .lineLimit(2)
                Text(cancelling
                     ? String(localized: "Release to cancel")
                     : String(localized: "Release to save · slide left to cancel"))
                    .font(.system(size: 12))
                    .foregroundStyle(cancelling ? PalmyTheme.danger : PalmyTheme.fgMuted)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .background(PalmyTheme.surface,
                    in: RoundedRectangle(cornerRadius: PalmyTheme.Radius.card))
        .overlay(RoundedRectangle(cornerRadius: PalmyTheme.Radius.card)
            .strokeBorder(cancelling ? PalmyTheme.danger : PalmyTheme.border,
                          lineWidth: 0.5))
        .shadow(color: PalmyTheme.fg.opacity(0.06), radius: 1, x: 0, y: 1)
        .padding(.horizontal, PalmyTheme.Spacing.md)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Listening")
    }
}
