import SwiftUI
import PalmyCore

/// v3 Item detail: paper card, dotted-leader fields, Palmy peek bubble.
struct ItemDetailView: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    // @State so the VM instance created at first render survives re-renders
    // of the navigationDestination closure.
    @State private var viewModel: ItemDetailViewModel

    init(viewModel: ItemDetailViewModel) {
        _viewModel = State(initialValue: viewModel)
    }

    @State private var editingField: ExtractedField?
    /// `fullScreenCover(item:)` so the attachment/open-PDF choice is captured
    /// atomically with the presentation — the `isPresented:` variant can
    /// evaluate the cover early and freeze a stale `viewerPDF = false`,
    /// leaving an empty page viewer spinning forever.
    @State private var viewer: ViewerRequest?
    @State private var confirmDelete = false
    @State private var remindSheet = false
    @State private var showAddDate = false
    @State private var showEdit = false
    @State private var showAddTag = false
    /// Free-plan cloud expiry for the files section caption (nil = kept).
    @State private var cloudExpiry: Date?
    @State private var tagPendingRemove: Tag?
    @State private var removeLocation = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                headerBlock
                subscriptionChip
                actionRow
                    .padding(.top, 16)
                palmyPeek
                    .padding(.top, viewModel.suggestedReminder != nil ? 8 : 0)
                if viewModel.usesNoteLayout {
                    noteSection
                    detailsSection
                } else if DocumentFieldPolicy.isFinancial(viewModel.displayKind) {
                    detailsSection
                    contentSection
                } else {
                    contentSection
                    detailsSection
                }
                tidiedBlock
                    .padding(.top, 8)
                photoLocationSection
                filesSection
            }
            .padding(.horizontal, PalmyTheme.Spacing.lg)
            .padding(.bottom, 96)
        }
        .background(PalmyTheme.bg)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                HStack(spacing: 4) {
                    if let data = viewModel.firstImageData, let img = UIImage(data: data) {
                        ShareLink(item: Image(uiImage: img),
                                  preview: SharePreview("Original", image: Image(uiImage: img))) {
                            Image(systemName: "square.and.arrow.up").font(.system(size: 16, weight: .medium))
                        }
                    } else {
                        ShareLink(item: viewModel.item.rawText.isEmpty
                                  ? viewModel.item.title : viewModel.item.rawText) {
                            Image(systemName: "square.and.arrow.up").font(.system(size: 16, weight: .medium))
                        }
                    }
                    Menu {
                        Button("Add tag…") { showAddTag = true }
                        Button("Track as renewal") { trackSubscription() }
                        Button("Copy text") {
                            UIPasteboard.general.string = viewModel.item.rawText.isEmpty
                                ? viewModel.item.title : viewModel.item.rawText
                        }
                        Button("Retry reading") {
                            Task { try? await env.queue.enqueueExtract(itemId: viewModel.item.id); await env.queue.drain() }
                        }
                        if !viewModel.photoLocations.isEmpty {
                            Button("Remove photo location", role: .destructive) { removeLocation = true }
                        }
                        Divider()
                        Button("Delete", role: .destructive) { confirmDelete = true }
                    } label: {
                        Image(systemName: "ellipsis.circle").font(.system(size: 16, weight: .medium))
                    }
                }
                .foregroundStyle(PalmyTheme.fg)
            }
        }
        .sheet(isPresented: Binding(get: { editingField != nil }, set: { if !$0 { editingField = nil } })) {
            if let field = editingField {
                FieldEditor(field: field) { newValue in
                    Task { try? await viewModel.saveField(field, newValue: newValue) }
                }
            }
        }
        .task {
            cloudExpiry = await env.cloudExpiryDate(for: viewModel.attachments)
        }
        .task(id: env.isOnline) {
            if env.isOnline { await env.capture.resolvePhotoAddresses(itemId: viewModel.item.id) }
        }
        .confirmationDialog("Remove saved photo location?", isPresented: $removeLocation, titleVisibility: .visible) {
            Button("Remove photo location", role: .destructive) {
                try? env.repo.removePhotoLocations(itemId: viewModel.item.id, now: env.now())
            }
        } message: {
            Text("The photo stays in Palmy. Its saved location will no longer appear in search.")
        }
        .fullScreenCover(item: $viewer) { v in
            AttachmentViewer(pages: viewModel.pageAttachments,
                             pdf: viewModel.pdfAttachment,
                             filesDir: env.filesDir,
                             startIndex: v.index,
                             openPDF: v.openPDF,
                             download: { a, progress in
                                 try await env.attachmentFileURL(a, progress: progress) })
        }
        .sheet(isPresented: $remindSheet) {
            RemindMeSheet(
                initial: viewModel.scheduledReminder?.fireAt
                    ?? viewModel.suggestedFireDate ?? env.now(),
                now: env.now,
                onPick: { date in
                    Task {
                        try? await viewModel.setReminder(fireAt: date)
                        await env.rescheduleNotifications()
                    }
                },
                onRemove: viewModel.scheduledReminder != nil
                    ? { Task {
                        try? await viewModel.removeReminder()
                        await env.rescheduleNotifications()
                    } }
                    : nil)
        }
        .sheet(isPresented: $showAddDate) {
            AddDateSheet(defaultDate: env.now()) { key, date in
                Task {
                    try? await viewModel.addDateField(key: key, date: date)
                    await env.rescheduleNotifications()
                }
            }
            .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $showEdit) {
            NoteEditSheet(
                title: viewModel.displayTitle,
                body: viewModel.bodyText ?? viewModel.item.rawText,
                summary: viewModel.usesNoteLayout ? (viewModel.noteSummary ?? "") : nil) { title, body, summary in
                    Task { try? await viewModel.saveEditedContent(title: title, body: body, noteSummary: summary) }
                }
        }
        .sheet(isPresented: $showAddTag) {
            AddTagSheet(
                allTagNames: (try? env.repo.allTags(limit: 200).map(\.name)) ?? [],
                onItem: Set(viewModel.tagLinks.map { $0.tag.name })) { name in
                    Task { try? await viewModel.addTag(name: name) }
                }
        }
        .confirmationDialog("Remove tag?", isPresented: Binding(
            get: { tagPendingRemove != nil },
            set: { if !$0 { tagPendingRemove = nil } }), titleVisibility: .visible) {
            if let tag = tagPendingRemove {
                Button("Remove “\(tag.name)”", role: .destructive) {
                    Task { try? await viewModel.removeTag(tagId: tag.id) }
                }
            }
        }
        .confirmationDialog("Delete this item?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                Task {
                    await env.notifications.center.cancel(ids: viewModel.scheduledNotificationIds)
                    try? await viewModel.delete()
                    dismiss()
                }
            }
        }
        .onAppear {
            viewModel.start()
            #if DEBUG
            let args = ProcessInfo.processInfo.arguments
            if args.contains("-PalmyOpenAddDate") {
                showAddDate = true
            }
            if args.contains("-PalmyOpenRemind") {
                remindSheet = true
            }
            if args.contains("-PalmyOpenViewer") {
                viewer = ViewerRequest(openPDF: args.contains("-PalmyOpenPDF"))
            }
            #endif
        }
    }

    @State private var showOriginal = false

    /// "✨ Palmy tidied this · Show original" — expands the raw text when the
    /// item carries an `originalText` field. Sits in the card under the body.
    @ViewBuilder private var tidiedBlock: some View {
        if let original = viewModel.fields.value("originalText")?.value, original != viewModel.item.rawText {
            VStack(alignment: .leading, spacing: 6) {
                Button {
                    withAnimation(PalmyTheme.spring) { showOriginal.toggle() }
                } label: {
                    HStack(spacing: 6) {
                        PalmyIcon(.info, size: 14)
                            .foregroundStyle(PalmyTheme.fgMuted)
                        Text(showOriginal
                             ? String(localized: "Palmy tidied this · Hide original")
                             : String(localized: "Palmy tidied this · Show original"))
                            .font(PalmyFont.caption)
                            .foregroundStyle(PalmyTheme.fgMuted)
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Show original text")
                if showOriginal {
                    Text(original)
                        .font(PalmyFont.footnote)
                        .foregroundStyle(PalmyTheme.fgMuted)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(PalmyTheme.surfaceRaised,
                                    in: RoundedRectangle(cornerRadius: PalmyTheme.Radius.control))
                        .overlay(RoundedRectangle(cornerRadius: PalmyTheme.Radius.control)
                            .strokeBorder(PalmyTheme.border, lineWidth: 0.5))
                }
            }
            .padding(.bottom, 6)
        }
    }

    /// No card: kind label + icon, title, meta, tags.
    private var headerBlock: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                PalmyIcon(LibraryView.kindIcon(viewModel.displayKind), size: 14)
                    .foregroundStyle(PalmyTheme.fgMuted)
                Text(kindTitle)
                    .font(PalmyFont.caption)
                    .foregroundStyle(PalmyTheme.fgMuted)
            }
            Text(viewModel.displayTitle.isEmpty ? String(localized: "Untitled") : viewModel.displayTitle)
                .font(PalmyFont.bvp(PalmyFont.BVP.bold, size: 27, relativeTo: .title))
                .foregroundStyle(PalmyTheme.fg)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            HStack(spacing: 6) {
                PalmyIcon(sourceIcon, size: 14)
                    .foregroundStyle(PalmyTheme.fgMuted)
                Text("Added \(addedLine)")
                    .font(PalmyFont.caption)
                    .foregroundStyle(PalmyTheme.fgMuted)
                    .tabular()
            }
            .accessibilityElement(children: .combine)
            tagsRow
                .padding(.top, 4)
        }
        .padding(.top, 8)
    }

    /// Edit + Remind me (+ Mark paid for unpaid bills) — equal-width,
    /// bordered, 44pt. The reminder button shows the scheduled time.
    private var actionRow: some View {
        HStack(spacing: 8) {
            actionButton(icon: .type, label: "Edit") { showEdit = true }
                .accessibilityLabel("Edit note")
            actionButton(icon: .bell,
                         label: reminderActionLabel) { remindSheet = true }
                .accessibilityLabel(viewModel.scheduledReminder == nil
                                    ? "Remind me"
                                    : "Reminder \(reminderActionLabel)")
            if viewModel.displayKind == .bill,
               viewModel.fields.value("paidAt") == nil {
                actionButton(icon: .receipt, label: "Mark paid") {
                    Task {
                        try? await viewModel.markPaid()
                        await env.rescheduleNotifications()
                    }
                }
            }
        }
    }

    private var reminderActionLabel: String {
        if let fire = viewModel.scheduledReminder?.fireAt {
            // Compact "2 Dec · 20:00" so a 3-button row stays on one line.
            return fire.formatted(.dateTime.day().month(.abbreviated))
                + " · " + fire.formatted(.dateTime.hour().minute())
        }
        return String(localized: "Remind me")
    }

    private func actionButton(icon: PalmyIconName, label: String,
                              action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                PalmyIcon(icon, size: 16)
                    .foregroundStyle(PalmyTheme.fg)
                Text(label)
                    .font(PalmyFont.body.weight(.semibold))
                    .foregroundStyle(PalmyTheme.fg)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .overlay(RoundedRectangle(cornerRadius: PalmyTheme.Radius.control)
            .strokeBorder(PalmyTheme.border, lineWidth: 1))
    }

    /// "Details" — field rows on a card. Bills keep the perforated receipt
    /// look; the amount leads in bold when present.
    @ViewBuilder private var detailsSection: some View {
        let rows = viewModel.displayRows
        let isBillish = viewModel.displayKind == .bill || viewModel.displayKind == .receipt
        if !rows.isEmpty || viewModel.amount != nil || (isBillish && !viewModel.hasDueDate) {
            sectionLabel("Details")
            VStack(alignment: .leading, spacing: 0) {
                if let amount = viewModel.amount {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(FieldLabel.label("amount"))
                            .font(PalmyFont.body)
                            .foregroundStyle(PalmyTheme.fgMuted)
                        Spacer()
                        Text(amount)
                            .font(PalmyFont.amount)
                            .foregroundStyle(PalmyTheme.fg)
                            .tabular()
                    }
                    .padding(.bottom, 10)
                }
                ForEach(rows, id: \.field.id) { row in
                    Button { editingField = row.field } label: {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(FieldLabel.label(row.field.key))
                                .font(PalmyFont.body)
                                .foregroundStyle(PalmyTheme.fgMuted)
                            Text(dots)
                                .font(PalmyFont.body)
                                .foregroundStyle(PalmyTheme.fgMuted.opacity(0.4))
                                .lineLimit(1)
                                .truncationMode(.tail)
                                .layoutPriority(-1)
                            Text(viewModel.displayValue(for: row.field))
                                .font(PalmyFont.body.weight(.semibold))
                                .foregroundStyle(PalmyTheme.fg)
                                .multilineTextAlignment(.trailing)
                            if row.needsCheck {
                                checkPill
                            }
                        }
                        .frame(minHeight: 44)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("field-\(row.field.key)")
                }
                if (viewModel.item.kind == .bill || viewModel.item.kind == .receipt),
                   !viewModel.hasDueDate {
                    Button { showAddDate = true } label: {
                        HStack(spacing: 8) {
                            PalmyIcon(.calendar, size: 16)
                                .foregroundStyle(PalmyTheme.accent)
                            Text("Add due date")
                                .font(PalmyFont.body.weight(.semibold))
                                .foregroundStyle(PalmyTheme.fg)
                            Spacer()
                        }
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Add due date")
                }
                if viewModel.item.kind == .bill || viewModel.item.kind == .receipt {
                    Perforation()
                        .padding(.top, 8)
                }
            }
            .padding(16)
            .palmyCard()
        }
    }

    private var noteSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let body = viewModel.noteReadingText {
                FormattedBody(text: body, maxLines: nil, verbatim: true)
            }
            if let summary = viewModel.noteSummary {
                Divider().overlay(PalmyTheme.border)
                VStack(alignment: .leading, spacing: 8) {
                    Text("Summary")
                        .font(PalmyFont.headline)
                        .foregroundStyle(PalmyTheme.fg)
                        .accessibilityAddTraits(.isHeader)
                    FormattedBody(text: summary, maxLines: nil, verbatim: true)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(PalmyTheme.Spacing.lg)
        .palmyCard()
        .padding(.top, 16)
    }

    @ViewBuilder private var contentSection: some View {
        if viewModel.bodyText != nil || viewModel.displayRows.isEmpty {
        sectionLabel("Content")
        VStack(alignment: .leading, spacing: 0) {
            if let body = viewModel.bodyText {
                FormattedBody(text: body)
            } else {
                Text(viewModel.item.rawText.isEmpty
                     ? String(localized: "No fields yet.") : viewModel.item.rawText)
                    .font(PalmyFont.body)
                    .foregroundStyle(PalmyTheme.fgMuted)
            }
            if let full = viewModel.fullText {
                fullTextToggle(full)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(PalmyTheme.surfaceRaised,
                    in: RoundedRectangle(cornerRadius: PalmyTheme.Radius.card))
        .overlay(RoundedRectangle(cornerRadius: PalmyTheme.Radius.card)
            .strokeBorder(PalmyTheme.border, lineWidth: 0.5))
        }
    }

    /// "Looks like a renewal — Track it?" when extraction hinted recurring.
    @State private var trackedSub = false
    @ViewBuilder private var subscriptionChip: some View {
        if viewModel.recurringHint != nil && !trackedSub {
            Button { trackSubscription() } label: {
                HStack(spacing: 8) {
                    PalmyIcon(.bills, size: 16)
                    Text("Looks like a renewal — Track it?")
                        .font(PalmyFont.footnote.weight(.medium))
                    Spacer()
                    PalmyIcon(.close, size: 12)
                        .onTapGesture { trackedSub = true }
                }
                .foregroundStyle(PalmyTheme.fg)
                .padding(.horizontal, 12)
                .frame(height: 36)
                .background(PalmyTheme.accentSoft, in: Capsule())
                .overlay(Capsule().strokeBorder(PalmyTheme.accent.opacity(0.4), lineWidth: 0.5))
            }
            .buttonStyle(.plain)
            .padding(.top, 8)
        }
    }

    private func trackSubscription() {
        let sub = viewModel.makeSubscription()
        try? env.repo.save(sub)
        try? env.repo.syncSubscriptionReminders(now: env.now(), deviceId: env.deviceId)
        Task { await env.rescheduleNotifications() }
        trackedSub = true
    }

    /// Collapsed "Full text" disclosure for the raw OCR/PDF/transcript source.
    /// nil = auto: expanded when the item was tidied so the clean text shows
    /// instead of only a summary.
    @State private var showFullText: Bool?
    private var fullTextExpanded: Bool {
        showFullText ?? (viewModel.fields.value("originalText") != nil)
    }
    @ViewBuilder private func fullTextToggle(_ raw: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(PalmyTheme.spring) { showFullText = !fullTextExpanded }
            } label: {
                HStack(spacing: 6) {
                    Text(fullTextExpanded
                         ? String(localized: "Full text · Hide")
                         : String(localized: "Full text"))
                        .font(PalmyFont.caption)
                        .foregroundStyle(PalmyTheme.accent)
                    Image(systemName: fullTextExpanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(PalmyTheme.fgMuted)
                }
                .frame(minHeight: 32)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if fullTextExpanded {
                Text(raw)
                    .font(PalmyFont.footnote)
                    .foregroundStyle(PalmyTheme.fgMuted)
                    .textSelection(.enabled)
            }
        }
        .padding(.top, 8)
    }

    /// "Files" — attachment pages + PDF tile in their own section, plus the
    /// Free-plan cloud-retention caption when the copies are expiring.
    @ViewBuilder private var filesSection: some View {
        if !viewModel.attachments.isEmpty {
            sectionLabel("Files")
            attachmentsStrip
                .padding(.top, 2)
            if let cloudExpiry {
                HStack(spacing: 4) {
                    Text(String(localized: "Cloud copy kept until \(cloudExpiry.formatted(.dateTime.weekday(.abbreviated).day().month()))"))
                    Text("·")
                    Button {
                        NotificationCenter.default.post(name: .palmyOpenPaywall, object: nil)
                    } label: {
                        Text("Upgrade to keep files")
                            .underline()
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(PalmyTheme.accent)
                }
                .font(.system(size: 12))
                .foregroundStyle(PalmyTheme.fgMuted)
                .padding(.top, 4)
            }
        }
    }

    @ViewBuilder private var photoLocationSection: some View {
        let locations = viewModel.photoLocations
        if !locations.isEmpty {
            sectionLabel("Photo location")
            VStack(spacing: 0) {
                ForEach(Array(locations.enumerated()), id: \.offset) { index, location in
                    if index > 0 { Divider().padding(.leading, 44) }
                    if let url = location.mapsURL {
                        Link(destination: url) {
                            HStack(spacing: 12) {
                                PalmyIcon(.globe, size: 22).accessibilityHidden(true)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(location.displayText).font(PalmyFont.body.weight(.medium))
                                    Text("Open in Maps").font(PalmyFont.caption).foregroundStyle(PalmyTheme.fgMuted)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                Image(systemName: "chevron.right").font(.footnote.weight(.semibold))
                                    .foregroundStyle(PalmyTheme.fgMuted).accessibilityHidden(true)
                            }
                            .foregroundStyle(PalmyTheme.fg)
                            .padding(12)
                            .frame(minHeight: 52)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("photoLocationMaps")
                    }
                }
            }
            .background(PalmyTheme.surface, in: RoundedRectangle(cornerRadius: PalmyTheme.Radius.card))
            .overlay(RoundedRectangle(cornerRadius: PalmyTheme.Radius.card).strokeBorder(PalmyTheme.border))
        }
    }

    private func sectionLabel(_ key: LocalizedStringKey) -> some View {
        Text(key)
            .font(PalmyFont.caption)
            .foregroundStyle(PalmyTheme.fgMuted)
            .padding(.top, 18)
            .padding(.bottom, 6)
    }

    /// Page thumbnails (strip when >1) plus the original-PDF tile when present.
    @ViewBuilder private var attachmentsStrip: some View {
        let pages = viewModel.pageAttachments
        let pdf = viewModel.pdfAttachment
        if pages.count > 1 {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(Array(pages.enumerated()), id: \.offset) { i, a in
                        Button { openViewer(index: i) } label: {
                            tile(a, badge: "\(i + 1)/\(pages.count)")
                        }
                        .buttonStyle(.plain)
                    }
                    if let pdf { pdfTile(pdf) }
                }
            }
        } else if let a = pages.first {
            Button { openViewer(index: 0) } label: {
                VStack(spacing: 4) {
                    tile(a)
                    Text("Original").font(.system(size: 11)).foregroundStyle(PalmyTheme.fgMuted)
                }
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("openOriginalPhoto")
        } else if let pdf {
            pdfTile(pdf, labelled: true)
        }
    }

    private struct ViewerRequest: Identifiable {
        let id = UUID()
        var index = 0
        var openPDF = false
    }

    private func openViewer(index: Int) {
        viewer = ViewerRequest(index: index)
    }

    @ViewBuilder private func pdfTile(_ pdf: Attachment, labelled: Bool = false) -> some View {
        Button {
            viewer = ViewerRequest(openPDF: true)
        } label: {
            VStack(spacing: 4) {
                tile(pdf, badge: "PDF", badgeIsAccent: true)
                if labelled {
                    Text("Original").font(.system(size: 11)).foregroundStyle(PalmyTheme.fgMuted)
                }
            }
        }
        .buttonStyle(.plain)
    }

    private func tile(_ a: Attachment, badge: String? = nil,
                      badgeIsAccent: Bool = false) -> some View {
        ZStack(alignment: .bottomTrailing) {
            Group {
                if let img = viewModel.thumbnail(for: a) {
                    Image(uiImage: img).resizable().scaledToFill()
                } else {
                    PalmyTheme.accentSoft
                        .overlay(PalmyIcon(.docs, size: 20).foregroundStyle(PalmyTheme.accent))
                }
            }
            .frame(width: 64, height: 84)
            .clipped()
            if let badge {
                Text(badge)
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(PalmyTheme.onAccent)
                    .padding(.horizontal, 5).padding(.vertical, 2)
                    .background(badgeIsAccent ? PalmyTheme.accent : PalmyTheme.fg.opacity(0.75),
                                in: Capsule())
                    .padding(4)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: PalmyTheme.Radius.control))
        .overlay(RoundedRectangle(cornerRadius: PalmyTheme.Radius.control)
            .strokeBorder(PalmyTheme.border, lineWidth: 0.5))
    }

    private var kindTitle: String {
        switch viewModel.displayKind {
        case .bill: return String(localized: "Bill")
        case .receipt: return String(localized: "Receipt")
        case .travel: return String(localized: "Travel")
        case .document: return String(localized: "Document")
        case .note: return String(localized: "Note")
        case .meeting: return String(localized: "Meeting")
        case .photo: return String(localized: "Photo")
        case .other: return String(localized: "Item")
        }
    }

    /// Chips for the item's tags; AI suggestions dashed with ✓/×, "+ Add tag"
    /// opens the search sheet. Tapping a user tag offers Remove.
    @ViewBuilder private var tagsRow: some View {
        if !viewModel.tagLinks.isEmpty || true {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(viewModel.tagLinks, id: \.link.id) { link, tag in
                        if link.origin == .ai {
                            TagChip(name: tag.name, suggested: true,
                                    onKeep: { Task { try? await viewModel.keepTag(tagId: tag.id) } },
                                    onDismiss: {
                                        Task { try? await viewModel.dismissTag(link, name: tag.name) }
                                    })
                        } else {
                            TagChip(name: tag.name, suggested: false,
                                    onTap: { tagPendingRemove = tag })
                        }
                    }
                    Button { showAddTag = true } label: {
                        HStack(spacing: 4) {
                            PalmyIcon(.add, size: 12)
                            Text("Add tag")
                                .font(.system(size: 12))
                        }
                        .foregroundStyle(PalmyTheme.fg)
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .overlay(Capsule().strokeBorder(PalmyTheme.border, lineWidth: 1))
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Add tag")
                }
                .padding(.vertical, 4)
            }
            .padding(.bottom, 6)
        }
    }

    private var dots: String { String(repeating: "·", count: 40) }

    /// "Fri, 4 Dec · 23:20" — locale-aware absolute stamp under the title,
    /// plus the take length for voice notes ("… · 0:18").
    private var addedLine: String {
        let d = viewModel.item.createdAt
        var line = d.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))
            + " · " + d.formatted(.dateTime.hour().minute())
        if let dur = viewModel.voiceDuration { line += " · \(dur)" }
        return line
    }

    private var sourceIcon: PalmyIconName {
        switch viewModel.item.source {
        case .camera: return .camera
        case .photo: return .photos
        case .paste: return .paste
        case .share, .email: return .import
        case .voice, .meeting: return .mic
        case .text: return .type
        }
    }

    private var checkPill: some View {
        HStack(spacing: 3) {
            Image(systemName: "info.circle").font(.system(size: 11))
            Text("Check this").font(.system(size: 11.5, weight: .semibold))
        }
        .foregroundStyle(PalmyTheme.fgMuted)
        .padding(.horizontal, 8).padding(.vertical, 3)
        .background(Color(uiColor: PalmyUIColor.border).opacity(0.55),
                    in: RoundedRectangle(cornerRadius: 9))
    }

    @ViewBuilder private var palmyPeek: some View {
        if let fire = viewModel.suggestedFireDate {
            HStack(alignment: .bottom, spacing: 8) {
                PalmyMascot(state: .idle, size: 28)
                VStack(alignment: .leading, spacing: 8) {
                    Text("Remind you \(fire.formatted(.dateTime.weekday(.wide).hour().minute()))?")
                        .font(PalmyFont.speech)
                    HStack(spacing: 8) {
                        Button { Task {
                            try? await viewModel.confirmSuggestedReminder(fireAt: fire)
                            await env.rescheduleNotifications()
                        }} label: {
                            Text("Yes")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(PalmyTheme.onAccent)
                                .padding(.horizontal, 14).frame(height: 36)
                                .background(PalmyTheme.accent, in: RoundedRectangle(cornerRadius: PalmyTheme.Radius.control))
                                .padding(.vertical, 4)
                                .contentShape(Rectangle())
                        }
                        Button { remindSheet = true } label: {
                            Text("Pick a time")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(PalmyTheme.fg)
                                .padding(.horizontal, 14).frame(height: 36)
                                .overlay(RoundedRectangle(cornerRadius: PalmyTheme.Radius.control)
                                    .strokeBorder(PalmyTheme.border, lineWidth: 1))
                                .padding(.vertical, 4)
                                .contentShape(Rectangle())
                        }
                    }
                }
                .padding(12)
                .background(PalmyTheme.surfaceRaised,
                            in: RoundedRectangle(cornerRadius: PalmyTheme.Radius.sheet, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: PalmyTheme.Radius.sheet, style: .continuous)
                    .strokeBorder(PalmyTheme.border, lineWidth: 0.5))
            }
            .padding(.leading, 16)
            .padding(.top, 12)
        }
    }

    /// "Thu, 10 Dec · 09:00" for the scheduled-reminder button.
    private func reminderLine(_ d: Date) -> String {
        d.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))
            + " · " + d.formatted(.dateTime.hour().minute())
    }

}

