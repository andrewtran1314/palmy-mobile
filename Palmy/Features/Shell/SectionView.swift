import SwiftUI

/// Pushed-screen header: back chevron + title (the nav bar is hidden app-wide).
struct PushedHeader: View {
    let title: LocalizedStringKey
    let onBack: () -> Void

    var body: some View {
        // The system navigation bar already provides Back (and the swipe
        // gesture); a second chevron here duplicated it.
        HStack(spacing: PalmyTheme.Spacing.md) {
            Text(title)
                .font(PalmyFont.largeTitle)
                .foregroundStyle(PalmyTheme.fg)
            Spacer()
        }
        .padding(.horizontal, PalmyTheme.Spacing.lg)
        .padding(.top, PalmyTheme.Spacing.sm)
    }
}

/// Designed empty state: sleepy Palmy + one line of copy.
struct EmptyStateView: View {
    let section: AppSection

    var body: some View {
        VStack(spacing: PalmyTheme.Spacing.lg) {
            PalmyMascot(state: .sleepy, size: 120)
            VStack(spacing: PalmyTheme.Spacing.sm) {
                Text(section.emptyCopy)
                    .font(PalmyFont.body)
                    .foregroundStyle(PalmyTheme.fg)
                if section == .today {
                    Text("Hold the mic and just talk.")
                        .font(PalmyFont.footnote)
                        .foregroundStyle(PalmyTheme.fgMuted)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
