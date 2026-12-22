import SwiftUI
import PDFKit
import PalmyCore

/// Library — one home for everything Palmy keeps: instant local search,
/// tag and date filters, and Ask beside local search results.
struct LibraryView: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dynamicTypeSize) private var typeSize
    @Bindable var viewModel: LibraryViewModel
    /// Overdue reminders count for the header bell's dot.
    var overdue = 0
    let onMenu: () -> Void
    let onBell: () -> Void
    let onOpenItem: (Item) -> Void
    let onNewNote: () -> Void
    let onAsk: (String) -> Void
    /// Opens the paywall (quota-paused semantic search, usage meters).
    var onUpgrade: () -> Void = {}

    @FocusState private var searchFocused: Bool
    @State private var showDateSheet = false
    @State private var showTagsSheet = false
    @State private var tagQuery = ""
    @State private var dateDetent: PresentationDetent = .medium
    @State private var editingItem: Item?
    @State private var tagItem: Item?
    @State private var remindItem: Item?
    @State private var deletedInfo: (ids: Set<UUID>, since: Date)?
    @State private var renameTarget: Tag?
    @State private var renameText = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            searchControls
            if viewModel.allItemsCount > 0 { chipsRow }
            if viewModel.isFiltering { summaryRow }
            if !viewModel.selecting, !searchQuestion.isEmpty {
                askRow(question: searchQuestion)
            }
            content
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if viewModel.selecting { selectBar }
        }
        .background(PalmyTheme.bg)
        .dismissKeyboardOnTap()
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
        } // PROBE-REMOVE
        .sheet(item: $editingItem) { item in
            let isNote = viewModel.usesNoteLayout(item)
            let userEdited = viewModel.fieldsByItem[item.id]?.value("userEdited") != nil
            let summary = isNote && userEdited && item.summary != item.rawText ? item.summary : ""
            NoteEditSheet(
                title: isNote && !userEdited && item.kind != .note
                    ? NoteFormatter.noteTitle(from: item.rawText) : item.title,
                body: isNote || item.summary.isEmpty ? item.rawText : item.summary,
                summary: isNote ? summary : nil) { title, body, summary in
                    Task {
                        let vm = ItemDetailViewModel(item: item, db: env.db,
                                                     repo: env.repo,
                                                     filesDir: env.filesDir,
                                                     now: env.now)
                        try? await vm.saveEditedContent(title: title, body: body, noteSummary: summary)
                    }
                }
        }
        .sheet(isPresented: $bulkTag) {
            AddTagSheet(
                allTagNames: viewModel.allTagCounts.map(\.name),
                onItem: []) { name in
                    let ids = viewModel.selected
                    viewModel.selecting = false
                    Task {
                        for id in ids {
                            try? env.repo.addTag(itemId: id, name: name,
                                                 origin: .user, deviceId: env.deviceId,
                                                 now: env.now())
                        }
                    }
                }
        }
        .sheet(item: $tagItem) { item in
            AddTagSheet(
                allTagNames: viewModel.allTagCounts.map(\.name),
                onItem: Set((viewModel.tagsByItem[item.id] ?? []).map(\.name))) { name in
                    Task {
                        try? env.repo.addTag(itemId: item.id, name: name,
                                             origin: .user, deviceId: env.deviceId,
                                             now: env.now())
                    }
                }
        }
        .sheet(item: $remindItem) { item in
            RemindMeSheet(initial: env.now(), now: env.now,
                          onPick: { date in
                              Task {
                                  let vm = ItemDetailViewModel(item: item, db: env.db,
                                                               repo: env.repo,
                                                               filesDir: env.filesDir,
                                                               now: env.now)
                                  try? await vm.setReminder(fireAt: date)
                                  await env.rescheduleNotifications()
                              }
                          },
                          onRemove: nil)
        }
        .alert("Rename tag", isPresented: Binding(
            get: { renameTarget != nil },
            set: { if !$0 { renameTarget = nil } })) {
            TextField("Tag name", text: $renameText)
            Button("Cancel", role: .cancel) {}
            Button("Save") {
                if let tag = renameTarget {
                    try? env.repo.renameTag(tagId: tag.id, to: renameText,
                                            deviceId: env.deviceId, now: env.now())
                }
            }
        }
    }

    // MARK: - header

    private var header: some View {
        MainTabHeader(overdue: overdue, onMenu: onMenu, onBell: onBell) {
            HStack(spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(viewModel.gridView ? "Files" : "Library")
                        .font(PalmyFont.largeTitle)
                        .foregroundStyle(PalmyTheme.fg)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                    if viewModel.allItemsCount > 0 {
                        Text("\(viewModel.allItemsCount)")
                            .font(PalmyFont.footnote)
                            .foregroundStyle(PalmyTheme.fgMuted)
                            .tabular()
                    }
                }
                .layoutPriority(1)
                Spacer(minLength: 0)
                viewToggle
                selectToggle
            }
        }
    }

    private var viewToggle: some View {
        Button {
            withAnimation(PalmyTheme.spring) { viewModel.gridView.toggle() }
        } label: {
            PalmyIcon(viewModel.gridView ? .checklist : .grid, size: 20)
                .foregroundStyle(PalmyTheme.fg)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(viewModel.gridView ? "Show as list" : "Show files grid")
        .accessibilityIdentifier("libraryViewToggle")
    }

    private var selectToggle: some View {
        let title = viewModel.selecting ? String(localized: "Done") : String(localized: "Select")
        return Button {
            searchFocused = false
            withAnimation(PalmyTheme.spring) { viewModel.selecting.toggle() }
        } label: {
            ViewThatFits(in: .horizontal) {
                Text(title).font(PalmyFont.body.weight(.medium))
                PalmyIcon(viewModel.selecting ? .checkRead : .checkCircle, size: 22)
            }
            .foregroundStyle(PalmyTheme.fg)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityIdentifier("librarySelectToggle")
    }

    /// Semantic-only hits below the keyword results — keyword order untouched.
    @ViewBuilder private var semanticSection: some View {
        Section {
            if let until = viewModel.semanticPausedUntil, !env.isPro {
                Button { onUpgrade() } label: {
                    HStack(spacing: 10) {
                        PalmyIcon(.search, size: 18)
                            .foregroundStyle(PalmyTheme.fgMuted)
                        Text("Search by meaning is paused until \(until.formatted(.dateTime.weekday(.wide))) — Upgrade")
                            .font(PalmyFont.footnote)
                            .foregroundStyle(PalmyTheme.fg)
                            .lineLimit(2)
                        Spacer()
                    }
                    .frame(minHeight: 44)
                }
                .buttonStyle(.plain)
                .listRowSeparator(.hidden)
                .accessibilityIdentifier("semanticPausedRow")
            }
            if viewModel.semanticLoading {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Looking for meaning…")
                        .font(PalmyFont.footnote)
                        .foregroundStyle(PalmyTheme.fgMuted)
                }
                .listRowSeparator(.hidden)
            }
            ForEach(viewModel.semanticItems, id: \.id) { item in
                Button { onOpenItem(item) } label: { card(item) }
                    .buttonStyle(.plain)
                    .listRowInsets(EdgeInsets(top: 0, leading: 8,
                                              bottom: 0, trailing: 8))
                    .listRowSeparatorTint(PalmyTheme.border)
            }
        } header: {
            Text("Related by meaning")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(PalmyTheme.fgMuted)
                .textCase(nil)
        }
    }

    // MARK: - search field

    private var searchControls: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: PalmyTheme.Spacing.sm))
            : AnyLayout(HStackLayout(spacing: PalmyTheme.Spacing.sm))
        return layout {
            searchField
            if !viewModel.selecting {
                Button {
                    searchFocused = false
                    onNewNote()
                } label: {
                    HStack(spacing: 6) {
                        PalmyIcon(.documentAdd, size: 18)
                        Text("New note")
                            .font(PalmyFont.footnote.weight(.semibold))
                    }
                    .foregroundStyle(PalmyTheme.fg)
                    .padding(.horizontal, PalmyTheme.Spacing.md)
                    .fixedSize(horizontal: !typeSize.isAccessibilitySize, vertical: false)
                    .frame(minWidth: 44, minHeight: 44)
                    .background(PalmyTheme.surface, in: Capsule())
                    .overlay(Capsule().strokeBorder(PalmyTheme.border, lineWidth: 0.5))
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("libraryNewNote")
            }
        }
        .padding(.horizontal, PalmyTheme.Spacing.lg)
        .padding(.top, PalmyTheme.Spacing.md)
    }

    private var searchField: some View {
        HStack(spacing: 10) {
            PalmyIcon(.search, size: 18)
                .foregroundStyle(PalmyTheme.fgMuted)
            TextField(text: $viewModel.query) {
                Text("Search your things…")
            }
            .onSubmit { viewModel.submitSearch() }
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
        .frame(minHeight: 44)
        .background(PalmyTheme.surface, in: Capsule())
        .overlay(Capsule().strokeBorder(PalmyTheme.border, lineWidth: 0.5))
    }

    // MARK: - filter chips

    /// Order: date, type, selected tags, unselected top tags, "All tags" —
    /// active filters are always first so they never scroll out of reach.
    private var chipsRow: some View {
        // `.frame(maxWidth:)` clamps the reported size to the proposal —
        // without it this ScrollView leaks its content's ideal width up
        // through the shell's ZStack and blows the whole screen out to ~1k pt.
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
                        chipBody(tag, filled: false)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Tag \(tag)")
                }
                if !viewModel.allTagCounts.isEmpty {
                    Button { showTagsSheet = true } label: {
                        chipBody(String(localized: "All tags"), filled: false, chevron: true)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("All tags")
                }
            }
            .padding(.horizontal, PalmyTheme.Spacing.lg)
            .padding(.vertical, 4)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, PalmyTheme.Spacing.sm)
    }

    private var dateChip: some View {
        let filled = viewModel.dateFilter != .any
        return Button {
            dateDetent = viewModel.dateFilter == .custom ? .large : .medium
            showDateSheet = true
        } label: {
            chipBody(dateChipTitle, filled: filled, chevron: !filled)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Filter by date")
        .overlay(alignment: .trailing) {
            clearOverlay(filled, label: "Clear date filter") {
                viewModel.dateFilter = .any
            }
        }
    }

    private var typeChip: some View {
        let filled = viewModel.typeFilter != .any
        return Menu {
            // Picker-in-Menu renders the native checkmark + selected trait.
            Picker(selection: $viewModel.typeFilter) {
                ForEach(LibraryTypeFilter.allCases, id: \.self) { option in
                    if option == .any || viewModel.count(for: option) > 0 {
                        Label(option.title,
                              image: option == .any ? "ic-library"
                                    : "ic-\(option.icon.rawValue)")
                            .tag(option)
                    }
                }
            } label: {
                EmptyView()
            }
        } label: {
            chipBody(viewModel.typeFilter == .any
                     ? String(localized: "Type")
                     : viewModel.typeFilter.title,
                     filled: filled, chevron: !filled)
        }
        .accessibilityLabel("Filter by type")
        .overlay(alignment: .trailing) {
            clearOverlay(filled, label: "Clear type filter") {
                viewModel.typeFilter = .any
            }
        }
    }

    /// A filled tag chip with its own inline clear button.
    private func filledChip(_ title: String, clear: @escaping () -> Void) -> some View {
        Button(action: clear) {
            chipBody(title, filled: true)
        }
        .buttonStyle(.plain)
        .overlay(alignment: .trailing) {
            clearOverlay(true, label: "Clear tag filter", action: clear)
        }
    }

    /// Invisible ≥44pt hit area over the × without growing the capsule.
    @ViewBuilder
    private func clearOverlay(_ show: Bool, label: String,
                              action: @escaping () -> Void) -> some View {
        if show {
            Color.clear
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
                .onTapGesture(perform: action)
                .accessibilityLabel(label)
                .accessibilityAddTraits(.isButton)
        }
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

    /// Chip capsule content: title (+chevron) and — when filled — the 14pt ×,
    /// 6pt after the title, 10pt trailing. 32pt visual height; the clear hit
    /// area is extended invisibly by `clearOverlay`, never by growing the pill.
    private func chipBody(_ title: String, filled: Bool, chevron: Bool = false) -> some View {
        HStack(spacing: 6) {
            HStack(spacing: 4) {
                Text(title)
                    .font(.system(size: 13, weight: filled ? .semibold : .medium))
                    .lineLimit(1)
                    .fixedSize()
                if chevron {
                    Text("▾").font(.system(size: 10))
                }
            }
            if filled {
                PalmyIcon(.close, size: 14)
                    .foregroundStyle(PalmyTheme.onAccent)
            }
        }
        .foregroundStyle(filled ? PalmyTheme.onAccent : PalmyTheme.fg)
        .padding(.leading, 12)
        .padding(.trailing, filled ? 10 : 12)
        .frame(height: 32)
        .contentShape(Rectangle())
        .filledChipBackground(filled)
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
                    ForEach(filteredTagRows, id: \.tag.id) { row in
                        Button {
                            if viewModel.selectedTags.contains(row.tag.name) {
                                viewModel.selectedTags.remove(row.tag.name)
                            } else {
                                viewModel.selectedTags.insert(row.tag.name)
                            }
                        } label: {
                            HStack {
                                Text(row.tag.name)
                                    .foregroundStyle(PalmyTheme.fg)
                                Text("· \(row.count)")
                                    .foregroundStyle(PalmyTheme.fgMuted)
                                    .tabular()
                                Spacer()
                                if viewModel.selectedTags.contains(row.tag.name) {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 14, weight: .semibold))
                                        .foregroundStyle(PalmyTheme.accent)
                                }
                            }
                        }
                        .accessibilityLabel("Tag \(row.tag.name)")
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) {
                                Task {
                                    try? env.repo.deleteTag(tagId: row.tag.id,
                                                            now: env.now())
                                }
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                            Button {
                                renameText = row.tag.name
                                renameTarget = row.tag
                            } label: {
                                Label("Rename", systemImage: "pencil")
                            }
                            .tint(PalmyTheme.accent)
                        }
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

    private var filteredTagRows: [(tag: Tag, count: Int)] {
        let q = tagQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return viewModel.allTagsDetailed }
        return viewModel.allTagsDetailed.filter { $0.tag.name.contains(q) }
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

    /// Swipe/context-menu delete: soft-delete the item with its reminders and
    /// attachments, reschedule, and offer Undo.
    private func delete(_ item: Item) {
        Task {
            let since = try? env.repo.softDeleteCascade(id: item.id)
            if let since {
                try? await env.syncEngine?.enqueuePendingPurge(since: since)
            }
            await env.rescheduleNotifications()
            if let since { deletedInfo = ([item.id], since) }
        }
    }

    private var deleteToast: some View {
        HStack(spacing: 12) {
            Text(deletedInfo?.ids.count == 1
                 ? String(localized: "Item deleted") : String(localized: "Items deleted"))
                .font(PalmyFont.body.weight(.semibold))
                .foregroundStyle(PalmyTheme.fg)
            Spacer()
            Button {
                if let info = deletedInfo {
                    Task {
                        for id in info.ids { try? env.repo.restore(id: id, deletedSince: info.since) }
                        await env.rescheduleNotifications()
                    }
                }
                deletedInfo = nil
            } label: {
                Text("Undo")
                    .font(PalmyFont.body.weight(.semibold))
                    .foregroundStyle(PalmyTheme.accent)
                    .frame(minWidth: 44, minHeight: 44)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Undo delete")
        }
        .padding(.leading, 16).padding(.trailing, 8)
        .frame(height: 52)
        .background(PalmyTheme.surfaceRaised,
                    in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14)
            .strokeBorder(PalmyTheme.border, lineWidth: 0.5))
        .padding(.horizontal, PalmyTheme.Spacing.lg)
        .onAppear {
            Task {
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                await MainActor.run {
                    if deletedInfo != nil { deletedInfo = nil }
                }
            }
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
            ZStack(alignment: .bottom) {
                if showSuggestions {
                    suggestionsPanel
                } else if viewModel.gridView {
                    filesGrid
                } else {
                List {
                    if viewModel.items.isEmpty && viewModel.isFiltering {
                        noResults
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                            .listRowInsets(EdgeInsets())
                    }
                    ForEach(viewModel.visibleGroups, id: \.title) { group in
                        Section {
                            ForEach(group.items, id: \.id) { item in
                                Button { rowTapped(item) } label: {
                                    HStack(spacing: 10) {
                                        if viewModel.selecting {
                                            Image(systemName: viewModel.selected.contains(item.id)
                                                  ? "checkmark.circle.fill" : "circle")
                                                .foregroundStyle(viewModel.selected.contains(item.id)
                                                                 ? PalmyTheme.accent : PalmyTheme.fgMuted)
                                                .font(.system(size: 20))
                                        }
                                        card(item)
                                    }
                                }
                                    .buttonStyle(.plain)
                                    .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                        Button(role: .destructive) {
                                            delete(item)
                                        } label: {
                                            Label("Delete", systemImage: "trash")
                                        }
                                    }
                                    .swipeActions(edge: .leading, allowsFullSwipe: true) {
                                        Button { editingItem = item } label: {
                                            Label("Edit", systemImage: "pencil")
                                        }
                                        .tint(PalmyTheme.accent)
                                    }
                                    .contextMenu {
                                        Button { editingItem = item } label: {
                                            Label("Edit", systemImage: "pencil")
                                        }
                                        Button { tagItem = item } label: {
                                            Label("Add tag…", systemImage: "tag")
                                        }
                                        Button { remindItem = item } label: {
                                            Label("Remind me…", systemImage: "bell")
                                        }
                                        ShareLink(item: item.rawText.isEmpty
                                                  ? item.title : item.rawText) {
                                            Label("Share", systemImage: "square.and.arrow.up")
                                        }
                                        Divider()
                                        Button(role: .destructive) {
                                            delete(item)
                                        } label: {
                                            Label("Delete", systemImage: "trash")
                                        }
                                    }
                                    .listRowInsets(EdgeInsets(top: 0, leading: 8,
                                                              bottom: 0, trailing: 8))
                                    .listRowSeparatorTint(PalmyTheme.border)
                            }
                        } header: {
                            Text(group.title)
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(PalmyTheme.fgMuted)
                                .lineLimit(1)
                                .textCase(nil)
                        }
                    }
                    if viewModel.hasMore && viewModel.query.isEmpty {
                        Button { viewModel.loadMore() } label: {
                            Text("Load more")
                                .font(PalmyFont.body.weight(.medium))
                                .foregroundStyle(PalmyTheme.accent)
                                .frame(maxWidth: .infinity, minHeight: 44)
                        }
                        .buttonStyle(.plain)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                    }
                    if viewModel.semanticLoading || !viewModel.semanticItems.isEmpty
                        || viewModel.semanticPausedUntil != nil {
                        semanticSection
                    }
                    Color.clear.frame(height: 80)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
                .listStyle(.insetGrouped)
                .scrollContentBackground(.hidden)
                .scrollDismissesKeyboard(.interactively)
                .refreshable {
                    await env.syncNow()
                }
                }
                if !viewModel.selecting && deletedInfo != nil {
                    deleteToast
                        .padding(.bottom, 84)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(PalmyTheme.spring, value: deletedInfo != nil)
            .animation(PalmyTheme.spring, value: viewModel.selecting)
        }
    }

    /// Row tap: in select mode toggles the checkbox, else opens the item.
    private func rowTapped(_ item: Item) {
        if viewModel.selecting {
            if viewModel.selected.contains(item.id) {
                viewModel.selected.remove(item.id)
            } else {
                viewModel.selected.insert(item.id)
            }
        } else {
            onOpenItem(item)
        }
    }

    /// Suggestions replace the list while the field is focused and empty.
    private var showSuggestions: Bool {
        searchFocused
            && viewModel.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !viewModel.selecting
    }

    /// Recent searches (last 10, with Clear), top tags, type shortcuts.
    @ViewBuilder private var suggestionsPanel: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: PalmyTheme.Spacing.lg) {
                if !viewModel.recentSearches.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("Recent searches")
                                .font(PalmyFont.caption)
                                .foregroundStyle(PalmyTheme.fgMuted)
                            Spacer()
                            Button { viewModel.clearRecentSearches() } label: {
                                Text("Clear")
                                    .font(PalmyFont.caption)
                                    .foregroundStyle(PalmyTheme.accent)
                            }
                            .buttonStyle(.plain)
                        }
                        ForEach(viewModel.recentSearches, id: \.self) { q in
                            Button {
                                viewModel.query = q
                                viewModel.submitSearch()
                            } label: {
                                HStack(spacing: 10) {
                                    PalmyIcon(.search, size: 15)
                                        .foregroundStyle(PalmyTheme.fgMuted)
                                    Text(q)
                                        .font(PalmyFont.body)
                                        .foregroundStyle(PalmyTheme.fg)
                                    Spacer()
                                }
                                .frame(minHeight: 40)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                if !viewModel.topTags.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Top tags")
                            .font(PalmyFont.caption)
                            .foregroundStyle(PalmyTheme.fgMuted)
                        FlowRow(spacing: 8) {
                            ForEach(viewModel.topTags, id: \.self) { tag in
                                Button {
                                    viewModel.selectedTags.insert(tag)
                                    searchFocused = false
                                } label: { chipBody(tag, filled: false) }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
                VStack(alignment: .leading, spacing: 8) {
                    Text("Types")
                        .font(PalmyFont.caption)
                        .foregroundStyle(PalmyTheme.fgMuted)
                    FlowRow(spacing: 8) {
                        ForEach(LibraryTypeFilter.allCases, id: \.self) { option in
                            if option != .any && viewModel.count(for: option) > 0 {
                                Button {
                                    viewModel.typeFilter = option
                                    searchFocused = false
                                } label: {
                                    chipBody(option.title + " \(viewModel.count(for: option))",
                                             filled: false)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, PalmyTheme.Spacing.lg)
            .padding(.top, PalmyTheme.Spacing.md)
        }
        .scrollDismissesKeyboard(.never)
    }

    /// "Files" grid: 3 square columns of thumbnails, PDF badge, one-line
    /// caption; pinned day headers match the list.
    @ViewBuilder private var filesGrid: some View {
        let cols = [GridItem(.flexible(), spacing: 8),
                    GridItem(.flexible(), spacing: 8),
                    GridItem(.flexible(), spacing: 8)]
        ScrollView {
            LazyVGrid(columns: cols, spacing: 12, pinnedViews: [.sectionHeaders]) {
                ForEach(fileGroups, id: \.title) { group in
                    Section {
                        ForEach(group.items, id: \.id) { item in
                            gridCell(item)
                        }
                    } header: {
                        Text(group.title)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(PalmyTheme.fgMuted)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, PalmyTheme.Spacing.lg)
                            .padding(.vertical, 6)
                            .background(PalmyTheme.bg)
                    }
                }
            }
            .padding(.horizontal, 8)
        }
        .scrollDismissesKeyboard(.interactively)
        .refreshable { await env.syncNow() }
    }

    /// fileItems grouped by day like the list.
    private var fileGroups: [(title: String, items: [Item])] {
        viewModel.visibleGroups.compactMap { g in
            let files = g.items.filter {
                viewModel.thumbnails[$0.id] != nil || viewModel.pdfItemIds.contains($0.id)
            }
            return files.isEmpty ? nil : (g.title, files)
        }
    }

    @ViewBuilder private func gridCell(_ item: Item) -> some View {
        Button { rowTapped(item) } label: {
            VStack(alignment: .leading, spacing: 4) {
                PalmyTheme.surfaceRaised
                    .aspectRatio(1, contentMode: .fit)
                    .overlay {
                        if let data = viewModel.thumbnails[item.id],
                           let img = UIImage(data: data) {
                            Image(uiImage: img)
                                .resizable()
                                .scaledToFill()
                        } else {
                            LibraryDocumentPreview(url: viewModel.pdfURLs[item.id],
                                                   snippet: viewModel.preview(item))
                        }
                    }
                    .clipped()
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(alignment: .topTrailing) {
                    if viewModel.pdfItemIds.contains(item.id) {
                        Text("PDF")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(PalmyTheme.onAccent)
                            .padding(.horizontal, 5).padding(.vertical, 2)
                            .background(PalmyTheme.accent, in: Capsule())
                            .padding(6)
                    }
                }
                .overlay(alignment: .topLeading) {
                    if viewModel.selecting {
                        Image(systemName: viewModel.selected.contains(item.id)
                              ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 18))
                            .foregroundStyle(viewModel.selected.contains(item.id)
                                             ? PalmyTheme.accent : PalmyTheme.fgMuted)
                            .padding(6)
                    }
                }
                Text(item.title)
                    .font(.system(size: 12))
                    .foregroundStyle(PalmyTheme.fg)
                    .lineLimit(1)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(item.title.isEmpty ? String(localized: "Untitled") : item.title)
        .accessibilityAddTraits(viewModel.selected.contains(item.id) ? .isSelected : [])
    }

    /// Bottom action bar while selecting: Tag / Delete (Undo) / count.
    @ViewBuilder private var selectBar: some View {
        HStack {
            Button { bulkTag = true } label: {
                Label("Tag", systemImage: "tag")
                    .font(PalmyFont.body.weight(.medium))
                    .frame(minWidth: 44, minHeight: 44)
            }
            .buttonStyle(.plain)
            .disabled(viewModel.selected.isEmpty)
            .accessibilityIdentifier("libraryBulkTag")
            Spacer()
            Text(viewModel.selected.count == 1
                 ? String(localized: "1 selected")
                 : String(localized: "\(viewModel.selected.count) selected"))
                .font(PalmyFont.footnote)
                .foregroundStyle(PalmyTheme.fgMuted)
                .tabular()
            Spacer()
            Button(role: .destructive) { bulkDelete() } label: {
                Label("Delete", systemImage: "trash")
                    .font(PalmyFont.body.weight(.medium))
                    .foregroundStyle(PalmyTheme.danger)
                    .frame(minWidth: 44, minHeight: 44)
            }
            .buttonStyle(.plain)
            .disabled(viewModel.selected.isEmpty)
            .accessibilityIdentifier("libraryBulkDelete")
        }
        .padding(.horizontal, PalmyTheme.Spacing.lg)
        .frame(height: 52)
        .background(PalmyTheme.surface)
        .overlay(alignment: .top) {
            PalmyTheme.border.frame(height: 0.5)
        }
    }

    @State private var bulkTag = false

    private func bulkDelete() {
        let ids = viewModel.selected
        guard !ids.isEmpty else { return }
        viewModel.selecting = false
        Task {
            let deleteStart = env.now()
            var deleted: Set<UUID> = []
            var storedSince: Date?
            for id in ids {
                if let since = try? env.repo.softDeleteCascade(id: id, now: deleteStart) {
                    deleted.insert(id)
                    storedSince = since
                }
            }
            guard let storedSince else { return }
            try? await env.syncEngine?.enqueuePendingPurge(since: storedSince)
            await env.rescheduleNotifications()
            deletedInfo = (ids: deleted, since: storedSince)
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

    private var searchQuestion: String {
        viewModel.query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func askRow(question: String) -> some View {
        let title = Text("Ask Palmy: “\(question)”")
        return Button {
            searchFocused = false
            onAsk(question)
        } label: {
            HStack(spacing: 10) {
                PalmyMascot(state: .idle, size: 28)
                    .accessibilityHidden(true)
                title
                    .font(PalmyFont.body)
                    .foregroundStyle(PalmyTheme.fg)
                    .lineLimit(typeSize.isAccessibilitySize ? 3 : 1)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 4)
            }
            .padding(.horizontal, PalmyTheme.Spacing.md)
            .padding(.vertical, PalmyTheme.Spacing.sm)
            .frame(minHeight: 48)
            .background(PalmyTheme.accentSoft, in: RoundedRectangle(cornerRadius: PalmyTheme.Radius.card))
        }
        .buttonStyle(.plain)
        .padding(.horizontal, PalmyTheme.Spacing.lg)
        .accessibilityLabel(title)
        .accessibilityIdentifier("libraryAskQuery")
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
                        ForEach(tags.prefix(2), id: \.id) { tag in
                            Text(tag.name)
                                .font(.system(size: 12))
                                .lineLimit(1)
                                .foregroundStyle(PalmyTheme.fg)
                                .padding(.horizontal, 8).padding(.vertical, 2)
                                .background(PalmyTheme.accentSoft, in: Capsule())
                        }
                        if tags.count > 2 {
                            Text("+\(tags.count - 2)")
                                .font(.system(size: 12))
                                .foregroundStyle(PalmyTheme.fgMuted)
                        }
                    }
                }
                if let snip = viewModel.preview(item) {
                    Text(highlighted(snip))
                        .font(PalmyFont.caption)
                        .foregroundStyle(PalmyTheme.fgMuted)
                        .lineLimit(2)
                }
                HStack(spacing: 6) {
                    if !viewModel.usesNoteLayout(item) && viewModel.quotaPausedItems.contains(item.id) {
                        Text("AI limit reached")
                            .font(PalmyFont.caption)
                            .foregroundStyle(PalmyTheme.fgMuted)
                    } else if !viewModel.usesNoteLayout(item) && (item.status == .captured || item.status == .processing)
                                && item.summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        HStack(spacing: 4) {
                            ProgressView().controlSize(.mini)
                            Text("Reading…")
                                .font(.system(size: 11))
                                .foregroundStyle(PalmyTheme.fgMuted)
                        }
                    }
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
                    if viewModel.usesNoteLayout(item) && item.source == .voice {
                        waveform
                    }
                }
            }
            Spacer(minLength: 6)
            if let amount = viewModel.displayFields(item).value("amount")?.value {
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
        .contentShape(Rectangle())
    }

    private func displayTitle(_ item: Item) -> String {
        if viewModel.usesNoteLayout(item) {
            let edited = viewModel.fieldsByItem[item.id]?.value("userEdited") != nil
            let title = edited || item.kind == .note ? item.title : NoteFormatter.noteTitle(from: item.rawText)
            return title.isEmpty ? String(localized: "Note") : title
        }
        if item.kind == .travel {
            let route = viewModel.route(item)
            if route != item.title || !route.isEmpty { return route }
        }
        if !item.title.isEmpty { return NoteFormatter.title(item.title) }
        switch item.kind {
        case .bill, .receipt: return String(localized: "Bill")
        case .travel: return String(localized: "Trip")
        case .document: return String(localized: "Document")
        case .note: return String(localized: "Note")
        case .meeting: return String(localized: "Meeting")
        case .photo, .other: return String(localized: "Item")
        }
    }

    @ViewBuilder private func thumbnail(_ item: Item) -> some View {
        ZStack(alignment: .bottomTrailing) {
            if let data = viewModel.thumbnails[item.id], let img = UIImage(data: data) {
                Image(uiImage: img)
                    .resizable().scaledToFill()
            } else {
                PalmyIcon(Self.kindIcon(viewModel.usesNoteLayout(item) ? .note : item.kind), size: 22)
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
        case .meeting: .soundwave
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

private struct LibraryDocumentPreview: View {
    let url: URL?
    let snippet: String?
    @State private var pageData: Data?

    var body: some View {
        GeometryReader { geometry in
            if let pageData, let page = UIImage(data: pageData) {
                Image(uiImage: page)
                    .resizable()
                    .scaledToFit()
                    .frame(width: geometry.size.width - 16, height: geometry.size.height - 16)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(alignment: .leading, spacing: PalmyTheme.Spacing.xs) {
                    PalmyIcon(.docs, size: 22, tint: PalmyTheme.fgMuted)
                    if let snippet, !snippet.isEmpty {
                        Text(snippet)
                            .font(PalmyFont.caption)
                            .foregroundStyle(PalmyTheme.fgMuted)
                            .lineLimit(3)
                            .multilineTextAlignment(.leading)
                    }
                }
                .padding(.horizontal, PalmyTheme.Spacing.sm)
                .padding(.top, PalmyTheme.Spacing.xl)
                .padding(.bottom, PalmyTheme.Spacing.sm)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .background(PalmyTheme.surfaceRaised,
                            in: RoundedRectangle(cornerRadius: PalmyTheme.Radius.control))
                .overlay {
                    RoundedRectangle(cornerRadius: PalmyTheme.Radius.control)
                        .strokeBorder(PalmyTheme.border, lineWidth: 0.5)
                }
                .padding(.horizontal, PalmyTheme.Spacing.md)
                .padding(.vertical, PalmyTheme.Spacing.sm)
            }
        }
        .accessibilityHidden(true)
        .background(PalmyTheme.border.opacity(0.45))
        .task(id: url) {
            pageData = nil
            guard let url else { return }
            let data = await Task.detached(priority: .utility) {
                PDFDocument(url: url)?.page(at: 0)?
                    .thumbnail(of: CGSize(width: 384, height: 384), for: .cropBox).pngData()
            }.value
            if !Task.isCancelled { pageData = data }
        }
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
