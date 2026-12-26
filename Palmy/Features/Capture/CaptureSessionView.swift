import Photos
import SwiftUI
import PhotosUI
import PalmyCore
import Speech

/// Capture session = exactly ONE item. A scrolling thread of the user's turns
/// (text bubbles, attachment thumbnails) plus one live "Palmy" bubble that
/// updates in place — confirming what it understood or asking one clarifying
/// question. No chat, no type picking; Save is instant.
struct CaptureSessionView: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// How the session was opened — decides the item's source and the initial UI.
    enum Entry {
        /// Capture tab: nothing started — the user picks talk or type.
        case idle
        /// Field tapped: keyboard up, empty session.
        case type
        /// Mic tapped: start listening now.
        case listen
        /// Scan finished: pages already attached.
        case scanned([Data])
        /// Paste chip: payload attached or prefilled.
        case pasted(ClipboardPayload)
        /// Photos/files attached at open.
        case attached(images: [Data], pdfs: [URL], source: ItemSource)
    }

    let entry: Entry
    /// RootView's coordinator — carries reschedule/celebrate/dropped-in wiring.
    var coordinator: CaptureCoordinator?
    var onSaved: (CaptureCoordinator.SavedResult) -> Void = { _ in }
    var onDismiss: () -> Void = {}

    @State private var vm: SessionVM?
    @State private var transcriber = SpeechTranscriber()
    @State private var settlingSpeech: Task<Void, Never>?
    @State private var isSaving = false
    @State private var confirmDiscard = false
    @State private var showScanner = false
    @State private var showFileImporter = false
    @State private var photoSelection: [PhotosPickerItem] = []
    @State private var changeDate = false
    @State private var pickClarifyDate = false
    @State private var remindMe = false
    @State private var composerFocused = false
    @FocusState private var fieldFocused: Bool
    @State private var cleanedSwap = false
    /// Mic/speech permission was denied — keyboard mode with a Settings note.
    @State private var micDenied = false

    var body: some View {
        VStack(spacing: 0) {
            header
            thread
            if let vm, vm.images.contains(where: \.hasLocation) {
                photoLocationConsent(vm)
                    .padding(.horizontal, PalmyTheme.Spacing.lg)
                    .padding(.bottom, 8)
            } else {
                palmyBubble
            }
            attachRow
            composer
            saveButton
        }
        // bg first, then the glow above it but under the content — flat
        // when the mic isn't live, static under Reduce Motion.
        .background {
            ZStack {
                PalmyTheme.bg
                if vm?.listening == true {
                    ListeningGlow(level: liveTranscriber.level)
                }
            }
        }
        .dismissKeyboardOnTap()
        .fullScreenCover(isPresented: $showScanner) {
            DocumentScanner(
                onSave: { data in
                    showScanner = false
                    vm?.addImages(data)
                },
                onCancel: { showScanner = false })
            .ignoresSafeArea()
        }
        .fileImporter(isPresented: $showFileImporter,
                      allowedContentTypes: [.pdf, .image],
                      allowsMultipleSelection: true) { result in
            if case .success(let urls) = result {
                Task {
                    var images: [Data] = []
                    var pdfs: [URL] = []
                    for url in urls {
                        let scoped = url.startAccessingSecurityScopedResource()
                        if url.pathExtension.lowercased() == "pdf" {
                            // copy into our sandbox so the session owns it
                            let dst = FileManager.default.temporaryDirectory
                                .appendingPathComponent("\(UUID().uuidString).pdf")
                            try? FileManager.default.copyItem(at: url, to: dst)
                            pdfs.append(dst)
                        } else if let data = try? Data(contentsOf: url) {
                            images.append(data)
                        }
                        if scoped { url.stopAccessingSecurityScopedResource() }
                    }
                    vm?.addImages(images)
                    vm?.addPDFs(pdfs)
                }
            }
        }
        .sheet(isPresented: $changeDate) {
            DateTimeSheet(date: Binding(
                get: { vm?.editedFire ?? env.now() },
                set: { vm?.editedFire = $0 }))
                .presentationDetents([.medium])
                .presentationBackground(PalmyTheme.bg)
        }
        .sheet(isPresented: $pickClarifyDate) {
            DateTimeSheet(date: Binding(
                get: { vm?.editedFire ?? env.now() },
                set: { vm?.setFireDate($0) }))
                .presentationDetents([.medium])
                .presentationBackground(PalmyTheme.bg)
        }
        .sheet(isPresented: $remindMe) {
            RemindMeSheet(initial: env.now(), now: env.now) { date in
                vm?.setFireDate(date)
            }
        }
        .confirmationDialog("Discard this?", isPresented: $confirmDiscard,
                            titleVisibility: .visible) {
            Button("Discard", role: .destructive) { close() }
            Button("Keep editing", role: .cancel) {}
        }
        .onChange(of: photoSelection) { _, items in
            guard !items.isEmpty else { return }
            Task {
                var data: [Data] = []
                for item in items {
                    // loadTransferable strips GPS EXIF; the original asset
                    // bytes keep it, and the picker grants us that asset.
                    if let id = item.itemIdentifier,
                       let d = await Self.originalPhotoData(localIdentifier: id) {
                        data.append(d)
                    } else if let d = try? await item.loadTransferable(type: Data.self) {
                        data.append(d)
                    }
                }
                photoSelection = []
                vm?.addImages(data)
            }
        }
        .onChange(of: liveTranscriber.isRunning) { _, running in
            if !running, vm?.listening == true, settlingSpeech == nil {
                settleListening()
            }
        }
        .onAppear { start() }
        .onDisappear {
            settlingSpeech?.cancel()
            settlingSpeech = nil
            liveTranscriber.stop()
        }
    }

    private var liveTranscriber: SpeechTranscriber { transcriber }

    /// Unadjusted asset bytes via PhotoKit — PhotosPicker's transferable
    /// data has location EXIF stripped; the original file keeps it.
    private static func originalPhotoData(localIdentifier: String) async -> Data? {
        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [localIdentifier],
                                              options: nil).firstObject else { return nil }
        let options = PHImageRequestOptions()
        options.version = .unadjusted
        options.deliveryMode = .highQualityFormat
        options.isNetworkAccessAllowed = true
        return await withCheckedContinuation { cont in
            var resumed = false
            PHImageManager.default().requestImageDataAndOrientation(for: asset, options: options) { data, _, _, _ in
                guard !resumed else { return }
                resumed = true
                cont.resume(returning: data)
            }
        }
    }

    // MARK: header

    private var header: some View {
        HStack {
            Button { requestClose() } label: {
                PalmyIcon(.close, size: 18)
                    .foregroundStyle(PalmyTheme.fg)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close")
            Spacer()
        }
        .padding(.horizontal, PalmyTheme.Spacing.md)
        .padding(.top, 4)
    }

    // MARK: thread

    /// The Capture-tab open: nothing started — a big mic and
    /// "Tap to talk or type" until the user picks talk or type.
    private var showIdle: Bool {
        guard case .idle = entry, let vm else { return false }
        return !vm.hasContent && !vm.listening && !fieldFocused
            && vm.images.isEmpty && vm.pdfs.isEmpty
    }

    private var idlePrompt: some View {
        VStack(spacing: 14) {
            Button { micTapped() } label: {
                PalmyIcon(.mic, size: 28)
                    .foregroundStyle(PalmyTheme.onAccent)
                    .frame(width: 64, height: 64)
                    .background(PalmyTheme.accent, in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Tap to talk")
            Text("Tap to talk or type")
                .font(PalmyFont.caption)
                .foregroundStyle(PalmyTheme.fgMuted)
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder private var thread: some View {
        if showIdle {
            idlePrompt
                .frame(maxHeight: .infinity)
        } else {
            ScrollView {
            VStack(alignment: .trailing, spacing: 8) {
                ForEach(Array((vm?.turns ?? []).enumerated()), id: \.offset) { _, turn in
                    Text(turn)
                        .font(PalmyFont.body)
                        .foregroundStyle(PalmyTheme.fg)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(PalmyTheme.surfaceRaised,
                                    in: RoundedRectangle(cornerRadius: PalmyTheme.Radius.sheet,
                                                         style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: PalmyTheme.Radius.sheet,
                                                  style: .continuous)
                            .strokeBorder(PalmyTheme.border, lineWidth: 0.5))
                        .frame(maxWidth: 300, alignment: .trailing)
                }
                attachmentStrip
                if let vm, vm.images.contains(where: \.hasLocation) {
                    switch vm.bubble {
                    case .note, .reminder, .clarify: palmyBubble
                    case .photos: EmptyView()
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.horizontal, PalmyTheme.Spacing.lg)
            .padding(.vertical, 8)
            }
            .scrollDismissesKeyboard(.interactively)
            .frame(maxHeight: .infinity)
        }
    }

    private func photoLocationConsent(_ model: SessionVM) -> some View {
        @Bindable var vm = model
        return Toggle(isOn: $vm.includePhotoLocations) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Save photo location")
                    .font(PalmyFont.body.weight(.semibold))
                    .foregroundStyle(PalmyTheme.fg)
                Text("Look up the photo’s GPS in Maps. Saved places sync and can appear in Ask Palmy.")
                    .font(PalmyFont.footnote)
                    .foregroundStyle(PalmyTheme.fgMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .tint(PalmyTheme.accentFoot)
        .padding(12)
        .background(PalmyTheme.surface, in: RoundedRectangle(cornerRadius: PalmyTheme.Radius.card))
        .overlay(RoundedRectangle(cornerRadius: PalmyTheme.Radius.card).strokeBorder(PalmyTheme.border))
        .accessibilityIdentifier("savePhotoLocation")
    }

    @ViewBuilder private var attachmentStrip: some View {
        let images = vm?.images ?? []
        let pdfs = vm?.pdfs ?? []
        if !images.isEmpty || !pdfs.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(images) { img in
                        sessionTile(image: UIImage(data: img.data), name: nil) {
                            vm?.removeImage(img)
                        }
                    }
                    ForEach(pdfs) { pdf in
                        sessionTile(image: nil, name: pdf.name) {
                            vm?.removePDF(pdf)
                        }
                    }
                }
            }
            .padding(.top, 6) // the × sits inside the tile corner — don't clip it
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }

    private func sessionTile(image: UIImage?, name: String?,
                             onRemove: @escaping () -> Void) -> some View {
        ZStack(alignment: .topTrailing) {
            VStack(spacing: 4) {
                Group {
                    if let image {
                        Image(uiImage: image).resizable().scaledToFill()
                    } else {
                        PalmyTheme.surfaceRaised
                            .overlay(PalmyIcon(.docs, size: 22)
                                .foregroundStyle(PalmyTheme.accent))
                    }
                }
                .frame(width: 64, height: 84)
                .clipped()
                .clipShape(RoundedRectangle(cornerRadius: PalmyTheme.Radius.control))
                .overlay(RoundedRectangle(cornerRadius: PalmyTheme.Radius.control)
                    .strokeBorder(PalmyTheme.border, lineWidth: 0.5))
                if let name {
                    Text(name)
                        .font(.system(size: 10))
                        .foregroundStyle(PalmyTheme.fgMuted)
                        .lineLimit(1)
                        .frame(width: 64)
                }
            }
            Button(action: onRemove) {
                PalmyIcon(.close, size: 12)
                    .foregroundStyle(PalmyTheme.bg)
                    .frame(width: 24, height: 24)
                    .background(PalmyTheme.fg.opacity(0.85), in: Circle())
                    .overlay(Circle().strokeBorder(PalmyTheme.bg, lineWidth: 1.5))
                    .padding(4)
                    .frame(width: 44, height: 44, alignment: .topTrailing)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(name.map { Text("Remove \($0)") }
                ?? Text("Remove photo"))
        }
    }

    // MARK: Palmy bubble

    @ViewBuilder private var palmyBubble: some View {
        if let vm, !showIdle {
            HStack(alignment: .top, spacing: 8) {
                PalmyMascot(state: vm.listening ? .listening : .idle, size: 24)
                VStack(alignment: .leading, spacing: 8) {
                    Text(vm.bubbleText)
                        .font(PalmyFont.speech)
                        .foregroundStyle(PalmyTheme.fg)
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.2),
                                   value: vm.bubbleText)
                    if case .reminder = vm.bubble {
                        Button { changeDate = true } label: {
                            Text("Change")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(PalmyTheme.fg)
                        }
                        .frame(minHeight: 32)
                        .accessibilityLabel("Change reminder time")
                    } else if case .clarify = vm.bubble {
                        HStack(spacing: 8) {
                            clarifyChip("Today") {
                                vm.setFireDate(SessionVM.atNine(daysFromNow: 0,
                                                                now: env.now()))
                            }
                            clarifyChip("Tomorrow") {
                                vm.setFireDate(SessionVM.atNine(daysFromNow: 1,
                                                                now: env.now()))
                            }
                            clarifyChip("Pick a date") { pickClarifyDate = true }
                        }
                    } else if case .note = vm.bubble {
                        Button { remindMe = true } label: {
                            HStack(spacing: 5) {
                                PalmyIcon(.bell, size: 12)
                                    .foregroundStyle(PalmyTheme.fgMuted)
                                Text("Remind me")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(PalmyTheme.fg)
                            }
                            .padding(.horizontal, 10)
                            .frame(height: 28)
                            .overlay(Capsule().strokeBorder(PalmyTheme.border, lineWidth: 1))
                            .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Remind me")
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, PalmyTheme.Spacing.lg)
            .padding(.bottom, 8)
        }
    }

    private func clarifyChip(_ title: LocalizedStringKey,
                             action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(PalmyTheme.fg)
                .padding(.horizontal, 14).frame(height: 36)
                .overlay(RoundedRectangle(cornerRadius: PalmyTheme.Radius.control)
                    .strokeBorder(PalmyTheme.border, lineWidth: 1))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: bottom

    /// attach row: scan / photos / file / paste — four 44pt Solar buttons.
    private var attachRow: some View {
        HStack(spacing: PalmyTheme.Spacing.md) {
            attachButton(icon: .camera, label: "Scan a document") {
                showScanner = true
            }
            PhotosPicker(selection: $photoSelection, maxSelectionCount: 5,
                         matching: .images, preferredItemEncoding: .current, photoLibrary: .shared()) {
                PalmyIcon(.photos, size: 22)
                    .foregroundStyle(PalmyTheme.fg)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Choose photos")
            attachButton(icon: .documentAdd, label: "Import file") {
                showFileImporter = true
            }
            PasteButton(supportedContentTypes: [.url, .plainText, .image]) { _ in
                let pb = UIPasteboard.general
                if let url = pb.url {
                    vm?.appendText(url.absoluteString)
                } else if let string = pb.string {
                    vm?.appendText(string)
                } else if let images = pb.images {
                    vm?.addImages(images.compactMap {
                        $0.pngData() ?? $0.jpegData(compressionQuality: 1)
                    })
                }
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .buttonBorderShape(.circle)
            .tint(PalmyTheme.bg)
            .frame(width: 44, height: 44)
            .accessibilityLabel("Paste")
            Spacer()
        }
        .padding(.horizontal, PalmyTheme.Spacing.lg)
        .padding(.bottom, 8)
    }

    private func attachButton(icon: PalmyIconName, label: String,
                              action: @escaping () -> Void) -> some View {
        Button(action: action) {
            PalmyIcon(icon, size: 22)
                .foregroundStyle(PalmyTheme.fg)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    @ViewBuilder private var composer: some View {
        HStack(spacing: 10) {
            if vm?.listening == true {
                if settlingSpeech == nil {
                    waveform
                    TimelineView(.periodic(from: .now, by: 1)) { _ in
                        Text(timerText)
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(PalmyTheme.fgMuted)
                            .tabular()
                    }
                }
                Button(action: stopListeningForTyping) {
                    transcriptText(settled: joinedComposerText(vm?.composer ?? "", liveTranscriber.finalText),
                                   preview: liveTranscriber.previewText,
                                   placeholder: String(localized: "Listening…"))
                        .font(PalmyFont.body)
                        .multilineTextAlignment(.leading)
                        .lineLimit(4)
                        .truncationMode(.head)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint("Edit transcript")
                .accessibilityIdentifier(liveTranscriber.previewText.isEmpty
                                         ? "captureLiveSettled" : "captureLivePreview")
            } else {
                TextField(idleComposerPrompt, text: Binding(
                            get: { vm?.composer ?? "" },
                            set: { vm?.composer = $0 }),
                          axis: .vertical)
                    .font(PalmyFont.body)
                    .foregroundStyle(PalmyTheme.fg)
                    .focused($fieldFocused)
                    .lineLimit(1...4)
                    .onSubmit { vm?.appendTurn() }
                    .accessibilityLabel("Session composer")
                    .accessibilityIdentifier("sessionComposer")
                if !(vm?.composer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true) {
                    Button { vm?.appendTurn() } label: {
                        PalmyIcon(.send, size: 20)
                            .foregroundStyle(PalmyTheme.fg)
                            .frame(width: 40, height: 40)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Send")
                    .accessibilityIdentifier("sessionSend")
                }
            }
            Button { micTapped() } label: {
                PalmyIcon(vm?.listening == true ? .stop : .mic,
                          size: vm?.listening == true ? 20 : 22)
                    .foregroundStyle(vm?.listening == true
                                     ? PalmyTheme.onAccent : PalmyTheme.fg)
                    .frame(width: 40, height: 40)
                    .background(vm?.listening == true ? PalmyTheme.accent : .clear,
                                in: Circle())
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(vm?.listening == true
                                ? "Stop listening" : "Dictate")
            .disabled(settlingSpeech != nil || isSaving)
        }
        .padding(.leading, 16)
        .padding(.trailing, 6)
        .frame(minHeight: 48)
        .background(PalmyTheme.surface, in: Capsule())
        .overlay(Capsule().strokeBorder(PalmyTheme.border, lineWidth: 0.5))
        .padding(.horizontal, PalmyTheme.Spacing.lg)
        .padding(.bottom, micDenied || liveTranscriber.capWarning ? 4 : 8)
        if settlingSpeech != nil {
            Text("Tidying transcript…")
                .font(PalmyFont.footnote)
                .foregroundStyle(PalmyTheme.fgMuted)
                .padding(.horizontal, PalmyTheme.Spacing.lg)
                .padding(.bottom, PalmyTheme.Spacing.xs)
                .accessibilityIdentifier("captureTranscriptFormatting")
        } else if liveTranscriber.capWarning {
            Text("Wrapping up in 30 s — finishing this take.")
                .font(.system(size: 13))
                .foregroundStyle(PalmyTheme.fgMuted)
                .padding(.horizontal, PalmyTheme.Spacing.lg)
                .padding(.bottom, 4)
        }
        if micDenied { micOffNote }
    }

    /// Mic/speech permission denied — keyboard mode with a way out to
    /// Settings. One line under the composer.
    private var micOffNote: some View {
        HStack(spacing: 4) {
            Text("Microphone is off — type instead.")
                .font(.system(size: 13))
                .foregroundStyle(PalmyTheme.fgMuted)
            Button {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
            } label: {
                Text("Turn on in Settings")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(PalmyTheme.fg)
            }
            .frame(minHeight: 32)
            .accessibilityLabel("Turn on in Settings")
        }
        .padding(.horizontal, PalmyTheme.Spacing.lg)
        .padding(.bottom, 4)
    }

    private var idleComposerPrompt: LocalizedStringKey {
        if case .idle = entry { return "Or type here…" }
        return "Say or type more…"
    }

    private var waveform: some View {
        HStack(spacing: 2.5) {
            ForEach(0..<3, id: \.self) { i in
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(PalmyTheme.accent)
                    .frame(width: 3,
                           height: 6 + CGFloat(sampleLevel(i)) * 14
                                    + CGFloat(i == 1 ? 4 : 0))
            }
        }
        .frame(height: 18)
        .animation(.easeOut(duration: 0.1), value: liveTranscriber.levels)
        .accessibilityHidden(true)
    }

    /// Rolling history → the 3 bars, newest on the right.
    private func sampleLevel(_ i: Int) -> Float {
        let levels = liveTranscriber.levels
        return levels[max(0, levels.count - 3 + i)]
    }

    @State private var listenStart: Date?

    private var timerText: String {
        let s = listenStart.map { Date().timeIntervalSince($0) }
            ?? liveTranscriber.recordedSeconds
        return String(format: "%d:%02d", Int(s) / 60, Int(s) % 60)
    }

    private var saveButton: some View {
        let canSave = !isSaving && vm?.hasContent == true
        return Button {
            guard !isSaving, let vm else { return }
            isSaving = true
            Task {
                defer { isSaving = false }
                settleListening()
                let pending = settlingSpeech
                await pending?.value
                guard pending?.isCancelled != true else { return }
                if let result = await vm.save(using: coordinator
                                              ?? CaptureCoordinator(env: env)) {
                    dismiss()
                    onSaved(result)
                }
            }
        } label: {
            Text("Save")
                .font(PalmyFont.bvp(PalmyFont.BVP.bold, size: 17))
                .foregroundStyle(PalmyTheme.onAccent)
                .frame(maxWidth: .infinity, minHeight: 52)
                .background(PalmyTheme.accent,
                            in: RoundedRectangle(cornerRadius: PalmyTheme.Radius.card))
        }
        .disabled(!canSave)
        .opacity(canSave ? 1 : 0.45)
        .padding(.horizontal, PalmyTheme.Spacing.lg)
        .padding(.bottom, 12)
        .accessibilityIdentifier("sessionSave")
    }

    // MARK: lifecycle

    private func start() {
        if vm == nil {
            let v = SessionVM(env: env, entrySource: entrySource())
            switch entry {
            case .idle:
                break // the idle prompt waits for a choice
            case .type:
                fieldFocused = true
            case .listen:
                break // micTapped() below flips listening on
            case .scanned(let data):
                v.images = data.map(SessionVM.SessionImage.init)
            case .pasted(let payload):
                switch payload {
                case .text(let t):
                    v.turns = [t]
                case .images(let data):
                    v.images = data.map(SessionVM.SessionImage.init)
                }
            case .attached(let images, let pdfs, _):
                v.images = images.map(SessionVM.SessionImage.init)
                v.addPDFs(pdfs)
            }
            v.includePhotoLocations = v.images.contains(where: \.hasLocation)
            vm = v
            v.reparse()
        }
        if case .listen = entry { micTapped() }
    }

    private func entrySource() -> ItemSource {
        switch entry {
        case .idle, .type: return .text
        case .listen: return .voice
        case .scanned: return .camera
        case .pasted: return .paste
        case .attached(_, _, let source): return source
        }
    }

    private func micTapped() {
        guard let vm else { return }
        if vm.listening {
            settleListening()
            return
        }
        if env.speechPermissionsGranted || liveTranscriber.isFake {
            startListening()
        } else {
            Task {
                let ok = await SpeechTranscriber.requestPermissions()
                env.speechPermissionsGranted = ok
                await MainActor.run {
                    if ok {
                        startListening()
                    } else {
                        // Denied: keyboard mode with a Settings note.
                        micDenied = true
                        fieldFocused = true
                    }
                }
            }
        }
    }

    /// The live take: finalized text followed by the in-flight partial.
    private var liveTakeText: String {
        liveTranscriber.transcript
    }

    /// base + live, with a single space between non-empty halves.
    private func joinedComposerText(_ base: String, _ live: String) -> String {
        if base.isEmpty { return live }
        if live.isEmpty { return base }
        return base + (base.hasSuffix(" ") || base.hasSuffix("\n") ? "" : " ") + live
    }

    /// Tap on the transcript while listening: the mic yields to the keyboard —
    /// stop the take, keep the cleaned text and focus the field.
    private func stopListeningForTyping() {
        guard vm?.listening == true else { return }
        settleListening(forTyping: true)
    }

    private func settleListening(forTyping: Bool = false) {
        guard vm?.listening == true, settlingSpeech == nil else { return }
        liveTranscriber.stop(allowPolishCompletion: true)
        settlingSpeech = Task { @MainActor in
            guard !Task.isCancelled else { return }
            if forTyping {
                finishListening()
                liveTranscriber.stop()
                settlingSpeech = nil
                fieldFocused = true
                return
            }
            let raw = liveTranscriber.rawTranscript
            let formatted = await LiveSpeechPolisher.formatCapture(raw) { text in
                #if DEBUG
                if let fixture = ProcessInfo.processInfo.environment["PALMY_CAPTURE_FORMAT_FIXTURE"] {
                    try await Task.sleep(for: .milliseconds(350))
                    return fixture
                }
                if ProcessInfo.processInfo.arguments.contains("-PalmyFailCaptureFormat") {
                    throw URLError(.timedOut)
                }
                #endif
                guard !liveTranscriber.isFake else { return nil }
                return try await env.polishSpeech(text, forCapture: true)
            }
            guard !Task.isCancelled else { return }
            finishListening(formatted: formatted)
            liveTranscriber.stop()
            settlingSpeech = nil
        }
    }

    private func startListening() {
        vm?.listening = true
        vm?.entrySource = .voice
        listenStart = Date()
        let t = liveTranscriber
        t.locale = .current
        t.canStream = { env.isOnline && !env.meetingConnectionConstrained }
        t.tokenFetcher = { p in try? await env.extraction.sttCredential(providers: p) }
        t.onCloudUsage = { words, seconds in env.reportVoiceUsage(words: words, seconds: seconds) }
        t.polishOperation = { [weak t] text in
            #if DEBUG
            if let fixture = ProcessInfo.processInfo.environment["PALMY_CAPTURE_PHRASE_FIXTURE"] {
                try await Task.sleep(for: .milliseconds(400))
                return fixture
            }
            #endif
            guard t?.isFake == false else { return nil }
            return try await env.polishSpeech(text)
        }
        let repo = env.repo
        t.contextProvider = {
            let tags = (try? repo?.allTags(limit: 100).map(\.name)) ?? []
            var words: [String] = []
            if let items = try? repo?.recent(limit: 60) {
                for item in items {
                    for w in item.title.split(whereSeparator: {
                        $0.isWhitespace || $0.isPunctuation }) {
                        let word = String(w)
                        if word.count >= 4 && !words.contains(word) { words.append(word) }
                    }
                }
            }
            return Array((tags + words).prefix(150))
        }
        if !t.isRunning { t.start() }
    }

    private func finishListening(formatted: String? = nil) {
        guard let vm else { return }
        vm.listening = false
        listenStart = nil
        let raw = liveTranscriber.rawTranscript
        guard !raw.isEmpty else { return }
        vm.voiceSeconds += liveTranscriber.recordedSeconds
        let cleaned = formatted ?? SpeechPresentation.clean(liveTranscriber.transcript)
        if cleaned != raw { vm.rawVoiceText = raw }
        // The take replaces itself in place — typed text stays in front.
        let final = joinedComposerText(vm.composer, cleaned)
        if reduceMotion {
            vm.composer = final
        } else {
            withAnimation(.easeOut(duration: 0.2)) { cleanedSwap = true }
            vm.composer = final
        }
        vm.reparse()
    }

    private func requestClose() {
        if vm?.hasContent == true || (vm?.listening == true && !liveTakeText.isEmpty) {
            confirmDiscard = true
        } else {
            close()
        }
    }

    private func close() {
        settlingSpeech?.cancel()
        liveTranscriber.stop()
        dismiss()
        onDismiss()
    }
}

// MARK: - View model

/// Turns + attachments + the single live Palmy bubble. Recomputes the
/// reminder parse on the combined text after each turn or attachment.
@Observable
final class SessionVM {
    struct SessionPDF: Identifiable {
        let id = UUID()
        let url: URL
        let name: String
    }

    /// Identity per tile so removing one can't shift another's × target.
    struct SessionImage: Identifiable {
        let id = UUID()
        let data: Data
        let hasLocation: Bool

        init(_ data: Data) {
            self.data = data
            hasLocation = PhotoLocation(imageData: data) != nil
        }
    }

    enum BubbleKind {
        case note, photos(photos: Int, files: Int), reminder, clarify
    }

    private let env: AppEnvironment
    var entrySource: ItemSource

    var turns: [String] = []
    var images: [SessionImage] = []
    var includePhotoLocations = false
    var pdfs: [SessionPDF] = []
    var composer = ""
    var listening = false
    var voiceSeconds: Double = 0
    /// The uncleaned take when it differed from the cleaned composer text.
    var rawVoiceText: String?
    var draft: ReminderDraft?
    var editedFire: Date?

    private var parseTask: Task<Void, Never>?

    init(env: AppEnvironment, entrySource: ItemSource) {
        self.env = env
        self.entrySource = entrySource
    }

    var hasContent: Bool {
        !composer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !turns.isEmpty || !images.isEmpty || !pdfs.isEmpty
    }

    var bubble: BubbleKind {
        if let draft, draft.fireAt != nil || editedFire != nil { return .reminder }
        if let draft, draft.anchorFieldKey != nil { return .clarify }
        if turns.isEmpty && composer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           images.count + pdfs.count > 0 {
            return .photos(photos: images.count, files: pdfs.count)
        }
        return .note
    }

    var bubbleText: String {
        switch bubble {
        case .reminder:
            let date = (editedFire ?? draft?.fireAt ?? Date())
                .formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated)
                    .hour().minute())
            return String(localized: "I'll remind you \(date)")
        case .clarify:
            return String(localized: "When is it due?")
        case .photos(let photos, let files):
            var parts: [String] = []
            if photos > 0 {
                parts.append(String(localized: "Got \(photos) photos"))
            }
            if files > 0 {
                parts.append(photos > 0
                    ? String(localized: "\(files) files")
                    : String(localized: "Got \(files) files"))
            }
            let joined = parts.count > 1
                ? String(localized: "\(parts[0]) and \(parts[1])")
                : parts[0]
            return String(localized: "\(joined) — I'll read them after you save.")
        case .note:
            return String(localized: "I'll keep this as a note.")
        }
    }

    func appendText(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        turns.append(t)
        reparse()
    }

    /// Return/send: the composer becomes a turn.
    func appendTurn() {
        appendText(composer)
        composer = ""
    }

    func addImages(_ data: [Data]) {
        images.append(contentsOf: data.map(SessionImage.init))
        if images.contains(where: \.hasLocation) { includePhotoLocations = true }
        reparse()
    }

    func addPDFs(_ urls: [URL]) {
        pdfs.append(contentsOf: urls.map {
            SessionPDF(url: $0, name: $0.deletingPathExtension().lastPathComponent)
        })
        reparse()
    }

    func removeImage(_ img: SessionImage) {
        images.removeAll { $0.id == img.id }
        if !images.contains(where: \.hasLocation) { includePhotoLocations = false }
        reparse()
    }

    func removePDF(_ pdf: SessionPDF) {
        pdfs.removeAll { $0.id == pdf.id }
        reparse()
    }

    /// A clarifying chip or the date sheet resolved a fire time.
    func setFireDate(_ date: Date) {
        editedFire = date
        if draft == nil {
            draft = ReminderDraft(title: "", anchorFieldKey: nil,
                                  offsetSeconds: nil, fireAt: date)
        } else {
            draft?.fireAt = date
        }
    }

    static func atNine(daysFromNow days: Int, now: Date) -> Date {
        let cal = Calendar.current
        let day = cal.date(byAdding: .day, value: days,
                           to: cal.startOfDay(for: now)) ?? now
        return cal.date(bySettingHour: 9, minute: 0, second: 0, of: day) ?? day
    }

    /// Debounced re-parse of the combined session text.
    func reparse() {
        parseTask?.cancel()
        parseTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled, let self else { return }
            let text = self.combinedText()
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-PalmyFakeTranscript"),
               !text.isEmpty {
                let day = Calendar.current.startOfDay(for: self.env.now())
                    .addingTimeInterval(8 * 86400)
                self.draft = ReminderDraft(title: "Pay internet", anchorFieldKey: nil,
                                           offsetSeconds: nil,
                                           fireAt: day.addingTimeInterval(9 * 3600))
                self.editedFire = self.draft?.fireAt
                return
            }
            if ProcessInfo.processInfo.arguments.contains("-PalmySessionClarify"),
               !text.isEmpty {
                self.draft = ReminderDraft(title: "Pay the bill",
                                           anchorFieldKey: "dueDate",
                                           offsetSeconds: nil, fireAt: nil)
                return
            }
            #endif
            guard !text.isEmpty else {
                self.draft = nil
                self.editedFire = nil
                return
            }
            if let d = try? await self.env.extraction.parseReminder(
                text, now: self.env.now(), timeZone: .current), !Task.isCancelled {
                self.draft = d
                if d.fireAt != nil { self.editedFire = d.fireAt }
            }
        }
    }

    func combinedText() -> String {
        (turns + [composer.trimmingCharacters(in: .whitespacesAndNewlines)])
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
    }

    func reminderDraft() -> ReminderDraft? {
        var d = draft
        if let editedFire {
            if d == nil {
                d = ReminderDraft(title: "", anchorFieldKey: nil,
                                  offsetSeconds: nil, fireAt: editedFire)
            } else {
                d?.fireAt = editedFire
            }
        }
        return d
    }

    @MainActor
    func save(using coord: CaptureCoordinator) async -> CaptureCoordinator.SavedResult? {
        return await coord.saveSession(
            CaptureBundle(text: combinedText(), images: images.map(\.data),
                          pdfURLs: pdfs.map(\.url), source: entrySource,
                          voiceSeconds: voiceSeconds > 0 ? voiceSeconds : nil,
                          originalText: rawVoiceText, includePhotoLocations: includePhotoLocations),
            reminder: reminderDraft())
    }
}
