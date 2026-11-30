import Foundation
import Testing
import UIKit

/// La feuille de paiement Stripe plante si ses icônes sont introuvables
/// (image de taille 0 → contrainte de mise en page infinie). On vérifie
/// qu'elles se chargent comme le fait Stripe : `UIImage(named:in:)` sur le
/// bundle de ressources SPM « Stripe_StripePaymentSheet.bundle ».
@Suite("Ressources Stripe")
struct StripeResourcesTests {
    private func bundle(_ name: String) -> Bundle? {
        let candidates = [Bundle.main.resourceURL, Bundle.main.bundleURL]
        for base in candidates.compactMap({ $0 }) {
            if let bundle = Bundle(url: base.appendingPathComponent("\(name).bundle")) { return bundle }
        }
        return nil
    }

    @Test("Le bundle de ressources de la feuille de paiement est présent")
    func paymentSheetBundleExists() {
        #expect(bundle("Stripe_StripePaymentSheet") != nil)
    }

    @Test("L'icône « carte » de Stripe se charge avec une taille non nulle")
    func cardIconLoads() throws {
        let stripeBundle = try #require(bundle("Stripe_StripePaymentSheet"))
        let image = try #require(UIImage(named: "icon-pm-card", in: stripeBundle, compatibleWith: nil))
        #expect(image.size.width > 0)
        #expect(image.size.height > 0)
    }
}
