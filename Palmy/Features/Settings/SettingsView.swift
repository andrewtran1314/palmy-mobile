import SwiftUI
import UIKit
import UserNotifications
import PalmyCore

/// Settings — grouped rows (title, subtitle, trailing value/chevron),
/// Flow-style sections: General, Notifications, Notetaker, Privacy &
/// data, About. Only rows that actually do something are listed.
struct SettingsView: View {
    @State var viewModel: SettingsViewModel
    let onBack: () -> Void
    @Environment(AppEnvironment.self) private var env
    /// `_unclaimed` still holds pre-sign-in items — offer the one-tap merge.
    @State private var unclaimedImportable = false
    @State private var importingUnclaimed = false
    @State private var confirmDelete = false
    @State private var deleting = false
    @State private var showAbout = false
    @State private var showLeaves = false
    @State private var showActionButton = false
    @State private var showDictationStyle = false
    @AppStorage(AppPrefs.dictationStyleKey) private var dictationStyle = "asSpoken"
    @State private var showRecordingLength = false

    @AppStorage(AppPrefs.notetakerMaxMinutesKey) private var notetakerMax = 120
    @AppStorage(AppPrefs.summaryStyleKey) private var summaryStyle = "default"
    @AppStorage(AppPrefs.summaryToneKey) private var summaryTone = "neutral"
    @AppStorage(AppPrefs.summaryLengthKey) private var summaryLength = "short"
    @State private var showSummaryStyle = false
    @State private var showSummaryTone = false
    @State private var showSummaryLength = false
    @AppStorage(AppPrefs.openCaptureKey) private var openCapture = false
    @AppStorage(AppPrefs.displayCurrencyKey)
    private var displayCurrency = Locale.current.currency?.identifier ?? "USD"
    @State private var showCurrency = false
    /// Codes offered in the picker — major currencies; the current value is
    /// appended when it isn't listed.
    private static let currencyChoices =
        ["USD", "VND", "EUR", "GBP", "JPY", "SGD", "AUD", "KRW", "BRL", "CAD", "CHF", "CNY"]
    @AppStorage(AppPrefs.renewalRemindDaysKey) private var renewalDays = 3
    @AppStorage(AppPrefs.reminderMinutesKey) private var reminderMinutes = 9 * 60
    @State private var reminderTime = Calendar.current.date(
        bySettingHour: 9, minute: 0, second: 0, of: Date()) ?? Date()
    @State private var notifDenied = false
    @State private var showLanguage = false
    @State private var languageRestartHint = false

    private func pickLanguage(_ code: String) {
        guard code != AppPrefs.appLanguage else { return }
        AppPrefs.appLanguage = code
        languageRestartHint = true
    }

    /// Trailing label for the Language row: override if set, else device.
    private var languageLabel: String {
        let override = AppPrefs.appLanguage
        let code = override == "system"
            ? (Bundle.main.preferredLocalizations.first ?? "en")
            : override
        return Locale.current.localizedString(forLanguageCode: code) ?? code
    }

