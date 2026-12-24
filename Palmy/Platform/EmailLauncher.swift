import MessageUI
import PalmyCore
import UIKit

@MainActor
enum EmailLauncher {
    private static let delegate = MailDelegate()

    /// Mail clients that can take the draft: the system composer (or
    /// `mailto:` when the user picked another default app) plus installed
    /// clients detected via their URL schemes (Info.plist queries).
    static func targets(for draft: EmailDraft) -> [EmailDraft.MailApp] {
        let ui = UIApplication.shared
        return EmailDraft.MailApp.allCases.filter { app in
            guard let url = app.composeURL(for: draft) else { return false }
            return app == .system
                ? MFMailComposeViewController.canSendMail() || ui.canOpenURL(url)
                : ui.canOpenURL(url)
        }
    }

    static func label(for app: EmailDraft.MailApp) -> String {
        switch app {
        case .system:
            MFMailComposeViewController.canSendMail()
                ? String(localized: "Mail") : String(localized: "Default mail app")
        case .gmail: "Gmail"
        case .outlook: "Outlook"
        case .spark: "Spark"
        }
    }

    /// Hands the draft to a mail client. With more than one client
    /// available, asks which to use before navigating; with none, falls
    /// back to the share sheet so the text isn't lost.
    static func open(_ draft: EmailDraft, asHTML: Bool = false) async {
        let targets = targets(for: draft)
        guard let presenter = SharePresenter.activeViewController, !targets.isEmpty else {
            if let app = targets.first, let url = app.composeURL(for: draft),
               await UIApplication.shared.open(url) { return }
            await SharePresenter.present(items: [draft.shareText])
            return
        }
        if targets.count == 1 {
            await open(draft, in: targets[0], asHTML: asHTML)
            return
        }
        let picker = UIAlertController(title: String(localized: "Choose a mail app"),
                                       message: nil, preferredStyle: .actionSheet)
        for app in targets {
            picker.addAction(UIAlertAction(title: label(for: app), style: .default) { _ in
                Task { await open(draft, in: app, asHTML: asHTML) }
            })
        }
        picker.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
        if let popover = picker.popoverPresentationController {
            popover.sourceView = presenter.view
            popover.sourceRect = CGRect(x: presenter.view.bounds.midX,
                                        y: presenter.view.bounds.maxY, width: 0, height: 0)
            popover.permittedArrowDirections = []
        }
        presenter.present(picker, animated: true)
    }

    static func open(_ draft: EmailDraft, in app: EmailDraft.MailApp, asHTML: Bool = false) async {
        if app == .system, let presenter = SharePresenter.activeViewController,
           MFMailComposeViewController.canSendMail() {
            let composer = MFMailComposeViewController()
            composer.mailComposeDelegate = delegate
            composer.setSubject(draft.subject)
            composer.setMessageBody(asHTML ? draft.htmlBody : draft.body, isHTML: asHTML)
            presenter.present(composer, animated: true)
            return
        }
        if let url = app.composeURL(for: draft), await UIApplication.shared.open(url) { return }
        await SharePresenter.present(items: [draft.shareText])
    }

    private final class MailDelegate: NSObject, MFMailComposeViewControllerDelegate {
        func mailComposeController(_ controller: MFMailComposeViewController,
                                   didFinishWith result: MFMailComposeResult, error: Error?) {
            Task { @MainActor in controller.dismiss(animated: true) }
        }
    }
}
