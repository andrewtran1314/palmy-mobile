import SwiftUI
import PalmyCore

/// v6 Home: shared header (avatar → drawer, search, bell → Reminders) over two
/// swipeable underline tabs — "Today" and "All" (the embedded Library).
struct HomeView: View {
    @Environment(AppEnvironment.self) private var env
    let todayVM: TodayViewModel
    let libraryVM: LibraryViewModel
    let remindersVM: RemindersViewModel
    /// 0 = Today, 1 = All. Persisted in @SceneStorage by the caller.
    @Binding var tab: Int
    let onMenu: () -> Void
    /// Header search + Today's ask bar both land on the All tab's search field.
    let onSearch: () -> Void
    let onBell: () -> Void
    let onAskContext: (String) -> Void
    /// Library's last row asks a question in the Ask overlay.
    let onAskQuestion: (String) -> Void
    let onOpenItem: (Item) -> Void

    private var overdue: Int { remindersVM.overdue.count }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            tabs
            TabView(selection: $tab) {
                TodayView(viewModel: todayVM,
                          onAsk: onSearch,
                          onAskContext: onAskContext,
                          onOpenItem: onOpenItem)
                    .tag(0)
                LibraryView(viewModel: libraryVM,
                            embedded: true,
                            onOpenItem: onOpenItem,
                            onAsk: onAskQuestion)
                    .tag(1)
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
        }
        .background(PalmyTheme.bg)
    }

    private var header: some View {
        HStack(spacing: PalmyTheme.Spacing.md) {
            Button(action: onMenu) {
                PalmyMascot(state: env.mascotCelebrating ? .happy : .idle, size: 36)
            }
            .frame(width: 44, height: 44)
            .accessibilityLabel("Open menu")
            Text(todayVM.currentDate.formatted(.dateTime.weekday(.wide).month(.wide).day()))
                .font(.system(size: 14))
                .foregroundStyle(PalmyTheme.fgMuted)
            Spacer()
            Button(action: onSearch) {
                PalmyIcon(.search, size: 22)
            }
            .frame(width: 44, height: 44)
            .accessibilityLabel("Search")
            Button(action: onBell) {
                PalmyIcon(.bell, size: 24)
                    .overlay(alignment: .topTrailing) {
                        if overdue > 0 {
                            Circle()
                                .fill(PalmyTheme.danger)
                                .frame(width: 8, height: 8)
                                .offset(x: 2, y: -2)
                        }
                    }
            }
            .frame(width: 44, height: 44)
            .accessibilityLabel(overdue > 0
                                ? Text("Reminders, \(overdue) overdue")
                                : Text("Reminders"))
            .accessibilityIdentifier("homeBell")
        }
        .padding(.horizontal, PalmyTheme.Spacing.lg)
        .padding(.top, PalmyTheme.Spacing.sm)
    }

    private var tabs: some View {
        HStack(spacing: PalmyTheme.Spacing.lg) {
            tabButton("Today", index: 0)
            tabButton("All", index: 1)
            Spacer()
        }
        .padding(.horizontal, PalmyTheme.Spacing.lg)
        .padding(.top, PalmyTheme.Spacing.sm)
    }

    private func tabButton(_ title: LocalizedStringKey, index: Int) -> some View {
        Button {
            withAnimation(.easeOut(duration: 0.2)) { tab = index }
        } label: {
            Text(title)
                .font(.system(size: 17, weight: tab == index ? .semibold : .regular))
                .foregroundStyle(tab == index ? PalmyTheme.fg : PalmyTheme.fgMuted)
                .frame(height: 36)
                .overlay(alignment: .bottom) {
                    Rectangle()
                        .fill(tab == index ? PalmyTheme.accent : .clear)
                        .frame(height: 2)
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(tab == index ? .isSelected : [])
    }
}
