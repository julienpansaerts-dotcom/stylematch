import Foundation

/// Événements poussés en temps réel par le serveur (WebSocket / Realtime).
enum MarketplaceEvent: Sendable {
    /// Une pièce unique vient d'être vendue. Elle doit disparaître de la pile
    /// et du panier de tous les autres utilisateurs.
    case garmentSold(id: String, title: String, byCurrentUser: Bool)
    /// Le nombre de paniers contenant la pièce a changé (indicateur HOT).
    case cartCountChanged(id: String, count: Int)
    /// Le statut d'une pièce a changé (réservée, de nouveau disponible, vendue,
    /// retirée…) : met à jour la pile, le panier et l'onglet Boutique en direct.
    case garmentStatusChanged(id: String, status: GarmentStatus)
    /// La boutique a modifié ses réglages (seuil HOT).
    case settingsChanged(ShopSettings)
    /// Le statut de livraison d'une de mes commandes a changé.
    case orderUpdated(Order)
}

struct CheckoutDetails: Sendable {
    let buyerName: String
    let address: ShippingAddress
    let deliveryMethod: DeliveryMethod
    let relayPoint: String
    /// Moyen de paiement du mode démo. `nil` avec Stripe (saisi dans la feuille Stripe).
    let payment: PaymentMethod?
}

struct PurchaseResult: Sendable {
    /// Commande créée pour les pièces effectivement achetées (nil si aucune).
    let order: Order?
    /// Pièces vendues à quelqu'un d'autre avant la validation du paiement.
    let unavailable: [Garment]
}

/// Paiement préparé : pièces réservées et montant exact.
struct PaymentPreparation: Sendable {
    /// Référence Stripe du paiement (session Checkout). `nil` en mode démo.
    let paymentReference: String?
    /// Page de paiement Stripe à ouvrir. `nil` = paiement simulé (mode démo).
    let checkoutURL: URL?
    let reservedIDs: [String]
    let unavailable: [Garment]
    let totalCents: Int
}

/// Historique des swipes de l'utilisateur (synchronisé entre ses appareils).
struct SwipeHistory: Sendable {
    var passed: [String] = []
    var liked: Set<String> = []
}

/// Photo d'une fiche en cours d'édition : déjà en ligne ou nouvelle.
struct DraftPhoto: Identifiable, Hashable, Sendable {
    enum Content: Hashable, Sendable {
        /// Photo déjà enregistrée (en ligne, ou visuel du mode démo).
        case existing(PhotoSource)
        /// Nouvelle photo (JPEG) à envoyer.
        case local(Data)
    }

    let id: UUID
    var content: Content

    init(_ content: Content) {
        id = UUID()
        self.content = content
    }
}

/// Enregistrement d'une fiche : brouillon invisible ou publication.
enum GarmentSaveMode: Sendable {
    /// Brouillon (fiche nouvelle ou déjà brouillon) : rien n'est obligatoire.
    case draft
    /// Publie un brouillon / une nouvelle fiche, ou enregistre une pièce en ligne
    /// (son statut ne change pas) : tous les contrôles s'appliquent.
    case publish
}

/// Fiche d'une pièce en cours de création / modification par la boutique.
///
/// Les caractéristiques n'ont PAS de valeur par défaut : la boutique doit les
/// choisir volontairement (SM-033).
struct GarmentDraft: Sendable {
    /// Nombre minimum de photos pour publier (face + dos au minimum).
    static let minPhotos = 2
    static let maxPhotos = 8

    var id: String?
    /// Statut actuel (nil = nouvelle fiche).
    var status: GarmentStatus?
    var title = ""
    var brand = ""
    var summary = ""
    var details = ""
    var measurements = ""
    var size: String?
    var gender: Gender?
    var category: GarmentCategory?
    var condition: GarmentCondition?
    var color: GarmentColor?
    var priceEuros = ""
    /// Photos dans l'ordre d'affichage : la première est celle de la carte.
    var photos: [DraftPhoto] = []

    var priceCents: Int? {
        let normalized = priceEuros.replacingOccurrences(of: ",", with: ".").trimmed
        guard let value = Double(normalized), value > 0, value < 100_000 else { return nil }
        return Int((value * 100).rounded())
    }

    /// Message d'erreur du prix (nil si vide ou correct).
    var priceError: String? {
        guard !priceEuros.trimmed.isEmpty, priceCents == nil else { return nil }
        return "Prix invalide : saisis un montant entre 0,01 € et 99 999 €."
    }

    var photoCount: Int { photos.count }

    /// Nouvelle fiche ou brouillon : peut être enregistrée sans être publiée.
    var canSaveAsDraft: Bool { status == nil || status == .draft }

    /// Pièce vendue : fiche verrouillée (SM-031).
    var isLocked: Bool { status == .sold }

    /// Ce qui manque pour publier, dans l'ordre du formulaire.
    var missingForPublish: [GarmentField] {
        var missing: [GarmentField] = []
        if photos.count < GarmentDraft.minPhotos { missing.append(.photos) }
        if title.trimmed.isEmpty { missing.append(.title) }
        if summary.trimmed.isEmpty { missing.append(.summary) }
        if priceCents == nil { missing.append(.price) }
        if category == nil { missing.append(.category) }
        if size == nil { missing.append(.size) }
        if gender == nil { missing.append(.gender) }
        if condition == nil { missing.append(.condition) }
        if color == nil { missing.append(.color) }
        return missing
    }

    var isValid: Bool { missingForPublish.isEmpty }

    /// Un brouillon demande au moins un titre ou une photo (sinon rien à garder).
    var isWorthSavingAsDraft: Bool {
        !title.trimmed.isEmpty || !photos.isEmpty
    }

    init() {}

