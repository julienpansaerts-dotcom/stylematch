import Foundation
import Supabase

/// Vrai backend : Supabase (base, temps réel, photos, fonctions) + Stripe.
/// Voir `supabase/migrations` et `supabase/functions`.
final class SupabaseMarketplaceService: MarketplaceService, @unchecked Sendable {
    let usesExternalPaymentSheet = true

    private let client: SupabaseClient
    private let photosBucket = "garment-photos"
    private let decoder = PostgrestClient.Configuration.jsonDecoder

    init(client: SupabaseClient) {
        self.client = client
    }

    private func userID() throws -> String {
        guard let user = client.auth.currentUser else { throw MarketplaceError.notSignedIn }
        return user.id.uuidString.lowercased()
    }

    /// Compte qui regarde la pièce (une réservation à son nom n'est pas « réservée »).
    private var viewerID: String? { client.auth.currentUser?.id.uuidString.lowercased() }

    private func garment(_ row: GarmentRow) -> Garment { row.garment(viewer: viewerID) }

    // MARK: - Catalogue & swipe

    func feed(filters: FeedFilters, excluding: Set<String>, limit: Int) async throws -> [Garment] {
        let params = FeedParams(
            p_limit: limit,
            p_exclude: Array(excluding),
            p_genders: filters.genders.map(\.rawValue),
            p_categories: filters.categories.map(\.rawValue),
            p_sizes: Array(filters.sizes),
            p_conditions: filters.conditions.map(\.rawValue),
            p_colors: filters.colors.map(\.rawValue),
            p_min_cents: filters.minPrice * 100,
            p_max_cents: filters.maxPrice < FeedFilters.priceCeiling ? filters.maxPrice * 100 : nil,
            p_hot_only: filters.hotOnly,
            p_hot_threshold: Garment.hotThreshold
        )
        let rows: [GarmentRow] = try await call { try await self.client.rpc("feed", params: params).execute().value }
        return rows.map(garment)
    }

