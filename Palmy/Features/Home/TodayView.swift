import SwiftUI
import PalmyCore

/// v3 Today frame: Ask bar, Palmy-says, This week, Just dropped in.
/// The header (avatar/search/bell) lives in HomeView.
struct TodayView: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.locale) private var locale
    let viewModel: TodayViewModel
    let onAsk: () -> Void
    /// Tapping a Palmy-says bubble's text opens Ask with it as context.
    var onAskContext: (String) -> Void = { _ in }
    let onOpenItem: (Item) -> Void
    /// Up-next rows without a backing item (renewal reminders) open the
    /// Reminders screen focused on the reminder.
    var onOpenReminder: (Reminder) -> Void = { _ in }
    /// Renewal reminders open the subscription's editor directly.
    var onOpenSubscription: (UUID) -> Void = { _ in }
    var onSeeAll: () -> Void = {}
    var onCelebrate: () -> Void = {}
    @State private var changeTarget: Reminder?
    @State private var reminderInFlight = false
    @State private var reminderConfirmation: Date?
    @State private var reminderSaveFailed = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                askBar
                HomeNoticeSlot()
                greetingRow
                if viewModel.isEmpty {
                    emptyState
                        .frame(maxWidth: .infinity)
                        .padding(.top, 60)
                } else {
                    upNext
                    if let fireAt = reminderConfirmation {
                        let time = fireAt.formatted(.dateTime.weekday(.wide).hour().minute().locale(locale))
                        let message = String(localized: "Reminder saved for \(time).")
                        Text(message)
                            .font(PalmyFont.footnote)
                            .foregroundStyle(PalmyTheme.fgMuted)
                            .padding(.top, PalmyTheme.Spacing.md)
                            .accessibilityIdentifier("homeReminderFeedback")
                            .onAppear { AccessibilityNotification.Announcement(message).post() }
                    }
                    TimelineView(.everyMinute) { _ in palmySays }
                    pendingRows
                    recent
                }
            }
            .padding(.horizontal, PalmyTheme.Spacing.lg)
            .padding(.bottom, 96)
        }
        .refreshable { await env.syncNow() }
        // Pin the scroll axis width to the container: the shell's ZStack
        // otherwise ratchets wider each relayout on iOS 26/27 when late
        // sections insert (each pass reports proposal + slack up to the
        // content's ideal width).
        .containerRelativeFrame(.horizontal)
        .background(PalmyTheme.bg)
        .task(id: reminderConfirmation) {
            guard reminderConfirmation != nil else { return }
            try? await Task.sleep(for: .seconds(6))
            guard !Task.isCancelled else { return }
            reminderConfirmation = nil
        }
        .alert("Couldn't add the reminder", isPresented: $reminderSaveFailed) {
            Button("OK", role: .cancel) {}
        }
        .sheet(isPresented: Binding(get: { changeTarget != nil },
                                    set: { if !$0 { changeTarget = nil } })) {
            RemindMeSheet(initial: changeTarget?.fireAt ?? env.now(),
                          now: env.now) { date in
                guard let r = changeTarget else { return }
                Task {
                    try? await viewModel.scheduleSuggested(r, fireAt: date)
                    await env.rescheduleNotifications()
                }
            }
        }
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
                            ForEach(Array(bubbles.prefix(4).enumerated()), id: \.offset) { i, _ in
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
            ViewThatFits(in: .horizontal) {
                HStack(spacing: PalmyTheme.Spacing.sm) { bubbleActions(say) }
                    .fixedSize(horizontal: true, vertical: false)
                VStack(alignment: .leading, spacing: PalmyTheme.Spacing.sm) { bubbleActions(say) }
            }
        }
        .padding(12)
        .background(PalmyTheme.surfaceRaised,
                    in: RoundedRectangle(cornerRadius: PalmyTheme.Radius.sheet, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: PalmyTheme.Radius.sheet, style: .continuous)
            .strokeBorder(PalmyTheme.border, lineWidth: 0.5)
            .allowsHitTesting(false))
        .overlay(alignment: .bottomLeading) {
            // Tail pointing at the mascot.
            Rectangle()
                .fill(PalmyTheme.surfaceRaised)
                .frame(width: 10, height: 10)
                .rotationEffect(.degrees(45))
                .offset(x: -5, y: -14)
                .allowsHitTesting(false)
        }
    }

    @ViewBuilder private func bubbleActions(_ say: PalmySay) -> some View {
        switch say {
        case .overdue(let item, _):
            chip("Mark paid", fill: true) { Task {
                try? await viewModel.markPaid(item)
                await env.rescheduleNotifications()
            }}
            chip(viewModel.canRemindTonight ? "Remind tonight" : "Remind tomorrow") {
                guard !reminderInFlight else { return }
                reminderInFlight = true
                Task {
                    defer { reminderInFlight = false }
                    do {
                        reminderConfirmation = try await viewModel.remindAboutOverdueBill(item)
                        await env.rescheduleNotifications()
                    } catch {
                        reminderSaveFailed = true
                    }
                }
            }
            .disabled(reminderInFlight)
            .accessibilityIdentifier("homeOverdueReminder")
        case .suggested(let reminder, _, _, _):
            chip("Sounds good", fill: true) { Task {
                try? await viewModel.acceptSuggested(reminder)
                await env.rescheduleNotifications()
            }}
            chip("Change") { changeTarget = reminder }
        }
    }

    private func chip(_ title: LocalizedStringKey, fill: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(PalmyFont.callout)
                .foregroundStyle(fill ? PalmyTheme.onAccent : PalmyTheme.fg)
                .padding(.horizontal, 14)
                .padding(.vertical, PalmyTheme.Spacing.sm)
                .frame(minHeight: 44)
                .background(fill ? PalmyTheme.accent : .clear,
                            in: RoundedRectangle(cornerRadius: PalmyTheme.Radius.control))
                .overlay(RoundedRectangle(cornerRadius: PalmyTheme.Radius.control)
                    .strokeBorder(fill ? .clear : PalmyTheme.border, lineWidth: 1))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - greeting

    /// Time-of-day greeting + one real summary line + a small mascot —
    /// plain text, not a card.
    private var greetingRow: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(viewModel.greeting)
                    .font(PalmyFont.title)
                    .foregroundStyle(PalmyTheme.fg)
                Text(viewModel.summaryLine)
                    .font(PalmyFont.footnote)
                    .foregroundStyle(PalmyTheme.fgMuted)
            }
            Spacer(minLength: 8)
            PalmyMascot(state: .idle, size: 44)
        }
        .padding(.top, 18)
    }

    // MARK: - empty state

    private var emptyState: some View {
        VStack(spacing: PalmyTheme.Spacing.md) {
            PalmyMascot(state: .idle, size: 88)
            Text("Tap Capture to keep your first thing")
                .font(PalmyFont.body)
                .foregroundStyle(PalmyTheme.fg)
                .multilineTextAlignment(.center)
            PalmyIcon(.mic, size: 20)
                .foregroundStyle(PalmyTheme.fgMuted)
        }
    }

    // MARK: - Up next

    /// Next 3 reminders/due bills: leading tabular time block, title, overdue
    /// in danger. Hidden when empty.
    @ViewBuilder private var upNext: some View {
        let entries = viewModel.upNext
        if !entries.isEmpty {
            Text("Up next")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(PalmyTheme.fgMuted)
                .padding(.top, 18).padding(.bottom, 10).padding(.leading, 4)
            VStack(spacing: 0) {
                ForEach(Array(entries.enumerated()), id: \.element.id) { index, e in
                    if index > 0 {
                        Rectangle().fill(PalmyTheme.border)
                            .frame(height: 0.5)
                            .padding(.leading, 76)
                    }
                    Button {
                        if let item = e.item { onOpenItem(item) }
                        else if let sid = e.subscriptionId { onOpenSubscription(sid) }
                        else if let r = e.reminder { onOpenReminder(r) }
                    } label: {
                        HStack(spacing: 12) {
                            Text(timeBlock(e.date))
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(e.overdue ? PalmyTheme.danger : PalmyTheme.fg)
                                .tabular()
                                .frame(width: 64, alignment: .leading)
                                .lineLimit(2)
                            Text(NoteFormatter.title(e.title))
                                .font(PalmyFont.body)
                                .foregroundStyle(e.overdue ? PalmyTheme.danger : PalmyTheme.fg)
                                .lineLimit(2)
                            Spacer(minLength: 6)
                            if e.overdue {
                                PalmyIcon(.bell, size: 14)
                                    .foregroundStyle(PalmyTheme.danger)
                            }
                        }
                        .padding(.horizontal, 14)
                        .frame(minHeight: 48)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(e.item == nil && e.reminder == nil)
                }
            }
            .palmyCard()
        }
    }

    /// "Today 20:00" / "Tomorrow 09:00" / "Thu 10 Dec" — tabular time block.
    private func timeBlock(_ d: Date) -> String {
        if calendar.isDateInToday(d) {
            return String(localized: "Today") + " "
                + d.formatted(.dateTime.hour().minute())
        }
        if calendar.isDateInTomorrow(d) {
            return String(localized: "Tomorrow") + " "
                + d.formatted(.dateTime.hour().minute())
        }
        return d.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))
    }

    private var calendar: Calendar { .current }

    // MARK: - pending rows

    /// Live-session banner only — per-item progress is shown on the rows
    /// themselves ("Reading…"), so nothing global sits here.
    @ViewBuilder private var pendingRows: some View {
        if viewModel.sessionListening {
            pendingRowContent(mascot: .listening,
                              title: String(localized: "New note · Listening…"),
                              showProgress: false)
        }
    }

    /// Small spinner + caption shown on a row whose item is still being
    /// read — the caption names the real sub-state ("Reading…", waiting
    /// for a connection, or paused until the weekly quota resets).
    private func readingBadge(_ item: Item) -> some View {
        HStack(spacing: 4) {
            if viewModel.pendingKind(item) == .reading {
                ProgressView().controlSize(.mini)
            }
            Text(viewModel.pendingTitle(item))
                .font(.system(size: 11))
                .foregroundStyle(PalmyTheme.fgMuted)
                .lineLimit(1)
        }
    }

    // MARK: - Recent

    /// Single-column grouped card: kind tile or thumbnail, title, 2-line
    /// preview, ≤2 tags, relative time — latest 6 then "See all in Library".
    @ViewBuilder private var recent: some View {
        let items = viewModel.recent
        if !items.isEmpty {
            Text("Recent")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(PalmyTheme.fgMuted)
                .padding(.top, 18).padding(.bottom, 10).padding(.leading, 4)
            VStack(spacing: 0) {
                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                    if index > 0 {
                        Rectangle().fill(PalmyTheme.border)
                            .frame(height: 0.5)
                            .padding(.leading, 82)
                    }
                    Button { onOpenItem(item) } label: { recentRow(item) }
                        .buttonStyle(.plain)
                        .transition(.asymmetric(
                            insertion: .move(edge: .top)
                                .combined(with: .scale(scale: 0.98)).combined(with: .opacity),
                            removal: .opacity))
                }
                Rectangle().fill(PalmyTheme.border)
                    .frame(height: 0.5)
                    .padding(.leading, 82)
                Button(action: onSeeAll) {
                    HStack(spacing: 8) {
                        PalmyIcon(.library, size: 16)
                            .foregroundStyle(PalmyTheme.accent)
                        Text("See all in Library")
                            .font(PalmyFont.body.weight(.semibold))
                            .foregroundStyle(PalmyTheme.accent)
                        Spacer()
                    }
                    .padding(.horizontal, 14)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("See all in Library")
            }
            .palmyCard()
        }
    }

    private func recentRow(_ item: Item) -> some View {
        HStack(alignment: .top, spacing: 12) {
            thumbnail(item)
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline) {
                    Text(NoteFormatter.title(item.title.isEmpty
                                             ? String(localized: "Untitled") : item.title))
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(PalmyTheme.fg)
                        .lineLimit(1)
                    Spacer(minLength: 6)
                    Text(viewModel.recencyLine(item))
                        .font(PalmyFont.caption)
                        .foregroundStyle(PalmyTheme.fgMuted)
                        .tabular()
                        .lineLimit(1)
                }
                if let preview = viewModel.preview(item) {
                    Text(preview)
                        .font(PalmyFont.caption)
                        .foregroundStyle(PalmyTheme.fgMuted)
                        .lineLimit(2)
                }
                HStack(spacing: 6) {
                    if viewModel.dropState(item) == .processing {
                        readingBadge(item)
                    }
                    let tags = viewModel.tagsByItem[item.id] ?? []
                    ForEach(tags.prefix(2), id: \.id) { tag in
                        Text(tag.name)
                            .font(.system(size: 11))
                            .foregroundStyle(PalmyTheme.fg)
                            .padding(.horizontal, 7).padding(.vertical, 2)
                            .background(PalmyTheme.accentSoft, in: Capsule())
                    }
                    if tags.count > 2 {
                        Text("+\(tags.count - 2)")
                            .font(.system(size: 11))
                            .foregroundStyle(PalmyTheme.fgMuted)
                    }
                    Spacer(minLength: 4)
                    if let dur = viewModel.voiceDuration(item) {
                        miniWaveform
                        Text(dur)
                            .font(PalmyFont.caption)
                            .foregroundStyle(PalmyTheme.fgMuted)
                            .tabular()
                    }
                }
            }
        }
        .padding(12)
        .contentShape(Rectangle())
    }

    @ViewBuilder private func thumbnail(_ item: Item) -> some View {
        ZStack {
            if let data = viewModel.thumbnails[item.id], let img = UIImage(data: data) {
                Image(uiImage: img).resizable().scaledToFill()
            } else {
                PalmyIcon(LibraryView.kindIcon(item.kind), size: 20)
                    .foregroundStyle(PalmyTheme.accent)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(PalmyTheme.accentSoft)
            }
        }
        .frame(width: 48, height: 48)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8)
            .strokeBorder(PalmyTheme.border, lineWidth: 0.5))
    }

    private var miniWaveform: some View {
        HStack(alignment: .center, spacing: 2) {
            ForEach(Array([5, 9, 13, 7, 11, 6].enumerated()), id: \.offset) { _, h in
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(PalmyTheme.accent)
                    .frame(width: 3, height: CGFloat(h))
            }
        }
        .frame(height: 14)
        .accessibilityHidden(true)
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
}
