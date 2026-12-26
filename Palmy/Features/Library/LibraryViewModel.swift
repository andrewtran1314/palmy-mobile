import Foundation
import Observation
import GRDB
import PalmyCore

/// Date filter for the Library chips row.
enum LibraryDateFilter: Equatable {
    case any, thisWeek, thisMonth, lastMonth, thisYear, custom

    /// Effective date range for SearchQuery.dateRange.
    func range(now: Date, calendar: Calendar, customFrom: Date, customTo: Date) -> ClosedRange<Date>? {
        let startOfToday = calendar.startOfDay(for: now)
        switch self {
        case .any: return nil
        case .thisWeek:
            guard let i = calendar.dateInterval(of: .weekOfYear, for: now)
            else { return startOfToday...now }
            return i.start...i.end.addingTimeInterval(-1)
        case .thisMonth:
            guard let i = calendar.dateInterval(of: .month, for: now)
            else { return startOfToday...now }
            return i.start...i.end.addingTimeInterval(-1)
        case .lastMonth:
            guard let thisMonth = calendar.dateInterval(of: .month, for: now)?.start,
                  let last = calendar.dateInterval(of: .month, for: thisMonth.addingTimeInterval(-1))
            else { return nil }
            return last.start...last.end.addingTimeInterval(-1)
        case .thisYear:
            guard let i = calendar.dateInterval(of: .year, for: now)
            else { return startOfToday...now }
            return i.start...i.end.addingTimeInterval(-1)
        case .custom:
            return min(customFrom, customTo)...max(customFrom, customTo)
        }
    }
}

/// Type chip filter — grouped kinds, not navigation back to per-type sections.
enum LibraryTypeFilter: Equatable, CaseIterable {
    case any, bills, trips, documents, notes, meetings, photos

    var kinds: [ItemKind] {
        switch self {
        case .any: []
        case .bills: [.bill, .receipt]
        case .trips: [.travel]
        case .documents: [.document]
        case .notes: [.note]
        case .meetings: [.meeting]
        case .photos: [.photo, .other]
        }
    }

    var title: String {
        switch self {
        case .any: String(localized: "All types")
        case .bills: String(localized: "Bills & receipts")
        case .trips: String(localized: "Trips")
        case .documents: String(localized: "Documents")
        case .notes: String(localized: "Notes")
        case .meetings: String(localized: "Meetings")
        case .photos: String(localized: "Photos")
        }
    }

    /// Solar icon for the menu row (LibraryView.kindIcon family).
    var icon: PalmyIconName {
        switch self {
        case .any: .library
        case .bills: .bills
        case .trips: .travel
        case .documents: .docs
        case .notes: .notes
        case .meetings: .soundwave
        case .photos: .photos
        }
    }
}

/// Semantic search plumbing: embed the query (gated, cached), score against
/// the local VectorIndex, and keep keyword results untouched.
struct SemanticSearch: Sendable {
    var index: VectorIndex
    var cache: QueryVectorCache
    var embed: @Sendable ([String]) async throws -> [[Float]]
    var isOnline: @Sendable () -> Bool
    /// Lazily (re)load the index — first query and after new extracts.
    var reloadIndex: @Sendable () async -> Void
}

/// Drives the Library: debounced local FTS search + tag/date filters.
@Observable
final class LibraryViewModel {
    private(set) var items: [Item] = []
    private(set) var quotaPausedItems: Set<UUID> = []
    private(set) var fieldsByItem: [UUID: [ExtractedField]] = [:]
    private(set) var tagsByItem: [UUID: [Tag]] = [:]
    private(set) var thumbnails: [UUID: Data] = [:]
    private(set) var attachmentItemIds: Set<UUID> = []
    private(set) var pdfItemIds: Set<UUID> = []
    private(set) var pdfURLs: [UUID: URL] = [:]
    private(set) var topTags: [String] = []
    /// Every tag with its use count, for the "All tags" sheet.
    private(set) var allTagCounts: [(name: String, count: Int)] = []
    /// Tag rows (with ids) for rename/delete management in All tags.
    private(set) var allTagsDetailed: [(tag: Tag, count: Int)] = []
    /// Items per ItemKind (live), for the Type menu's "only existing types".
    private(set) var kindCounts: [ItemKind: Int] = [:]
    private(set) var allItemsCount = 0
    /// Semantic-only hits below the keyword list — never reorders `items`.
    private(set) var semanticItems: [Item] = []
    private(set) var semanticLoading = false
    /// The server 402'd a query embed: keyword results stay, this row
    /// offers the upgrade. Cleared on the next successful (or fresh) search.
    private(set) var semanticPausedUntil: Date? = nil