    func garments(ids: [String]) async throws -> [Garment] {
        guard !ids.isEmpty else { return [] }
        let rows: [GarmentRow] = try await call {
            try await self.client.from("garments").select().in("id", values: ids).execute().value
        }
        let byID = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, garment($0)) })
        return ids.compactMap { byID[$0] }
    }

    func swipeHistory() async throws -> SwipeHistory {
        guard client.auth.currentUser != nil else { return SwipeHistory() }
        let rows: [SwipeRow] = try await call {
            try await self.client.from("swipes").select("garment_id, direction")
                .order("created_at", ascending: true).execute().value
        }
        return SwipeHistory(
            passed: rows.filter { $0.direction == "left" }.map(\.garment_id),
            liked: Set(rows.filter { $0.direction != "left" }.map(\.garment_id))
        )
    }

    func recordSwipe(_ garmentID: String, direction: SwipeDirection) async throws {
        let row = SwipeInsert(user_id: try userID(), garment_id: garmentID, direction: direction.serverValue)
        try await call {
            try await self.client.from("swipes")
                .upsert(row, onConflict: "user_id,garment_id", returning: .minimal).execute()
        }
    }

    func forgetSwipes(_ garmentIDs: [String]) async throws {
        guard !garmentIDs.isEmpty else { return }
        let uid = try userID()
        try await call {
            try await self.client.from("swipes").delete(returning: .minimal)
                .eq("user_id", value: uid).in("garment_id", values: garmentIDs).execute()
        }
    }

    // MARK: - Panier

    func cart() async throws -> [Garment] {
        guard client.auth.currentUser != nil else { return [] }
        let rows: [DBCartRow] = try await call {
            try await self.client.from("cart_items").select("garment:garments(*)")
                .order("added_at", ascending: false).execute().value
        }
        return rows.compactMap { $0.garment.map(garment) }
    }

    func addToCart(_ garmentID: String) async throws -> Garment {
        let row = CartInsert(user_id: try userID(), garment_id: garmentID)
        do {
            try await client.from("cart_items")
                .upsert(row, onConflict: "user_id,garment_id", returning: .minimal, ignoreDuplicates: true)
                .execute()
        } catch let error as PostgrestError where error.code == "42501" {
            // Refusé par la RLS : la pièce n'est plus en vente.
            throw MarketplaceError.alreadySold
        } catch {
            throw map(error)
        }
        guard let garment = try await garments(ids: [garmentID]).first else { throw MarketplaceError.notFound }
        return garment
    }

    func removeFromCart(_ garmentID: String) async throws {
        let uid = try userID()
        try await call {
            try await self.client.from("cart_items").delete(returning: .minimal)
                .eq("user_id", value: uid).eq("garment_id", value: garmentID).execute()
        }
    }

    // MARK: - Paiement

    func quote(_ garmentIDs: [String]) async throws -> PriceQuote {
        let row: QuoteRow = try await call {
            try await self.client.rpc("quote_garments", params: ["p_garment_ids": garmentIDs]).execute().value
        }
        return PriceQuote(
            subtotalCents: row.subtotal_cents,
            shippingCents: [.home: row.shipping_cents.home, .relayPoint: row.shipping_cents.relayPoint],
            serviceFeeCents: row.service_fee_cents,
            unavailableIDs: Set(row.unavailable)
        )
    }

    func preparePayment(_ garmentIDs: [String], details: CheckoutDetails) async throws -> PaymentPreparation {
        _ = try userID()
        let body = CreatePaymentBody(garment_ids: garmentIDs, delivery_method: details.deliveryMethod.rawValue)
        let response: CreatePaymentResponse = try await invokeFunction("create-payment", body: body)
        let unavailable = try await garments(ids: response.unavailable)
        return PaymentPreparation(
            paymentReference: response.payment_reference,
            checkoutURL: response.checkout_url.flatMap(URL.init(string:)),
            reservedIDs: response.reserved,
            unavailable: unavailable,
            totalCents: response.total_cents
        )
    }

    func completePayment(_ preparation: PaymentPreparation, details: CheckoutDetails) async throws -> PurchaseResult {
        guard let reference = preparation.paymentReference else {
            return PurchaseResult(order: nil, unavailable: preparation.unavailable)
        }
        // La commande est créée par le webhook Stripe : on l'attend quelques secondes.
        for _ in 0..<30 {
            let rows: [DBOrderRow] = try await call {
                try await self.client.from("orders").select(DBOrderRow.columns)
                    .eq("stripe_payment_intent", value: reference).execute().value
            }
            if let order = rows.first?.order {
                let boughtIDs = Set(order.items.map(\.id))
                let lostIDs = preparation.reservedIDs.filter { !boughtIDs.contains($0) }
                let lost = try await garments(ids: lostIDs)
                return PurchaseResult(order: order, unavailable: preparation.unavailable + lost)
            }
            try await Task.sleep(for: .seconds(1))
        }
        throw MarketplaceError.paymentPending
    }

    func isPaymentCompleted(_ preparation: PaymentPreparation) async -> Bool {
        guard let reference = preparation.paymentReference else { return false }
        let rows: [PartialOrderRow]? = try? await client.from("orders").select("id")
            .eq("stripe_payment_intent", value: reference).execute().value
        return !(rows ?? []).isEmpty
    }

    func cancelPayment(_ preparation: PaymentPreparation) async {
        guard let reference = preparation.paymentReference else { return }
        _ = try? await client.rpc("cancel_my_payment", params: ["p_payment_intent": reference]).execute()
    }

    // MARK: - Compte

    func orders() async throws -> [Order] {
        guard let user = client.auth.currentUser else { return [] }
        let rows: [DBOrderRow] = try await call {
            try await self.client.from("orders").select(DBOrderRow.columns)
                .eq("buyer_id", value: user.id.uuidString.lowercased())
                .order("created_at", ascending: false).execute().value
        }
        return rows.map(\.order)
    }

    // MARK: - Réglages

    func shopSettings() async throws -> ShopSettings {
        let rows: [SettingsRow] = try await call {
            try await self.client.from("shop_settings").select("hot_threshold").limit(1).execute().value
        }
        return rows.first?.settings ?? ShopSettings()
    }

    func saveShopSettings(_ settings: ShopSettings) async throws {
        try await call {
            try await self.client.from("shop_settings")
                .update(["hot_threshold": settings.hotThreshold], returning: .minimal)
                .eq("id", value: 1).execute()
        }
    }

    func loadProfile() async throws -> UserProfile? {
        guard client.auth.currentUser != nil else { return nil }
        let rows: [ProfileRow] = try await call {
            try await self.client.from("profiles").select().eq("id", value: try self.userID()).execute().value
        }
        return rows.first?.profile
    }

    func saveProfile(_ profile: UserProfile) async throws {
        let uid = try userID()
        try await call {
            try await self.client.from("profiles").update(ProfileUpdate(profile), returning: .minimal)
                .eq("id", value: uid).execute()
        }
    }

    // MARK: - Temps réel

    func events() async -> AsyncStream<MarketplaceEvent> {
        let (stream, continuation) = AsyncStream.makeStream(of: MarketplaceEvent.self)
        let channel = client.channel("stylematch-live-\(UUID().uuidString)")
        let garmentChanges = channel.postgresChange(UpdateAction.self, schema: "public", table: "garments")
        let orderUpdates = channel.postgresChange(UpdateAction.self, schema: "public", table: "orders")
        // Nouvelles commandes : la boutique les voit arriver en direct (T08).
        let orderInserts = channel.postgresChange(InsertAction.self, schema: "public", table: "orders")
        let settingsChanges = channel.postgresChange(UpdateAction.self, schema: "public", table: "shop_settings")

        let garmentTask = Task { [weak self, decoder] in
            for await change in garmentChanges {
                guard let self, let row = try? change.decodeRecord(as: GarmentRow.self, decoder: decoder) else { continue }
                let old = try? change.decodeOldRecord(as: PartialGarmentRow.self, decoder: decoder)
                let garment = self.garment(row)
                if old?.status != row.status {
                    continuation.yield(.garmentStatusChanged(id: row.id, status: garment.status))
                    if garment.isGone {
                        continuation.yield(.garmentSold(id: row.id, title: row.title, byCurrentUser: false))
                    }
                }
                continuation.yield(.cartCountChanged(id: row.id, count: row.cart_count ?? 0))
            }
        }
        let orderUpdateTask = Task { [weak self] in
            for await change in orderUpdates {
                await self?.yieldOrder(change.record, to: continuation)
            }
        }
        let orderInsertTask = Task { [weak self] in
            for await change in orderInserts {
                await self?.yieldOrder(change.record, to: continuation)
            }
        }
        let settingsTask = Task { [decoder] in
            for await change in settingsChanges {
                guard let row = try? change.decodeRecord(as: SettingsRow.self, decoder: decoder) else { continue }
                continuation.yield(.settingsChanged(row.settings))
            }
        }
        continuation.onTermination = { [client] _ in
            garmentTask.cancel()
            orderUpdateTask.cancel()
            orderInsertTask.cancel()
            settingsTask.cancel()
            Task { await client.removeChannel(channel) }
        }
        Task { try? await channel.subscribeWithError() }
        return stream
    }

    private func yieldOrder(_ record: [String: AnyJSON], to continuation: AsyncStream<MarketplaceEvent>.Continuation) async {
        guard case .string(let id)? = record["id"], let order = try? await order(id: id) else { return }
        continuation.yield(.orderUpdated(order))
    }

    private func order(id: String) async throws -> Order? {
        let rows: [DBOrderRow] = try await client.from("orders").select(DBOrderRow.columns)
            .eq("id", value: id).execute().value
        return rows.first?.order
    }

    // MARK: - Boutique

    func adminCatalogue() async throws -> [Garment] {
        let rows: [GarmentRow] = try await call {
            try await self.client.from("garments").select().order("created_at", ascending: false).execute().value
        }
        return rows.map(garment)
    }

    func saveGarment(_ draft: GarmentDraft, mode: GarmentSaveMode) async throws -> Garment {
        if mode == .publish, !draft.isValid {
            throw MarketplaceError.server("Pour publier la pièce, complète : \(draft.missingForPublish.map(\.label).joined(separator: ", ")).")
        }
        let folder = draft.id ?? UUID().uuidString.lowercased()
        // Photos dans l'ordre choisi : les nouvelles sont envoyées à leur place.
        var photoURLs: [String] = []
        for photo in draft.photos {
            switch photo.content {
            case .existing(.remote(let url)):
                photoURLs.append(url.absoluteString)
            case .existing(.placeholder):
                continue
            case .local(let data):
                let path = "\(folder)/\(UUID().uuidString.lowercased()).jpg"
                try await call {
                    _ = try await self.client.storage.from(self.photosBucket)
                        .upload(path, data: data, options: FileOptions(contentType: "image/jpeg"))
                }
                photoURLs.append(try client.storage.from(photosBucket).getPublicURL(path: path).absoluteString)
            }
        }

        // Statut : brouillon, publication d'un brouillon, ou inchangé pour une pièce déjà en ligne.
        let status: String?
        switch (mode, draft.status) {
        case (.draft, nil), (.draft, .draft?): status = "draft"
        case (.publish, nil), (.publish, .draft?): status = "available"
        default: status = nil
        }

        let fields = GarmentWrite(draft: draft, photos: photoURLs, status: status)
        let row: GarmentRow
        if let id = draft.id {
            row = try await call {
                try await self.client.from("garments").update(fields).eq("id", value: id)
                    .select().single().execute().value
            }
        } else {
            row = try await call {
                try await self.client.from("garments").insert(fields.with(id: folder))
                    .select().single().execute().value
            }
        }
        return garment(row)
    }

    func setGarmentWithdrawn(_ garmentID: String, withdrawn: Bool) async throws {
        try await call {
            try await self.client.from("garments")
                .update(["status": withdrawn ? "withdrawn" : "available"], returning: .minimal)
                .eq("id", value: garmentID).neq("status", value: "sold").execute()
        }
    }

    func adminOrders() async throws -> [Order] {
        let rows: [DBOrderRow] = try await call {
            try await self.client.from("orders").select(DBOrderRow.columns)
                .order("created_at", ascending: false).execute().value
        }
        return rows.map(\.order)
    }

    func updateOrder(_ orderID: String, status: OrderStatus, trackingNumber: String?) async throws -> Order {
        let update = OrderUpdate(status: status.serverValue, tracking_number: trackingNumber?.trimmed.nilIfEmpty)
        try await call {
            try await self.client.from("orders").update(update, returning: .minimal).eq("id", value: orderID).execute()
        }
        guard let order = try await order(id: orderID) else { throw MarketplaceError.notFound }
        return order
    }

    // MARK: - Utilitaires

    private func invokeFunction<Response: Decodable>(_ name: String, body: some Encodable) async throws -> Response {
        do {
            return try await client.functions.invoke(name, options: FunctionInvokeOptions(body: body))
        } catch FunctionsError.httpError(_, let data) {
            let message = (try? JSONDecoder().decode(FunctionErrorBody.self, from: data))?.error
            throw MarketplaceError.server(message ?? "Le paiement n'a pas pu être préparé.")
        } catch {
            throw map(error)
        }
    }

    @discardableResult
    private func call<T>(_ operation: () async throws -> T) async throws -> T {
        do {
            return try await operation()
        } catch {
            throw map(error)
        }
    }

    private func map(_ error: Error) -> Error {
        if error is MarketplaceError || error is CancellationError { return error }
        if let urlError = error as? URLError, urlError.code != .cancelled { return MarketplaceError.network }
        if let postgrest = error as? PostgrestError {
            return postgrest.code == "42501" ? MarketplaceError.notAllowed : MarketplaceError.server(postgrest.message)
        }
        return error
    }
}

