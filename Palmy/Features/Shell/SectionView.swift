import SwiftUI

/// Pushed-screen header: back chevron + title (the nav bar is hidden app-wide).
struct PushedHeader: View {
    let title: LocalizedStringKey
    let onBack: () -> Void

    var body: some View {
        HStack(spacing: PalmyTheme.Spacing.md) {
            Button(action: onBack) {
                PalmyIcon(.back, size: 24)
            }
            .frame(width: 44, height: 44)
            .accessibilityLabel("Back")
            Text(title)
                .font(PalmyFont.largeTitle)
                .foregroundStyle(PalmyTheme.fg)
            Spacer()
        }
        .padding(.horizontal, PalmyTheme.Spacing.lg)
        .padding(.top, PalmyTheme.Spacing.sm)
    }
}

/// Pushed "Account" screen — no account system yet, honest copy.
struct AccountView: View {
    let onBack: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            PushedHeader(title: "Account") { onBack() }
            VStack(spacing: PalmyTheme.Spacing.lg) {
                PalmyMascot(state: .sleepy, size: 120)
                Text("Accounts are coming soon. Everything stays on this iPhone for now.")
                    .font(PalmyFont.body)
                    .foregroundStyle(PalmyTheme.fg)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.horizontal, PalmyTheme.Spacing.lg)
        }
        .background(PalmyTheme.bg)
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