    var body: some View {
        VStack(spacing: 0) {
            PushedHeader(title: "Settings", onBack: onBack) {
                Button { showAbout = true } label: {
                    PalmyIcon(.info, size: 20)
                        .foregroundStyle(PalmyTheme.fgMuted)
                        .frame(width: 32, height: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("About Palmy")
                .accessibilityIdentifier("settingsAbout")
            }
            List {
                generalSection
                notificationsSection
                notetakerSection
                privacySection
            }
            .scrollContentBackground(.hidden)
        }
        .background(PalmyTheme.bg)
        .sheet(isPresented: $showAbout) { aboutSheet }
        .sheet(isPresented: $showLeaves) { leavesSheet }
        .sheet(isPresented: $showActionButton) { actionButtonSheet }

        .confirmationDialog(
            String(localized: "Delete everything?"),
            isPresented: $confirmDelete,
            titleVisibility: .visible
        ) {
            Button(String(localized: "Delete everything"), role: .destructive) {
                deleting = true
                Task {
                    try? await viewModel.deleteAll()
                    deleting = false
                }
            }
            Button(String(localized: "Cancel"), role: .cancel) {}
        } message: {
            Text("Deletes everything on this phone. Your Palmy Cloud copy stays until you delete your account.")
        }
        .task {
            await viewModel.refresh()
            let s = await UNUserNotificationCenter.current().notificationSettings()
            notifDenied = s.authorizationStatus == .denied
            unclaimedImportable = env.cloudUser != nil
                && AccountStore.unclaimedHasData(base: env.base)
        }
        .onAppear {
            reminderTime = Calendar.current.date(
                bySettingHour: reminderMinutes / 60,
                minute: reminderMinutes % 60, second: 0, of: Date()) ?? reminderTime
        }
    }

    // MARK: rows

    /// Title + subtitle + trailing accessory, one consistent row shape.
    private func row(_ title: String, subtitle: String? = nil,
                     value: String? = nil, chevron: Bool = false,
                     action: (() -> Void)? = nil) -> some View {
        let inner = HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(PalmyFont.body)
                    .foregroundStyle(PalmyTheme.fg)
                if let subtitle {
                    Text(subtitle)
                        .font(PalmyFont.caption)
                        .foregroundStyle(PalmyTheme.fgMuted)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: 8)
            if let value {
                Text(value)
                    .font(PalmyFont.footnote)
                    .foregroundStyle(PalmyTheme.fgMuted)
            }
            if chevron {
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(PalmyTheme.fgMuted)
            }
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
        return Group {
            if let action {
                Button(action: action) { inner }.buttonStyle(.plain)
            } else {
                inner
            }
        }
    }

    // MARK: General

    private var generalSection: some View {
        Section {
            row(String(localized: "Language"),
                subtitle: String(localized: "Interface language — no system change needed"),
                value: languageLabel,
                chevron: true) {
                showLanguage = true
            }
            .accessibilityIdentifier("settingsLanguage")
            .confirmationDialog(String(localized: "Language"),
                                isPresented: $showLanguage,
                                titleVisibility: .visible) {
                Button("English") { pickLanguage("en") }
                Button("Tiếng Việt") { pickLanguage("vi") }
                Button(String(localized: "System")) { pickLanguage("system") }
                Button(String(localized: "Cancel"), role: .cancel) {}
            }
            if languageRestartHint {
                Text(String(localized: "Palmy switches to the new language the next time you open it."))
                    .font(PalmyFont.caption)
                    .foregroundStyle(PalmyTheme.accent)
                    .accessibilityIdentifier("settingsLanguageRestartHint")
            }

            row(String(localized: "Display currency"),
                subtitle: String(localized: "Renewals totals convert to this currency"),
                value: displayCurrency,
                chevron: true) {
                showCurrency = true
            }
            .accessibilityIdentifier("settingsDisplayCurrency")
            .confirmationDialog(String(localized: "Display currency"),
                                isPresented: $showCurrency,
                                titleVisibility: .visible) {
                ForEach(Self.currencyChoices
                            + (Self.currencyChoices.contains(displayCurrency) ? [] : [displayCurrency]),
                        id: \.self) { code in
                    Button(code) { displayCurrency = code }
                }
                Button(String(localized: "Cancel"), role: .cancel) {}
            }

            row(String(localized: "Dictation style"),
                subtitle: String(localized: "Default for Dictate with Palmy"),
                value: DictateStyle(rawValue: dictationStyle)?.label
                    ?? String(localized: "As spoken"),
                chevron: true) {
                showDictationStyle = true
            }
            .accessibilityIdentifier("settingsDictationStyle")
            .confirmationDialog("Dictation style",
                                isPresented: $showDictationStyle,
                                titleVisibility: .visible) {
                ForEach(DictateStyle.allCases) { s in
                    Button(s.label) { dictationStyle = s.rawValue }
                }
                Button(String(localized: "Cancel"), role: .cancel) {}
            }

            DatePicker(String(localized: "Default reminder time"),
                       selection: $reminderTime,
                       displayedComponents: .hourAndMinute)
                .font(PalmyFont.body)
                .foregroundStyle(PalmyTheme.fg)
                .tint(PalmyTheme.accent)
                .onChange(of: reminderTime) { _, t in
                    let c = Calendar.current.dateComponents([.hour, .minute], from: t)
                    reminderMinutes = (c.hour ?? 9) * 60 + (c.minute ?? 0)
                }
                .accessibilityIdentifier("settingsReminderTime")

            Toggle(String(localized: "Open Capture on launch"), isOn: $openCapture)
                .font(PalmyFont.body)
                .foregroundStyle(PalmyTheme.fg)
                .tint(PalmyTheme.accent)
                .accessibilityIdentifier("settingsOpenCapture")

            row(String(localized: "Action Button shortcut"),
                subtitle: String(localized: "Capture with Palmy from the Action Button"),
                chevron: true) {
                showActionButton = true
            }
            .accessibilityIdentifier("settingsActionButton")
        } header: {
            Text("General")
        }
    }

    // MARK: Notifications

    private var notificationsSection: some View {
        Section {
            row(String(localized: "Reminder notifications"),
                subtitle: notifDenied
                    ? String(localized: "Off — turn on in Settings")
                    : nil,
                value: "\(viewModel.pendingNotifications)",
                chevron: true) {
                UIApplication.shared.open(
                    URL(string: UIApplication.openSettingsURLString)!)
            }
            .accessibilityIdentifier("settingsNotifications")

            Picker(String(localized: "Renewal reminders"), selection: $renewalDays) {
                Text(String(localized: "1 day before")).tag(1)
                Text(String(localized: "3 days before")).tag(3)
                Text(String(localized: "7 days before")).tag(7)
            }
            .font(PalmyFont.body)
            .foregroundStyle(PalmyTheme.fg)
            .tint(PalmyTheme.accent)
            .accessibilityIdentifier("settingsRenewalDays")
        } header: {
            Text("Notifications")
        }
    }

    // MARK: Notetaker

    private var notetakerSection: some View {
        Section {
            row(String(localized: "Maximum recording length"),
                subtitle: String(localized: "Longer meetings are split and summarized"),
                value: notetakerMaxLabel, chevron: true) {
                showRecordingLength = true
            }
            row(String(localized: "Default summary style"),
                subtitle: String(localized: "Applied when a meeting is summarized"),
                value: styleLabel(summaryStyle), chevron: true) {
                showSummaryStyle = true
            }
            row(String(localized: "Tone"),
                subtitle: nil,
                value: toneLabel(summaryTone), chevron: true) {
                showSummaryTone = true
            }
            row(String(localized: "Length"),
                subtitle: nil,
                value: lengthLabel(summaryLength), chevron: true) {
                showSummaryLength = true
            }
            row(String(localized: "Coming soon"),
                subtitle: String(localized: "Calendar"))
            .foregroundStyle(PalmyTheme.fgMuted)
        } header: {
            Text("Notetaker")
        }
        .confirmationDialog("Default summary style",
                            isPresented: $showSummaryStyle,
                            titleVisibility: .visible) {
            ForEach(Self.summaryStyles, id: \.0) { id, label in
                Button(label) { summaryStyle = id }
            }
            Button(String(localized: "Cancel"), role: .cancel) {}
        }
        .confirmationDialog("Tone",
                            isPresented: $showSummaryTone,
                            titleVisibility: .visible) {
            ForEach(EmailTone.allCases) { tone in
                Button(tone.label) { summaryTone = tone.rawValue }
            }
            Button(String(localized: "Cancel"), role: .cancel) {}
        }
        .confirmationDialog("Length",
                            isPresented: $showSummaryLength,
                            titleVisibility: .visible) {
            Button(String(localized: "Short")) { summaryLength = "short" }
            Button(String(localized: "Detailed")) { summaryLength = "detailed" }
            Button(String(localized: "Cancel"), role: .cancel) {}
        }
        .confirmationDialog("Maximum recording length",
                            isPresented: $showRecordingLength,
                            titleVisibility: .visible) {
            Button(String(localized: "30 minutes")) { notetakerMax = 30 }
            Button(String(localized: "1 hour")) { notetakerMax = 60 }
            Button(String(localized: "2 hours")) { notetakerMax = 120 }
            Button(String(localized: "Cancel"), role: .cancel) {}
        }
    }

    /// id → display name, shared with the meeting-detail style picker.
    static let summaryStyles: [(String, String)] = [
        ("default", String(localized: "Default")),
        ("daily", String(localized: "Daily standup")),
        ("todo", String(localized: "To-do list")),
        ("report", String(localized: "Report")),
        ("email", String(localized: "Email recap")),
        ("brief", String(localized: "Brief")),
    ]

    private func styleLabel(_ id: String) -> String {
        Self.summaryStyles.first(where: { $0.0 == id })?.1
            ?? String(localized: "Default")
    }
    private func toneLabel(_ id: String) -> String {
        (EmailTone(rawValue: id) ?? .neutral).label
    }
    private func lengthLabel(_ id: String) -> String {
        id == "detailed" ? String(localized: "Detailed") : String(localized: "Short")
    }

    private var notetakerMaxLabel: String {
        switch notetakerMax {
        case 30: return String(localized: "30 minutes")
        case 60: return String(localized: "1 hour")
        default: return String(localized: "2 hours")
        }
    }

    // MARK: Privacy & data

    private var privacySection: some View {
        Section {
            row(String(localized: "What leaves your phone"),
                chevron: true) {
                showLeaves = true
            }
            .accessibilityIdentifier("settingsLeaves")

            if unclaimedImportable {
                row(String(localized: "Import items from before you signed in")) {
                    importingUnclaimed = true
                    Task {
                        let count = (try? AccountStore.importUnclaimed(
                            into: env.db, filesDir: env.filesDir, base: env.base)) ?? 0
                        unclaimedImportable = !AccountStore.unclaimedHasData(base: env.base)
                        importingUnclaimed = false
                        if count > 0 { env.scheduleSync(after: 0) }
                    }
                }
                .disabled(importingUnclaimed)
                .accessibilityIdentifier("settingsImportUnclaimed")
            }

            Button(role: .destructive) {
                confirmDelete = true
            } label: {
                HStack(spacing: 12) {
                    PalmyIcon(.trash, size: 20, tint: PalmyTheme.danger)
                    Text("Delete all data")
                }
            }
            .disabled(deleting)
            .accessibilityIdentifier("settingsDeleteAll")
        } header: {
            Text("Privacy & data")
        }
    }

    // MARK: sheets

    private var aboutSheet: some View {
        NavigationStack {
            List {
                LabeledContent(String(localized: "Version"), value: version)
                Link(String(localized: "Terms of Use"),
                     destination: env.legalURL("terms"))
                Link(String(localized: "Privacy Policy"),
                     destination: env.legalURL("privacy"))
                Text("Icons: Solar by 480 Design (CC BY 4.0)")
                    .foregroundStyle(PalmyTheme.fgMuted)
                Text("Font: Be Vietnam Pro (SIL Open Font License)")
                    .foregroundStyle(PalmyTheme.fgMuted)
            }
            .navigationTitle(String(localized: "About"))
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(String(localized: "Done")) { showAbout = false }
                }
            }
        }
        .presentationDetents([.medium])
    }

