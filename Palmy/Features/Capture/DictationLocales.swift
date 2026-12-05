import Foundation
import Speech

/// Ordered dictation locales: the device's preferred languages first,
/// then every other supported locale. Shared by the session language
/// chip and the Settings default-languages picker.
enum DictationLocales {
    /// `(identifier, display label)`; "auto" = device primary.
    static func ordered() -> [(String, String)] {
        let supported = Array(SFSpeechRecognizer.supportedLocales())
        var ordered: [String] = ["auto"]
        for pref in Locale.preferredLanguages {
            let code = Locale(identifier: pref).language.languageCode?.identifier
            for loc in supported
            where !ordered.contains(loc.identifier)
                  && (loc.identifier == pref
                      || loc.language.languageCode?.identifier == code) {
                ordered.append(loc.identifier)
            }
        }
        for loc in supported where !ordered.contains(loc.identifier) {
            ordered.append(loc.identifier)
        }
        return ordered.map { id in
            if id == "auto" {
                return (id, String(localized: "Automatic (device language)"))
            }
            let loc = Locale(identifier: id)
            let name = loc.localizedString(forIdentifier: id) ?? id
            return (id, name)
        }
    }
}
