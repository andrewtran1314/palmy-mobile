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
    @State private var editing: Reminder?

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
            .padding(.bottom, 140)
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
        #if DEBUG
        .onAppear {
            if ProcessInfo.processInfo.arguments.contains("-PalmyEditReminder"),
               editing == nil, let r = viewModel.reminders.first {
                editing = r
            }
        }
        .onChange(of: viewModel.reminders.count) { _, _ in
            if ProcessInfo.processInfo.arguments.contains("-PalmyEditReminder"),
               editing == nil, let r = viewModel.reminders.first {
                editing = r
            }
        }
        #endif
        .sheet(item: $editing) { r in
            ReminderEditSheet(
                reminder: r,
                onSave: { title, fireAt in
                    editing = nil
                    Task {
                        try? await viewModel.updateReminder(r, title: title, fireAt: fireAt)
                        await env.rescheduleNotifications()
                    }
                },
                onDelete: {
                    editing = nil
                    Task {
                        try? await viewModel.deleteReminder(r)
                        await env.rescheduleNotifications()
                    }
                })
            .presentationDetents([.large])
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
        return Button { editing = r } label: { row }
            .buttonStyle(.plain)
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

// MARK: - Edit sheet

/// Reminder edit: title, date/time, delete.
struct ReminderEditSheet: View {
    let reminder: Reminder
    let onSave: (String, Date) -> Void
    let onDelete: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var title: String
    @State private var date: Date

    init(reminder: Reminder, onSave: @escaping (String, Date) -> Void,
         onDelete: @escaping () -> Void) {
        self.reminder = reminder
        self.onSave = onSave
        self.onDelete = onDelete
        _title = State(initialValue: reminder.title)
        _date = State(initialValue: reminder.fireAt ?? Date())
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: PalmyTheme.Spacing.md) {
                TextField("Reminder", text: $title)
                    .font(PalmyFont.body)
                    .foregroundStyle(PalmyTheme.fg)
                    .padding(12)
                    .palmyCard()
                DatePicker("Date", selection: $date,
                           displayedComponents: .date)
                    .datePickerStyle(.graphical)
                    .tint(PalmyTheme.accent)
                    .labelsHidden()
                HStack {
                    Text("Time")
                        .font(PalmyFont.body)
                        .foregroundStyle(PalmyTheme.fg)
                    Spacer()
                    DatePicker("Time", selection: $date,
                               displayedComponents: .hourAndMinute)
                        .labelsHidden()
                        .tint(PalmyTheme.accent)
                }
                .frame(minHeight: 44)
                Spacer(minLength: 0)
                Button(role: .destructive, action: onDelete) {
                    Text("Delete reminder")
                        .font(PalmyFont.body.weight(.semibold))
                        .foregroundStyle(PalmyTheme.danger)
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
            }
            .padding(.horizontal, PalmyTheme.Spacing.lg)
            .padding(.top, PalmyTheme.Spacing.md)
            .padding(.bottom, PalmyTheme.Spacing.sm)
            .background(PalmyTheme.surface)
            .navigationTitle("Edit reminder")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.foregroundStyle(PalmyTheme.fg)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
                        onSave(t.isEmpty ? reminder.title : t, date)
                    }
                    .font(PalmyFont.body.weight(.semibold))
                    .foregroundStyle(PalmyTheme.accent)
                }
            }
        }
    }
}