// MARK: - Lignes de la base

private struct FeedParams: Encodable {
    let p_limit: Int
    let p_exclude: [String]
    let p_genders: [String]
    let p_categories: [String]
    let p_sizes: [String]
    let p_conditions: [String]
    let p_colors: [String]
    let p_min_cents: Int
    let p_max_cents: Int?
    let p_hot_only: Bool
    let p_hot_threshold: Int
}

struct GarmentRow: Codable, Sendable {
    let id: String
    let title: String
    let brand: String
    let summary: String
    let details: String
    let measurements: String?
    // Facultatifs pour les brouillons (SM-036).
    let size: String?
    let gender: String?
    let category: String?
    let condition: String?
    let color: String?
    let price_cents: Int?
    let photos: [String]
    let status: String
    /// Absent des copies figées des commandes.
    let cart_count: Int?
    let reserved_by: String?
    /// Texte brut : le format des dates diffère entre l'API et le temps réel.
    let reserved_until: String?

    /// - Parameter viewer: compte qui regarde. Une réservation à son nom, ou
    ///   expirée, ne rend pas la pièce « réservée ».
    func garment(viewer: String?) -> Garment {
        var missing: Set<GarmentField> = []
        if size == nil { missing.insert(.size) }
        if gender.flatMap(Gender.init(rawValue:)) == nil { missing.insert(.gender) }
        if category.flatMap(GarmentCategory.init(rawValue:)) == nil { missing.insert(.category) }
        if condition.flatMap(GarmentCondition.init(rawValue:)) == nil { missing.insert(.condition) }
        if color.flatMap(GarmentColor.init(rawValue:)) == nil { missing.insert(.color) }
        if price_cents == nil { missing.insert(.price) }
        return Garment(
            id: id,
            title: title,
            brand: brand,
            summary: summary,
            details: details,
            measurements: measurements,
            size: size ?? "",
            gender: gender.flatMap(Gender.init(rawValue:)) ?? .unisex,
            category: category.flatMap(GarmentCategory.init(rawValue:)) ?? .accessories,
            condition: condition.flatMap(GarmentCondition.init(rawValue:)) ?? .good,
            color: color.flatMap(GarmentColor.init(rawValue:)) ?? .multicolor,
            priceCents: price_cents ?? 0,
            photos: photos.compactMap(URL.init(string:)).map { .remote($0) },
            cartCount: cart_count ?? 0,
            status: mappedStatus(viewer: viewer),
            missingFields: status == "draft" ? missing : []
        )
    }

