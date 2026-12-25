import Foundation
import PalmyCore

/// UserDefaults keys shared between Settings and the features that read
/// them (capture session, reminder picks, subscription defaults).
enum AppPrefs {
    static var interfaceLanguage: String {
        appLanguage == "system"
            ? (Bundle.main.preferredLocalizations.first ?? "en")
            : appLanguage
    }

    /// In-app language override: "system" | "en" | "vi". Writes
    /// `AppleLanguages` — SwiftUI resolves LocalizedStringKeys through
    /// CFBundle's cached path, so the new language only applies on the
    /// next launch (`applyAppLanguage` runs first thing in `init`).
    static let appLanguageKey = "palmy.appLanguage"
    static var appLanguage: String {
        get { UserDefaults.standard.string(forKey: appLanguageKey) ?? "system" }
        set {
            UserDefaults.standard.set(newValue, forKey: appLanguageKey)
            applyAppLanguage()
        }
    }

    /// Call at launch before any localized lookup.
    static func applyAppLanguage() {
        let lang = appLanguage
        if lang == "system" {
            UserDefaults.standard.removeObject(forKey: "AppleLanguages")
        } else {
            UserDefaults.standard.set([lang], forKey: "AppleLanguages")
        }
    }

    static var meetingSpeechLanguage: MeetingSpeechLanguage {
        get {
            UserDefaults.standard.string(forKey: "palmy.meetingSpeechLanguage")
                .flatMap(MeetingSpeechLanguage.init(rawValue:)) ?? .automatic
        }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "palmy.meetingSpeechLanguage") }
    }

    /// Minutes since midnight for "Tomorrow morning"/suggestion times.
    /// Default 09:00.
    static let reminderMinutesKey = "palmy.reminderMinutes"
    static var reminderMinutes: Int {
        UserDefaults.standard.object(forKey: reminderMinutesKey) as? Int ?? 9 * 60
    }

    /// Dictation follows the device language now (Deepgram multi / Apple
    /// `Locale.current`) — the picker is gone and the stored choice is wiped.
    /// Kept returning "" so the call sites resolve to `Locale.current`.
    static let dictationLocaleKey = "palmy.dictationLocale"
    static var dictationLocale: String {
        UserDefaults.standard.removeObject(forKey: dictationLocaleKey)
        return ""
    }

    /// Dictate-anywhere default style (asSpoken/message/email/note/bullets).
    static let dictationStyleKey = "palmy.dictationStyle"
    static var dictationStyle: String {
        get { UserDefaults.standard.string(forKey: dictationStyleKey) ?? "asSpoken" }
        set { UserDefaults.standard.set(newValue, forKey: dictationStyleKey) }
    }
    static var dictationTone: String {
        get { UserDefaults.standard.string(forKey: "palmy.dictationTone") ?? "neutral" }
        set { UserDefaults.standard.set(newValue, forKey: "palmy.dictationTone") }
    }

    /// Launch straight into the capture session when true.
    static let openCaptureKey = "palmy.openCaptureOnLaunch"
    static var openCaptureOnLaunch: Bool {
        UserDefaults.standard.bool(forKey: openCaptureKey)
    }

    /// Default days-before for renewal reminders (1/3/7).
    static let renewalRemindDaysKey = "palmy.renewalRemindDays"
    static var renewalRemindDays: Int {
        UserDefaults.standard.object(forKey: renewalRemindDaysKey) as? Int ?? 3
    }

    /// Notetaker max recording length in minutes (30 / 60 / 120).
    static let notetakerMaxMinutesKey = "palmy.notetakerMaxMinutes"
    static var notetakerMaxMinutes: Int {
        UserDefaults.standard.object(forKey: notetakerMaxMinutesKey) as? Int ?? 120
    }

    /// Currency the Renewals dashboard totals convert into. Defaults to the
    /// device locale's currency; every other-currency sub converts via the
    /// monthly FX table (ExchangeRates).
    static let displayCurrencyKey = "palmy.displayCurrency"
    static var displayCurrency: String {
        get { UserDefaults.standard.string(forKey: displayCurrencyKey)
              ?? Locale.current.currency?.identifier ?? "USD" }
        set { UserDefaults.standard.set(newValue, forKey: displayCurrencyKey) }
    }

    /// Meeting summary defaults: style / tone / length.
    static let summaryStyleKey = "palmy.summaryStyle"
    static var summaryStyle: String {
        UserDefaults.standard.string(forKey: summaryStyleKey) ?? "default"
    }
    static func customSummaryFormat(for account: String) -> String {
        UserDefaults.standard.string(forKey: "palmy.customSummaryFormat.\(account)") ?? ""
    }
    static func saveCustomSummaryFormat(_ value: String, for account: String) {
        UserDefaults.standard.set(value, forKey: "palmy.customSummaryFormat.\(account)")
    }
    static let summaryToneKey = "palmy.summaryTone"
    static var summaryTone: String {
        UserDefaults.standard.string(forKey: summaryToneKey) ?? "neutral"
    }
    static let summaryLengthKey = "palmy.summaryLength"
    static var summaryLength: String {
        UserDefaults.standard.string(forKey: summaryLengthKey) ?? "short"
    }
}
