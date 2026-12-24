import PalmyCore
import SwiftUI

struct EmailDraftSheet: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focus: Field?
    @State private var draft: EmailDraft
    @State private var tone: EmailTone
    @State private var appliedTone: EmailTone
    @State private var instruction = ""
    @State private var revision: Task<Void, Never>?
    @State private var error: String?
    @State private var opening = false

    private let asHTML: Bool
    private let onChange: (EmailDraft, EmailTone) -> Void
    private enum Field { case subject, body, instruction }

    init(draft: EmailDraft, tone: EmailTone = .neutral, selectedTone: EmailTone? = nil, asHTML: Bool = false,
         onChange: @escaping (EmailDraft, EmailTone) -> Void = { _, _ in }) {
        _draft = State(initialValue: draft)
        _tone = State(initialValue: selectedTone ?? tone)
        _appliedTone = State(initialValue: tone)
        self.asHTML = asHTML
        self.onChange = onChange
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: PalmyTheme.Spacing.lg) {
                    VStack(alignment: .leading, spacing: PalmyTheme.Spacing.sm) {
                        fieldLabel("Subject")
                        TextField("Subject", text: $draft.subject)
                            .focused($focus, equals: .subject)
                            .accessibilityIdentifier("emailDraftSubject")
                        Divider()
                        fieldLabel("Message")
                        TextField("Message", text: $draft.body, axis: .vertical)
                            .lineLimit(4...20)
                            .focused($focus, equals: .body)
                            .accessibilityIdentifier("emailDraftBody")
                    }
                    .font(PalmyFont.body)
                    .padding(PalmyTheme.Spacing.md)
                    .background(PalmyTheme.surface, in: RoundedRectangle(cornerRadius: 12))
                    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(PalmyTheme.border, lineWidth: 1))

                    VStack(alignment: .leading, spacing: PalmyTheme.Spacing.sm) {
                        HStack {
                            fieldLabel("Revise with AI")
                            Spacer()
                            Picker("Tone", selection: $tone) {
                                ForEach(EmailTone.allCases) { Text($0.label).tag($0) }
                            }
                            .tint(PalmyTheme.fg)
                            .frame(minHeight: 44)
                            .accessibilityIdentifier("emailDraftTone")
                        }
                        HStack(alignment: .bottom, spacing: PalmyTheme.Spacing.sm) {
                            TextField("What should change?", text: $instruction,
                                      prompt: Text("What should change?").foregroundStyle(PalmyTheme.fgMuted),
                                      axis: .vertical)
                                .font(PalmyFont.body)
                                .lineLimit(2...5)
                                .focused($focus, equals: .instruction)
                                .accessibilityIdentifier("emailDraftInstruction")
                            Button(action: revise) {
                                ZStack {
                                    Circle()
                                        .fill(canRevise || revision != nil
                                              ? PalmyTheme.accent : PalmyTheme.surface)
                                    if revision != nil {
                                        ProgressView().controlSize(.small).tint(PalmyTheme.onAccent)
                                    } else {
                                        PalmyIcon(.send, size: 18, tint: canRevise
                                                  ? PalmyTheme.onAccent : PalmyTheme.fgMuted)
                                    }
                                }
                                .frame(width: 36, height: 36)
                                .overlay(Circle().strokeBorder(PalmyTheme.border,
                                                               lineWidth: canRevise || revision != nil ? 0 : 1))
                                .contentShape(Circle())
                            }
                            .buttonStyle(.plain)
                            .frame(width: 44, height: 44)
                            .disabled(!canRevise)
                            .accessibilityLabel("Revise draft")
                            .accessibilityIdentifier("emailDraftRevise")
                        }
                        .padding(PalmyTheme.Spacing.md)
                        .background(PalmyTheme.surface, in: RoundedRectangle(cornerRadius: 12))
                        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(PalmyTheme.border, lineWidth: 1))
                        if let error {
                            Text(error).font(PalmyFont.footnote).foregroundStyle(PalmyTheme.fgMuted)
                                .accessibilityIdentifier("emailDraftError")
                        } else if !canConnect {
                            Text("Connect to the internet to revise with AI.")
                                .font(PalmyFont.footnote).foregroundStyle(PalmyTheme.fgMuted)
                        }
                    }
                }
                .padding(PalmyTheme.Spacing.lg)
            }
            .scrollDismissesKeyboard(.interactively)
            .safeAreaInset(edge: .bottom) {
                Button {
                    let current = normalizedDraft
                    focus = nil
                    opening = true
                    Task {
                        await EmailLauncher.open(current, asHTML: asHTML)
                        opening = false
                    }
                } label: {
                    Text("Send via email…")
                }
                .buttonStyle(MeetingPrimaryButtonStyle())
                .disabled(normalizedDraft.body.isEmpty || revision != nil || opening)
                .opacity(normalizedDraft.body.isEmpty || revision != nil ? 0.55 : 1)
                .accessibilityIdentifier("emailDraftOpenMail")
                .padding(.horizontal, PalmyTheme.Spacing.lg)
                .padding(.vertical, PalmyTheme.Spacing.sm)
                .background(PalmyTheme.bg)
            }
            .foregroundStyle(PalmyTheme.fg)
            .background(PalmyTheme.bg)
            .navigationTitle("Email draft")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() } } }
        }
        .presentationDetents([.large])
        .onChange(of: draft) { _, draft in onChange(draft, appliedTone) }
        .onDisappear { revision?.cancel() }
    }

    private var normalizedDraft: EmailDraft { .init(subject: draft.subject, body: draft.body) }
    private var request: String { instruction.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var canConnect: Bool { env.isOnline || env.sampleEmailDraft != nil }
    private var canRevise: Bool {
        revision == nil && canConnect && !normalizedDraft.body.isEmpty &&
            (!request.isEmpty || tone != appliedTone)
    }

    private func fieldLabel(_ text: LocalizedStringKey) -> some View {
        Text(text).font(PalmyFont.footnote.weight(.semibold)).foregroundStyle(PalmyTheme.fgMuted)
    }

    private func revise() {
        guard canRevise else { return }
        let original = draft
        let current = normalizedDraft
        let selectedTone = tone
        let originalInstruction = instruction
        let change = request.isEmpty ? "Change the tone only." : request
        guard current.subject.utf16.count <= 160, current.body.utf16.count <= 20_000,
              change.utf16.count <= 1_000 else {
            error = String(localized: "Shorten the draft or your instructions and try again.")
            return
        }
        error = nil
        focus = nil
        revision = Task { @MainActor in
            defer { revision = nil }
            do {
                let updated = try await env.reviseEmail(current, instruction: change, tone: selectedTone)
                guard !Task.isCancelled, draft == original, tone == selectedTone else { return }
                appliedTone = selectedTone
                if draft == updated { onChange(updated, selectedTone) }
                draft = updated
                if instruction == originalInstruction { instruction = "" }
            } catch {
                guard !Task.isCancelled else { return }
                self.error = String(localized: "Couldn’t revise the draft. Your email is unchanged.")
            }
        }
    }
}