    var query = "" { didSet { scheduleSearch() } }
    var selectedTags: Set<String> = [] { didSet { scheduleSearch() } }
    var dateFilter: LibraryDateFilter = .any { didSet { scheduleSearch() } }
    var typeFilter: LibraryTypeFilter = .any { didSet { scheduleSearch() } }
    var customFrom: Date { didSet { scheduleSearch() } }
    var customTo: Date { didSet { scheduleSearch() } }
    /// Set by Today when its Ask bar opens the Library — focus the field.
    var focusSearch = false
    /// Mirrors the view's @FocusState so the shell can hide the dock while
    /// the search field is focused (even without a visible keyboard).
    var searchFocused = false

    /// list ⇄ "Files" grid (thumbnails only).
    var gridView = false
    /// Select mode: checkbox rows + bottom action bar.
    var selecting = false { didSet { if !selecting { selected = [] } } }
    var selected: Set<UUID> = []
    /// Display pagination — first `visibleLimit` items.
    var visibleLimit = 100
    func loadMore() { visibleLimit += 100 }

    /// Last 10 submitted searches (local, newest first).
    private(set) var recentSearches: [String] =
        UserDefaults.standard.stringArray(forKey: "palmy.recentSearches") ?? []

    func recordRecentSearch(_ q: String) {
        let t = q.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        recentSearches = ([t] + recentSearches.filter { $0 != t }).prefix(10)
            .map { $0 }
        UserDefaults.standard.set(recentSearches, forKey: "palmy.recentSearches")
    }

    func clearRecentSearches() {
        recentSearches = []
        UserDefaults.standard.removeObject(forKey: "palmy.recentSearches")
    }

    /// Leaving the Library tab drops query + filters so returning shows the
    /// full list, not a stale search. Select mode exits too.
    func resetSearch() {
        query = ""
        selectedTags = []
        dateFilter = .any
        typeFilter = .any
        semanticItems = []
        selecting = false
        focusSearch = false
        visibleLimit = 100
    }

    /// Groups sliced to the visible window — pagination only trims the tail.
    var visibleGroups: [(title: String, items: [Item])] {
        var remaining = visibleLimit
        var out: [(String, [Item])] = []
        for g in groups where remaining > 0 {
            let take = Swift.min(remaining, g.items.count)
            out.append((g.title, Array(g.items.prefix(take))))
            remaining -= take
        }
        return out
    }

    var hasMore: Bool { items.count > visibleLimit }

    /// Items with an image/PDF thumbnail — the "Files" grid.
    var fileItems: [Item] {
        items.filter { thumbnails[$0.id] != nil || pdfItemIds.contains($0.id) }
    }

    let db: PalmyDatabase
    private let filesDir: URL?
    private let now: () -> Date
    private let calendar: Calendar
    let debounceInterval: TimeInterval
    let semantic: SemanticSearch?
    private var searchTask: Task<Void, Never>?
    private var semanticTask: Task<Void, Never>?
    private var cancellable: DatabaseCancellable?

    init(db: PalmyDatabase, now: @escaping () -> Date = Date.init,
         calendar: Calendar = .current, debounceInterval: TimeInterval = 0.15,
         filesDir: URL? = nil, semantic: SemanticSearch? = nil) {
        self.semantic = semantic
        self.db = db
        self.filesDir = filesDir
        self.now = now
        self.calendar = calendar
        self.debounceInterval = debounceInterval
        // Custom range defaults to the current month up to today.
        self.customFrom = calendar.dateInterval(of: .month, for: now())?.start
            ?? calendar.startOfDay(for: now())
        self.customTo = calendar.startOfDay(for: now())
    }

