import SwiftUI

/// Onglet « Boutique » (réservé au vendeur) : catalogue et commandes à expédier.
///
/// Les listes viennent d'`AppStore` et se mettent à jour en direct : une pièce
/// vendue passe « Vendue » et une nouvelle commande apparaît sans actualiser (T08).
struct AdminView: View {
    @Environment(AppStore.self) private var store

    private enum Tab: String, CaseIterable, Identifiable {
        case pieces = "Pièces"
        case orders = "Commandes"
        var id: String { rawValue }
    }

    /// Fiche à ouvrir dans l'éditeur.
    private struct EditorTarget: Identifiable {
        let id = UUID()
        let draft: GarmentDraft
    }

    @State private var tab: Tab = .pieces
    @State private var editor: EditorTarget?
    @State private var showSettings = false
    @State private var actionError: String?

    var body: some View {
        NavigationStack {
            Group {
                if store.isAdminUnlocked {
                    content
                } else {
                    AdminMFAGate()
                }
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Boutique")
            .toolbar {
                if store.isAdminUnlocked {
                    ToolbarItem(placement: .topBarLeading) {
                        Button {
                            showSettings = true
                        } label: {
                            Label("Réglages", systemImage: "gearshape")
                        }
                    }
                    ToolbarItem(placement: .primaryAction) {
                        Button {
                            editor = EditorTarget(draft: GarmentDraft())
                        } label: {
                            Label("Nouvelle pièce", systemImage: "plus.circle.fill")
                        }
                    }
                }
            }
            .task(id: store.isAdminUnlocked) { await store.reloadAdmin() }
            .refreshable { await store.reloadAdmin() }
            .sheet(item: $editor) { target in
                GarmentEditorView(draft: target.draft) { relisting in
                    // « Remettre en vente » depuis une fiche vendue : nouvelle fiche.
                    editor = EditorTarget(draft: relisting)
                }
            }
            .sheet(isPresented: $showSettings) { ShopSettingsView() }
        }
    }

    private var content: some View {
        VStack(spacing: 0) {
            Picker("Section", selection: $tab) {
                ForEach(Tab.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .padding()

            switch tab {
            case .pieces: piecesList
            case .orders: ordersList
            }
        }
    }

    // MARK: - Pièces

    private var drafts: [Garment] { store.adminGarments.filter { $0.status == .draft } }
    private var published: [Garment] { store.adminGarments.filter { $0.status != .draft } }

    private var piecesList: some View {
        List {
            if let message = actionError ?? store.adminError {
                Text(message).foregroundStyle(Theme.pass)
            }
            if store.isLoadingAdmin && store.adminGarments.isEmpty {
                // Lignes fantômes plutôt qu'un écran de chargement (SM-013).
                ForEach(0..<4, id: \.self) { _ in
                    AdminGarmentRow(garment: MockCatalogue.placeholderGarment)
                }
                .redacted(reason: .placeholder)
            }
            if !drafts.isEmpty {
                Section {
                    ForEach(drafts) { garment in
                        row(garment)
                    }
                } header: {
                    Text("Brouillons (\(drafts.count))")
                } footer: {
                    Text("Invisibles des clients tant qu'ils ne sont pas publiés.")
                }
            }
            Section {
                ForEach(published) { garment in
                    row(garment)
                }
            } header: {
                Text("\(published.filter { $0.status == .available }.count) en vente · \(published.filter { $0.status == .sold }.count) vendues")
            } footer: {
                Text("Glisse une pièce vers la gauche pour la retirer de la vente. Une pièce vendue est verrouillée : ouvre-la pour la remettre en vente sous une nouvelle fiche.")
            }
        }
        .listStyle(.insetGrouped)
        .animation(.default, value: store.adminGarments.map(\.status))
    }

    private func row(_ garment: Garment) -> some View {
        Button {
            editor = EditorTarget(draft: GarmentDraft(garment: garment))
        } label: {
            AdminGarmentRow(garment: garment)
        }
        .tint(.primary)
        .swipeActions(edge: .trailing) {
            if garment.status == .available {
                Button("Retirer") { setWithdrawn(garment, true) }.tint(.orange)
            } else if garment.status == .withdrawn {
                Button("Remettre en vente") { setWithdrawn(garment, false) }.tint(Theme.like)
            }
        }
    }

    private func setWithdrawn(_ garment: Garment, _ withdrawn: Bool) {
        Task {
            do {
                try await store.setGarmentWithdrawn(garment.id, withdrawn: withdrawn)
                actionError = nil
            } catch {
                actionError = error.localizedDescription
            }
        }
    }

    // MARK: - Commandes

    private var toShip: [Order] { store.adminOrders.filter { $0.status <= .preparing } }
    private var inDelivery: [Order] { store.adminOrders.filter { $0.status > .preparing && $0.status < .delivered } }
    private var delivered: [Order] { store.adminOrders.filter { $0.status == .delivered } }

    private var ordersList: some View {
        List {
            orderSection("À expédier", toShip)
            orderSection("En cours de livraison", inDelivery)
            orderSection("Livrées", delivered)
            if store.adminOrders.isEmpty && !store.isLoadingAdmin {
                Text("Aucune commande pour l'instant.").foregroundStyle(.secondary)
            }
        }
        .listStyle(.insetGrouped)
        .animation(.default, value: store.adminOrders.map(\.id))
    }

    @ViewBuilder
    private func orderSection(_ title: String, _ items: [Order]) -> some View {
        if !items.isEmpty {
            Section(title) {
                ForEach(items) { order in
                    NavigationLink {
                        AdminOrderView(orderID: order.id)
                    } label: {
                        OrderRow(order: order)
                    }
                }
            }
        }
    }
}

/// Réglages de la boutique : seuil HOT (SM-009).
private struct ShopSettingsView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var threshold = ShopSettings.defaultHotThreshold
    @State private var isSaving = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Stepper(value: $threshold, in: 1...99) {
                        LabeledContent("Seuil HOT", value: "\(threshold) paniers")
                    }
                } header: {
                    Text("Badge HOT")
                } footer: {
                    Text("Une pièce affiche le badge HOT et son cadre quand au moins \(threshold) personnes l'ont dans leur panier. Le changement s'applique en direct chez tous les clients.")
                }
                Section {
                    let hotCount = store.adminGarments.filter { $0.status == .available && $0.cartCount >= threshold }.count
                    LabeledContent("Pièces HOT avec ce seuil", value: "\(hotCount)")
                }
                if let errorMessage {
                    Text(errorMessage).foregroundStyle(Theme.pass)
                }
            }
            .navigationTitle("Réglages")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Annuler") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Enregistrer", action: save)
                        .disabled(isSaving || threshold == store.settings.hotThreshold)
                }
            }
            .onAppear { threshold = store.settings.hotThreshold }
        }
        .presentationDetents([.medium])
    }

    private func save() {
        isSaving = true
        Task {
            do {
                try await store.saveShopSettings(ShopSettings(hotThreshold: threshold))
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
            }
            isSaving = false
        }
    }
}

