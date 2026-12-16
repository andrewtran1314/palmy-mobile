import PalmyCore
import SwiftUI

struct MeetingNotesRefinementRequest: Identifiable {
    let id = UUID()
    let mode: MeetingNotesRefinement
    let text: String
}

extension MeetingNotesRefinement {
    var label: LocalizedStringKey {
        switch self {
        case .grammar: "Fix grammar"
        case .bullets: "Bullet points"
        case .todos: "Make a to-do list"
        case .reminders: "Suggest reminders"
        case .translate: "Translate to app language"
        }
    }
}

struct MeetingNotesRefinementSheet: View {
    let request: MeetingNotesRefinementRequest
    let onApply: (String) -> Void
    let onReminder: (MeetingActionItem) throws -> Void
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    @State private var result: MeetingNotesRefinement.Result?
    @State private var error: LocalizedStringKey?
    @State private var reminderFailed = false
    @State private var added: Set<Int> = []
    @State private var attempt = 0

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: PalmyTheme.Spacing.lg) {
                    if let result {
                        if request.mode == .reminders {
                            if result.reminders.isEmpty { message("No reminders found in your notes.") }
                            ForEach(Array(result.reminders.enumerated()), id: \.offset) { index, action in
                                VStack(alignment: .leading, spacing: PalmyTheme.Spacing.sm) {
                                    Text(action.title).font(PalmyFont.body.weight(.semibold))
                                    if let date = action.dueDate {
                                        Text(date).font(PalmyFont.footnote).foregroundStyle(PalmyTheme.fgMuted)
                                    }
                                    Button(added.contains(index) ? "Added" : "Add reminder") {
                                        do {
                                            try onReminder(action)
                                            added.insert(index)
                                            reminderFailed = false
                                        } catch { reminderFailed = true }
                                    }
                                    .frame(minHeight: 44)
                                    .disabled(added.contains(index))
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(PalmyTheme.Spacing.lg)
                                .palmyCard()
                            }
                        } else if result.text.isEmpty {
                            message("No to-dos found in your notes.")
                        } else {
                            Text(result.text)
                                .font(PalmyFont.body)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(PalmyTheme.Spacing.lg)
                                .palmyCard()
                                .accessibilityIdentifier("meetingRefinePreview")
                        }
                    } else if let error {
                        message(error)
                        Button("Retry") { attempt += 1 }
                            .frame(minHeight: 44)
                    } else {
                        ProgressView("Refining your notes…")
                            .font(PalmyFont.body)
                    }
                }
                .padding(PalmyTheme.Spacing.lg)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .foregroundStyle(PalmyTheme.fg)
            .background(PalmyTheme.bg)
            .navigationTitle(request.mode.label)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
            }
            .safeAreaInset(edge: .bottom) {
                if let result, request.mode != .reminders, !result.text.isEmpty {
                    Button("Replace notes") {
                        onApply(result.text)
                        dismiss()
                    }
                    .buttonStyle(MeetingPrimaryButtonStyle())
                    .padding(PalmyTheme.Spacing.lg)
                    .background(PalmyTheme.bg)
                    .accessibilityIdentifier("meetingRefineApply")
                }
            }
            .alert("Couldn't add the reminder", isPresented: $reminderFailed) {
                Button("OK", role: .cancel) {}
            }
        }
        .tint(PalmyTheme.fg)
        .task(id: attempt) { await refine() }
    }

    private func message(_ label: LocalizedStringKey) -> some View {
        Text(label).font(PalmyFont.body).foregroundStyle(PalmyTheme.fgMuted)
    }

    private func refine() async {
        error = nil
        do {
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-PalmyFakeMeetingRefine") {
                result = .init(text: "Bring the pricing sheet next time.", reminders: [])
                return
            }
            #endif
            result = try await env.extraction.refineMeetingNotes(
                request.text, mode: request.mode, interfaceLanguage: AppPrefs.interfaceLanguage,
                now: env.now(), timeZone: .current)
        } catch {
            guard !Task.isCancelled else { return }
            if case ProviderError.quotaExceeded = error {
                self.error = "Weekly AI limit reached"
            } else if !env.isOnline {
                self.error = "Connect to refine notes with AI."
            } else {
                self.error = "Couldn't refine your notes. Your original is unchanged."
            }
        }
    }
}