    func start() {
        let observation = ValueObservation.tracking { d in
            let items = try Item
                .filter(Column("deletedAt") == nil && Column("duplicateOf") == nil)
                .order(Column("createdAt").desc).fetchAll(d)
            let fields = try ExtractedField.filter(Column("deletedAt") == nil).fetchAll(d)
            let attachments = try Attachment
                .filter(Column("deletedAt") == nil)
                .fetchAll(d)
            let itemTags = try ItemTag.filter(Column("deletedAt") == nil).fetchAll(d)
            let tags = try Tag.filter(Column("deletedAt") == nil).fetchAll(d)
            let jobs = try AIJob.summaryJobs.fetchAll(d)
            let latestJobs = Dictionary(jobs.map { ($0.itemId, $0) }, uniquingKeysWith: { first, _ in first })
            let pausedItems = Set(latestJobs.values.filter(\.isAIQuotaPaused).map(\.itemId))
            return (items, fields, attachments, itemTags, tags, pausedItems)
        }
        cancellable = observation.start(
            in: db.queue,
            scheduling: .async(onQueue: .main),
            onError: { _ in },
            onChange: { [weak self] snapshot in
                guard let self else { return }
                let (items, fields, attachments, itemTags, tags, pausedItems) = snapshot
                self.allItemsCount = items.count
                self.quotaPausedItems = pausedItems
                self.attachmentItemIds = Set(attachments.map(\.itemId))
                var fMap: [UUID: [ExtractedField]] = [:]
                for f in fields { fMap[f.itemId, default: []].append(f) }
                self.fieldsByItem = fMap
                let tagById = Dictionary(uniqueKeysWithValues: tags.map { ($0.id, $0) })
                var tMap: [UUID: [Tag]] = [:]
                for it in itemTags {
                    if let t = tagById[it.tagId] { tMap[it.itemId, default: []].append(t) }
                }
                self.tagsByItem = tMap
                var counts: [String: Int] = [:]
                for it in itemTags {
                    if let t = tagById[it.tagId] { counts[t.name, default: 0] += 1 }
                }
                let sorted = counts.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
                self.allTagCounts = sorted.map { ($0.key, $0.value) }
                self.allTagsDetailed = tagById.values
                    .compactMap { t in counts[t.name].map { (t, $0) } }
                    .sorted { $0.1 == $1.1 ? $0.0.name < $1.0.name : $0.1 > $1.1 }
                self.topTags = sorted.prefix(5).map(\.key)
                var kc: [ItemKind: Int] = [:]
                for item in items { kc[item.kind, default: 0] += 1 }
                self.kindCounts = kc
                var pdfs = Set<UUID>()
                var pdfURLs: [UUID: URL] = [:]
                var needThumbs: [Attachment] = []
                for a in attachments {
                    if a.mime == "application/pdf" {
                        pdfs.insert(a.itemId)
                        if let filesDir { pdfURLs[a.itemId] = a.fileURL(filesDir: filesDir) }
                        continue
                    }
                    if a.pageIndex == 0, thumbnails[a.itemId] == nil {
                        needThumbs.append(a)
                    }
                }
                self.pdfItemIds = pdfs
                self.pdfURLs = pdfURLs
                // Thumbnail bytes decode off main (disk + ImageIO) and merge
                // into the cache — DB writes during recording never stall UI.
                if !needThumbs.isEmpty, let filesDir {
                    Task.detached(priority: .utility) { [weak self] in
                        var thumbs: [UUID: Data] = [:]
                        for a in needThumbs {
                            if let thumbURL = a.thumbURL(filesDir: filesDir),
                               let data = try? Data(contentsOf: thumbURL) {
                                thumbs[a.itemId] = data
                            } else if let data = ImageCompressor.thumbnailData(
                                at: a.fileURL(filesDir: filesDir), maxPixel: 192) {
                                thumbs[a.itemId] = data
                            }
                        }
                        await MainActor.run {
                            self?.thumbnails.merge(thumbs) { _, new in new }
                        }
                    }
                }
                self.applySearch()
            })
    }

    // MARK: - search

    func scheduleSearch() {
        searchTask?.cancel()
        searchTask = Task { [weak self] in
            guard let self else { return }
            try? await Task.sleep(nanoseconds: UInt64(debounceInterval * 1_000_000_000))
            guard !Task.isCancelled else { return }
            applySearch()
        }
    }

