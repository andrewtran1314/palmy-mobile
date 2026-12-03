import SwiftUI

/// Root screen header: Palmy avatar (drawer button) + title/date.
struct SectionHeader: View {
    let section: AppSection
    let onMenu: () -> Void

    var body: some View {
        HStack(spacing: PalmyTheme.Spacing.md) {
            Button(action: onMenu) {
                PalmyMascot(state: .idle, size: 36)
            }
            .frame(width: 44, height: 44)
            .accessibilityLabel("Open menu")
            if section == .today {
                Text(Date.now.formatted(.dateTime.weekday(.wide).month(.wide).day()))
                    .font(.system(size: 14))
                    .foregroundStyle(PalmyTheme.fgMuted)
            } else {
                Text(section.title)
                    .font(PalmyFont.largeTitle)
                    .foregroundStyle(PalmyTheme.fg)
            }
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
