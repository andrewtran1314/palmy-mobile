import SwiftUI
import PalmyCore

/// Renders a note's stored text as formatted blocks (NoteFormatter): body
/// paragraphs, hanging-indent bullets, numbered items. Long bodies collapse
/// to ~8 lines behind a "Show more" toggle.
struct FormattedBody: View {
    let text: String
    /// Collapse threshold in rendered lines.
    var maxLines: Int? = 8
    var verbatim = false
    @State private var expanded = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var blocks: [NoteFormatter.Block] {
        verbatim ? NoteFormatter.verbatimBlocks(from: text) : NoteFormatter.blocks(from: text)
    }

    /// Rough line estimate per block — bullets/numbering are single lines in
    /// the count per spec; paragraphs estimate by character width.
    private func lineEstimate(_ block: NoteFormatter.Block) -> Int {
        switch block {
        case .bullet, .numbered: return 1
        case .paragraph(let s): return max(1, Int(ceil(Double(s.count) / 42.0)))
        }
    }

    private var needsCollapse: Bool {
        maxLines.map { limit in blocks.reduce(0) { $0 + lineEstimate($1) } > limit } ?? false
    }

    /// Blocks shown while collapsed: whole blocks until the line budget is
    /// spent; the last paragraph is truncated with lineLimit.
    private var visible: [(block: NoteFormatter.Block, lineLimit: Int?)] {
        guard let maxLines, !expanded, needsCollapse else { return blocks.map { ($0, nil) } }
        var out: [(NoteFormatter.Block, Int?)] = []
        var used = 0
        for block in blocks {
            let est = lineEstimate(block)
            if used + est <= maxLines {
                out.append((block, nil))
                used += est
            } else if used < maxLines {
                out.append((block, maxLines - used))
                used = maxLines
            } else { break }
        }
        return out
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(visible.enumerated()), id: \.offset) { _, row in
                blockView(row.block, lineLimit: row.lineLimit)
            }
            if needsCollapse {
                Button {
                    if reduceMotion {
                        expanded.toggle()
                    } else {
                        withAnimation(PalmyTheme.spring) { expanded.toggle() }
                    }
                } label: {
                    Text(expanded ? "Show less" : "Show more")
                        .font(PalmyFont.caption.weight(.semibold))
                        .foregroundStyle(PalmyTheme.accent)
                        .frame(minHeight: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(expanded ? "Show less" : "Show more")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func blockView(_ block: NoteFormatter.Block, lineLimit: Int?) -> some View {
        switch block {
        case .paragraph(let s):
            Text(s)
                .font(PalmyFont.body)
                .lineSpacing(5.6)
                .foregroundStyle(PalmyTheme.fg)
                .lineLimit(lineLimit)
                .truncationMode(.tail)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        case .bullet(let s):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("•")
                    .font(PalmyFont.body)
                    .foregroundStyle(PalmyTheme.fgMuted)
                Text(s)
                    .font(PalmyFont.body)
                    .lineSpacing(5.6)
                    .foregroundStyle(PalmyTheme.fg)
                    .lineLimit(lineLimit)
                    .truncationMode(.tail)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.leading, 4)
        case .numbered(let n, let s):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("\(n).")
                    .font(PalmyFont.body)
                    .foregroundStyle(PalmyTheme.fgMuted)
                    .tabular()
                    .frame(minWidth: 20, alignment: .trailing)
                Text(s)
                    .font(PalmyFont.body)
                    .lineSpacing(5.6)
                    .foregroundStyle(PalmyTheme.fg)
                    .lineLimit(lineLimit)
                    .truncationMode(.tail)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

/// Full-height editor for a note's title + body. Save is disabled until
/// something changes.
struct NoteEditSheet: View {
    let initialTitle: String
    let initialBody: String
    let initialSummary: String?
    let onSave: (String, String, String?) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var title: String
    @State private var body_: String
    @State private var summary: String
    @FocusState private var bodyFocused: Bool

    init(title: String, body: String, summary: String? = nil,
         onSave: @escaping (String, String, String?) -> Void) {
        initialTitle = title
        initialBody = body
        initialSummary = summary
        self.onSave = onSave
        _title = State(initialValue: title)
        _body_ = State(initialValue: body)
        _summary = State(initialValue: summary ?? "")
    }

    private var unchanged: Bool {
        title == initialTitle && body_ == initialBody && summary == (initialSummary ?? "")
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 0) {
                TextField("Title", text: $title, axis: .vertical)
                    .font(PalmyFont.headline)
                    .foregroundStyle(PalmyTheme.fg)
                    .padding(.horizontal, PalmyTheme.Spacing.lg)
                    .padding(.top, PalmyTheme.Spacing.md)
                Divider().opacity(0)
                TextEditor(text: $body_)
                    .font(PalmyFont.body)
                    .foregroundStyle(PalmyTheme.fg)
                    .scrollContentBackground(.hidden)
                    .focused($bodyFocused)
                    .scrollDismissesKeyboard(.interactively)
                    .accessibilityLabel("Content")
                    .padding(.horizontal, PalmyTheme.Spacing.lg - 5)
                    .frame(maxHeight: .infinity)
                if initialSummary != nil {
                    VStack(alignment: .leading, spacing: 4) {
                        Divider()
                        Text("Summary (optional)")
                            .font(PalmyFont.caption)
                            .foregroundStyle(PalmyTheme.fgMuted)
                            .padding(.top, 8)
                            .accessibilityHidden(true)
                        TextField("Summary (optional)", text: $summary, axis: .vertical)
                            .font(PalmyFont.body)
                            .foregroundStyle(PalmyTheme.fg)
                            .lineLimit(1...3)
                            .frame(minHeight: 44)
                            .accessibilityIdentifier("noteSummaryEditor")
                    }
                    .padding(.horizontal, PalmyTheme.Spacing.lg)
                }
            }
            .background(PalmyTheme.bg)
            .dismissKeyboardOnTap()
            .navigationTitle("Edit")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Save") {
                        onSave(title, body_, initialSummary == nil ? nil : summary)
                        dismiss()
                    }
                    .font(.body.weight(.semibold))
                    .disabled(unchanged)
                }
            }
        }
        .presentationBackground(PalmyTheme.bg)
    }
}

