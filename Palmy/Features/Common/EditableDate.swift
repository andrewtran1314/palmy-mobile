import SwiftUI

/// Tappable "Fri, 11 Dec · 09:00 ▾" row that opens a date+time picker sheet.
struct EditableDateRow: View {
    @Binding var date: Date
    var label: LocalizedStringKey? = nil
    var earliest: Date? = nil
    @State private var editing = false

    var body: some View {
        Button { editing = true } label: {
            HStack(spacing: 8) {
                if let label {
                    Text(label)
                        .font(PalmyFont.body)
                        .foregroundStyle(PalmyTheme.fgMuted)
                }
                Text(date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated)
                    .hour().minute()) + " ▾")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(PalmyTheme.fg)
                    .tabular()
                Spacer(minLength: 0)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Change date and time")
        .sheet(isPresented: $editing) {
            DateTimeSheet(date: $date, earliest: earliest)
                .presentationDetents([.medium, .large])
        }
    }
}

/// Sheet with a graphical date+time picker and a Done button.
struct DateTimeSheet: View {
    @Binding var date: Date
    var title: LocalizedStringKey = "When"
    var doneLabel: LocalizedStringKey = "Done"
    var earliest: Date? = nil
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: PalmyTheme.Spacing.md) {
            Group {
                if let earliest {
                    DatePicker(title, selection: $date, in: earliest..., displayedComponents: [.date, .hourAndMinute])
                } else {
                    DatePicker(title, selection: $date, displayedComponents: [.date, .hourAndMinute])
                }
            }
            .datePickerStyle(.graphical)
            .tint(PalmyTheme.accent)
            .labelsHidden()
            .onAppear { if let earliest, date <= earliest { date = ReminderComposerViewModel.defaultDate(earliest) } }
            Button { dismiss() } label: {
                Text(doneLabel)
                    .font(PalmyFont.bvp(PalmyFont.BVP.bold, size: 17))
                    .foregroundStyle(PalmyTheme.onAccent)
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .background(PalmyTheme.accent, in: RoundedRectangle(cornerRadius: PalmyTheme.Radius.card))
            }
        }
        .padding(.horizontal, PalmyTheme.Spacing.lg)
        .padding(.vertical, PalmyTheme.Spacing.md)
        .background(PalmyTheme.surface)
    }
}
