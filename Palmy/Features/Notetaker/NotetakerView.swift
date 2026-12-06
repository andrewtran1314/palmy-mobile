import PalmyCore
import SwiftUI

/// Notetaker tab — meeting list grouped by day, empty state, "New meeting"
/// starts the pre-record sheet; a finished recording becomes a meeting item.
struct NotetakerView: View {
    let overdue: Int
    let onMenu: () -> Void
    let onBell: () -> Void
    @Environment(AppEnvironment.self) private var env
    @Environment(MeetingSession.self) private var session

    @State private var meetings: [Item] = []
    @State private var fieldsByItem: [UUID: [ExtractedField]] = [:]
    @State private var setup = false
    @State private var detailItemId: UUID?

    var body: some View {
        VStack(spacing: 0) {
            MainTabHeader(overdue: overdue, onMenu: onMenu, onBell: onBell) {
                Text("Notetaker")
                    .font(PalmyFont.largeTitle)
                    .foregroundStyle(PalmyTheme.fg)
            }
            if meetings.isEmpty && !session.active {
                Spacer()
                VStack(spacing: PalmyTheme.Spacing.md) {
                    PalmyMascot(state: .listening, size: 120)
                    Text("Record a meeting — Palmy keeps the transcript, summary and to-dos.")
                        .font(PalmyFont.body)
                        .foregroundStyle(PalmyTheme.fgMuted)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 300)
                }
                Spacer()
            } else {
                List {
                    if session.active { recordingNowRow }
                    ForEach(days, id: \.0) { day, items in
                        Section {
                            ForEach(items) { item in
                                meetingRow(item)
                                    .contentShape(Rectangle())
                                    .onTapGesture { detailItemId = item.id }
                            }
                        } header: {
                            Text(day).font(PalmyFont.caption)
                                .foregroundStyle(PalmyTheme.fgMuted)
                                .textCase(nil)
                        }
                    }
                }
                .listStyle(.insetGrouped)
                .scrollContentBackground(.hidden)
            }
            Button { setup = true } label: {
                Text("New meeting")
                    .font(PalmyFont.body.weight(.semibold))
                    .foregroundStyle(PalmyTheme.onAccent)
                    .frame(maxWidth: .infinity)
                    .frame(height: 52)
                    .background(PalmyTheme.accent, in: RoundedRectangle(cornerRadius: 14))
            }
            .buttonStyle(.plain)
            .padding(.horizontal, PalmyTheme.Spacing.lg)
            .padding(.bottom, 96)
            .accessibilityIdentifier("newMeeting")
        }
        .background(PalmyTheme.bg)
        .onAppear {
            reload()
        }
        // Refresh when the session saved a meeting (stop from the screen,
        // the pill, or auto-stop).
        .onChange(of: session.active) { _, active in
            if !active { reload() }
        }
        .onChange(of: session.presented) { _, presented in
            if !presented { reload() }
        }
        .onAppear {
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-PalmyOpenMeeting") {
                detailItemId = meetings.first?.id
            }
            if ProcessInfo.processInfo.arguments.contains("-PalmyAutoMeeting"),
               !session.presented, !session.active {
                session.begin(title: defaultTitle, locale: dictationLocale())
            }
            #endif
        }
        .sheet(isPresented: $setup) {
            MeetingSetupSheet(defaultTitle: defaultTitle) { title in
                session.begin(title: title, locale: dictationLocale())
            }
            .presentationDetents([.height(340)])
        }
        .navigationDestination(item: $detailItemId) { id in
            MeetingDetailView(itemId: id) { detailItemId = nil; reload() }
        }
    }

    /// In-progress meeting pinned at the top — reopens the recording screen.
    private var recordingNowRow: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 10).fill(PalmyTheme.dangerSoft)
                Circle().fill(PalmyTheme.danger).frame(width: 10, height: 10)
            }
            .frame(width: 40, height: 40)
            Text("Recording now…")
                .font(PalmyFont.body.weight(.semibold))
                .foregroundStyle(PalmyTheme.fg)
            Spacer()
            if let rec = session.recorder {
                if rec.phase == .paused {
                    Text(String(format: "%d:%02d", Int(rec.elapsed) / 60, Int(rec.elapsed) % 60))
                        .font(PalmyFont.footnote)
                        .foregroundStyle(PalmyTheme.fgMuted)
                        .tabular()
                } else if let started = rec.startedAt {
                    Text(timerInterval: started...Date.distantFuture, countsDown: false)
                        .font(PalmyFont.footnote)
                        .foregroundStyle(PalmyTheme.fgMuted)
                }
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { session.presented = true }
        .accessibilityIdentifier("recordingNow")
    }

    private var days: [(String, [Item])] {
        let cal = Calendar.current
        var order: [String] = []
        var map: [String: [Item]] = [:]
        for m in meetings {
            let key = cal.isDateInToday(m.createdAt) ? String(localized: "Today")
                : cal.isDateInYesterday(m.createdAt) ? String(localized: "Yesterday")
                : m.createdAt.formatted(.dateTime.weekday(.wide).day().month(.abbreviated))
            if map[key] == nil { order.append(key) }
            map[key, default: []].append(m)
        }
        return order.map { ($0, map[$0]!) }
    }

    private var defaultTitle: String {
        String(localized: "Meeting · ") + Date().formatted(.dateTime.hour().minute())
    }

    private func meetingRow(_ item: Item) -> some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 10).fill(PalmyTheme.accentSoft)
                PalmyIcon(.soundwave, size: 20, tint: PalmyTheme.accent)
            }
            .frame(width: 40, height: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title.isEmpty ? defaultTitle : item.title)
                    .font(PalmyFont.body.weight(.semibold))
                    .foregroundStyle(PalmyTheme.fg)
                    .lineLimit(1)
                Text(firstSummaryLine(item))
                    .font(PalmyFont.footnote)
                    .foregroundStyle(PalmyTheme.fgMuted)
                    .lineLimit(1)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text(item.createdAt.formatted(.dateTime.hour().minute()))
                    .font(PalmyFont.footnote)
                    .foregroundStyle(PalmyTheme.fgMuted)
                if let d = duration(item) {
                    Text(d).font(PalmyFont.caption).foregroundStyle(PalmyTheme.fgMuted).tabular()
                }
            }
        }
    }

    private func firstSummaryLine(_ item: Item) -> String {
        let s = item.summary.split(separator: "\n").first.map(String.init) ?? ""
        return s.isEmpty ? String(localized: "Palmy is reading this…") : s
    }

    private func duration(_ item: Item) -> String? {
        guard let raw = fieldsByItem[item.id]?.first(where: { $0.key == "durationSeconds" })?.value,
              let s = Int(raw) else { return nil }
        return String(format: "%d:%02d", s / 60, s % 60)
    }

    private func dictationLocale() -> Locale {
        let id = AppPrefs.dictationLocale
        return id.isEmpty ? .current : Locale(identifier: id)
    }

    private func reload() {
        meetings = (try? env.repo.meetingItems()) ?? []
        fieldsByItem = [:]
        for m in meetings {
            fieldsByItem[m.id] = (try? env.repo.fields(itemId: m.id)) ?? []
        }
    }
}
