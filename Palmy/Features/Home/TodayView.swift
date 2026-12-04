import SwiftUI
import PalmyCore

/// v3 Today frame: avatar+date header, Ask bar, Palmy-says, This week, Just dropped in.
struct TodayView: View {
    @Environment(AppEnvironment.self) private var env
    let viewModel: TodayViewModel
    let onMenu: () -> Void
    let onAsk: () -> Void
    /// Tapping a Palmy-says bubble's text opens Ask with it as context.
    var onAskContext: (String) -> Void = { _ in }
    let onOpenItem: (Item) -> Void
    var onCelebrate: () -> Void = {}
    @State private var changeTarget: Reminder?
    @State private var pendingExpanded = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                header
                askBar
                palmySays
                if viewModel.isEmpty {
                    EmptyStateView(section: .today)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 60)
                } else {
                    thisWeek
                    justDroppedIn
                }
            }
            .padding(.horizontal, PalmyTheme.Spacing.lg)
            .padding(.bottom, 140)
        }
        .background(PalmyTheme.bg)
        .sheet(isPresented: Binding(get: { changeTarget != nil },
                                    set: { if !$0 { changeTarget = nil } })) {
            TimePickerSheet(initial: changeTarget?.fireAt ?? Date()) { date in
                guard let r = changeTarget else { return }
                Task {
                    try? await viewModel.scheduleSuggested(r, fireAt: date)
                    await env.rescheduleNotifications()
                }
            }
            .presentationDetents([.medium])
        }
    }

    private var header: some View {
        HStack(spacing: PalmyTheme.Spacing.md) {
            Button(action: onMenu) {
                PalmyMascot(state: env.mascotCelebrating ? .happy : .idle, size: 36)
            }
            .frame(width: 44, height: 44)
            .accessibilityLabel("Open menu")
            Text(viewModel.currentDate.formatted(.dateTime.weekday(.wide).month(.wide).day()))
                .font(.system(size: 14))
                .foregroundStyle(PalmyTheme.fgMuted)
            Spacer()
        }
        .padding(.top, PalmyTheme.Spacing.sm)
    }

    private var askBar: some View {
        Button(action: onAsk) {
            HStack(spacing: 10) {
                PalmyIcon(.search, size: 18)
                    .foregroundStyle(PalmyTheme.fgMuted)
                Text("Ask Palmy or search…")
                    .font(PalmyFont.body)
                    .foregroundStyle(PalmyTheme.fgMuted)
                Spacer()
            }
            .padding(.horizontal, 14)
            .frame(height: 44)
            .background(PalmyTheme.surface, in: Capsule())
            .overlay(Capsule().strokeBorder(PalmyTheme.border, lineWidth: 0.5))
        }
        .buttonStyle(.plain)
        .padding(.top, PalmyTheme.Spacing.md)
        .accessibilityLabel("Ask Palmy or search")
    }

    @ViewBuilder private var palmySays: some View {
        let bubbles = viewModel.palmySays
        if let first = bubbles.first {
            HStack(alignment: .bottom, spacing: 10) {
                PalmyMascot(state: .idle, size: 44)
                VStack(alignment: .leading, spacing: 8) {
                    bubbleCard(first)
                    if bubbles.count > 1 {
                        HStack(spacing: 5) {
                            ForEach(Array(bubbles.enumerated()), id: \.offset) { i, _ in
                                Circle().fill(i == 0 ? PalmyTheme.fgMuted : PalmyTheme.fgMuted.opacity(0.4))
                                    .frame(width: 5, height: 5)
                            }
                        }
                    }
                }
            }
            .padding(.top, 14)
        }
    }

    private func bubbleCard(_ say: PalmySay) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(say.text)
                .font(PalmyFont.speech)
                .foregroundStyle(PalmyTheme.fg)
                .onTapGesture { onAskContext(say.text) }
            HStack(spacing: 8) {
                switch say {
                case .overdue(let item, _):
                    chip("Mark paid", fill: true) { Task {
                        try? await viewModel.markPaid(item)
                        await env.rescheduleNotifications()
                    }}
                    chip("Remind tonight") { Task {
                        try? await viewModel.remindTonight(item)
                        await env.rescheduleNotifications()
                    }}
                case .suggested(let reminder, _, _, _):
                    chip("Sounds good", fill: true) { Task {
                        try? await viewModel.acceptSuggested(reminder)
                        await env.rescheduleNotifications()
                    }}
                    chip("Change") { changeTarget = reminder }
                }
            }
        }
        .padding(12)
        .background(PalmyTheme.surfaceRaised,
                    in: RoundedRectangle(cornerRadius: PalmyTheme.Radius.sheet, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: PalmyTheme.Radius.sheet, style: .continuous)
            .strokeBorder(PalmyTheme.border, lineWidth: 0.5))
        .overlay(alignment: .bottomLeading) {
            // Tail pointing at the mascot.
            Rectangle()
                .fill(PalmyTheme.surfaceRaised)
                .frame(width: 10, height: 10)
                .rotationEffect(.degrees(45))
                .offset(x: -5, y: -14)
        }
    }

    private func chip(_ title: LocalizedStringKey, fill: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(fill ? PalmyTheme.onAccent : PalmyTheme.fg)
                .padding(.horizontal, 14).frame(height: 36)
                .background(fill ? AnyShapeStyle(PalmyTheme.accent) : AnyShapeStyle(.clear))
                .overlay(RoundedRectangle(cornerRadius: PalmyTheme.Radius.control)
                    .strokeBorder(fill ? .clear : PalmyTheme.border, lineWidth: 1))
                .clipShape(RoundedRectangle(cornerRadius: PalmyTheme.Radius.control))
                .padding(.vertical, 4)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder private var thisWeek: some View {
        let entries = viewModel.thisWeek
        if !entries.isEmpty {
            Text("This week")
                .font(.system(size: 15, weight: .semibold))
                .padding(.top, 18).padding(.bottom, 10).padding(.leading, 4)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(entries) { entry in
                        weekCard(entry)
                    }
                }
                .padding(.trailing, 40)
            }
            .padding(.horizontal, -PalmyTheme.Spacing.lg)
            .padding(.leading, PalmyTheme.Spacing.lg)
        }
    }

    private func weekCard(_ e: WeekEntry) -> some View {
        Button { onOpenItem(e.item) } label: {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 6) {
                    PalmyIcon(e.item.kind == .travel ? .travel : .bills, size: 16)
                    Text(e.item.kind == .travel
                         ? String(localized: "Flight") : String(localized: "Bill"))
                        .font(PalmyFont.caption)
                        .foregroundStyle(PalmyTheme.fgMuted)
                }
                if e.item.kind == .travel {
                    Text(routeLine(e.item))
                        .font(PalmyFont.bvp(PalmyFont.BVP.semibold, size: 15))
                        .padding(.top, 6)
                } else {
                    Text(e.item.title)
                        .font(PalmyFont.bvp(PalmyFont.BVP.semibold, size: 15))
                        .lineLimit(2)
                        .padding(.top, 4)
                    if let amount = e.amount {
                        Text(amount)
                            .font(PalmyFont.amount)
                            .foregroundStyle(PalmyTheme.fg)
                            .tabular()
                            .minimumScaleFactor(0.7)
                            .lineLimit(1)
                            .padding(.top, 2)
                    }
                }
                Spacer(minLength: 0)
                HStack {
                    if !e.isOverdue {
                        Text(dateLine(e))
                            .font(PalmyFont.caption)
                            .foregroundStyle(PalmyTheme.fgMuted)
                            .tabular()
                            .lineLimit(2)
                        Spacer()
                    }
                    if e.isOverdue {
                        Text(e.overdueDays == 1
                             ? String(localized: "Overdue · \(e.overdueDays) day")
                             : String(localized: "Overdue · \(e.overdueDays) days"))
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(PalmyTheme.danger)
                            .lineLimit(1).fixedSize()
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .background(PalmyTheme.dangerSoft, in: RoundedRectangle(cornerRadius: 10))
                    } else {
                        Text(e.countdownDays == 0 ? String(localized: "Today")
                             : e.countdownDays == 1 ? String(localized: "Tomorrow")
                             : String(localized: "in \(e.countdownDays) days"))
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(PalmyTheme.fg)
                            .lineLimit(1).fixedSize()
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .background(PalmyTheme.accentSoft, in: RoundedRectangle(cornerRadius: 10))
                    }
                }
            }
            .padding(12)
            .frame(width: 168)
            .frame(minHeight: 140, maxHeight: 180, alignment: .topLeading)
            .palmyCard()
        }
        .buttonStyle(.plain)
        .accessibilityLabel(weekCardLabel(e))
    }

    private func routeLine(_ item: Item) -> String {
        let fields = viewModel.fieldsByItem[item.id] ?? []
        if let from = fields.value("from")?.value, let to = fields.value("to")?.value {
            return "\(from) → \(to)"
        }
        return item.title
    }

    private func dateLine(_ e: WeekEntry) -> String {
        e.date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))
    }

    private func weekCardLabel(_ e: WeekEntry) -> String {
        "\(e.item.title), \(e.amount ?? ""), due \(dateLine(e))"
    }

    @ViewBuilder private var justDroppedIn: some View {
        let recents = viewModel.dropIns
        let processing = viewModel.processingItems
        if viewModel.sessionListening || !recents.isEmpty || !processing.isEmpty {
            Text("Just dropped in")
                .font(.system(size: 15, weight: .semibold))
                .padding(.top, 18).padding(.bottom, 10).padding(.leading, 4)
            if viewModel.sessionListening {
                // Optimistic "session listening" row — UI only, never in the DB.
                pendingRowContent(mascot: .listening,
                                  title: String(localized: "New note · Listening…"),
                                  showProgress: false)
            }
            if processing.count > 1 && !pendingExpanded {
                Button { withAnimation(PalmyTheme.spring) { pendingExpanded = true } } label: {
                    pendingRowContent(
                        mascot: {
                            if case .reading = viewModel.pendingSummary { return PalmyState.reading }
                            return PalmyState.idle
                        }(),
                        title: viewModel.pendingSummaryTitle,
                        showProgress: viewModel.pendingSummary.map {
                            if case .reading = $0 { return true }; return false
                        } ?? false)
                }
                .buttonStyle(.plain)
            } else {
                ForEach(processing, id: \.id) { item in
                    pendingRowContent(
                        mascot: viewModel.pendingKind(item) == .reading ? .reading : .idle,
                        title: viewModel.pendingTitle(item),
                        showProgress: viewModel.pendingKind(item) == .reading)
                }
            }
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible())], spacing: 10) {
                ForEach(recents, id: \.id) { item in
                    Button { onOpenItem(item) } label: {
                        dropCard(item)
                    }
                    .buttonStyle(.plain)
                    .transition(.asymmetric(
                        insertion: .move(edge: .top).combined(with: .scale(scale: 0.9)).combined(with: .opacity),
                        removal: .opacity))
                }
            }
        }
    }

    private func pendingRowContent(mascot: PalmyState, title: String,
                                   showProgress: Bool) -> some View {
        HStack(spacing: 10) {
            PalmyMascot(state: mascot, size: 40)
            VStack(alignment: .leading, spacing: 10) {
                Text(title).font(.system(size: 15, weight: .semibold))
                if showProgress {
                    ProgressView().progressViewStyle(.linear)
                        .tint(PalmyTheme.accent)
                }
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 66)
        .frame(maxWidth: .infinity, alignment: .leading)
        .palmyCard()
    }

    private func dropCard(_ item: Item) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(item.title.isEmpty ? String(localized: "Untitled") : item.title)
                .font(.system(size: 15, weight: .semibold))
                .lineLimit(2)
            let fields = viewModel.fieldsByItem[item.id] ?? []
            if let amount = fields.value("amount")?.value {
                Text(amount).font(PalmyFont.bvp(PalmyFont.BVP.semibold, size: 17)).tabular()
                    .minimumScaleFactor(0.7).lineLimit(1).padding(.top, 3)
            }
            Text(subLine(item))
                .font(PalmyFont.caption)
                .foregroundStyle(PalmyTheme.fgMuted)
                .lineLimit(2)
            if viewModel.dropState(item) == .failed {
                Button { Task { try? await viewModel.retry(item) } } label: {
                    Label("Couldn't read · Retry", systemImage: "arrow.clockwise")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(PalmyTheme.danger)
                }
                .padding(.top, 5)
            } else if viewModel.dropState(item) == .needsReview {
                HStack(spacing: 4) {
                    Image(systemName: "info.circle").font(.system(size: 12))
                    Text(fields.value("amount") != nil && (fields.value("amount")?.confidence ?? 1) < 0.7
                         ? String(localized: "Check the amount")
                         : String(localized: "Check this"))
                        .font(.system(size: 11.5, weight: .semibold))
                }
                .foregroundStyle(PalmyTheme.fgMuted)
                .padding(.horizontal, 8).padding(.vertical, 2)
                .background(Color(uiColor: PalmyUIColor.border).opacity(0.55),
                            in: RoundedRectangle(cornerRadius: 9))
                .padding(.top, 5)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, minHeight: 96, maxHeight: .infinity, alignment: .topLeading)
        .palmyCard()
    }

    private func subLine(_ item: Item) -> String {
        let rel = viewModel.recencyLine(item)
        switch item.kind {
        case .document: return String(localized: "Document · \(rel)")
        case .note: return String(localized: "Note · \(rel)")
        default: return rel
        }
    }
}
