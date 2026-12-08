// F3 etapa 1 (D51, D71): la reserva sin cuenta. Sin sesión y sin CAPTCHA (D51): los frenos son la seña obligatoria, los
// topes de guest_book (con candado) y la retención de 10 minutos. Todo lo decide la base; esta función solo junta la
// reserva y el cobro, con el mismo armado que las reservas con cuenta (_shared/preferencia.ts).
//  - POST {action:"book", request_id, service, start, staff, pay, addons, intake, first, last, phone, email, app}
//    → guest_book (la base valida todo y emite el enlace del navegador) y el cobro en Mercado Pago. Si el cobro no se
//      puede abrir, se sueltan los horarios (guest_release).
//  - POST {action:"pay", token, app} → «Pagar la seña» desde el enlace: los turnos que esperan el pago (guest_hold_ids)
//    y el cobro. Cualquier falla del token da el mismo error.
// Los errores son códigos (nunca dicen si un email «existe»).
import { admin, cors, json, must } from "../_shared/util.ts";
import { type HoldRow, openPreference } from "../_shared/preferencia.ts";

const CODES = [
  "guests_off", "guest_limit", "guest_needs_deposit", "hold_expired", "bad_guest_name", "bad_guest_phone", "bad_guest_email",
  "bad_pay", "bad_repeat", "bad_addon", "bad_staff", "staff_unavailable", "slot_taken", "slot_not_available", "service_not_found",
  "provider_not_available", "online_booking_off", "provider_mp_not_connected", "cash_not_allowed", "bad_request",
];
const code = (msg: string) => CODES.find((c) => msg.includes(c)) ?? "bad_request";
const HOLD_COLS = "id, provider_id, guest_id, status, deposit, client_fee, mp_fee, paid_wallet, price, service_name, hold_expires_at, charge_account_id";
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const str = (v: unknown, max: number) => (typeof v === "string" ? v.slice(0, max) : "");
const int = (v: unknown) => (Number.isInteger(Number(v)) && v !== null && v !== "" ? Number(v) : null);

type GuestHold = HoldRow & { guest_id: number | null; status: string };

Deno.serve(async (req) => {
  const h = cors(req);
  if (req.method === "OPTIONS") return new Response("ok", { headers: h });
  if (req.method !== "POST") return json({ error: "method_not_allowed" }, 405, h);
  try {
    const body = await req.json().catch(() => ({}));
    const db = admin();
    const holds = async (ids: number[]) => {
      const rows = must("leer las reservas", await db.from("bookings").select(HOLD_COLS).in("id", ids)) as GuestHold[] | null;
      return (rows ?? []).filter((b) => b.guest_id != null && b.status === "hold" && new Date(b.hold_expires_at) > new Date());
    };

    if (body.action === "book") {
      const service = int(body.service);
      const start = str(body.start, 40);
      if (!UUID.test(str(body.request_id, 40)) || service == null || !start || Number.isNaN(Date.parse(start))) {
        return json({ error: "bad_request" }, 400, h);
      }
      const addons = Array.isArray(body.addons) ? body.addons.map(int).filter((x: number | null) => x != null).slice(0, 10) : null;
      const intake = body.intake && typeof body.intake === "object" && !Array.isArray(body.intake) ? body.intake : null;
      const email = str(body.email, 254);
      const res = await db.rpc("guest_book", {
        p_request: body.request_id, p_service: service, p_start: start, p_pay: body.pay === "cash" ? "cash" : "mp",
        p_addons: addons, p_intake: intake, p_first: str(body.first, 60), p_last: str(body.last, 60),
        p_phone: str(body.phone, 40), p_email: email, p_staff: int(body.staff),
      });
      if (res.error) return json({ error: code(res.error.message ?? "") }, 409, h);
      const r = res.data as { booking_ids: number[]; amount_due: number; hold_expires_at: string; guest_token: string; status: string };
      const ids = (r.booking_ids ?? []).map(Number);
      const rows = await holds(ids);
      if (!ids.length || rows.length !== ids.length) return json({ error: "hold_expired" }, 409, h);
      const opened = await openPreference(db, ids, rows, { payerEmail: email, metadata: { booking_ids: ids, guest: true }, app: body.app === true });
      if (!opened.ok) {
        await db.rpc("guest_release", { p_guest: rows[0].guest_id });
        return json({ error: opened.error }, opened.status, h);
      }
      return json({ init_point: opened.init_point, token: opened.token, booking: opened.booking, booking_ids: ids,
                    amount_due: r.amount_due, hold_expires_at: r.hold_expires_at, guest_token: r.guest_token }, 200, h);
    }

    if (body.action === "pay") {
      const res = await db.rpc("guest_hold_ids", { p_token: str(body.token, 80) });
      const ids = ((res.data as number[] | null) ?? []).map(Number);
      const rows = ids.length ? await holds(ids) : [];
      if (res.error || !ids.length || rows.length !== ids.length) return json({ error: "hold_expired" }, 409, h);
      const g = must("leer el invitado", await db.from("booking_guests").select("email").eq("id", rows[0].guest_id).single()) as { email: string | null };
      const opened = await openPreference(db, ids, rows, { payerEmail: g?.email ?? null, metadata: { booking_ids: ids, guest: true }, app: body.app === true });
      if (!opened.ok) return json({ error: opened.error }, opened.status, h);
      return json({ init_point: opened.init_point, token: opened.token, booking: opened.booking }, 200, h);
    }

    return json({ error: "bad_request" }, 400, h);
  } catch (e) {
    console.error("guest-booking", e instanceof Error ? e.message : e);
    return json({ error: "server_error" }, 500, h);
  }
});
