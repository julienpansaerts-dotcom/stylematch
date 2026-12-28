import Foundation

/// Configuration du backend.
///
/// Ces valeurs sont **publiques par nature** (clé « anon » Supabase protégée par
/// la RLS) : elles peuvent être dans l'app. Le paiement passe par la page
/// Stripe Checkout créée par le serveur : aucune clé Stripe dans l'app.
/// Le workflow TestFlight les remplit à partir des *variables* GitHub du dépôt
/// (Settings › Secrets and variables › Actions › Variables) via
/// `.github/scripts/write-app-config.sh`.
///
/// Tant que `supabaseURL` est vide, l'app tourne en **mode démo** (données simulées).
enum AppConfig {
    static let supabaseURL = ""
    static let supabaseAnonKey = ""
    /// Adresse e-mail du support (aide à la connexion). Vide = pas de bouton « Écrire ».
    static let supportEmail = ""

    static var isBackendConfigured: Bool {
        URL(string: supabaseURL) != nil && !supabaseURL.isEmpty && !supabaseAnonKey.isEmpty
    }
}
