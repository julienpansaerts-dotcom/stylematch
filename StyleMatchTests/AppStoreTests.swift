import Foundation
import Testing
@testable import StyleMatch

@MainActor
@Suite("AppStore")
struct AppStoreTests {

    // MARK: Bug 1 — annuler un swipe à droite

    @Test("Annuler un swipe à droite pendant l'envoi laisse le panier serveur vide")
    func undoWhileAddIsInFlight() async throws {
        let base = MockMarketplaceService.instant()
        // L'ajout est lent, le retrait instantané : sans mise en ordre,
        // le retrait arriverait avant l'ajout.
        let service = DelayedService(base: base, addDelay: 300, removeDelay: 0)
        let store = AppStore(service: service, persistence: .ephemeral())
        await store.start()
        let garment = try #require(store.deck.first)
        let initialCount = garment.cartCount

        store.swipe(garment, .right)
        try await Task.sleep(for: .milliseconds(50)) // l'ajout est parti
        store.undoLastSwipe()
        await store.waitForPendingCartOperations()

        #expect(try await base.cart().isEmpty)
        let serverGarment = try #require(try await base.garments(ids: [garment.id]).first)
        #expect(serverGarment.cartCount == initialCount)
        #expect(store.cart.isEmpty)
        #expect(store.deck.first?.id == garment.id)
    }

    @Test("Annuler immédiatement un swipe à droite n'envoie rien au serveur")
    func undoBeforeAddIsSent() async throws {
        let base = MockMarketplaceService.instant()
        let store = AppStore(service: DelayedService(base: base, addDelay: 200), persistence: .ephemeral())
        await store.start()
        let garment = try #require(store.deck.first)

        store.swipe(garment, .right)
        store.undoLastSwipe()
        await store.waitForPendingCartOperations()

        #expect(try await base.cart().isEmpty)
        let serverGarment = try #require(try await base.garments(ids: [garment.id]).first)
        #expect(serverGarment.cartCount == garment.cartCount)
    }

    // MARK: Bug 2 — filtres ignorés

    @Test("Un complément de pile lancé avant un changement de filtres est ignoré")
    func staleRefillIsDiscarded() async throws {
        let base = MockMarketplaceService.instant()
        // 1er appel : chargement initial · 2e : complément lent · 3e : nouveaux filtres.
        let service = DelayedService(base: base, feedDelays: [0, 400, 0])
        let store = AppStore(service: service, persistence: .ephemeral())
        await store.start()

        while store.deck.count >= 5, let top = store.deck.first {
            store.swipe(top, .left) // déclenche le complément quand il reste < 5 cartes
        }

        var shoesOnly = FeedFilters()
        shoesOnly.categories = [.shoes]
        await store.apply(shoesOnly)
        try await Task.sleep(for: .milliseconds(600)) // laisse l'ancien complément arriver

        #expect(!store.deck.isEmpty)
        #expect(store.deck.allSatisfy { $0.category == .shoes })
        #expect(!store.isLoadingDeck)
    }

    // MARK: Compte

    @Test("Sans compte, swiper à droite remet la carte et demande la connexion")
    func signedOutRightSwipe() async throws {
        let base = MockMarketplaceService.instant()
        let store = AppStore(service: base, auth: DemoAuthProvider(signedIn: false), persistence: .ephemeral())
        await store.start()
        let garment = try #require(store.deck.first)

        store.swipe(garment, .right)
        await store.waitForPendingCartOperations()

        #expect(store.showSignIn)
        #expect(store.deck.first?.id == garment.id)
        #expect(store.cart.isEmpty)
        #expect(try await base.cart().isEmpty)

        // Passer reste possible sans compte.
        store.swipe(garment, .left)
        #expect(store.passedCount == 1)
    }

    @Test("Les swipes sont enregistrés sur le serveur pour ne jamais remontrer une pièce likée")
    func swipesAreSynced() async throws {
        let base = MockMarketplaceService.instant()
        let store = AppStore(service: base, persistence: .ephemeral())
        await store.start()
        let passed = store.deck[0]
        let liked = store.deck[1]

        store.swipe(passed, .left)
        store.swipe(liked, .right)
        await store.waitForPendingCartOperations()

        let history = try await base.swipeHistory()
        #expect(history.passed == [passed.id])
        #expect(history.liked == [liked.id])

        // Un nouvel appareil (nouveau store) retrouve le même historique.
        let other = AppStore(service: base, persistence: .ephemeral())
        await other.start()
        #expect(!other.deck.contains { $0.id == liked.id || $0.id == passed.id })
        #expect(other.passedCount == 1)
    }

