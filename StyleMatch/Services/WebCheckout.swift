import SafariServices
import SwiftUI
import UIKit

/// Paiement sur la page hébergée de Stripe (Stripe Checkout : carte bancaire,
/// Apple Pay), ouverte dans une fenêtre Safari intégrée à l'app.
///
/// Pendant que la page est ouverte, l'app vérifie régulièrement si la commande
/// a été confirmée par le serveur (webhook Stripe) et ferme la fenêtre d'elle-même.
@MainActor
enum WebCheckout {
    enum Result {
        case completed
        case canceled
        case failed(String)
    }

    /// Durée maximale d'attente (la session Stripe expire au bout de 31 minutes).
    private static let maximumWait: Duration = .seconds(35 * 60)

    static func present(_ url: URL, isCompleted: @escaping () async -> Bool) async -> Result {
        guard let presenter = topViewController() else {
            return .failed("Impossible d'ouvrir la page de paiement. Réessaie.")
        }

        let safari = SFSafariViewController(url: url)
        safari.dismissButtonStyle = .cancel
        safari.preferredControlTintColor = UIColor(Theme.accent)
        safari.modalPresentationStyle = .pageSheet
        let observer = DismissObserver()
        safari.delegate = observer
        presenter.present(safari, animated: true)

        let clock = ContinuousClock()
        let deadline = clock.now + maximumWait
        while clock.now < deadline {
            try? await Task.sleep(for: .seconds(2))
            if await isCompleted() {
                if !observer.didFinish {
                    safari.dismiss(animated: true)
                }
                return .completed
            }
            if observer.didFinish {
                // Fenêtre fermée par l'utilisateur : dernier contrôle (paiement
                // validé juste avant la fermeture).
                try? await Task.sleep(for: .seconds(2))
                return await isCompleted() ? .completed : .canceled
            }
        }
        if !observer.didFinish { safari.dismiss(animated: true) }
        return .canceled
    }

    /// Contrôleur affiché au premier plan (la feuille de paiement de l'app).
    static func topViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        let window = scene?.windows.first { $0.isKeyWindow } ?? scene?.windows.first
        var top = window?.rootViewController
        while let presented = top?.presentedViewController, !presented.isBeingDismissed {
            top = presented
        }
        return top
    }

    private final class DismissObserver: NSObject, SFSafariViewControllerDelegate {
        private(set) var didFinish = false

        func safariViewControllerDidFinish(_ controller: SFSafariViewController) {
            didFinish = true
        }
    }
}
