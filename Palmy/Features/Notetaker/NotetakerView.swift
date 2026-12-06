import PalmyCore
import SwiftUI

/// Notetaker tab — meeting list grouped by day, empty state, "New meeting"
/// starts the pre-record sheet; a finished recording becomes a meeting item.
struct NotetakerView: View {
    let overdue: Int
    let onMenu: () -> Void
    let onBell: () -> Void
    @Environment(AppEnvironment.self) private var env

    @State private var meetings: [Item] = []
    @State private var fieldsByItem: [UUID: [ExtractedField]] = [:]
    @State private var setup = false
    @State private var recording = false
    @State private var recordingTitle = ""
    @State private var detailItemId: UUID?
    @State private var recorder = MeetingRecorder(locale: .current)

    var body: some View {
        VStack(spacing: 0) {
            MainTabHeader(overdue: overdue, onMenu: onMenu, onBell: onBell) {
                Text("Notetaker")
                    .font(PalmyFont.largeTitle)
                    .foregroundStyle(PalmyTheme.fg)
            }
            if meetings.isEmpty {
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
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-PalmyAutoMeeting"),
               !recording, recorder.phase == .idle {
                recordingTitle = defaultTitle
                recorder = MeetingRecorder(locale: dictationLocale())
                recording = true
            }
            #endif
        }
        .sheet(isPresented: $setup) {
            MeetingSetupSheet(defaultTitle: defaultTitle) { title in
                recordingTitle = title
                recorder = MeetingRecorder(locale: dictationLocale())
                recording = true
            }
            .presentationDetents([.height(340)])
        }
        .fullScreenCover(isPresented: $recording) {
            RecordingView(recorder: recorder, title: recordingTitle) { rec in
                recording = false
                finish(rec)
            }
        }
        .navigationDestination(item: $detailItemId) { id in
            MeetingDetailView(itemId: id) { detailItemId = nil; reload() }
        }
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

    /// Stop → meeting item with the timestamped transcript + AI read.
    private func finish(_ rec: MeetingRecorder) {
        let now = env.now()
        let item = Item(id: UUID(), createdAt: now, updatedAt: now, deletedAt: nil,
                        deviceId: env.deviceId, source: .meeting, kind: .meeting,
                        title: recordingTitle, summary: "", rawText: rec.transcript,
                        language: nil, status: .captured,
                        contentHash: nil, duplicateOf: nil)
        try? env.repo.insert(item, attachments: [])
        try? env.repo.setFields(itemId: item.id, [
            ExtractedField(id: UUID(), createdAt: now, updatedAt: now, deletedAt: nil,
                           deviceId: env.deviceId, itemId: item.id,
                           key: "durationSeconds", value: String(Int(rec.elapsed)),
                           valueType: .text, confidence: 1, origin: .user),
        ])
        Task {
            try? await env.queue.enqueueExtract(itemId: item.id)
            await env.queue.drain()
            await env.refreshUsage()
        }
        recorder = MeetingRecorder(locale: dictationLocale())
        reload()
    }
}
