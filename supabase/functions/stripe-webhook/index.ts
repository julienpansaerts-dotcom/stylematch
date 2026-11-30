// Reçoit les événements Stripe. Paiement réussi => la commande est créée et
// les pièces disparaissent de tous les paniers. Session expirée / paiement
// annulé => les pièces sont libérées. Si une pièce a échappé à l'acheteur,
// elle lui est remboursée.
//
// Événements à cocher dans Stripe (Développeurs › Webhooks) :
//   checkout.session.completed, checkout.session.expired
//   (et, pour les anciennes versions de l'app : payment_intent.succeeded,
//   payment_intent.canceled)
import Stripe from "npm:stripe@23.0.0";
import { adminClient, env, json, serve, stripeClient } from "../_shared/clients.ts";

const cryptoProvider = Stripe.createSubtleCryptoProvider();

serve(async (req) => {
  const signature = req.headers.get("Stripe-Signature");
  if (!signature) return json({ error: "Signature manquante." }, 400);

  const stripe = stripeClient();
  const payload = await req.text();
  let event: Stripe.Event;
  try {
    event = await stripe.webhooks.constructEventAsync(
      payload,
      signature,
      env("STRIPE_WEBHOOK_SECRET"),
      undefined,
      cryptoProvider,
    );
  } catch {
    return json({ error: "Signature invalide." }, 400);
  }

  const admin = adminClient();

  /** Crée la commande ; rembourse ce qui n'a pas pu être vendu. */
  async function finalize(reference: string, paymentIntentId: string | null) {
    const { data, error } = await admin.rpc("finalize_payment", { p_payment_intent: reference });
    if (error) throw error; // Stripe réessaiera automatiquement
    const result = data as { order_id: string | null; refund_cents: number; already_done?: boolean };
    if (!result.already_done && result.refund_cents > 0 && paymentIntentId) {
      await stripe.refunds.create(
        { payment_intent: paymentIntentId, amount: result.refund_cents },
        { idempotencyKey: `refund-${reference}` },
      );
    }
  }

  async function cancel(reference: string) {
    const { error } = await admin.rpc("cancel_payment", { p_payment_intent: reference });
    if (error) throw error;
  }

  switch (event.type) {
    case "checkout.session.completed":
    case "checkout.session.async_payment_succeeded": {
      const session = event.data.object as Stripe.Checkout.Session;
      if (session.payment_status === "paid") {
        const paymentIntentId = typeof session.payment_intent === "string"
          ? session.payment_intent
          : session.payment_intent?.id ?? null;
        await finalize(session.id, paymentIntentId);
      }
      break;
    }
    case "checkout.session.expired":
      await cancel((event.data.object as Stripe.Checkout.Session).id);
      break;
    case "payment_intent.succeeded": {
      // Anciennes versions de l'app (feuille de paiement native) : la référence
      // est l'identifiant du PaymentIntent. Ignoré si inconnu (paiement Checkout).
      const intent = event.data.object as Stripe.PaymentIntent;
      const { data } = await admin.from("payments").select("payment_intent").eq("payment_intent", intent.id).maybeSingle();
      if (data) await finalize(intent.id, intent.id);
      break;
    }
    case "payment_intent.canceled": {
      const intent = event.data.object as Stripe.PaymentIntent;
      await cancel(intent.id);
      break;
    }
    default:
      break;
  }
  return json({ received: true });
});