// MARK: - Field editor

struct FieldEditor: View {
    let field: ExtractedField
    let onSave: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var text: String
    @State private var date: Date

    init(field: ExtractedField, onSave: @escaping (String) -> Void) {
        self.field = field
        self.onSave = onSave
        _text = State(initialValue: field.value)
        _date = State(initialValue: field.parsedDate ?? Date())
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: PalmyTheme.Spacing.lg) {
                if field.valueType == .date {
                    DatePicker(FieldLabel.label(field.key), selection: $date, displayedComponents: .date)
                        .datePickerStyle(.graphical)
                } else {
                    TextField(FieldLabel.label(field.key), text: $text)
                        .font(PalmyFont.body)
                        .padding(12)
                        .palmyCard()
                }
                Spacer()
                Button {
                    if field.valueType == .date {
                        let iso = DateFormatter()
                        iso.locale = Locale(identifier: "en_US_POSIX")
                        iso.dateFormat = "yyyy-MM-dd"
                        onSave(iso.string(from: date))
                    } else {
                        onSave(text)
                    }
                    dismiss()
                } label: {
                    Text("Save")
                        .font(PalmyFont.bvp(PalmyFont.BVP.bold, size: 17))
                        .foregroundStyle(PalmyTheme.onAccent)
                        .frame(maxWidth: .infinity, minHeight: 52)
                        .background(PalmyTheme.accent, in: RoundedRectangle(cornerRadius: PalmyTheme.Radius.card))
                }
            }
            .padding(PalmyTheme.Spacing.xl)
            .background(PalmyTheme.surface)
            .navigationTitle(FieldLabel.label(field.key))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Cancel") { dismiss() }.foregroundStyle(PalmyTheme.fg)
                }
            }
        }
        .presentationDetents([.medium])
    }
}