    init(garment: Garment) {
        id = garment.id
        status = garment.status
        title = garment.title
        brand = garment.brand
        summary = garment.summary
        details = garment.details
        measurements = garment.measurements ?? ""
        let missing = garment.missingFields
        size = missing.contains(.size) ? nil : garment.size
        gender = missing.contains(.gender) ? nil : garment.gender
        category = missing.contains(.category) ? nil : garment.category
        condition = missing.contains(.condition) ? nil : garment.condition
        color = missing.contains(.color) ? nil : garment.color
        if !missing.contains(.price) {
            priceEuros = String(format: "%.2f", Double(garment.priceCents) / 100).replacingOccurrences(of: ".", with: ",")
        }
        photos = garment.photos.map { DraftPhoto(.existing($0)) }
    }

    /// Nouvelle fiche (brouillon) reprenant une pièce vendue, pour la remettre
    /// en vente sans toucher à l'historique de la commande (SM-031).
    static func relisting(_ garment: Garment) -> GarmentDraft {
        var draft = GarmentDraft(garment: garment)
        draft.id = nil
        draft.status = nil
        return draft
    }

    // MARK: Réorganisation des photos (SM-034)

    mutating func makeMain(_ photoID: UUID) {
        guard let index = photos.firstIndex(where: { $0.id == photoID }), index > 0 else { return }
        photos.insert(photos.remove(at: index), at: 0)
    }

    mutating func move(_ photoID: UUID, by offset: Int) {
        guard let index = photos.firstIndex(where: { $0.id == photoID }) else { return }
        let target = index + offset
        guard photos.indices.contains(target) else { return }
        photos.swapAt(index, target)
    }

    mutating func remove(_ photoID: UUID) {
        photos.removeAll { $0.id == photoID }
    }

    mutating func replace(_ photoID: UUID, with data: Data) {
        guard let index = photos.firstIndex(where: { $0.id == photoID }) else { return }
        photos[index].content = .local(data)
    }
}

enum MarketplaceError: LocalizedError, Equatable {
    case notFound
    case alreadySold
    case paymentDeclined
    case network
    case notSignedIn
    case notAllowed
    /// Paiement reçu mais commande pas encore confirmée par le serveur.
    case paymentPending
    /// Code de double authentification requis.
    case mfaRequired
    case server(String)

    var errorDescription: String? {
        switch self {
        case .notFound: return "Ce vêtement n'existe plus."
        case .alreadySold: return "Trop tard, cette pièce unique vient d'être vendue."
        case .paymentDeclined: return "Le paiement a été refusé."
        case .network: return "Connexion impossible. Vérifie ton réseau."
        case .notSignedIn: return "Connecte-toi pour continuer."
        case .notAllowed: return "Action réservée à la boutique."
        case .paymentPending:
            return "Paiement reçu ! Ta commande apparaîtra dans « Mes commandes » dans quelques instants."
        case .mfaRequired: return "Saisis le code de ton application d'authentification pour continuer."
        case .server(let message): return message
        }
    }
}

/// Contrat entre l'application et le backend.
///
/// - `MockMarketplaceService` : mode démo, en mémoire.
/// - `SupabaseMarketplaceService` : vrai serveur (Supabase + Stripe).
protocol MarketplaceService: Sendable {
    /// `true` si le paiement passe par la feuille Stripe (sinon : paiement simulé).
    var usesExternalPaymentSheet: Bool { get }

    // MARK: Catalogue & swipe
    /// Pièces disponibles correspondant aux filtres, hors `excluding`.
    func feed(filters: FeedFilters, excluding: Set<String>, limit: Int) async throws -> [Garment]
    func garments(ids: [String]) async throws -> [Garment]
    func swipeHistory() async throws -> SwipeHistory
    func recordSwipe(_ garmentID: String, direction: SwipeDirection) async throws
    /// Oublie des swipes (annulation, « revoir les passés »).
    func forgetSwipes(_ garmentIDs: [String]) async throws

    // MARK: Panier
    func cart() async throws -> [Garment]
    func addToCart(_ garmentID: String) async throws -> Garment
    func removeFromCart(_ garmentID: String) async throws

    // MARK: Paiement
    /// Devis (frais de livraison, protection acheteur, total) calculé par le serveur.
    func quote(_ garmentIDs: [String]) async throws -> PriceQuote
    /// Réserve les pièces et prépare le paiement du montant exact.
    func preparePayment(_ garmentIDs: [String], details: CheckoutDetails) async throws -> PaymentPreparation
    /// Après paiement : attend la commande créée par le serveur.
    func completePayment(_ preparation: PaymentPreparation, details: CheckoutDetails) async throws -> PurchaseResult
    /// La commande de ce paiement a-t-elle été créée par le serveur ?
    func isPaymentCompleted(_ preparation: PaymentPreparation) async -> Bool
    /// Paiement abandonné : libère les pièces réservées.
    func cancelPayment(_ preparation: PaymentPreparation) async

    // MARK: Compte
    func orders() async throws -> [Order]
    func loadProfile() async throws -> UserProfile?
    func saveProfile(_ profile: UserProfile) async throws

    /// Flux d'événements temps réel.
    func events() async -> AsyncStream<MarketplaceEvent>

    // MARK: Réglages de la boutique
    func shopSettings() async throws -> ShopSettings
    func saveShopSettings(_ settings: ShopSettings) async throws

    // MARK: Boutique (administration)
    func adminCatalogue() async throws -> [Garment]
    func saveGarment(_ draft: GarmentDraft, mode: GarmentSaveMode) async throws -> Garment
    func setGarmentWithdrawn(_ garmentID: String, withdrawn: Bool) async throws
    func adminOrders() async throws -> [Order]
    func updateOrder(_ orderID: String, status: OrderStatus, trackingNumber: String?) async throws -> Order
}
