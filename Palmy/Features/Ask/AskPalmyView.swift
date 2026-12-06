import SwiftUI
import PalmyCore

/// Ask Palmy — full-screen conversation cover (v4 frames 2/3/5).
/// Own NavigationStack so source cards push ItemDetail inside the cover.
struct AskPalmyView: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    /// Optional first Palmy message (e.g. a Palmy-says bubble opened Ask).
    let contextMessage: String?
    /// Real question sent automatically on open (Library's Ask row).
    let initialQuestion: String?
    /// DEBUG: `-PalmyFakeAsk <question>` auto-sends with a stub query.
    let fakeQuestion: String?

    @State private var viewModel: AskViewModel?
    @State private var draft = ""
    @State private var listening = false
    @State private var cancelledBySlide = false
    @State private var transcriber = SpeechTranscriber()
    @State private var detailItemId: UUID?
    @State private var showAllResults: ChatMessage?

    init(contextMessage: String? = nil, initialQuestion: String? = nil,
         fakeQuestion: String? = nil) {
        self.contextMessage = contextMessage
        self.initialQuestion = initialQuestion
        self.fakeQuestion = fakeQuestion
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if let viewModel {
                    if listening {
                        listeningPanel
                    } else if viewModel.messages.isEmpty {
                        emptyConversation
                    } else {
                        conversation(viewModel)
                    }
                    composer
                }
            }
            .background(PalmyTheme.bg)
            .dismissKeyboardOnTap()
            .navigationTitle("Ask Palmy")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { dismiss() } label: {
                        PalmyIcon(.close, size: 24)
                            .frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("Close")
                }
                ToolbarItem(placement: .principal) {
                    Text("Ask Palmy").font(PalmyFont.headline).foregroundStyle(PalmyTheme.fg)
                }
            }
            .navigationDestination(item: $detailItemId) { id in
                if let item = item(for: id) {
                    ItemDetailView(viewModel: ItemDetailViewModel(item: item, db: env.db,
                                                                  repo: env.repo,
                                                                  filesDir: env.filesDir,
                                                                  now: env.now))
                }
            }
            .navigationDestination(item: $showAllResults) { message in
                AskResultsView(message: message, fieldsByItem: viewModel?.fieldsByItem ?? [:]) {
                    detailItemId = $0.id
                }
            }
        }
        .task {
            if viewModel == nil {
                let vm = AskViewModel(provider: env.extraction,
                                      index: SearchIndex(db: env.db),
                                      repo: env.repo, now: env.now,
                                      fakeQuestion: fakeQuestion,
                                      initialQuestion: initialQuestion)
                viewModel = vm
                if let contextMessage { vm.seedPalmyMessage(contextMessage) }
                vm.autoSendIfRequested()
                #if DEBUG
                if ProcessInfo.processInfo.arguments.contains("-PalmyAskListening") {
                    listening = true
                    transcriber.start()
                }
                #endif
            }
        }
    }

    // MARK: - empty state

    private var emptyConversation: some View {
        VStack(spacing: 0) {
            Spacer()
            PalmyMascot(state: .idle, size: 88)
            Text("What are you looking for?")
                .font(PalmyFont.bvp(PalmyFont.BVP.bold, size: 24))
                .foregroundStyle(PalmyTheme.fg)
                .padding(.top, 18)
            Text("Ask about your bills, trips and notes.")
                .font(.system(size: 15))
                .foregroundStyle(PalmyTheme.fgMuted)
                .padding(.top, 6)
            let chips = ["What's due this week?", "Coffee spending in November",
                         "When is my flight?", "Find my passport"]
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), alignment: .leading)], spacing: 8) {
                ForEach(chips, id: \.self) { chip in
                    Button { send(chip) } label: {
                        Text(LocalizedStringKey(chip))
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(PalmyTheme.fg)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                            .padding(.horizontal, 12).padding(.vertical, 8)
                            .background(PalmyTheme.surface, in: RoundedRectangle(cornerRadius: 12))
                            .overlay(RoundedRectangle(cornerRadius: 12)
                                .strokeBorder(PalmyTheme.border, lineWidth: 0.5))
                            .padding(.vertical, 4)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 40)
            .padding(.top, 24)
            Spacer()
        }
        .padding(.horizontal, PalmyTheme.Spacing.lg)
    }

    // MARK: - conversation

    private func conversation(_ vm: AskViewModel) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(vm.messages) { message in
                        messageRow(message, isLastOfGroup: isLastPalmy(message, in: vm.messages))
                            .id(message.id)
                    }
                    if vm.thinking { thinkingRow.id("thinking") }
                }
                .padding(.horizontal, PalmyTheme.Spacing.lg)
                .padding(.vertical, PalmyTheme.Spacing.md)
            }
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: vm.messages.count) { _, _ in
                if let last = vm.messages.last { proxy.scrollTo(last.id, anchor: .bottom) }
            }
        }
    }

    private func isLastPalmy(_ message: ChatMessage, in messages: [ChatMessage]) -> Bool {
        guard message.role == .palmy,
              let last = messages.last(where: { $0.role == .palmy }) else { return false }
        return last.id == message.id
    }

    @ViewBuilder
    private func messageRow(_ message: ChatMessage, isLastOfGroup: Bool) -> some View {
        if message.role == .user {
            HStack {
                Spacer(minLength: 40)
                Text(message.text)
                    .font(PalmyFont.body)
                    .foregroundStyle(PalmyTheme.fg)
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .background(PalmyTheme.accentSoft,
                                in: UnevenRoundedRectangle(
                                    topLeadingRadius: 18, bottomLeadingRadius: 18,
                                    bottomTrailingRadius: 6, topTrailingRadius: 18,
                                    style: .continuous))
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        } else {
            HStack(alignment: .bottom, spacing: 8) {
                if isLastOfGroup {
                    PalmyMascot(state: .idle, size: 28)
                } else {
                    Color.clear.frame(width: 28, height: 28)
                }
                VStack(alignment: .leading, spacing: 10) {
                    Text(message.text)
                        .font(PalmyFont.body)
                        .foregroundStyle(PalmyTheme.fg)
                    if !message.sources.isEmpty {
                        VStack(spacing: 6) {
                            ForEach(message.sources.prefix(3), id: \.id) { item in
                                sourceCard(item)
                            }
                        }
                        if message.totalResults > 3 {
                            Button { showAllResults = message } label: {
                                Text("See all \(message.totalResults)")
                                    .font(PalmyFont.callout)
                                    .foregroundStyle(PalmyTheme.fg)
                            }
                            .buttonStyle(.plain)
                            .frame(maxWidth: .infinity)
                            .frame(height: 36)
                            .overlay(RoundedRectangle(cornerRadius: PalmyTheme.Radius.control)
                                .strokeBorder(PalmyTheme.border, lineWidth: 0.5))
                            .padding(.vertical, 4)
                            .contentShape(Rectangle())
                        }
                    }
                }
                .padding(12)
                .background(PalmyTheme.surfaceRaised,
                            in: UnevenRoundedRectangle(
                                topLeadingRadius: 18, bottomLeadingRadius: 6,
                                bottomTrailingRadius: 18, topTrailingRadius: 18,
                                style: .continuous))
                .overlay(UnevenRoundedRectangle(
                    topLeadingRadius: 18, bottomLeadingRadius: 6,
                    bottomTrailingRadius: 18, topTrailingRadius: 18,
                    style: .continuous)
                    .strokeBorder(PalmyTheme.border, lineWidth: 0.5))
            }
        }
    }

    private func sourceCard(_ item: Item) -> some View {
        Button { detailItemId = item.id } label: {
            HStack(spacing: 10) {
                PalmyIcon(Self.iconName(item.kind), size: 16)
                    .foregroundStyle(PalmyTheme.fgMuted)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 8) {
                        Text(item.title.isEmpty ? String(localized: "Untitled") : item.title)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(PalmyTheme.fg)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        if let amount = viewModel?.fieldsByItem[item.id]?.value("amount")?.value {
                            Text(amount)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(PalmyTheme.fg)
                                .tabular()
                                .minimumScaleFactor(0.7)
                                .lineLimit(1)
                        }
                    }
                    Text(sourceLine(item))
                        .font(PalmyFont.caption)
                        .foregroundStyle(PalmyTheme.fgMuted)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                Text("Open")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(PalmyTheme.fg)
            }
            .padding(.horizontal, 10).padding(.vertical, 8)
            .background(PalmyTheme.surface, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10)
                .strokeBorder(PalmyTheme.border, lineWidth: 0.5))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Open \(item.title)")
    }

    private func sourceLine(_ item: Item) -> String {
        let fields = viewModel?.fieldsByItem[item.id] ?? []
        var vendor = fields.value("vendor")?.value ?? fields.value("merchant")?.value
        if vendor?.lowercased() == item.title.lowercased() { vendor = nil }
        let date = item.createdAt.formatted(.dateTime.day().month(.abbreviated))
        return [vendor, date].compactMap { $0 }.joined(separator: " · ")
    }

    static func iconName(_ kind: ItemKind) -> PalmyIconName {
        switch kind {
        case .bill: return .bills
        case .receipt: return .receipt
        case .travel: return .travel
        case .document: return .docs
        case .note: return .notes
        case .meeting: return .soundwave
        case .photo: return .photos
        case .other: return .docs
        }
    }

    private var thinkingRow: some View {
        HStack(alignment: .bottom, spacing: 8) {
            PalmyMascot(state: .reading, size: 28)
            HStack(spacing: 5) {
                ForEach(0..<3, id: \.self) { i in
                    Circle()
                        .fill(PalmyTheme.fgMuted)
                        .frame(width: 6, height: 6)
                        .opacity(0.3)
                        .phaseAnimator([0.3, 1.0]) { view, phase in
                            view.opacity(phase)
                        } animation: { _ in
                            .easeInOut(duration: 0.5)
                        }
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 12)
            .background(PalmyTheme.surfaceRaised,
                        in: RoundedRectangle(cornerRadius: PalmyTheme.Radius.sheet, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: PalmyTheme.Radius.sheet, style: .continuous)
                .strokeBorder(PalmyTheme.border, lineWidth: 0.5))
        }
    }

    private func item(for id: UUID) -> Item? {
        viewModel?.messages.flatMap(\.sources).first { $0.id == id }
    }

    // MARK: - listening panel (v4 frame 3)

    private var listeningPanel: some View {
        VStack(spacing: 0) {
            Spacer()
            ZStack {
                ForEach(0..<3, id: \.self) { i in
                    Circle()
                        .strokeBorder(PalmyTheme.accent, lineWidth: 2)
                        .frame(width: 84 + CGFloat(i) * 24, height: 84 + CGFloat(i) * 24)
                        .opacity(max(0.10, 0.20 + Double(transcriber.level) * 0.15 - Double(i) * 0.05))
                        .scaleEffect(0.9 + CGFloat(transcriber.level) * 0.18 + CGFloat(i) * 0.02)
                        .animation(.easeOut(duration: 0.25), value: transcriber.level)
                }
                PalmyMascot(state: .listening, size: 64)
            }
            VStack(alignment: .leading, spacing: 0) {
                Text(transcriber.finalText.isEmpty ? String(localized: "Listening…") : transcriber.finalText)
                    .font(PalmyFont.bvp(PalmyFont.BVP.semibold, size: 20))
                    .foregroundStyle(transcriber.finalText.isEmpty ? PalmyTheme.fgMuted : PalmyTheme.fg)
                if !transcriber.unfinalText.isEmpty {
                    Text(transcriber.unfinalText)
                        .font(PalmyFont.bvp(PalmyFont.BVP.semibold, size: 20))
                        .foregroundStyle(PalmyTheme.fgMuted)
                }
            }
            .lineLimit(4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 24)
            .padding(.top, 24)
            Text("Release to send · Slide left to cancel")
                .font(PalmyFont.caption)
                .foregroundStyle(PalmyTheme.fgMuted)
                .padding(.top, 16)
            Spacer()
        }
    }

    // MARK: - composer (v4 frame 5, no "+")

    private var composer: some View {
        HStack(spacing: 8) {
            TextField("Ask Palmy…", text: $draft)
                .font(PalmyFont.body)
                .foregroundStyle(PalmyTheme.fg)
                .submitLabel(.send)
                .onSubmit { send(draft) }
            Button {
                if !draft.isEmpty { send(draft) }
            } label: {
                ZStack {
                    Circle()
                        .fill(PalmyTheme.accent)
                        .frame(width: 52, height: 52)
                    if draft.isEmpty {
                        PalmyIcon(.mic, size: 22).foregroundStyle(PalmyTheme.onAccent)
                    } else {
                        PalmyIcon(.send, size: 20).foregroundStyle(PalmyTheme.onAccent)
                    }
                }
            }
            .buttonStyle(.plain)
            .offset(y: -8) // raised 8pt above the pill's top edge
            .padding(.trailing, 6)
            .simultaneousGesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { v in
                        guard draft.isEmpty else { return }
                        if !listening {
                            listening = true
                            cancelledBySlide = false
                            transcriber.start()
                        }
                        if v.translation.width < -80 { cancelledBySlide = true }
                    }
                    .onEnded { _ in
                        guard listening else { return }
                        listening = false
                        transcriber.stop()
                        if !cancelledBySlide {
                            let text = transcriber.transcript
                            if !text.isEmpty { send(text) }
                        }
                    }
            )
            .accessibilityLabel(draft.isEmpty ? String(localized: "Hold to talk") : String(localized: "Send"))
        }
        .padding(.leading, 16)
        .frame(height: 56)
        .background(PalmyTheme.surface, in: Capsule())
        .overlay(Capsule().strokeBorder(PalmyTheme.border, lineWidth: 0.5))
        .padding(.horizontal, PalmyTheme.Spacing.lg)
        .padding(.bottom, 12)
        .background(PalmyTheme.bg)
    }

    private func send(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        draft = ""
        Task { await viewModel?.send(t) }
    }
}

