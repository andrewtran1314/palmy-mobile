import PalmyCore
import SwiftUI

/// "Refer a friend" — an amber hero card holding the user's invite code,
/// join/bonus stats, the share CTA, and a redeem field for a friend's code.
/// State comes from `env.referralStatus` (GET /v1/referral, session-only).
struct ReferralView: View {
    @Environment(AppEnvironment.self) private var env
    let onBack: () -> Void

    @State private var code = ""
    @State private var redeemState: RedeemState = .idle
    @State private var copied = false

    private enum RedeemState: Equatable {
        case idle, working, applied, failed(String)
    }

    var body: some View {
        VStack(spacing: 0) {
            PushedHeader(title: "Refer a friend") { onBack() }
            ScrollView {
                VStack(spacing: PalmyTheme.Spacing.lg) {
                    heroCard
                    statsCard
                    redeemCard
                }
                .padding(.horizontal, PalmyTheme.Spacing.lg)
                .padding(.top, PalmyTheme.Spacing.sm)
                .padding(.bottom, 32)
            }
        }
        .background(PalmyTheme.bg)
        .task { await env.refreshReferral() }
    }

    private var perFriend: Int { env.referralStatus?.perFriend.ai ?? 25 }

    // MARK: hero card

    private var heroCard: some View {
        VStack(alignment: .leading, spacing: PalmyTheme.Spacing.md) {
            Text("Your invite code")
                .font(PalmyFont.caption)
                .foregroundStyle(PalmyTheme.onAccent.opacity(0.7))
            if env.cloudUser == nil && env.referralStatus == nil {
                Text("Sign in to get your invite code.")
                    .font(PalmyFont.body)
                    .foregroundStyle(PalmyTheme.onAccent.opacity(0.85))
            } else {
                HStack(alignment: .firstTextBaseline, spacing: PalmyTheme.Spacing.md) {
                    Text(env.referralStatus?.prettyCode ?? "····-····")
                        .font(PalmyFont.bvp(PalmyFont.BVP.bold, size: 30))
                        .tracking(2)
                        .foregroundStyle(PalmyTheme.onAccent)
                        .redacted(reason: env.referralStatus == nil ? .placeholder : [])
                    Spacer(minLength: 0)
                    Button { copyCode() } label: {
                        HStack(spacing: 6) {
                            Image(systemName: copied ? "checkmark" : "doc.on.doc")
                            Text(copied ? String(localized: "Copied") : String(localized: "Copy"))
                        }
                        .font(PalmyFont.footnote.weight(.semibold))
                        .foregroundStyle(PalmyTheme.accent)
                        .padding(.horizontal, 12).frame(height: 32)
                        .background(PalmyTheme.onAccent, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(env.referralStatus == nil)
                }
            }
            Text("Friends get +\(perFriend) AI reads when they join — you get +\(perFriend) too.")
                .font(PalmyFont.footnote)
                .foregroundStyle(PalmyTheme.onAccent.opacity(0.8))
            ShareLink(item: shareText) {
                Text("Share invite")
                    .font(PalmyFont.body.weight(.semibold))
                    .foregroundStyle(PalmyTheme.accent)
                    .frame(maxWidth: .infinity).frame(height: 48)
                    .background(PalmyTheme.onAccent,
                                in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .buttonStyle(.plain)
            .disabled(env.referralStatus == nil)
        }
        .padding(PalmyTheme.Spacing.lg)
        .background(
            LinearGradient(colors: [PalmyTheme.listeningGlow, PalmyTheme.accent],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
        )
        .clipShape(RoundedRectangle(cornerRadius: PalmyTheme.Radius.sheet, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: PalmyTheme.Radius.sheet, style: .continuous)
                .strokeBorder(PalmyTheme.onAccent.opacity(0.10), lineWidth: 0.5)
        )
    }

    private func copyCode() {
        guard let code = env.referralStatus?.code else { return }
        UIPasteboard.general.string = code
        copied = true
        Task {
            try? await Task.sleep(for: .seconds(1.6))
            copied = false
        }
    }

    private var shareText: String {
        let c = env.referralStatus?.code ?? ""
        var text = String(localized: "I keep my bills, tickets and voice notes in Palmy — join with my code \(c) and we both get +\(perFriend) bonus AI reads each week.")
        if let url = env.appConfiguration?.storeLink { text += "\n\(url.absoluteString)" }
        return text
    }

    // MARK: stats

    private var statsCard: some View {
        HStack(spacing: PalmyTheme.Spacing.md) {
            PalmyIcon(.checkCircle, size: 22, tint: PalmyTheme.accent)
            VStack(alignment: .leading, spacing: 2) {
                if let s = env.referralStatus, s.joined > 0 {
                    Text("\(s.joined) friends joined")
                        .font(PalmyFont.body.weight(.semibold))
                        .foregroundStyle(PalmyTheme.fg)
                    Text("+\(s.bonus.ai) bonus AI reads every week")
                        .font(PalmyFont.footnote)
                        .foregroundStyle(PalmyTheme.fgMuted)
                } else {
                    Text("No friends yet")
                        .font(PalmyFont.body.weight(.semibold))
                        .foregroundStyle(PalmyTheme.fg)
                    Text("Share your code — you both earn bonus reads. Up to \(env.referralStatus?.maxFriends ?? 10) friends.")
                        .font(PalmyFont.footnote)
                        .foregroundStyle(PalmyTheme.fgMuted)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .palmyCard()
    }

    // MARK: redeem

    private var canApply: Bool {
        !code.trimmingCharacters(in: .whitespaces).isEmpty && redeemState != .working
    }

    private var redeemCard: some View {
        VStack(alignment: .leading, spacing: PalmyTheme.Spacing.md) {
            Text("Have a friend's code?")
                .font(PalmyFont.body.weight(.semibold))
                .foregroundStyle(PalmyTheme.fg)
            HStack(spacing: PalmyTheme.Spacing.sm) {
                TextField("AB12-CD34", text: $code)
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                    .font(PalmyFont.body)
                    .foregroundStyle(PalmyTheme.fg)
                    .padding(.horizontal, 12).frame(height: 44)
                    .background(PalmyTheme.surface,
                                in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(PalmyTheme.border, lineWidth: 0.5))
                Button { Task { await redeem() } } label: {
                    Text("Apply")
                        .font(PalmyFont.body.weight(.semibold))
                        .foregroundStyle(canApply ? PalmyTheme.onAccent : PalmyTheme.fgMuted)
                        .padding(.horizontal, 16).frame(height: 44)
                        .background(canApply ? PalmyTheme.accent : PalmyTheme.surfaceRaised,
                                    in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(!canApply)
            }
            switch redeemState {
            case .applied:
                Text("Bonus applied — +\(perFriend) AI reads every week.")
                    .font(PalmyFont.footnote)
                    .foregroundStyle(PalmyTheme.fg)
            case .failed(let message):
                Text(message)
                    .font(PalmyFont.footnote)
                    .foregroundStyle(PalmyTheme.danger)
            default:
                EmptyView()
            }
        }
        .padding(14)
        .palmyCard()
    }

    private func redeem() async {
        redeemState = .working
        do {
            try await env.redeemReferral(code: code)
            redeemState = .applied
            code = ""
        } catch ProviderError.offline {
            redeemState = .failed(String(localized: "No connection — try again later."))
        } catch ProviderError.server(status: let status) {
            redeemState = .failed(status == 404
                ? String(localized: "That code isn't recognized.")
                : String(localized: "That code can't be used — it's your own or already redeemed."))
        } catch {
            redeemState = .failed(String(localized: "Couldn't apply the code — try again."))
        }
    }
}