    /// Runs the search immediately (tests call this after setting filters).
    func applySearch() {
        let range = dateFilter.range(now: now(), calendar: calendar,
                                   customFrom: customFrom, customTo: customTo)
        let q = SearchQuery(keywords: query, kinds: typeFilter.kinds,
                            dateRange: range, tags: selectedTags.sorted())
        items = (try? SearchIndex(db: db).search(q)) ?? []
        scheduleSemantic()
    }

    /// Keyboard Search — embed immediately, skipping the pause gate, and
    /// remember the query for the suggestions panel.
    func submitSearch() {
        searchTask?.cancel()
        applySearch()
        recordRecentSearch(query)
        scheduleSemantic(immediate: true)
    }

    /// Embedding gate: (submit OR 800 ms pause) AND (≥3 words OR <3 keyword
    /// results) AND online. Cache hits never reach the network.
    private func scheduleSemantic(immediate: Bool = false) {
        semanticTask?.cancel()
        semanticItems = []
        semanticLoading = false
        semanticPausedUntil = nil
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, let sem = semantic, sem.isOnline() else { return }
        let words = q.split(whereSeparator: { $0.isWhitespace }).count
        guard words >= 3 || items.count < 3 else { return }
        semanticTask = Task { [weak self] in
            guard let self else { return }
            if !immediate {
                try? await Task.sleep(nanoseconds: 800_000_000)
            }
            guard !Task.isCancelled else { return }
            await MainActor.run { self.semanticLoading = true }
            var vec = try? sem.cache.vector(for: q)
            if vec == nil {
                do {
                    vec = try await sem.embed([q]).first
                    if let vec { try? sem.cache.store(q, vector: vec) }
                } catch ProviderError.quotaExceeded(_, let resetsAt) {
                    await MainActor.run {
                        self.semanticLoading = false
                        self.semanticPausedUntil = resetsAt
                    }
                    return
                } catch {
                    await MainActor.run { self.semanticLoading = false }
                    return
                }
            }
            guard let vec, !Task.isCancelled else {
                await MainActor.run { self.semanticLoading = false }
                return
            }
            await sem.reloadIndex()
            let scores = await sem.index.query(vec)
            let keywordIds = Set(self.items.map(\.id))
            let repo = ItemRepository(db: self.db)
            let hits = scores
                .filter { !keywordIds.contains($0.itemId) }
                .prefix(10)
                .compactMap { try? repo.item(id: $0.itemId) }
            guard !Task.isCancelled else { return }
            await MainActor.run {
                self.semanticItems = hits
                self.semanticLoading = false
            }
        }
    }

    /// Any filter or query active → summary row + "Nothing matches" state.
    var isFiltering: Bool {
        !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || hasFilters
    }

    /// Date, type or tag filter active (regardless of the search text).
    var hasFilters: Bool {
        dateFilter != .any || typeFilter != .any || !selectedTags.isEmpty
    }

    /// Reset date, type and tag filters; the search text is kept.
    func clearFilters() {
        dateFilter = .any
        typeFilter = .any
        selectedTags = []
    }

    /// Items per Type-menu option — only options with ≥1 item are shown.
    func count(for filter: LibraryTypeFilter) -> Int {
        filter.kinds.reduce(0) { $0 + (kindCounts[$1] ?? 0) }
    }

    // MARK: - display helpers

    /// Day grouping by when the item was added: "Today", "Yesterday",
    /// "Thu, 24 Nov" (year appended outside the current year).
    var groups: [(title: String, items: [Item])] {
        var out: [(String, [Item])] = []
        for item in items {
            let key = Self.dayTitle(item.createdAt, now: now(), calendar: calendar)
            if let last = out.last, last.0 == key {
                out[out.count - 1].1.append(item)
            } else {
                out.append((key, [item]))
            }
        }
        return out
    }

