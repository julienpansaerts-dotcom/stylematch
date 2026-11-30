// Prépare un paiement : réserve les pièces (35 min), puis crée une session
// Stripe Checkout (page de paiement hébergée par Stripe : carte bancaire,
// Apple Pay) du montant exact calculé par la base. L'app ouvre l'URL de la
// session et attend que le webhook crée la commande.
import { adminClient, env, HttpError, json, requireUser, serve, stripeClient } from "../_shared/clients.ts";

type DeliveryMethod = "home" | "relayPoint";

interface CreatePaymentRequest {
  garment_ids: string[];
  delivery_method: DeliveryMethod;
}

interface Reservation {
  reserved: string[];
  unavailable: string[];
  subtotal_cents: number;
  shipping_cents: number;
  service_fee_cents: number;
  total_cents: number;
}

// Durée de la session Checkout (le minimum autorisé par Stripe est 30 min).
const SESSION_MINUTES = 31;

serve(async (req) => {
  const user = await requireUser(req);
  const body = (await req.json()) as Partial<CreatePaymentRequest>;
  const garmentIds = Array.isArray(body.garment_ids) ? body.garment_ids.filter((id) => typeof id === "string") : [];
  const method: DeliveryMethod = body.delivery_method === "relayPoint" ? "relayPoint" : "home";
  if (garmentIds.length === 0 || garmentIds.length > 50) {
    throw new HttpError(400, "Panier invalide.");
  }

  const admin = adminClient();
  const { data: profile, error: profileError } = await admin
    .from("profiles")
    .select("first_name, last_name, address_line1, address_line2, postal_code, city, country, relay_point")
    .eq("id", user.id)
    .single();
  if (profileError || !profile) throw new HttpError(400, "Profil introuvable.");
  if (!profile.address_line1 || !profile.postal_code || !profile.city) {
    throw new HttpError(400, "Complète ton adresse de livraison dans ton profil.");
  }
  if (method === "relayPoint" && !profile.relay_point) {
    throw new HttpError(400, "Choisis un point relais dans ton profil.");
  }

  const { data: reservationData, error: reserveError } = await admin.rpc("reserve_garments", {
    p_buyer: user.id,
    p_garment_ids: garmentIds,
    p_method: method,
  });
  if (reserveError) throw reserveError;
  const reservation = reservationData as Reservation;

  if (reservation.reserved.length === 0) {
    return json({ payment_reference: null, checkout_url: null, ...reservation });
  }

  const release = () =>
    admin.rpc("release_garments", { p_buyer: user.id, p_garment_ids: reservation.reserved });

  // Détail de la commande affiché sur la page de paiement Stripe.
  const { data: garments, error: garmentsError } = await admin
    .from("garments")
    .select("id, title, brand, size, price_cents")
    .in("id", reservation.reserved);
  if (garmentsError || !garments) {
    await release();
    throw garmentsError ?? new HttpError(500, "Pièces introuvables.");
  }
  const lineItems = garments.map((garment) => ({
    quantity: 1,
    price_data: {
      currency: "eur",
      unit_amount: garment.price_cents,
      product_data: {
        name: garment.title,
        description: [garment.brand, `Taille ${garment.size}`].filter(Boolean).join(" · "),
      },
    },
  }));
  lineItems.push({
    quantity: 1,
    price_data: {
      currency: "eur",
      unit_amount: reservation.shipping_cents,
      product_data: {
        name: method === "home" ? "Livraison à domicile" : "Livraison en point relais",
        description: "",
      },
    },
  });
  if (reservation.service_fee_cents > 0) {
    lineItems.push({
      quantity: 1,
      price_data: {
        currency: "eur",
        unit_amount: reservation.service_fee_cents,
        product_data: { name: "Protection acheteur", description: "" },
      },
    });
  }
  for (const item of lineItems) {
    if (!item.price_data.product_data.description) delete (item.price_data.product_data as { description?: string }).description;
  }
  const lineTotal = lineItems.reduce((sum, item) => sum + item.price_data.unit_amount, 0);
  if (lineTotal !== reservation.total_cents) {
    await release();
    throw new Error(`Total incohérent : ${lineTotal} ≠ ${reservation.total_cents}`);
  }

  const returnURL = `${env("SUPABASE_URL")}/functions/v1/checkout-return`;
  const metadata = { buyer_id: user.id, garment_ids: reservation.reserved.join(",") };
  const stripe = stripeClient();
  let session;
  try {
    session = await stripe.checkout.sessions.create({
      mode: "payment",
      line_items: lineItems,
      customer_email: user.email ?? undefined,
      locale: "fr",
      expires_at: Math.floor(Date.now() / 1000) + SESSION_MINUTES * 60,
      success_url: `${returnURL}?statut=paye`,
      cancel_url: `${returnURL}?statut=annule`,
      metadata,
      payment_intent_data: {
        description: `StyleMatch – ${reservation.reserved.length} pièce(s)`,
        metadata,
      },
    });
  } catch (error) {
    await release();
    throw error;
  }
  if (!session.url) {
    await release();
    throw new Error("Stripe n'a pas renvoyé d'URL de paiement.");
  }

  const { error: insertError } = await admin.from("payments").insert({
    payment_intent: session.id,
    buyer_id: user.id,
    garment_ids: reservation.reserved,
    amount_cents: reservation.total_cents,
    delivery_method: method,
    shipping_address: {
      line1: profile.address_line1,
      line2: profile.address_line2,
      postal_code: profile.postal_code,
      city: profile.city,
      country: profile.country,
    },
    relay_point: method === "relayPoint" ? profile.relay_point : "",
    buyer_name: `${profile.first_name} ${profile.last_name}`.trim(),
  });
  if (insertError) {
    await stripe.checkout.sessions.expire(session.id).catch(() => undefined);
    await release();
    throw insertError;
  }

  return json({
    payment_reference: session.id,
    checkout_url: session.url,
    ...reservation,
  });
});