/// "+ Add tag" sheet: search over existing tags, "Create …" when no match.
struct AddTagSheet: View {
    /// All existing tag names (for the search list).
    let allTagNames: [String]
    /// Names already on the item — hidden from the list.
    let onItem: Set<String>
    let onPick: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    private var trimmed: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private var matches: [String] {
        let pool = allTagNames.filter { !onItem.contains($0) }
        guard !trimmed.isEmpty else { return pool }
        return pool.filter { $0.contains(trimmed) }
    }

    private var canCreate: Bool {
        trimmed.count >= 1 && trimmed.count <= 24
            && !allTagNames.contains(trimmed) && !onItem.contains(trimmed)
    }

    var body: some View {
        NavigationStack {
            List {
                ForEach(matches, id: \.self) { name in
                    Button {
                        onPick(name)
                        dismiss()
                    } label: {
                        Text(name).foregroundStyle(PalmyTheme.fg)
                    }
                    .accessibilityLabel("Tag \(name)")
                }
                if canCreate {
                    Button {
                        onPick(trimmed)
                        dismiss()
                    } label: {
                        HStack(spacing: 8) {
                            PalmyIcon(.add, size: 16)
                                .foregroundStyle(PalmyTheme.accent)
                            Text("Create “\(trimmed)”")
                                .foregroundStyle(PalmyTheme.accent)
                        }
                    }
                    .accessibilityLabel("Create tag \(trimmed)")
                }
            }
            .searchable(text: $query, placement: .navigationBarDrawer,
                        prompt: Text("Search tags"))
            .navigationTitle("Add tag")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationBackground(PalmyTheme.bg)
    }
}

/// One tag chip in the item detail. AI-origin tags render dashed with ✓/×.
struct TagChip: View {
    let name: String
    let suggested: Bool
    var onTap: () -> Void = {}
    var onKeep: () -> Void = {}
    var onDismiss: () -> Void = {}

    var body: some View {
        if suggested {
            HStack(spacing: 6) {
                Button(action: onTap) {
                    Text(name)
                        .font(.system(size: 12))
                        .foregroundStyle(PalmyTheme.fg)
                }
                .buttonStyle(.plain)
                Button(action: onKeep) {
                    Image(systemName: "checkmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(PalmyTheme.accent)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Keep tag \(name)")
                Button(action: onDismiss) {
                    PalmyIcon(.close, size: 12)
                        .foregroundStyle(PalmyTheme.fgMuted)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Dismiss tag \(name)")
            }
            .padding(.leading, 10).padding(.trailing, 4)
            .padding(.vertical, 2)
            .overlay(Capsule().strokeBorder(PalmyTheme.fgMuted.opacity(0.5),
                                            style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
        } else {
            Button(action: onTap) {
                Text(name)
                    .font(.system(size: 12))
                    .foregroundStyle(PalmyTheme.fg)
                    .padding(.horizontal, 10).padding(.vertical, 4)
            }
            .buttonStyle(.plain)
            .background(PalmyTheme.accentSoft, in: Capsule())
            .accessibilityLabel("Tag \(name)")
        }
    }
}
