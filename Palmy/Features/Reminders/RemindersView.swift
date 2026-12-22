import SwiftUI
import PalmyCore
import UserNotifications

/// Reminders section: Overdue / Suggested / Upcoming grouped by day / Done.
struct RemindersView: View {
    @Environment(AppEnvironment.self) private var env
    let viewModel: RemindersViewModel
    let onBack: () -> Void
    let onOpenItem: (Item) -> Void
    var focusedReminder: Reminder? = nil
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @State private var showComposer = false
    @State private var showDone = false
    @State private var editing: Reminder?
    @State private var notificationStatus: UNAuthorizationStatus?
    @State private var saveFailed = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: PalmyTheme.Spacing.md) {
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
              TimelineView(.everyMinute) { _ in
              LazyVStack(alignment: .leading, spacing: 0) {
                permissionBanner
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
                            reminderRow(r, actions: .upcoming)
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
              }
            .padding(.horizontal, PalmyTheme.Spacing.lg)
            .padding(.bottom, 96)
            }
        }
        .background(PalmyTheme.bg)
        .onChange(of: focusedReminder?.id, initial: true) { _, id in if id != nil { editing = focusedReminder } }
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            notificationStatus = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        }
        .alert("Couldn't save the reminder", isPresented: $saveFailed) { Button("OK", role: .cancel) {} }
        .sheet(isPresented: $showComposer) {
            ReminderComposerView(
                onSave: { title, fireAt in
                    Task {
                        do {
                            try await viewModel.addReminder(title: title, fireAt: fireAt)
                            showComposer = false
                            await env.rescheduleNotifications()
                        } catch { saveFailed = true }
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
                initialDate: viewModel.fireDate(r), now: env.now,
                onSave: { title, fireAt in
                    Task {
                        do {
                            try await viewModel.updateReminder(r, title: title, fireAt: fireAt)
                            editing = nil
                            await env.rescheduleNotifications()
                        } catch { saveFailed = true }
                    }
                },
                onDelete: {
                    editing = nil
                    Task {
                        try? await viewModel.deleteReminder(r)
                        await env.rescheduleNotifications()
                    }
                }, onOpenItem: r.itemId.flatMap { viewModel.itemsById[$0] }.map { item in
                    { editing = nil; onOpenItem(item) }
                })
            .presentationDetents([.large])
        }
    }

    @ViewBuilder private var permissionBanner: some View {
        if notificationStatus == .denied || notificationStatus == .notDetermined {
            VStack(alignment: .leading, spacing: 4) {
                Text("Reminder notifications are off")
                    .font(PalmyFont.body.weight(.semibold))
                Text("Your reminders are saved here, but won’t alert you until notifications are enabled.")
                    .font(PalmyFont.footnote).foregroundStyle(PalmyTheme.fgMuted)
                Button(notificationStatus == .denied ? "Open Settings" : "Enable notifications") {
                    if notificationStatus == .denied, let url = URL(string: UIApplication.openSettingsURLString) {
                        openURL(url)
                    } else {
                        Task {
                            let center = UNUserNotificationCenter.current()
                            _ = try? await center.requestAuthorization(options: [.alert, .sound, .badge])
                            notificationStatus = await center.notificationSettings().authorizationStatus
                            await env.rescheduleNotifications()
                        }
                    }
                }
                .font(PalmyFont.body.weight(.semibold))
                .frame(minHeight: 44)
            }
            .foregroundStyle(PalmyTheme.fg)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .palmyCard()
            .padding(.top, 12)
        }
    }

    private func sectionHeader(_ title: Text, color: Color) -> some View {
        title
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(color)
            .padding(.top, 18).padding(.bottom, 10).padding(.leading, 4)
    }

    private enum RowActions { case overdue, suggested, upcoming, plain }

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
            Image(systemName: "chevron.right").font(.footnote).foregroundStyle(PalmyTheme.fgMuted)
        }
        return VStack(alignment: .leading, spacing: 6) {
            Button { editing = r } label: { row.frame(minHeight: 44).contentShape(Rectangle()) }
                .buttonStyle(.plain)
            switch actions {
            case .overdue, .upcoming:
                HStack(spacing: 8) {
                    miniButton("Done", fill: true) { Task {
                        try? await viewModel.markDone(r)
                        await env.rescheduleNotifications()
                    }}
                    if actions == .overdue {
                        miniButton("Snooze 1 hour") { Task {
                            try? await viewModel.snooze(r)
                            await env.rescheduleNotifications()
                        }}
                    }
                }
            case .suggested:
                HStack(spacing: 8) {
                    miniButton("Sounds good", fill: true) { Task {
                        try? await viewModel.acceptSuggested(r)
                        await env.rescheduleNotifications()
                    }}
                    miniButton("Dismiss") { Task { try? await viewModel.dismissSuggested(r) } }
                }
            case .plain:
                EmptyView()
            }
        }
        .padding(12)
        .palmyCard()
        .padding(.bottom, 8)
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
    let onOpenItem: (() -> Void)?
    let now: () -> Date
    @Environment(\.dismiss) private var dismiss
    @State private var title: String
    @State private var date: Date
    @State private var confirmDelete = false

    init(reminder: Reminder, initialDate: Date?, now: @escaping () -> Date, onSave: @escaping (String, Date) -> Void,
         onDelete: @escaping () -> Void, onOpenItem: (() -> Void)? = nil) {
        self.reminder = reminder
        self.onSave = onSave
        self.onDelete = onDelete
        self.onOpenItem = onOpenItem
        self.now = now
        _title = State(initialValue: reminder.title)
        let initial = initialDate ?? ReminderComposerViewModel.defaultDate(now())
        _date = State(initialValue: reminder.state == .done || initial > now() ? initial : ReminderComposerViewModel.defaultDate(now()))
    }

    var body: some View {
        NavigationStack {
            ScrollView {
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
                if reminder.state != .done, date <= now() {
                    Text("Choose a time in the future.").font(PalmyFont.footnote).foregroundStyle(PalmyTheme.danger)
                }
                if let onOpenItem {
                    Button("Open linked item", action: onOpenItem)
                        .frame(minHeight: 44)
                }
                Button(role: .destructive, action: { confirmDelete = true }) {
                    Text("Delete reminder")
                        .font(PalmyFont.body.weight(.semibold))
                        .foregroundStyle(PalmyTheme.danger)
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
              }
            }
            .padding(.horizontal, PalmyTheme.Spacing.lg)
            .padding(.top, PalmyTheme.Spacing.md)
            .padding(.bottom, PalmyTheme.Spacing.sm)
            .background(PalmyTheme.surface)
            .navigationTitle("Edit reminder")
            .navigationBarTitleDisplayMode(.inline)
            .confirmationDialog("Delete reminder?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete reminder", role: .destructive, action: onDelete)
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.foregroundStyle(PalmyTheme.fg)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
                        onSave(t, date)
                    }
                    .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || (reminder.state != .done && date <= now()))
                    .font(PalmyFont.body.weight(.semibold))
                    .foregroundStyle(PalmyTheme.accent)
                }
            }
        }
    }
}