    static func dayTitle(_ date: Date, now: Date, calendar: Calendar) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return String(localized: "Today") }
        if let y = calendar.date(byAdding: .day, value: -1, to: now),
           calendar.isDate(date, inSameDayAs: y) { return String(localized: "Yesterday") }
        let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
        return sameYear
            ? date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))
            : date.formatted(.dateTime.day().month(.abbreviated).year())
    }

    /// Effective date = first present of dueDate/issuedAt/flightAt, else createdAt.
    func effectiveDate(_ item: Item) -> Date {
        let fields = displayFields(item)
        for key in ["dueDate", "issuedAt", "flightAt"] {
            if let d = fields.value(key)?.parsedDate { return d }
        }
        return item.createdAt
    }

    /// 2-line plain preview for rows: formatter output, or the raw snippet
    /// while searching.
    func preview(_ item: Item) -> String? {
        if let s = snippet(item) { return s }
        if usesNoteLayout(item) {
            let text = NoteFormatter.notePreview(from: item.rawText)
            return text.isEmpty ? nil : text
        }
        let text = item.summary.isEmpty ? item.rawText : item.summary
        guard !text.isEmpty else { return nil }
        let p = NoteFormatter.previewWithMarkers(from: text)
        return p.isEmpty ? nil : p
    }

    func usesNoteLayout(_ item: Item) -> Bool {
        item.usesNoteLayout(hasAttachments: attachmentItemIds.contains(item.id))
    }

    func displayFields(_ item: Item) -> [ExtractedField] {
        let fields = fieldsByItem[item.id] ?? []
        return usesNoteLayout(item) ? fields.filter { $0.origin == .user } : fields
    }

    /// Snippet from rawText around the first query-term match.
    func snippet(_ item: Item) -> String? {
        let terms = queryTerms
        guard !terms.isEmpty else { return nil }
        let text = item.rawText.isEmpty ? item.summary : item.rawText
        guard !text.isEmpty else { return nil }
        let lower = text.lowercased()
        for term in terms {
            if let range = lower.range(of: term.lowercased()) {
                let start = text.index(range.lowerBound, offsetBy: -30,
                                       limitedBy: text.startIndex) ?? text.startIndex
                let end = text.index(range.upperBound, offsetBy: 60,
                                     limitedBy: text.endIndex) ?? text.endIndex
                var s = String(text[start..<end])
                if start != text.startIndex { s = "…" + s }
                if end != text.endIndex { s += "…" }
                return s
            }
        }
        return nil
    }

    var queryTerms: [String] {
        query.split(whereSeparator: { $0.isWhitespace }).map(String.init)
    }

    /// Bill status line: "Paid", "Overdue · N days", "Due Mon, 7 Dec", or nil.
    func billStatus(_ item: Item) -> (text: String, overdue: Bool)? {
        guard item.kind == .bill, !usesNoteLayout(item) else { return nil }
        let fields = fieldsByItem[item.id] ?? []
        if fields.has("paidAt") { return (String(localized: "Paid"), false) }
        guard let due = fields.value("dueDate")?.parsedDate else { return nil }
        let diff = calendar.dateComponents([.day],
                                           from: calendar.startOfDay(for: now()),
                                           to: calendar.startOfDay(for: due)).day ?? 0
        if diff < 0 {
            let d = -diff
            return (d == 1
                    ? String(localized: "Overdue · \(d) day")
                    : String(localized: "Overdue · \(d) days"), true)
        }
        if diff == 0 { return (String(localized: "Due today"), false) }
        if diff == 1 { return (String(localized: "Due tomorrow"), false) }
        return (String(localized: "Due \(due.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated)))"), false)
    }

    /// Date line: travel → "Tue, 8 Dec at 07:30", else "2 Dec".
    func dateLine(_ item: Item) -> String {
        if item.kind == .travel, !usesNoteLayout(item),
           let at = fieldsByItem[item.id]?.value("flightAt")?.parsedDate {
            return at.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated)
                .hour().minute())
        }
        return item.createdAt.formatted(.dateTime.hour().minute())
    }

    /// Travel route "HAN → SGN".
    func route(_ item: Item) -> String {
        let fields = fieldsByItem[item.id] ?? []
        if let from = fields.value("from")?.value, let to = fields.value("to")?.value {
            return "\(from) → \(to)"
        }
        return item.title
    }

    /// App date style "2 Dec" — localized (vi: "2 thg 12").
    static func shortDate(_ d: Date) -> String {
        d.formatted(.dateTime.day().month(.abbreviated))
    }
}
