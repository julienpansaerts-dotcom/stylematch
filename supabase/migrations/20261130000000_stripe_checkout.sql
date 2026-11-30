-- Paiement par Stripe Checkout (page de paiement hébergée par Stripe).
--
-- Une session Checkout dure au minimum 30 minutes : la réservation des pièces
-- passe donc de 15 à 35 minutes pour couvrir toute la durée de la session.
--
-- La colonne payments.payment_intent (et orders.stripe_payment_intent) contient
-- désormais l'identifiant de la session Checkout (« cs_… ») : c'est la référence
-- du paiement partagée par l'app, la fonction create-payment et le webhook.
create or replace function reservation_ttl() returns interval
language sql immutable as $$ select interval '35 minutes' $$;

comment on column payments.payment_intent is
    'Référence Stripe du paiement : identifiant de session Checkout (cs_…).';