    private func mappedStatus(viewer: String?) -> GarmentStatus {
        switch status {
        case "sold": return .sold
        case "withdrawn": return .withdrawn
        case "draft": return .draft
        case "reserved":
            // Date illisible : on considère la réservation comme toujours active.
            let until = reserved_until.map { ServerDate.parse($0) ?? .distantFuture } ?? .distantPast
            let expired = until < Date()
            let mine = viewer != nil && reserved_by?.lowercased() == viewer
            return expired || mine ? .available : .reserved
        default: return .available
        }
    }
}

/// Lecture tolérante des dates PostgreSQL (« 2026-12-28T10:00:00.123456+00:00 »).
enum ServerDate {
    static func parse(_ text: String) -> Date? {
        let normalized = text.replacingOccurrences(of: " ", with: "T")
        let withFraction = ISO8601DateFormatter()
        withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = withFraction.date(from: normalized) { return date }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        if let date = plain.date(from: normalized) { return date }
        // Microsecondes (6 chiffres) : ramenées aux millisecondes.
        if let regex = try? NSRegularExpression(pattern: #"\.(\d{3})\d+"#) {
            let range = NSRange(normalized.startIndex..., in: normalized)
            let trimmed = regex.stringByReplacingMatches(in: normalized, range: range, withTemplate: ".$1")
            if let date = withFraction.date(from: trimmed) { return date }
        }
        return nil
    }
}

