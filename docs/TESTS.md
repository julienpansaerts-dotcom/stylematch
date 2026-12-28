# Tests à réaliser à deux (rapport n°001)

Ces tests demandent **deux iPhones avec deux comptes clients différents**
(A et B). Il faut aussi **le compte boutique**, sur l'un des deux iPhones ou sur
un troisième. Tous utilisent la dernière version TestFlight.

Carte de test Stripe : `4242 4242 4242 4242`, une date future et un CVC
quelconque.

Avant de commencer :
- publie 3 pièces de test dans la Boutique (P1, P2, P3) ;
- règle le seuil HOT sur **2** (Boutique › ⚙️ Réglages) pour T16.

---

## T01 — Réservation temporaire

**Durée de réservation : 35 minutes.** C'est le temps laissé pour payer sur la
page Stripe, plus une marge.

1. A met P1 dans son panier et touche **Payer**. La page de paiement s'ouvre :
   ne paie pas.
2. Sur l'iPhone de B : P1 affiche « En cours d'achat ». Si B essaie de l'ajouter
   au panier, un message lui dit que quelqu'un est en train de la payer.
3. Dans la Boutique : P1 est « Paiement en cours ».
4. A ferme la page de paiement sans payer.
5. **Attendu** : en quelques secondes, P1 redevient normale chez B, et
   « En vente » dans la Boutique. B peut l'ajouter.
6. Variante : A ouvre le paiement puis quitte l'app sans fermer la page.
   **Attendu** : P1 est libérée au plus tard 35 minutes après.

✅ / ❌ :

## T02 — Achats simultanés

1. A et B mettent tous les deux P2 dans leur panier.
2. Comptez « 3, 2, 1 » et touchez **Payer** en même temps.
3. **Attendu** :
   - un seul des deux arrive sur la page de paiement Stripe ;
   - l'autre voit « Quelqu'un est plus rapide… » ou « Trop tard… 💔 », avec
     « Tu n'as pas été débité ».
4. Celui qui a la page de paiement paie.
5. **Attendu** : une seule commande, dans Boutique › Commandes. Dans Stripe
   (mode test › Paiements), un seul paiement réussi pour P2.

✅ / ❌ :

## T08 — Synchronisation des articles vendus

1. A et B mettent P3 dans leur panier. La Boutique est ouverte sur l'onglet
   Pièces.
2. A achète P3.
3. **Attendu, sans toucher à l'écran ni actualiser** :
   - chez B, P3 disparaît du panier avec le message « Trop tard » ;
   - P3 n'apparaît plus dans Découvrir chez B ;
   - dans la Boutique, P3 passe « Paiement en cours » puis « Vendue » ;
   - la commande apparaît dans Boutique › Commandes.

✅ / ❌ :

## T16 — Panier et popularité

Seuil HOT réglé sur 2.

1. A met P1 dans son panier : chez B, P1 affiche « 1 personne l'a dans son
   panier », sans HOT.
2. B met aussi P1 dans son panier : **attendu**, P1 devient HOT (cadre et badge)
   chez A et chez B, sans actualiser.
3. A retire P1 de son panier : **attendu**, P1 n'est plus HOT.
4. B ferme complètement l'app et la rouvre : **attendu**, P1 est toujours dans
   son panier.
5. B se déconnecte puis se reconnecte : **attendu**, son panier est intact.
6. Le compteur affiché dans la Boutique (nombre de paniers) est exact à chaque
   étape.

✅ / ❌ :

---

Note les résultats (✅ / ❌ avec une capture d'écran si possible) et
renvoie-les : chaque ❌ sera corrigé avec son identifiant T.
