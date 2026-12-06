import PalmyCore
import SwiftUI

/// Account drawer — 300pt, opened from the Palmy avatar or a left-edge drag.
/// Avatar + on-device line, AI usage, Refer a friend, Settings, Account.
struct DrawerView: View {
    let readsToday: Int
    let dailyCap: Int
    let onNavigate: (RootView.PushedScreen) -> Void
    @Environment(AppEnvironment.self) private var env
    @State private var signingIn = false
    @State private var subCount = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            .padding(.horizontal, PalmyTheme.Spacing.md)
            .padding(.top, 10)
            .padding(.bottom, PalmyTheme.Spacing.lg)

            usage
                .contentShape(Rectangle())
                .onTapGesture { onNavigate(.account) }

            VStack(spacing: 0) {
                Button { onNavigate(.subscriptions) } label: {
                    HStack(spacing: PalmyTheme.Spacing.md) {
                        PalmyIcon(.bills, size: 24)
                        Text("Renewals")
                            .font(.system(size: 17))
                            .foregroundStyle(PalmyTheme.fg)
                        Spacer(minLength: 0)
                        if subCount > 0 {
                            Text("\(subCount)")
                                .font(PalmyFont.footnote)
                                .foregroundStyle(PalmyTheme.fgMuted)
                                .tabular()
                        }
                    }
                    .padding(.horizontal, PalmyTheme.Spacing.md)
                    .frame(height: 52)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .padding(.top, PalmyTheme.Spacing.sm)
            .overlay(alignment: .top) {
                Rectangle().fill(PalmyTheme.border).frame(height: 0.5)
            }

            Spacer(minLength: 0)

            VStack(spacing: 0) {
                ShareLink(item: "I keep my bills, tickets and notes in Palmy.") {
                    rowLabel(.share, title: "Refer a friend")
                }
                .buttonStyle(.plain)
                .frame(minHeight: 52)
            }
            .padding(.top, PalmyTheme.Spacing.sm)
            .overlay(alignment: .top) {
                Rectangle().fill(PalmyTheme.border).frame(height: 0.5)
            }

            VStack(spacing: 0) {
                row(.settings, icon: .settings, title: "Settings")
                row(.account, icon: .user, title: "Account")
            }
            .padding(.top, PalmyTheme.Spacing.sm)
            .overlay(alignment: .top) {
                Rectangle().fill(PalmyTheme.border).frame(height: 0.5)
            }
            .padding(.bottom, 20)
        }
        .padding(.horizontal, PalmyTheme.Spacing.md)
        .frame(width: 300)
        .frame(maxHeight: .infinity)
        .background(PalmyTheme.surface)
        .overlay(alignment: .trailing) {
            Rectangle().fill(PalmyTheme.border).frame(width: 0.5)
        }
        .ignoresSafeArea(edges: .bottom)
        .padding(.top, 0)
        .onAppear {
            subCount = ((try? env.repo.subscriptions()) ?? [])
                .filter { $0.status == .active }.count
        }
    }

