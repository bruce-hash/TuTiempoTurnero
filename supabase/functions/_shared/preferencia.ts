// Armado del cobro en Mercado Pago (F1 · R0): un solo lugar para lo que hoy hace mp-create-preference, así lo usan igual
// las reservas con cuenta y, más adelante, las de invitados (F3) y las cuentas secundarias (F2), sin copiarlo.
// Quien llama ya validó que los turnos son holds vigentes de quien paga y del mismo prestador. El monto SIEMPRE sale de
// la base (book_slot), nunca del navegador.
import { accountById, accountToken, activeAccount, env, MP_API, must } from "./util.ts";

// deno-lint-ignore no-explicit-any
type Db = any;

export type HoldRow = {
  id: number;
  provider_id: number;
  deposit: number;
  client_fee: number | null;
  mp_fee: number | null;
  paid_wallet: number;
  service_name: string | null;
  charge_account_id?: number | null;
  hold_expires_at: string;
};

export type Opened =
  | { ok: true; init_point: string; token: string; booking: number }
  | { ok: false; error: string; status: number };

export async function openPreference(
  db: Db,
  ids: number[],
  rows: HoldRow[],
  opts: { payerEmail?: string | null; metadata: Record<string, unknown>; app?: boolean },
): Promise<Opened> {
  const pid = rows[0].provider_id;
  // Todo sale de la base (book_slot): seña de cada turno + comisión de TuTiempo + lo que se suma por Mercado Pago (D30).
  // marketplace_fee es solo la comisión de TuTiempo: lo de Mercado Pago lo descuenta Mercado Pago del lado del prestador.
  const fee = rows.reduce((a, b) => a + (b.client_fee ?? 0), 0);
  const mpFee = rows.reduce((a, b) => a + (b.mp_fee ?? 0), 0);
  const amount = rows.reduce((a, b) => a + b.deposit - b.paid_wallet, 0) + fee + mpFee;
  if (amount <= 0) return { ok: false, error: "nothing_to_pay", status: 409 };

  // Se cobra con la llave de la cuenta que la base fijó en el turno al reservar (bookings.charge_account_id, 3d: la
  // secundaria del integrante) o, si es null, la principal del prestador: la seña entra directo a esa cuenta de Mercado
  // Pago. Una sola cuenta por cobro (checkout_open lo vuelve a verificar). Una cuenta desconectada (solo devoluciones y
  // consultas) o una secundaria sin confirmar nunca crea cobros: sin respaldo hacia otra cuenta.
  const charge = [...new Set(rows.map((b) => b.charge_account_id ?? null))];
  if (charge.length !== 1) return { ok: false, error: "bad_checkout", status: 409 };
  const [found, provRes] = await Promise.all([
    charge[0] == null ? activeAccount(db, pid) : accountById(db, charge[0]),
    db.from("providers").select("name, status").eq("id", pid).single(),
  ]);
  const acc = found && found.provider_id === pid && found.status === "active" && (found.is_primary !== false || !!found.confirmed_at) ? found : null;
  const prov = must("leer el nombre del prestador", provRes) as { name?: string; status?: string } | null;
  // D43 (10/11): un profesional suspendido (o no activo) no cobra señas, aunque la reserva se haya hecho antes. Si igual
  // llega un pago, confirm_payment_core lo devuelve (provider_suspended).
  if (prov?.status !== "active") return { ok: false, error: "provider_not_available", status: 409 };
  const token = await accountToken(db, acc, { charge: true });
  if (!acc || !token) return { ok: false, error: "provider_mp_not_connected", status: 409 };

  const site = env("SITE_URL");
  const expires = rows.map((b) => b.hold_expires_at).sort()[0];
  // Paso 1 (v4): el cobro queda anotado con un token de regreso. La vuelta lleva a la pantalla del turno con ese token:
  // muestra el estado del pago aunque el navegador no tenga la sesión (por ejemplo, desde la app instalada) y, si el
  // aviso de Mercado Pago no llega, mp-reconcile le pregunta a Mercado Pago por este cobro.
  const back = must("anotar el cobro", await db.rpc("checkout_open", { p_booking_ids: ids, p_account: acc.id })) as string;
  // 4/11: desde la app instalada la vuelta lleva app=1. En iOS, Mercado Pago la abre en Safari, que no tiene la sesión de
  // la app: la pantalla de regreso muestra el estado y pide volver a la app, que confirma sola con el cobro que guardó.
  const app = opts.app === true ? "&app=1" : "";
  const ret = (st: string) => `${site}/turno/${ids[0]}?pago=${back}&mp=${st}${app}`;
  const pref = {
    items: [{ id: String(ids[0]), title: `Seña + comisión · ${rows[0].service_name ?? "Turno"} · ${prov?.name ?? ""}`.slice(0, 250), quantity: 1, unit_price: amount, currency_id: "ARS" }],
    external_reference: ids.join(","),
    marketplace_fee: fee,                 // comisión de TuTiempo: va a la cuenta de TuTiempo (dueña de MP_CLIENT_ID)
    binary_mode: true,                    // aprobado o rechazado al instante (nada de pagos "pendientes" que vencen el horario)
    payment_methods: { excluded_payment_types: [{ id: "ticket" }, { id: "atm" }] },   // sin efectivo en Rapipago/Pago Fácil
    // el aviso dice qué cuenta cobró: así se consulta (y se devuelve) con su llave aunque el prestador reconecte otra.
    // source_news=webhooks (H06, 11/11): solo los avisos con formato Webhooks (data.id, firmados con la clave de
    // Webhooks); sin esto Mercado Pago manda también los IPN viejos (id/topic), que no validan con esa clave.
    notification_url: `${env("SUPABASE_URL")}/functions/v1/mp-webhook?provider=${pid}&account=${acc.id}&source_news=webhooks`,
    back_urls: { success: ret("success"), pending: ret("pending"), failure: ret("failure") },
    auto_return: "approved",
    expires: true,
    expiration_date_to: expires,
    payer: { email: opts.payerEmail },
    statement_descriptor: "TUTIEMPO",
    metadata: opts.metadata,
  };
  // R-C1 (3d): la clave de idempotencia incluye la cuenta: los mismos turnos cobrados con otra cuenta son otro cobro
  const r = await fetch(`${MP_API}/checkout/preferences`, {
    method: "POST",
    headers: { "Content-Type": "application/json", Authorization: `Bearer ${token}`, "X-Idempotency-Key": `pref-${acc.id}-${ids.join("-")}` },
    body: JSON.stringify(pref),
  });
  const mp = await r.json();
  if (!r.ok) { console.error("MP preference error", r.status, mp); return { ok: false, error: "mp_error", status: 502 }; }
  // solo referencia: si no se guarda, el pago igual se confirma por external_reference (se loguea y sigue)
  const up = await db.from("bookings").update({ mp_preference_id: mp.id }).in("id", ids);
  if (up.error) console.error("db: falló guardar mp_preference_id", JSON.stringify({ code: up.error.code, message: up.error.message }));
  // el token de regreso también vuelve a la app (es el cobro del mismo usuario): la app instalada lo guarda para
  // confirmar el pago al volver a primer plano, aunque la vuelta de Mercado Pago se abra en otro navegador
  return { ok: true, init_point: mp.init_point, token: back, booking: ids[0] };
}