    @Test("Retirer une pièce du panier la remet dans la pile")
    func removedFromCartCanComeBack() async throws {
        let base = MockMarketplaceService.instant()
        let store = AppStore(service: base, persistence: .ephemeral())
        await store.start()
        let garment = try #require(store.deck.first)

        store.swipe(garment, .right)
        await store.waitForPendingCartOperations()
        store.removeFromCart(try #require(store.cart.first))
        await store.waitForPendingCartOperations()

        #expect(try await base.swipeHistory().liked.isEmpty)
        await store.reloadDeck()
        #expect(store.deck.contains { $0.id == garment.id })
    }

    // MARK: Paiement

    @Test("Acheter tout le panier crée la commande et vide le panier")
    func checkoutWholeCart() async throws {
        let store = AppStore(service: MockMarketplaceService.instant(), persistence: .ephemeral())
        await store.start()
        var profile = UserProfile()
        profile.firstName = "Julien"
        profile.lastName = "Test"
        profile.email = "julien@test.fr"
        profile.address = ShippingAddress(line1: "1 rue du Test", postalCode: "75001", city: "Paris")
        profile.payment = PaymentMethod(kind: .applePay)
        store.updateProfile(profile)

        let pieces = Array(store.deck.prefix(2))
        for piece in pieces { store.swipe(piece, .right) }
        await store.waitForPendingCartOperations()

        let outcome = await store.confirmCheckout(CheckoutRequest(garments: store.cart, origin: .wholeCart))
        guard case let .success(order, unavailable) = outcome else {
            Issue.record("achat refusé : \(outcome)")
            return
        }
        #expect(Set(order.items.map(\.id)) == Set(pieces.map(\.id)))
        #expect(order.buyerName == "Julien Test")
        #expect(unavailable.isEmpty)
        #expect(store.cart.isEmpty)
        #expect(store.orders.first?.id == order.id)
    }

    @Test("Sans adresse, l'achat est refusé avec un message clair")
    func checkoutRequiresAddress() async throws {
        let store = AppStore(service: MockMarketplaceService.instant(), persistence: .ephemeral())
        await store.start()
        let garment = try #require(store.deck.first)
        let outcome = await store.confirmCheckout(CheckoutRequest(garments: [garment], origin: .buyNow))
        guard case .failure = outcome else {
            Issue.record("l'achat aurait dû être refusé")
            return
        }
        #expect(!store.missingCheckoutParts.isEmpty)
    }

    // MARK: Boutique

    /// Fiche complète prête à publier.
    private func completeDraft(title: String = "Gilet test") -> GarmentDraft {
        var draft = GarmentDraft()
        draft.title = title
        draft.summary = "Gilet en laine, très bon état"
        draft.priceEuros = "19,90"
        draft.category = .knitwear
        draft.size = "M"
        draft.gender = .unisex
        draft.condition = .veryGood
        draft.color = .grey
        draft.photos = [DraftPhoto(.local(Data([0xFF, 0xD8, 0xFF]))), DraftPhoto(.local(Data([0xFF, 0xD8, 0xFE])))]
        return draft
    }

    /// Store de la boutique (compte démo) avec la double authentification activée.
    private func unlockedAdminStore(_ base: MockMarketplaceService) async throws -> AppStore {
        let store = AppStore(service: base, persistence: .ephemeral())
        await store.start()
        #expect(store.isAdmin) // compte démo = boutique
        #expect(!store.isAdminUnlocked) // SM-002 : 2FA obligatoire pour la boutique
        let enrollment = try await store.startMFAEnrollment()
        try await store.confirmMFAEnrollment(enrollment, code: DemoAuthProvider.demoMFACode)
        // Le compte mis à jour arrive par le flux du fournisseur de connexion.
        for _ in 0..<100 where !store.isAdminUnlocked {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(store.isAdminUnlocked)
        return store
    }

    @Test("La boutique publie une pièce qui apparaît dans le fil")
    func adminPublishesGarment() async throws {
        let base = MockMarketplaceService.instant()
        let store = try await unlockedAdminStore(base)

        let draft = completeDraft()
        #expect(draft.isValid)
        #expect(draft.priceCents == 1990)

        let saved = try await store.saveGarment(draft, mode: .publish)
        #expect(saved.status == .available)
        let feed = try await base.feed(filters: FeedFilters(), excluding: [], limit: 100)
        #expect(feed.first?.id == saved.id)
        #expect(store.adminGarments.contains { $0.id == saved.id })

        try await store.setGarmentWithdrawn(saved.id, withdrawn: true)
        let after = try await base.feed(filters: FeedFilters(), excluding: [], limit: 100)
        #expect(!after.contains { $0.id == saved.id })
    }

    @Test("SM-032 / SM-033 : rien n'est présélectionné et la publication liste ce qui manque")
    func publicationRequiresEveryField() async throws {
        let empty = GarmentDraft()
        #expect(empty.category == nil && empty.size == nil && empty.gender == nil)
        #expect(empty.condition == nil && empty.color == nil)
        #expect(empty.missingForPublish == [.photos, .title, .summary, .price, .category, .size, .gender, .condition, .color])

        var draft = completeDraft()
        draft.photos.removeLast()
        draft.priceEuros = "abc"
        #expect(draft.missingForPublish == [.photos, .price])
        #expect(draft.priceError != nil)

        let base = MockMarketplaceService.instant()
        let store = try await unlockedAdminStore(base)
        await #expect(throws: MarketplaceError.self) {
            _ = try await store.saveGarment(draft, mode: .publish)
        }
    }

    @Test("SM-036 : un brouillon incomplet est enregistré sans être visible des clients")
    func draftStaysHidden() async throws {
        let base = MockMarketplaceService.instant()
        let store = try await unlockedAdminStore(base)

        var draft = GarmentDraft()
        draft.title = "Veste à finir"
        #expect(draft.isWorthSavingAsDraft)
        let saved = try await store.saveGarment(draft, mode: .draft)
        #expect(saved.status == .draft)
        #expect(saved.missingFields.contains(.category))

        let feed = try await base.feed(filters: FeedFilters(), excluding: [], limit: 500)
        #expect(!feed.contains { $0.id == saved.id })

        // Reprise du brouillon puis publication.
        var resumed = completeDraft(title: "Veste terminée")
        resumed.id = saved.id
        resumed.status = .draft
        let published = try await store.saveGarment(resumed, mode: .publish)
        #expect(published.status == .available)
        let feedAfter = try await base.feed(filters: FeedFilters(), excluding: [], limit: 500)
        #expect(feedAfter.contains { $0.id == saved.id })
    }

    @Test("SM-031 : une pièce vendue est verrouillée, la remise en vente crée une nouvelle fiche")
    func soldGarmentIsLocked() async throws {
        let base = MockMarketplaceService.instant()
        let store = try await unlockedAdminStore(base)
        let saved = try await store.saveGarment(completeDraft(), mode: .publish)
        await base.simulateExternalPurchase(of: saved.id)
        try await Task.sleep(for: .milliseconds(50))

        let sold = try #require(store.adminGarments.first { $0.id == saved.id })
        #expect(sold.status == .sold) // T08 : « Vendue » dans la boutique sans actualiser
        var edit = GarmentDraft(garment: sold)
        #expect(edit.isLocked)
        edit.title = "Nouveau titre"
        await #expect(throws: MarketplaceError.self) {
            _ = try await store.saveGarment(edit, mode: .publish)
        }

        let relisting = GarmentDraft.relisting(sold)
        #expect(relisting.id == nil && relisting.status == nil)
        #expect(relisting.photos.count == sold.photos.count)
        let relisted = try await store.saveGarment(relisting, mode: .draft)
        #expect(relisted.id != saved.id)
        #expect(relisted.status == .draft)
    }