private struct AdminGarmentRow: View {
    let garment: Garment

    var body: some View {
        HStack(spacing: 12) {
            PhotoView(source: garment.photos.first, compact: true)
                .frame(width: 56, height: 70)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .opacity(garment.status == .available ? 1 : 0.5)
            VStack(alignment: .leading, spacing: 3) {
                Text(garment.title.isEmpty ? "Sans titre" : garment.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                Text(garment.status == .draft
                     ? "\(garment.photos.count) photo(s) · \(garment.missingFields.isEmpty ? "prêt à publier" : "\(garment.missingFields.count) champ(s) à remplir")"
                     : "\(garment.brand) · \(garment.sizeLabel) · \(garment.formattedPrice)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                HStack(spacing: 6) {
                    statusChip
                    if garment.cartCount > 0 {
                        Label("\(garment.cartCount)", systemImage: garment.isHot ? "flame.fill" : "bag.fill")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(garment.isHot ? Theme.hotOrange : Color.secondary)
                    }
                }
            }
            Spacer()
            Image(systemName: garment.status == .sold ? "lock.fill" : "pencil").foregroundStyle(.tertiary)
        }
    }

    private var statusChip: some View {
        let (label, color): (String, Color) = {
            switch garment.status {
            case .available: return ("En vente", Theme.like)
            case .reserved: return ("Paiement en cours", Theme.hotOrange)
            case .sold: return ("Vendue", Theme.buy)
            case .withdrawn: return ("Retirée", .orange)
            case .draft: return ("Brouillon", .secondary)
            }
        }()
        return Text(label)
            .font(.caption2.weight(.bold))
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .foregroundStyle(color)
            .background(color.opacity(0.15), in: Capsule())
    }
}

/// Détail d'une commande côté boutique : destinataire, contenu, expédition.
private struct AdminOrderView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    let orderID: String