    /// Signed out: mascot + "Stored on this iPhone" + Google button.
    /// Signed in: initial avatar, name/email and the sync status line.
    @ViewBuilder private var header: some View {
        if let user = env.cloudUser {
            HStack(spacing: 10) {
                ZStack {
                    Circle().fill(PalmyTheme.accent)
                    Text(String((user.name ?? user.email).prefix(1)).uppercased())
                        .font(PalmyFont.bvp(PalmyFont.BVP.bold, size: 20))
                        .foregroundStyle(PalmyTheme.onAccent)
                }
                .frame(width: 40, height: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text(user.name ?? user.email)
                        .font(PalmyFont.bvp(PalmyFont.BVP.bold, size: 20))
                        .foregroundStyle(PalmyTheme.fg)
                        .lineLimit(1)
                    Text(syncLine)
                        .font(PalmyFont.footnote)
                        .foregroundStyle(PalmyTheme.fgMuted)
                        .lineLimit(1)
                }
            }
        } else {
            VStack(alignment: .leading, spacing: PalmyTheme.Spacing.md) {
                HStack(spacing: 10) {
                    PalmyMascot(state: .idle, size: 40)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("You")
                            .font(PalmyFont.bvp(PalmyFont.BVP.bold, size: 20))
                            .foregroundStyle(PalmyTheme.fg)
                        Text("Stored on this iPhone")
                            .font(PalmyFont.footnote)
                            .foregroundStyle(PalmyTheme.fgMuted)
                    }
                }
                Button {
                    signingIn = true
                    Task {
                        try? await env.signInWithGoogle()
                        signingIn = false
                    }
                } label: {
                    HStack(spacing: 10) {
                        Image("ic-google")
                            .resizable()
                            .frame(width: 20, height: 20)
                        Text(signingIn ? "Signing in…" : "Continue with Google")
                            .font(PalmyFont.body)
                            .foregroundStyle(PalmyTheme.fg)
                        Spacer()
                    }
                    .padding(.horizontal, 14)
                    .frame(height: 44)
                    .overlay(RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(PalmyTheme.border, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .disabled(signingIn)
                .accessibilityIdentifier("continueWithGoogle")
            }
        }
    }

    private var syncLine: String {
        if env.syncing { return String(localized: "Syncing…") }
        if !env.isOnline { return String(localized: "Offline — will sync later") }
        if let at = env.lastSyncAt {
            let rel = at.formatted(.relative(presentation: .named))
            return String(localized: "Backed up to Palmy Cloud · synced") + " " + rel
        }
        return String(localized: "Backed up to Palmy Cloud")
    }

    /// Weekly server meters (GET /v1/usage, cached for offline): two thin
    /// meters on Free with an Upgrade button; "Pro · Unlimited" on Pro.
    /// Tapping the block opens Account.
    private var usage: some View {
        let u = env.usageStatus
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("This week")
                    .font(PalmyFont.footnote)
                    .foregroundStyle(PalmyTheme.fg)
                Spacer()
                Text("Resets Monday")
                    .font(PalmyFont.caption)
                    .foregroundStyle(PalmyTheme.fgMuted)
            }
            if env.isPro {
                HStack(spacing: 8) {
                    Text("Pro")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(PalmyTheme.onAccent)
                        .padding(.horizontal, 10)
                        .frame(height: 22)
                        .background(PalmyTheme.accent, in: Capsule())
                    Text("Unlimited")
                        .font(PalmyFont.footnote)
                        .foregroundStyle(PalmyTheme.fgMuted)
                    Spacer()
                }
                .padding(.top, 2)
            } else {
                meter(label: "AI",
                      value: "\((u?.ai.used ?? 0).formatted())/\((u?.ai.limit ?? 50).formatted())",
                      fraction: Double(u?.ai.used ?? 0) / Double(max(1, u?.ai.limit ?? 50)))
                meter(label: "Voice", value: voiceMeterText(u),
                      fraction: u?.voiceFraction ?? 0)
                Button { onNavigate(.paywall) } label: {
                    Text("Upgrade to Pro")
                        .font(PalmyFont.footnote.weight(.semibold))
                        .foregroundStyle(PalmyTheme.onAccent)
                        .frame(maxWidth: .infinity)
                        .frame(height: 34)
                        .background(PalmyTheme.accent, in: RoundedRectangle(cornerRadius: 10))
                }
                .buttonStyle(.plain)
                .padding(.top, 4)
            }
        }
        .padding(.horizontal, PalmyTheme.Spacing.md)
        .accessibilityElement(children: .combine)
        .task { await env.refreshUsage() }
    }

    /// "640/1,500 words" or minutes — whichever limit is closer.
    private func voiceMeterText(_ u: UsageStatus?) -> String {
        guard let u else { return "0/\(1500.formatted()) \(String(localized: "words"))" }
        let wordsF = Double(u.voice.words) / Double(max(1, u.voice.wordLimit))
        let secsF = Double(u.voice.seconds) / Double(max(1, u.voice.secondLimit))
        if wordsF >= secsF {
            return "\(u.voice.words.formatted())/\(u.voice.wordLimit.formatted()) \(String(localized: "words"))"
        }
        return "\((u.voice.seconds / 60).formatted())/\((u.voice.secondLimit / 60).formatted()) min"
    }

    private func meter(label: LocalizedStringKey, value: String, fraction: Double) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(label)
                    .font(PalmyFont.caption)
                    .foregroundStyle(PalmyTheme.fgMuted)
                Spacer()
                Text(value)
                    .font(PalmyFont.caption)
                    .foregroundStyle(PalmyTheme.fgMuted)
                    .tabular()
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(PalmyTheme.border)
                    Capsule().fill(PalmyTheme.accent)
                        .frame(width: geo.size.width * min(1, CGFloat(max(0, fraction))))
                }
            }
            .frame(height: 4)
        }
    }

    private func row(_ screen: RootView.PushedScreen, icon: PalmyIconName,
                     title: LocalizedStringKey) -> some View {
        Button { onNavigate(screen) } label: {
            rowLabel(icon, title: title)
        }
        .buttonStyle(.plain)
    }

    private func rowLabel(_ icon: PalmyIconName, title: LocalizedStringKey) -> some View {
        HStack(spacing: PalmyTheme.Spacing.md) {
            PalmyIcon(icon, size: 24)
            Text(title)
                .font(.system(size: 17))
                .foregroundStyle(PalmyTheme.fg)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, PalmyTheme.Spacing.md)
        .frame(height: 52)
        .contentShape(Rectangle())
    }
}
