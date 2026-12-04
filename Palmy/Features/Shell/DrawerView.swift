import SwiftUI

/// Account drawer — 300pt, opened from the Palmy avatar or a left-edge drag.
/// Avatar + on-device line, AI usage, Refer a friend, Settings, Account.
struct DrawerView: View {
    let readsToday: Int
    let dailyCap: Int
    let onNavigate: (RootView.PushedScreen) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                PalmyMascot(state: .idle, size: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text("You")
                        .font(PalmyFont.bvp(PalmyFont.BVP.bold, size: 20))
                        .foregroundStyle(PalmyTheme.fg)
                    Text("Stored on this iPhone")
                        .font(PalmyFont.footnote)
                        .foregroundStyle(PalmyTheme.fgMuted)
                }
            }
            .padding(.horizontal, PalmyTheme.Spacing.md)
            .padding(.top, 10)
            .padding(.bottom, PalmyTheme.Spacing.lg)

            usage

            Spacer(minLength: 0)

            VStack(spacing: 0) {
                ShareLink(item: "I keep my bills, tickets and notes in Palmy.") {
                    rowLabel(.share, title: "Refer a friend")
                }
                .buttonStyle(.plain)
                .frame(minHeight: 52)
            }
            .padding(.top, PalmyTheme.Spacing.sm)
            .overlay(alignment: .top) {
                Rectangle().fill(PalmyTheme.border).frame(height: 0.5)
            }

            VStack(spacing: 0) {
                row(.settings, icon: .settings, title: "Settings")
                row(.account, icon: .user, title: "Account")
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

    /// "AI reads today" — real extraction-run count from AIJobQueue.
    private var usage: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("AI reads today")
                    .font(PalmyFont.footnote)
                    .foregroundStyle(PalmyTheme.fg)
                Spacer()
                Text("\(readsToday) of \(dailyCap)")
                    .font(PalmyFont.footnote)
                    .foregroundStyle(PalmyTheme.fgMuted)
                    .tabular()
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(PalmyTheme.border)
                    Capsule().fill(PalmyTheme.accent)
                        .frame(width: geo.size.width * min(1, CGFloat(readsToday) / CGFloat(max(1, dailyCap))))
                }
            }
            .frame(height: 4)
        }
        .padding(.horizontal, PalmyTheme.Spacing.md)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text("AI reads today, \(readsToday) of \(dailyCap)"))
    }

    private func row(_ screen: RootView.PushedScreen, icon: PalmyIconName,
                     title: LocalizedStringKey) -> some View {
        Button { onNavigate(screen) } label: {
            rowLabel(icon, title: title)
        }
        .buttonStyle(.plain)
    }

    private func rowLabel(_ icon: PalmyIconName, title: LocalizedStringKey) -> some View {
        HStack(spacing: PalmyTheme.Spacing.md) {
            PalmyIcon(icon, size: 24)
            Text(title)
                .font(.system(size: 17))
                .foregroundStyle(PalmyTheme.fg)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, PalmyTheme.Spacing.md)
        .frame(height: 52)
        .contentShape(Rectangle())
    }
}