    private var leavesSheet: some View {
        NavigationStack {
            List {
                Text("Text you save is sent to our AI so Palmy can read it.")
                Text("Search queries go to the AI when you search by meaning.")
                Text("Items and files sync to Palmy Cloud when you're signed in.")
                Text("On the Free plan, files in the cloud are kept for 7 days; Pro keeps them while you subscribe.")
                Text("Dictation doesn't save recordings. Meeting audio is sent for transcription when needed. A copy stays on this iPhone for up to 7 days after transcription.")
            }
            .navigationTitle(String(localized: "What leaves your phone"))
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(String(localized: "Done")) { showLeaves = false }
                }
            }
        }
        .presentationDetents([.medium])
    }

    private var actionButtonSheet: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: PalmyTheme.Spacing.md) {
                Text("Settings › Action Button › Shortcut → “Capture with Palmy” or “Dictate with Palmy”.")
                    .font(PalmyFont.body)
                Text("Capture opens the session instantly. Dictate listens, formats your words, and copies them so you can paste into any app. You can also add Dictate to Control Center and the Lock Screen (iOS 18+).")
                    .font(PalmyFont.footnote)
                    .foregroundStyle(PalmyTheme.fgMuted)
                Spacer()
            }
            .padding(PalmyTheme.Spacing.lg)
            .navigationTitle(String(localized: "Action Button"))
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(String(localized: "Done")) { showActionButton = false }
                }
            }
        }
        .presentationDetents([.medium])
    }

    private var version: String {
        let info = Bundle.main.infoDictionary
        let v = info?["CFBundleShortVersionString"] as? String ?? "1.0"
        let b = info?["CFBundleVersion"] as? String ?? "1"
        return "\(v) (\(b))"
    }
}
