import PalmyCore
import SwiftUI
import UIKit

/// Dictate-anywhere sheet: launched from the "Dictate with Palmy" App
/// Intent / Control Center / Lock Screen widget. Listens immediately, then
/// formats the take into the chosen style and puts it on the clipboard so
/// it can be pasted into any app.
@Observable
final class DictateViewModel {
    enum Phase { case listening, done }

    let transcriber = SpeechTranscriber()
    var style: DictateStyle
    var tone: DictateTone = .neutral
    private(set) var phase: Phase = .listening
    private(set) var resultText = ""
    private(set) var resultSubject: String?
    var formatting = false
    var copied = false
    /// 402 → the cloud formatter is paused; we fell back to "As spoken".
    var quotaPaused = false
    var micDenied = false
    var formatFailed = false

    private let env: AppEnvironment
    private let coordinator: CaptureCoordinator
    private var voiceSeconds: Double = 0
    private var voiceWords: Int = 0
    private var cloudSTT = false

    init(env: AppEnvironment, coordinator: CaptureCoordinator) {
        self.env = env
        self.coordinator = coordinator
        self.style = DictateStyle(rawValue: AppPrefs.dictationStyle) ?? .asSpoken

        let id = AppPrefs.dictationLocale.isEmpty
            ? Locale.current.identifier : AppPrefs.dictationLocale
        transcriber.locale = Locale(identifier: id)
        transcriber.tokenFetcher = { try? await env.extraction.sttToken() ?? nil }
    }

    func startListening() {
        phase = .listening
        resultText = ""
        resultSubject = nil
        copied = false
        quotaPaused = false
        formatFailed = false
        voiceSeconds = 0
        voiceWords = 0
        cloudSTT = false
        Task { @MainActor in
            let ok = env.speechPermissionsGranted || transcriber.isFake
                ? true : await SpeechTranscriber.requestPermissions()
            guard ok else { micDenied = true; return }
            if !transcriber.isRunning { transcriber.start() }
        }
    }

    /// Done: stop, format in the selected style, copy to the clipboard.
    func done() {
        let raw = transcriber.transcript
        guard !raw.isEmpty else { return }
        let words = raw.split(whereSeparator: { $0.isWhitespace }).count
        voiceSeconds = transcriber.recordedSeconds
        voiceWords = words
        cloudSTT = transcriber.usedCloudSTT
        transcriber.stop()
        Task { await applyStyle(raw: raw, copy: true) }
    }

    /// Re-format into another style after Done (each cloud style = 1 AI use).
    func selectStyle(_ new: DictateStyle, raw: String) {
        style = new
        AppPrefs.dictationStyle = new.rawValue
        Task { await applyStyle(raw: raw, copy: phase == .done) }
    }

    var rawTranscript: String { transcriber.transcript }

    /// The take the last Done produced — basis for re-formatting.
    private(set) var lastRaw = ""

    private func applyStyle(raw: String, copy: Bool) async {
        if phase == .listening { lastRaw = raw }
        formatting = true
        formatFailed = false
        defer { formatting = false }
        var text: String
        var subject: String? = nil
        if style == .asSpoken {
            text = TranscriptCleaner.clean(raw)
        } else {
            do {
                let out = try await env.extraction.formatDictation(
                    text: String(raw.prefix(4000)),
                    style: style.apiValue, tone: tone.rawValue,
                    language: transcriber.locale.language.languageCode?.identifier,
                    uiLocale: .current)
                text = out.text
                subject = out.subject
            } catch let e as ProviderError {
                if case .quotaExceeded = e {
                    quotaPaused = true
                    text = TranscriptCleaner.clean(raw)
                } else {
                    formatFailed = true
                    text = TranscriptCleaner.clean(raw)
                }
            } catch {
                formatFailed = true
                text = TranscriptCleaner.clean(raw)
            }
        }
        resultText = text
        resultSubject = subject
        phase = .done
        if copy { copyToClipboard() }
        reportVoiceIfNeeded()
    }

    func copyToClipboard() {
        UIPasteboard.general.string =
            DictateComposer.clipboardText(subject: resultSubject, text: resultText)
        copied = true
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }

    func share() {
        Task {
            await SharePresenter.present(items: [
                DictateComposer.clipboardText(subject: resultSubject, text: resultText)])
        }
    }

