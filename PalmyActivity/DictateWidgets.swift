import AppIntents
import SwiftUI
import WidgetKit

/// Control Center control (iOS 18+) — "Dictate with Palmy" opens the app's
/// dictation sheet. Only registered on iOS 18; see PalmyActivityBundle.
@available(iOS 18.0, *)
struct DictateControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.andrewtran.palmy.dictate") {
            ControlWidgetButton(action: DictateWithPalmyIntent()) {
                Label("Dictate", image: "palmy-mark")
            }
        }
        .displayName("Dictate with Palmy")
        .description("Speak, pick a style, paste anywhere.")
    }
}

private struct DictateEntry: TimelineEntry { let date = Date() }

private struct DictateProvider: TimelineProvider {
    func placeholder(in context: Context) -> DictateEntry { DictateEntry() }
    func getSnapshot(in context: Context, completion: @escaping (DictateEntry) -> Void) {
        completion(DictateEntry())
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<DictateEntry>) -> Void) {
        completion(Timeline(entries: [DictateEntry()], policy: .never))
    }
}

/// Lock Screen circular button → palmy://dictate, handled by PalmyApp.
struct DictateLockScreenWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "com.andrewtran.palmy.dictate.lock",
                            provider: DictateProvider()) { _ in
            Image("palmy-mark")
                .resizable()
                .scaledToFit()
                .padding(10)
                .widgetURL(URL(string: "palmy://dictate"))
                .containerBackground(.fill.tertiary, for: .widget)
        }
        .configurationDisplayName("Dictate with Palmy")
        .description("Speak, pick a style, paste anywhere.")
        .supportedFamilies([.accessoryCircular])
    }
}
