import PalmyCore
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct MeetingSetupSheet: View {
    let defaultTitle: String
    let onStart: (String, MeetingSpeechLanguage) -> Void
    let onImport: (URL, MeetingSpeechLanguage) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var language = AppPrefs.meetingSpeechLanguage
    @State private var importing = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: PalmyTheme.Spacing.lg) {
                Text("New meeting")
                    .font(PalmyFont.title)
                    .foregroundStyle(PalmyTheme.fg)
                    .accessibilityAddTraits(.isHeader)

                TextField("Meeting title", text: $title)
                    .font(PalmyFont.body)
                    .foregroundStyle(PalmyTheme.fg)
                    .padding(.horizontal, PalmyTheme.Spacing.md)
                    .padding(.vertical, PalmyTheme.Spacing.sm)
                    .frame(minHeight: 48)
                    .background(PalmyTheme.surface, in: RoundedRectangle(cornerRadius: PalmyTheme.Radius.control))
                    .overlay(RoundedRectangle(cornerRadius: PalmyTheme.Radius.control)
                        .strokeBorder(PalmyTheme.border, lineWidth: 0.5))
                    .accessibilityIdentifier("meetingTitleField")

                Menu {
                    Picker("Spoken language", selection: $language) {
                        ForEach(MeetingSpeechLanguage.allCases, id: \.self) {
                            Text($0.label).tag($0)
                        }
                    }
                } label: {
                    HStack(spacing: PalmyTheme.Spacing.sm) {
                        Text("Spoken language")
                        Spacer(minLength: PalmyTheme.Spacing.xs)
                        Text(language.label)
                            .foregroundStyle(PalmyTheme.fgMuted)
                        Image(systemName: "chevron.down")
                            .font(.footnote.weight(.semibold))
                            .accessibilityHidden(true)
                    }
                    .font(PalmyFont.body)
                    .foregroundStyle(PalmyTheme.fg)
                    .padding(.horizontal, PalmyTheme.Spacing.md)
                    .padding(.vertical, PalmyTheme.Spacing.sm)
                    .frame(minHeight: 48)
                    .background(PalmyTheme.surface, in: RoundedRectangle(cornerRadius: PalmyTheme.Radius.control))
                }
                .accessibilityIdentifier("meetingSpeechLanguage")

                HStack(spacing: PalmyTheme.Spacing.md) {
                    PalmyIcon(.mic, size: 20).accessibilityHidden(true)
                    Text("Microphone").font(PalmyFont.body)
                }
                .foregroundStyle(PalmyTheme.fg)
                .padding(.horizontal, PalmyTheme.Spacing.md)
                .padding(.vertical, PalmyTheme.Spacing.sm)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .background(PalmyTheme.surface, in: RoundedRectangle(cornerRadius: PalmyTheme.Radius.card))

                Button {
                    importing = true
                } label: {
                    HStack(spacing: PalmyTheme.Spacing.md) {
                        PalmyIcon(.import, size: 20).accessibilityHidden(true)
                        Text("Import audio file").font(PalmyFont.body)
                        Spacer(minLength: PalmyTheme.Spacing.xs)
                        Image(systemName: "chevron.right")
                            .font(.footnote.weight(.semibold))
                            .accessibilityHidden(true)
                    }
                    .foregroundStyle(PalmyTheme.fg)
                    .padding(.horizontal, PalmyTheme.Spacing.md)
                    .padding(.vertical, PalmyTheme.Spacing.sm)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .background(PalmyTheme.surface, in: RoundedRectangle(cornerRadius: PalmyTheme.Radius.card))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("importAudio")

                Text("Ask everyone before you record.")
                    .font(PalmyFont.footnote)
                    .foregroundStyle(PalmyTheme.fgMuted)
            }
            .padding(PalmyTheme.Spacing.lg)
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            Button("Start") {
                let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                AppPrefs.meetingSpeechLanguage = language
                onStart(name.isEmpty ? defaultTitle : name, language)
                dismiss()
            }
            .buttonStyle(MeetingPrimaryButtonStyle())
            .padding(.horizontal, PalmyTheme.Spacing.lg)
            .padding(.vertical, PalmyTheme.Spacing.sm)
            .background(PalmyTheme.bg)
            .accessibilityIdentifier("startRecording")
        }
        .background(PalmyTheme.bg)
        .dismissKeyboardOnTap()
        .fileImporter(isPresented: $importing,
                      allowedContentTypes: [.audio]) { result in
            guard case .success(let url) = result else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            let staging = FileManager.default.temporaryDirectory
                .appendingPathComponent("\(UUID().uuidString)-\(url.lastPathComponent)")
            do {
                try FileManager.default.copyItem(at: url, to: staging)
            } catch {
                if scoped { url.stopAccessingSecurityScopedResource() }
                return
            }
            if scoped { url.stopAccessingSecurityScopedResource() }
            AppPrefs.meetingSpeechLanguage = language
            onImport(staging, language)
            dismiss()
        }
        .onAppear { title = defaultTitle }
    }
}

private extension MeetingSpeechLanguage {
    var label: LocalizedStringKey {
        switch self {
        case .automatic: "Automatic"
        case .vietnamese: "Vietnamese"
        case .english: "English"
        }
    }
}

struct MeetingPrimaryButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(PalmyFont.body.weight(.semibold))
            .foregroundStyle(PalmyTheme.onAccent)
            .multilineTextAlignment(.center)
            .padding(.horizontal, PalmyTheme.Spacing.lg)
            .padding(.vertical, PalmyTheme.Spacing.md)
            .frame(maxWidth: .infinity, minHeight: 52)
            .background(configuration.isPressed ? PalmyTheme.accentFoot : PalmyTheme.accent,
                        in: RoundedRectangle(cornerRadius: PalmyTheme.Radius.card))
            .contentShape(.interaction, RoundedRectangle(cornerRadius: PalmyTheme.Radius.card))
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.98 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: configuration.isPressed)
    }
}
