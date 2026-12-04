import SwiftUI
import PalmyCore

/// Library — one home for everything Palmy keeps: instant local search,
/// tag and date filters, and an Ask row at the end.
struct LibraryView: View {
    @Environment(AppEnvironment.self) private var env
    @Bindable var viewModel: LibraryViewModel
    let onMenu: () -> Void
    let onOpenItem: (Item) -> Void
    /// Opens Ask with a question already sent ("" → just open).
    let onAsk: (String) -> Void

    @FocusState private var searchFocused: Bool
    @State private var showDateSheet = false
    @State private var showTagsSheet = false
    @State private var tagQuery = ""
    @State private var dateDetent: PresentationDetent = .medium

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            searchField
            if viewModel.allItemsCount > 0 { chipsRow }
            if viewModel.isFiltering { summaryRow }
            content
        }
        .background(PalmyTheme.bg)
        .onAppear {
            if viewModel.focusSearch {
                searchFocused = true
                viewModel.focusSearch = false
            }
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-PalmyOpenDateFilter") {
                viewModel.dateFilter = .custom
                dateDetent = .large
                showDateSheet = true
            }
            if ProcessInfo.processInfo.arguments.contains("-PalmyOpenTagsFilter") {
                showTagsSheet = true
            }
            if ProcessInfo.processInfo.arguments.contains("-PalmyFilteredLibrary") {
                viewModel.dateFilter = .thisMonth
                viewModel.typeFilter = .bills
                viewModel.selectedTags = ["coffee"]
            }
            #endif
        }
        .onChange(of: searchFocused) { _, focused in
            viewModel.searchFocused = focused
        }
        .sheet(isPresented: $showDateSheet) {
            dateFilterSheet
                .presentationDetents([.medium, .large], selection: $dateDetent)
        }
        .sheet(isPresented: $showTagsSheet) {
            allTagsSheet
                .presentationDetents([.medium, .large])
        }
    }

    // MARK: - header

    private var header: some View {
        HStack(spacing: PalmyTheme.Spacing.md) {
            Button(action: onMenu) {
                PalmyMascot(state: .idle, size: 36)
            }
            .frame(width: 44, height: 44)
            .accessibilityLabel("Open menu")
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("Library")
                    .font(PalmyFont.largeTitle)
                    .foregroundStyle(PalmyTheme.fg)
                if viewModel.allItemsCount > 0 {
                    Text("\(viewModel.allItemsCount)")
                        .font(PalmyFont.footnote)
                        .foregroundStyle(PalmyTheme.fgMuted)
                        .tabular()
                }
            }
            Spacer()
        }
        .padding(.horizontal, PalmyTheme.Spacing.lg)
        .padding(.top, PalmyTheme.Spacing.sm)
    }

    // MARK: - search field

    private var searchField: some View {
        HStack(spacing: 10) {
            PalmyIcon(.search, size: 18)
                .foregroundStyle(PalmyTheme.fgMuted)
            TextField(text: $viewModel.query) {
                Text("Search your things…")
            }
            .font(PalmyFont.body)
            .foregroundStyle(PalmyTheme.fg)
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
            .focused($searchFocused)
            .accessibilityLabel("Search")
            if !viewModel.query.isEmpty {
                Button {
                    viewModel.query = ""
                } label: {
                    PalmyIcon(.close, size: 16)
                        .foregroundStyle(PalmyTheme.fgMuted)
                }
                .frame(width: 32, height: 32)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 44)
        .background(PalmyTheme.surface, in: Capsule())
        .overlay(Capsule().strokeBorder(PalmyTheme.border, lineWidth: 0.5))
        .padding(.horizontal, PalmyTheme.Spacing.lg)
        .padding(.top, PalmyTheme.Spacing.md)
    }

    // MARK: - filter chips

    /// Order: date, type, selected tags, unselected top tags, "All tags" —
    /// active filters are always first so they never scroll out of reach.
    private var chipsRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                dateChip
                typeChip
                ForEach(viewModel.selectedTags.sorted(), id: \.self) { tag in
                    filledChip(tag) {
                        viewModel.selectedTags.remove(tag)
                    }
                    .accessibilityLabel("Tag \(tag)")
                }
                ForEach(viewModel.topTags.filter { !viewModel.selectedTags.contains($0) },
                        id: \.self) { tag in
                    Button { viewModel.selectedTags.insert(tag) } label: {
                        chipLabel(tag, filled: false)
                            .filledChipBackground(false)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Tag \(tag)")
                }
                if !viewModel.allTagCounts.isEmpty {
                    Button { showTagsSheet = true } label: {
                        chipLabel(String(localized: "All tags"), filled: false, chevron: true)
                            .filledChipBackground(false)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("All tags")
                }
            }
            .padding(.horizontal, PalmyTheme.Spacing.lg)
            .padding(.vertical, 4)
        }
        .padding(.top, PalmyTheme.Spacing.sm)
    }

    private var dateChip: some View {
        let filled = viewModel.dateFilter != .any
        return HStack(spacing: 0) {
            Button {
                dateDetent = viewModel.dateFilter == .custom ? .large : .medium
                showDateSheet = true
            } label: {
                chipLabel(dateChipTitle, filled: filled, chevron: !filled)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Filter by date")
            if filled {
                chipClear { viewModel.dateFilter = .any }
                    .accessibilityLabel("Clear date filter")
            }
        }
        .filledChipBackground(filled)
    }

    private var typeChip: some View {
        let filled = viewModel.typeFilter != .any
        return HStack(spacing: 0) {
            Menu {
                // Picker-in-Menu renders the native checkmark on the selection.
                Picker(selection: $viewModel.typeFilter) {
                    ForEach(LibraryTypeFilter.allCases, id: \.self) { option in
                        if option == .any || viewModel.count(for: option) > 0 {
                            Label(option == .any ? String(localized: "All types")
                                  : "\(option.title) · \(viewModel.count(for: option))",
                                  image: option == .any ? "ic-library"
                                        : "ic-\(option.icon.rawValue)")
                                .tag(option)
                        }
                    }
                } label: {
                    EmptyView()
                }
                .accessibilityLabel("Filter by type")
            } label: {
                chipLabel(viewModel.typeFilter == .any
                          ? String(localized: "Type")
                          : viewModel.typeFilter.title,
                          filled: filled, chevron: !filled)
            }
            .accessibilityLabel("Filter by type")
            if filled {
                chipClear { viewModel.typeFilter = .any }
                    .accessibilityLabel("Clear type filter")
            }
        }
        .filledChipBackground(filled)
    }

    /// A filled tag chip with its own inline clear button.
    private func filledChip(_ title: String, clear: @escaping () -> Void) -> some View {
        HStack(spacing: 0) {
            Button(action: clear) {
                chipLabel(title, filled: true)
            }
            .buttonStyle(.plain)
            chipClear(action: clear)
                .accessibilityLabel("Clear tag filter")
        }
        .filledChipBackground(true)
    }

    /// 12pt Solar close inside the chip; its own ≥44pt hit area.
    private func chipClear(action: @escaping () -> Void) -> some View {
        Button(action: action) {
            PalmyIcon(.close, size: 12)
                .foregroundStyle(PalmyTheme.onAccent)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.trailing, -16)
        .padding(.vertical, -8)
    }

    private var dateChipTitle: String {
        switch viewModel.dateFilter {
        case .any: String(localized: "Any time")
        case .thisWeek: String(localized: "This week")
        case .thisMonth: String(localized: "This month")
        case .lastMonth: String(localized: "Last month")
        case .thisYear: String(localized: "This year")
        case .custom:
            "\(LibraryViewModel.shortDate(viewModel.customFrom)) – \(LibraryViewModel.shortDate(viewModel.customTo))"
        }
    }

    /// Chip text (+chevron) — the capsule background is applied by
    /// `filledChipBackground` so a clear button can live inside the same pill.
    private func chipLabel(_ title: String, filled: Bool, chevron: Bool = false) -> some View {
        HStack(spacing: 4) {
            Text(title)
                .font(.system(size: 13, weight: filled ? .semibold : .medium))
            if chevron {
                Text("▾").font(.system(size: 10))
            }
        }
        .foregroundStyle(filled ? PalmyTheme.onAccent : PalmyTheme.fg)
        .padding(.leading, 12)
        .padding(.trailing, filled ? 0 : 12)
        .frame(height: 32)
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }

    // MARK: - summary row

    /// Result count + one-tap reset, under the chips whenever something is
    /// filtered or searched.
    private var summaryRow: some View {
        HStack {
            Text(viewModel.items.count == 1
                 ? String(localized: "1 result")
                 : String(localized: "\(viewModel.items.count) results"))
                .font(PalmyFont.caption)
                .foregroundStyle(PalmyTheme.fgMuted)
                .tabular()
            Spacer()
            Button { viewModel.clearFilters() } label: {
                Text("Clear filters")
                    .font(PalmyFont.caption.weight(.semibold))
                    .foregroundStyle(PalmyTheme.accent)
                    .frame(minHeight: 44)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Clear filters")
        }
        .padding(.horizontal, PalmyTheme.Spacing.lg)
        .padding(.top, 2)
    }

    // MARK: - date sheet

    private var dateFilterSheet: some View {
        NavigationStack {
            List {
                ForEach([LibraryDateFilter.any, .thisWeek, .thisMonth, .lastMonth, .thisYear],
                        id: \.self) { preset in
                    Button {
                        viewModel.dateFilter = preset
                        showDateSheet = false
                    } label: {
                        HStack {
                            Text(presetTitle(preset))
                                .foregroundStyle(PalmyTheme.fg)
                            Spacer()
                            if viewModel.dateFilter == preset {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(PalmyTheme.accent)
                            }
                        }
                    }
                }
                Section {
                    Button {
                        viewModel.dateFilter = .custom
                        dateDetent = .large
                    } label: {
                        HStack {
                            Text("Custom range…")
                                .foregroundStyle(PalmyTheme.fg)
                            Spacer()
                            if viewModel.dateFilter == .custom {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(PalmyTheme.accent)
                            }
                        }
                    }
                    if viewModel.dateFilter == .custom {
                        DatePicker("From", selection: $viewModel.customFrom,
                                   displayedComponents: .date)
                        DatePicker("To", selection: $viewModel.customTo,
                                   in: viewModel.customFrom...,
                                   displayedComponents: .date)
                    }
                }
            }
            .navigationTitle("When")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Clear") {
                        viewModel.dateFilter = .any
                        showDateSheet = false
                    }
                    .accessibilityLabel("Clear date filter")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { showDateSheet = false }
                }
            }
        }
        .presentationBackground(PalmyTheme.bg)
    }

    // MARK: - all tags sheet

    /// Every tag with its use count — searchable, multi-select, AND semantics.
    private var allTagsSheet: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(filteredTags, id: \.name) { tag in
                        Button {
                            if viewModel.selectedTags.contains(tag.name) {
                                viewModel.selectedTags.remove(tag.name)
                            } else {
                                viewModel.selectedTags.insert(tag.name)
                            }
                        } label: {
                            HStack {
                                Text(tag.name)
                                    .foregroundStyle(PalmyTheme.fg)
                                Text("· \(tag.count)")
                                    .foregroundStyle(PalmyTheme.fgMuted)
                                    .tabular()
                                Spacer()
                                if viewModel.selectedTags.contains(tag.name) {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 14, weight: .semibold))
                                        .foregroundStyle(PalmyTheme.accent)
                                }
                            }
                        }
                        .accessibilityLabel("Tag \(tag.name)")
                    }
                } footer: {
                    Text("Showing items with all selected tags")
                }
            }
            .searchable(text: $tagQuery, placement: .navigationBarDrawer,
                        prompt: Text("Search tags"))
            .navigationTitle("All tags")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Clear") {
                        viewModel.selectedTags = []
                        showTagsSheet = false
                    }
                    .accessibilityLabel("Clear tag filters")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { showTagsSheet = false }
                }
            }
        }
        .presentationBackground(PalmyTheme.bg)
    }

    private var filteredTags: [(name: String, count: Int)] {
        let q = tagQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return viewModel.allTagCounts }
        return viewModel.allTagCounts.filter { $0.name.lowercased().contains(q) }
    }

    private func presetTitle(_ p: LibraryDateFilter) -> LocalizedStringKey {
        switch p {
        case .any: "Any time"
        case .thisWeek: "This week"
        case .thisMonth: "This month"
        case .lastMonth: "Last month"
        case .thisYear: "This year"
        case .custom: "Custom range…"
        }
    }

    // MARK: - list

    @ViewBuilder private var content: some View {
        if viewModel.allItemsCount == 0 {
            VStack(spacing: PalmyTheme.Spacing.lg) {
                Spacer()
                EmptyStateView(section: .library)
                Spacer()
            }
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10, pinnedViews: []) {
                    if viewModel.items.isEmpty && viewModel.isFiltering {
                        noResults
                    } else {
                        ForEach(viewModel.groups, id: \.title) { group in
                            if viewModel.groups.count > 1 {
                                Text(group.title)
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(PalmyTheme.fgMuted)
                                    .padding(.top, 10)
                            }
                            ForEach(group.items, id: \.id) { item in
                                Button { onOpenItem(item) } label: { card(item) }
                                    .buttonStyle(.plain)
                            }
                        }
                    }
                    if !viewModel.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        askRow
                    }
                }
                .padding(.horizontal, PalmyTheme.Spacing.lg)
                .padding(.top, 6)
                .padding(.bottom, 140)
            }
            .scrollDismissesKeyboard(.interactively)
        }
    }

    private var noResults: some View {
        VStack(spacing: PalmyTheme.Spacing.md) {
            PalmyMascot(state: .sleepy, size: 88)
            Text("Nothing matches.")
                .font(PalmyFont.body)
                .foregroundStyle(PalmyTheme.fg)
            if viewModel.hasFilters {
                Button { viewModel.clearFilters() } label: {
                    Text("Clear filters")
                        .font(PalmyFont.body.weight(.semibold))
                        .foregroundStyle(PalmyTheme.onAccent)
                        .frame(height: 44).padding(.horizontal, 20)
                        .background(PalmyTheme.accent, in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear filters")
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 40)
    }

    private var askRow: some View {
        Button {
            onAsk(viewModel.query.trimmingCharacters(in: .whitespacesAndNewlines))
        } label: {
            HStack(spacing: 10) {
                PalmyMascot(state: .idle, size: 28)
                Text("Ask Palmy: “\(viewModel.query.trimmingCharacters(in: .whitespacesAndNewlines))”")
                    .font(PalmyFont.body)
                    .foregroundStyle(PalmyTheme.accent)
                    .lineLimit(1)
                Spacer(minLength: 4)
            }
            .padding(.horizontal, 14)
            .frame(height: 52)
            .background(PalmyTheme.accentSoft, in: RoundedRectangle(cornerRadius: 14))
        }
        .buttonStyle(.plain)
        .padding(.top, 6)
        .accessibilityLabel("Ask Palmy")
    }

    // MARK: - card

    private func card(_ item: Item) -> some View {
        HStack(alignment: .top, spacing: 12) {
            thumbnail(item)
            VStack(alignment: .leading, spacing: 4) {
                Text(highlighted(displayTitle(item)))
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(PalmyTheme.fg)
                    .lineLimit(1)
                let tags = viewModel.tagsByItem[item.id] ?? []
                if !tags.isEmpty {
                    HStack(spacing: 6) {
                        ForEach(tags.prefix(3), id: \.id) { tag in
                            Text(tag.name)
                                .font(.system(size: 12))
                                .foregroundStyle(PalmyTheme.fg)
                                .padding(.horizontal, 8).padding(.vertical, 2)
                                .background(PalmyTheme.accentSoft, in: Capsule())
                        }
                    }
                }
                if let snip = viewModel.snippet(item) {
                    Text(highlighted(snip))
                        .font(PalmyFont.caption)
                        .foregroundStyle(PalmyTheme.fgMuted)
                        .lineLimit(2)
                }
                HStack(spacing: 6) {
                    if let status = viewModel.billStatus(item) {
                        Text(status.text)
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(status.overdue ? PalmyTheme.danger : PalmyTheme.fg)
                            .lineLimit(1).fixedSize()
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .background(status.overdue ? PalmyTheme.dangerSoft : PalmyTheme.accentSoft,
                                        in: RoundedRectangle(cornerRadius: 9))
                    } else {
                        Text(viewModel.dateLine(item))
                            .font(PalmyFont.caption)
                            .foregroundStyle(PalmyTheme.fgMuted)
                            .lineLimit(1)
                    }
                    if item.kind == .note && item.source == .voice {
                        waveform
                    }
                }
            }
            Spacer(minLength: 6)
            if let amount = viewModel.fieldsByItem[item.id]?.value("amount")?.value {
                Text(amount)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(PalmyTheme.fg)
                    .tabular()
                    .minimumScaleFactor(0.7)
                    .lineLimit(1)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .palmyCard()
    }

    private func displayTitle(_ item: Item) -> String {
        if item.kind == .travel {
            let route = viewModel.route(item)
            if route != item.title || !route.isEmpty { return route }
        }
        if !item.title.isEmpty { return item.title }
        switch item.kind {
        case .bill, .receipt: return String(localized: "Bill")
        case .travel: return String(localized: "Trip")
        case .document: return String(localized: "Document")
        case .note: return String(localized: "Note")
        case .photo, .other: return String(localized: "Item")
        }
    }

    @ViewBuilder private func thumbnail(_ item: Item) -> some View {
        ZStack(alignment: .bottomTrailing) {
            if let data = viewModel.thumbnails[item.id], let img = UIImage(data: data) {
                Image(uiImage: img)
                    .resizable().scaledToFill()
            } else {
                PalmyIcon(Self.kindIcon(item.kind), size: 22)
                    .foregroundStyle(PalmyTheme.accent)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(PalmyTheme.accentSoft)
            }
            if viewModel.pdfItemIds.contains(item.id) {
                Text("PDF")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(PalmyTheme.onAccent)
                    .padding(.horizontal, 4).padding(.vertical, 1)
                    .background(PalmyTheme.accent, in: RoundedRectangle(cornerRadius: 4))
                    .padding(3)
            }
        }
        .frame(width: 56, height: 56)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8)
            .strokeBorder(PalmyTheme.border, lineWidth: 0.5))
    }

    static func kindIcon(_ kind: ItemKind) -> PalmyIconName {
        switch kind {
        case .bill, .receipt: .bills
        case .travel: .travel
        case .document: .docs
        case .note: .notes
        case .photo, .other: .docs
        }
    }

    /// Bold every query term occurrence (case-insensitive).
    private func highlighted(_ text: String) -> AttributedString {
        var s = AttributedString(text)
        for term in viewModel.queryTerms where !term.isEmpty {
            var searchStart = s.startIndex
            while let range = s[searchStart...].range(of: term,
                                                      options: [.caseInsensitive, .diacriticInsensitive]) {
                s[range].inlinePresentationIntent = .stronglyEmphasized
                searchStart = range.upperBound
            }
        }
        return s
    }

    /// Accent bars for voice notes.
    private var waveform: some View {
        HStack(alignment: .center, spacing: 2) {
            ForEach(Array([6, 10, 14, 8, 5, 11, 15, 7].enumerated()), id: \.offset) { _, h in
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(PalmyTheme.accent)
                    .frame(width: 3, height: CGFloat(h))
            }
        }
        .frame(height: 16)
    }
}

private extension View {
    /// Chip capsule: accent when the filter is active, surface + hairline else.
    func filledChipBackground(_ filled: Bool) -> some View {
        background(filled ? PalmyTheme.accent : PalmyTheme.surface, in: Capsule())
            .overlay(Capsule().strokeBorder(filled ? .clear : PalmyTheme.border,
                                            lineWidth: 0.5))
    }
}
