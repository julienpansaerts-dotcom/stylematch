import StripePaymentSheet
import SwiftUI
import UIKit

/// Feuille de paiement native de Stripe (carte bancaire + Apple Pay).
/// Le numéro de carte ne passe jamais par l'app ni par nos serveurs.
enum StripeCheckout {
    @MainActor
    static func makeSheet(clientSecret: String, profile: UserProfile) -> PaymentSheet {
        STPAPIClient.shared.publishableKey = AppConfig.stripePublishableKey

        var configuration = PaymentSheet.Configuration()
        configuration.merchantDisplayName = "StyleMatch"
        configuration.allowsDelayedPaymentMethods = false
        // Pas de Link (service de paiement enregistré de Stripe) : ses onglets
        // « Banque » / « Link » n'ont pas d'icône dans stripe-ios 26.14 (image de
        // taille 0) et faisaient planter la feuille de paiement. Carte et
        // Apple Pay restent disponibles.
        configuration.link.display = .never
        if !AppConfig.applePayMerchantID.isEmpty {
            configuration.applePay = .init(merchantId: AppConfig.applePayMerchantID, merchantCountryCode: "FR")
        }
        configuration.defaultBillingDetails.name = profile.fullName
        configuration.defaultBillingDetails.email = profile.email
        configuration.primaryButtonLabel = "Payer"

        var appearance = PaymentSheet.Appearance()
        appearance.colors.primary = UIColor(Theme.accent)
        appearance.cornerRadius = 14
        configuration.appearance = appearance

        return PaymentSheet(paymentIntentClientSecret: clientSecret, configuration: configuration)
    }

    /// Présente la feuille par-dessus l'écran affiché et attend le résultat.
    ///
    /// On n'utilise pas le modificateur SwiftUI `.paymentSheet(isPresented:)` :
    /// il ne s'ouvre que si `isPresented` passe de false à true APRÈS la création
    /// de la vue, ce qui n'arrive pas quand la feuille est créée au même moment
    /// (la feuille ne s'ouvrait jamais et l'app restait sur « Paiement en cours »).
    @MainActor
    static func present(_ sheet: PaymentSheet) async -> PaymentSheetResult {
        guard let presenter = topViewController() else {
            return .failed(error: MarketplaceError.server("Impossible d'afficher la page de paiement. Réessaie."))
        }
        return await sheet.present(from: presenter)
    }

    @MainActor
    private static func topViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        let window = scene?.windows.first { $0.isKeyWindow } ?? scene?.windows.first
        var top = window?.rootViewController
        while let presented = top?.presentedViewController, !presented.isBeingDismissed {
            top = presented
        }
        return top
    }
}
