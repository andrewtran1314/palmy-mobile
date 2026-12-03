import SwiftUI

public enum AppSection: String, CaseIterable, Identifiable {
    case today, reminders, bills, travel, docs, notes, meetings, search, settings

    public var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .today: "Today"
        case .reminders: "Reminders"
        case .bills: "Bills"
        case .travel: "Travel"
        case .docs: "Docs"
        case .notes: "Notes"
        case .meetings: "Meetings"
        case .search: "Ask Palmy"
        case .settings: "Settings"
        }
    }

    var icon: PalmyIconName {
        switch self {
        case .today: .today
        case .reminders: .reminders
        case .bills: .bills
        case .travel: .travel
        case .docs: .docs
        case .notes: .notes
        case .meetings: .meetings
        case .search: .search
        case .settings: .settings
        }
    }

    /// Order in the drawer body (search/settings live in the footer).
    static let drawerRows: [AppSection] = [.today, .reminders, .bills, .travel, .docs, .notes, .meetings]
    static let drawerFooter: [AppSection] = [.search, .settings]

    var emptyCopy: LocalizedStringKey {
        switch self {
        case .today: "Nothing here yet."
        case .reminders: "Nothing to remember. Lovely."
        case .bills: "No bills yet."
        case .travel: "No trips yet."
        case .docs: "No documents yet."
        case .notes: "No notes yet."
        case .meetings: "Palmy will sit in on your meetings soon."
        case .search: "Search everything Palmy has seen."
        case .settings: "Nothing to tune yet."
        }
    }
}
