import PhotosUI
import SwiftUI
import UIKit

/// Création / modification d'une pièce par la boutique.
///
/// - SM-031 : une pièce vendue s'affiche en lecture seule ; « Remettre en vente »
///   crée une nouvelle fiche (l'historique de la commande reste intact).
/// - SM-032 / SM-033 : aucun choix présélectionné, contrôles et messages avant publication.
/// - SM-034 : photos réorganisables, remplaçables, photo principale, compteur.
/// - SM-035 : boutons Suivant / Terminé, clavier adapté, défilement automatique.
/// - SM-036 : enregistrement en brouillon, invisible des clients.
struct GarmentEditorView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    @State var draft: GarmentDraft
    /// « Remettre en vente » une pièce vendue : ouvre une nouvelle fiche.
    var onRelist: (GarmentDraft) -> Void = { _ in }

    private enum Field: Hashable, CaseIterable {
        case title, brand, price, summary, details, measurements
    }

    @FocusState private var focus: Field?
    @State private var pickerItems: [PhotosPickerItem] = []
    @State private var replacingPhotoID: UUID?
    @State private var replacementItem: PhotosPickerItem?
    @State private var showCamera = false
    @State private var isSaving = false
    @State private var errorMessage: String?
    /// Affiche les champs manquants (après une tentative de publication).
    @State private var showValidation = false

    private var isNew: Bool { draft.id == nil }
    private var isDraft: Bool { draft.canSaveAsDraft }

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                Form {
                    if draft.isLocked {
                        lockedSection
                    }
                    if showValidation && !draft.isValid && !draft.isLocked {
                        validationSection.id("validation")
                    }
                    Group {
                        photosSection
                        mainSection
                        descriptionSection
                        characteristicsSection
                    }
                    .disabled(draft.isLocked)
                    if let errorMessage {
                        Section { Label(errorMessage, systemImage: "exclamationmark.triangle.fill").foregroundStyle(Theme.pass) }
                            .id("error")
                    }
                }
                .scrollDismissesKeyboard(.interactively)
                .onChange(of: focus) { _, field in
                    guard let field else { return }
                    withAnimation { proxy.scrollTo(field, anchor: .center) }
                }
                .onChange(of: showValidation) { _, shown in
                    if shown { withAnimation { proxy.scrollTo("validation", anchor: .top) } }
                }
                .onChange(of: errorMessage) { _, message in
                    if message != nil { withAnimation { proxy.scrollTo("error", anchor: .center) } }
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbar }
            .interactiveDismissDisabled(isSaving)
            .onChange(of: draft.category) { _, _ in
                // Pas de taille choisie à la place de la boutique (SM-033).
                if let size = draft.size, !sizeOptions.contains(size) { draft.size = nil }
            }
            .onChange(of: pickerItems) { _, items in
                Task { await importPhotos(items) }
            }
            .onChange(of: replacementItem) { _, item in
                Task { await replacePhoto(with: item) }
            }
            .photosPicker(
                isPresented: Binding(get: { replacingPhotoID != nil && replacementItem == nil }, set: { if !$0 { replacingPhotoID = nil } }),
                selection: $replacementItem,
                matching: .images
            )
            .fullScreenCover(isPresented: $showCamera) {
                CameraPicker(
                    onImage: { image in
                        if let data = ImageProcessing.jpeg(from: image), draft.photoCount < GarmentDraft.maxPhotos {
                            draft.photos.append(DraftPhoto(.local(data)))
                        }
                    },
                    onDone: { showCamera = false }
                )
                .ignoresSafeArea()
            }
        }
    }

    private var title: String {
        if draft.isLocked { return "Pièce vendue" }
        if isNew { return "Nouvelle pièce" }
        return draft.status == .draft ? "Brouillon" : "Modifier la pièce"
    }

    // MARK: - Barre d'outils

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button(draft.isLocked ? "Fermer" : "Annuler") { dismiss() }.disabled(isSaving)
        }
        if !draft.isLocked {
            ToolbarItem(placement: .confirmationAction) {
                if isSaving {
                    ProgressView()
                } else {
                    Button(isDraft ? "Publier" : "Enregistrer") { save(.publish) }
                        .fontWeight(.bold)
                }
            }
            if isDraft {
                ToolbarItem(placement: .bottomBar) {
                    Button {
                        save(.draft)
                    } label: {
                        Label("Enregistrer en brouillon", systemImage: "tray.and.arrow.down")
                    }
                    .disabled(isSaving || !draft.isWorthSavingAsDraft)
                }
            }
        }
        ToolbarItemGroup(placement: .keyboard) {
            if let focus, let next = nextField(after: focus) {
                Button("Suivant") { self.focus = next }
            }
            Spacer()
            Button("Terminé") { focus = nil }
        }
    }

    private func nextField(after field: Field) -> Field? {
        let all = Field.allCases
        guard let index = all.firstIndex(of: field), index + 1 < all.count else { return nil }
        return all[index + 1]
    }

    // MARK: - Sections

    private var lockedSection: some View {
        Section {
            Label("Cette pièce est vendue : sa fiche est verrouillée pour conserver l'historique de la commande.", systemImage: "lock.fill")
                .font(.subheadline)
            Button {
                onRelist(GarmentDraft.relisting(currentGarmentSnapshot))
            } label: {
                Label("Remettre en vente (nouvelle fiche)", systemImage: "arrow.triangle.2.circlepath")
            }
        } footer: {
            Text("Une nouvelle fiche est créée en brouillon avec les mêmes informations et photos. Vérifie l'état de la pièce avant de la publier.")
        }
    }

    private var validationSection: some View {
        Section {
            ForEach(draft.missingForPublish, id: \.self) { field in
                Label(field.capitalizedLabel, systemImage: "exclamationmark.circle.fill")
                    .foregroundStyle(Theme.pass)
            }
        } header: {
            Text("Pour publier, complète")
        } footer: {
            if isDraft {
                Text("Tu peux aussi enregistrer la fiche en brouillon et la terminer plus tard.")
            }
        }
    }

    private var mainSection: some View {
        Section("Infos principales") {
            TextField("Titre (ex. Veste en jean Type III)", text: $draft.title)
                .focused($focus, equals: .title)
                .submitLabel(.next)
                .onSubmit { focus = .brand }
                .id(Field.title)
                .overlay(alignment: .trailing) { missingMark(.title) }
            TextField("Marque (facultatif)", text: $draft.brand)
                .focused($focus, equals: .brand)
                .submitLabel(.next)
                .onSubmit { focus = .price }
                .id(Field.brand)
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    TextField("Prix", text: $draft.priceEuros)
                        .keyboardType(.decimalPad)
                        .focused($focus, equals: .price)
                    Text("€").foregroundStyle(.secondary)
                    missingMark(.price)
                }
                if let priceError = draft.priceError {
                    Text(priceError).font(.caption).foregroundStyle(Theme.pass)
                }
            }
            .id(Field.price)
        }
    }

    private var descriptionSection: some View {
        Section {
            TextField("Court descriptif (affiché sur la carte)", text: $draft.summary, axis: .vertical)
                .lineLimit(2...3)
                .focused($focus, equals: .summary)
                .id(Field.summary)
                .overlay(alignment: .topTrailing) { missingMark(.summary) }
            TextField("Description complète (facultatif)", text: $draft.details, axis: .vertical)
                .lineLimit(3...8)
                .focused($focus, equals: .details)
                .id(Field.details)
            TextField("Mesures (ex. Épaules 46 cm · Longueur 62 cm)", text: $draft.measurements, axis: .vertical)
                .focused($focus, equals: .measurements)
                .id(Field.measurements)
        } header: {
            Text("Description")
        } footer: {
            Text("Court descriptif : \(draft.summary.count)/120 caractères conseillés.")
        }
    }

    private var characteristicsSection: some View {
        Section {
            optionalPicker("Catégorie", selection: $draft.category, field: .category, options: GarmentCategory.allCases) { $0.label }
            if draft.category == nil {
                LabeledContent("Taille") {
                    Text("Choisis d'abord la catégorie").foregroundStyle(.secondary)
                }
            } else {
                optionalPicker("Taille", selection: $draft.size, field: .size, options: sizeOptions) {
                    $0 == SizeCatalog.oneSize ? "Taille unique" : $0
                }
            }
            optionalPicker("Genre", selection: $draft.gender, field: .gender, options: Gender.allCases) { $0.label }
            optionalPicker("État", selection: $draft.condition, field: .condition, options: GarmentCondition.allCases) { $0.label }
            optionalPicker("Couleur", selection: $draft.color, field: .color, options: GarmentColor.allCases) { $0.label }
        } header: {
            Text("Caractéristiques")
        } footer: {
            Text("Aucun choix n'est fait à ta place : sélectionne chaque caractéristique.")
        }
    }

    private func optionalPicker<Value: Hashable>(
        _ label: String,
        selection: Binding<Value?>,
        field: GarmentField,
        options: [Value],
        title: @escaping (Value) -> String
    ) -> some View {
        Picker(selection: selection) {
            Text("Choisir…").tag(Value?.none)
            ForEach(options, id: \.self) { option in
                Text(title(option)).tag(Value?.some(option))
            }
        } label: {
            HStack(spacing: 4) {
                Text(label)
                missingMark(field)
            }
        }
    }

    @ViewBuilder
    private func missingMark(_ field: GarmentField) -> some View {
        if showValidation && draft.missingForPublish.contains(field) {
            Image(systemName: "exclamationmark.circle.fill")
                .foregroundStyle(Theme.pass)
                .accessibilityLabel("Obligatoire")
        }
    }

    // MARK: - Photos (SM-034)

    private var photosSection: some View {
        Section {
            if !draft.photos.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(Array(draft.photos.enumerated()), id: \.element.id) { index, photo in
                            photoTile(photo, index: index)
                        }
                    }
                    .padding(.vertical, 6)
                }
            }
            if draft.photoCount < GarmentDraft.maxPhotos {
                PhotosPicker(
                    selection: $pickerItems,
                    maxSelectionCount: GarmentDraft.maxPhotos - draft.photoCount,
                    matching: .images
                ) {
                    Label("Ajouter depuis la photothèque", systemImage: "photo.on.rectangle.angled")
                }
                if UIImagePickerController.isSourceTypeAvailable(.camera) {
                    Button {
                        showCamera = true
                    } label: {
                        Label("Prendre une photo", systemImage: "camera.fill")
                    }
                }
            }
        } header: {
            HStack {
                Text("Photos (\(draft.photoCount)/\(GarmentDraft.maxPhotos))")
                missingMark(.photos)
            }
        } footer: {
            Text("\(GarmentDraft.minPhotos) photos minimum pour publier. La photo principale (★) est celle de la carte. Touche une photo pour la déplacer, la remplacer ou la supprimer.")
        }
    }

    private func photoTile(_ photo: DraftPhoto, index: Int) -> some View {
        Menu {
            if index > 0 {
                Button { withAnimation { draft.makeMain(photo.id) } } label: {
                    Label("Photo principale", systemImage: "star.fill")
                }
                Button { withAnimation { draft.move(photo.id, by: -1) } } label: {
                    Label("Déplacer à gauche", systemImage: "arrow.left")
                }
            }
            if index < draft.photos.count - 1 {
                Button { withAnimation { draft.move(photo.id, by: 1) } } label: {
                    Label("Déplacer à droite", systemImage: "arrow.right")
                }
            }
            Button { replacingPhotoID = photo.id } label: {
                Label("Remplacer", systemImage: "arrow.triangle.2.circlepath")
            }
            Button(role: .destructive) { withAnimation { draft.remove(photo.id) } } label: {
                Label("Supprimer", systemImage: "trash")
            }
        } label: {
            photoImage(photo)
                .frame(width: 84, height: 105)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(index == 0 ? Theme.accent : Color.clear, lineWidth: 3)
                )
                .overlay(alignment: .topLeading) {
                    Text(index == 0 ? "★" : "\(index + 1)")
                        .font(.caption2.weight(.black))
                        .foregroundStyle(.white)
                        .frame(minWidth: 20, minHeight: 20)
                        .background(index == 0 ? Theme.accent : Theme.ink.opacity(0.7), in: Circle())
                        .padding(4)
                }
        }
        .accessibilityLabel(index == 0 ? "Photo principale" : "Photo \(index + 1)")
    }

    @ViewBuilder
    private func photoImage(_ photo: DraftPhoto) -> some View {
        switch photo.content {
        case .existing(let source):
            PhotoView(source: source, compact: true)
        case .local(let data):
            if let image = UIImage(data: data) {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Color.gray
            }
        }
    }

    private func importPhotos(_ items: [PhotosPickerItem]) async {
        guard !items.isEmpty else { return }
        for item in items {
            guard draft.photoCount < GarmentDraft.maxPhotos,
                  let data = try? await item.loadTransferable(type: Data.self),
                  let image = UIImage(data: data),
                  let jpeg = ImageProcessing.jpeg(from: image) else { continue }
            draft.photos.append(DraftPhoto(.local(jpeg)))
        }
        pickerItems = []
    }

    private func replacePhoto(with item: PhotosPickerItem?) async {
        defer {
            replacementItem = nil
            replacingPhotoID = nil
        }
        guard let item, let photoID = replacingPhotoID,
              let data = try? await item.loadTransferable(type: Data.self),
              let image = UIImage(data: data),
              let jpeg = ImageProcessing.jpeg(from: image) else { return }
        draft.replace(photoID, with: jpeg)
    }

    // MARK: - Tailles

    private var sizeOptions: [String] {
        var options: [String]
        switch draft.category {
        case .shoes?: options = SizeCatalog.shoes
        case .bags?, .accessories?: options = [SizeCatalog.oneSize]
        case .jeans?, .trousers?, .shorts?: options = SizeCatalog.waist + SizeCatalog.clothing
        case nil: options = []
        default: options = SizeCatalog.clothing
        }
        if let size = draft.size, !options.contains(size), draft.id != nil, draft.category != nil {
            options.insert(size, at: 0)
        }
        return options
    }

    // MARK: - Enregistrement

    /// Pièce telle qu'affichée (pour « Remettre en vente »).
    private var currentGarmentSnapshot: Garment {
        store.adminGarments.first { $0.id == draft.id } ?? Garment(
            id: draft.id ?? "",
            title: draft.title,
            brand: draft.brand,
            summary: draft.summary,
            details: draft.details,
            measurements: draft.measurements.isEmpty ? nil : draft.measurements,
            size: draft.size ?? "",
            gender: draft.gender ?? .unisex,
            category: draft.category ?? .accessories,
            condition: draft.condition ?? .good,
            color: draft.color ?? .multicolor,
            priceCents: draft.priceCents ?? 0,
            photos: draft.photos.compactMap {
                if case .existing(let source) = $0.content { return source }
                return nil
            },
            cartCount: 0,
            status: .sold
        )
    }

    private func save(_ mode: GarmentSaveMode) {
        focus = nil
        errorMessage = nil
        if mode == .publish && !draft.isValid {
            withAnimation { showValidation = true }
            Haptics.warning()
            return
        }
        isSaving = true
        Task {
            do {
                _ = try await store.saveGarment(draft, mode: mode)
                Haptics.success()
                if mode == .draft {
                    store.post(Notice(kind: .info, title: "Brouillon enregistré", message: "Il reste invisible des clients jusqu'à sa publication."))
                }
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
                Haptics.error()
            }
            isSaving = false
        }
    }
}

/// Redimensionne et compresse les photos avant l'envoi.
enum ImageProcessing {
    static func jpeg(from image: UIImage, maxDimension: CGFloat = 1600, quality: CGFloat = 0.8) -> Data? {
        let size = image.size
        let scale = min(1, maxDimension / max(size.width, size.height))
        let target = CGSize(width: (size.width * scale).rounded(), height: (size.height * scale).rounded())
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        let resized = UIGraphicsImageRenderer(size: target, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: target))
        }
        return resized.jpegData(compressionQuality: quality)
    }
}

/// Appareil photo (UIKit) pour prendre une pièce en photo directement.
struct CameraPicker: UIViewControllerRepresentable {
    let onImage: (UIImage) -> Void
    let onDone: () -> Void

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let parent: CameraPicker

        init(parent: CameraPicker) { self.parent = parent }

        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            if let image = info[.originalImage] as? UIImage { parent.onImage(image) }
            parent.onDone()
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            parent.onDone()
        }
    }
}
