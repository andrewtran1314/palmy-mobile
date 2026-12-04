import SwiftUI
import UIKit

/// Settings — grouped list with native controls.
struct SettingsView: View {
    @State var viewModel: SettingsViewModel
    let onBack: () -> Void
    @State private var confirmDelete = false
    @State private var deleting = false

    var body: some View {
        VStack(spacing: 0) {
            PushedHeader(title: "Settings") { onBack() }
            List {
                Section {
                    Button {
                        UIApplication.shared.open(
                            URL(string: UIApplication.openSettingsURLString)!)
                    } label: {
                        HStack(spacing: 12) {
                            PalmyIcon(.globe, size: 20)
                            Text("Language")
                        }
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
                            HStack(spacing: 12) {
                                PalmyIcon(.bell, size: 20)
                                Text("Notifications")
                            }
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
                        HStack(spacing: 12) {
                            PalmyIcon(.trash, size: 20, tint: PalmyTheme.danger)
                            Text("Delete all data")
                        }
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
            Text("Deletes everything on this iPhone. Your Palmy Cloud copy stays until you delete your account.")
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