    @Test("SM-034 : photo principale, déplacement, remplacement et suppression")
    func photoManagement() {
        var draft = completeDraft()
        draft.photos.append(DraftPhoto(.local(Data([0x01]))))
        let ids = draft.photos.map(\.id)

        draft.makeMain(ids[2])
        #expect(draft.photos.map(\.id) == [ids[2], ids[0], ids[1]])
        draft.move(ids[2], by: 1)
        #expect(draft.photos.map(\.id) == [ids[0], ids[2], ids[1]])
        draft.move(ids[1], by: 1) // déjà en dernier : rien ne bouge
        #expect(draft.photos.map(\.id) == [ids[0], ids[2], ids[1]])
        draft.replace(ids[0], with: Data([0x02]))
        #expect(draft.photos.first?.content == .local(Data([0x02])))
        #expect(draft.photos.first?.id == ids[0])
        draft.remove(ids[2])
        #expect(draft.photoCount == 2)
    }

    @Test("SM-009 : le seuil HOT réglé par la boutique s'applique partout")
    func hotThresholdIsConfigurable() async throws {
        let base = MockMarketplaceService.instant()
        let store = try await unlockedAdminStore(base)
        let original = store.settings.hotThreshold
        defer { Garment.hotThreshold = original }

        try await store.saveShopSettings(ShopSettings(hotThreshold: 2))
        #expect(store.settings.hotThreshold == 2)
        #expect(Garment.hotThreshold == 2)
        var garment = try #require(store.deck.first)
        garment.cartCount = 2
        #expect(garment.isHot)
        garment.cartCount = 1
        #expect(!garment.isHot)
    }

