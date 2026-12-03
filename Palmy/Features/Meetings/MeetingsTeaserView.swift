import SwiftUI

/// Meetings teaser — sleepy Palmy + the coming-soon copy.
struct MeetingsTeaserView: View {
    let onMenu: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: PalmyTheme.Spacing.md) {
                Button(action: onMenu) {
                    PalmyMascot(state: .idle, size: 36)
                }
                .frame(width: 44, height: 44)
                .accessibilityLabel("Open menu")
                Text("Meetings")
                    .font(PalmyFont.largeTitle)
                    .foregroundStyle(PalmyTheme.fg)
                Spacer()
            }
            .padding(.top, PalmyTheme.Spacing.sm)
            VStack(spacing: PalmyTheme.Spacing.lg) {
                PalmyMascot(state: .sleepy, size: 120)
                Text("Meeting notes are coming soon.")
                    .font(PalmyFont.body)
                    .foregroundStyle(PalmyTheme.fg)
                Text("Palmy will listen, summarise and turn action items into reminders.")
                    .font(PalmyFont.footnote)
                    .foregroundStyle(PalmyTheme.fgMuted)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 40)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(.horizontal, PalmyTheme.Spacing.lg)
        .background(PalmyTheme.bg)
    }
}
