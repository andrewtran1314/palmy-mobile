import SwiftUI
import PalmyCore

/// Parses "remind me to…" via parseReminder; offline → manual date picker.
@Observable
final class ReminderComposerViewModel {
    private(set) var draft: ReminderDraft?
    private(set) var offline = false
    /// Always-visible date row value — the parse pre-fills it, the user edits it.
    var editableDate: Date
    private let provider: any ExtractionProvider
    private let now: () -> Date
    private let timeZone: TimeZone

    init(provider: any ExtractionProvider, now: @escaping () -> Date = Date.init,
         timeZone: TimeZone = .current) {
        self.provider = provider
        self.now = now
        self.timeZone = timeZone
        self.editableDate = now().addingTimeInterval(3600)
    }

    /// Online parse; any error flips to manual mode (offline = true).
    func parse(_ text: String) async {
        offline = false
        do {
            draft = try await provider.parseReminder(text, now: now(), timeZone: timeZone)
            if let fire = draft?.fireAt { editableDate = fire }
        } catch {
            draft = nil
            offline = true
        }
    }
}

struct ReminderComposerView: View {
    @Environment(AppEnvironment.self) private var env
    let onSave: (String, Date) -> Void
    let onCancel: () -> Void

    @State private var viewModel: ReminderComposerViewModel?
    @State private var text = ""
    @State private var parsing = false

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 10) {
                    TextField("Remind me to…", text: $text)
                        .font(PalmyFont.body)
                        .foregroundStyle(PalmyTheme.fg)
                        .submitLabel(.done)
                        .onSubmit { parse() }
                    Button { parse() } label: {
                        PalmyIcon(.mic, size: 18).foregroundStyle(PalmyTheme.fgMuted)
                            .frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("Dictate reminder")
                }
                .padding(.leading, 16).padding(.trailing, 4)
                .background(PalmyTheme.surface, in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(PalmyTheme.border, lineWidth: 0.5))

                if parsing {
                    ProgressView().tint(PalmyTheme.accent).padding(.top, 16)
                } else {
                    if let draft = viewModel?.draft {
                        previewSlip(draft)
                    }
                    if let vm = viewModel {
                        if vm.offline {
                            Text("Couldn't reach Palmy — pick a time.")
                                .font(PalmyFont.caption)
                                .foregroundStyle(PalmyTheme.fgMuted)
                                .padding(.top, 16)
                        }
                        EditableDateRow(date: Binding(
                            get: { vm.editableDate },
                            set: { vm.editableDate = $0 }),
                                        label: "When")
                            .padding(12)
                            .palmyCard()
                            .padding(.top, 16)
                    }
                }

                Spacer()

                Button { save() } label: {
                    Text("Save")
                        .font(PalmyFont.bvp(PalmyFont.BVP.bold, size: 17))
                        .foregroundStyle(PalmyTheme.onAccent)
                        .frame(maxWidth: .infinity, minHeight: 52)
                        .background(canSave ? PalmyTheme.accent : PalmyTheme.fgMuted.opacity(0.3),
                                    in: RoundedRectangle(cornerRadius: PalmyTheme.Radius.card))
                }
                .disabled(!canSave)
                .padding(.bottom, 8)
            }
            .padding(.horizontal, PalmyTheme.Spacing.lg)
            .padding(.top, PalmyTheme.Spacing.md)
            .background(PalmyTheme.bg)
            .dismissKeyboardOnTap()
            .navigationTitle("New reminder")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Cancel", action: onCancel).foregroundStyle(PalmyTheme.fg)
                }
            }
        }
        .onAppear {
            if viewModel == nil {
                viewModel = ReminderComposerViewModel(provider: env.extraction, now: env.now)
            }
        }
    }

    private var resolvedFire: Date? { viewModel?.editableDate }

    private var canSave: Bool { resolvedFire != nil }

    private func previewSlip(_ draft: ReminderDraft) -> some View {
        HStack(spacing: 10) {
            PalmyIcon(.reminders, size: 18).foregroundStyle(PalmyTheme.accent)
            Text(draft.fireAt != nil || draft.anchorFieldKey != nil
                 ? String(localized: "Reminder · \(draft.title.isEmpty ? text : draft.title)")
                 : String(localized: "Note · \(draft.title.isEmpty ? String(text.prefix(40)) : draft.title)"))
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(PalmyTheme.fg)
            Spacer()
        }
        .padding(12)
        .palmyCard()
        .padding(.top, 16)
    }

    private func parse() {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        parsing = true
        Task {
            await viewModel?.parse(t)
            parsing = false
        }
    }

    private func save() {
        guard let fire = resolvedFire else { return }
        let title = viewModel?.draft?.title.isEmpty == false
            ? viewModel!.draft!.title
            : text.trimmingCharacters(in: .whitespacesAndNewlines)
        onSave(title.isEmpty ? "Reminder" : title, fire)
    }
}
