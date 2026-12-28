import Foundation
import Supabase

/// Connexion via Supabase Auth : « Se connecter avec Apple » ou code à 6 chiffres
/// reçu par e-mail (pas de mot de passe, pas de lien à ouvrir).
final class SupabaseAuthProvider: AuthProvider, @unchecked Sendable {
    private let client: SupabaseClient

    init(client: SupabaseClient) {
        self.client = client
    }

    func accountChanges() async -> AsyncStream<Account?> {
        let (stream, continuation) = AsyncStream.makeStream(of: Account?.self)
        let task = Task { [client] in
            for await (_, session) in client.auth.authStateChanges {
                guard let session, !session.isExpired else {
                    continuation.yield(nil)
                    continue
                }
                let userID = session.user.id.uuidString.lowercased()
                let factors = try? await client.auth.mfa.listFactors()
                let level = try? await client.auth.mfa.getAuthenticatorAssuranceLevel()
                let rows: [AdminFlag]? = try? await client.from("profiles").select("is_admin")
                    .eq("id", value: userID).execute().value
                continuation.yield(Account(
                    id: userID,
                    email: session.user.email ?? "",
                    isAdmin: rows?.first?.is_admin ?? false,
                    hasMFA: !(factors?.totp.isEmpty ?? true),
                    isMFAVerified: level?.currentLevel == "aal2"
                ))
            }
            continuation.finish()
        }
        continuation.onTermination = { _ in task.cancel() }
        return stream
    }

    func signInWithApple(idToken: String, nonce: String, fullName: PersonNameComponents?) async throws {
        let session = try await client.auth.signInWithIdToken(
            credentials: OpenIDConnectCredentials(provider: .apple, idToken: idToken, nonce: nonce)
        )
        // Apple ne transmet le nom qu'à la toute première connexion : on le garde.
        let first = fullName?.givenName?.trimmed ?? ""
        let last = fullName?.familyName?.trimmed ?? ""
        if !first.isEmpty || !last.isEmpty {
            _ = try? await client.from("profiles")
                .update(["first_name": first, "last_name": last], returning: .minimal)
                .eq("id", value: session.user.id.uuidString.lowercased())
                .execute()
        }
    }

    func sendEmailCode(to email: String) async throws {
        try await client.auth.signInWithOTP(email: email.trimmed.lowercased())
    }

    func verifyEmailCode(email: String, code: String) async throws {
        try await client.auth.verifyOTP(email: email.trimmed.lowercased(), token: code.trimmed, type: .email)
    }

    func signOut() async throws {
        try await client.auth.signOut()
    }

    func deleteAccount() async throws {
        try await client.functions.invoke("delete-account", options: FunctionInvokeOptions(body: [String: String]()))
        try? await client.auth.signOut(scope: .local)
    }

    // MARK: - Double authentification (TOTP)

    func startMFAEnrollment() async throws -> MFAEnrollment {
        // Une inscription commencée puis abandonnée bloquerait la suivante.
        let factors = try await client.auth.mfa.listFactors()
        for factor in factors.all where factor.factorType == "totp" && factor.status == .unverified {
            _ = try? await client.auth.mfa.unenroll(params: MFAUnenrollParams(factorId: factor.id))
        }
        let response = try await client.auth.mfa.enroll(
            params: MFATotpEnrollParams(issuer: "StyleMatch", friendlyName: "StyleMatch \(Int(Date().timeIntervalSince1970))")
        )
        guard let totp = response.totp else { throw MarketplaceError.server("Inscription impossible, réessaie.") }
        return MFAEnrollment(factorID: response.id, secret: totp.secret, uri: totp.uri)
    }

    func confirmMFAEnrollment(_ enrollment: MFAEnrollment, code: String) async throws {
        try await challenge(factorID: enrollment.factorID, code: code)
    }

    func verifyMFA(code: String) async throws {
        guard let factor = try await client.auth.mfa.listFactors().totp.first else {
            throw MarketplaceError.server("Aucune application d'authentification n'est liée à ce compte.")
        }
        try await challenge(factorID: factor.id, code: code)
    }

    func disableMFA() async throws {
        for factor in try await client.auth.mfa.listFactors().totp {
            _ = try await client.auth.mfa.unenroll(params: MFAUnenrollParams(factorId: factor.id))
        }
        // Rafraîchit la session pour que l'app voie le changement.
        _ = try? await client.auth.refreshSession()
    }

    private func challenge(factorID: String, code: String) async throws {
        do {
            try await client.auth.mfa.challengeAndVerify(
                params: MFAChallengeAndVerifyParams(factorId: factorID, code: code.filter(\.isNumber))
            )
        } catch let error as AuthError {
            throw MarketplaceError.server(
                error.errorCode == .mfaVerificationFailed
                    ? "Code incorrect ou expiré. Saisis le code affiché en ce moment dans ton application."
                    : error.localizedDescription
            )
        }
    }
}

private struct AdminFlag: Decodable {
    let is_admin: Bool
}

/// Choisit le backend : Supabase s'il est configuré, sinon le mode démo.
enum Backend {
    static func make() -> (service: any MarketplaceService, auth: any AuthProvider) {
        guard AppConfig.isBackendConfigured, let url = URL(string: AppConfig.supabaseURL) else {
            return (MockMarketplaceService(), DemoAuthProvider())
        }
        let client = SupabaseClient(supabaseURL: url, supabaseKey: AppConfig.supabaseAnonKey)
        return (SupabaseMarketplaceService(client: client), SupabaseAuthProvider(client: client))
    }

    static var isDemo: Bool { !AppConfig.isBackendConfigured }
}
