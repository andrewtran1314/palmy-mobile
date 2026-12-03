import SwiftUI
import PalmyCore

/// Reminders section: Overdue / Suggested / Upcoming grouped by day / Done.
struct RemindersView: View {
    @Environment(AppEnvironment.self) private var env
    let viewModel: RemindersViewModel
    let onMenu: () -> Void
    let onOpenItem: (Item) -> Void
    @State private var showComposer = false
    @State private var showDone = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: PalmyTheme.Spacing.md) {
                Button(action: onMenu) {
                    PalmyMascot(state: .idle, size: 36)
                }
                .frame(width: 44, height: 44)
                .accessibilityLabel("Open menu")
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("Reminders")
                        .font(PalmyFont.largeTitle)
                        .foregroundStyle(PalmyTheme.fg)
                    if !viewModel.isEmpty {
                        Text("\(viewModel.reminders.count)")
                            .font(PalmyFont.footnote)
                            .foregroundStyle(PalmyTheme.fgMuted)
                            .tabular()
                    }
                }
                Spacer()
                Button { showComposer = true } label: {
                    PalmyIcon(.add, size: 26)
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel("New reminder")
            }
            .padding(.horizontal, PalmyTheme.Spacing.lg)
            .padding(.top, PalmyTheme.Spacing.sm)
            ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if viewModel.isEmpty {
                    EmptyStateView(section: .reminders)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 60)
                } else {
                    if !viewModel.overdue.isEmpty {
                        sectionHeader(Text("Overdue"), color: PalmyTheme.danger)
                        ForEach(viewModel.overdue, id: \.id) { r in
                            reminderRow(r, actions: .overdue)
                        }
                    }
                    if !viewModel.suggested.isEmpty {
                        sectionHeader(Text("Suggested"), color: PalmyTheme.fg)
                        ForEach(viewModel.suggested, id: \.id) { r in
                            reminderRow(r, actions: .suggested)
                        }
                    }
                    ForEach(viewModel.upcomingGroups, id: \.day) { group in
                        sectionHeader(Text(viewModel.dayLabel(group.day)), color: PalmyTheme.fg)
                        ForEach(group.reminders, id: \.id) { r in
                            reminderRow(r, actions: .plain)
                        }
                    }
                    if !viewModel.doneReminders.isEmpty {
                        DisclosureGroup(isExpanded: $showDone) {
                            ForEach(viewModel.doneReminders, id: \.id) { r in
                                reminderRow(r, actions: .plain)
                                    .opacity(0.55)
                            }
                        } label: {
                            Text("Done")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(PalmyTheme.fg)
                        }
                        .tint(PalmyTheme.fgMuted)
                        .padding(.top, 18)
                        .padding(.leading, 4)
                    }
                }
            }
            .padding(.horizontal, PalmyTheme.Spacing.lg)
            .padding(.bottom, 88)
            }
        }
        .background(PalmyTheme.bg)
        .sheet(isPresented: $showComposer) {
            ReminderComposerView(
                onSave: { title, fireAt in
                    showComposer = false
                    Task {
                        try? await viewModel.addReminder(title: title, fireAt: fireAt)
                        await env.rescheduleNotifications()
                    }
                },
                onCancel: { showComposer = false })
            .presentationDetents([.medium, .large])
        }
    }

    private func sectionHeader(_ title: Text, color: Color) -> some View {
        title
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(color)
            .padding(.top, 18).padding(.bottom, 10).padding(.leading, 4)
    }

    private enum RowActions { case overdue, suggested, plain }

    private func reminderRow(_ r: Reminder, actions: RowActions) -> some View {
        let item = r.itemId.flatMap { viewModel.itemsById[$0] }
        let row = HStack(spacing: 12) {
            PalmyIcon(item.map { AskPalmyView.iconName($0.kind) } ?? .reminders, size: 20)
                .foregroundStyle(PalmyTheme.fgMuted)
            VStack(alignment: .leading, spacing: 2) {
                Text(r.title)
                    .font(.system(size: 16))
                    .foregroundStyle(PalmyTheme.fg)
                    .lineLimit(2)
                if let fire = viewModel.fireDate(r) {
                    Text(fire.formatted(.dateTime.hour().minute())
                         + " · " + fire.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated)))
                        .font(PalmyFont.footnote)
                        .foregroundStyle(PalmyTheme.fgMuted)
                        .tabular()
                }
            }
            Spacer(minLength: 4)
            switch actions {
            case .overdue:
                HStack(spacing: 8) {
                    miniButton("Done", fill: true) { Task {
                        try? await viewModel.markDone(r)
                        await env.rescheduleNotifications()
                    }}
                    miniButton("Snooze") { Task {
                        try? await viewModel.snooze(r)
                        await env.rescheduleNotifications()
                    }}
                }
            case .suggested:
                miniButton("Sounds good", fill: true) { Task {
                    try? await viewModel.acceptSuggested(r)
                    await env.rescheduleNotifications()
                }}
            case .plain:
                EmptyView()
            }
        }
        .padding(12)
        .palmyCard()
        .padding(.bottom, 8)
        return Group {
            if let item {
                Button { onOpenItem(item) } label: { row }
                    .buttonStyle(.plain)
            } else {
                row
            }
        }
    }

    private func miniButton(_ title: LocalizedStringKey, fill: Bool = false,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(fill ? PalmyTheme.onAccent : PalmyTheme.fg)
                .padding(.horizontal, 12).frame(height: 36)
                .background(fill ? AnyShapeStyle(PalmyTheme.accent) : AnyShapeStyle(.clear))
                .overlay(RoundedRectangle(cornerRadius: PalmyTheme.Radius.control)
                    .strokeBorder(fill ? .clear : PalmyTheme.border, lineWidth: 1))
                .clipShape(RoundedRectangle(cornerRadius: PalmyTheme.Radius.control))
                .padding(.vertical, 4)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
