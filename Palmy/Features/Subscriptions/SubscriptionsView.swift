import SwiftUI
import PalmyCore

/// Tracked recurring charges: totals header, Renewing soon / Active / Trials /
/// Cancelled sections, add/edit form, swipe actions.
struct SubscriptionsView: View {
    @Environment(AppEnvironment.self) private var env
    let onBack: () -> Void

    @State private var subs: [Subscription] = []
    @State private var editing: Subscription?
    @State private var adding = false
    @State private var showCancelled = false

    var body: some View {
        VStack(spacing: 0) {
            header
            totalsLine
            if subs.isEmpty {
                Spacer()
                VStack(spacing: PalmyTheme.Spacing.md) {
                    PalmyMascot(state: .idle, size: 88)
                    Text("Add the services you pay for — Palmy reminds you before they renew.")
                        .font(PalmyFont.body)
                        .foregroundStyle(PalmyTheme.fgMuted)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 40)
                }
                Spacer()
            } else {
                List {
                    if !renewingSoon.isEmpty {
                        Section {
                            ForEach(renewingSoon) { subRow($0) }
                        } header: { sectionLabel("Renewing soon", accent: true) }
                    }
                    if !trials.isEmpty {
                        Section {
                            ForEach(trials) { subRow($0) }
                        } header: { sectionLabel("Trials") }
                    }
                    if !active.isEmpty {
                        Section {
                            ForEach(active) { subRow($0) }
                        } header: { sectionLabel("Active") }
                    }
                    if !cancelled.isEmpty {
                        Section {
                            if showCancelled {
                                ForEach(cancelled) { subRow($0) }
                            }
                        } header: {
                            Button { showCancelled.toggle() } label: {
                                HStack {
                                    Text("Cancelled")
                                        .font(PalmyFont.caption)
                                        .foregroundStyle(PalmyTheme.fgMuted)
                                    Image(systemName: showCancelled ? "chevron.up" : "chevron.down")
                                        .font(.system(size: 10))
                                        .foregroundStyle(PalmyTheme.fgMuted)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .listStyle(.insetGrouped)
                .scrollContentBackground(.hidden)
            }
        }
        .background(PalmyTheme.bg)
        .onAppear(perform: reload)
        .sheet(isPresented: $adding) {
            SubscriptionForm(existing: nil, defaultCurrency: defaultCurrency) { sub in
                save(sub)
            }
        }
        .sheet(item: $editing) { sub in
            SubscriptionForm(existing: sub, defaultCurrency: defaultCurrency,
                             onSave: { save($0) },
                             onToggleStatus: { s in
                var t = s
                t.status = t.status == .cancelled ? .active : .cancelled
                save(t)
            }, onDelete: { deleteSub($0) })
        }
    }

    private var header: some View {
        HStack(spacing: PalmyTheme.Spacing.md) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("Renewals")
                        .font(PalmyFont.largeTitle)
                        .foregroundStyle(PalmyTheme.fg)
                    if !subs.isEmpty {
                        Text("\(subs.filter { $0.status == .active }.count)")
                            .font(PalmyFont.footnote)
                            .foregroundStyle(PalmyTheme.fgMuted)
                            .tabular()
                    }
                }
                Text("Services you pay for")
                    .font(PalmyFont.footnote)
                    .foregroundStyle(PalmyTheme.fgMuted)
                    .lineLimit(1)
            }
            Spacer()
            Button { adding = true } label: { PalmyIcon(.add, size: 26).frame(width: 44, height: 44) }
                .accessibilityLabel("Add renewal")
        }
        .padding(.horizontal, PalmyTheme.Spacing.lg)
        .padding(.top, PalmyTheme.Spacing.sm)
    }

    /// "≈ 1.250.000 ₫ / month · 15.000.000 ₫ / year" per currency.
    private var totalsLine: some View {
        let totals = SubscriptionLogic.totals(subs)
        return Group {
            if !totals.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(totals.enumerated()), id: \.offset) { _, t in
                        Text("≈ \(money(t.monthly, t.currency)) \(String(localized: "/ month")) · \(money(t.yearly, t.currency)) \(String(localized: "/ year"))")
                            .font(PalmyFont.footnote)
                            .foregroundStyle(PalmyTheme.fgMuted)
                            .tabular()
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, PalmyTheme.Spacing.lg)
                .padding(.top, 4)
            }
        }
    }

    private func sectionLabel(_ title: LocalizedStringKey, accent: Bool = false) -> some View {
        Text(title)
            .font(PalmyFont.caption)
            .foregroundStyle(accent ? PalmyTheme.accent : PalmyTheme.fgMuted)
            .textCase(nil)
    }

    private var renewingSoon: [Subscription] {
        let limit = env.now().addingTimeInterval(7 * 86400)
        return subs.filter { $0.status == .active && $0.nextRenewal <= limit && $0.trialEndsAt == nil }
    }
    private var trials: [Subscription] {
        subs.filter { $0.status == .active && $0.trialEndsAt != nil && $0.trialEndsAt! > env.now() }
    }
    private var active: [Subscription] {
        let limit = env.now().addingTimeInterval(7 * 86400)
        return subs.filter { $0.status == .active && $0.nextRenewal > limit && $0.trialEndsAt == nil }
    }
    private var cancelled: [Subscription] {
        subs.filter { $0.status == .cancelled }
    }

    /// Initial tile + name + price/cycle + next date.
    private func subRow(_ s: Subscription) -> some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 10).fill(PalmyTheme.accentSoft)
                Text(String(s.name.prefix(1)).uppercased())
                    .font(PalmyFont.bvp(PalmyFont.BVP.bold, size: 18))
                    .foregroundStyle(PalmyTheme.accent)
            }
            .frame(width: 40, height: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text(s.name)
                    .font(PalmyFont.body.weight(.semibold))
                    .foregroundStyle(PalmyTheme.fg)
                    .lineLimit(1)
                Text("\(money(Decimal(string: s.amount) ?? 0, s.currency)) · \(cycleLabel(s))")
                    .font(PalmyFont.footnote)
                    .foregroundStyle(PalmyTheme.fgMuted)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                if s.trialEndsAt != nil && s.trialEndsAt! > env.now() {
                    Text(String(localized: "trial ends ") + s.trialEndsAt!.formatted(.dateTime.day().month(.abbreviated)))
                        .font(PalmyFont.footnote)
                        .foregroundStyle(PalmyTheme.accent)
                }
                Text(s.nextRenewal.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated)))
                    .font(PalmyFont.footnote)
                    .foregroundStyle(PalmyTheme.fgMuted)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { editing = s }
        .contextMenu {
            Button { editing = s } label: { Label("Edit", systemImage: "pencil") }
            if s.status == .cancelled {
                Button { reactivateSub(s) } label: { Label("Reactivate", systemImage: "arrow.uturn.backward.circle") }
            } else {
                Button { cancelSub(s) } label: { Label("Mark cancelled", systemImage: "xmark.circle") }
            }
            Button(role: .destructive) { deleteSub(s) } label: { Label("Delete", systemImage: "trash") }
        }
        .swipeActions(edge: .trailing) {
            Button(role: .destructive) { deleteSub(s) } label: { Label("Delete", systemImage: "trash") }
            Button { cancelSub(s) } label: { Label("Mark cancelled", systemImage: "xmark.circle") }
                .tint(PalmyTheme.fgMuted)
        }
        .swipeActions(edge: .leading) {
            Button { editing = s } label: { Label("Edit", systemImage: "pencil") }
                .tint(PalmyTheme.accent)
        }
    }

    private func cycleLabel(_ s: Subscription) -> String {
        let n = s.intervalCount
        switch s.cycle {
        case .week: return n > 1 ? String(localized: "\(n) weeks") : String(localized: "week")
        case .month: return n > 1 ? String(localized: "\(n) months") : String(localized: "month")
        case .year: return n > 1 ? String(localized: "\(n) years") : String(localized: "year")
        case .custom: return n > 1 ? String(localized: "\(n) months") : String(localized: "month")
        }
    }

    private var defaultCurrency: String {
        Locale.current.currency?.identifier ?? "USD"
    }

    /// Locale-aware currency: "260.000 ₫" in vi, "₫260,000" in en.
    private func money(_ d: Decimal, _ currency: String) -> String {
        d.formatted(.currency(code: currency)
            .precision(.fractionLength(0...2)))
    }

    private func reload() {
        subs = (try? env.repo.subscriptions()) ?? []
    }

    private func save(_ s: Subscription) {
        var sub = s
        sub.updatedAt = env.now()
        try? env.repo.save(sub)
        try? env.repo.syncSubscriptionReminders(now: env.now(), deviceId: env.deviceId)
        Task { await env.rescheduleNotifications() }
        reload()
    }

    private func cancelSub(_ s: Subscription) {
        var sub = s
        sub.status = .cancelled
        save(sub)
    }

    private func reactivateSub(_ s: Subscription) {
        var sub = s
        sub.status = .active
        save(sub)
    }

    private func deleteSub(_ s: Subscription) {
        try? env.repo.softDeleteSubscription(id: s.id, now: env.now())
        Task { await env.rescheduleNotifications() }
        reload()
    }
}