    // MARK: Réservations (T01 / T02)

    @Test("T02 : une pièce en cours d'achat par quelqu'un d'autre reste dans la pile, marquée « en cours d'achat »")
    func reservedGarmentCannotBeAdded() async throws {
        let base = MockMarketplaceService.instant()
        let store = AppStore(service: base, persistence: .ephemeral())
        await store.start()
        let garment = try #require(store.deck.first)

        await base.simulateExternalReservation(of: garment.id, reserved: true)
        try await Task.sleep(for: .milliseconds(50))
        #expect(store.deck.first?.status == .reserved)

        store.swipe(try #require(store.deck.first), .right)
        await store.waitForPendingCartOperations()
        #expect(store.cart.isEmpty)
        #expect(store.deck.first?.id == garment.id)
        #expect(store.deck.first?.isReserved == true)

        // T01 : le paiement de l'autre est abandonné, la pièce redevient disponible.
        await base.simulateExternalReservation(of: garment.id, reserved: false)
        try await Task.sleep(for: .milliseconds(50))
        #expect(store.deck.first?.status == .available)
    }

    // MARK: Après l'achat (SM-017)

    @Test("SM-017 : « Voir ma commande » ouvre la commande dans le profil")
    func showOrderAfterPurchase() async throws {
        let base = MockMarketplaceService.instant()
        let store = AppStore(service: base, persistence: .ephemeral())
        await store.start()
        store.showOrder("order-42")
        #expect(store.selectedTab == .profile)
        #expect(store.orderToShow == "order-42")
        #expect(store.checkout == nil)
    }

    // MARK: Panier dynamique

    @Test("Une pièce achetée par quelqu'un d'autre disparaît de mon panier")
    func soldItemLeavesCart() async throws {
        let base = MockMarketplaceService.instant()
        let store = AppStore(service: base, persistence: .ephemeral())
        await store.start()
        let garment = try #require(store.deck.first)

        store.swipe(garment, .right)
        await store.waitForPendingCartOperations()
        #expect(store.cart.map(\.id) == [garment.id])

        await base.simulateExternalPurchase(of: garment.id)
        try await Task.sleep(for: .milliseconds(100)) // livraison de l'événement temps réel

        #expect(store.cart.isEmpty)
        #expect(store.lostItems.map(\.id) == [garment.id])
        #expect(store.notices.contains { $0.kind == .soldOut })
    }

    @Test("Revoir les passés ne remontre jamais une pièce likée")
    func reviewPassedSkipsLiked() async throws {
        let store = AppStore(service: MockMarketplaceService.instant(), persistence: .ephemeral())
        await store.start()
        let passed = store.deck[0]
        let liked = store.deck[1]

        store.swipe(passed, .left)
        store.swipe(liked, .right)
        await store.waitForPendingCartOperations()
        await store.reviewPassed()

        #expect(store.deck.first?.id == passed.id)
        #expect(!store.deck.contains { $0.id == liked.id })
        #expect(store.passedCount == 0)
    }
}