private struct PartialGarmentRow: Decodable {
    let status: String?
}

private struct GarmentWrite: Encodable {
    var id: String?
    let title: String
    let brand: String
    let summary: String
    let details: String
    let measurements: String?
    let size: String?
    let gender: String?
    let category: String?
    let condition: String?
    let color: String?
    let price_cents: Int?
    let photos: [String]
    /// nil : statut inchangé (le champ n'est pas envoyé).
    let status: String?

    init(draft: GarmentDraft, photos: [String], status: String?) {
        title = draft.title.trimmed
        brand = draft.brand.trimmed
        summary = draft.summary.trimmed
        details = draft.details.trimmed
        measurements = draft.measurements.trimmed.nilIfEmpty
        size = draft.size
        gender = draft.gender?.rawValue
        category = draft.category?.rawValue
        condition = draft.condition?.rawValue
        color = draft.color?.rawValue
        price_cents = draft.priceCents
        self.photos = photos
        self.status = status
    }

    func with(id: String) -> GarmentWrite {
        var copy = self
        copy.id = id
        return copy
    }

    enum CodingKeys: String, CodingKey {
        case id, title, brand, summary, details, measurements, size, gender, category, condition, color, price_cents, photos, status
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(id, forKey: .id)
        try container.encode(title, forKey: .title)
        try container.encode(brand, forKey: .brand)
        try container.encode(summary, forKey: .summary)
        try container.encode(details, forKey: .details)
        // Les champs vides sont envoyés à null (brouillon incomplet).
        try container.encode(measurements, forKey: .measurements)
        try container.encode(size, forKey: .size)
        try container.encode(gender, forKey: .gender)
        try container.encode(category, forKey: .category)
        try container.encode(condition, forKey: .condition)
        try container.encode(color, forKey: .color)
        try container.encode(price_cents, forKey: .price_cents)
        try container.encode(photos, forKey: .photos)
        try container.encodeIfPresent(status, forKey: .status)
    }
}

