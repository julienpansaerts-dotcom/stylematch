# Roadmap StyleMatch — suivi du rapport n°001

Les identifiants **SM-xxx** (améliorations) et **Txx** (tests) sont ceux du
rapport n°001. Chaque lot = une pull request + une version TestFlight.

Légende : ✅ fait · 🧪 fait, à vérifier sur TestFlight · ⏳ lot suivant · 📋 prévu

## Lot 1 — Fiabilité, boutique et sécurité

| ID | Sujet | État | Ce qui a été fait |
|---|---|---|---|
| SM-001 | Récupération du compte | 🧪 | Pas de mot de passe dans l'app (Apple ou code par e-mail) : rien à réinitialiser. Écran « Je n'arrive plus à me connecter » (spam, renvoi du code avec délai de 60 s, compte Apple masqué, application d'authentification perdue) + bouton « Écrire à la boutique » si `SUPPORT_EMAIL` est défini. |
| SM-002 | Double authentification | 🧪 | Code à 6 chiffres d'une application d'authentification (TOTP). Facultative pour les clients (Profil › Sécurité), **obligatoire pour la boutique**. Vérifiée aussi côté serveur : sans le code, un compte protégé ne peut ni lire ses données ni payer, et la boutique n'a aucun droit d'administration. |
| SM-005 | Compteur de filtres | 🧪 | Pastille sur l'icône : chaque choix compte (2 tailles + 1 genre = 3). Rappel dans le titre de l'écran Filtres. |
| SM-009 | Badge HOT | 🧪 | Seuil réglable dans Boutique › Réglages (appliqué en direct chez tous les clients). Bouton « C'est quoi HOT ? » sur la fiche et dans les filtres. |
| SM-013 | Chargements | 🧪 | Carte fantôme animée dans Découvrir, lignes fantômes dans la Boutique, indicateurs dans les boutons au lieu d'un écran bloquant. Respecte « Réduire les animations ». |
| SM-016 | Transparence des frais | 🧪 | Livraison et protection acheteur affichées dès la fiche et dans le panier, avec une explication. Montants calculés par le serveur (identiques à ceux facturés). ⚠️ Voir la note juridique ci-dessous. |
| SM-017 | Confirmation | 🧪 | Bouton « Voir ma commande » après un achat réussi : ouvre directement le suivi. |
| SM-022 | Numéro de suivi | 🧪 | Bouton « Copier » et lien « Suivre sur le site Mondial Relay / La Poste ». |
| SM-023 | Historique des statuts | 🧪 | Dates réelles de chaque étape. Une étape sautée est indiquée « Étape non signalée », sans date inventée. |
| SM-031 | Articles vendus | 🧪 | Fiche vendue verrouillée (serveur + app). Chaque commande garde une copie figée de la pièce au moment de l'achat. « Remettre en vente » crée une nouvelle fiche en brouillon. |
| SM-032 | Validation | 🧪 | Champs obligatoires, **2 photos minimum**, prix entre 0,01 € et 99 999 €. Liste claire de ce qui manque. Contrôlé aussi par le serveur. |
| SM-033 | Valeurs présélectionnées | 🧪 | Plus aucune valeur par défaut : catégorie, genre, taille, couleur et état sont à choisir (« Choisir… »). La taille se débloque après la catégorie. |
| SM-034 | Gestion des photos | 🧪 | Compteur X/8, photo principale (★), déplacer, remplacer, supprimer. |
| SM-035 | Clavier | 🧪 | Boutons Suivant / Terminé, clavier numérique pour le prix, défilement automatique vers le champ, clavier masqué en faisant défiler. |
| SM-036 | Brouillons | 🧪 | « Enregistrer en brouillon » : fiche incomplète possible, invisible des clients, reprise et publication plus tard. |

### Tests à réaliser ensemble (voir [TESTS.md](TESTS.md))

| ID | Sujet | État | Préparation dans le lot 1 |
|---|---|---|---|
| T01 | Réservation temporaire | 📋 à tester à deux | Durée fixée à **35 minutes**. Pendant ce temps, la pièce est marquée « En cours d'achat » chez les autres. Libérée dès que le paiement est abandonné, ou automatiquement à l'expiration. |
| T02 | Achats simultanés | 📋 à tester à deux | Le second acheteur voit « Quelqu'un est plus rapide… » (pièce en cours d'achat) ou « Trop tard » (vendue). Il n'est jamais débité : la pièce est réservée avant la page de paiement, et un paiement arrivé trop tard est remboursé automatiquement. |
| T08 | Synchronisation des articles vendus | 📋 à tester à deux | La pièce disparaît en direct du panier et de Découvrir de l'autre client. Dans la Boutique, elle passe « Paiement en cours » puis « Vendue » sans actualiser, et la nouvelle commande apparaît. |
| T16 | Panier et popularité | 📋 à tester à deux | Compteur tenu par le serveur, badge HOT mis à jour en direct, panier conservé (y compris avec la double authentification). |

### Note juridique (à traiter avec SM-027)

En Belgique, un vendeur professionnel doit déjà la garantie légale de
conformité (2 ans) et le droit de rétractation (14 jours). Facturer une
« protection acheteur » qui donnerait l'impression de payer pour ces droits peut
être considéré comme une pratique trompeuse. L'app précise que ces droits
restent gratuits. À faire valider, ou renommer en « frais de service », avant le
lancement.

## Lot 2 — Découverte et fiche article ⏳

SM-006 (écran sans résultat + alerte), SM-007 (recherche texte), SM-008 (marques,
tailles, nombre de résultats), SM-010 (photos plein écran + zoom), SM-011 (fiche
structurée), SM-012 (guide des tailles), SM-014 (tutoriel), SM-028 (favoris).

## Lot 3 — Livraison 📋

SM-018 (carte des points relais Mondial Relay), SM-019 (adresses de livraison et
de facturation), SM-020 (suivi automatique), SM-021 (étiquettes), SM-029
(adresses multiples). Développé avec le compte de test public Mondial Relay, à
remplacer par tes identifiants pro (secrets GitHub).

## Lot 4 — Service après-vente et conformité (Belgique) 📋

SM-024 (factures PDF), SM-025 (contact support), SM-026 (retours et
remboursements), SM-027 (CGV, CGU, mentions légales, confidentialité), SM-030
(préférences).

## Lot 5 — Administration avancée 📋

SM-003 (promotions), SM-004 (remise en vente par EAN), SM-037 (recherche et
filtres boutique), SM-038 (coordonnées clients), SM-039 (actions groupées et
notes), SM-040 (statistiques et export CSV), puis SM-015 (Stripe PaymentSheet
natif, si possible).
