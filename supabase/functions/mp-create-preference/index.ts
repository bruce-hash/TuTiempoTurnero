// Crea el cobro en Mercado Pago, a nombre del prestador: la seña (para el prestador) + la comisión de TuTiempo
// que paga el cliente aparte (marketplace_fee: va directo a la cuenta de TuTiempo).
// El monto SIEMPRE sale de la base (turnos en estado 'hold' del usuario), nunca del navegador.
import { admin, caller, cors, json, must } from "../_shared/util.ts";
import { openPreference } from "../_shared/preferencia.ts";

Deno.serve(async (req) => {
  const h = cors(req);
  if (req.method === "OPTIONS") return new Response("ok", { headers: h });
  if (req.method !== "POST") return json({ error: "method_not_allowed" }, 405, h);
  try {
    const user = await caller(req);
    if (!user) return json({ error: "login_required" }, 401, h);
    const body = await req.json().catch(() => ({}));
    const ids: number[] = Array.isArray(body.booking_ids) ? body.booking_ids.map(Number).filter(Number.isInteger).slice(0, 4) : [];
    if (!ids.length) return json({ error: "bad_request" }, 400, h);

    const db = admin();
    const rows = must("leer las reservas", await db.from("bookings")
      .select("id, provider_id, client_id, status, deposit, client_fee, mp_fee, paid_wallet, price, service_name, hold_expires_at, charge_account_id")
      .in("id", ids));
    const ok = (rows ?? []).filter((b) => b.client_id === user.id && b.status === "hold" && new Date(b.hold_expires_at) > new Date());
    if (ok.length !== ids.length) return json({ error: "hold_expired" }, 409, h);
    if (ok.some((b) => b.provider_id !== ok[0].provider_id)) return json({ error: "bad_request" }, 400, h);

    // el armado del cobro es el mismo para todas las reservas (_shared/preferencia.ts, F1 · R0)
    const res = await openPreference(db, ids, ok, { payerEmail: user.email, metadata: { booking_ids: ids, user_id: user.id }, app: body.app === true });
    if (!res.ok) return json({ error: res.error }, res.status, h);
    return json({ init_point: res.init_point, token: res.token, booking: res.booking }, 200, h);
  } catch (e) {
    console.error("mp-create-preference", e instanceof Error ? e.message : e);
    return json({ error: "server_error" }, 500, h);
  }
});
