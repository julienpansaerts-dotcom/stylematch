import Foundation

/// Compte connecté.
struct Account: Equatable, Sendable {
    let id: String
    let email: String
    /// La boutique (seul vendeur) : accès à l'onglet Boutique.
    let isAdmin: Bool
    /// Double authentification activée (application d'authentification validée).
    var hasMFA = false
    /// Code de double authentification saisi pour cette session.
    var isMFAVerified = false

    /// Connecté, mais le code de l'application d'authentification reste à saisir.
    var needsMFACode: Bool { hasMFA && !isMFAVerified }
}

/// Inscription d'une application d'authentification (Google Authenticator,
/// Authy, Mots de passe d'iOS…).
struct MFAEnrollment: Sendable, Equatable {
    let factorID: String
    /// Clé à saisir à la main si le QR code ne peut pas être scanné.
    let secret: String
    /// Lien otpauth:// (QR code et ouverture directe dans l'application).
    let uri: String
}

/// Connexion des utilisateurs (Apple ou code reçu par e-mail).
protocol AuthProvider: Sendable {
    /// Émet le compte courant (nil = déconnecté) puis chaque changement.
    func accountChanges() async -> AsyncStream<Account?>
    func signInWithApple(idToken: String, nonce: String, fullName: PersonNameComponents?) async throws
    func sendEmailCode(to email: String) async throws
    func verifyEmailCode(email: String, code: String) async throws
    func signOut() async throws
    /// Supprime définitivement le compte (exigence App Store).
    func deleteAccount() async throws

    // MARK: Double authentification (SM-002)
    /// Commence l'inscription d'une application d'authentification.
    func startMFAEnrollment() async throws -> MFAEnrollment
    /// Valide l'inscription avec un premier code à 6 chiffres.
    func confirmMFAEnrollment(_ enrollment: MFAEnrollment, code: String) async throws
    /// Saisie du code à la connexion.
    func verifyMFA(code: String) async throws
    /// Désactive la double authentification (session déjà validée par code).
    func disableMFA() async throws
}

/// Mode démo : toujours connecté avec un compte « boutique » pour tout essayer.
actor DemoAuthProvider: AuthProvider {
    static let demoAccount = Account(id: "demo", email: "demo@stylematch.app", isAdmin: true)

    private var account: Account? = DemoAuthProvider.demoAccount
    private var continuations: [UUID: AsyncStream<Account?>.Continuation] = [:]

    init(signedIn: Bool = true) {
        account = signedIn ? DemoAuthProvider.demoAccount : nil
    }

    func accountChanges() -> AsyncStream<Account?> {
        let id = UUID()
        let (stream, continuation) = AsyncStream.makeStream(of: Account?.self)
        continuations[id] = continuation
        continuation.yield(account)
        continuation.onTermination = { [weak self] _ in
            Task { await self?.remove(id) }
        }
        return stream
    }

    func signInWithApple(idToken: String, nonce: String, fullName: PersonNameComponents?) async throws {
        set(DemoAuthProvider.demoAccount)
    }

    func sendEmailCode(to email: String) async throws {}

    func verifyEmailCode(email: String, code: String) async throws {
        set(Account(id: "demo", email: email, isAdmin: true))
    }

    func signOut() async throws { set(nil) }

    func deleteAccount() async throws { set(nil) }

    // Double authentification simulée : le code « 123456 » est accepté.
    static let demoMFACode = "123456"

    func startMFAEnrollment() async throws -> MFAEnrollment {
        MFAEnrollment(
            factorID: "demo-factor",
            secret: "JBSWY3DPEHPK3PXP",
            uri: "otpauth://totp/StyleMatch:demo?secret=JBSWY3DPEHPK3PXP&issuer=StyleMatch"
        )
    }

    func confirmMFAEnrollment(_ enrollment: MFAEnrollment, code: String) async throws {
        try checkDemoCode(code)
        update { $0.hasMFA = true; $0.isMFAVerified = true }
    }

    func verifyMFA(code: String) async throws {
        try checkDemoCode(code)
        update { $0.isMFAVerified = true }
    }

    func disableMFA() async throws {
        update { $0.hasMFA = false; $0.isMFAVerified = false }
    }

    private func checkDemoCode(_ code: String) throws {
        guard code == DemoAuthProvider.demoMFACode else {
            throw MarketplaceError.server("Code incorrect. En mode démo, le code est \(DemoAuthProvider.demoMFACode).")
        }
    }

    private func update(_ change: (inout Account) -> Void) {
        guard var current = account else { return }
        change(&current)
        set(current)
    }

    private func set(_ newAccount: Account?) {
        account = newAccount
        for continuation in continuations.values { continuation.yield(newAccount) }
    }

    private func remove(_ id: UUID) { continuations[id] = nil }
}