    @State private var status: OrderStatus = .confirmed
    @State private var trackingNumber = ""
    @State private var loaded = false
    @State private var isSaving = false
    @State private var errorMessage: String?

    var body: some View {
        if let order = store.adminOrders.first(where: { $0.id == orderID }) {
            form(order)
                .onAppear {
                    guard !loaded else { return }
                    status = order.status
                    trackingNumber = order.trackingNumber ?? ""
                    loaded = true
                }
        } else {
            ContentUnavailableView("Commande introuvable", systemImage: "questionmark.folder")
        }
    }

    private func form(_ order: Order) -> some View {
        Form {
            Section("Destinataire") {
                Text(order.buyerName.isEmpty ? "—" : order.buyerName).font(.headline)
                Label(order.deliveryMethod.label, systemImage: order.deliveryMethod.symbol)
                if order.deliveryMethod == .relayPoint && !order.relayPoint.isEmpty {
                    Text(order.relayPoint)
                }
                Text(order.shippingAddress.singleLine)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }

            Section("Pièces à emballer") {
                ForEach(order.items) { garment in
                    HStack {
                        PhotoView(source: garment.photos.first, compact: true)
                            .frame(width: 40, height: 50)
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                        VStack(alignment: .leading) {
                            Text(garment.title).font(.subheadline.weight(.semibold))
                            Text("\(garment.brand) · \(garment.sizeLabel)").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }

            Section {
                Picker("Statut", selection: $status) {
                    ForEach(OrderStatus.allCases, id: \.self) { status in
                        Text(status.label(for: order.deliveryMethod)).tag(status)
                    }
                }
                TextField("N° de suivi \(order.carrier)", text: $trackingNumber)
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                    .submitLabel(.done)
                if order.trackingNumber?.isEmpty == false {
                    TrackingNumberRow(order: order)
                }
            } header: {
                Text("Expédition")
            } footer: {
                Text("Le client est prévenu en direct dans l'app à chaque changement.")
            }

            Section("Historique") {
                OrderTimeline(order: order)
            }

            Section("Montant") {
                LabeledContent("Total payé", value: Money.format(order.totalCents))
                LabeledContent("Dont livraison", value: Money.format(order.shippingCents))
            }

            if let errorMessage {
                Text(errorMessage).foregroundStyle(Theme.pass)
            }
        }
        .navigationTitle(order.number)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Enregistrer") { save(order) }
                    .disabled(isSaving || (status == order.status && trackingNumber == (order.trackingNumber ?? "")))
            }
        }
    }

    private func save(_ order: Order) {
        isSaving = true
        Task {
            do {
                let tracking = trackingNumber.trimmed
                _ = try await store.updateOrder(order.id, status: status, trackingNumber: tracking.isEmpty ? nil : tracking)
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
            }
            isSaving = false
        }
    }
}
