import CoreImage.CIFilterBuiltins
import SwiftUI
import UIKit

// Double authentification (SM-002) et aide à la connexion (SM-001).
//
// Pas de mot de passe dans StyleMatch : on se connecte avec Apple ou avec un
// code reçu par e-mail. La double authentification ajoute un second code,
// affiché par une application d'authentification (Mots de passe d'iOS,
// Google Authenticator, Authy…). Elle est obligatoire pour la boutique.

// MARK: - Activation

/// Activation de la double authentification : QR code, clé, premier code.
struct MFASetupView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    @State private var enrollment: MFAEnrollment?
    @State private var code = ""
    @State private var isWorking = false
    @State private var errorMessage: String?
    @State private var copied = false
    @FocusState private var codeFocused: Bool

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("À chaque connexion, en plus du code reçu par e-mail ou de « Se connecter avec Apple », tu saisiras un code à 6 chiffres affiché par une application d'authentification.")
                        .font(.subheadline)
                }

                if let enrollment {
                    Section {
                        if let url = URL(string: enrollment.uri) {
                            Button {
                                openURL(url)
                            } label: {
                                Label("Ajouter à une app d'authentification de cet iPhone", systemImage: "key.viewfinder")
                            }
                        }
                        if let qr = QRCode.image(for: enrollment.uri) {
                            HStack {
                                Spacer()
                                Image(uiImage: qr)
                                    .interpolation(.none)
                                    .resizable()
                                    .frame(width: 180, height: 180)
                                    .accessibilityLabel("QR code à scanner avec une application d'authentification")
                                Spacer()
                            }
                            .padding(.vertical, 6)
                        }
                        HStack {
                            Text(enrollment.secret)
                                .font(.system(.footnote, design: .monospaced))
                                .textSelection(.enabled)
                            Spacer()
                            Button(copied ? "Copiée" : "Copier la clé") {
                                UIPasteboard.general.string = enrollment.secret
                                copied = true
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    } header: {
                        Text("1. Ajoute StyleMatch à ton application")
                    } footer: {
                        Text("Sur cet iPhone, le premier bouton ouvre directement l'app (Mots de passe d'iOS, Google Authenticator…). Depuis un autre appareil, scanne le QR code ou saisis la clé.")
                    }

                    Section {
                        TextField("Code à 6 chiffres", text: $code)
                            .keyboardType(.numberPad)
                            .textContentType(.oneTimeCode)
                            .font(.title3.monospacedDigit())
                            .focused($codeFocused)
                        Button {
                            confirm(enrollment)
                        } label: {
                            HStack {
                                Text("Activer la double authentification")
                                if isWorking { Spacer(); ProgressView() }
                            }
                        }
                        .disabled(code.filter(\.isNumber).count < 6 || isWorking)
                    } header: {
                        Text("2. Saisis le code affiché")
                    }
                } else {
                    Section {
                        Button {
                            start()
                        } label: {
                            HStack {
                                Label("Commencer", systemImage: "lock.shield.fill")
                                if isWorking { Spacer(); ProgressView() }
                            }
                        }
                        .disabled(isWorking)
                    }
                }

                if let errorMessage {
                    Section {
                        Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(Theme.pass)
                    }
                }
            }
            .navigationTitle("Double authentification")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Annuler") { dismiss() }
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Terminé") { codeFocused = false }
                }
            }
        }
    }

    private func start() {
        run {
            enrollment = try await store.startMFAEnrollment()
            codeFocused = true
        }
    }

    private func confirm(_ enrollment: MFAEnrollment) {
        run {
            try await store.confirmMFAEnrollment(enrollment, code: code)
            Haptics.success()
            store.post(Notice(kind: .success, title: "Compte protégé 🔐", message: "La double authentification est activée."))
            dismiss()
        }
    }

    private func run(_ action: @escaping () async throws -> Void) {
        errorMessage = nil
        isWorking = true
        Task {
            do {
                try await action()
            } catch {
                errorMessage = error.localizedDescription
                Haptics.error()
            }
            isWorking = false
        }
    }
}

// MARK: - Code à la connexion

/// Saisie du code de l'application d'authentification après la connexion.
struct MFACodeEntryView: View {
    @Environment(AppStore.self) private var store
    @State private var code = ""
    @State private var isWorking = false
    @State private var errorMessage: String?
    @State private var showHelp = false
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "lock.shield.fill")
                .font(.system(size: 48))
                .foregroundStyle(Theme.accent)
            Text("Double authentification")
                .font(.title2.weight(.bold))
            Text("Saisis le code à 6 chiffres affiché pour StyleMatch dans ton application d'authentification.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            TextField("Code à 6 chiffres", text: $code)
                .keyboardType(.numberPad)
                .textContentType(.oneTimeCode)
                .font(.title3.monospacedDigit())
                .multilineTextAlignment(.center)
                .padding(14)
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
                .focused($focused)
                .onChange(of: code) { _, newValue in
                    if newValue.filter(\.isNumber).count == 6 && !isWorking { verify() }
                }
            Button(action: verify) {
                HStack(spacing: 8) {
                    if isWorking { ProgressView().tint(.white) }
                    Text("Valider")
                }
            }
            .buttonStyle(GradientButtonStyle())
            .disabled(code.filter(\.isNumber).count < 6 || isWorking)
            if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(Theme.pass)
            }
            Button("Je n'ai plus accès à mon application") { showHelp = true }
                .font(.footnote)
            Button("Se déconnecter", role: .destructive) {
                Task { await store.signOut() }
            }
            .font(.footnote)
        }
        .onAppear { focused = true }
        .sheet(isPresented: $showHelp) { SignInHelpView(topic: .lostAuthenticator) }
    }

    private func verify() {
        errorMessage = nil
        isWorking = true
        Task {
            do {
                try await store.verifyMFA(code: code)
                Haptics.success()
            } catch {
                errorMessage = error.localizedDescription
                code = ""
                Haptics.error()
            }
            isWorking = false
        }
    }
}

