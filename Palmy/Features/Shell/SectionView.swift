import SwiftUI

/// Pushed-screen header: back chevron + title (the nav bar is hidden app-wide).
struct PushedHeader: View {
    let title: LocalizedStringKey
    let onBack: () -> Void

    var body: some View {
        HStack(spacing: PalmyTheme.Spacing.md) {
            Button(action: onBack) {
                PalmyIcon(.back, size: 24)
            }
            .frame(width: 44, height: 44)
            .accessibilityLabel("Back")
            Text(title)
                .font(PalmyFont.largeTitle)
                .foregroundStyle(PalmyTheme.fg)
            Spacer()
        }
        .padding(.horizontal, PalmyTheme.Spacing.lg)
        .padding(.top, PalmyTheme.Spacing.sm)
    }
}

/// Pushed "Account" screen — Google sign-in, sign-out, delete account.
struct AccountView: View {
    let onBack: () -> Void
    @Environment(AppEnvironment.self) private var env
    @State private var busy = false
    @State private var confirmDelete = false

    var body: some View {
        VStack(spacing: 0) {
            PushedHeader(title: "Account") { onBack() }
            VStack(spacing: PalmyTheme.Spacing.lg) {
                PalmyMascot(state: .idle, size: 100)

                if let user = env.cloudUser {
                    VStack(spacing: 4) {
                        Text(user.name ?? user.email)
                            .font(PalmyFont.bvp(PalmyFont.BVP.bold, size: 22))
                            .foregroundStyle(PalmyTheme.fg)
                        Text(user.email)
                            .font(PalmyFont.footnote)
                            .foregroundStyle(PalmyTheme.fgMuted)
                    }

                    Button {
                        busy = true
                        Task { await env.signOut(); busy = false }
                    } label: {
                        Text("Sign out")
                            .font(PalmyFont.body)
                            .foregroundStyle(PalmyTheme.fg)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .overlay(RoundedRectangle(cornerRadius: 10)
                                .strokeBorder(PalmyTheme.border, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .disabled(busy)
                    .accessibilityIdentifier("accountSignOut")

                    Button(role: .destructive) {
                        confirmDelete = true
                    } label: {
                        Text("Delete account")
                            .font(PalmyFont.body)
                            .foregroundStyle(PalmyTheme.danger)
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.plain)
                    .disabled(busy)
                    .accessibilityIdentifier("accountDelete")
                } else {
                    Text("Back up your items and restore them on a new iPhone.")
                        .font(PalmyFont.body)
                        .foregroundStyle(PalmyTheme.fg)
                        .multilineTextAlignment(.center)

                    Button {
                        busy = true
                        Task {
                            try? await env.signInWithGoogle()
                            busy = false
                        }
                    } label: {
                        HStack(spacing: 10) {
                            Image("ic-google").resizable().frame(width: 20, height: 20)
                            Text(busy ? "Signing in…" : "Continue with Google")
                                .font(PalmyFont.body)
                                .foregroundStyle(PalmyTheme.fg)
                        }
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .overlay(RoundedRectangle(cornerRadius: 10)
                            .strokeBorder(PalmyTheme.border, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .disabled(busy)
                    .accessibilityIdentifier("continueWithGoogle")
                }

                Text("When you sign in, your items and files are stored in Palmy Cloud (Cloudflare) so you can restore them.")
                    .font(PalmyFont.footnote)
                    .foregroundStyle(PalmyTheme.fgMuted)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.horizontal, PalmyTheme.Spacing.lg)
        }
        .background(PalmyTheme.bg)
        .confirmationDialog(
            String(localized: "Delete your account?"),
            isPresented: $confirmDelete,
            titleVisibility: .visible
        ) {
            Button(String(localized: "Delete account"), role: .destructive) {
                busy = true
                Task { try? await env.deleteAccount(); busy = false }
            }
            Button(String(localized: "Cancel"), role: .cancel) {}
        } message: {
            Text("Deletes your Palmy Cloud copy and your account. Items on this iPhone stay.")
        }
    }
}

/// Designed empty state: sleepy Palmy + one line of copy.
struct EmptyStateView: View {
    let section: AppSection

    var body: some View {
        VStack(spacing: PalmyTheme.Spacing.lg) {
            PalmyMascot(state: .sleepy, size: 120)
            VStack(spacing: PalmyTheme.Spacing.sm) {
                Text(section.emptyCopy)
                    .font(PalmyFont.body)
                    .foregroundStyle(PalmyTheme.fg)
                if section == .today {
                    Text("Hold the mic and just talk.")
                        .font(PalmyFont.footnote)
                        .foregroundStyle(PalmyTheme.fgMuted)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
