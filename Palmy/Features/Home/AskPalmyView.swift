import SwiftUI

/// Placeholder for the Ask Palmy conversation (full-screen cover).
/// Real chat lands in the next handoff; keeps the presentation + chrome.
struct AskPalmyView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(spacing: PalmyTheme.Spacing.lg) {
                Spacer()
                PalmyMascot(state: .idle, size: 88)
                Text("Ask Palmy")
                    .font(PalmyFont.title)
                    .foregroundStyle(PalmyTheme.fg)
                Text("Ask about your bills, trips and notes.")
                    .font(PalmyFont.body)
                    .foregroundStyle(PalmyTheme.fgMuted)
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(PalmyTheme.bg)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { dismiss() } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(PalmyTheme.fg)
                            .frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("Close")
                }
                ToolbarItem(placement: .principal) {
                    Text("Ask Palmy").font(PalmyFont.headline).foregroundStyle(PalmyTheme.fg)
                }
            }
        }
    }
}
