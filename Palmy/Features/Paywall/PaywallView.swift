import SwiftUI
import RevenueCat

/// "Go unlimited with Palmy Pro" — wordmark + Pro chip, monthly/annual
/// toggle with a Save-X% badge, Free vs Pro comparison, localized price
/// lines. Products come from Palmy.storekit (placeholder prices); the
/// purchase forwards the signed transaction to `POST /v1/plan/verify`.
struct PaywallView: View {
    let onBack: () -> Void
    @Environment(AppEnvironment.self) private var env
    @State private var manager = PlanManager()
    @State private var annual = true
    @State private var busy = false
    @State private var loadingPrices = true

    private var selected: Package? { annual ? manager.yearly : manager.monthly }

    var body: some View {
        ScrollView {
            VStack(spacing: PalmyTheme.Spacing.lg) {
                wordmark
                toggle
                comparison
                Text("Pro AI and online voice are subject to fair-use limits.")
                    .font(PalmyFont.footnote)
                    .foregroundStyle(PalmyTheme.fgMuted)
                    .frame(maxWidth: .infinity, alignment: .leading)
                priceBlock
                actions
            }
            .padding(.horizontal, PalmyTheme.Spacing.lg)
            .padding(.top, PalmyTheme.Spacing.lg)
            .padding(.bottom, 32)
        }
        .background(PalmyTheme.bg)
        .task {
            manager.attach(env: env)
            await loadPrices()
        }
        .onDisappear { manager.stopObserving() }
    }

    private func loadPrices() async {
        loadingPrices = true
        await manager.load()
        loadingPrices = false
    }

