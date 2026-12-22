import SwiftUI

/// Quick-pick times for "Remind me" — all in the device time zone,
/// injectable for tests.
enum RemindMePicks {
    /// Today 20:00; nil once it's past 19:30.
    static func tonight(now: Date, calendar: Calendar) -> Date? {
        guard let cutoff = calendar.date(
            bySettingHour: 19, minute: 30, second: 0, of: now) else { return nil }
        guard now < cutoff else { return nil }
        return calendar.date(bySettingHour: 20, minute: 0, second: 0, of: now)
    }

    /// Tomorrow 09:00.
    /// "Tomorrow morning" fires at the user's default reminder time
    /// (Settings › General, default 09:00).
    private static var reminderTime: (hour: Int, minute: Int) {
        let m = AppPrefs.reminderMinutes
        return (m / 60, m % 60)
    }

    static func tomorrowMorning(now: Date, calendar: Calendar) -> Date {
        let day = calendar.date(byAdding: .day, value: 1,
                                to: calendar.startOfDay(for: now)) ?? now
        let t = reminderTime
        return calendar.date(bySettingHour: t.hour, minute: t.minute, second: 0, of: day) ?? day
    }

    /// Next Monday 09:00 — always strictly after today.
    static func nextWeek(now: Date, calendar: Calendar) -> Date {
        var cal = calendar
        cal.firstWeekday = 2
        guard let tomorrow = calendar.date(
            byAdding: .day, value: 1, to: calendar.startOfDay(for: now)) else { return now }
        let t = reminderTime
        return cal.nextDate(after: tomorrow.addingTimeInterval(-1),
                            matching: DateComponents(hour: t.hour, minute: t.minute, weekday: 2),
                            matchingPolicy: .nextTime) ?? tomorrow
    }
}

/// "Remind me" sheet: quick picks + an inline custom date & time picker.
/// Replaces the old TimePickerSheet everywhere.
struct RemindMeSheet: View {
    var now: () -> Date = Date.init
    var calendar: Calendar = .current
    let onPick: (Date) -> Void
    /// Present in edit mode (shows "Remove reminder").
    var onRemove: (() -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @State private var custom = false
    @State private var detent: PresentationDetent = .medium
    @State private var date: Date

    init(initial: Date, now: @escaping () -> Date = Date.init,
         calendar: Calendar = .current,
         onPick: @escaping (Date) -> Void, onRemove: (() -> Void)? = nil) {
        self.now = now
        self.calendar = calendar
        self.onPick = onPick
        self.onRemove = onRemove
        _date = State(initialValue: initial > now() ? initial : ReminderComposerViewModel.defaultDate(now()))
    }

    var body: some View {
        VStack(spacing: 0) {
            Text("Remind me")
                .font(PalmyFont.headline)
                .foregroundStyle(PalmyTheme.fg)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, PalmyTheme.Spacing.md)
                .padding(.bottom, PalmyTheme.Spacing.sm)
            VStack(spacing: 0) {
                if let tonight = RemindMePicks.tonight(now: now(), calendar: calendar) {
                    pickRow("Tonight", time: tonight) {
                        choose(tonight)
                    }
                }
                pickRow("Tomorrow morning",
                        time: RemindMePicks.tomorrowMorning(now: now(), calendar: calendar)) {
                    choose(RemindMePicks.tomorrowMorning(now: now(), calendar: calendar))
                }
                pickRow("Next week",
                        time: RemindMePicks.nextWeek(now: now(), calendar: calendar),
                        weekday: true) {
                    choose(RemindMePicks.nextWeek(now: now(), calendar: calendar))
                }
                Button {
                    withAnimation(PalmyTheme.spring) { custom.toggle() }
                    detent = .large
                } label: {
                    HStack(spacing: 8) {
                        Text("Pick date & time")
                            .font(PalmyFont.body.weight(.semibold))
                            .foregroundStyle(PalmyTheme.fg)
                        Spacer()
                        PalmyIcon(.calendar, size: 16)
                            .foregroundStyle(PalmyTheme.fgMuted)
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Pick date and time")
            }
            .padding(.horizontal, 14)
            .background(PalmyTheme.surfaceRaised,
                        in: RoundedRectangle(cornerRadius: PalmyTheme.Radius.card))
            .overlay(RoundedRectangle(cornerRadius: PalmyTheme.Radius.card)
                .strokeBorder(PalmyTheme.border, lineWidth: 0.5))
            if custom {
                DatePicker("Remind at", selection: $date, in: now()...,
                           displayedComponents: [.date, .hourAndMinute])
                    .datePickerStyle(.graphical)
                    .tint(PalmyTheme.accent)
                    .labelsHidden()
                    .padding(.top, PalmyTheme.Spacing.sm)
                Button {
                    choose(date)
                } label: {
                    Text("Save")
                        .font(PalmyFont.bvp(PalmyFont.BVP.bold, size: 17))
                        .foregroundStyle(PalmyTheme.onAccent)
                        .frame(maxWidth: .infinity, minHeight: 52)
                        .background(PalmyTheme.accent,
                                    in: RoundedRectangle(cornerRadius: PalmyTheme.Radius.card))
                }
                .padding(.top, PalmyTheme.Spacing.sm)
                .disabled(date <= now())
                .accessibilityIdentifier("remindMeSave")
            }
            Spacer(minLength: 0)
            if let onRemove {
                Button(role: .destructive) {
                    onRemove()
                    dismiss()
                } label: {
                    Text("Remove reminder")
                        .font(PalmyFont.body.weight(.semibold))
                        .foregroundStyle(PalmyTheme.danger)
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.plain)
                .padding(.top, PalmyTheme.Spacing.sm)
            }
        }
        .padding(.horizontal, PalmyTheme.Spacing.lg)
        .padding(.bottom, PalmyTheme.Spacing.sm)
        .background(PalmyTheme.bg)
        .presentationDetents([.medium, .large], selection: $detent)
        .presentationBackground(PalmyTheme.bg)
    }

    private func choose(_ d: Date) {
        guard d > now() else { return }
        onPick(d)
        dismiss()
    }

    private func pickRow(_ label: LocalizedStringKey, time: Date,
                         weekday: Bool = false,
                         action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Text(label)
                    .font(PalmyFont.body.weight(.semibold))
                    .foregroundStyle(PalmyTheme.fg)
                Spacer()
                Text(weekday
                     ? time.formatted(.dateTime.weekday(.abbreviated).hour().minute())
                     : time.formatted(.dateTime.hour().minute()))
                    .font(PalmyFont.body)
                    .foregroundStyle(PalmyTheme.fgMuted)
                    .tabular()
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .overlay(alignment: .bottom) {
            Rectangle().fill(PalmyTheme.border).frame(height: 0.5)
        }
    }
}
