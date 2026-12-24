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
    var tone = EmailTone(rawValue: AppPrefs.dictationTone) ?? .neutral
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
    private var formatTask: Task<Void, Never>?

    init(env: AppEnvironment, coordinator: CaptureCoordinator) {
        self.env = env
        self.coordinator = coordinator
        self.style = DictateStyle(rawValue: AppPrefs.dictationStyle) ?? .asSpoken

        transcriber.locale = .current
        transcriber.canStream = { env.isOnline && !env.meetingConnectionConstrained }
        transcriber.tokenFetcher = { p in try? await env.extraction.sttCredential(providers: p) }
        transcriber.onCloudUsage = { words, seconds in coordinator.reportVoice(words, seconds) }
        transcriber.polishOperation = { text in try await env.polishSpeech(text) }
    }

    func startListening() {
        phase = .listening
        resultText = ""
        resultSubject = nil
        copied = false
        quotaPaused = false
        formatFailed = false
        Task { @MainActor in
            let ok = env.speechPermissionsGranted || transcriber.isFake
                ? true : await SpeechTranscriber.requestPermissions()
            guard ok else { micDenied = true; return }
            if !transcriber.isRunning { transcriber.start() }
        }
    }

    /// Done: stop, format in the selected style, copy to the clipboard.
    func done() {
        guard !formatting, phase == .listening, canFinish else { return }
        transcriber.stop(allowPolishCompletion: true)
        formatting = true
        formatTask = Task { @MainActor in
            await transcriber.finishRecognition()
            guard !Task.isCancelled else { return }
            let raw = transcriber.rawTranscript
            var formatted: String?
            if style == .asSpoken, !transcriber.isFake {
                formatted = await LiveSpeechPolisher.formatCapture(raw, timeout: .milliseconds(1600)) {
                    try await self.env.polishSpeech($0, forCapture: true)
                }
            }
            await transcriber.finishPolishing(grace: style == .asSpoken ? .zero : .milliseconds(650))
            guard !Task.isCancelled else { return }
            let text = formatted ?? SpeechPresentation.clean(transcriber.transcript)
            guard !text.isEmpty else {
                formatting = false
                transcriber.start()
                return
            }
            await applyStyle(raw: text, copy: true)
        }
    }

    var canFinish: Bool { transcriber.hasCapturedSpeech || !transcriber.transcript.isEmpty }

    /// Re-format into another style after Done (each cloud style = 1 AI use).
    func selectStyle(_ new: DictateStyle, raw: String) {
        style = new
        AppPrefs.dictationStyle = new.rawValue
        formatTask?.cancel()
        formatTask = Task { await applyStyle(raw: raw, copy: phase == .done) }
    }

    var emailDraft: EmailDraft? {
        guard style == .email, let resultSubject else { return nil }
        return EmailDraft(subject: resultSubject, body: resultText)
    }

    func updateEmail(_ draft: EmailDraft, tone: EmailTone) {
        resultText = draft.body
        resultSubject = draft.subject
        self.tone = tone
        AppPrefs.dictationTone = tone.rawValue
        copied = false
    }

    func selectTone(_ new: EmailTone) {
        guard new != tone else { return }
        tone = new
        AppPrefs.dictationTone = new.rawValue
        guard phase == .done && style != .asSpoken else { return }
        guard let draft = emailDraft else { selectStyle(style, raw: lastRaw); return }
        formatTask?.cancel()
        formatting = true
        formatFailed = false
        quotaPaused = false
        formatTask = Task { @MainActor in
            defer { if !Task.isCancelled { formatting = false } }
            do {
                let updated = try await env.reviseEmail(draft, instruction: "Change the tone only.", tone: new)
                if !Task.isCancelled { updateEmail(updated, tone: new) }
            } catch {
                if !Task.isCancelled { formatFailed = true }
            }
        }
    }

    func close() {
        formatTask?.cancel()
        formatTask = nil
        transcriber.stop()
    }

    /// The take the last Done produced — basis for re-formatting.
    private(set) var lastRaw = ""

    @MainActor
    private func applyStyle(raw: String, copy: Bool) async {
        if phase == .listening { lastRaw = raw }
        formatting = true
        formatFailed = false
        defer { formatting = false }
        var text: String
        var subject: String? = nil
        if style == .asSpoken || raw.isEmpty {
            text = raw
        } else {
            do {
                if let fixture = env.sampleEmailDraft, style == .email {
                    text = fixture.body
                    subject = fixture.subject
                } else {
                    let out = try await env.extraction.formatDictation(
                        text: String(raw.prefix(4000)),
                        style: style.apiValue, tone: tone.rawValue,
                        uiLocale: .current)
                    let draft = style == .email ? EmailDraft(subject: out.subject, body: out.text) : nil
                    text = draft?.body ?? out.text
                    subject = draft?.subject ?? out.subject
                }
            } catch let e as ProviderError {
                if case .quotaExceeded = e {
                    quotaPaused = true
                    text = raw
                } else {
                    formatFailed = true
                    text = raw
                }
            } catch {
                formatFailed = true
                text = raw
            }
        }
        guard !Task.isCancelled else { return }
        resultText = text
        resultSubject = subject
        phase = .done
        if copy { copyToClipboard() }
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

}

struct DictateView: View {
    @State var vm: DictateViewModel
    let onClose: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var editingEmail = false
    @State private var openingEmail = false

