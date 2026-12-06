import PalmyCore
import SwiftUI

/// Meeting detail: header, summary, action items with "Remind me",
/// decisions, collapsible timestamped transcript, share + delete.
struct MeetingDetailView: View {
    let itemId: UUID
    let onDeleted: () -> Void
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss

    @State private var item: Item?
    @State private var notes = MeetingNotes(fields: [])
    @State private var doneActions: Set<Int> = []
    @State private var showTranscript = false
    @State private var confirmDelete = false
    @State private var transcriptSearch = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: PalmyTheme.Spacing.lg) {
                header
                if !summaryLines.isEmpty { section("Summary", lines: summaryLines) }
                if !notes.actionItems.isEmpty { actionItems }
                if !notes.decisions.isEmpty { section("Decisions", lines: notes.decisions) }
                transcript
            }
            .padding(PalmyTheme.Spacing.lg)
        }
        .background(PalmyTheme.bg)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    if let shareText { ShareLink(item: shareText) { Label("Share", systemImage: "square.and.arrow.up") } }
                    Button(role: .destructive) { confirmDelete = true } label: {
                        Label("Delete", systemImage: "trash")
                    }
                } label: { Image(systemName: "ellipsis.circle") }
            }
        }
        .onAppear(perform: load)
        .alert("Delete this meeting?", isPresented: $confirmDelete) {
            Button("Delete", role: .destructive) {
                if let item { try? env.repo.softDelete(id: item.id) }
                dismiss()
                onDeleted()
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(item?.title.isEmpty == false ? item!.title : String(localized: "Meeting"))
                .font(PalmyFont.title)
                .foregroundStyle(PalmyTheme.fg)
            Text(metaLine)
                .font(PalmyFont.footnote)
                .foregroundStyle(PalmyTheme.fgMuted)
        }
    }

    private var metaLine: String {
        var parts = [item?.createdAt.formatted(.dateTime.weekday(.wide).day().month(.wide).hour().minute()) ?? ""]
        if let raw = fieldsValue("durationSeconds"), let s = Int(raw) {
            parts.append(String(format: "%d:%02d", s / 60, s % 60))
        }
        return parts.joined(separator: " · ")
    }

    private var summaryLines: [String] {
        (item?.summary ?? "")
            .split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    private func section(_ title: LocalizedStringKey, lines: [String]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(PalmyFont.caption)
                .foregroundStyle(PalmyTheme.fgMuted)
            ForEach(lines, id: \.self) { line in
                Text(line.hasPrefix("- ") ? String(line.dropFirst(2)) : line)
                    .font(PalmyFont.body)
                    .foregroundStyle(PalmyTheme.fg)
            }
        }
    }

    private var actionItems: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Action items")
                .font(PalmyFont.caption)
                .foregroundStyle(PalmyTheme.fgMuted)
            ForEach(Array(notes.actionItems.enumerated()), id: \.offset) { i, a in
                HStack(alignment: .top, spacing: 10) {
                    Button {
                        if doneActions.contains(i) { doneActions.remove(i) }
                        else { doneActions.insert(i) }
                    } label: {
                        Image(systemName: doneActions.contains(i) ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(doneActions.contains(i) ? PalmyTheme.accent : PalmyTheme.fgMuted)
                    }
                    .buttonStyle(.plain)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(a.title)
                            .font(PalmyFont.body)
                            .foregroundStyle(doneActions.contains(i) ? PalmyTheme.fgMuted : PalmyTheme.fg)
                            .strikethrough(doneActions.contains(i))
                        Text([a.owner, a.dueDate].compactMap { $0 }.joined(separator: " · "))
                            .font(PalmyFont.caption)
                            .foregroundStyle(PalmyTheme.fgMuted)
                    }
                    Spacer()
                    Button { remindMe(a) } label: {
                        Text("Remind me")
                            .font(PalmyFont.caption)
                            .foregroundStyle(PalmyTheme.accent)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var transcript: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { showTranscript.toggle() } label: {
                HStack {
                    Text("Transcript")
                        .font(PalmyFont.caption)
                        .foregroundStyle(PalmyTheme.fgMuted)
                    Spacer()
                    Image(systemName: showTranscript ? "chevron.up" : "chevron.down")
                        .font(.system(size: 10))
                        .foregroundStyle(PalmyTheme.fgMuted)
                }
            }
            .buttonStyle(.plain)
            if showTranscript {
                TextField("Search transcript", text: $transcriptSearch)
                    .font(PalmyFont.footnote)
                    .padding(.horizontal, 10)
                    .frame(height: 34)
                    .background(PalmyTheme.surface, in: RoundedRectangle(cornerRadius: 8))
                ForEach(filteredTranscript, id: \.self) { line in
                    Text(line)
                        .font(PalmyFont.footnote)
                        .foregroundStyle(PalmyTheme.fg)
                }
            }
        }
    }

    private var filteredTranscript: [String] {
        let lines = (item?.rawText ?? "").split(separator: "\n").map(String.init)
        let q = transcriptSearch.trimmingCharacters(in: .whitespaces).lowercased()
        if q.isEmpty { return lines }
        return lines.filter { $0.lowercased().contains(q) }
    }

    private var shareText: String? {
        guard let item else { return nil }
        var s = item.title + "\n" + (item.summary.isEmpty ? "" : item.summary + "\n")
        if !notes.actionItems.isEmpty {
            s += "\nTo-dos:\n" + notes.actionItems.map { "- \($0.title)" }.joined(separator: "\n")
        }
        s += "\n\n" + item.rawText
        return s
    }

    private func fieldsValue(_ key: String) -> String? {
        guard let item else { return nil }
        return (try? env.repo.fields(itemId: item.id))?
            .first(where: { $0.key == key })?.value
    }

    private func remindMe(_ a: MeetingActionItem) {
        guard let item else { return }
        let r = a.reminder(itemId: item.id, deviceId: env.deviceId,
                           now: env.now(),
                           timeZoneId: TimeZone.current.identifier,
                           hour: AppPrefs.reminderMinutes / 60)
        try? env.repo.saveReminder(r)
        Task { await env.rescheduleNotifications() }
    }

    private func load() {
        item = try? env.repo.item(id: itemId)
        notes = MeetingNotes(fields: (try? env.repo.fields(itemId: itemId)) ?? [])
    }
}
