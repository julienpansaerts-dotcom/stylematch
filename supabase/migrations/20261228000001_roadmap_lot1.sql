-- =====================================================================
-- Roadmap lot 1 — boutique fiable, réglages et double authentification
-- =====================================================================
--   SM-002  double authentification (TOTP) : obligatoire pour la boutique,
--           facultative pour les clients (mais respectée si activée)
--   SM-009  seuil HOT réglable par la boutique (table shop_settings)
--   SM-031  fiches vendues verrouillées + copie figée des pièces commandées
--   SM-032  contrôles avant publication (champs obligatoires, 2 photos)
--   SM-036  brouillons invisibles des clients
-- =====================================================================

-- ---------------------------------------------------------------------
-- SM-036 : un brouillon peut être incomplet
-- ---------------------------------------------------------------------
alter table garments
    alter column size        drop not null,
    alter column gender      drop not null,
    alter column category    drop not null,
    alter column condition   drop not null,
    alter column color       drop not null,
    alter column price_cents drop not null;

alter table garments drop constraint if exists garments_title_check;
alter table garments drop constraint if exists garments_price_cents_check;
alter table garments add constraint garments_title_length check (length(title) <= 120);
alter table garments add constraint garments_price_positive check (price_cents is null or price_cents > 0);
-- Hors brouillon, la fiche est toujours complète.
alter table garments add constraint garments_complete_unless_draft check (
    status::text = 'draft'
    or (length(btrim(title)) between 1 and 120
        and size is not null and gender is not null and category is not null
        and condition is not null and color is not null and price_cents > 0)
);

-- Les brouillons, comme les pièces retirées, ne sont visibles que de la boutique.
drop policy if exists "vêtements : lecture" on garments;
create policy "vêtements : lecture" on garments for select
    using (status::text not in ('withdrawn', 'draft') or is_admin());

-- La boutique choisit le statut à la création (brouillon ou publiée).
grant insert (status) on garments to authenticated;

-- ---------------------------------------------------------------------
-- SM-032 : contrôles avant publication
-- ---------------------------------------------------------------------
create or replace function min_photos_to_publish() returns integer
language sql immutable as $$ select 2 $$;

create or replace function validate_garment() returns trigger
language plpgsql as $$
declare
    v_missing   text[] := '{}';
    v_publishing boolean;
begin
    if tg_op = 'INSERT' and new.status::text not in ('draft', 'available') then
        raise exception 'Une nouvelle pièce est soit un brouillon, soit publiée.' using errcode = 'check_violation';
    end if;
    if new.status::text <> 'available' then
        return new;
    end if;

    -- Publication : création directe ou brouillon publié.
    v_publishing := tg_op = 'INSERT' or old.status::text = 'draft';

    if length(btrim(coalesce(new.title, ''))) = 0 then v_missing := array_append(v_missing, 'le titre'::text); end if;
    if new.price_cents is null then v_missing := array_append(v_missing, 'le prix'::text); end if;
    if new.category is null then v_missing := array_append(v_missing, 'la catégorie'::text); end if;
    if new.size is null then v_missing := array_append(v_missing, 'la taille'::text); end if;
    if new.gender is null then v_missing := array_append(v_missing, 'le genre'::text); end if;
    if new.condition is null then v_missing := array_append(v_missing, 'l''état'::text); end if;
    if new.color is null then v_missing := array_append(v_missing, 'la couleur'::text); end if;
    if v_publishing and length(btrim(new.summary)) = 0 then
        v_missing := array_append(v_missing, 'le court descriptif'::text);
    end if;
    if (v_publishing or new.photos is distinct from old.photos)
       and cardinality(new.photos) < min_photos_to_publish() then
        v_missing := array_append(v_missing, format('%s photos minimum', min_photos_to_publish()));
    end if;

    if cardinality(v_missing) > 0 then
        raise exception 'Pour publier la pièce, complète : %.', array_to_string(v_missing, ', ')
            using errcode = 'check_violation';
    end if;
    if new.price_cents > 10000000 then
        raise exception 'Le prix doit être inférieur à 100 000 €.' using errcode = 'check_violation';
    end if;
    return new;