// MARK: - Perforation (receipt edge: dashed line + side notches)

struct Perforation: View {
    var body: some View {
        ZStack {
            Line()
                .stroke(PalmyTheme.fgMuted.opacity(0.4),
                        style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
                .frame(height: 1)
            HStack {
                notch.offset(x: -22)
                Spacer()
                notch.offset(x: 22)
            }
        }
        .frame(height: 12)
        .padding(.horizontal, -22)
    }

    private var notch: some View {
        Circle()
            .fill(PalmyTheme.bg)
            .frame(width: 12, height: 12)
            .overlay(Circle().strokeBorder(PalmyTheme.border, lineWidth: 0.5))
    }

    private struct Line: Shape {
        func path(in rect: CGRect) -> Path {
            var p = Path()
            p.move(to: CGPoint(x: 0, y: rect.midY))
            p.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
            return p
        }
    }
}

// MARK: - Add date

/// Lets the user attach a due date to a bill/receipt without one.
struct AddDateSheet: View {
    let defaultDate: Date
    let onSave: (String, Date) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var date: Date

    init(defaultDate: Date, onSave: @escaping (String, Date) -> Void) {
        self.defaultDate = defaultDate
        self.onSave = onSave
        _date = State(initialValue: defaultDate)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: PalmyTheme.Spacing.md) {
                DatePicker("Due date",
                           selection: $date, displayedComponents: .date)
                    .datePickerStyle(.graphical)
                    .tint(PalmyTheme.accent)
                    .labelsHidden()
                Spacer(minLength: 0)
                Button {
                    onSave("dueDate", date)
                    dismiss()
                } label: {
                    Text("Save")
                        .font(PalmyFont.bvp(PalmyFont.BVP.bold, size: 17))
                        .foregroundStyle(PalmyTheme.onAccent)
                        .frame(maxWidth: .infinity, minHeight: 52)
                        .background(PalmyTheme.accent, in: RoundedRectangle(cornerRadius: PalmyTheme.Radius.card))
                }
            }
            .padding(.horizontal, PalmyTheme.Spacing.lg)
            .padding(.top, PalmyTheme.Spacing.md)
            .padding(.bottom, PalmyTheme.Spacing.sm)
            .background(PalmyTheme.surface)
            .navigationTitle("Add due date")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Cancel") { dismiss() }.foregroundStyle(PalmyTheme.fg)
                }
            }
        }
    }
}
