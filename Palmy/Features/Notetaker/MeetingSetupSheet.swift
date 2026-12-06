import SwiftUI

/// Pre-record sheet: editable title, audio source, dictation language, the
/// consent line, Start.
struct MeetingSetupSheet: View {
    let defaultTitle: String
    let onStart: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""

    var body: some View {
        VStack(alignment: .leading, spacing: PalmyTheme.Spacing.md) {
            Text("New meeting")
                .font(PalmyFont.title)
                .foregroundStyle(PalmyTheme.fg)

            TextField("Meeting title", text: $title)
                .font(PalmyFont.body)
                .padding(.horizontal, 12)
                .frame(height: 44)
                .background(PalmyTheme.surface, in: RoundedRectangle(cornerRadius: 10))
                .accessibilityIdentifier("meetingTitleField")

            VStack(spacing: 0) {
                row(PalmyIcon(.mic, size: 20), title: String(localized: "Microphone"))
                Divider().padding(.leading, 44)
                row(PalmyIcon(.soundwave, size: 20),
                    title: String(localized: "This iPhone's audio"),
                    trailing: String(localized: "coming soon"))
                .foregroundStyle(PalmyTheme.fgMuted)
            }
            .background(PalmyTheme.surface, in: RoundedRectangle(cornerRadius: 10))

            row(PalmyIcon(.globe, size: 20),
                title: String(localized: "Dictation language"),
                trailing: dictationLabel)

            Text("Ask everyone before you record.")
                .font(PalmyFont.caption)
                .foregroundStyle(PalmyTheme.fgMuted)

            Button {
                onStart(title.trimmingCharacters(in: .whitespaces).isEmpty
                        ? defaultTitle : title.trimmingCharacters(in: .whitespaces))
                dismiss()
            } label: {
                Text("Start")
                    .font(PalmyFont.body.weight(.semibold))
                    .foregroundStyle(PalmyTheme.onAccent)
                    .frame(maxWidth: .infinity)
                    .frame(height: 48)
                    .background(PalmyTheme.accent, in: RoundedRectangle(cornerRadius: 12))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("startRecording")
        }
        .padding(PalmyTheme.Spacing.lg)
        .background(PalmyTheme.bg)
        .dismissKeyboardOnTap()
        .onAppear { title = defaultTitle }
    }

    private var dictationLabel: String {
        let id = AppPrefs.dictationLocale
        if id.isEmpty {
            return Locale.current.localizedString(forLanguageCode:
                Locale.current.language.languageCode?.identifier ?? "") ?? "Auto"
        }
        return Locale.current.localizedString(forIdentifier: id) ?? id
    }

    private func row(_ icon: PalmyIcon, title: String,
                     trailing: String? = nil) -> some View {
        HStack(spacing: 12) {
            icon
            Text(title).font(PalmyFont.body)
            Spacer()
            if let trailing {
                Text(trailing).font(PalmyFont.footnote).foregroundStyle(PalmyTheme.fgMuted)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 44)
    }
}