end $$;

drop trigger if exists garments_validate on garments;
create trigger garments_validate
before insert or update on garments
for each row execute function validate_garment();

-- ---------------------------------------------------------------------
-- SM-031 : une fiche vendue ne change plus
-- ---------------------------------------------------------------------
create or replace function lock_sold_garment() returns trigger
language plpgsql as $$
begin
    if old.status = 'sold' and (
        new.title, new.brand, new.summary, new.details, new.measurements, new.size, new.gender,
        new.category, new.condition, new.color, new.price_cents, new.photos, new.status
    ) is distinct from (
        old.title, old.brand, old.summary, old.details, old.measurements, old.size, old.gender,
        old.category, old.condition, old.color, old.price_cents, old.photos, old.status
    ) then
        raise exception 'Cette pièce est vendue : sa fiche est verrouillée. Utilise « Remettre en vente » pour créer une nouvelle fiche.'
            using errcode = 'check_violation';
    end if;
    return new;
end $$;

drop trigger if exists garments_lock_sold on garments;
create trigger garments_lock_sold
before update on garments
for each row execute function lock_sold_garment();

-- Copie figée de la pièce au moment de l'achat : la commande garde ses
-- informations même si la fiche est ensuite remise en vente sous un autre nom.
alter table order_items add column if not exists snapshot jsonb;

create or replace function garment_snapshot(g garments) returns jsonb
language sql stable as $$
    select to_jsonb(g) - 'reserved_by' - 'reserved_until' - 'cart_count';
$$;

update order_items oi
   set snapshot = garment_snapshot(g)
  from garments g
 where g.id = oi.garment_id and oi.snapshot is null;