    private var wordmark: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Text("Palmy")
                    .font(PalmyFont.bvp(PalmyFont.BVP.bold, size: 30))
                    .foregroundStyle(PalmyTheme.fg)
                Text("Pro")
                    .font(PalmyFont.caption.weight(.bold))
                    .foregroundStyle(PalmyTheme.onAccent)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(PalmyTheme.accent, in: Capsule())
            }
            Text("Go unlimited with Palmy Pro")
                .font(PalmyFont.bvp(PalmyFont.BVP.semibold, size: 22))
                .foregroundStyle(PalmyTheme.fg)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
    }

    private var toggle: some View {
        HStack(spacing: 8) {
            periodButton(title: String(localized: "Monthly"), isOn: !annual, save: nil, id: "paywallMonthly") {
                withAnimation(PalmyTheme.spring) { annual = false }
            }
            periodButton(title: String(localized: "Annual"), isOn: annual,
                         save: manager.yearlySavingsPercent, id: "paywallAnnual") {
                withAnimation(PalmyTheme.spring) { annual = true }
            }
        }
    }

    private func periodButton(title: String, isOn: Bool, save: Int?, id: String,
                              action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text(title)
                    .font(PalmyFont.body.weight(.semibold))
                if let save {
                    Text("Save \(save)%")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(PalmyTheme.onAccent)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(PalmyTheme.accent, in: Capsule())
                }
            }
            .foregroundStyle(isOn ? PalmyTheme.fg : PalmyTheme.fgMuted)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(isOn ? PalmyTheme.surfaceRaised : Color.clear,
                        in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12)
                .strokeBorder(isOn ? PalmyTheme.accent : PalmyTheme.border,
                              lineWidth: isOn ? 1.5 : 0.5))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    private struct Row {
        let title: String
        let subtitle: String
        let free: String   // ✕ or the free limit
        let pro: String    // ✓ or a note
    }

    private var rows: [Row] {
        [
            Row(title: String(localized: "Unlimited AI reads"),
                subtitle: String(localized: "Every scan, note and file"),
                free: "50", pro: "✓"),
            Row(title: String(localized: "Unlimited voice capture"),
                subtitle: String(localized: "Dictation and transcripts"),
                free: String(localized: "Weekly"), pro: "✓"),
            Row(title: String(localized: "Keep files in the cloud"),
                subtitle: String(localized: "Attachments available on every device"),
                free: String(localized: "7 days"), pro: "✓"),
            Row(title: String(localized: "Search by meaning"),
                subtitle: String(localized: "Find things by what they meant"),
                free: "✕", pro: "✓"),
            Row(title: String(localized: "Notetaker"),
                subtitle: String(localized: "Meeting transcripts and summaries"),
                free: "✓", pro: "✓"),
            Row(title: String(localized: "Early access"),
                subtitle: String(localized: "New features first"),
                free: "✕", pro: "✓"),
        ]
    }

    private var comparison: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Spacer(minLength: 4)
                Text("Free")
                    .font(PalmyFont.caption.weight(.semibold))
                    .foregroundStyle(PalmyTheme.fgMuted)
                    .frame(width: 60)
                Text("Pro")
                    .font(PalmyFont.caption.weight(.bold))
                    .foregroundStyle(PalmyTheme.fg)
                    .frame(width: 64)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            ForEach(Array(rows.enumerated()), id: \.offset) { i, row in
                if i > 0 {
                    PalmyTheme.border.frame(height: 0.5)
                        .padding(.horizontal, 14)
                }
                HStack(alignment: .center, spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(row.title)
                            .font(PalmyFont.body.weight(.medium))
                            .foregroundStyle(PalmyTheme.fg)
                        Text(row.subtitle)
                            .font(PalmyFont.caption)
                            .foregroundStyle(PalmyTheme.fgMuted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 4)
                    Text(row.free)
                        .font(PalmyFont.footnote)
                        .foregroundStyle(PalmyTheme.fgMuted)
                        .frame(width: 60, alignment: .center)
                    Text(row.pro)
                        .font(PalmyFont.body.weight(.bold))
                        .foregroundStyle(PalmyTheme.fg)
                        .frame(width: 64, alignment: .center)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background {
                    // Pro column highlight
                    HStack {
                        Spacer()
                        PalmyTheme.accentSoft.frame(width: 78)
                    }
                }
            }
        }
        .background(PalmyTheme.surface, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14)
            .strokeBorder(PalmyTheme.border, lineWidth: 0.5))
    }

    private var priceBlock: some View {
        VStack(spacing: 4) {
            if let selected {
                Text(perMonthPrice(selected))
                    .font(PalmyFont.bvp(PalmyFont.BVP.bold, size: 24))
                    .foregroundStyle(PalmyTheme.fg)
                Text(billedLine(selected))
                    .font(PalmyFont.footnote)
                    .foregroundStyle(PalmyTheme.fgMuted)
                    .multilineTextAlignment(.center)
            } else if loadingPrices {
                ProgressView()
            } else if manager.available {
                Text("Price unavailable")
                    .font(PalmyFont.footnote)
                    .foregroundStyle(PalmyTheme.fgMuted)
                Button("Retry") {
                    Task { await loadPrices() }
                }
                .font(PalmyFont.body.weight(.semibold))
                .foregroundStyle(PalmyTheme.fg)
                .frame(minHeight: 44)
            }
        }
        .frame(maxWidth: .infinity)
    }

    /// "$3.33/month" — the localized product price normalised per month.
    private func perMonthPrice(_ p: Package) -> String {
        let product = p.storeProduct
        if p.packageType == .annual, let perMonth = product.pricePerMonth {
            return (product.priceFormatter?.string(from: perMonth as NSDecimalNumber)
                    ?? "\(perMonth)") + String(localized: "/month")
        }
        return product.localizedPriceString + String(localized: "/month")
    }

    private func billedLine(_ p: Package) -> String {
        if p.packageType == .annual {
            return String(localized: "\(p.storeProduct.localizedPriceString) billed yearly. Cancel anytime.")
        }
        return String(localized: "\(p.storeProduct.localizedPriceString) billed monthly. Cancel anytime.")
    }

    /// Without a configured SDK key the build can't sell: keep the
    /// comparison visible and disable the button honestly.
    private var buttonTitle: String {
        if !manager.available {
            return String(localized: "Purchases aren't available in this build")
        }
        return busy ? String(localized: "Working…")
                    : String(localized: "Continue with Palmy Pro")
    }

    private var actions: some View {
        let canPurchase = !busy && selected != nil && manager.available
        return VStack(spacing: 8) {
            Button {
                guard let selected else { return }
                busy = true
                Task {
                    _ = await manager.purchase(selected, env: env)
                    busy = false
                }
            } label: {
                Text(buttonTitle)
                    .font(PalmyFont.body.weight(.semibold))
                    .foregroundStyle(canPurchase ? PalmyTheme.onAccent : PalmyTheme.fgMuted)
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .background(
                        canPurchase ? PalmyTheme.accent : PalmyTheme.surfaceRaised,
                        in: RoundedRectangle(cornerRadius: 14))
            }
            .buttonStyle(.plain)
            .disabled(!canPurchase)
            .accessibilityIdentifier("paywallContinue")

            Button {
                busy = true
                Task { await manager.restore(env: env); busy = false }
            } label: {
                Text("Restore purchase")
                    .font(PalmyFont.footnote.weight(.medium))
                    .foregroundStyle(PalmyTheme.fg)
                    .frame(minHeight: 44)
            }
            .buttonStyle(.plain)
            .disabled(busy || !manager.available)
            .accessibilityIdentifier("paywallRestore")

            // App Store subscription rules: Terms (EULA) + Privacy links.
            Text("[Terms of Use](\(env.legalURL("terms"))) · [Privacy Policy](\(env.legalURL("privacy")))")
                .font(PalmyFont.caption)
                .foregroundStyle(PalmyTheme.fgMuted)
                .tint(PalmyTheme.fg)
        }
    }
}
