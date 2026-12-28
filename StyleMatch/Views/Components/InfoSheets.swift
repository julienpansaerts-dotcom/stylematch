import SwiftUI

// Explications courtes, ouvertes depuis un bouton « i » (SM-009, SM-016).

/// Que veut dire « HOT » ? (SM-009)
struct HotExplanationView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    HStack {
                        Spacer()
                        HotBadge().scaleEffect(1.6).padding(.vertical, 18)
                        Spacer()
                    }
                    Text("Une pièce devient **HOT** quand au moins **\(store.settings.hotThreshold) personnes** l'ont ajoutée à leur panier.")
                    Text("Chaque vêtement est une **pièce unique** : le premier qui paie l'emporte. Dès qu'elle est achetée, elle disparaît automatiquement du panier de tous les autres.")
                    Text("Le compteur affiché sur la carte montre combien de personnes l'ont en ce moment dans leur panier. Il se met à jour en direct.")
                    Label("Mettre une pièce dans ton panier ne la réserve pas. Seul le paiement la bloque, pendant 35 minutes au maximum.", systemImage: "info.circle.fill")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .padding(24)
            }
            .navigationTitle("C'est quoi HOT ?")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("OK") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

/// Explication de la protection acheteur et des frais (SM-016).
///
/// Les montants viennent du devis du serveur (aucun tarif codé dans l'app) :
/// ce sont exactement ceux qui seront facturés pour ces pièces.
struct FeesExplanationView: View {
    @Environment(\.dismiss) private var dismiss
    /// Devis des pièces concernées (nil pendant le chargement).
    let quote: PriceQuote?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("Le prix affiché sur chaque pièce est le prix de l'article. Deux montants s'ajoutent au moment de payer. Ils sont toujours affichés avant le paiement, et une seule fois pour tout le panier.")
                }
                Section("Livraison") {
                    ForEach(DeliveryMethod.allCases) { method in
                        LabeledContent("\(method.label) (\(method.carrier))", value: amount(quote?.shippingCents[method]))
                    }
                    Text("Une seule livraison pour tout le panier, quel que soit le nombre de pièces.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Section("Protection acheteur") {
                    LabeledContent("Pour ces pièces", value: amount(quote?.serviceFeeCents))
                    Text("Calculée selon le prix des articles. Elle couvre le paiement sécurisé par Stripe, le suivi de ta commande et l'assistance de la boutique en cas de problème avec ta commande.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Section {
                    Label("Tes droits légaux restent gratuits : droit de rétractation de 14 jours et garantie de conformité s'appliquent à chaque achat, avec ou sans ces frais.", systemImage: "checkmark.shield.fill")
                        .font(.footnote)
                }
            }
            .navigationTitle("Frais et protection")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("OK") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func amount(_ cents: Int?) -> String {
        cents.map(Money.format) ?? "…"
    }
}

/// Bandeau « en cours d'achat par quelqu'un d'autre » (T01 / T02).
struct ReservedBanner: View {
    var compact = false

    var body: some View {
        Label(
            compact ? "En cours d'achat" : "Quelqu'un est en train de l'acheter. Elle revient si son paiement n'aboutit pas.",
            systemImage: "hourglass"
        )
        .font(compact ? .caption.weight(.bold) : .subheadline.weight(.semibold))
        .foregroundStyle(Theme.ink)
        .padding(.horizontal, compact ? 8 : 12)
        .padding(.vertical, compact ? 4 : 8)
        .background(Theme.hotYellow, in: Capsule())
        .overlay(Capsule().strokeBorder(Theme.ink, lineWidth: 2))
    }
}

/// Petit bouton « i » qui ouvre une explication.
struct InfoButton<Content: View>: View {
    let label: String
    @ViewBuilder let content: () -> Content
    @State private var isPresented = false

    var body: some View {
        Button {
            isPresented = true
        } label: {
            Image(systemName: "info.circle")
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(label)
        .sheet(isPresented: $isPresented, content: content)
    }
}
