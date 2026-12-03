import SwiftUI
import UIKit

/// Settings — grouped list with native controls.
struct SettingsView: View {
    @State var viewModel: SettingsViewModel
    let onMenu: () -> Void
    @State private var confirmDelete = false
    @State private var deleting = false

    var body: some View {
        VStack(spacing: 0) {
            SectionHeader(section: .settings) { onMenu() }
            List {
                Section {
                    Button {
                        UIApplication.shared.open(
                            URL(string: UIApplication.openSettingsURLString)!)
                    } label: {
                        Label(String(localized: "Language"), systemImage: "globe")
                            .foregroundStyle(PalmyTheme.fg)
                    }
                    .accessibilityIdentifier("settingsLanguage")
                } footer: {
                    Text("Palmy follows your iPhone's language. You can pick English or Tiếng Việt for Palmy here.")
                }

                Section {
                    Button {
                        UIApplication.shared.open(
                            URL(string: UIApplication.openSettingsURLString)!)
                    } label: {
                        HStack {
                            Label(String(localized: "Notifications"), systemImage: "bell")
                                .foregroundStyle(PalmyTheme.fg)
                            Spacer()
                            Text("\(viewModel.pendingNotifications)")
                                .foregroundStyle(PalmyTheme.fgMuted)
                                .tabular()
                        }
                    }
                    .accessibilityIdentifier("settingsNotifications")
                }

                Section {
                    Button(role: .destructive) {
                        confirmDelete = true
                    } label: {
                        Label(String(localized: "Delete all data"), systemImage: "trash")
                    }
                    .disabled(deleting)
                    .accessibilityIdentifier("settingsDeleteAll")
                }

                Section {
                    LabeledContent(String(localized: "Version"),
                                   value: version)
                    Text("Icons: Solar by 480 Design (CC BY 4.0)")
                        .foregroundStyle(PalmyTheme.fgMuted)
                    Text("Font: Be Vietnam Pro (SIL Open Font License)")
                        .foregroundStyle(PalmyTheme.fgMuted)
                } header: {
                    Text("About")
                }
            }
            .scrollContentBackground(.hidden)
        }
        .background(PalmyTheme.bg)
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
            Text("This removes all items, photos and reminders from this iPhone. It can't be undone.")
        }
        .task { await viewModel.refresh() }
    }

    private var version: String {
        let info = Bundle.main.infoDictionary
        let v = info?["CFBundleShortVersionString"] as? String ?? "1.0"
        let b = info?["CFBundleVersion"] as? String ?? "1"
        return "\(v) (\(b))"
    }
}
