import MessageUI
import PalmyCore
import UIKit

@MainActor
enum EmailLauncher {
    private static let delegate = MailDelegate()

    static func open(_ draft: EmailDraft, asHTML: Bool = false) async {
        if let presenter = SharePresenter.activeViewController,
           MFMailComposeViewController.canSendMail() {
            let composer = MFMailComposeViewController()
            composer.mailComposeDelegate = delegate
            composer.setSubject(draft.subject)
            composer.setMessageBody(asHTML ? draft.htmlBody : draft.body, isHTML: asHTML)
            presenter.present(composer, animated: true)
            return
        }

        let app = UIApplication.shared
        for mailApp in EmailDraft.MailApp.allCases {
            guard let url = mailApp.composeURL(for: draft), app.canOpenURL(url) else { continue }
            if await app.open(url) { return }
        }
        await SharePresenter.present(items: [draft.shareText])
    }

    private final class MailDelegate: NSObject, MFMailComposeViewControllerDelegate {
        func mailComposeController(_ controller: MFMailComposeViewController,
                                   didFinishWith result: MFMailComposeResult, error: Error?) {
            Task { @MainActor in controller.dismiss(animated: true) }
        }
    }
}