/// Native-picker add/edit form.
struct SubscriptionForm: View {
    let existing: Subscription?
    let defaultCurrency: String
    let onSave: (Subscription) -> Void
    var onToggleStatus: ((Subscription) -> Void)? = nil
    var onDelete: ((Subscription) -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @Environment(AppEnvironment.self) private var env
    @State private var confirmDelete = false

    @State private var name = ""
    @State private var amount = ""
    @State private var currency = "USD"
    @State private var cycle: SubscriptionCycle = .month
    @State private var intervalCount = 1
    @State private var nextRenewal = Date()
    @State private var hasTrial = false
    @State private var trialEndsAt = Date()
    @State private var remindDays = 3
    @State private var remindHour = 9
    @State private var notes = ""

    private static let currencies = ["USD", "EUR", "VND", "BRL", "GBP", "JPY"]

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name", text: $name)
                    TextField("Amount", text: $amount)
                        .keyboardType(.decimalPad)
                    Picker("Currency", selection: $currency) {
                        ForEach(Self.currencies + (Self.currencies.contains(currency) ? [] : [currency]), id: \.self) {
                            Text($0)
                        }
                    }
                    Picker("Cycle", selection: $cycle) {
                        Text("Week").tag(SubscriptionCycle.week)
                        Text("Month").tag(SubscriptionCycle.month)
                        Text("Year").tag(SubscriptionCycle.year)
                    }
                    Stepper(String(localized: "Every ") + "\(intervalCount)",
                            value: $intervalCount, in: 1...12)
                    DatePicker("Next renewal", selection: $nextRenewal, displayedComponents: .date)
                    Toggle("Free trial", isOn: $hasTrial)
                    if hasTrial {
                        DatePicker("Trial ends", selection: $trialEndsAt, displayedComponents: .date)
                    }
                    Picker("Remind", selection: $remindDays) {
                        Text("1 day before").tag(1)
                        Text("3 days before").tag(3)
                        Text("7 days before").tag(7)
                    }
                    Stepper(String(localized: "At ") + String(format: "%02d:00", remindHour),
                            value: $remindHour, in: 0...23)
                    TextField("Notes", text: $notes, axis: .vertical)
                }
                if let e = existing {
                    Section {
                        Button(e.status == .cancelled ? String(localized: "Reactivate") : String(localized: "Mark cancelled")) {
                            onToggleStatus?(e)
                            dismiss()
                        }
                        Button(role: .destructive) {
                            confirmDelete = true
                        } label: { Text("Delete renewal") }
                    }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .dismissKeyboardOnTap()
            .navigationTitle(existing == nil ? "Add renewal" : "Edit renewal")
            .confirmationDialog("Delete this renewal?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete renewal", role: .destructive) {
                    if let e = existing { onDelete?(e) }
                    dismiss()
                }
                Button("Cancel", role: .cancel) {}
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                        .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty
                                  || amount.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
        .onAppear {
            if let e = existing {
                name = e.name; amount = e.amount; currency = e.currency
                cycle = e.cycle; intervalCount = e.intervalCount
                nextRenewal = e.nextRenewal
                hasTrial = e.trialEndsAt != nil
                trialEndsAt = e.trialEndsAt ?? Date()
                remindDays = e.remindDaysBefore; remindHour = e.remindHour
                notes = e.notes
            } else {
                currency = defaultCurrency
                remindDays = AppPrefs.renewalRemindDays
            }
        }
    }

    private func save() {
        let now = env.now()
        var s = existing ?? Subscription(
            id: UUID(), createdAt: now, updatedAt: now, deletedAt: nil,
            deviceId: env.deviceId, name: "", amount: "", currency: currency,
            cycle: cycle, nextRenewal: nextRenewal)
        s.name = name.trimmingCharacters(in: .whitespaces)
        s.amount = amount.trimmingCharacters(in: .whitespaces)
        s.currency = currency
        s.cycle = cycle
        s.intervalCount = intervalCount
        s.nextRenewal = nextRenewal
        s.trialEndsAt = hasTrial ? trialEndsAt : nil
        s.remindDaysBefore = remindDays
        s.remindHour = remindHour
        s.notes = notes
        // anchor = day of nextRenewal for monthly cycles
        s.anchorDay = Calendar.current.component(.day, from: nextRenewal)
        onSave(s)
        dismiss()
    }
}
