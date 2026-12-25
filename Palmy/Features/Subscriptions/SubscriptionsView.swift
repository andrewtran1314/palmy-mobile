import SwiftUI
import PalmyCore

/// Tracked recurring charges: totals header, Renewing soon / Active / Trials /
/// Cancelled sections, add/edit form, swipe actions.
struct SubscriptionsView: View {
    @Environment(AppEnvironment.self) private var env
    let onBack: () -> Void
    /// Opened with a renewal to focus — its editor pops once loaded.
    var focusId: UUID? = nil

    @State private var subs: [Subscription] = []
    @State private var editing: Subscription?
    @State private var viewing: Subscription?
    @State private var adding = false
    @State private var showCancelled = false

    var body: some View {
        VStack(spacing: 0) {
            header
            dashboard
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
        .onAppear {
            reload()
            if let focusId, let sub = subs.first(where: { $0.id == focusId }) {
                viewing = sub
            }
        }
        .task { await env.refreshFxIfNeeded() }
        .sheet(isPresented: $adding) {
            AddSubscriptionSheet(defaultCurrency: AppPrefs.displayCurrency,
                                 onSave: { save($0) })
        }
        .sheet(item: $viewing) { sub in
            SubscriptionDetailView(sub: sub,
                                   onEdit: { viewing = nil; editing = $0 },
                                   onToggleStatus: { s in
                var t = s
                t.status = t.status == .cancelled ? .active : .cancelled
                save(t)
            }, onDelete: { deleteSub($0) })
        }
        .sheet(item: $editing) { sub in
            SubscriptionForm(existing: sub, defaultCurrency: AppPrefs.displayCurrency,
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
                Text("Palmy reminds you before each charge")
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

    /// Spend overview card: this month / year / next 30 days, a 12-month
    /// projection chart, and the per-category breakdown — the answer to
    /// "how much do I pay, and what will it cost me".
    @ViewBuilder
    private var dashboard: some View {
        let active = subs.filter { $0.status == .active }
        if !active.isEmpty {
            let currency = AppPrefs.displayCurrency
            let f = SubscriptionLogic.forecast(subs, currency: currency,
                                               now: env.now(), rates: env.fxRates)

            VStack(alignment: .leading, spacing: PalmyTheme.Spacing.lg) {
                HStack(spacing: 0) {
                    statCell("This month", f.thisMonth, currency)
                    statCell("This year", f.thisYear, currency)
                    statCell("Next 30 days", f.next30Days, currency)
                }

                monthChart(f.monthly, currency: currency)

                if !f.categories.isEmpty {
                    Divider().overlay(PalmyTheme.border)
                    VStack(spacing: PalmyTheme.Spacing.sm) {
                        ForEach(f.categories, id: \.category) { c in
                            HStack(spacing: PalmyTheme.Spacing.sm) {
                                Image(systemName: c.category.symbol)
                                    .font(.system(size: 13))
                                    .foregroundStyle(PalmyTheme.fgMuted)
                                    .frame(width: 20)
                                Text(c.category.label)
                                    .font(PalmyFont.footnote)
                                    .foregroundStyle(PalmyTheme.fg)
                                Spacer()
                                Text(money(c.monthly, currency) + String(localized: "/mo"))
                                    .font(PalmyFont.footnote)
                                    .foregroundStyle(PalmyTheme.fgMuted)
                                    .tabular()
                            }
                        }
                    }
                }

                if !f.missingCurrencies.isEmpty {
                    Text("+ \(f.missingCurrencies.count) \(f.missingCurrencies.count == 1 ? "currency" : "currencies") without rates not included")
                        .font(PalmyFont.caption)
                        .foregroundStyle(PalmyTheme.fgMuted)
                }
            }
            .padding(PalmyTheme.Spacing.lg)
            .palmyCard()
            .padding(.horizontal, PalmyTheme.Spacing.lg)
            .padding(.top, PalmyTheme.Spacing.sm)
        }
    }

    private func statCell(_ label: LocalizedStringKey, _ amount: Decimal,
                          _ currency: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(PalmyFont.caption)
                .foregroundStyle(PalmyTheme.fgMuted)
            Text(money(amount, currency))
                .font(PalmyFont.bvp(PalmyFont.BVP.semibold, size: 17))
                .foregroundStyle(PalmyTheme.fg)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .tabular()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Which bar the user is inspecting — nil shows the plain outlook row.
    @State private var selectedBar: Int? = nil

    /// Twelve rounded bars — tap one to see its month/year and amount.
    private func monthChart(_ monthly: [Decimal], currency: String) -> some View {
        let maxV = monthly.max() ?? 0
        let cal = Calendar.current
        let now = env.now()
        let startMonth = cal.component(.month, from: now) - 1
        return VStack(alignment: .leading, spacing: PalmyTheme.Spacing.xs) {
            HStack(alignment: .bottom, spacing: 4) {
                ForEach(0..<12, id: \.self) { i in
                    VStack(spacing: 3) {
                        RoundedRectangle(cornerRadius: 3)
                            .fill(i == selectedBar || (selectedBar == nil && i == 0)
                                  ? PalmyTheme.accent : PalmyTheme.accentSoft)
                            .frame(height: max(4, 44 * barFraction(monthly[i], max: maxV)))
                        Text("\((startMonth + i) % 12 + 1)")
                            .font(PalmyFont.caption)
                            .foregroundStyle(i == selectedBar || (selectedBar == nil && i == 0)
                                             ? PalmyTheme.fg : PalmyTheme.fgMuted)
                    }
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        selectedBar = selectedBar == i ? nil : i
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(
                        cal.date(byAdding: .month, value: i, to: now)?
                            .formatted(.dateTime.month(.wide).year()) ?? "")
                    .accessibilityValue(money(monthly[i], currency))
                }
            }
            .frame(height: 64, alignment: .bottom)
            HStack {
                if let i = selectedBar,
                   let date = cal.date(byAdding: .month, value: i, to: now) {
                    Text(date.formatted(.dateTime.month(.abbreviated).year()))
                        .font(PalmyFont.caption)
                        .foregroundStyle(PalmyTheme.fg)
                    Spacer()
                    Text(money(monthly[i], currency))
                        .font(PalmyFont.caption)
                        .foregroundStyle(PalmyTheme.fg)
                        .tabular()
                } else {
                    Text("12-month outlook")
                        .font(PalmyFont.caption)
                        .foregroundStyle(PalmyTheme.fgMuted)
                    Spacer()
                    if maxV > 0 {
                        Text("peak \(money(maxV, currency))")
                            .font(PalmyFont.caption)
                            .foregroundStyle(PalmyTheme.fgMuted)
                            .tabular()
                    }
                }
            }
        }
    }

    private func barFraction(_ v: Decimal, max: Decimal) -> CGFloat {
        guard max > 0 else { return 0 }
        return CGFloat(truncating: (v / max) as NSNumber)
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
            trailingChip(s)
        }
        .contentShape(Rectangle())
        .onTapGesture { viewing = s }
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
            if s.status == .cancelled {
                Button { reactivateSub(s) } label: { Label("Reactivate", systemImage: "arrow.uturn.backward.circle") }
                    .tint(PalmyTheme.fgMuted)
            } else {
                Button { cancelSub(s) } label: { Label("Mark cancelled", systemImage: "xmark.circle") }
                    .tint(PalmyTheme.fgMuted)
            }
        }
        .swipeActions(edge: .leading) {
            Button { editing = s } label: { Label("Edit", systemImage: "pencil") }
                .tint(PalmyTheme.accent)
        }
    }

    /// Right-hand pill: active trial → "trial ends Mon 5"; renewal ≤7d →
    /// accent "in 4d"; later → muted "in 23d". Cancelled → dimmed label.
    private func trailingChip(_ s: Subscription) -> some View {
        let cal = Calendar.current
        let days = cal.dateComponents([.day],
            from: cal.startOfDay(for: env.now()),
            to: cal.startOfDay(for: s.nextRenewal)).day ?? 0
        let trialActive = s.trialEndsAt.map { $0 > env.now() } ?? false
        let label: String
        let urgent: Bool
        if s.status == .cancelled {
            label = String(localized: "cancelled")
            urgent = false
        } else if trialActive {
            label = String(localized: "trial ends ")
                + s.trialEndsAt!.formatted(.dateTime.day().month(.abbreviated))
            urgent = true
        } else {
            label = String(localized: "in \(days)d")
            urgent = days <= 7
        }
        return Text(label)
            .font(PalmyFont.footnote.weight(.semibold))
            .foregroundStyle(urgent ? PalmyTheme.accent : PalmyTheme.fgMuted)
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(urgent ? PalmyTheme.accentSoft : PalmyTheme.surface,
                        in: Capsule())
            .overlay(Capsule().strokeBorder(urgent ? .clear : PalmyTheme.border,
                                            lineWidth: 0.5))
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

/// Read-only renewal view: details + countdown, Edit as its own action.
private struct SubscriptionDetailView: View {
    let sub: Subscription
    let onEdit: (Subscription) -> Void
    let onToggleStatus: (Subscription) -> Void
    let onDelete: (Subscription) -> Void
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    @State private var confirmDelete = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: PalmyTheme.Spacing.lg) {
                    HStack(spacing: 12) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 12).fill(PalmyTheme.accentSoft)
                            Text(String(sub.name.prefix(1)).uppercased())
                                .font(PalmyFont.bvp(PalmyFont.BVP.bold, size: 22))
                                .foregroundStyle(PalmyTheme.accent)
                        }
                        .frame(width: 48, height: 48)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(money).font(PalmyFont.headline).foregroundStyle(PalmyTheme.fg)
                            Text("every \(cycleLabel)").font(PalmyFont.footnote)
                                .foregroundStyle(PalmyTheme.fgMuted)
                        }
                        Spacer()
                        countdownChip
                    }
                    .padding(PalmyTheme.Spacing.lg)
                    .palmyCard()

                    VStack(spacing: 0) {
                        row("Next renewal", sub.nextRenewal.formatted(date: .abbreviated, time: .omitted))
                        if let trial = sub.trialEndsAt {
                            row("Trial ends", trial.formatted(date: .abbreviated, time: .omitted))
                        }
                        row("Reminder", "\(sub.remindDaysBefore)d before · \(String(format: "%02d:00", sub.remindHour))")
                        if !sub.notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            row("Notes", sub.notes)
                        }
                        row("Status", sub.status == .cancelled
                            ? String(localized: "Cancelled") : String(localized: "Active"))
                    }
                    .palmyCard()

