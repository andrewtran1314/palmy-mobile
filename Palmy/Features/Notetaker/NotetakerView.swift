import SwiftUI

/// Notetaker tab — placeholder until meeting recording lands. The floating
/// mic is hidden on this tab (it will get its own record button).
struct NotetakerView: View {
    let overdue: Int
    let onMenu: () -> Void
    let onBell: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            MainTabHeader(overdue: overdue, onMenu: onMenu, onBell: onBell) {
                Text("Notetaker")
                    .font(PalmyFont.largeTitle)
                    .foregroundStyle(PalmyTheme.fg)
            }
            Spacer()
            VStack(spacing: PalmyTheme.Spacing.md) {
                PalmyMascot(state: .listening, size: 120)
                Text("Meeting notes are coming")
                    .font(PalmyFont.title)
                    .foregroundStyle(PalmyTheme.fg)
                Text("Record a meeting and Palmy will keep the transcript, a summary and the to-dos.")
                    .font(PalmyFont.body)
                    .foregroundStyle(PalmyTheme.fgMuted)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 300)
                Text("Coming soon")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(PalmyTheme.fg)
                    .padding(.horizontal, 12)
                    .frame(height: 26)
                    .background(PalmyTheme.accentSoft, in: Capsule())
            }
            Spacer()
            Spacer()
        }
        .background(PalmyTheme.bg)
    }
}