    var body: some View {
        VStack(spacing: PalmyTheme.Spacing.md) {
            header
            if vm.phase == .listening { waveform.frame(height: 28) }
            transcriptArea
            chips
            if vm.phase == .done {
                if let draft = vm.emailDraft { emailActions(draft) }
                resultActions
            }
            Spacer(minLength: 0)
            bottomBar
        }
        .padding(.horizontal, PalmyTheme.Spacing.lg)
        .padding(.bottom, PalmyTheme.Spacing.md)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            ZStack {
                PalmyTheme.bg
                if vm.phase == .listening {
                    ListeningGlow(level: vm.transcriber.level, flat: reduceMotion)
                }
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
        .onDisappear { vm.close() }
        .sheet(isPresented: $editingEmail) {
            if let draft = vm.emailDraft {
                EmailDraftSheet(draft: draft, tone: vm.tone, onChange: vm.updateEmail)
            }
        }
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
        .animation(reduceMotion ? nil : .easeOut(duration: 0.1), value: vm.transcriber.levels)
    }

    @ViewBuilder private var transcriptArea: some View {
        if vm.phase == .done {
            ScrollView {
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
            }
            .frame(minHeight: 90, maxHeight: 180)
        } else {
            LiveTranscriptView(final: vm.transcriber.finalText,
                               partial: vm.transcriber.previewText,
                               minHeight: 90, maxHeight: 180)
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
                .foregroundStyle(PalmyTheme.fg)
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
                ForEach(EmailTone.allCases) { t in
                    Button {
                        vm.selectTone(t)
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
                    .frame(minHeight: 44)
            }
        }
        .disabled(vm.formatting)
    }

    private func chip(_ label: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(PalmyFont.footnote.weight(.semibold))
                .foregroundStyle(selected ? PalmyTheme.onAccent : PalmyTheme.fg)
                .padding(.horizontal, 12)
                .frame(minHeight: 44)
                .background(selected ? PalmyTheme.accent : PalmyTheme.surface,
                            in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var resultActions: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: PalmyTheme.Spacing.md) { resultButtons }
                .fixedSize(horizontal: true, vertical: false)
            VStack(alignment: .leading, spacing: 0) { resultButtons }
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(PalmyFont.footnote.weight(.semibold))
        .foregroundStyle(PalmyTheme.fg)
    }

    private func emailActions(_ draft: EmailDraft) -> some View {
        HStack(spacing: PalmyTheme.Spacing.lg) {
            Button("Edit email") { editingEmail = true }
                .accessibilityIdentifier("dictateEditEmail")
            Button("Send via email…") {
                openingEmail = true
                Task {
                    await EmailLauncher.open(draft)
                    openingEmail = false
                }
            }
                .disabled(draft.body.isEmpty || openingEmail)
                .accessibilityIdentifier("dictateOpenMail")
        }
        .font(PalmyFont.body.weight(.semibold))
        .frame(minHeight: 44)
        .foregroundStyle(PalmyTheme.fg)
        .disabled(vm.formatting)
    }

    private var resultButtons: some View {
        Group {
            Button { vm.share() } label: {
                Label("Share…", systemImage: "square.and.arrow.up").frame(minHeight: 44)
            }
            Button { vm.saveToPalmy() } label: {
                Label("Save to Palmy", systemImage: "tray.and.arrow.down").frame(minHeight: 44)
            }
            Button { vm.startListening() } label: {
                Label("Dictate again", systemImage: "mic").frame(minHeight: 44)
            }
            .accessibilityIdentifier("dictateAgain")
        }
    }

    private var bottomBar: some View {
        VStack(spacing: PalmyTheme.Spacing.sm) {
            if vm.copied {
                Text("Copied — paste it anywhere")
                    .font(PalmyFont.footnote.weight(.semibold))
                    .foregroundStyle(PalmyTheme.fg)
                    .transition(.opacity)
            }
            if vm.phase == .listening {
                Button { vm.done() } label: {
                    ZStack {
                        Circle().fill(PalmyTheme.accent)
                        if vm.formatting {
                            ProgressView().tint(PalmyTheme.onAccent)
                        } else {
                            Image(systemName: "checkmark")
                                .font(.system(size: 24, weight: .bold))
                                .foregroundStyle(PalmyTheme.onAccent)
                        }
                    }
                    .frame(width: 64, height: 64)
                }
                .buttonStyle(.plain)
                .disabled(!vm.canFinish || vm.formatting)
                .opacity(vm.canFinish ? 1 : 0.4)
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
    static var activeViewController: UIViewController? {
        guard let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene }).first(where: { $0.activationState == .foregroundActive }),
              var top = scene.windows.first(where: { $0.isKeyWindow })?.rootViewController else { return nil }
        while let presented = top.presentedViewController, !presented.isBeingDismissed { top = presented }
        return top
    }

    @MainActor
    static func present(items: [Any]) async {
        for _ in 0..<50 {
            if let top = activeViewController {
                let vc = UIActivityViewController(activityItems: items,
                                                applicationActivities: nil)
                vc.popoverPresentationController?.sourceView = top.view
                vc.popoverPresentationController?.sourceRect = CGRect(
                    x: top.view.bounds.midX, y: top.view.bounds.midY, width: 1, height: 1)
                top.present(vc, animated: true)
                return
            }
            try? await Task.sleep(nanoseconds: 200_000_000)
        }
    }
}
