import SwiftUI

public enum AppSection: String, CaseIterable, Identifiable {
    case today, library, reminders, meetings, settings

    public var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .today: "Today"
        case .library: "Library"
        case .reminders: "Reminders"
        case .meetings: "Meetings"
        case .settings: "Settings"
        }
    }

    var icon: PalmyIconName {
        switch self {
        case .today: .today
        case .library: .library
        case .reminders: .reminders
        case .meetings: .meetings
        case .settings: .settings
        }
    }

    /// Order in the drawer body (settings lives in the footer).
    static let drawerRows: [AppSection] = [.today, .library, .reminders, .meetings]
    static let drawerFooter: [AppSection] = [.settings]

    var emptyCopy: LocalizedStringKey {
        switch self {
        case .today: "Nothing here yet."
        case .library: "Nothing saved yet."
        case .reminders: "Nothing to remember. Lovely."
        case .meetings: "Palmy will sit in on your meetings soon."
        case .settings: "Nothing to tune yet."
        }
    }
}