private struct SettingsRow: Decodable {
    let hot_threshold: Int

    var settings: ShopSettings { ShopSettings(hotThreshold: hot_threshold) }
}

private struct SwipeRow: Decodable {
    let garment_id: String
    let direction: String
}

private struct SwipeInsert: Encodable {
    let user_id: String
    let garment_id: String
    let direction: String
}

private struct DBCartRow: Decodable {
    let garment: GarmentRow?
}

private struct CartInsert: Encodable {
    let user_id: String
    let garment_id: String
}

private struct QuoteRow: Decodable {
    struct Shipping: Decodable {
        let home: Int
        let relayPoint: Int
    }
    let subtotal_cents: Int
    let shipping_cents: Shipping
    let service_fee_cents: Int
    let unavailable: [String]
}

private struct CreatePaymentBody: Encodable {
    let garment_ids: [String]
    let delivery_method: String
}

private struct CreatePaymentResponse: Decodable {
    let payment_reference: String?
    let checkout_url: String?
    let reserved: [String]
    let unavailable: [String]
    let total_cents: Int
}

private struct FunctionErrorBody: Decodable {
    let error: String
}

private struct ProfileRow: Decodable {
    let first_name: String
    let last_name: String
    let email: String
    let phone: String
    let address_line1: String
    let address_line2: String
    let postal_code: String
    let city: String
    let country: String
    let delivery_method: String
    let relay_point: String

    var profile: UserProfile {
        var profile = UserProfile()
        profile.firstName = first_name
        profile.lastName = last_name
        profile.email = email
        profile.phone = phone
        profile.address = ShippingAddress(
            line1: address_line1, line2: address_line2, postalCode: postal_code, city: city, country: country
        )
        profile.deliveryMethod = DeliveryMethod(rawValue: delivery_method) ?? .home
        profile.relayPoint = relay_point
        return profile
    }
}

