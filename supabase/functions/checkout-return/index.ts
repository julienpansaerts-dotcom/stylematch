// Page affichée par Stripe après le paiement (ou l'abandon). L'app ferme
// d'elle-même la fenêtre de paiement dès que la commande est confirmée ; ce
// texte ne s'affiche que brièvement.
Deno.serve((req) => {
  const status = new URL(req.url).searchParams.get("statut");
  const message = status === "paye"
    ? "Paiement reçu ✅\n\nTa commande StyleMatch est en cours de confirmation.\nTu peux revenir dans l'app."
    : "Paiement annulé.\n\nAucun montant n'a été débité. Tu peux revenir dans l'app.";
  return new Response(message, { headers: { "Content-Type": "text/plain; charset=utf-8" } });
});