create or replace function finalize_payment(p_payment_intent text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
    v_payment   payments%rowtype;
    v_bought    uuid[];
    v_missing   uuid[];
    v_subtotal  integer;
    v_shipping  integer;
    v_fee       integer;
    v_order_id  uuid;
    v_refund    integer := 0;
begin
    select * into v_payment from payments where payment_intent = p_payment_intent for update;
    if not found then
        raise exception 'paiement inconnu: %', p_payment_intent;
    end if;
    if v_payment.state = 'succeeded' then
        return jsonb_build_object('order_id', v_payment.order_id, 'refund_cents', v_payment.refunded_cents, 'already_done', true);
    end if;

    perform 1 from garments where id = any(v_payment.garment_ids) order by id for update;

    select coalesce(array_agg(g.id), '{}') into v_bought
      from garments g
     where g.id = any(v_payment.garment_ids) and is_purchasable(g, v_payment.buyer_id);

    select coalesce(array_agg(x), '{}') into v_missing
      from unnest(v_payment.garment_ids) as x
     where not (x = any(v_bought));

    if cardinality(v_bought) = 0 then
        update payments set state = 'succeeded', refunded_cents = amount_cents where payment_intent = p_payment_intent;
        return jsonb_build_object('order_id', null, 'refund_cents', v_payment.amount_cents, 'missing', v_missing);
    end if;

    update garments
       set status = 'sold', sold_at = now(), reserved_by = null, reserved_until = null
     where id = any(v_bought);

    -- Retire ces pièces du panier de TOUS les utilisateurs (« Trop tard ! »).
    delete from cart_items where garment_id = any(v_bought);

    select sum(price_cents)::integer into v_subtotal from garments where id = any(v_bought);
    v_shipping := shipping_cents(v_payment.delivery_method);
    v_fee      := service_fee_cents(v_subtotal);
    v_refund   := greatest(v_payment.amount_cents - (v_subtotal + v_shipping + v_fee), 0);

    insert into orders (buyer_id, buyer_name, subtotal_cents, shipping_cents, service_fee_cents,
                        delivery_method, shipping_address, relay_point, carrier,
                        payment_summary, stripe_payment_intent)
    values (v_payment.buyer_id, v_payment.buyer_name, v_subtotal, v_shipping, v_fee,
            v_payment.delivery_method, v_payment.shipping_address, v_payment.relay_point,
            carrier_for(v_payment.delivery_method), 'Carte bancaire (Stripe)', p_payment_intent)
    returning id into v_order_id;

    insert into order_items (order_id, garment_id, price_cents, snapshot)
    select v_order_id, g.id, g.price_cents, garment_snapshot(g) from garments g where g.id = any(v_bought);

    update payments
       set state = 'succeeded', order_id = v_order_id, refunded_cents = v_refund
     where payment_intent = p_payment_intent;

    return jsonb_build_object('order_id', v_order_id, 'refund_cents', v_refund, 'missing', v_missing);
end $$;

revoke all on function finalize_payment(text) from public, anon, authenticated;
grant execute on function finalize_payment(text) to service_role;

-- ---------------------------------------------------------------------
-- SM-009 : réglages de la boutique (seuil HOT)
-- ---------------------------------------------------------------------
create table if not exists shop_settings (
    id            integer primary key default 1 check (id = 1),
    hot_threshold integer not null default 8 check (hot_threshold between 1 and 999),
    updated_at    timestamptz not null default now()
);
insert into shop_settings (id) values (1) on conflict (id) do nothing;

alter table shop_settings enable row level security;
drop policy if exists "réglages : lecture" on shop_settings;
drop policy if exists "réglages : modification (boutique)" on shop_settings;
create policy "réglages : lecture" on shop_settings for select using (true);
create policy "réglages : modification (boutique)" on shop_settings for update to authenticated
    using (is_admin()) with check (is_admin());
revoke insert, update, delete on shop_settings from anon, authenticated;
grant select on shop_settings to anon, authenticated;
grant update (hot_threshold) on shop_settings to authenticated;

create or replace function touch_shop_settings() returns trigger
language plpgsql as $$
begin
    new.updated_at := now();
    return new;
end $$;
drop trigger if exists shop_settings_touch on shop_settings;
create trigger shop_settings_touch before update on shop_settings
for each row execute function touch_shop_settings();

alter publication supabase_realtime add table shop_settings;

-- ---------------------------------------------------------------------
-- SM-002 : double authentification
-- ---------------------------------------------------------------------
-- Le compte a-t-il une application d'authentification validée ?
create or replace function has_verified_mfa(p_user uuid) returns boolean
language sql stable security definer set search_path = public, auth as $$
    select exists (select 1 from auth.mfa_factors f where f.user_id = p_user and f.status::text = 'verified');
$$;
revoke all on function has_verified_mfa(uuid) from public, anon, authenticated;
grant execute on function has_verified_mfa(uuid) to service_role;

-- Session suffisante : pas de double authentification activée, ou code validé.
create or replace function mfa_ok() returns boolean
language sql stable security definer set search_path = public as $$
    select auth.uid() is null
        or coalesce(auth.jwt() ->> 'aal', '') = 'aal2'
        or not has_verified_mfa(auth.uid());
$$;

-- La boutique doit TOUJOURS avoir validé sa double authentification.
create or replace function is_admin() returns boolean
language sql stable security definer set search_path = public as $$
    select coalesce((select p.is_admin from profiles p where p.id = auth.uid()), false)
       and coalesce(auth.jwt() ->> 'aal', '') = 'aal2';
$$;

-- Un client qui a activé la double authentification n'accède à ses données
-- qu'après avoir saisi son code (politiques « restrictives » : elles
-- s'ajoutent aux autres au lieu de les remplacer).
do $$
declare
    t text;
begin
    foreach t in array array['profiles', 'cart_items', 'swipes', 'orders', 'order_items', 'order_events'] loop
        execute format('drop policy if exists "double authentification" on %I', t);
        execute format(
            'create policy "double authentification" on %I as restrictive for all to authenticated using (mfa_ok()) with check (mfa_ok())',
            t
        );
    end loop;
end $$;

-- ---------------------------------------------------------------------
-- T08 : la boutique voit les nouvelles commandes en direct
-- ---------------------------------------------------------------------
-- (orders est déjà publiée : l'app écoute désormais aussi les INSERT.)
