import SwiftUI
import PalmyCore

/// Account: avatar + plan badge, this-week usage meters, upgrade, sync row,
/// and the destructive group at the bottom. Usage comes from GET /v1/usage
/// (server-enforced); the cached value shows offline with an "as of …" stamp.
struct AccountView: View {
    let onBack: () -> Void
    var onUpgrade: () -> Void = {}
    @Environment(AppEnvironment.self) private var env
    @State private var busy = false
    @State private var confirmDelete = false

    var body: some View {
        VStack(spacing: 0) {
            PushedHeader(title: "Account") { onBack() }
            ScrollView {
                VStack(spacing: PalmyTheme.Spacing.lg) {
                    header
                    if !env.isPro { usageCard }
                    if !env.isPro { upgradeButton }
                    syncRow
                    bottomGroup
                }
                .padding(.horizontal, PalmyTheme.Spacing.lg)
                .padding(.top, PalmyTheme.Spacing.sm)
                .padding(.bottom, 32)
            }
        }
        .background(PalmyTheme.bg)
        .task { await env.refreshUsage() }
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
            Text("Deletes your Palmy Cloud copy and your account. Items on this phone stay.")
        }
    }

    // MARK: header

    private var header: some View {
        VStack(spacing: 8) {
            ZStack {
                Circle().fill(PalmyTheme.accent)
                Text(String(displayName.prefix(1)).uppercased())
                    .font(PalmyFont.bvp(PalmyFont.BVP.bold, size: 26))
                    .foregroundStyle(PalmyTheme.onAccent)
            }
            .frame(width: 64, height: 64)
            Text(displayName)
                .font(PalmyFont.bvp(PalmyFont.BVP.bold, size: 22))
                .foregroundStyle(PalmyTheme.fg)
                .lineLimit(1)
            if let user = env.cloudUser {
                Text(user.email)
                    .font(PalmyFont.footnote)
                    .foregroundStyle(PalmyTheme.fgMuted)
                    .lineLimit(1)
            }
            Text(env.isPro ? "Pro" : "Free")
                .font(PalmyFont.caption.weight(.bold))
                .foregroundStyle(env.isPro ? PalmyTheme.onAccent : PalmyTheme.fgMuted)
                .padding(.horizontal, 10).padding(.vertical, 3)
                .background(env.isPro ? PalmyTheme.accent : PalmyTheme.surfaceRaised,
                            in: Capsule())
                .accessibilityIdentifier("accountPlanBadge")
        }
        .frame(maxWidth: .infinity)
        .padding(.top, PalmyTheme.Spacing.sm)
    }

    private var displayName: String {
        env.cloudUser?.name ?? env.cloudUser?.email ?? String(localized: "You")
    }

    // MARK: usage card

    private var usageCard: some View {
        VStack(alignment: .leading, spacing: PalmyTheme.Spacing.md) {
            HStack {
                Text("This week")
                    .font(PalmyFont.body.weight(.semibold))
                    .foregroundStyle(PalmyTheme.fg)
                Spacer()
                Text(resetsLine)
                    .font(PalmyFont.caption)
                    .foregroundStyle(PalmyTheme.fgMuted)
            }
            meter(label: aiLine, fraction: aiFraction)
            meter(label: voiceLine, fraction: env.usageStatus?.voiceFraction ?? 0)
            if let at = env.usageFetchedAt, !env.isOnline {
                Text(String(localized: "As of ") + at.formatted(.relative(presentation: .named)))
                    .font(PalmyFont.caption)
                    .foregroundStyle(PalmyTheme.fgMuted)
            }
        }
        .padding(14)
        .background(PalmyTheme.surface, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14)
            .strokeBorder(PalmyTheme.border, lineWidth: 0.5))
    }

    private var aiLine: String {
        guard let u = env.usageStatus else {
            return String(localized: "AI reads & searches: —")
        }
        return String(localized: "AI reads & searches: \(u.ai.used.formatted()) of \(u.ai.limit.formatted())")
    }

    private var aiFraction: Double {
        guard let u = env.usageStatus else { return 0 }
        return min(1, Double(u.ai.used) / Double(max(1, u.ai.limit)))
    }

    private var voiceLine: String {
        guard let u = env.usageStatus else { return String(localized: "Voice: —") }
        let minutes = u.voice.seconds / 60
        let limitMin = u.voice.secondLimit / 60
        return String(
            localized: "Voice: \(u.voice.words.formatted()) of \(u.voice.wordLimit.formatted()) words · \(minutes.formatted()) of \(limitMin.formatted()) min")
    }

    private var resetsLine: String {
        guard let s = env.usageStatus?.week.resetsAt,
              let d = ISO8601DateFormatter().date(from: s) else {
            return String(localized: "Resets Monday")
        }
        return String(localized: "Resets ") + d.formatted(.dateTime.weekday(.wide))
    }

    private func meter(label: String, fraction: Double) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label)
                .font(PalmyFont.footnote)
                .foregroundStyle(PalmyTheme.fg)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(PalmyTheme.border)
                    Capsule().fill(PalmyTheme.accent)
                        .frame(width: geo.size.width * min(1, fraction))
                }
            }
            .frame(height: 4)
        }
    }

    // MARK: upgrade + sync + danger

    private var upgradeButton: some View {
        Button { onUpgrade() } label: {
            Text("Upgrade to Pro")
                .font(PalmyFont.body.weight(.semibold))
                .foregroundStyle(PalmyTheme.onAccent)
                .frame(maxWidth: .infinity, minHeight: 52)
                .background(PalmyTheme.accent,
                            in: RoundedRectangle(cornerRadius: 14))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("accountUpgrade")
    }

    private var syncRow: some View {
        HStack(spacing: 10) {
            PalmyIcon(.checkCircle, size: 20)
                .foregroundStyle(env.cloudUser == nil ? PalmyTheme.fgMuted : PalmyTheme.accent)
            Text(syncLine)
                .font(PalmyFont.footnote)
                .foregroundStyle(PalmyTheme.fgMuted)
                .lineLimit(2)
            Spacer(minLength: 0)
        }
        .padding(14)
        .background(PalmyTheme.surface, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14)
            .strokeBorder(PalmyTheme.border, lineWidth: 0.5))
    }

    private var syncLine: String {
        if env.cloudUser == nil { return String(localized: "Not signed in") }
        if env.syncing { return String(localized: "Syncing…") }
        if let at = env.lastSyncAt {
            return String(localized: "Backed up to Palmy Cloud · synced")
                + " " + at.formatted(.relative(presentation: .named))
        }
        return String(localized: "Backed up to Palmy Cloud")
    }

    private var bottomGroup: some View {
        VStack(spacing: 8) {
            if env.cloudUser != nil {
                Button {
                    busy = true
                    Task { await env.signOut(); busy = false }
                } label: {
                    Text("Sign out")
                        .font(PalmyFont.body)
                        .foregroundStyle(PalmyTheme.fg)
                        .frame(maxWidth: .infinity, minHeight: 48)
                        .background(PalmyTheme.surface,
                                    in: RoundedRectangle(cornerRadius: 12))
                        .overlay(RoundedRectangle(cornerRadius: 12)
                            .strokeBorder(PalmyTheme.border, lineWidth: 0.5))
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
                        .frame(maxWidth: .infinity, minHeight: 48)
                }
                .buttonStyle(.plain)
                .disabled(busy)
                .accessibilityIdentifier("accountDelete")
            } else {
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
                    .frame(maxWidth: .infinity, minHeight: 48)
                    .background(PalmyTheme.surface,
                                in: RoundedRectangle(cornerRadius: 12))
                    .overlay(RoundedRectangle(cornerRadius: 12)
                        .strokeBorder(PalmyTheme.border, lineWidth: 0.5))
                }
                .buttonStyle(.plain)
                .disabled(busy)
                .accessibilityIdentifier("continueWithGoogle")
            }
        }
    }
}
