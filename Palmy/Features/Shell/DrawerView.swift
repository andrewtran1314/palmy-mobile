import SwiftUI

/// Hidden drawer — 300pt, opened from the Palmy avatar or a left-edge drag.
/// Mirrors docs/design/mockups/v3-pocket.html "Drawer open" frame.
struct DrawerView: View {
    let selected: AppSection
    let counts: [AppSection: Int]
    let onSelect: (AppSection) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                PalmyMascot(state: .idle, size: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Palmy")
                        .font(PalmyFont.bvp(PalmyFont.BVP.bold, size: 20))
                        .foregroundStyle(PalmyTheme.fg)
                    Text(Date.now.formatted(.dateTime.weekday(.wide).month(.wide).day()))
                        .font(PalmyFont.footnote)
                        .foregroundStyle(PalmyTheme.fgMuted)
                }
            }
            .padding(.horizontal, PalmyTheme.Spacing.md)
            .padding(.top, 10)
            .padding(.bottom, PalmyTheme.Spacing.lg)

            ForEach(AppSection.drawerRows) { section in
                row(section)
            }

            Spacer(minLength: 0)

            VStack(spacing: 0) {
                ForEach(AppSection.drawerFooter) { section in
                    row(section)
                }
            }
            .padding(.top, PalmyTheme.Spacing.sm)
            .overlay(alignment: .top) {
                Rectangle().fill(PalmyTheme.border).frame(height: 0.5)
            }
            .padding(.bottom, 20)
        }
        .padding(.horizontal, PalmyTheme.Spacing.md)
        .frame(width: 300)
        .frame(maxHeight: .infinity)
        .background(PalmyTheme.surface)
        .overlay(alignment: .trailing) {
            Rectangle().fill(PalmyTheme.border).frame(width: 0.5)
        }
        .ignoresSafeArea(edges: .bottom)
        .padding(.top, 0)
    }

    private func row(_ section: AppSection) -> some View {
        let isSel = section == selected
        return Button { onSelect(section) } label: {
            HStack(spacing: PalmyTheme.Spacing.md) {
                PalmyIcon(section.icon, selected: isSel, size: 24)
                Text(section.title)
                    .font(.system(size: 17, weight: isSel ? .semibold : .regular))
                    .foregroundStyle(PalmyTheme.fg)
                Spacer(minLength: 0)
                if section == .meetings {
                    Text("Soon")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(PalmyTheme.fg)
                        .padding(.horizontal, 8).padding(.vertical, 2)
                        .background(PalmyTheme.accentSoft, in: RoundedRectangle(cornerRadius: 8))
                } else if let count = counts[section], count > 0 {
                    Text("\(count)")
                        .font(PalmyFont.footnote)
                        .foregroundStyle(PalmyTheme.fgMuted)
                        .tabular()
                }
            }
            .padding(.horizontal, PalmyTheme.Spacing.md)
            .frame(height: 52)
            .background(isSel ? PalmyTheme.accentSoft : .clear,
                        in: RoundedRectangle(cornerRadius: PalmyTheme.Radius.card))
            .contentShape(RoundedRectangle(cornerRadius: PalmyTheme.Radius.card))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(section.title))
    }
}
