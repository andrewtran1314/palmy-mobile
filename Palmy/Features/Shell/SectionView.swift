import SwiftUI

/// Pushed-screen header: back chevron + title (the nav bar is hidden app-wide).
struct PushedHeader<Trailing: View>: View {
    let title: LocalizedStringKey
    let onBack: () -> Void
    @ViewBuilder var trailing: Trailing

    init(title: LocalizedStringKey, onBack: @escaping () -> Void,
         @ViewBuilder trailing: () -> Trailing = { EmptyView() }) {
        self.title = title
        self.onBack = onBack
        self.trailing = trailing()
    }

    var body: some View {
        // The system navigation bar already provides Back (and the swipe
        // gesture); a second chevron here duplicated it.
        HStack(spacing: PalmyTheme.Spacing.md) {
            Text(title)
                .font(PalmyFont.largeTitle)
                .foregroundStyle(PalmyTheme.fg)
            Spacer()
            trailing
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
