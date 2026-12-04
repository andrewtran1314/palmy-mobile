import SwiftUI

/// Home tabs + pushable screens. Meetings returns later as a third Home tab.
public enum AppSection: String, CaseIterable, Identifiable {
    case today, library, reminders, settings

    public var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .today: "Today"
        case .library: "Library"
        case .reminders: "Reminders"
        case .settings: "Settings"
        }
    }

    var emptyCopy: LocalizedStringKey {
        switch self {
        case .today: "Nothing here yet."
        case .library: "Nothing saved yet."
        case .reminders: "Nothing to remember. Lovely."
        case .settings: "Nothing to tune yet."
        }
    }
}
