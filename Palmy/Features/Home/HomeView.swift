import SwiftUI
import PalmyCore

/// v7 Home tab: shared header (avatar → drawer, date, bell → Reminders) over
/// TodayView. The bottom tab bar lives in RootView.
struct HomeView: View {
    let todayVM: TodayViewModel
    let remindersVM: RemindersViewModel
    let onMenu: () -> Void
    /// Today's ask bar lands on the Library tab's search field.
    let onSearch: () -> Void
    let onBell: () -> Void
    let onAskContext: (String) -> Void
    let onOpenItem: (Item) -> Void
    /// Up-next renewal reminders have no item — focus them in Reminders.
    var onOpenReminder: (Reminder) -> Void = { _ in }
    /// Renewal reminders open the subscription's editor directly.
    var onOpenSubscription: (UUID) -> Void = { _ in }
    /// "See all in Library" row → switch to the Library tab.
    var onSeeAll: () -> Void = {}

    private var overdue: Int { remindersVM.overdue.count }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            MainTabHeader(overdue: overdue, onMenu: onMenu, onBell: onBell) {
                Text(todayVM.currentDate.formatted(.dateTime.weekday(.wide).month(.wide).day()))
                    .font(.system(size: 14))
                    .foregroundStyle(PalmyTheme.fgMuted)
            }
            TodayView(viewModel: todayVM,
                      onAsk: onSearch,
                      onAskContext: onAskContext,
                      onOpenItem: onOpenItem,
                      onOpenReminder: onOpenReminder,
                      onOpenSubscription: onOpenSubscription,
                      onSeeAll: onSeeAll)
        }
        .background(PalmyTheme.bg)
    }
}
