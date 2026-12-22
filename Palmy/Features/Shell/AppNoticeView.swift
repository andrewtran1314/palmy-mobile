import SwiftUI
import PalmyCore

struct HomeNoticeSlot: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.locale) private var locale
    @AppStorage("palmy.dismissedAnnouncements") private var dismissedAnnouncements = ""
    @AppStorage("palmy.dismissedUpdateVersion") private var dismissedVersion = ""

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            if let note = env.appConfiguration?.announcement, note.isActive(at: context.date),
               !dismissedAnnouncements.split(separator: ",").contains(Substring(note.id)) {
                card(icon: note.severity == .maintenance ? .settings : .bell,
                     title: note.title.text(locale: locale), detail: note.body.text(locale: locale),
                     action: note.ctaLabel?.text(locale: locale), url: note.link) {
                    dismissedAnnouncements += (dismissedAnnouncements.isEmpty ? "" : ",") + note.id
                }
                .id(note.id)
            } else if let update = env.appConfiguration?.availableUpdate(current: env.appVersion),
                      dismissedVersion != update.version.canonical {
                card(icon: .import, title: String(localized: "Palmy update available"),
                     detail: String(localized: "Get the latest improvements from the App Store."),
                     action: String(localized: "Update"), url: update.url) {
                    dismissedVersion = update.version.canonical
                }
                .id(update.version.canonical)
            }
        }
    }

    private func card(icon: PalmyIconName, title: String, detail: String,
                      action: String?, url: URL?, dismiss: @escaping () -> Void) -> some View {
        HStack(alignment: .top, spacing: PalmyTheme.Spacing.sm) {
            PalmyIcon(icon, size: 20)
                .foregroundStyle(PalmyTheme.fgMuted)
                .padding(.top, 3)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(PalmyFont.headline)
                    .foregroundStyle(PalmyTheme.fg)
                    .accessibilityAddTraits(.isHeader)
                Text(detail)
                    .font(PalmyFont.body)
                    .foregroundStyle(PalmyTheme.fgMuted)
                if let url, let action {
                    Link(action, destination: url)
                        .font(PalmyFont.body.weight(.semibold))
                        .foregroundStyle(PalmyTheme.fg)
                        .frame(minWidth: 44, minHeight: 44, alignment: .leading)
                        .buttonStyle(.borderless)
                        .accessibilityIdentifier("homeNoticeLink")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button(action: dismiss) {
                PalmyIcon(.close, size: 16)
                    .foregroundStyle(PalmyTheme.fgMuted)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .padding(.trailing, -8)
            .padding(.top, -8)
            .accessibilityLabel("Dismiss notice")
            .accessibilityIdentifier("homeNoticeDismiss")
        }
        .padding(12)
        .background(PalmyTheme.surface, in: RoundedRectangle(cornerRadius: PalmyTheme.Radius.card))
        .overlay(RoundedRectangle(cornerRadius: PalmyTheme.Radius.card)
            .strokeBorder(PalmyTheme.border, lineWidth: 0.5).allowsHitTesting(false))
        .padding(.top, PalmyTheme.Spacing.md)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("homeNotice")
    }
}

struct RequiredUpdateView: View {
    let url: URL

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: PalmyTheme.Spacing.md) {
                PalmyMascot(state: .idle, size: 64)
                    .padding(.bottom, PalmyTheme.Spacing.md)
                    .accessibilityHidden(true)
                Text("Update Palmy to continue")
                    .font(PalmyFont.bvp(PalmyFont.BVP.bold, size: 32, relativeTo: .largeTitle))
                    .foregroundStyle(PalmyTheme.fg)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("requiredUpdateTitle")
                Text("This version is no longer supported. Install the latest version to keep using Palmy. Your notes and recordings stay on this device.")
                    .font(PalmyFont.body)
                    .foregroundStyle(PalmyTheme.fgMuted)
            }
            .frame(maxWidth: 480, alignment: .leading)
            .padding(.horizontal, 24)
            .padding(.vertical, 48)
            .frame(maxWidth: .infinity)
        }
        .safeAreaInset(edge: .bottom) {
            Link(destination: url) {
                Text("Update on App Store")
                    .font(PalmyFont.headline)
                    .foregroundStyle(PalmyTheme.onAccent)
                    .padding(12)
                    .frame(maxWidth: 480, minHeight: 52)
                    .background(PalmyTheme.accent, in: RoundedRectangle(cornerRadius: PalmyTheme.Radius.card))
            }
            .buttonStyle(.borderless)
            .padding(.horizontal, 24)
            .padding(.vertical, 12)
            .accessibilityIdentifier("requiredUpdateLink")
        }
    }
}