/// "See all {n}" — flat results list pushed inside the cover's stack.
private struct AskResultsView: View {
    let message: ChatMessage
    let fieldsByItem: [UUID: [ExtractedField]]
    let onOpen: (Item) -> Void

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 8) {
                ForEach(message.sources, id: \.id) { item in
                    resultRow(item)
                }
            }
            .padding(.horizontal, PalmyTheme.Spacing.lg)
            .padding(.top, PalmyTheme.Spacing.md)
        }
        .background(PalmyTheme.bg)
        .navigationTitle("Results")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func resultRow(_ item: Item) -> some View {
        Button { onOpen(item) } label: {
            HStack(spacing: 10) {
                PalmyIcon(AskPalmyView.iconName(item.kind), size: 18)
                    .foregroundStyle(PalmyTheme.fgMuted)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title.isEmpty ? String(localized: "Untitled") : item.title)
                        .font(PalmyFont.headline)
                        .foregroundStyle(PalmyTheme.fg)
                    Text(fieldsByItem[item.id]?.value("amount")?.value
                         ?? item.createdAt.formatted(.dateTime.day().month(.abbreviated)))
                        .font(PalmyFont.caption)
                        .foregroundStyle(PalmyTheme.fgMuted)
                }
                Spacer()
            }
            .padding(12)
            .palmyCard()
        }
        .buttonStyle(.plain)
    }
}

extension ChatMessage: Hashable {
    static func == (a: ChatMessage, b: ChatMessage) -> Bool { a.id == b.id }
    func hash(into h: inout Hasher) { h.combine(id) }
}
