import SwiftUI
import UserNotifications

/// One-time 3-step intro. Copy is locked (English source); Vietnamese via
/// Localizable.xcstrings. Shown once — `palmy.onboarded` AppStorage flag.
struct OnboardingView: View {
    /// 0-based step for screenshot/debug (`-PalmyOnboarding <n>`).
    @State private var step: Int
    let onFinish: () -> Void

    init(step: Int = 0, onFinish: @escaping () -> Void) {
        _step = State(initialValue: step)
        self.onFinish = onFinish
    }

    var body: some View {
        ZStack {
            PalmyTheme.bg.ignoresSafeArea()
            VStack(spacing: 0) {
                Spacer()
                PalmyMascot(state: mascot, size: 120)
                    .padding(.bottom, PalmyTheme.Spacing.lg)
                Text(title)
                    .font(PalmyFont.bvp(PalmyFont.BVP.bold, size: 24))
                    .foregroundStyle(PalmyTheme.fg)
                    .multilineTextAlignment(.center)
                    .padding(.bottom, 12)
                Text(bodyCopy)
                    .font(.system(size: 16))
                    .foregroundStyle(PalmyTheme.fgMuted)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                dots
                    .padding(.bottom, PalmyTheme.Spacing.md)
                actions
            }
            .padding(.horizontal, PalmyTheme.Spacing.lg)
            .padding(.bottom, PalmyTheme.Spacing.lg)
        }
        .accessibilityIdentifier("onboarding")
    }

    private var mascot: PalmyState {
        switch step {
        case 0: .happy
        case 1: .idle
        default: .reading
        }
    }

    private var title: LocalizedStringKey {
        switch step {
        case 0: "Hi, I'm Palmy."
        case 1: "Never miss a due date"
        default: "How Palmy reads your things"
        }
    }

    private var bodyCopy: LocalizedStringKey {
        switch step {
        case 0:
            "Hand me your bills, tickets and notes. I'll read them, keep them tidy and remind you before anything is due."
        case 1:
            "I'll remind you before bills are due and before you fly. You can change every reminder."
        default:
            "Text is read on your iPhone first. To understand it, the text — and sometimes the photo — is sent to an AI service, then deleted right away. Your originals stay on this iPhone. When you sign in, your items and files are stored in Palmy Cloud (Cloudflare) so you can restore them."
        }
    }

    private var dots: some View {
        HStack(spacing: 6) {
            ForEach(0..<3, id: \.self) { i in
                Circle()
                    .fill(i == step ? PalmyTheme.fg : PalmyTheme.border)
                    .frame(width: 6, height: 6)
            }
        }
    }

    @ViewBuilder private var actions: some View {
        switch step {
        case 0, 1:
            VStack(spacing: 10) {
                primaryButton(step == 0 ? "Continue" : "Allow notifications") {
                    if step == 1 {
                        UNUserNotificationCenter.current()
                            .requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
                    }
                    step += 1
                }
                if step == 1 {
                    secondaryButton("Not now") { step += 1 }
                }
            }
        default:
            primaryButton("Got it") { onFinish() }
        }
    }

    private func primaryButton(_ title: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(PalmyTheme.onAccent)
                .frame(maxWidth: .infinity, minHeight: 52)
                .background(PalmyTheme.accent,
                            in: RoundedRectangle(cornerRadius: PalmyTheme.Radius.card,
                                                 style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("onboardingPrimary")
    }

    private func secondaryButton(_ title: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(PalmyTheme.fg)
                .frame(maxWidth: .infinity, minHeight: 52)
                .background(PalmyTheme.surface,
                            in: RoundedRectangle(cornerRadius: PalmyTheme.Radius.card,
                                                 style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: PalmyTheme.Radius.card,
                                          style: .continuous)
                    .strokeBorder(PalmyTheme.border, lineWidth: 0.5))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("onboardingSecondary")
    }
}