// MARK: - Profil

/// Section « Sécurité » du profil : activer / désactiver la double authentification.
struct SecuritySection: View {
    @Environment(AppStore.self) private var store
    @State private var showSetup = false
    @State private var confirmDisable = false
    @State private var errorMessage: String?

    private var isEnabled: Bool { store.account?.hasMFA ?? false }

    var body: some View {
        Section {
            if isEnabled {
                Label("Double authentification activée", systemImage: "checkmark.shield.fill")
                    .foregroundStyle(Theme.like)
                if !store.isAdmin {
                    Button("Désactiver", role: .destructive) { confirmDisable = true }
                }
            } else {
                Button {
                    showSetup = true
                } label: {
                    Label("Activer la double authentification", systemImage: "lock.shield")
                }
            }
            NavigationLink {
                SignInHelpView(topic: .general)
            } label: {
                Label("Je n'arrive plus à me connecter", systemImage: "questionmark.circle")
            }
            if let errorMessage {
                Text(errorMessage).font(.footnote).foregroundStyle(Theme.pass)
            }
        } header: {
            Text("Sécurité")
        } footer: {
            Text(store.isAdmin
                 ? "Obligatoire pour le compte de la boutique."
                 : "Facultative : protège ton compte même si quelqu'un accède à ta boîte e-mail.")
        }
        .sheet(isPresented: $showSetup) { MFASetupView() }
        .confirmationDialog("Désactiver la double authentification ?", isPresented: $confirmDisable, titleVisibility: .visible) {
            Button("Désactiver", role: .destructive) {
                Task {
                    do {
                        try await store.disableMFA()
                        errorMessage = nil
                    } catch {
                        errorMessage = error.localizedDescription
                    }
                }
            }
        } message: {
            Text("Ton compte ne sera plus protégé que par ton adresse e-mail ou ton identifiant Apple.")
        }
    }
}

// MARK: - Aide à la connexion (SM-001)

/// « Je n'arrive plus à me connecter » : récupération du compte par e-mail.
struct SignInHelpView: View {
    enum Topic { case general, lostAuthenticator }

    let topic: Topic
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if topic == .general {
                    Section {
                        Text("Il n'y a pas de mot de passe sur StyleMatch : rien à oublier, rien à réinitialiser. Pour récupérer ton compte, il suffit d'avoir accès à ta boîte e-mail.")
                    }
                    Section("Je ne reçois pas le code par e-mail") {
                        Label("Vérifie l'adresse saisie, puis touche « Changer d'adresse ou renvoyer un code ».", systemImage: "envelope.badge")
                        Label("Regarde dans les courriers indésirables (spam) et l'onglet « Promotions ».", systemImage: "tray.full")
                        Label("Attends une minute entre deux demandes : un nouveau code remplace le précédent.", systemImage: "clock")
                    }
                    Section("Je me connectais avec Apple") {
                        Label("Touche « Se connecter avec Apple » avec le même identifiant Apple.", systemImage: "apple.logo")
                        Label("Si tu avais choisi « Masquer mon adresse e-mail », ton compte est lié à une adresse en @privaterelay.appleid.com : un code par e-mail à ton adresse habituelle créerait un autre compte.", systemImage: "eye.slash")
                    }
                }
                Section("J'ai perdu l'accès à mon application d'authentification") {
                    Label("Si tu as changé de téléphone, l'application d'authentification a peut-être transféré tes codes (Mots de passe d'iOS via iCloud, Google Authenticator via l'export).", systemImage: "iphone.and.arrow.forward")
                    Label("Sinon, contacte la boutique depuis l'adresse e-mail de ton compte : après vérification, elle désactive la double authentification pour que tu puisses te reconnecter.", systemImage: "person.badge.shield.checkmark")
                }
                if !AppConfig.supportEmail.isEmpty, let url = URL(string: "mailto:\(AppConfig.supportEmail)?subject=Acc%C3%A8s%20%C3%A0%20mon%20compte%20StyleMatch") {
                    Section {
                        Link(destination: url) {
                            Label("Écrire à la boutique", systemImage: "envelope.fill")
                        }
                    }
                }
            }
            .navigationTitle(topic == .general ? "Accès au compte" : "Application perdue")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("OK") { dismiss() }
                }
            }
        }
    }
}

// MARK: - Boutique

/// Onglet Boutique tant que la double authentification n'est pas activée.
struct AdminMFAGate: View {
    @State private var showSetup = false

    var body: some View {
        ContentUnavailableView {
            Label("Protège la boutique", systemImage: "lock.shield.fill")
        } description: {
            Text("Pour gérer le catalogue et les commandes, active la double authentification. Elle protège ta boutique même si quelqu'un accède à ta boîte e-mail.")
        } actions: {
            Button("Activer la double authentification") { showSetup = true }
                .buttonStyle(GradientButtonStyle())
                .frame(maxWidth: 300)
        }
        .sheet(isPresented: $showSetup) { MFASetupView() }
    }
}

// MARK: - QR code

enum QRCode {
    static func image(for text: String) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)),
              let cgImage = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return UIImage(cgImage: cgImage)
    }
}