private struct ProfileUpdate: Encodable {
    let first_name: String
    let last_name: String
    let phone: String
    let address_line1: String
    let address_line2: String
    let postal_code: String
    let city: String
    let country: String
    let delivery_method: String
    let relay_point: String

    init(_ profile: UserProfile) {
        first_name = profile.firstName.trimmed
        last_name = profile.lastName.trimmed
        phone = profile.phone.trimmed
        address_line1 = profile.address.line1.trimmed
        address_line2 = profile.address.line2.trimmed
        postal_code = profile.address.postalCode.trimmed
        city = profile.address.city.trimmed
        country = profile.address.country
        delivery_method = profile.deliveryMethod.rawValue
        relay_point = profile.relayPoint.trimmed
    }
}

private struct PartialOrderRow: Decodable {
    let id: String
}

private struct OrderUpdate: Encodable {
    let status: String
    let tracking_number: String?
}

private struct DBOrderRow: Decodable {
    static let columns = "*, order_items(price_cents, snapshot, garment:garments(*)), order_events(status, created_at)"

    struct Item: Decodable {
        let price_cents: Int
        /// Copie figée de la pièce au moment de l'achat (SM-031).
        let snapshot: GarmentRow?
        let garment: GarmentRow?

        var item: Garment? {
            guard var garment = (snapshot ?? garment)?.garment(viewer: nil) else { return nil }
            garment.priceCents = price_cents
            garment.status = .sold
            return garment
        }
    }

    struct Event: Decodable {
        let status: String
        let created_at: Date
    }

    struct Address: Decodable {
        let line1: String?
        let line2: String?
        let postal_code: String?
        let city: String?
        let country: String?
    }

    let id: String
    let number: String
    let buyer_id: String?
    let created_at: Date
    let subtotal_cents: Int
    let shipping_cents: Int
    let service_fee_cents: Int
    let delivery_method: String
    let shipping_address: Address
    let relay_point: String
    let payment_summary: String
    let buyer_name: String
    let tracking_number: String?
    let status: String
    let order_items: [Item]
    let order_events: [Event]

    var order: Order {
        let timeline = order_events
            .compactMap { event in OrderStatus(serverValue: event.status).map { OrderStatusEvent(status: $0, date: event.created_at) } }
            .sorted { $0.date < $1.date }
        return Order(
            id: id,
            number: number,
            createdAt: created_at,
            items: order_items.compactMap(\.item),
            subtotalCents: subtotal_cents,
            shippingCents: shipping_cents,
            serviceFeeCents: service_fee_cents,
            deliveryMethod: DeliveryMethod(rawValue: delivery_method) ?? .home,
            shippingAddress: ShippingAddress(
                line1: shipping_address.line1 ?? "",
                line2: shipping_address.line2 ?? "",
                postalCode: shipping_address.postal_code ?? "",
                city: shipping_address.city ?? "",
                country: shipping_address.country ?? ""
            ),
            relayPoint: relay_point,
            paymentSummary: payment_summary,
            trackingNumber: tracking_number,
            status: OrderStatus(serverValue: status) ?? .confirmed,
            timeline: timeline,
            buyerName: buyer_name,
            buyerID: buyer_id?.lowercased()
        )
    }
}

// MARK: - Correspondances avec les énumérations SQL

extension SwipeDirection {
    var serverValue: String {
        switch self {
        case .left: return "left"
        case .right: return "right"
        case .up: return "up"
        }
    }
}

extension OrderStatus {
    var serverValue: String {
        switch self {
        case .confirmed: return "confirmed"
        case .preparing: return "preparing"
        case .shipped: return "shipped"
        case .inTransit: return "inTransit"
        case .outForDelivery: return "outForDelivery"
        case .delivered: return "delivered"
        }
    }

    init?(serverValue: String) {
        guard let match = OrderStatus.allCases.first(where: { $0.serverValue == serverValue }) else { return nil }
        self = match
    }
}

extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