    func saveToPalmy() {
        coordinator.saveText(
            DictateComposer.clipboardText(subject: resultSubject, text: resultText),
            source: .voice)
    }

    private func reportVoiceIfNeeded() {
        // Only cloud STT counts against voice seconds; the on-device Apple
        // engine is free.
        guard cloudSTT, voiceSeconds > 0 else { return }
        coordinator.reportVoice(voiceWords, Int(voiceSeconds))
        cloudSTT = false
    }
}

struct DictateView: View {
    @State var vm: DictateViewModel
    let onClose: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: PalmyTheme.Spacing.md) {
            header
            waveform.frame(height: 28)
            transcriptArea
            chips
            if vm.phase == .done { resultActions }
            Spacer(minLength: 0)
            bottomBar
        }
        .padding(.horizontal, PalmyTheme.Spacing.lg)
        .padding(.bottom, PalmyTheme.Spacing.md)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            ZStack {
                PalmyTheme.bg
                ListeningGlow(level: vm.transcriber.level, flat: reduceMotion)
            }
        }
        .onAppear {
            vm.startListening()
            #if DEBUG
            // Screenshot/test hooks: -PalmyDictateStyle email picks a chip,
            // -PalmyDictateDone hits Done once the fake transcript lands.
            let args = ProcessInfo.processInfo.arguments
            if let i = args.firstIndex(of: "-PalmyDictateStyle"),
               args.indices.contains(i + 1),
               let s = DictateStyle(rawValue: args[i + 1]) {
                vm.style = s
            }
            if args.contains("-PalmyDictateDone") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 8) { vm.done() }
            }
            #endif
        }
        .onDisappear { vm.transcriber.stop() }
    }

    private var header: some View {
        HStack {
            Text(vm.phase == .done
                 ? String(localized: "Ready to paste")
                 : String(localized: "Dictate"))
                .font(PalmyFont.headline)
                .foregroundStyle(PalmyTheme.fg)
            Spacer()
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(PalmyTheme.fgMuted)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(String(localized: "Close"))
        }
    }

    private var waveform: some View {
        HStack(spacing: 3) {
            ForEach(Array(vm.transcriber.levels.enumerated()), id: \.offset) { _, lv in
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(PalmyTheme.accent.opacity(0.35 + 0.65 * Double(lv)))
                    .frame(width: 3, height: 4 + 24 * CGFloat(lv))
            }
        }
        .animation(.easeOut(duration: 0.1), value: vm.transcriber.levels)
    }

    @ViewBuilder private var transcriptArea: some View {
        ScrollViewReader { proxy in
            ScrollView {
                if vm.phase == .done {
                    VStack(alignment: .leading, spacing: 6) {
                        if let subject = vm.resultSubject {
                            Text("Subject: \(subject)")
                                .font(PalmyFont.body.weight(.semibold))
                                .foregroundStyle(PalmyTheme.fg)
                        }
                        Text(vm.resultText)
                            .font(PalmyFont.body)
                            .foregroundStyle(PalmyTheme.fg)
                            .textSelection(.enabled)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .id("result")
                } else {
                    Text(vm.transcriber.transcript.isEmpty
                         ? String(localized: "Listening…")
                         : vm.transcriber.transcript)
                        .font(PalmyFont.body)
                        .foregroundStyle(vm.transcriber.transcript.isEmpty
                                         ? PalmyTheme.fgMuted : PalmyTheme.fg)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .id("live")
                }
            }
            .frame(minHeight: 90, maxHeight: 180)
            .onChange(of: vm.transcriber.transcript) { _, _ in
                withAnimation { proxy.scrollTo("live", anchor: .bottom) }
            }
        }

        if vm.quotaPaused {
            HStack {
                Text("AI limit reached — used As spoken instead.")
                    .font(PalmyFont.footnote)
                    .foregroundStyle(PalmyTheme.fgMuted)
                Button(String(localized: "Upgrade")) {
                    NotificationCenter.default.post(name: .palmyOpenPaywall, object: nil)
                }
                .font(PalmyFont.footnote.weight(.semibold))
                .foregroundStyle(PalmyTheme.accent)
            }
        } else if vm.formatFailed {
            Text("Couldn't reach the formatter — used As spoken instead.")
                .font(PalmyFont.footnote)
                .foregroundStyle(PalmyTheme.fgMuted)
        } else if vm.micDenied {
            Text("Microphone and speech access are off — enable them in Settings.")
                .font(PalmyFont.footnote)
                .foregroundStyle(PalmyTheme.fgMuted)
        }
    }

    private var chips: some View {
        VStack(alignment: .leading, spacing: PalmyTheme.Spacing.sm) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(DictateStyle.allCases) { s in
                        chip(s.label, selected: vm.style == s) {
                            if vm.phase == .done {
                                vm.selectStyle(s, raw: vm.lastRaw)
                            } else {
                                vm.style = s
                                AppPrefs.dictationStyle = s.rawValue
                            }
                        }
                        .accessibilityIdentifier("dictateStyle_\(s.rawValue)")
                    }
                }
            }
            Menu {
                ForEach(DictateTone.allCases) { t in
                    Button {
                        vm.tone = t
                        if vm.phase == .done && vm.style != .asSpoken {
                            vm.selectStyle(vm.style, raw: vm.lastRaw)
                        }
                    } label: {
                        if t == vm.tone {
                            Label(t.label, systemImage: "checkmark")
                        } else {
                            Text(t.label)
                        }
                    }
                }
            } label: {
                Label(String(localized: "Tone: \(vm.tone.label)"),
                      systemImage: "slider.horizontal.3")
                    .font(PalmyFont.footnote)
                    .foregroundStyle(PalmyTheme.fgMuted)
            }
        }
    }

    private func chip(_ label: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(PalmyFont.footnote.weight(.semibold))
                .foregroundStyle(selected ? PalmyTheme.bg : PalmyTheme.fg)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(selected ? PalmyTheme.accent : PalmyTheme.surface,
                            in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private var resultActions: some View {
        HStack(spacing: PalmyTheme.Spacing.lg) {
            Button { vm.share() } label: {
                Label(String(localized: "Share…"), systemImage: "square.and.arrow.up")
            }
            Button { vm.saveToPalmy() } label: {
                Label(String(localized: "Save to Palmy"), systemImage: "tray.and.arrow.down")
            }
            Button { vm.startListening() } label: {
                Label(String(localized: "Dictate again"), systemImage: "mic")
            }
        }
        .font(PalmyFont.footnote.weight(.semibold))
        .foregroundStyle(PalmyTheme.accent)
    }

    private var bottomBar: some View {
        VStack(spacing: PalmyTheme.Spacing.sm) {
            if vm.copied {
                Text("Copied — paste it anywhere")
                    .font(PalmyFont.footnote.weight(.semibold))
                    .foregroundStyle(PalmyTheme.accent)
                    .transition(.opacity)
            }
            if vm.phase == .listening {
                Button { vm.done() } label: {
                    ZStack {
                        Circle().fill(PalmyTheme.accent)
                        if vm.formatting {
                            ProgressView().tint(PalmyTheme.bg)
                        } else {
                            Image(systemName: "checkmark")
                                .font(.system(size: 24, weight: .bold))
                                .foregroundStyle(PalmyTheme.bg)
                        }
                    }
                    .frame(width: 64, height: 64)
                }
                .buttonStyle(.plain)
                .disabled(vm.transcriber.transcript.isEmpty || vm.formatting)
                .opacity(vm.transcriber.transcript.isEmpty ? 0.4 : 1)
                .accessibilityLabel(String(localized: "Done"))
                .accessibilityIdentifier("dictateDone")
            }
        }
        .animation(.easeOut(duration: 0.2), value: vm.copied)
    }
}

/// Presents UIActivityViewController on top of whatever is currently
/// presented (the dictate sheet included).
enum SharePresenter {
    @MainActor
    static func present(items: [Any]) async {
        for _ in 0..<50 {
            if let scene = UIApplication.shared.connectedScenes
                .compactMap({ $0 as? UIWindowScene }).first,
               let window = scene.windows.first(where: { $0.isKeyWindow }) ?? scene.windows.first,
               var top = window.rootViewController {
                while let presented = top.presentedViewController { top = presented }
                let vc = UIActivityViewController(activityItems: items,
                                                applicationActivities: nil)
                top.present(vc, animated: true)
                return
            }
            try? await Task.sleep(nanoseconds: 200_000_000)
        }
    }
}