                    Button {
                        dismiss()
                        onEdit(sub)
                    } label: {
                        Text("Edit")
                            .font(PalmyFont.body.weight(.semibold))
                            .frame(maxWidth: .infinity, minHeight: 48)
                            .background(PalmyTheme.accent, in: Capsule())
                            .foregroundStyle(PalmyTheme.onAccent)
                    }
                    .buttonStyle(.plain)

                    HStack(spacing: PalmyTheme.Spacing.md) {
                        Button {
                            onToggleStatus(sub)
                            dismiss()
                        } label: {
                            Text(sub.status == .cancelled
                                 ? String(localized: "Reactivate") : String(localized: "Mark cancelled"))
                                .font(PalmyFont.footnote.weight(.medium))
                                .frame(maxWidth: .infinity, minHeight: 40)
                        }
                        .foregroundStyle(PalmyTheme.fg)
                        .background(PalmyTheme.surface, in: Capsule())
                        .overlay(Capsule().strokeBorder(PalmyTheme.border, lineWidth: 0.5))

                        Button(role: .destructive) {
                            confirmDelete = true
                        } label: {
                            Text("Delete")
                                .font(PalmyFont.footnote.weight(.medium))
                                .frame(maxWidth: .infinity, minHeight: 40)
                        }
                        .foregroundStyle(.red)
                        .background(PalmyTheme.surface, in: Capsule())
                        .overlay(Capsule().strokeBorder(PalmyTheme.border, lineWidth: 0.5))
                    }
                    .buttonStyle(.plain)
                }
                .padding(PalmyTheme.Spacing.lg)
            }
            .background(PalmyTheme.bg)
            .navigationTitle(sub.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: { PalmyIcon(.close, size: 18) }
                }
            }
            .confirmationDialog("Delete this renewal?", isPresented: $confirmDelete,
                                titleVisibility: .visible) {
                Button("Delete renewal", role: .destructive) {
                    onDelete(sub)
                    dismiss()
                }
                Button("Cancel", role: .cancel) {}
            }
        }
        .presentationDetents([.medium, .large])
    }

    private var money: String {
        (Decimal(string: sub.amount) ?? 0)
            .formatted(.currency(code: sub.currency).precision(.fractionLength(0...2)))
    }

    private var cycleLabel: String {
        let n = sub.intervalCount
        switch sub.cycle {
        case .week: return n > 1 ? String(localized: "\(n) weeks") : String(localized: "week")
        case .month: return n > 1 ? String(localized: "\(n) months") : String(localized: "month")
        case .year: return n > 1 ? String(localized: "\(n) years") : String(localized: "year")
        case .custom: return n > 1 ? String(localized: "\(n) months") : String(localized: "month")
        }
    }

    private var countdownChip: some View {
        let days = Calendar.current.dateComponents([.day],
            from: Calendar.current.startOfDay(for: env.now()),
            to: Calendar.current.startOfDay(for: sub.nextRenewal)).day ?? 0
        return Text(sub.status == .cancelled
                    ? String(localized: "cancelled") : String(localized: "in \(days)d"))
            .font(PalmyFont.footnote.weight(.semibold))
            .foregroundStyle(sub.status != .cancelled && days <= 7
                             ? PalmyTheme.accent : PalmyTheme.fgMuted)
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(sub.status != .cancelled && days <= 7
                        ? PalmyTheme.accentSoft : PalmyTheme.surface, in: Capsule())
    }

    private func row(_ label: LocalizedStringKey, _ value: String) -> some View {
        HStack(alignment: .top) {
            Text(label).font(PalmyFont.footnote).foregroundStyle(PalmyTheme.fgMuted)
            Spacer()
            Text(value).font(PalmyFont.footnote.weight(.medium))
                .foregroundStyle(PalmyTheme.fg)
                .multilineTextAlignment(.trailing)
        }
        .padding(.vertical, 10)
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

/// One-line natural-language add: "Netflix 260k/month on the 15th" →
/// AI parse → short editable confirm. Manual form stays one tap away.
struct AddSubscriptionSheet: View {
    let defaultCurrency: String
    let onSave: (Subscription) -> Void
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss

    @State private var text = ""
    @State private var parsing = false
    @State private var parseFailed = false
    @State private var manual = false

    // Editable parsed fields.
    @State private var name = ""
    @State private var amount = ""
    @State private var currency = "USD"
    @State private var cycle: SubscriptionCycle = .month
    @State private var nextRenewal = Date()
    @State private var trialEndsAt: Date? = nil

    private var parsed: Bool { !name.isEmpty || parseFailed }
    private static let currencies = ["USD", "EUR", "VND", "BRL", "GBP", "JPY"]

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Add renewal")
                    .font(PalmyFont.headline)
                    .foregroundStyle(PalmyTheme.fg)
                Text("Describe it — Palmy fills the rest")
                    .font(PalmyFont.footnote)
                    .foregroundStyle(PalmyTheme.fgMuted)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, PalmyTheme.Spacing.md)
            .padding(.bottom, PalmyTheme.Spacing.md)

            if !parsed {
                HStack(spacing: 10) {
                    TextField("Netflix 260k/month on the 15th", text: $text)
                        .font(PalmyFont.body)
                        .submitLabel(.go)
                        .onSubmit(parse)
                    if parsing {
                        ProgressView()
                    } else {
                        Button(action: parse) {
                            PalmyIcon(.send, size: 16)
                        }
                        .buttonStyle(.plain)
                        .disabled(text.trimmingCharacters(in: .whitespaces).isEmpty)
                        .accessibilityIdentifier("subscriptionParseGo")
                    }
                }
                .padding(.horizontal, 14)
                .frame(minHeight: 52)
                .background(PalmyTheme.surface,
                            in: RoundedRectangle(cornerRadius: PalmyTheme.Radius.card))
                .overlay(RoundedRectangle(cornerRadius: PalmyTheme.Radius.card)
                    .strokeBorder(PalmyTheme.border, lineWidth: 0.5))
            }

            if parsed {
                VStack(spacing: 0) {
                    fieldRow(String(localized: "Name")) {
                        TextField("Netflix", text: $name).multilineTextAlignment(.trailing)
                    }
                    Divider().padding(.leading, 16)
                    fieldRow(String(localized: "Amount")) {
                        HStack(spacing: 6) {
                            TextField("260000", text: $amount)
                                .keyboardType(.decimalPad)
                                .multilineTextAlignment(.trailing)
                            Picker("", selection: $currency) {
                                ForEach(Self.currencies + (Self.currencies.contains(currency) ? [] : [currency]),
                                        id: \.self) { Text($0) }
                            }
                            .labelsHidden()
                            .fixedSize()
                        }
                    }
                    Divider().padding(.leading, 16)
                    fieldRow(String(localized: "Every")) {
                        Picker("", selection: $cycle) {
                            Text("Week").tag(SubscriptionCycle.week)
                            Text("Month").tag(SubscriptionCycle.month)
                            Text("Year").tag(SubscriptionCycle.year)
                        }
                        .pickerStyle(.segmented)
                        .frame(maxWidth: 210)
                    }
                    Divider().padding(.leading, 16)
                    fieldRow(String(localized: "Next renewal")) {
                        DatePicker("", selection: $nextRenewal, displayedComponents: .date)
                            .labelsHidden()
                    }
                    if let trialEndsAt {
                        Divider().padding(.leading, 16)
                        fieldRow(String(localized: "Trial ends")) {
                            DatePicker("", selection: Binding(
                                get: { trialEndsAt },
                                set: { self.trialEndsAt = $0 }),
                                       displayedComponents: .date)
                                .labelsHidden()
                        }
                    }
                }
                .background(PalmyTheme.surface,
                            in: RoundedRectangle(cornerRadius: PalmyTheme.Radius.card))
                .overlay(RoundedRectangle(cornerRadius: PalmyTheme.Radius.card)
                    .strokeBorder(PalmyTheme.border, lineWidth: 0.5))
                .padding(.bottom, PalmyTheme.Spacing.md)

                Button(action: save) {
                    Text("Add renewal")
                }
                .buttonStyle(MeetingPrimaryButtonStyle())
                .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                .accessibilityIdentifier("subscriptionSave")
            }

            if parseFailed {
                Text("Couldn't read that — adjust the fields or type it differently.")
                    .font(PalmyFont.caption)
                    .foregroundStyle(PalmyTheme.accent)
                    .padding(.top, PalmyTheme.Spacing.sm)
            }

            Button { manual = true } label: {
                Text("Fill in manually")
                    .font(PalmyFont.footnote)
                    .foregroundStyle(PalmyTheme.fgMuted)
            }
            .buttonStyle(.plain)
            .padding(.top, PalmyTheme.Spacing.md)
            .accessibilityIdentifier("subscriptionManual")

            Spacer(minLength: 0)
        }
        .padding(.horizontal, PalmyTheme.Spacing.lg)
        .padding(.bottom, PalmyTheme.Spacing.sm)
        .background(PalmyTheme.bg)
        .presentationDetents([.medium, .large])
        .presentationBackground(PalmyTheme.bg)
        .sheet(isPresented: $manual) {
            SubscriptionForm(existing: nil, defaultCurrency: defaultCurrency,
                             onSave: { onSave($0); dismiss() })
        }
    }

    private func fieldRow(_ label: String, @ViewBuilder content: () -> some View) -> some View {
        HStack(spacing: 12) {
            Text(label)
                .font(PalmyFont.body)
                .foregroundStyle(PalmyTheme.fg)
            Spacer(minLength: 8)
            content()
                .font(PalmyFont.body)
                .foregroundStyle(PalmyTheme.fg)
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 48)
    }

    private func parse() {
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return }
        parsing = true
        parseFailed = false
        Task {
            defer { parsing = false }
            do {
                let draft = try await env.extraction.parseSubscription(
                    query, now: env.now(), timeZone: .current)
                name = draft.name
                if let a = draft.amount { amount = "\(a as NSDecimalNumber)" }
                if let c = draft.currency { currency = c }
                cycle = draft.cycle
                let now = env.now()
                nextRenewal = draft.nextRenewal
                    ?? SubscriptionLogic.advance(from: now, cycle: cycle,
                                                 interval: 1,
                                                 anchorDay: Calendar.current.component(.day, from: now))
                trialEndsAt = draft.trialEndsAt
            } catch {
                parseFailed = true
                // Leave a blank editable card — user types fields directly.
            }
        }
    }

    private func save() {
        let now = env.now()
        let s = Subscription(
            id: UUID(), createdAt: now, updatedAt: now, deletedAt: nil,
            deviceId: env.deviceId,
            name: name.trimmingCharacters(in: .whitespaces),
            amount: amount.trimmingCharacters(in: .whitespaces),
            currency: currency, cycle: cycle, intervalCount: 1,
            anchorDay: Calendar.current.component(.day, from: nextRenewal),
            nextRenewal: nextRenewal, trialEndsAt: trialEndsAt,
            remindDaysBefore: AppPrefs.renewalRemindDays, remindHour: 9)
        onSave(s)
        dismiss()
    }
}
