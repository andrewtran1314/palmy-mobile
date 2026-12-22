import SwiftUI
import UserNotifications

struct OnboardingView: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var page: Page
    @State private var requestingNotifications = false
    let onFinish: () -> Void

    init(step: Int = 0, onFinish: @escaping () -> Void) {
        _page = State(initialValue: Page(rawValue: step) ?? .capture)
        self.onFinish = onFinish
    }

    var body: some View {
        VStack(spacing: 0) {
            header
                .padding(.horizontal, 20)
            GeometryReader { space in
                ScrollView {
                    pageContent
                        .frame(maxWidth: 440)
                        .padding(20)
                        .frame(maxWidth: .infinity, minHeight: space.size.height)
                }
                .id(page)
            }
            footer
                .frame(maxWidth: 440)
                .padding(.horizontal, 20)
                .padding(.top, 12)
                .padding(.bottom, 8)
        }
        .background(PalmyTheme.bg.ignoresSafeArea())
    }

    private var header: some View {
        ZStack(alignment: .leading) {
            HStack(spacing: 8) {
                PalmyMascot(state: .happy, size: 34)
                    .accessibilityHidden(true)
                Text("Palmy")
                    .font(PalmyFont.headline)
                    .foregroundStyle(PalmyTheme.fg)
            }
            .frame(maxWidth: .infinity)
            if let previous = Page(rawValue: page.rawValue - 1) {
                Button {
                    page = previous
                } label: {
                    PalmyIcon(.back, size: 20)
                        .frame(width: 44, height: 44)
                        .background(PalmyTheme.surface, in: Circle())
                        .overlay(Circle().strokeBorder(PalmyTheme.border, lineWidth: 0.5))
                        .contentShape(Circle())
                }
                .buttonStyle(OnboardingPressStyle())
                .accessibilityLabel("Back")
                .accessibilityIdentifier("onboardingBack")
                .disabled(requestingNotifications)
            }
        }
        .frame(minHeight: 44)
        .frame(maxWidth: 440)
        .frame(maxWidth: .infinity)
    }

    private var pageContent: some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 8) {
                Text(page.title)
                    .font(PalmyFont.largeTitle)
                    .foregroundStyle(PalmyTheme.fg)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("onboardingTitle")
                Text(page.description)
                    .font(PalmyFont.body)
                    .foregroundStyle(PalmyTheme.fgMuted)
            }
            if !typeSize.isAccessibilitySize {
                Group {
                    switch page {
                    case .capture: capturePreview
                    case .find: findPreview
                    case .reminders: reminderPreview
                    }
                }
                .accessibilityHidden(true)
            }
            switch page {
            case .capture:
                HStack(alignment: .top, spacing: 12) {
                    PalmyIcon(.settings, size: 20, tint: PalmyTheme.fgMuted)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Offline speech")
                            .font(PalmyFont.callout)
                            .foregroundStyle(PalmyTheme.fg)
                        Text("Download the voice model in Settings to transcribe without internet.")
                            .font(PalmyFont.body)
                            .foregroundStyle(PalmyTheme.fgMuted)
                    }
                }
            case .find:
                EmptyView()
            case .reminders:
                VStack(alignment: .leading, spacing: 4) {
                    Text("How Palmy reads your things")
                        .font(PalmyFont.headline)
                        .foregroundStyle(PalmyTheme.fg)
                        .accessibilityAddTraits(.isHeader)
                    Text("Palmy reads text on your iPhone first. AI processing can send text or photos, and online transcription sends audio. Palmy Cloud syncs your items after sign-in. On Free, cloud files expire after 7 days; on-device copies stay.")
                        .font(PalmyFont.body)
                        .foregroundStyle(PalmyTheme.fgMuted)
                        .accessibilityIdentifier("onboardingDisclosure")
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var capturePreview: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Capture")
                    .font(PalmyFont.headline)
                Spacer()
                Text("Save")
                    .font(PalmyFont.callout)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                    .background(PalmyTheme.bg, in: Capsule())
            }
            Text("Pick up my passport on Friday.")
                .font(PalmyFont.body)
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(PalmyTheme.bg, in: RoundedRectangle(cornerRadius: PalmyTheme.Radius.card))
            HStack(spacing: 16) {
                PalmyIcon(.camera, size: 22)
                PalmyIcon(.photos, size: 22)
                PalmyIcon(.documentAdd, size: 22)
                Spacer(minLength: 8)
                PalmyIcon(.mic, size: 22, tint: PalmyTheme.onAccent)
                    .frame(width: 44, height: 44)
                    .background(PalmyTheme.accent, in: Circle())
            }
        }
        .foregroundStyle(PalmyTheme.fg)
        .padding(16)
        .palmyCard(radius: PalmyTheme.Radius.sheet)
    }

    private var findPreview: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Ask Palmy")
                .font(PalmyFont.headline)
            UserBubble {
                Text("What did we decide about the launch?")
            }
            PalmyBubble(mascotState: .reading) {
                Text("Send the draft by Friday.")
                    .font(PalmyFont.body)
                HStack(spacing: 8) {
                    PalmyIcon(.soundwave, size: 18, tint: PalmyTheme.fgMuted)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Launch planning")
                            .font(PalmyFont.callout)
                        Text("Transcript")
                            .font(PalmyFont.footnote)
                            .foregroundStyle(PalmyTheme.fgMuted)
                    }
                    Spacer(minLength: 0)
                }
                .padding(8)
                .palmyCard()
            }
        }
        .foregroundStyle(PalmyTheme.fg)
        .padding(16)
        .palmyCard(radius: PalmyTheme.Radius.sheet)
    }

    private var reminderPreview: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("This week")
                .font(PalmyFont.headline)
            reminderRow("Electricity bill", date: "Tomorrow", icon: .bills)
            Divider().overlay(PalmyTheme.border)
            reminderRow("Flight check-in", date: "Friday", icon: .travel)
        }
        .foregroundStyle(PalmyTheme.fg)
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .palmyCard(radius: PalmyTheme.Radius.sheet)
    }

    private func reminderRow(_ title: LocalizedStringKey, date: LocalizedStringKey,
                             icon: PalmyIconName) -> some View {
        HStack(spacing: 12) {
            PalmyIcon(icon, size: 22, tint: PalmyTheme.fgMuted)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(PalmyFont.callout)
                Text(date)
                    .font(PalmyFont.footnote)
                    .foregroundStyle(PalmyTheme.fgMuted)
            }
        }
    }

    private var footer: some View {
        VStack(spacing: 8) {
            HStack(spacing: 4) {
                ForEach(Page.allCases, id: \.self) { item in
                    Capsule()
                        .fill(item == page ? PalmyTheme.fg : PalmyTheme.fgMuted.opacity(0.7))
                        .frame(width: item == page ? 20 : 8, height: 4)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Step \(page.rawValue + 1) of \(Page.allCases.count)")
            .padding(.bottom, 4)
            Button {
                if let next = Page(rawValue: page.rawValue + 1) {
                    page = next
                } else {
                    requestingNotifications = true
                    Task {
                        _ = try? await UNUserNotificationCenter.current()
                            .requestAuthorization(options: [.alert, .sound, .badge])
                        onFinish()
                    }
                }
            } label: {
                Text(page.primaryTitle)
                    .font(PalmyFont.headline)
                    .foregroundStyle(PalmyTheme.onAccent)
                    .multilineTextAlignment(.center)
                    .padding(.vertical, 12)
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .background(PalmyTheme.accent, in: RoundedRectangle(cornerRadius: PalmyTheme.Radius.card))
            }
            .buttonStyle(OnboardingPressStyle())
            .accessibilityIdentifier("onboardingPrimary")
            if page == .reminders {
                Button(action: onFinish) {
                    Text("Not now")
                        .font(PalmyFont.callout)
                        .foregroundStyle(PalmyTheme.fg)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(OnboardingPressStyle())
                .accessibilityIdentifier("onboardingSecondary")
            }
        }
        .disabled(requestingNotifications)
    }

    private enum Page: Int, CaseIterable {
        case capture, find, reminders

        var title: LocalizedStringKey {
            switch self {
            case .capture: "Save it while it’s fresh"
            case .find: "Find the details later"
            case .reminders: "Stay ahead of due dates"
            }
        }

        var description: LocalizedStringKey {
            switch self {
            case .capture: "Speak in English or Vietnamese, scan a document, or start a new note right from Library."
            case .find: "Notetaker turns meetings into transcripts and summaries. Search Library or ask Palmy about what you saved."
            case .reminders: "See what’s due on Home and choose when you want to be reminded."
            }
        }

        var primaryTitle: LocalizedStringKey {
            self == .reminders ? "Allow notifications" : "Continue"
        }
    }
}

private struct OnboardingPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.75 : 1)
    }
}
