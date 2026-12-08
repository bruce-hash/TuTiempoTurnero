// Prueba de las Edge Functions REALES de Mercado Pago (Bloque 1) contra la base + PostgREST locales y un Mercado Pago
// falso (mp_falso.ts). Las funciones se importan tal cual (supabase/functions/*/index.ts) y se llaman directo, sin servidor.
// Corre dentro de pruebas/entorno_e2e.mjs (que da E2E_URL, E2E_PG y E2E_SECRET):
//   npm run test:funciones
import pg from "npm:pg@8.12.0";
import { fileURLToPath } from "node:url";
import { mpFalso } from "./mp_falso.ts";
import { resendFalso } from "./resend_falso.ts";
import { pushFalso } from "./push_falso.ts";
import { b64u as b64uBytes } from "../../supabase/functions/_shared/webpush.ts";

const BASE = Deno.env.get("E2E_URL")!, PG = Deno.env.get("E2E_PG")!, SECRET = Deno.env.get("E2E_SECRET")!;
if (!BASE || !PG || !SECRET) throw new Error("Correr dentro de pruebas/entorno_e2e.mjs (npm run test:funciones)");
let F = 0;
const ok = (name: string, cond: unknown, extra = "") => {
  if (!cond) F++;
  console.log((cond ? "OK   " : "FAIL ") + name + (cond || !extra ? "" : "  → " + extra));
};

// ---------- JWT de prueba (mismo secreto que PostgREST y e2e_server) ----------
const b64u = (b: Uint8Array | string) =>
  btoa(typeof b === "string" ? b : String.fromCharCode(...b)).replace(/=+$/, "").replace(/\+/g, "-").replace(/\//g, "_");
async function jwt(payload: Record<string, unknown>) {
  const h = b64u(JSON.stringify({ alg: "HS256", typ: "JWT" })), p = b64u(JSON.stringify({ exp: Math.floor(Date.now() / 1000) + 3600, ...payload }));
  const key = await crypto.subtle.importKey("raw", new TextEncoder().encode(SECRET), { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  return `${h}.${p}.${b64u(new Uint8Array(await crypto.subtle.sign("HMAC", key, new TextEncoder().encode(`${h}.${p}`))))}`;
}
async function hmacHex(secret: string, msg: string) {
  const key = await crypto.subtle.importKey("raw", new TextEncoder().encode(secret), { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  return [...new Uint8Array(await crypto.subtle.sign("HMAC", key, new TextEncoder().encode(msg)))].map((b) => b.toString(16).padStart(2, "0")).join("");
}

// ---------- Base ----------
const db = new pg.Client({ connectionString: PG });
await db.connect();
async function q(sql: string, args: unknown[] = [], uid?: string) {
  await db.query("begin");
  try {
    if (uid) {
      await db.query("select set_config('request.jwt.claims', $1, true)", [JSON.stringify({ sub: uid, role: "authenticated" })]);
      await db.query("set local role authenticated");
    }
    const r = await db.query(sql, args);
    await db.query("commit");
    return r.rows;
  } catch (e) {
    await db.query("rollback");
    throw e;
  }
}
const one = async (sql: string, args: unknown[] = [], uid?: string) => Object.values((await q(sql, args, uid))[0] ?? {})[0] as any;

// ---------- Mercado Pago falso y funciones ----------
const mp = mpFalso();
const RESEND_KEY = "re_llave_de_prueba", rs = resendFalso(RESEND_KEY);
// Bloque C: claves VAPID de prueba (como las de npm run vapid) y un servicio de push falso
const vapidPair = await crypto.subtle.generateKey({ name: "ECDSA", namedCurve: "P-256" }, true, ["sign", "verify"]) as CryptoKeyPair;
const VAPID_PUB = b64uBytes(new Uint8Array(await crypto.subtle.exportKey("raw", vapidPair.publicKey)));
const VAPID_PRIV = (await crypto.subtle.exportKey("jwk", vapidPair.privateKey)).d!;
const ps = pushFalso(VAPID_PUB);
// 7/11 · feriados: una fuente falsa con la forma de ArgentinaDatos (GET /<año>); ferModo la hace caer o cambiar
let ferModo: "ok" | "caida" | "cambio" = "ok";
const ferLista = (y: number) => [
  { fecha: `${y}-01-01`, tipo: "inamovible", nombre: "Año nuevo" },
  { fecha: `${y}-03-23`, tipo: "puente", nombre: "Día no laborable con fines turísticos" },
  { fecha: `${y}-04-02`, tipo: "inamovible", nombre: "Día del Veterano y de los Caídos en la Guerra de Malvinas" },
  { fecha: `${y}-06-17`, tipo: "trasladable", nombre: ferModo === "cambio" ? "Paso a la Inmortalidad del Gral. Güemes (trasladado)" : "Paso a la Inmortalidad del Gral. Güemes" },
  { fecha: `${y}-04-03`, tipo: "no laborable", nombre: "Viernes Santo (no entra)" },
  { fecha: `${y}-11-20`, tipo: "provincial", nombre: "Un feriado provincial (no entra)" },
];
// 7/11 (punto 6): y el calendario de Google (.ics) como respaldo, con una observancia que no entra y una línea plegada
let icsModo: "ok" | "caida" = "caida";
const icsDe = (y: number) => [
  "BEGIN:VCALENDAR", "VERSION:2.0", "PRODID:-//Google Inc//Google Calendar 70.9054//EN",
  "BEGIN:VEVENT", `DTSTART;VALUE=DATE:${y}0101`, `DTEND;VALUE=DATE:${y}0102`, "SUMMARY:Año Nuevo", "DESCRIPTION:Feriado nacional", "END:VEVENT",
  "BEGIN:VEVENT", `DTSTART;VALUE=DATE:${y}0323`, "SUMMARY:Día no laborable con fines turísticos", "DESCRIPTION:Feriado nacional", "END:VEVENT",
  "BEGIN:VEVENT", `DTSTART;VALUE=DATE:${y}0510`, "SUMMARY:Día de la Madre", "DESCRIPTION:Observancia\\nPara ocultar las observancias\\, andá a la configuración", "END:VEVENT",
  "BEGIN:VEVENT", `DTSTART;VALUE=DATE:${y}0615`, "SUMMARY:Paso a la Inmortalidad del General Martín Miguel de Güemes (tras", " ladado)", "DESCRIPTION:Feriado nacional", "END:VEVENT",
  "END:VCALENDAR",
].join("\r\n");
const ferSrv = Deno.serve({ port: 0, hostname: "127.0.0.1", onListen() {} }, (req) => {
  const path = new URL(req.url).pathname;
  if (path === "/basic.ics") {
    if (icsModo === "caida") return new Response("caído", { status: 502 });
    const y = Number(new Intl.DateTimeFormat("en-CA", { timeZone: "America/Argentina/Buenos_Aires", year: "numeric" }).format(new Date()));
    const cal = icsDe(y).replace("END:VCALENDAR", "") + "\r\n" + icsDe(y + 1).split("\r\n").slice(3).join("\r\n");
    return new Response(cal, { headers: { "Content-Type": "text/calendar" } });
  }
  const y = Number(path.split("/").pop());
  if (ferModo === "caida") return new Response("caído", { status: 503 });
  return Response.json(ferLista(y));
});
const FER_URL = `http://127.0.0.1:${(ferSrv.addr as Deno.NetAddr).port}`;
const SITE = "http://sitio.test", WHSEC = "whsec-prueba";
const SERVICE = await jwt({ role: "service_role" });
const rnd = (n: number) => btoa(String.fromCharCode(...crypto.getRandomValues(new Uint8Array(n))));
const CRON = rnd(36), TOKENS_KEY = rnd(32), OWNER_MP = "9000";
for (const [k, v] of Object.entries({
  SUPABASE_URL: BASE, SUPABASE_SERVICE_ROLE_KEY: SERVICE, SUPABASE_ANON_KEY: await jwt({ role: "anon" }), MP_API_URL: mp.url,
  MP_WEBHOOK_SECRET: WHSEC, MP_CLIENT_ID: "cliente-tutiempo", MP_CLIENT_SECRET: "secreto-tutiempo", SITE_URL: SITE,
  CRON_SECRET: CRON, MP_TOKENS_KEY: TOKENS_KEY, MP_OWNER_USER_ID: OWNER_MP,
  RESEND_API_KEY: RESEND_KEY, EMAIL_FROM: "TuTiempo <avisos@tutiempo.com.ar>", EMAIL_REPLY_TO: "soporte@tutiempo.com.ar",
  EMAIL_API_URL: rs.url, EMAIL_GAP_MS: "0",
  HOLIDAYS_API_URL: FER_URL, HOLIDAYS_ICS_URL: FER_URL + "/basic.ics",
  VAPID_PUBLIC_KEY: VAPID_PUB, VAPID_PRIVATE_KEY: VAPID_PRIV, VAPID_SUBJECT: "mailto:contacto@tutiempo.com.ar", PUSH_TEST_ORIGINS: ps.origin,
})) Deno.env.set(k, v);
const handlers: Record<string, (req: Request) => Promise<Response>> = {};
let loading = "";
const realServe = Deno.serve.bind(Deno);   // el de verdad, para los servidores falsos de la prueba
(Deno as any).serve = (h: any) => { handlers[loading] = typeof h === "function" ? h : h.handler; return { finished: Promise.resolve(), shutdown: async () => {} }; };
for (const n of ["mp-oauth", "mp-create-preference", "mp-webhook", "mp-refunds", "mp-reconcile", "dni-cleanup", "email-send", "push-send", "holidays-sync", "guest-booking"]) {
  loading = n;
  await import(`../../supabase/functions/${n}/index.ts`);
}
const fn = (name: string, req: Request) => handlers[name](req);
const utilMod = await import("../../supabase/functions/_shared/util.ts");
async function body(res: Response) { return await res.json().catch(() => ({})); }

// sinReqId: el aviso llega sin x-request-id. completa: se firma con la plantilla entera aunque falte el encabezado.
async function webhook(pid: number, acc: number | null, payId: string, { firma = true, sinReqId = false, completa = false } = {}) {
  const ts = String(Date.now()), reqId = crypto.randomUUID();
  const texto = `id:${payId.toLowerCase()};` + (sinReqId && !completa ? "" : `request-id:${sinReqId ? "" : reqId};`) + `ts:${ts};`;
  const v1 = firma ? await hmacHex(WHSEC, texto) : "0".repeat(64);
  const u = `https://fn.test/functions/v1/mp-webhook?provider=${pid}${acc ? `&account=${acc}` : ""}&data.id=${payId}&type=payment`;
  const headers: Record<string, string> = { "x-signature": `ts=${ts},v1=${v1}`, "Content-Type": "application/json" };
  if (!sinReqId) headers["x-request-id"] = reqId;
  return fn("mp-webhook", new Request(u, { method: "POST", headers, body: JSON.stringify({ type: "payment", data: { id: payId } }) }));
}
// D67: los rechazos de antes de procesar se guardan sin número de pago (una fila por motivo y prestador): se busca por motivo
const EARLY = ["bad_signature", "stale_signature", "no_signature", "bad_request"];
const evento = async (payId: string, reason: string) => EARLY.includes(reason)
  ? Number(await one("select (count(*) > 0)::int from mp_webhook_events where mp_payment_id is null and reason = $1", [reason]))
  : Number(await one("select count(*) from mp_webhook_events where mp_payment_id = $1 and reason = $2", [payId, reason]));
const refundsRun = async (key = CRON) => fn("mp-refunds", new Request("https://fn.test/functions/v1/mp-refunds", { method: "POST", headers: { Authorization: `Bearer ${key}` } }));
async function preference(uid: string, ids: number[], extra: Record<string, unknown> = {}) {
  return fn("mp-create-preference", new Request("https://fn.test/functions/v1/mp-create-preference", {
    method: "POST", headers: { Authorization: `Bearer ${await jwt({ sub: uid, role: "authenticated" })}`, Origin: SITE, "Content-Type": "application/json" },
    body: JSON.stringify({ booking_ids: ids, ...extra }) }));
}
async function oauth(uid: string, code: string) {
  const r = await fn("mp-oauth", new Request("https://fn.test/functions/v1/mp-oauth", {
    method: "POST", headers: { Authorization: `Bearer ${await jwt({ sub: uid, role: "authenticated" })}`, Origin: SITE } }));
  const state = new URL((await body(r)).url).searchParams.get("state");
  return fn("mp-oauth", new Request(`https://fn.test/functions/v1/mp-oauth?code=${code}&state=${state}`));
}

// ---------- Datos: prestador, cliente, servicio de $10.000 (seña $5.000 + comisión $1.000) ----------
const owner = crypto.randomUUID(), cli = crypto.randomUUID();
await q("insert into auth.users (id, email, raw_user_meta_data) values ($1, 'prov@fn.test', '{\"full_name\":\"Prov Fn\"}'), ($2, 'ana@fn.test', '{\"full_name\":\"Ana Fn\"}')", [owner, cli]);
const pid = Number(await one("select register_provider('Prov Funciones', 'Calle 1', array['b'], '2284 1', '30111555')", [], owner));
await q("update providers set status = 'active' where id = $1", [pid]);
await q("update provider_settings set online = true, notice_min = 0, deposit_pct = 50, pay_mode = 'deposit' where provider_id = $1", [pid]);
await q("delete from provider_hours where provider_id = $1", [pid]);
await q("insert into provider_hours select $1, g, 1, '08:00', '21:00' from generate_series(0, 6) g", [pid]);
// D34: 10% del precio del turno ($10.000 → $1.000, lo mismo que el 20% de la seña de $5.000 con D30)
await q("update app_settings set commission_pct = 10, deposit_commission_pct = 10");
const sv = Number(await one("insert into services (provider_id, category_id, name, duration_min, price) values ($1, 'b', 'Corte', 30, 10000) returning id", [pid]));
let slotN = 0;
async function book(): Promise<number[]> {
  const n = slotN++;
  const day = new Date(Date.now() + (2 + Math.floor(n / 12)) * 864e5).toISOString().slice(0, 10);
  const start = `${day}T${String(8 + (n % 12)).padStart(2, "0")}:00:00-03:00`;
  const r = await one("select book_slot($1, $2)", [sv, start], cli);
  return r.booking_ids.map(Number);
}
// cuenta de MP del prestador, con la llave descifrada en `token` (la base solo guarda el texto cifrado)
const acc = async (user: string) => {
  const row = (await q("select id, provider_id, status, access_token, mp_user_id, last_error, refreshed_at, expires_at from mp_accounts where provider_id = $1 and mp_user_id = $2", [pid, user]))[0];
  if (row) row.token = row.access_token ? await utilMod.decryptToken(row.access_token, Number(row.provider_id), row.mp_user_id, "access_token").catch(() => null) : null;
  return row;
};
const st = async (id: number) => await one("select status from bookings where id = $1", [id]);
const refundRow = async (bid: number) => (await q("select id, status, attempts, last_error, mp_refund_id, mp_account_id, next_attempt_at, mp_payment_id from refunds where booking_id = $1 order by id desc", [bid]))[0];

// ---------- 1. Conectar con OAuth: la llave queda en mp_accounts ----------
mp.codigo("c-A", "1001");
let r = await oauth(owner, "c-A");
ok("mp-oauth: vuelve al sitio con mp_connected=1", r.status === 302 && r.headers.get("location") === `${SITE}/?mp_connected=1`, `${r.status} ${r.headers.get("location")}`);
const A = await acc("1001");
ok("mp-oauth: cuenta 1001 activa con su llave, cifrada", A?.status === "active" && /^tok-1001-/.test(A.token) && /^v1:/.test(A.access_token)
   && !A.access_token.includes("tok-1001"));
ok("mp-oauth: provider_private.mp_connected", (await one("select mp_connected from provider_private where provider_id = $1", [pid])) === true);
r = await fn("mp-oauth", new Request(`https://fn.test/functions/v1/mp-oauth?code=c-A&state=otro`));
ok("mp-oauth: un state inválido no conecta nada", r.headers.get("location") === `${SITE}/?mp_connected=0&mp_error=error`);
// el prestador no autoriza en Mercado Pago: vuelve con el state pero sin code (error=access_denied)
{
  const pr = await fn("mp-oauth", new Request("https://fn.test/functions/v1/mp-oauth", {
    method: "POST", headers: { Authorization: `Bearer ${await jwt({ sub: owner, role: "authenticated" })}`, Origin: SITE } }));
  const state = new URL((await body(pr)).url).searchParams.get("state");
  r = await fn("mp-oauth", new Request(`https://fn.test/functions/v1/mp-oauth?error=access_denied&state=${state}`));
  ok("mp-oauth: si no autoriza en Mercado Pago, vuelve con mp_error=cancelado", r.headers.get("location") === `${SITE}/?mp_connected=0&mp_error=cancelado`, String(r.headers.get("location")));
  // con un state de hace más de 15 minutos
  const pr2 = await fn("mp-oauth", new Request("https://fn.test/functions/v1/mp-oauth", {
    method: "POST", headers: { Authorization: `Bearer ${await jwt({ sub: owner, role: "authenticated" })}`, Origin: SITE } }));
  const state2 = new URL((await body(pr2)).url).searchParams.get("state");
  await q("update mp_oauth_states set created_at = now() - interval '16 minutes' where state = $1", [state2]);
  r = await fn("mp-oauth", new Request(`https://fn.test/functions/v1/mp-oauth?code=c-A&state=${state2}`));
  ok("mp-oauth: si pasaron más de 15 minutos, vuelve con mp_error=vencido", r.headers.get("location") === `${SITE}/?mp_connected=0&mp_error=vencido`, String(r.headers.get("location")));
}

// ---------- 2. Crear el cobro con la cuenta activa ----------
const b1 = await book();
r = await preference(cli, b1);
const pref = mp.preferencias.at(-1)!;
ok("mp-create-preference: cobra con la llave de la cuenta activa", r.status === 200 && pref?.llave === A.token, String(r.status));
ok("mp-create-preference: el aviso dice prestador y cuenta, y pide solo avisos con formato Webhooks (source_news=webhooks, H06)",
   pref?.body.notification_url === `${BASE}/functions/v1/mp-webhook?provider=${pid}&account=${A.id}&source_news=webhooks`, pref?.body.notification_url);
ok("mp-create-preference: monto y comisión salen de la base", pref?.body.items[0].unit_price === 6000 && pref?.body.marketplace_fee === 1000);
{
  const back = new URL(pref?.body.back_urls?.success ?? "http://x/");
  ok("Paso 1: la vuelta lleva a la pantalla del turno con el token de regreso (no al inicio)",
     back.origin === SITE && back.pathname === `/turno/${b1[0]}` && /^[0-9a-f]{64}$/.test(back.searchParams.get("pago") ?? "") && back.searchParams.get("mp") === "success"
     && pref?.body.back_urls.failure.includes(`pago=${back.searchParams.get("pago")}`), pref?.body.back_urls?.success);
  const rb = await body(r);
  ok("4/11: la respuesta trae el token de regreso y el turno (la app instalada los guarda), y en el navegador la vuelta no lleva app=1",
     rb.token === back.searchParams.get("pago") && rb.booking === b1[0] && !back.searchParams.has("app"), JSON.stringify(rb));
  ok("Paso 1: el cobro queda anotado (sha256 del token, los turnos en el orden del external_reference y la cuenta que cobra)",
     Number(await one("select count(*) from mp_checkouts where token_hash = checkout_hash($1) and array_to_string(booking_ids, ',') = $2 and mp_account_id = $3 and closed_at is null",
       [back.searchParams.get("pago"), pref?.body.external_reference, A.id])) === 1
     && Number(await one("select count(*) from mp_checkouts where token_hash = $1", [back.searchParams.get("pago")])) === 0);
}
{
  // 4/11 · Bloque 1: desde la app instalada (app: true) las tres vueltas llevan app=1; cualquier otro valor, no
  const bApp = await book();
  const ra = await preference(cli, bApp, { app: true });
  const urls = mp.preferencias.at(-1)!.body.back_urls;
  ok("4/11: desde la app instalada, las tres vueltas (success, failure, pending) llevan app=1 y el mismo token",
     ra.status === 200 && ["success", "failure", "pending"].every((k) => new URL(urls[k]).searchParams.get("app") === "1" && new URL(urls[k]).searchParams.get("pago") === new URL(urls.success).searchParams.get("pago")),
     `${ra.status} ${JSON.stringify(urls)}`);
  const bRaro = await book();
  const rr = await preference(cli, bRaro, { app: "1" });
  ok("4/11: app que no es true no marca la vuelta", rr.status === 200 && !new URL(mp.preferencias.at(-1)!.body.back_urls.success).searchParams.has("app"));
  // esos dos turnos y cobros no siguen (las pruebas de más abajo cuentan los cobros abiertos)
  const extra = [...bApp, ...bRaro];
  await q("delete from mp_checkouts where booking_ids && $1::bigint[]", [extra]);
  await q("delete from bookings where id = any($1::bigint[])", [extra]);
}


// ---------- 3. Webhook: pago aprobado ----------
mp.pago({ id: "9001", collector: "1001", status: "approved", amount: 6000, fee: 1000, ref: b1.join(",") });
r = await webhook(pid, A.id, "9001");
ok("mp-webhook: pago aprobado → turno confirmado", r.status === 200 && (await st(b1[0])) === "confirmed", String(r.status));
const p1 = (await q("select mp_account_id, fee_mp, fee_expected, outcome, collector_id, mp_responses from payments where mp_payment_id = '9001'"))[0];
ok("mp-webhook: el pago queda con la cuenta que cobró y la comisión que informó MP", p1 && Number(p1.mp_account_id) === Number(A.id) && p1.fee_mp === 1000 && p1.outcome === "confirmed" && p1.collector_id === "1001");
const guardado = JSON.stringify(p1?.mp_responses ?? []);
ok("3/11) se guarda solo la lista de campos permitidos: nada de la tarjeta ni del comprador", p1?.mp_responses.length === 1 && guardado.includes("fee_details")
   && !["450995", "3704", "30111222", "ANA LOPEZ", "Ana López", "ana@test.ar", "200.45.1.2", "2284 555666"].some((x) => guardado.includes(x))
   && !["payer", "additional_info", "card"].some((k) => k in p1.mp_responses[0].body));
r = await webhook(pid, A.id, "9001");
ok("mp-webhook: mismo aviso dos veces → 200 y nada nuevo", r.status === 200 && (await body(r)).result?.status === "already_processed"
   && Number(await one("select count(*) from payments where mp_payment_id = '9001'")) === 1);
r = await webhook(pid, A.id, "9001", { firma: false });
ok("mp-webhook: firma inválida → 401", r.status === 401);
// Paso 1 (v4): un aviso rechazado antes de procesar no es invisible
const rech = async (id: string, reason: string) => (EARLY.includes(reason)
  ? await q("select reason, detail, hits, provider_id, mp_payment_id from mp_webhook_events where mp_payment_id is null and reason = $1 order by last_at desc limit 1", [reason])
  : await q("select reason, detail, hits, provider_id, mp_payment_id from mp_webhook_events where mp_payment_id = $1 and reason = $2", [id, reason]))[0];
let ev = await rech("9001", "bad_signature");
ok("Paso 1: firma inválida → queda en mp_webhook_events con el motivo y el detalle (sin datos personales)",
   ev && /no coincide con MP_WEBHOOK_SECRET/.test(ev.detail) && Number(ev.provider_id) === pid && ev.hits === 1, JSON.stringify(ev));
await webhook(pid, A.id, "9001", { firma: false });
ev = await rech("9001", "bad_signature");
ok("Paso 1: el mismo aviso rechazado otra vez (reintento de Mercado Pago) suma hits, no otra fila",
   ev?.hits === 2 && Number(await one("select count(*) from mp_webhook_events where provider_id = $1 and reason = 'bad_signature'", [pid])) === 1);
ok("D67: el rechazo se guarda sin el número de pago (viene de un pedido sin firma válida)", ev?.mp_payment_id === null
   && Number(await one("select count(*) from mp_webhook_events where mp_payment_id = '9001'")) === 0);
r = await fn("mp-webhook", new Request(`https://fn.test/functions/v1/mp-webhook?provider=${pid}&account=${A.id}&data.id=9101&type=payment`,
  { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ type: "payment", data: { id: "9101" } }) }));
ev = await rech("9101", "no_signature");
ok("Paso 1: aviso sin x-signature → 401 y queda como no_signature", r.status === 401 && ev && /sin x-signature/.test(ev.detail), JSON.stringify(ev));
r = await fn("mp-webhook", new Request(`https://fn.test/functions/v1/mp-webhook?provider=${pid}&id=9102&topic=payment`, { method: "POST", body: "{}" }));
ev = await rech("9102", "ipn_ignored");
ok("H06: aviso con el formato viejo (IPN, topic/id) sin firma → 200 (que no reintente) e ipn_ignored", r.status === 200 && ev && /IPN/.test(ev.detail), JSON.stringify(ev));
{
  const ts = String(Date.now() - 20 * 60 * 1000), reqId = crypto.randomUUID();
  const v1 = await hmacHex(WHSEC, `id:9103;request-id:${reqId};ts:${ts};`);
  r = await fn("mp-webhook", new Request(`https://fn.test/functions/v1/mp-webhook?provider=${pid}&account=${A.id}&data.id=9103&type=payment`,
    { method: "POST", headers: { "x-signature": `ts=${ts},v1=${v1}`, "x-request-id": reqId }, body: JSON.stringify({ type: "payment", data: { id: "9103" } }) }));
  ev = await rech("9103", "stale_signature");
  ok("Paso 1: firma vieja (más de 10 minutos) → 401 y queda como stale_signature con los minutos", r.status === 401 && ev && /hace 20 min/.test(ev.detail), JSON.stringify(ev));
}
{
  const ts = String(Date.now()), reqId = crypto.randomUUID();
  const v1 = await hmacHex(WHSEC, `id:9104;request-id:${reqId};ts:${ts};`);
  r = await fn("mp-webhook", new Request(`https://fn.test/functions/v1/mp-webhook?data.id=9104&type=payment`,
    { method: "POST", headers: { "x-signature": `ts=${ts},v1=${v1}`, "x-request-id": reqId }, body: JSON.stringify({ type: "payment", data: { id: "9104" } }) }));
  ev = await rech("9104", "bad_request");
  ok("Paso 1: aviso firmado pero sin ?provider (por ejemplo, el webhook del panel de Mercado Pago) → queda como bad_request", r.status === 200 && ev && /sin \?provider/.test(ev.detail), JSON.stringify(ev));
}
Deno.env.delete("MP_WEBHOOK_SECRET");
r = await webhook(pid, A.id, "9105");
Deno.env.set("MP_WEBHOOK_SECRET", WHSEC);
ev = await rech("9105", "config_error");
ok("Paso 1: sin MP_WEBHOOK_SECRET → 500 (Mercado Pago reintenta) y queda como config_error", r.status === 500 && ev && /MP_WEBHOOK_SECRET/.test(ev.detail), JSON.stringify(ev));
r = await fn("mp-webhook", new Request(`https://fn.test/functions/v1/mp-webhook?provider=${pid}&data.id=77&type=merchant_order`, { method: "POST", body: "{}" }));
ok("Paso 1: un aviso que no es de un pago (merchant_order) sin firma no llena la tabla", r.status === 401 && Number(await one("select count(*) from mp_webhook_events where mp_payment_id = '77'")) === 0);
// ---------- 11/11 · H06: avisos rechazados por firma ----------
{
  const d = (await q("select diag from mp_webhook_events where provider_id = $1 and reason = 'bad_signature'", [pid]))[0]?.diag;
  const txt = JSON.stringify(d ?? {});
  ok("H06: el rechazo por firma guarda con qué se armó el texto firmado (de dónde salió data.id, request-id, ts, el texto, el comienzo del v1)",
     d?.id_from === "url" && d?.id_url === "9001" && /^[0-9a-f-]{36}$/.test(d?.request_id ?? "") && /^\d{13}$/.test(d?.ts ?? "")
     && d?.manifest === `id:9001;request-id:${d?.request_id};ts:${d?.ts};` && d?.v1_count === 1 && d?.v1_start === "00000000" && d?.secrets === 1
     && Array.isArray(d?.query) && d.query.includes("provider"), txt);
  ok("H06: …sin la clave ni la firma completa", !txt.includes(WHSEC) && !txt.includes("0".repeat(9)), txt);
  // firma válida con un aviso firmado a mano: devuelve el encabezado y el cuerpo
  const signed = async (texto: string, secret = WHSEC) => ({ v1: await hmacHex(secret, texto) });
  const ts = () => String(Date.now());
  // el encabezado con dos v1 (el primero de otra clave): vale si coincide uno
  {
    const t = ts(), reqId = crypto.randomUUID(), { v1 } = await signed(`id:9001;request-id:${reqId};ts:${t};`);
    r = await fn("mp-webhook", new Request(`https://fn.test/functions/v1/mp-webhook?provider=${pid}&account=${A.id}&data.id=9001&type=payment`,
      { method: "POST", headers: { "x-signature": `ts=${t},v1=${"ab".repeat(32)},v1=${v1}`, "x-request-id": reqId }, body: JSON.stringify({ type: "payment", data: { id: "9001" } }) }));
    ok("H06: x-signature con dos v1: vale si coincide cualquiera", r.status === 200 && (await body(r)).result?.status === "already_processed", String(r.status));
  }
  // el aviso sin data.id en la dirección: se firma con el del cuerpo
  {
    const t = ts(), reqId = crypto.randomUUID(), { v1 } = await signed(`id:9001;request-id:${reqId};ts:${t};`);
    r = await fn("mp-webhook", new Request(`https://fn.test/functions/v1/mp-webhook?provider=${pid}&account=${A.id}&type=payment`,
      { method: "POST", headers: { "x-signature": `ts=${t},v1=${v1}`, "x-request-id": reqId }, body: JSON.stringify({ type: "payment", data: { id: "9001" } }) }));
    ok("H06: sin data.id en la dirección, vale el del cuerpo", r.status === 200 && (await body(r)).result?.status === "already_processed", String(r.status));
  }
  // dos claves en MP_WEBHOOK_SECRET (la nueva y la anterior, separadas por coma): vale cualquiera
  Deno.env.set("MP_WEBHOOK_SECRET", `otra-clave-de-prueba, ${WHSEC}`);
  r = await webhook(pid, A.id, "9001");
  Deno.env.set("MP_WEBHOOK_SECRET", WHSEC);
  ok("H06: MP_WEBHOOK_SECRET con dos claves separadas por coma: vale cualquiera", r.status === 200, String(r.status));
  const okRow = (await q("select last_ok_at, last_ok_via, ok_hits from mp_webhook_status where provider_key = $1", [pid]))[0];
  ok("H06: cada firma válida queda en mp_webhook_status (por prestador, con la variante que validó)",
     okRow && okRow.last_ok_at && /clave 2/.test(okRow.last_ok_via) && Number(okRow.ok_hits) >= 3, JSON.stringify(okRow));
  ok("H06: un rechazo con una firma válida después ya no está abierto (el aviso de Para revisar se apaga solo)",
     (await one("select public.mp_webhook_rejected_open($1, (select last_at from mp_webhook_events where provider_id = $1 and reason = 'bad_signature'))", [pid])) === false);
  await webhook(pid, A.id, "9001", { firma: false });
  ok("H06: …y uno nuevo después de la última firma válida, sí",
     (await one("select public.mp_webhook_rejected_open($1, (select last_at from mp_webhook_events where provider_id = $1 and reason = 'bad_signature'))", [pid])) === true);
  // el aviso del webhook del panel de Mercado Pago: sin ?provider, con el user_id de la cuenta conectada que cobró
  const bp = await book();
  mp.pago({ id: "9106", collector: "1001", status: "approved", amount: 6000, fee: 1000, ref: bp.join(",") });
  const t = ts(), reqId = crypto.randomUUID(), { v1 } = await signed(`id:9106;request-id:${reqId};ts:${t};`);
  const panel = (sig: string, user: unknown) => fn("mp-webhook", new Request(`https://fn.test/functions/v1/mp-webhook?data.id=9106&type=payment`,
    { method: "POST", headers: { "x-signature": sig, "x-request-id": reqId },
      body: JSON.stringify({ action: "payment.created", api_version: "v1", type: "payment", live_mode: true, user_id: user, data: { id: "9106" } }) }));
  r = await panel(`ts=${t},v1=${"0".repeat(64)}`, 1001);
  ev = await rech("9106", "bad_signature");
  ok("H06: el aviso del panel rechazado por firma queda con su prestador (por el user_id) y el user_id en el diagnóstico",
     r.status === 401 && ev && Number(ev.provider_id) === pid && (await q("select diag->>'user_id' as u from mp_webhook_events where provider_id = $1 and reason = 'bad_signature'", [pid]))[0]?.u === "1001", JSON.stringify(ev));
  r = await panel(`ts=${t},v1=${v1}`, 1001);
  ok("H06: el aviso del panel con firma válida y el user_id de una cuenta conectada se procesa: turno confirmado",
     r.status === 200 && (await st(bp[0])) === "confirmed", String(r.status));
  // 11/11: lo que pasó en producción. El IPN que Mercado Pago manda a la notification_url (?id=…&topic=payment) trae
  // x-signature pero no valida con la clave de Webhooks: se ignora (200), queda con su diagnóstico y adelanta la consulta
  {
    const t2 = ts(), reqId2 = crypto.randomUUID();
    const hitsBad = async () => Number(await one("select coalesce(sum(hits), 0) from mp_webhook_events where reason = 'bad_signature'"));
    const hb0 = await hitsBad();
    r = await fn("mp-webhook", new Request(`https://fn.test/functions/v1/mp-webhook?provider=${pid}&account=${A.id}&id=9107&topic=payment`,
      { method: "POST", headers: { "x-signature": `ts=${t2},v1=${"fa".repeat(32)}`, "x-request-id": reqId2 }, body: "" }));
    const ign = (await q("select detail, diag->>'id_from' as f, diag->>'manifest' as m from mp_webhook_events where mp_payment_id = '9107' and reason = 'ipn_ignored'"))[0];
    ok("H06: IPN con firma que no valida → 200, ipn_ignored con su diagnóstico (data.id de id=)",
       r.status === 200 && ign?.f === "ipn" && ign?.m === `id:9107;request-id:${reqId2};ts:${t2};` && (await hitsBad()) === hb0, JSON.stringify(ign));
  }
  r = await panel(`ts=${t},v1=${v1}`, 5555);
  ok("H06: con el user_id de una cuenta que no está conectada → bad_request con el user_id",
     r.status === 200 && /no está conectada \(user_id 5555\)/.test((await rech("9106", "bad_request"))?.detail ?? ""));
}

// ---------- D30 (V1): el cobro suma el costo de Mercado Pago del plazo; la comisión que informa se compara ----------
await q("update app_settings set mp_pct_instant = 7.61, mp_pct_d10 = 5.31");
await q("update provider_settings set payout_term = 'd10' where provider_id = $1", [pid]);
const b30 = await book();
r = await preference(cli, b30);
const pref30 = mp.preferencias.at(-1)!;
ok("D30: mp-create-preference cobra seña + comisión + Mercado Pago ($6.337) y marketplace_fee es solo la comisión de TuTiempo",
   r.status === 200 && pref30?.body.items[0].unit_price === 6337 && pref30?.body.marketplace_fee === 1000, JSON.stringify(pref30?.body.items?.[0]));
mp.pago({ id: "9030", collector: "1001", status: "approved", amount: 6337, fee: 1000, mpfee: 336.49, ref: b30.join(",") });
r = await webhook(pid, A.id, "9030");
ok("D30: mp-webhook confirma y guarda la comisión de Mercado Pago informada y la esperada (5,31% = $336)",
   r.status === 200 && (await st(b30[0])) === "confirmed"
   && JSON.stringify((await q("select outcome, mp_cost, mp_cost_expected from payments where mp_payment_id = '9030'"))[0]) === JSON.stringify({ outcome: "confirmed", mp_cost: 336, mp_cost_expected: 336 }));
const b31 = await book();
mp.pago({ id: "9031", collector: "1001", status: "approved", amount: 6337, fee: 1000, mpfee: 400, ref: b31.join(",") });
r = await webhook(pid, A.id, "9031");
ok("D48/D53: si Mercado Pago cobró un % que no es de ningún plazo → turno y pago confirmados (sin revisión), costo guardado y sin aviso al prestador",
   r.status === 200 && (await st(b31[0])) === "confirmed"
   && JSON.stringify((await q("select outcome, review_reasons, mp_cost from payments where mp_payment_id = '9031'"))[0]) === JSON.stringify({ outcome: "confirmed", review_reasons: [], mp_cost: 400 })
   && Number(await one("select count(*) from provider_notices where provider_id = $1 and kind = 'mp_cost'", [pid])) === 0);
// 4/11 · Bloque 4: la comisión es la de «al instante» → el webhook NO cambia el plazo: confirma, manda el pago a revisar
// (mp_term_mismatch) y le avisa al profesional con los dos plazos
const b32 = await book();
mp.pago({ id: "9032", collector: "1001", status: "approved", amount: 6337, fee: 1000, mpfee: 482.25, ref: b32.join(",") });
r = await webhook(pid, A.id, "9032");
ok("4/11: si la comisión es la de otro plazo (al instante) → confirmado, para revisar, el plazo no cambia y el profesional recibe el aviso",
   r.status === 200 && (await st(b32[0])) === "confirmed"
   && JSON.stringify(await one("select review_reasons from payments where mp_payment_id = '9032'")) === '["mp_term_mismatch"]'
   && (await one("select payout_term from provider_settings where provider_id = $1", [pid])) === "d10"
   && String(await one("select body from provider_notices where provider_id = $1 and kind = 'mp_term'", [pid])).includes("comisión de acreditar al instante"));
await q("update app_settings set mp_pct_instant = 0, mp_pct_d10 = 0");
await q("update provider_settings set payout_term = 'instant' where provider_id = $1", [pid]);

// ---------- 4. b) Comisión que informa Mercado Pago ----------
const b2 = await book();
mp.pago({ id: "9002", collector: "1001", status: "approved", amount: 6000, fee: 500, ref: b2.join(",") });
await webhook(pid, A.id, "9002");
ok("b) comisión distinta → pago en revisión (fee_mismatch), turno confirmado",
   (await st(b2[0])) === "confirmed" && JSON.stringify(await one("select review_reasons from payments where mp_payment_id = '9002'")) === '["fee_mismatch"]');
const b3 = await book();
mp.pago({ id: "9003", collector: "1001", status: "approved", amount: 6000, fee: null, ref: b3.join(",") });
await webhook(pid, A.id, "9003");
ok("b) sin application_fee → pago en revisión (fee_missing)", JSON.stringify(await one("select review_reasons from payments where mp_payment_id = '9003'")) === '["fee_missing"]');

// ---------- D43 (10/11): con el profesional suspendido no se crea el cobro, y un pago que igual llega se devuelve ----------
{
  const bs = await book();
  const [tot, fe] = Object.values((await q("select deposit + client_fee + mp_fee - paid_wallet as t, client_fee as f from bookings where id = $1", [bs[0]]))[0]).map(Number);
  await q("update providers set status = 'suspended' where id = $1", [pid]);
  const n0 = mp.preferencias.length;
  r = await preference(cli, bs);
  ok("D43: mp-create-preference no crea el cobro de un profesional suspendido (provider_not_available)",
     r.status === 409 && (await body(r)).error === "provider_not_available" && mp.preferencias.length === n0);
  mp.pago({ id: "9043", collector: "1001", status: "approved", amount: tot, fee: fe, ref: bs.join(",") });
  r = await webhook(pid, A.id, "9043");
  ok("D43: un pago aprobado que igual llega por el webhook se devuelve (provider_suspended) y el turno no se confirma",
     r.status === 200 && (await st(bs[0])) === "expired"
     && Number(await one("select count(*) from refunds rf join payments p on p.id = rf.payment_id where p.mp_payment_id = '9043' and rf.reason = 'provider_suspended' and rf.amount = $1", [tot])) === 1);
  await q("update providers set status = 'active' where id = $1", [pid]);
}

// ---------- 5. H23: desconectar ----------
const h1 = await book();
await preference(cli, h1);                                   // el cliente ya está pagando
const h2 = await book();
await q("update bookings set mp_preference_id = 'pref-manual' where id = $1", [h2[0]]);
const s = await one("select mp_disconnect()", [], owner);
ok("H23: desconectar → no puede cobrar", s.can_charge === false && (await acc("1001")).status === "refunds_only");
r = await preference(cli, h2);
ok("H23: mp-create-preference ya no crea cobros con la cuenta desconectada", r.status === 409 && (await body(r)).error === "provider_mp_not_connected");
mp.pago({ id: "9004", collector: "1001", status: "approved", amount: 6000, fee: 1000, ref: h1.join(",") });
r = await webhook(pid, A.id, "9004");
ok("H23: el hold que ya estaba pagando se paga después → confirmado con la cuenta vieja", (await st(h1[0])) === "confirmed"
   && Number(await one("select mp_account_id from payments where mp_payment_id = '9004'")) === Number(A.id));

// ---------- 6. Devolución después de desconectar: con la llave guardada ----------
await one("select cancel_by_provider($1)", [b1[0]], owner);
r = await refundsRun();
let dv = mp.devoluciones.at(-1);
ok("H23: cancelar después de desconectar → mp-refunds devuelve con la llave guardada", r.status === 200 && dv?.pago === "9001" && dv.monto === 6000 && dv.llave === A.token);
let rf = await refundRow(b1[0]);
ok("mp-refunds: la devolución queda hecha, con el id de MP y un intento", rf?.status === "done" && rf.mp_refund_id === dv?.id && rf.attempts === 1
   && Number(await one("select refund_pending from bookings where id = $1", [b1[0]])) === 0);
ok("mp-refunds: la clave de idempotencia es la de la devolución", dv?.clave === `refund-${rf?.id}`);

// ---------- 7. Reconectar con OTRA cuenta: no pisa la anterior ----------
mp.codigo("c-B", "1002");
await oauth(owner, "c-B");
const B = await acc("1002");
ok("reconectar con otra cuenta: 1002 activa y 1001 sigue con su llave (solo devoluciones)", B?.status === "active"
   && (await acc("1001")).status === "refunds_only" && (await acc("1001")).token === A.token);
await one("select cancel_by_provider($1)", [h1[0]], owner);
await refundsRun();
dv = mp.devoluciones.at(-1);
ok("devolver un pago de la cuenta vieja usa la llave de la cuenta vieja", dv?.pago === "9004" && dv.llave === A.token);
const b4 = await book();
await preference(cli, b4);
ok("los cobros nuevos salen con la cuenta nueva", mp.preferencias.at(-1)?.llave === B.token
   && mp.preferencias.at(-1)?.body.notification_url.includes(`account=${B.id}&`));
mp.pago({ id: "9005", collector: "1002", status: "approved", amount: 6000, fee: 1000, ref: b4.join(",") });
await webhook(pid, B.id, "9005");
await one("select cancel_by_provider($1)", [b4[0]], owner);
await refundsRun();
ok("…y sus devoluciones con la llave nueva", mp.devoluciones.at(-1)?.pago === "9005" && mp.devoluciones.at(-1)?.llave === B.token);

// ---------- 8. Aviso viejo sin la cuenta: prueba con las cuentas del prestador ----------
const b5 = await book();
mp.pago({ id: "9006", collector: "1001", status: "approved", amount: 6000, fee: 1000, ref: b5.join(",") });
r = await webhook(pid, null, "9006");
ok("aviso sin cuenta: lo encuentra con la cuenta vieja y lo confirma", r.status === 200 && (await st(b5[0])) === "confirmed"
   && Number(await one("select mp_account_id from payments where mp_payment_id = '9006'")) === Number(A.id));
r = await webhook(pid, null, "9999");
ok("aviso de un pago que no existe en ninguna cuenta: 200 sin hacer nada", r.status === 200 && (await body(r)).error === "payment_not_found");
ok("2) …pero queda el rastro en mp_webhook_events", (await evento("9999", "payment_not_found")) === 1);
r = await webhook(999999, null, "9998");
ok("2) aviso de un prestador sin cuentas: 200 y queda el rastro (unknown_provider)", r.status === 200 && (await evento("9998", "unknown_provider")) === 1);

// ---------- 9. Reconectar la MISMA cuenta: actualiza esa llave ----------
mp.codigo("c-A2", "1001");
await oauth(owner, "c-A2");
const A2 = await acc("1001");
ok("reconectar la misma cuenta: misma fila, llave nueva, activa; la otra queda para devoluciones",
   Number(A2.id) === Number(A.id) && A2.status === "active" && A2.token !== A.token && (await acc("1002")).status === "refunds_only");
await one("select cancel_by_provider($1)", [b5[0]], owner);
await refundsRun();
ok("las devoluciones de esa cuenta usan la llave nueva", mp.devoluciones.at(-1)?.pago === "9006" && mp.devoluciones.at(-1)?.llave === A2.token);

// ---------- Etapa 1: bitácora, aviso de cambio de cuenta y una cuenta en un solo negocio ----------
{
  const log = await q("select action, actor, detail from mp_account_log where provider_id = $1 order by id", [pid]);
  const acts = log.map((l: any) => l.action).join(",");
  ok("Etapa 1) bitácora: conectar, desconectar y cambiar de cuenta (sin llaves)", acts.startsWith("connect,") && acts.includes("disconnect")
     && log.some((l: any) => l.action === "change" && l.detail?.mp_user_id === "1002" && l.detail?.before === "1001")
     && log.filter((l: any) => l.action !== "disconnect").every((l: any) => l.actor === owner) && !JSON.stringify(log).includes("tok-"), acts);
  const linked = Number(await one("select count(*) from provider_notices where provider_id = $1 and kind = 'mp_linked'", [pid]));
  ok("Etapa 1) cada cambio de cuenta deja el aviso mp_linked y su email", linked === log.filter((l: any) => l.action === "change").length && linked > 0
     && Number(await one("select count(*) from email_outbox where user_id = $1 and kind = 'mp_linked'", [owner])) === linked, String(linked));
  const owner2 = crypto.randomUUID();
  await q("insert into auth.users (id, email, raw_user_meta_data) values ($1, 'prov-uso@fn.test', '{\"full_name\":\"Prov Uso\"}')", [owner2]);
  const pid2 = Number(await one("select register_provider('Prov Funciones Uso', 'Calle 3', array['b'], '2284 3', '30111556')", [], owner2));
  mp.codigo("c-USO", "1001");
  r = await oauth(owner2, "c-USO");
  ok("Etapa 1) la cuenta de Mercado Pago que ya cobra en otro negocio no se conecta (y la app le dice por qué)",
     r.headers.get("location") === `${SITE}/?mp_connected=0&mp_error=cuenta_en_uso`
     && Number(await one("select count(*) from mp_accounts where provider_id = $1", [pid2])) === 0
     && (await acc("1001")).status === "active", String(r.headers.get("location")));
}

// ---------- 10. D19: devolución que falla y se reintenta ----------
const b6 = await book();
mp.pago({ id: "9007", collector: "1001", status: "approved", amount: 6000, fee: 1000, ref: b6.join(",") });
await webhook(pid, A.id, "9007");
await one("select cancel_by_provider($1)", [b6[0]], owner);
mp.fallas.push({ status: 400, message: "insufficient_amount" });
const nDev = mp.devoluciones.length;
await refundsRun();
rf = await refundRow(b6[0]);
const mins = (new Date(rf.next_attempt_at).getTime() - Date.now()) / 60000;
ok("D19: falla → queda reintentando, con el error de MP y el próximo intento en 10 min",
   rf.status === "pending" && rf.attempts === 1 && rf.last_error === "400 insufficient_amount" && mins > 8 && mins <= 10, JSON.stringify(rf));
await refundsRun();
ok("D19: antes de tiempo no se reintenta", (await refundRow(b6[0])).attempts === 1 && mp.devoluciones.length === nDev);
await q("update refunds set next_attempt_at = now() where id = $1", [rf.id]);
await refundsRun();
rf = await refundRow(b6[0]);
ok("D19: en el próximo intento sale bien", rf.status === "done" && rf.attempts === 2 && mp.devoluciones.length === nDev + 1);

// ---------- 11. e) Turno viejo con mp_payment_id y sin payment_id ----------
const bl = Number(await one(`insert into bookings (provider_id, service_id, client_id, client_name, service_name, source, status, starts_at, ends_at, price, deposit, client_fee, paid_mp, app_fee, mp_payment_id)
  values ($1, $2, $3, 'Ana Fn', 'Corte', 'app', 'confirmed', now() + interval '20 days', now() + interval '20 days 30 minutes', 10000, 5000, 1000, 5000, 1000, '8001') returning id`, [pid, sv, cli]));
mp.pago({ id: "8001", collector: "1001", status: "approved", amount: 6000, fee: 1000, ref: String(bl) });
await one("select cancel_by_provider($1)", [bl], owner);
await refundsRun();
ok("e) turno viejo: mp-refunds devuelve con su mp_payment_id", mp.devoluciones.at(-1)?.pago === "8001" && (await refundRow(bl)).status === "done");

// ---------- 12. D17 / D18: cambios de estado informados por Mercado Pago ----------
const b7 = await book();
mp.pago({ id: "9008", collector: "1001", status: "approved", amount: 6000, fee: 1000, ref: b7.join(",") });
await webhook(pid, A.id, "9008");
Object.assign(mp.pagos.get("9008")!, { status: "refunded", refunded: 6000, detail: "refunded" });
r = await webhook(pid, A.id, "9008");
ok("D17: devuelto desde MP → turno cancelled_refunded y aviso al prestador", r.status === 200 && (await st(b7[0])) === "cancelled_refunded"
   && Number(await one("select count(*) from provider_notices where provider_id = $1 and kind = 'mp_refunded' and ref = '9008'", [pid])) === 1);
const b8 = await book();
mp.pago({ id: "9009", collector: "1001", status: "approved", amount: 6000, fee: 1000, ref: b8.join(",") });
await webhook(pid, A.id, "9009");
Object.assign(mp.pagos.get("9009")!, { status: "charged_back", detail: "settled" });
await webhook(pid, A.id, "9009");
ok("D18: contracargo → turno cancelado y pago en revisión", (await st(b8[0])) === "cancelled_refunded"
   && (await one("select mp_status from payments where mp_payment_id = '9009'")) === "charged_back");
const b9 = await book();
mp.pago({ id: "9010", collector: "1001", status: "approved", amount: 6000, fee: 1000, ref: b9.join(",") });
await webhook(pid, A.id, "9010");
Object.assign(mp.pagos.get("9010")!, { status: "in_mediation" });
await webhook(pid, A.id, "9010");
ok("D18: reclamo → el turno sigue y el pago queda en revisión", (await st(b9[0])) === "confirmed"
   && (await one("select outcome from payments where mp_payment_id = '9010'")) === "review");
const b10 = await book();
mp.pago({ id: "9011", collector: "1001", status: "approved", amount: 6000, fee: 1000, ref: b10.join(","), refunded: 2000, detail: "partially_refunded" });
await webhook(pid, A.id, "9011");
ok("D17: devolución parcial que no hizo la app → revisión", JSON.stringify(await one("select review_reasons from payments where mp_payment_id = '9011'")) === '["partial_refund_mismatch"]');

// ---------- 12b. Cobrador equivocado, moneda, firma y errores al guardar cambios ----------
const bw = await book();
mp.pago({ id: "9020", collector: "1001", informa: "5555", status: "approved", amount: 6000, fee: 1000, ref: bw.join(",") });
r = await webhook(pid, A.id, "9020");
const pw = (await q("select outcome, review_reasons, collector_id, mp_account_id from payments where mp_payment_id = '9020'"))[0];
ok("1) cobrador equivocado: el webhook no confirma el turno", r.status === 200 && (await body(r)).error === "wrong_collector" && (await st(bw[0])) === "hold");
ok("1) …el pago queda en 'Para revisar' (no como bueno) y con el collector que informó MP", pw?.outcome === "review"
   && JSON.stringify(pw.review_reasons) === '["wrong_collector"]' && pw.collector_id === "5555" && pw.mp_account_id === null
   && Number(await one("select count(*) from payment_bookings where payment_id = (select id from payments where mp_payment_id = '9020')")) === 0);
ok("1) …y queda el rastro en mp_webhook_events", (await evento("9020", "wrong_collector")) === 1);
r = await webhook(pid, A.id, "9020");
ok("1) el mismo aviso otra vez no confirma nada", (await st(bw[0])) === "hold" && Number(await one("select count(*) from payments where mp_payment_id = '9020'")) === 1);
// una cuenta vieja de solo devoluciones sin mp_user_id (las activas ya no pueden: CHECK del Bloque 2a)
mp.cuentas.set("tok-sin-id", "1001");
const sinId = Number(await one("insert into mp_accounts (provider_id, mp_user_id, status, access_token) values ($1, null, 'refunds_only', $2) returning id",
  [pid, await utilMod.encryptToken("tok-sin-id", pid, null, "access_token")]));
const bn = await book();
mp.pago({ id: "9021", collector: "1001", status: "approved", amount: 6000, fee: 1000, ref: bn.join(",") });
await webhook(pid, sinId, "9021");
ok("2) cuenta sin mp_user_id: no se saltea el control, se trata como cobrador equivocado", (await st(bn[0])) === "hold"
   && (await evento("9021", "wrong_collector")) === 1 && (await one("select outcome from payments where mp_payment_id = '9021'")) === "review");
const bu = await book();
mp.pago({ id: "9022", collector: "1001", status: "approved", amount: 6000, fee: 1000, ref: bu.join(","), currency: "USD" });
r = await webhook(pid, A.id, "9022");
ok("2) moneda distinta de ARS: no confirma y queda el rastro", r.status === 200 && (await st(bu[0])) === "hold" && (await evento("9022", "bad_currency")) === 1);
const bs = await book();
mp.pago({ id: "9023", collector: "1001", status: "approved", amount: 6000, fee: 1000, ref: bs.join(",") });
r = await webhook(pid, A.id, "9023", { sinReqId: true, completa: true });
ok("4) sin x-request-id, firmado con la plantilla entera: rechazado", r.status === 401 && (await st(bs[0])) === "hold");
r = await webhook(pid, A.id, "9023", { sinReqId: true });
ok("4) sin x-request-id, firmado sin esa parte (como dice Mercado Pago): aceptado", r.status === 200 && (await st(bs[0])) === "confirmed");
await q("revoke execute on function public.payment_mp_update(text, text, int, text, jsonb, bigint) from service_role");
Object.assign(mp.pagos.get("9023")!, { status: "refunded", refunded: 6000 });
r = await webhook(pid, A.id, "9023");
await q("grant execute on function public.payment_mp_update(text, text, int, text, jsonb, bigint) to service_role");
ok("8) si falla guardar un cambio de estado, 500 aunque el pago esté registrado (Mercado Pago reintenta)", r.status === 500 && (await st(bs[0])) === "confirmed");
r = await webhook(pid, A.id, "9023");
ok("8) …y el reintento lo procesa", r.status === 200 && (await st(bs[0])) === "cancelled_refunded");

// ---------- 13. Llaves que vencen ----------
const dbfn = utilMod.admin();
await q("update mp_accounts set expires_at = now() + interval '5 days', refreshing_until = null where id = $1", [A.id]);
let antes0 = (await acc("1001")).token;
const pedidos0 = mp.refrescos_pedidos.length;
mp.demorarRefresco(300);
const accRow = await utilMod.accountById(dbfn, Number(A.id));
const [t1, t2] = await Promise.all([utilMod.accountToken(dbfn, accRow), utilMod.accountToken(dbfn, accRow)]);
mp.demorarRefresco(0);
const Ar = await acc("1001");
ok("1·R) dos renovaciones al mismo tiempo: se pide una sola a Mercado Pago y la cuenta queda activa, sin error",
   mp.refrescos_pedidos.length === pedidos0 + 1 && Ar.status === "active" && !Ar.last_error && Ar.token !== antes0 && !!t1 && !!t2);
await q("update mp_accounts set expires_at = now() + interval '5 days', refreshing_until = null where id = $1", [A.id]);
mp.fallarRefrescoTras(async () => {
  // mientras tanto, otro proceso ya la renovó (por ejemplo, con la reserva vencida)
  await q("update mp_accounts set access_token = $2, refresh_token = $3, expires_at = now() + interval '170 days' where id = $1",
    [A.id, await utilMod.encryptToken("tok-de-otro", pid, "1001", "access_token"), await utilMod.encryptToken("ref-de-otro", pid, "1001", "refresh_token")]);
});
const t3 = await utilMod.accountToken(dbfn, await utilMod.accountById(dbfn, Number(A.id)));
const Ao = await acc("1001");
ok("1·R) si la renovación falla pero otro ya renovó, usa la llave nueva y no marca error", t3 === "tok-de-otro" && Ao.status === "active" && !Ao.last_error);
// R-T1: guardar la llave renovada se reintenta
{
  let n = 0;
  const flojo = (fallas: number) => ({ rpc: () => Promise.resolve(++n <= fallas ? { error: { message: "caída" } } : { error: null }) });
  n = 0; const ok2 = await utilMod.saveRefreshed(flojo(2) as never, { p_account: 1 }, [0, 0, 0]);
  const n2 = n;
  n = 0; const ok9 = await utilMod.saveRefreshed(flojo(9) as never, { p_account: 1 }, [0, 0, 0]);
  ok("R-T1) guardar la llave renovada se reintenta: dos fallas y guarda; cuatro fallas y avisa", ok2 && n2 === 3 && !ok9 && n === 4);
  // la base no guarda la llave nueva: la operación sigue con ella y el negocio queda avisado para reconectar
  mp.codigo("c-A4", "1001");
  await oauth(owner, "c-A4");
  await q("update mp_accounts set expires_at = now() + interval '5 days', refreshing_until = null where id = $1", [A.id]);
  const guardada = (await acc("1001")).token;
  const sinGuardar = new Proxy(dbfn, { get(t, k) {
    if (k === "rpc") return (name: string, args: unknown) => name === "mp_account_refreshed" ? Promise.resolve({ data: null, error: { message: "caída simulada" } }) : t.rpc(name, args as never);
    const v = Reflect.get(t, k); return typeof v === "function" ? v.bind(t) : v;
  } });
  const t4 = await utilMod.accountToken(sinGuardar, await utilMod.accountById(dbfn, Number(A.id)));
  const As = await acc("1001");
  ok("R-T1) si no se puede guardar la llave renovada: se usa igual, la cuenta sigue cobrando con el error y llega el aviso",
     !!t4 && t4 !== guardada && As.status === "active" && As.token === guardada && /guardar la llave renovada/.test(As.last_error)
     && Number(await one("select count(*) from provider_notices where provider_id = $1 and kind = 'mp_reconnect' and ref like 'renovar-' || $2 || '-%'", [pid, A.id])) === 1
     && Number(await one("select count(*) from mp_account_log where mp_account_id = $1 and action = 'save_failed'", [A.id])) === 1,
     `${As.status} ${As.last_error}`);
}
mp.codigo("c-A3", "1001");
await oauth(owner, "c-A3");   // vuelve a una llave que el Mercado Pago falso conoce
await q("update mp_accounts set expires_at = now() + interval '5 days' where id = $1", [A.id]);
const antes = (await acc("1001")).token;
await refundsRun();
ok("mp-refunds renueva la llave que vence en menos de 15 días", (await acc("1001")).token !== antes && (await acc("1001")).refreshed_at);
await q("update mp_accounts set expires_at = now() + interval '5 days' where id = $1", [B.id]);
const antesB = (await acc("1002")).token;
await refundsRun();
ok("…también las de solo devoluciones", (await acc("1002")).token !== antesB);
mp.romperRefresco(true);
await q("update mp_accounts set expires_at = now() - interval '1 minute' where id = $1", [A.id]);
await refundsRun();
const Av = await acc("1001");
ok("llave vencida que no se puede renovar: deja de cobrar y queda el error", Av.status === "refunds_only" && /renovar/.test(Av.last_error)
   && (await one("select mp_connected from provider_private where provider_id = $1", [pid])) === false);
mp.romperRefresco(false);
// R-T3: una llave de solo devoluciones que ya venció con un error no se vuelve a intentar (su refresh_token no sirve y
// ocupaba el lugar de las vivas); las que cobran, primero
{
  const p0 = mp.refrescos_pedidos.length;
  await refundsRun();
  ok("R-T3) la llave de solo devoluciones vencida y con error no se vuelve a renovar", mp.refrescos_pedidos.length === p0, `${mp.refrescos_pedidos.length - p0}`);
}

// ---------- 14. Seguridad y configuración ----------
r = await refundsRun(await jwt({ sub: owner, role: "authenticated" }));
ok("mp-refunds rechaza a cualquiera que no sea el cron", r.status === 403);
r = await refundsRun(SERVICE);
ok("2a) mp-refunds tampoco acepta la service_role: solo CRON_SECRET", r.status === 403);

// ---------- 15. Bloque 2a: H12 y llaves cifradas ----------
mp.codigo("c-OWN", OWNER_MP);
r = await oauth(owner, "c-OWN");
ok("H12) la cuenta de Mercado Pago de TuTiempo no se puede conectar como prestador (y la app le dice por qué)", r.headers.get("location") === `${SITE}/?mp_connected=0&mp_error=cuenta_tutiempo`
   && Number(await one("select count(*) from mp_accounts where mp_user_id = $1", [OWNER_MP])) === 0);
Deno.env.delete("MP_OWNER_USER_ID");
mp.codigo("c-SIN", "1003");
r = await oauth(owner, "c-SIN");
Deno.env.set("MP_OWNER_USER_ID", OWNER_MP);
ok("H12) sin MP_OWNER_USER_ID configurado no se conecta ninguna cuenta", r.headers.get("location") === `${SITE}/?mp_connected=0&mp_error=error`
   && Number(await one("select count(*) from mp_accounts where mp_user_id = '1003'")) === 0);
ok("H13) nada en la base empieza sin 'v1:'", Number(await one("select count(*) from mp_accounts where (access_token is not null and access_token !~ '^v1:') or (refresh_token is not null and refresh_token !~ '^v1:')")) === 0
   && Number(await one("select count(*) from mp_accounts where access_token is not null")) > 0);
const cif = await utilMod.encryptToken("APP_USR-secreto", 5, "123", "access_token");
ok("H13) ida y vuelta (formato v1:<iv>:<cifrado>, IV de 12 bytes)", /^v1:[A-Za-z0-9+/=]+:[A-Za-z0-9+/=]+$/.test(cif) && atob(cif.split(":")[1]).length === 12
   && (await utilMod.decryptToken(cif, 5, "123", "access_token")) === "APP_USR-secreto" && !cif.includes("APP_USR"));
ok("H13) cada valor lleva su IV: cifrar dos veces da textos distintos", cif !== (await utilMod.encryptToken("APP_USR-secreto", 5, "123", "access_token")));
const falla = async (p: Promise<unknown>) => { try { await p; return false; } catch { return true; } };
ok("H13) con otro prestador, otra cuenta u otro campo (AAD) no se descifra", (await falla(utilMod.decryptToken(cif, 6, "123", "access_token")))
   && (await falla(utilMod.decryptToken(cif, 5, "124", "access_token"))) && (await falla(utilMod.decryptToken(cif, 5, "123", "refresh_token"))));
Deno.env.set("MP_TOKENS_KEY", rnd(32));
ok("H13) con la clave equivocada no se descifra", await falla(utilMod.decryptToken(cif, 5, "123", "access_token")));
Deno.env.set("MP_TOKENS_KEY", TOKENS_KEY);
Deno.env.set("MP_TOKENS_KEY_V2", rnd(32));
const cif2 = await utilMod.encryptToken("APP_USR-nueva", 5, "123", "access_token");
ok("H13) rotación: con MP_TOKENS_KEY_V2 se escribe con v2 y se siguen leyendo las v1", cif2.startsWith("v2:")
   && (await utilMod.decryptToken(cif2, 5, "123", "access_token")) === "APP_USR-nueva" && (await utilMod.decryptToken(cif, 5, "123", "access_token")) === "APP_USR-secreto");
Deno.env.delete("MP_TOKENS_KEY_V2");
// una llave vieja en texto plano (de antes del Bloque 2a): la cuenta queda para reconectar, con el error
await q("alter table mp_accounts disable trigger mp_accounts_encrypted");
await q("update mp_accounts set access_token = 'APP_USR-texto-plano', expires_at = now() + interval '100 days' where id = $1", [A.id]);
await q("alter table mp_accounts enable trigger mp_accounts_encrypted");
const tPlano = await utilMod.accountToken(dbfn, await utilMod.accountById(dbfn, Number(A.id)));
const Ap = await acc("1001");
ok("H13) llave sin 'v1:': no se usa, la cuenta queda para reconectar y queda el error", tPlano === null && Ap.status === "refunds_only" && /sin cifrar/.test(Ap.last_error)
   && (await one("select mp_connected from provider_private where provider_id = $1", [pid])) === false);
// ---------- D24: dni-cleanup borra las fotos del DNI con la API de Storage (el Storage del server del e2e) ----------
const dniRun = (key = CRON) => fn("dni-cleanup", new Request("https://fn.test/functions/v1/dni-cleanup", { method: "POST", headers: { Authorization: `Bearer ${key}` } }));
const subir = async (uid: string, name: string) => (await fetch(`${BASE}/storage/v1/object/dni/${uid}/${name}`, {
  method: "POST", headers: { Authorization: `Bearer ${await jwt({ sub: uid, role: "authenticated" })}`, "Content-Type": "image/jpeg" },
  body: new Uint8Array([0xff, 0xd8, 0xff, 0xe0]) })).status;
const archivo = async (name: string) => (await (await fetch(`${BASE}/__dni?name=${encodeURIComponent(name)}`)).json()).exists === true;
const fila = async (name: string) => Number(await one("select count(*) from storage.objects where bucket_id = 'dni' and name = $1", [name]));
const dniUser = async (email: string, dni: string) => {
  const uid = crypto.randomUUID();
  await q("insert into auth.users (id, email, raw_user_meta_data) values ($1, $2, '{}')", [uid, email]);
  const p = Number(await one("select register_provider($1, 'Calle 1', array['b'], '2284 1', $2)", [email, dni], uid));
  const fotos = [`${uid}/frente-1.jpg`, `${uid}/dorso-1.jpg`];
  for (const f of fotos) await subir(uid, f.split("/")[1]);
  return { uid, pid: p, fotos };
};
const ver = await dniUser("verificado@fn.test", "30111701"), nueva = await dniUser("nueva@fn.test", "30111702"), baja = await dniUser("baja@fn.test", "30111703");
ok("D24) las fotos subidas están en disco y en storage.objects", (await Promise.all([...ver.fotos, ...nueva.fotos, ...baja.fotos].map(async (f) => (await archivo(f)) && (await fila(f)) === 1))).every(Boolean));
await q("update providers set status = 'active', dni_verified = true where id = $1", [ver.pid]);
// 7/11 · Bloque 6: verificado recién (antes, a los 30 días); el pedido que deja la verificación lo cubre test_db.py
await q("update provider_private set dni_verified_at = now() where provider_id = $1", [ver.pid]);
// caso 2: la baja pide el borrado en el momento, pero esa llamada no llega (acá no hay URL ni clave en Vault, como con
// la red o la función caídas): la baja se hace igual y las fotos las borra la corrida del cron
await q("delete from net.requests");
await q("select delete_my_provider()", [], baja.uid);
ok("D24) caso 2: la baja se hace aunque la llamada a dni-cleanup no salga", (await one("select status from providers where id = $1", [baja.pid])) === "deleted"
   && Number(await one("select count(*) from net.requests where url like '%/dni-cleanup'")) === 0 && (await archivo(baja.fotos[0])));
r = await dniRun("otra-clave-cualquiera-de-mas-de-32-caracteres");
ok("D24) dni-cleanup sin la clave del cron: 403 y no borra nada", r.status === 403 && (await archivo(ver.fotos[0])));
r = await dniRun();
let dj = await body(r);
ok("D24) dni-cleanup borra las fotos del recién verificado (Bloque 6) y las de la baja (caso 2)", r.status === 200 && dj.files === 4 && dj.failed === 0, JSON.stringify(dj));
ok("D24) …el archivo ya no existe y su fila tampoco", (await Promise.all([...ver.fotos, ...baja.fotos].map(async (f) => !(await archivo(f)) && (await fila(f)) === 0))).every(Boolean));
ok("D24) …el verificado queda con dni_paths vacío, la fecha del borrado y su verificación",
   (await q("select pp.dni_paths, pp.dni_photos_deleted_at is not null as borrado, pp.dni_number, p.dni_verified from provider_private pp join providers p on p.id = pp.provider_id where p.id = $1", [ver.pid]))
     .every((x: any) => x.dni_paths.length === 0 && x.borrado && x.dni_number === "30111701" && x.dni_verified));
ok("D24) las del alta reciente siguen (en disco y en la base)", (await Promise.all(nueva.fotos.map(async (f) => (await archivo(f)) && (await fila(f)) === 1))).every(Boolean));
dj = await body(await dniRun());
ok("D24) una segunda corrida no tiene nada que borrar", dj.files === 0 && dj.failed === 0, JSON.stringify(dj));

// ---------- Bloque 3: email-send manda los avisos por email con Resend (un Resend falso) ----------
const emailRun = (key = CRON) => fn("email-send", new Request("https://fn.test/functions/v1/email-send", { method: "POST", headers: { Authorization: `Bearer ${key}` } }));
await q("delete from email_outbox");   // lo que dejaron las secciones de arriba (clientes sin email confirmado)
const mailUser = crypto.randomUUID();
await q("insert into auth.users (id, email, raw_user_meta_data, email_confirmed_at) values ($1, 'cliente@fn.test', '{\"full_name\":\"Cliente Mail\"}', now())", [mailUser]);
const aviso = async (kind: string, ref: string, texto: string) => {
  const m = Number(await one("insert into client_messages (provider_id, user_id, body, kind, ref) values ($1, $2, $3, $4, $5) returning id", [pid, mailUser, texto, kind, ref]));
  return Number(await one("select id from email_outbox where message_id = $1", [m]));
};
const estado = async (id: number) => (await q("select status, attempts, provider_message_id, last_error from email_outbox where id = $1", [id]))[0];
const LINK = "https://tutiempo.com.ar/" + (await one("select slug from providers where id = $1", [pid]));
const eRev = await aviso("rev", "999001", `¡Gracias por venir! <script>alert(1)</script> ¿Nos dejás tu opinión? ${LINK}.`);
const eBday = await aviso("bday", "2026", "¡Feliz cumpleaños, Cliente! Este mes tenés 15% off.");
r = await emailRun("otra-clave-cualquiera-de-mas-de-32-caracteres");
ok("email-send sin la clave del cron: 403 y no manda nada", r.status === 403 && rs.enviados.length === 0);
Deno.env.delete("RESEND_API_KEY");
r = await emailRun();
ok("email-send sin RESEND_API_KEY: 500 (config) y no toma los pendientes", r.status === 500 && (await body(r)).error === "config" && (await estado(eRev)).status === "pending"
   && Number(await one("select count(*) from email_outbox where next_attempt_at > now()")) === 0);
Deno.env.set("RESEND_API_KEY", RESEND_KEY);
r = await emailRun();
let ej = await body(r);
ok("email-send manda los pendientes", r.status === 200 && ej.sent === 2 && ej.failed === 0, JSON.stringify(ej));
const mRev = rs.enviados.find((e) => e.clave === `tt-email-${eRev}`)?.body;
ok("…con remitente, respuestas a soporte, destinatario y asunto", mRev?.from === "TuTiempo <avisos@tutiempo.com.ar>" && mRev?.reply_to === "soporte@tutiempo.com.ar"
   && JSON.stringify(mRev?.to) === JSON.stringify(["cliente@fn.test"]) && mRev?.subject === "¿Qué tal tu turno en Prov Funciones?", JSON.stringify(mRev));
ok("…con el texto de la app escapado (nada de HTML del texto) y el link tocable", mRev?.html.includes("&lt;script&gt;alert(1)&lt;/script&gt;") && !mRev?.html.includes("<script>")
   && mRev?.html.includes(`<a href="${LINK}" style="color:#0440F3">${LINK}</a>.`));
ok("…y el pie con el link a Mi perfil para dejar de recibirlos (también en el texto plano)",
   /<a href="https:\/\/tutiempo\.com\.ar\/cuenta"[^>]*>Dejar de recibir estos emails<\/a>/.test(mRev?.html ?? "")
   && mRev?.text.includes("Dejar de recibir estos emails: https://tutiempo.com.ar/cuenta") && mRev?.text.startsWith("¡Gracias por venir! <script>"));
ok("…y en la base quedan enviados, con el id de Resend", (await estado(eRev)).status === "sent" && /^re_/.test((await estado(eRev)).provider_message_id)
   && (await estado(eBday)).status === "sent");
ej = await body(await emailRun());
ok("una segunda corrida no manda nada otra vez", ej.sent === 0 && ej.failed === 0 && rs.enviados.length === 2);
// Resend caído: se reintenta (con la misma clave de idempotencia)
const eRe = await aviso("rev", "999002", "Aviso que se reintenta");
rs.fallas.push({ status: 500, message: "internal_server_error" });
ej = await body(await emailRun());
const st1 = await estado(eRe);
ok("si Resend falla, queda pendiente con el error para reintentar", ej.failed === 1 && st1.status === "pending" && st1.attempts === 1 && /^500/.test(st1.last_error));
await q("update email_outbox set next_attempt_at = now() where id = $1", [eRe]);
ej = await body(await emailRun());
ok("…y el reintento sale, con la misma clave", ej.sent === 1 && (await estado(eRe)).status === "sent"
   && rs.pedidos.filter((k) => k === `tt-email-${eRe}`).length === 2 && rs.enviados.filter((e) => e.clave === `tt-email-${eRe}`).length === 1);
// salió pero la respuesta se perdió: el reintento no manda un segundo email
const eDup = await aviso("rev", "999003", "Aviso que ya había salido");
await fetch(`${rs.url}/emails`, { method: "POST", headers: { Authorization: `Bearer ${RESEND_KEY}`, "Idempotency-Key": `tt-email-${eDup}` }, body: "{}" });
ej = await body(await emailRun());
ok("si ya había salido (respuesta perdida), el reintento no manda otro: idempotencia", ej.sent === 1
   && rs.enviados.filter((e) => e.clave === `tt-email-${eDup}`).length === 1 && (await estado(eDup)).status === "sent");
const eMal = await aviso("rev", "999004", "Aviso con dirección rechazada");
rs.fallas.push({ status: 422, message: "Invalid `to` field" });
await body(await emailRun());
ok("una dirección que Resend rechaza (422) queda fallida, sin reintentos", (await estado(eMal)).status === "failed" && (await estado(eMal)).attempts === 1);
await q("update profiles set email_notices = false where id = $1", [mailUser]);
const eOff = await aviso("rev", "999005", "No va");
ok("con «Recordatorios y novedades» apagada, la reseña no entra a la cola", Number.isNaN(eOff) && rs.enviados.length === 4);
const eCan = await aviso("cancel", "999006", "Prov Funciones tuvo que cancelar tu turno del lunes 2/11 a las 10:00.");
ej = await body(await emailRun());
const mCan = rs.enviados.find((e) => e.clave === `tt-email-${eCan}`)?.body;
ok("…pero una cancelación igual sale por email", !Number.isNaN(eCan) && ej.sent === 1 && (await estado(eCan)).status === "sent" && !!mCan);
ok("…con el pie de los avisos que llegan siempre: «Recordatorios y novedades: Mi perfil» (no «Dejar de recibir»)",
   /Recordatorios y novedades: <a href="https:\/\/tutiempo\.com\.ar\/cuenta"[^>]*>Mi perfil<\/a>/.test(mCan?.html ?? "") && !mCan?.html.includes("Dejar de recibir")
   && mCan?.text.includes("Recordatorios y novedades: Mi perfil (https://tutiempo.com.ar/cuenta)") && !mCan?.text.includes("Dejar de recibir"));
await q("update profiles set email_notices = true where id = $1", [mailUser]);
// texto que viene del prestador con HTML (plantilla, nombre del negocio y dirección): todo escapado y ningún link ajeno
const [nombre0, dir0] = Object.values((await q("select name, address from providers where id = $1", [pid]))[0]);
const plantilla0 = await one("select body from message_templates where provider_id = $1 and key = 'rev'", [pid]);
await q("update providers set name = $1, address = $2 where id = $3", [`Barbería "La <b>Esquina</b>" & Cía`, `<img src=x onerror="alert(1)"> Calle 'Uno'`, pid]);
await q("update message_templates set body = $1, enabled = true where provider_id = $2 and key = 'rev'",
  [`<a href="https://otro.com">Promo</a> <script>alert("x")</script> "{barberia}" te espera en {direccion}. ¿Nos dejás tu opinión? {link}`, pid]);
const bRev = Number(await one("insert into bookings (provider_id, client_id, client_name, service_name, source, status, starts_at, ends_at, price) "
  + "values ($1, $2, 'Cliente Mail', 'Corte', 'app', 'done', now() - interval '3 hours', now() - interval '150 minutes', 10000) returning id", [pid, mailUser]));
await q("select notify_booking($1, 'rev')", [bRev]);
const eHtml = Number(await one("select o.id from email_outbox o where o.booking_id = $1 and o.kind = 'rev'", [bRev]));
ej = await body(await emailRun());
const mHtml = rs.enviados.find((e) => e.clave === `tt-email-${eHtml}`)?.body?.html ?? "";
const hrefs = [...mHtml.matchAll(/href="([^"]*)"/g)].map((m) => m[1]);
ok("HTML del prestador: la plantilla, el nombre y la dirección llegan escapados (ni <a>, ni <script>, ni <img>, ni <b>)",
   ej.sent === 1 && !/<a href="https:\/\/otro|<script|<img(?! src="https:\/\/tutiempo\.com\.ar\/icons\/logo-email\.png")|<b>Esquina/.test(mHtml)
   && (mHtml.match(/<img /g) ?? []).length === 1
   && mHtml.includes("&lt;a href=&quot;https://otro.com&quot;&gt;Promo&lt;/a&gt;") && mHtml.includes("&lt;script&gt;alert(&quot;x&quot;)&lt;/script&gt;")
   && mHtml.includes("Barbería &quot;La &lt;b&gt;Esquina&lt;/b&gt;&quot; &amp; Cía") && mHtml.includes("&lt;img src=x onerror=&quot;alert(1)&quot;&gt; Calle &#39;Uno&#39;"),
   mHtml.slice(0, 600));
ok("…y todos los links son del sitio: el del aviso, el único botón (Ver mis turnos) y el de Mi perfil",
   hrefs.length === 3 && hrefs.every((h) => h.startsWith("https://tutiempo.com.ar/")) && hrefs.includes(LINK)
   && (mHtml.match(/display:inline-block/g) ?? []).length === 1 && hrefs.includes("https://tutiempo.com.ar/mis-turnos"), JSON.stringify(hrefs));
await q("update providers set name = $1, address = $2 where id = $3", [nombre0, dir0, pid]);
await q("update message_templates set body = $1 where provider_id = $2 and key = 'rev'", [plantilla0, pid]);
// 10/11 (D43): el aviso de cuenta suspendida y el de activa de nuevo le llegan al profesional por email
const suspOwner = crypto.randomUUID();
await q("insert into auth.users (id, email, raw_user_meta_data, email_confirmed_at) values ($1, 'suspendido@fn.test', '{\"full_name\":\"Prov Suspendido\"}', now())", [suspOwner]);
const suspPid = Number(await one("select register_provider('Uñas <b>Suspendidas</b>', 'Calle 9', array['u'], '2284 9', null)", [], suspOwner));
await q("update providers set status = 'active' where id = $1", [suspPid]);
await q("update provider_private set suspended_reason = $1 where provider_id = $2", ["Reclamos <script>x</script> de clientes", suspPid]);
await q("update providers set status = 'suspended' where id = $1", [suspPid]);
const eSusp = Number(await one("select o.id from email_outbox o join provider_notices n on n.id = o.notice_id where n.provider_id = $1 and n.kind = 'suspended'", [suspPid]));
ej = await body(await emailRun());
const mSusp = rs.enviados.find((e) => e.clave === `tt-email-${eSusp}`)?.body;
const hSusp = [...(mSusp?.html ?? "").matchAll(/href="([^"]*)"/g)].map((m) => m[1]);
ok("D43: «Tu cuenta de TuTiempo está suspendida» le llega al profesional, con el motivo escapado", ej.sent === 1 && (await estado(eSusp)).status === "sent"
   && JSON.stringify(mSusp?.to) === JSON.stringify(["suspendido@fn.test"]) && mSusp?.subject === "Tu cuenta de TuTiempo está suspendida"
   && mSusp?.html.includes("Motivo: Reclamos &lt;script&gt;x&lt;/script&gt; de clientes.") && !mSusp?.html.includes("<script>")
   && mSusp?.html.includes("Uñas &lt;b&gt;Suspendidas&lt;/b&gt;"), JSON.stringify(mSusp ?? {}).slice(0, 400));
ok("D43: …con «Ir a mi panel», WhatsApp y el email de TuTiempo, sin «Dejar de recibir» ni «Mis turnos»",
   JSON.stringify(hSusp) === JSON.stringify(["https://tutiempo.com.ar/panel/agenda", "https://wa.me/5492284722825", "mailto:contacto@tutiempo.com.ar"])
   && mSusp?.html.includes(">Ir a mi panel</a>") && !mSusp?.html.includes("Dejar de recibir") && !mSusp?.html.includes("Mis turnos") && !mSusp?.html.includes("Mi perfil")
   && mSusp?.html.includes("Recibís este email por tu negocio en TuTiempo.")
   && mSusp?.text.includes("Ir a mi panel: https://tutiempo.com.ar/panel/agenda") && mSusp?.text.includes("https://wa.me/5492284722825"), JSON.stringify(hSusp));
await q("update providers set status = 'active' where id = $1", [suspPid]);
ej = await body(await emailRun());
const mAct = rs.enviados.find((e) => e.body?.to?.[0] === "suspendido@fn.test" && e.body?.subject === "Tu cuenta de TuTiempo está activa de nuevo");
ok("D43: al reactivarlo, «Tu cuenta de TuTiempo está activa de nuevo»", ej.sent === 1 && !!mAct && mAct?.body?.html.includes("Tu cuenta está activa de nuevo"));
// 11/11 (D25): cada reserva nueva de la app le llega al profesional por email, con dónde apagarlos
{
  const svcS = Number(await one("insert into services (provider_id, category_id, name, duration_min, price) values ($1, 'u', 'Kapping', 60, 9000) returning id", [suspPid]));
  const bR = Number(await one(`insert into bookings (provider_id, service_id, client_name, service_name, source, status, starts_at, ends_at, price)
    values ($1, $2, 'Ana <b>Pérez</b>', 'Kapping', 'app', 'confirmed', now() + interval '2 days', now() + interval '2 days 1 hour', 9000) returning id`, [suspPid, svcS]));
  ej = await body(await emailRun());
  const mR = rs.enviados.find((e) => e.body?.to?.[0] === "suspendido@fn.test" && /^Nueva reserva: /.test(e.body?.subject ?? ""))?.body;
  const hR = [...(mR?.html ?? "").matchAll(/href="([^"]*)"/g)].map((m) => m[1]);
  ok("D25: «Nueva reserva: …» le llega al profesional, con quién, qué y cuándo (el nombre sin < >)",
     !!mR && mR.subject.startsWith("Nueva reserva: Ana b Pérez /b · ") && mR.html.includes("Ana b Pérez /b reservó Kapping para el ")
     && !/<b>Pérez|&lt;b&gt;Pérez/.test(mR.html), JSON.stringify(mR ?? {}).slice(0, 300));
  ok("D25: …con «Ir a mi panel» y «Perfil → Notificaciones» para dejar de recibirlos (sin «Mis turnos»)",
     hR.includes("https://tutiempo.com.ar/panel/agenda") && hR.includes("https://tutiempo.com.ar/panel/perfil") && !mR?.html.includes("Mis turnos")
     && mR?.text.includes("Para dejar de recibirlos: Perfil → Notificaciones (https://tutiempo.com.ar/panel/perfil)"), JSON.stringify(hR));
  await q("delete from bookings where id = $1", [bR]);
}

// ---------- Usuario que llama: proyecto nuevo (claves asimétricas y publishable/secret) y viejo (HS256) ----------
// Un proyecto nuevo firma las sesiones con ES256 y publica las claves en /auth/v1/.well-known/jwks.json; las claves
// viejas (anon, service_role) pueden estar desactivadas: Auth las rechaza. Proyecto simulado delante del e2e_server.
{
  const PUB = "sb_publishable_prueba";
  const pair = await crypto.subtle.generateKey({ name: "ECDSA", namedCurve: "P-256" }, true, ["sign", "verify"]) as CryptoKeyPair;
  const other = await crypto.subtle.generateKey({ name: "ECDSA", namedCurve: "P-256" }, true, ["sign", "verify"]) as CryptoKeyPair;
  const pubJwk = { ...(await crypto.subtle.exportKey("jwk", pair.publicKey)), kid: "k-nueva", alg: "ES256", use: "sig" };
  let jwksUp = true;
  const authCalls: string[] = [];
  const nuevo = realServe({ port: 0, hostname: "127.0.0.1", onListen: () => {} }, async (req) => {
    const u = new URL(req.url);
    if (u.pathname === "/auth/v1/.well-known/jwks.json") return jwksUp ? Response.json({ keys: [pubJwk] }) : new Response("caído", { status: 503 });
    if (u.pathname === "/auth/v1/user") {
      const key = req.headers.get("apikey") ?? "";
      authCalls.push(key.startsWith("sb_") ? "publishable" : "vieja");
      if (key !== PUB) return Response.json({ message: "Legacy API keys are disabled" }, { status: 401 });
      const tok = (req.headers.get("Authorization") ?? "").slice(7);
      try {
        const c = JSON.parse(atob(tok.split(".")[1].replace(/-/g, "+").replace(/_/g, "/")));
        return Response.json({ id: c.sub, email: c.email ?? null });
      } catch { return Response.json({ msg: "bad_jwt" }, { status: 403 }); }
    }
    // el resto (PostgREST) va al e2e_server de siempre
    return await fetch(BASE + u.pathname + u.search, { method: req.method, headers: req.headers, body: req.body });
  });
  const NUEVO = `http://127.0.0.1:${nuevo.addr.port}`;
  async function es256(payload: Record<string, unknown>, key = pair.privateKey, kid = "k-nueva") {
    const h = b64u(JSON.stringify({ alg: "ES256", typ: "JWT", kid }));
    const p = b64u(JSON.stringify({ iss: `${NUEVO}/auth/v1`, aud: "authenticated", role: "authenticated", exp: Math.floor(Date.now() / 1000) + 3600, ...payload }));
    const s = new Uint8Array(await crypto.subtle.sign({ name: "ECDSA", hash: "SHA-256" }, key, new TextEncoder().encode(`${h}.${p}`)));
    return `${h}.${p}.${b64u(s)}`;
  }
  const saved = Object.fromEntries(["SUPABASE_URL", "SUPABASE_PUBLISHABLE_KEYS", "SUPABASE_SECRET_KEYS", "SUPABASE_JWKS"].map((k) => [k, Deno.env.get(k)]));
  const restore = () => { for (const [k, v] of Object.entries(saved)) v === undefined ? Deno.env.delete(k) : Deno.env.set(k, v); };
  // las claves viejas siguen en el entorno (SUPABASE_ANON_KEY, SUPABASE_SERVICE_ROLE_KEY), pero Auth ya no las acepta
  Deno.env.set("SUPABASE_URL", NUEVO);
  Deno.env.set("SUPABASE_PUBLISHABLE_KEYS", JSON.stringify({ default: PUB }));
  Deno.env.set("SUPABASE_SECRET_KEYS", JSON.stringify({ default: SERVICE }));   // en la prueba, la "secreta" es el JWT del e2e
  const logs: string[] = [];
  const warn0 = console.warn;
  console.warn = (...a: unknown[]) => { logs.push(a.map(String).join(" ")); };
  const post = (name: string, auth: string | null) => fn(name, new Request(`https://fn.test/functions/v1/${name}`, {
    method: "POST", headers: { ...(auth ? { Authorization: auth } : {}), Origin: SITE, "Content-Type": "application/json" }, body: "{}" }));
  try {
    const vieja = await fetch(`${NUEVO}/auth/v1/user`, { headers: { apikey: Deno.env.get("SUPABASE_ANON_KEY")!, Authorization: `Bearer ${await es256({ sub: owner })}` } });
    await vieja.body?.cancel();
    ok("proyecto nuevo (simulado): Auth rechaza la clave anon vieja, como en el proyecto de prueba (401)", vieja.status === 401);

    const tok = await es256({ sub: owner, email: "prov@fn.test" });
    authCalls.length = 0;
    let rr = await post("mp-oauth", `Bearer ${tok}`);
    let jj = await body(rr);
    ok("proyecto nuevo: Conectar Mercado Pago con una sesión ES256 devuelve la URL de autorización (antes: 401 login_required)",
       rr.status === 200 && String(jj.url).startsWith("https://auth.mercadopago.com/authorization"), `${rr.status} ${JSON.stringify(jj)}`);
    ok("…la firma se verifica con las claves públicas del proyecto, sin preguntarle a Auth con una apikey", authCalls.length === 0, authCalls.join(","));
    rr = await post("mp-create-preference", `Bearer ${tok}`);
    jj = await body(rr);
    ok("proyecto nuevo: mp-create-preference reconoce al usuario (pasa a validar el pedido: 400 bad_request, no 401)", rr.status === 400 && jj.error === "bad_request", `${rr.status} ${JSON.stringify(jj)}`);

    // rechazos, cada uno con su motivo en el log
    const cases: [string, string | null, string][] = [
      ["sin Authorization", null, "sin_authorization"],
      ["con la clave publishable (sin sesión)", `Bearer ${PUB}`, "no_es_jwt"],
      ["con la clave anon (JWT con role anon)", `Bearer ${Deno.env.get("SUPABASE_ANON_KEY")}`, "rol_no_authenticated"],
      ["vencido", `Bearer ${await es256({ sub: owner, exp: Math.floor(Date.now() / 1000) - 60 })}`, "vencido"],
      ["firmado con otra clave", `Bearer ${await es256({ sub: owner }, other.privateKey)}`, "firma_invalida"],
      ["con un kid que el proyecto no tiene", `Bearer ${await es256({ sub: owner }, other.privateKey, "k-ajena")}`, "kid_desconocido"],
      ["de otro emisor", `Bearer ${await es256({ sub: owner, iss: "https://otro.test" })}`, "emisor_desconocido"],
      ["alg none", `Bearer ${b64u(JSON.stringify({ alg: "none" }))}.${b64u(JSON.stringify({ sub: owner, role: "authenticated", exp: Math.floor(Date.now() / 1000) + 60 }))}.`, "alg_no_soportado"],
    ];
    for (const [name, auth, reason] of cases) {
      logs.length = 0;
      const res = await post("mp-oauth", auth);
      const b = await body(res);
      const line = logs.find((l) => l.startsWith("caller: rechazado")) ?? "";
      const secret = auth ? auth.slice(7) : "";
      const sig = secret.split(".")[2] ?? "";
      ok(`rechaza ${name}: 401 login_required y el log dice "${reason}" sin el token`,
         res.status === 401 && b.error === "login_required" && line.includes(`(${reason}`)
         && (!secret || (!line.includes(secret) && (sig.length < 8 || !line.includes(sig)))), `${res.status} ${line}`);
    }

    // SUPABASE_JWKS inyectada: sirve aunque el endpoint de claves no responda
    jwksUp = false;
    Deno.env.set("SUPABASE_JWKS", JSON.stringify({ keys: [pubJwk] }));
    rr = await post("mp-oauth", `Bearer ${await es256({ sub: owner })}`);
    ok("con SUPABASE_JWKS (inyectada por Supabase) no hace falta pedir las claves", rr.status === 200, String(rr.status));
    await rr.body?.cancel();
    Deno.env.delete("SUPABASE_JWKS");

    // clave nueva que todavía no está en la lista guardada y el endpoint caído: se le pregunta a Auth con la publishable
    authCalls.length = 0;
    rr = await post("mp-oauth", `Bearer ${await es256({ sub: owner }, pair.privateKey, "k-rotada")}`);
    ok("si no se pueden leer las claves públicas, le pregunta a Auth con la clave publishable",
       rr.status === 200 && authCalls.length === 1 && authCalls[0] === "publishable", `${rr.status} ${authCalls.join(",")}`);
    await rr.body?.cancel();
    jwksUp = true;

    // HS256 en un proyecto con claves nuevas: Auth con la publishable
    authCalls.length = 0;
    rr = await post("mp-oauth", `Bearer ${await jwt({ sub: owner, role: "authenticated" })}`);
    ok("sesión HS256 con claves nuevas: le pregunta a Auth con la publishable y anda", rr.status === 200 && authCalls[0] === "publishable", `${rr.status} ${authCalls.join(",")}`);
    await rr.body?.cancel();

    // qué clave usa cada cliente
    ok("projectKey: la nueva por nombre (default) antes que la vieja", utilMod.projectKey("publishable") === PUB && utilMod.projectKey("secret") === SERVICE);
    Deno.env.set("SUPABASE_PUBLISHABLE_KEYS", "{}");
    Deno.env.set("SUPABASE_SECRET_KEYS", "");
    ok("projectKey: sin claves nuevas, las viejas (proyecto viejo)", utilMod.projectKey("publishable") === Deno.env.get("SUPABASE_ANON_KEY") && utilMod.projectKey("secret") === SERVICE);
  } finally {
    console.warn = warn0;
    restore();
    await nuevo.shutdown();
  }
  // proyecto viejo (HS256, solo claves viejas): sigue igual (todo lo de arriba ya lo usó)
  const rr = await fn("mp-oauth", new Request("https://fn.test/functions/v1/mp-oauth", {
    method: "POST", headers: { Authorization: `Bearer ${await jwt({ sub: owner, role: "authenticated" })}`, Origin: SITE } }));
  ok("proyecto viejo (HS256 y clave anon): Conectar Mercado Pago sigue andando", rr.status === 200, String(rr.status));
  await rr.body?.cancel();
}

// ---------- H32: un error de la base nunca es "no es prestador" (ni "no hay reservas", ni "no hay cuenta") ----------
// La base de la prueba es como un proyecto nuevo (supabase_emulation.sql sin permisos por defecto): service_role tiene
// solo los permisos que dan las migraciones. Sacándole uno se ve qué responde cada función.
{
  const logs: string[] = [];
  const e0 = console.error, w0 = console.warn;
  console.error = (...a: unknown[]) => { logs.push(a.map(String).join(" ")); };
  console.warn = (...a: unknown[]) => { logs.push(a.map(String).join(" ")); };
  const asUser = async (uid: string) => ({ Authorization: `Bearer ${await jwt({ sub: uid, role: "authenticated" })}`, Origin: SITE, "Content-Type": "application/json" });
  const oauthPost = async (uid: string) => fn("mp-oauth", new Request("https://fn.test/functions/v1/mp-oauth", { method: "POST", headers: await asUser(uid) }));
  const without = async (grant: string, table: string, run: () => Promise<Response>) => {
    await db.query(`revoke ${grant} on public.${table} from service_role`);
    try { return await run(); } finally { await db.query(`grant ${grant} on public.${table} to service_role`); }
  };
  try {
    let res = await oauthPost(owner);
    ok("H32: con los permisos de la migración, Conectar Mercado Pago anda (proyecto nuevo)", res.status === 200, String(res.status));
    await res.body?.cancel();

    logs.length = 0;
    res = await without("select", "providers", () => oauthPost(owner));
    let b = await body(res);
    ok("H32: sin permiso sobre providers responde 500 server_error, no 403 not_a_provider",
       res.status === 500 && b.error === "server_error", `${res.status} ${JSON.stringify(b)}`);
    ok("…y el log dice qué consulta falló y por qué (42501, permission denied)",
       logs.some((l) => l.includes("db: falló buscar el prestador del usuario") && l.includes("42501") && l.includes("permission denied")), logs.join(" | "));

    logs.length = 0;
    res = await without("insert", "mp_oauth_states", () => oauthPost(owner));
    b = await body(res);
    ok("H32: si no se puede guardar el state del OAuth, 500 (no una URL que después falla)", res.status === 500 && logs.some((l) => l.includes("guardar el state del OAuth")), `${res.status} ${logs.join(" | ")}`);

    logs.length = 0;
    const nobody = crypto.randomUUID();
    await q("insert into auth.users (id, email) values ($1, 'nadie@fn.test')", [nobody]);
    res = await oauthPost(nobody);
    b = await body(res);
    ok("H32: un usuario que de verdad no es prestador: 403 not_a_provider, con el motivo en el log",
       res.status === 403 && b.error === "not_a_provider" && logs.some((l) => l.includes("mp-oauth: not_a_provider") && l.includes(nobody)), `${res.status} ${logs.join(" | ")}`);

    logs.length = 0;
    // una reserva en hold de la clienta (directo en la base: a esta altura el prestador ya desconectó Mercado Pago)
    const ids = [Number(await one("insert into bookings (provider_id, service_id, client_id, client_name, service_name, source, status, starts_at, ends_at, price, deposit, hold_expires_at) "
      + "values ($1, $2, $3, 'Ana', 'Corte', 'app', 'hold', now() + interval '20 days', now() + interval '20 days 30 minutes', 10000, 5000, now() + interval '10 minutes') returning id", [pid, sv, cli]))];
    const cliHeaders = await asUser(cli);
    res = await without("select", "bookings", () => fn("mp-create-preference", new Request("https://fn.test/functions/v1/mp-create-preference", {
      method: "POST", headers: cliHeaders, body: JSON.stringify({ booking_ids: ids }) })));
    b = await body(res);
    ok("H32: sin permiso sobre bookings, mp-create-preference responde 500 (no hold_expired) y lo loguea",
       res.status === 500 && b.error === "server_error" && logs.some((l) => l.includes("leer las reservas") && l.includes("42501")), `${res.status} ${JSON.stringify(b)} ${logs.join(" | ")}`);
    await q("delete from bookings where id = $1", [ids[0]]);

    logs.length = 0;
    res = await without("select", "mp_accounts", () => webhook(pid, null, "999000111"));
    ok("H32: si el webhook no puede leer la cuenta, 500 (Mercado Pago reintenta), no 'proveedor desconocido'",
       res.status === 500 && logs.some((l) => /db: falló leer la(s)? cuenta/.test(l) && l.includes("42501")), `${res.status} ${logs.join(" | ")}`);
    await res.body?.cancel();

    // las del cron usan solo funciones de la base: sin permisos sobre las tablas, igual andan
    const tablesOfCron = ["refunds", "payments"];
    for (const t of tablesOfCron) await db.query(`revoke all on public.${t} from service_role`);
    try {
      const rr = await refundsRun();
      ok("H32: mp-refunds no lee tablas directo (todo por funciones de la base)", rr.status === 200, String(rr.status));
      await rr.body?.cancel();
    } finally {
      await db.query("grant select, insert, update on public.payments, public.refunds to service_role");
    }
  } finally {
    console.error = e0;
    console.warn = w0;
  }
}

// ---------- Bloque C: push-send manda las notificaciones (servicio de push falso que verifica VAPID y descifra) ----------
{
  const pushRun = (key = CRON) => fn("push-send", new Request("https://fn.test/functions/v1/push-send", { method: "POST", headers: { Authorization: `Bearer ${key}` } }));
  const cli = crypto.randomUUID();
  await q("insert into auth.users (id, email, raw_user_meta_data, email_confirmed_at) values ($1, 'push@fn.test', '{\"full_name\":\"Paula Push Gómez\"}', now())", [cli]);
  const subDev = async (user: string, nombre: string) => {
    const d = await ps.dispositivo(nombre);
    // directo en la tabla (push_subscribe solo acepta servicios de push reales; el falso es localhost)
    await q("insert into push_subscriptions (user_id, endpoint, p256dh, auth, label) values ($1, $2, $3, $4, $5)", [user, d.endpoint, d.p256dh, d.auth, nombre]);
    return d;
  };
  const dA = await subDev(cli, "celu"), dB = await subDev(cli, "viejo"), dC = await subDev(cli, "caido"), dD = await subDev(cli, "otra-clave");
  const dOwner = await subDev(owner, "prestador");
  await q("delete from push_outbox where subscription_id not in (select id from push_subscriptions where endpoint like $1)", [ps.origin + "%"]);
  // los turnos de esta parte van de :35 a :55 de una hora: los de book() ocupan de :00 a :30 (de 8 a 19 h, pasado mañana
  // y el día siguiente), así no se pisan sea la hora que sea (con "ahora + 30/50 h" chocaban según la hora en que corriera la
  // prueba: de 9 a 13 y de 18 a 20 UTC)
  const sinPisar = (h: number) => `date_trunc('hour', now() + interval '${h} hours') + interval '35 minutes', date_trunc('hour', now() + interval '${h} hours') + interval '55 minutes'`;
  const bk = Number(await one(`insert into bookings (provider_id, client_id, client_name, service_name, source, status, starts_at, ends_at, price) values ($1, $2, 'Paula Push Gómez', 'Corte', 'app', 'hold', ${sinPisar(30)}, 12500) returning id`, [pid, cli]));
  await q("update bookings set status = 'confirmed' where id = $1", [bk]);
  await q("select notify_booking($1, 'conf')", [bk]);
  const outbox = async () => (await q("select o.id, o.kind, o.status, o.attempts, o.last_status, s.label from push_outbox o left join push_subscriptions s on s.id = o.subscription_id where o.booking_id = $1 order by o.id", [bk]));
  ok("push: la confirmación quedó en la cola para los 4 dispositivos y la nueva reserva para el prestador",
     (await outbox()).filter((x: any) => x.kind === "conf").length === 4 && (await outbox()).filter((x: any) => x.kind === "new_booking").length === 1);
  let rr = await pushRun("otra-clave-cualquiera-de-mas-de-32-caracteres");
  ok("push-send sin la clave del cron: 403 y no manda nada", rr.status === 403 && ps.recibidos.length === 0);
  Deno.env.delete("VAPID_PRIVATE_KEY");
  const e0 = console.error; console.error = () => {};
  rr = await pushRun();
  console.error = e0;
  ok("push-send sin las claves VAPID: 500 (config) y no toma los pendientes", rr.status === 500 && (await body(rr)).error === "config"
     && (await outbox()).every((x: any) => x.status === "pending") && Number(await one("select count(*) from push_outbox where next_attempt_at > now()")) === 0);
  Deno.env.set("VAPID_PRIVATE_KEY", VAPID_PRIV);
  ps.responder("viejo", 410); ps.responder("caido", 503); ps.responder("otra-clave", 403);
  const logs: string[] = []; console.error = (...a: unknown[]) => logs.push(a.join(" "));
  rr = await pushRun();
  console.error = e0;
  const res = await body(rr);
  ok("push-send manda: 2 enviadas (celu y prestador), 1 vencida, 2 fallidas", rr.status === 200 && res.sent === 2 && res.gone === 1 && res.failed === 2, JSON.stringify(res));
  const rCelu = ps.recibidos.find((x) => x.device === "celu")!;
  ok("el servicio de push verificó la firma VAPID (RFC 8292: ES256 con la clave k, para su origen, por menos de 24 h)", rCelu.vapidOk, rCelu.vapidWhy);
  const hastaTurno = Number(await one("select extract(epoch from starts_at - now())::int from bookings where id = $1", [bk]));
  ok("…cifrado aes128gcm, con TTL hasta el turno, urgencia alta y Topic del turno", rCelu.encoding === "aes128gcm" && Math.abs(rCelu.ttl - hastaTurno) <= 120
     && rCelu.urgency === "high" && rCelu.topic === `turno-${bk}`, JSON.stringify({ ...rCelu, payload: undefined }));
  ok("el dispositivo descifra el mensaje (RFC 8291): título, texto, adónde lleva y la etiqueta", rCelu.payload.title === "Turno confirmado"
     && /^Prov Funciones · (dom|lun|mar|mié|jue|vie|sáb) \d\d\/\d\d, \d\d:\d\d$/.test(rCelu.payload.body) && rCelu.payload.url === `/turno/${bk}` && rCelu.payload.tag === `turno-${bk}`, JSON.stringify(rCelu.payload));
  ok("…y nada más (sin montos ni datos de otros)", JSON.stringify(Object.keys(rCelu.payload).sort()) === '["body","tag","title","url"]' && !JSON.stringify(rCelu.payload).includes("$"));
  const rOwner = ps.recibidos.find((x) => x.device === "prestador")!;
  ok("al prestador: «Nueva reserva» con el nombre de pila del cliente (sin apellido)", rOwner.payload.title === "Nueva reserva" && rOwner.payload.body.startsWith("Paula · Corte · ")
     && !rOwner.payload.body.includes("Gómez") && /^\/panel\/agenda\?dia=\d{4}-\d\d-\d\d$/.test(rOwner.payload.url), JSON.stringify(rOwner.payload));
  const after = await outbox();
  ok("en la base: enviadas, la del 503 para reintentar, la del 403 fallida", after.filter((x: any) => x.status === "sent").length === 2
     && after.some((x: any) => x.label === "caido" && x.status === "pending" && x.attempts === 1 && x.last_status === 503)
     && after.some((x: any) => x.label === "otra-clave" && x.status === "failed" && x.last_status === 403));
  ok("410: la suscripción vencida se borró", Number(await one("select count(*) from push_subscriptions where endpoint = $1", [dB.endpoint])) === 0);
  // 10/11: …y queda el rastro (cuenta, dispositivo, servidor de push y código), sin el endpoint
  const gone = await q("select label, host, status, kind from push_gone order by id desc limit 1");
  ok("410: queda el rastro en push_gone (dispositivo, servidor, código; sin el endpoint)", gone.length === 1 && gone[0].label === "viejo" && gone[0].status === 410
     && gone[0].kind === "conf" && !!gone[0].host && !String(gone[0].host).includes("/"), JSON.stringify(gone));
  ok("el log dice qué pasó con el 403 (clave VAPID) sin el contenido ni el endpoint completo", logs.some((l) => l.includes("rechazó la firma VAPID (403)"))
     && !logs.some((l) => l.includes(dA.endpoint) || l.includes(dD.endpoint) || l.includes("Turno confirmado")));
  const n0 = ps.recibidos.length;
  ok("una segunda corrida no manda nada otra vez", (await body(await pushRun())).sent === 0 && ps.recibidos.length === n0);
  await q("update push_outbox set next_attempt_at = now() where status = 'pending'");
  ok("el reintento del 503 sale", (await body(await pushRun())).sent === 1 && ps.recibidos.filter((x) => x.device === "caido").length === 2
     && (await outbox()).some((x: any) => x.label === "caido" && x.status === "sent"));
  // endpoint de un servicio desconocido (no debería estar en la tabla, pero si está, la función no lo llama)
  await q("insert into push_subscriptions (user_id, endpoint, p256dh, auth) values ($1, 'https://interno.evil.test/robar', $2, $3)", [cli, dA.p256dh, dA.auth]);
  const bk2 = Number(await one(`insert into bookings (provider_id, client_id, client_name, service_name, source, status, starts_at, ends_at, price) values ($1, $2, 'Paula', 'Corte', 'app', 'confirmed', ${sinPisar(50)}, 12500) returning id`, [pid, cli]));
  await q("select notify_booking($1, 'conf')", [bk2]);
  console.error = () => {};
  await pushRun();
  console.error = e0;
  ok("un endpoint de un servicio desconocido no se llama: falla sin reintentos", (await q("select o.status, o.last_status from push_outbox o join push_subscriptions s on s.id = o.subscription_id where s.endpoint = 'https://interno.evil.test/robar'"))[0]?.status === "failed");
  ok("sin el secreto PUSH_TEST_ORIGINS, el servicio falso tampoco sería aceptado (solo los conocidos)", !(await import("../../supabase/functions/_shared/webpush.ts")).knownEndpoint(dA.endpoint));
  await ps.cerrar();
}

// ---------- Paso 1 (v4): el pago se registra aunque el aviso no llegue (mp-reconcile) y la vuelta funciona sin sesión ----------
{
  // prestador propio (las partes anteriores desconectan y rompen llaves a propósito)
  const owner2 = crypto.randomUUID(), cli2 = crypto.randomUUID();
  await q("insert into auth.users (id, email, raw_user_meta_data) values ($1, 'prov2@fn.test', '{\"full_name\":\"Prov Dos\"}'), ($2, 'leo@fn.test', '{\"full_name\":\"Leo Fn\"}')", [owner2, cli2]);
  const pid2 = Number(await one("select register_provider('Prov Consulta', 'Calle 2', array['b'], '2284 2', '30111999')", [], owner2));
  await q("update providers set status = 'active' where id = $1", [pid2]);
  await q("update provider_settings set online = true, notice_min = 0, deposit_pct = 50, pay_mode = 'deposit' where provider_id = $1", [pid2]);
  await q("delete from provider_hours where provider_id = $1", [pid2]);
  await q("insert into provider_hours select $1, g, 1, '08:00', '21:00' from generate_series(0, 6) g", [pid2]);
  const sv2 = Number(await one("insert into services (provider_id, category_id, name, duration_min, price) values ($1, 'b', 'Barba', 30, 10000) returning id", [pid2]));
  mp.codigo("c-P2", "1201");
  await oauth(owner2, "c-P2");
  const acc2 = await (async () => (await q("select id from mp_accounts where provider_id = $1 and status = 'active'", [pid2]))[0])();
  let n2 = 0;
  const book2 = async (): Promise<number[]> => {
    const k = n2++;
    const day = new Date(Date.now() + (3 + Math.floor(k / 12)) * 864e5).toISOString().slice(0, 10);
    return (await one("select book_slot($1, $2)", [sv2, `${day}T${String(8 + (k % 12)).padStart(2, "0")}:00:00-03:00`], cli2)).booking_ids.map(Number);
  };
  const open = async (ids: number[]) => {
    const rr = await preference(cli2, ids);
    return new URL(mp.preferencias.at(-1)!.body.back_urls.success).searchParams.get("pago")!;
  };
  // checkout_status como lo llama la pantalla de regreso, sin sesión (rol anon)
  const status = async (token: string) => {
    await db.query("begin");
    try { await db.query("set local role anon"); const rr = await db.query("select checkout_status($1) as s", [token]); await db.query("commit"); return rr.rows[0].s; }
    catch (e) { await db.query("rollback"); throw e; }
  };
  const poke = async (token: string) => fn("mp-reconcile", new Request("https://fn.test/functions/v1/mp-reconcile", {
    method: "POST", headers: { Origin: SITE, "Content-Type": "application/json" }, body: JSON.stringify({ token }) }));
  const cron = async (key = CRON) => fn("mp-reconcile", new Request("https://fn.test/functions/v1/mp-reconcile", { method: "POST", headers: { Authorization: `Bearer ${key}` } }));

  // 1) pagó, el aviso nunca llegó: la pantalla de regreso pide consultar y queda confirmado
  const k1 = await book2();
  const t1 = await open(k1);
  let s1 = await status(t1);
  ok("Paso 1: sin sesión, la vuelta ve el estado con el token: pago en curso, servicio, prestador, día y hora (nada del cliente)",
     s1?.state === "waiting" && s1.service === "Barba" && s1.provider === "Prov Consulta" && /^\d{4}-\d\d-\d\d$/.test(s1.date) && /^\d\d:00$/.test(s1.time)
     && !JSON.stringify(s1).includes("Leo") && !("amount" in s1), JSON.stringify(s1));
  ok("Paso 1: un token que no existe no muestra nada", (await status("0".repeat(64))) === null && (await status("x")) === null);
  mp.pago({ id: "9301", collector: "1201", status: "approved", amount: 6000, fee: 1000, ref: k1.join(",") });
  r = await poke(t1);
  s1 = await status(t1);
  ok("Paso 1: el pago sin aviso se registra al consultar (la vuelta lo pide): turno confirmado", r.status === 200 && (await st(k1[0])) === "confirmed" && s1?.state === "confirmed",
     `${r.status} ${JSON.stringify(await body(r))} ${JSON.stringify(s1)}`);
  ok("Paso 1: queda el rastro 'recovered' (en Para revisar se ve que los avisos no llegan)", (await evento("9301", "recovered")) === 1);
  ok("Paso 1: el cobro queda cerrado como pagado", (await one("select closed_reason from mp_checkouts where token_hash = checkout_hash($1)", [t1])) === "paid");
  const nb = mp.busquedas.length;
  await poke(t1);
  ok("Paso 1: un cobro cerrado no se vuelve a consultar", mp.busquedas.length === nb);
  r = await webhook(pid2, Number(acc2.id), "9301");
  ok("Paso 1: si después llega el aviso, no se registra dos veces", r.status === 200 && (await body(r)).result?.status === "already_processed"
     && Number(await one("select count(*) from payments where mp_payment_id = '9301'")) === 1);

  // 2) la vuelta consulta a lo sumo cada 15 segundos
  const k2 = await book2();
  const t2 = await open(k2);
  await poke(t2);
  const nb2 = mp.busquedas.length;
  await poke(t2);
  ok("Paso 1: la pantalla de regreso consulta a lo sumo cada 15 segundos por cobro", mp.busquedas.length === nb2);
  ok("Paso 1: mp-reconcile sin CRON_SECRET ni token → 403", (await cron("otra")).status === 403);

  // 3) el cron: lo que toca consultar, y el aviso rechazado que adelanta la consulta
  mp.pago({ id: "9302", collector: "1201", status: "approved", amount: 6000, fee: 1000, ref: k2.join(",") });
  await webhook(pid2, Number(acc2.id), "9302", { firma: false });   // el aviso llega con la firma mal (como el 30/10)
  ok("Paso 1: un aviso rechazado deja el cobro para la próxima corrida del cron",
     (await one("select next_check_at <= now() from mp_checkouts where token_hash = checkout_hash($1)", [t2])) === true);
  r = await cron();
  ok("Paso 1: el cron registra el pago del aviso rechazado: confirmado, con rastro bad_signature y recovered",
     r.status === 200 && (await st(k2[0])) === "confirmed" && (await evento("9302", "bad_signature")) === 1 && (await evento("9302", "recovered")) === 1,
     `${r.status} ${JSON.stringify(await body(r))}`);

  // 4) pago tardío: el hold venció y otro tomó el horario → se devuelve, nunca queda sin registrar
  const k3 = await book2();
  const t3 = await open(k3);
  await q("update bookings set status = 'expired', hold_expires_at = null where id = any($1)", [k3]);
  await q("insert into bookings (provider_id, client_name, service_name, source, status, starts_at, ends_at, price) select provider_id, 'Otro', 'Barba', 'manual', 'confirmed', starts_at, ends_at, 10000 from bookings where id = $1", [k3[0]]);
  ok("Paso 1: hold vencido sin pago → 'checking' (todavía se le pregunta a Mercado Pago)", (await status(t3))?.state === "checking");
  mp.pago({ id: "9303", collector: "1201", status: "approved", amount: 6000, fee: 1000, ref: k3.join(",") });
  await q("update mp_checkouts set next_check_at = now() where token_hash = checkout_hash($1)", [t3]);
  await cron();
  ok("Paso 1: pago tardío con el horario tomado → registrado y con la devolución pedida (slot_taken)",
     (await one("select outcome from payments where mp_payment_id = '9303'")) === "refund"
     && Number(await one("select count(*) from refunds r join payments p on p.id = r.payment_id where p.mp_payment_id = '9303' and r.reason = 'slot_taken'")) === 1
     && (await status(t3))?.state === "refunded");

  // 4b) D29: la consulta encuentra el pago cuando la hora del turno ya pasó → se devuelve, aunque el horario esté libre
  const k5 = await book2();
  const t5 = await open(k5);
  await q("update bookings set status = 'expired', hold_expires_at = null, starts_at = now() - interval '3 hours', ends_at = now() - interval '150 minutes' where id = any($1)", [k5]);
  mp.pago({ id: "9305", collector: "1201", status: "approved", amount: 6000, fee: 1000, ref: k5.join(",") });
  await q("update mp_checkouts set next_check_at = now() where token_hash = checkout_hash($1)", [t5]);
  await cron();
  ok("D29: pago recuperado de un turno que ya pasó → se devuelve (booking_past) y no se confirma",
     (await st(k5[0])) === "expired" && (await one("select outcome from payments where mp_payment_id = '9305'")) === "refund"
     && Number(await one("select count(*) from refunds r join payments p on p.id = r.payment_id where p.mp_payment_id = '9305' and r.reason = 'booking_past'")) === 1
     && (await status(t5))?.state === "refunded");

  // 4c) el pago ya se devolvió a mano desde Mercado Pago antes de que la app lo registrara (como los del 30/10)
  const k6 = await book2();
  const t6 = await open(k6);
  mp.pago({ id: "9306", collector: "1201", status: "refunded", amount: 6000, fee: 1000, ref: k6.join(","), refunded: 6000 });
  await q("update mp_checkouts set next_check_at = now() where token_hash = checkout_hash($1)", [t6]);
  await cron();
  ok("Paso 1: un pago ya devuelto en Mercado Pago no se registra, deja el rastro y el cobro se cierra (no se sigue preguntando)",
     Number(await one("select count(*) from payments where mp_payment_id = '9306'")) === 0 && (await evento("9306", "recovered")) === 1
     && (await one("select closed_reason from mp_checkouts where token_hash = checkout_hash($1)", [t6])) === "paid");

  // 5) Mercado Pago no responde la búsqueda: queda abierto, con el error, para más tarde
  const k4 = await book2();
  const t4 = await open(k4);
  mp.estado.busquedaRota = true;
  await q("update mp_checkouts set next_check_at = now() where token_hash = checkout_hash($1)", [t4]);
  const err0 = console.error; console.error = () => {};
  await cron();
  console.error = err0;
  mp.estado.busquedaRota = false;
  const c4 = (await q("select checks, last_error, closed_at, next_check_at > now() + interval '1 minute' as later from mp_checkouts where token_hash = checkout_hash($1)", [t4]))[0];
  ok("Paso 1: si Mercado Pago falla, el cobro sigue abierto con el error y se reintenta más tarde", c4.checks === 1 && /respondió 500/.test(c4.last_error) && c4.closed_at === null && c4.later, JSON.stringify(c4));
  ok("Paso 1: sin pago en Mercado Pago, el cobro sigue esperando (no se cierra solo antes de los 3 días)",
     (await one("select closed_at is null from mp_checkouts where token_hash = checkout_hash($1)", [t2])) === false   // el 2 sí se pagó
     && (await status(t4))?.state === "waiting");

  // 5b) R-Q1: un cobro sin cuenta (viejo) lo cobró una cuenta que ya no es la activa: la activa responde sin el pago y
  // se sigue preguntando con las otras del negocio
  const k7 = await book2();
  const t7 = await open(k7);
  mp.pago({ id: "9307", collector: "1201", status: "approved", amount: 6000, fee: 1000, ref: k7.join(",") });
  mp.codigo("c-P2b", "1202");
  await oauth(owner2, "c-P2b");   // otra cuenta pasa a cobrar; la 1201 queda de solo devoluciones
  await q("update mp_checkouts set mp_account_id = null, next_check_at = now() where token_hash = checkout_hash($1)", [t7]);
  const nb7 = mp.busquedas.length;
  await cron();
  ok("R-Q1) la cuenta activa respondió sin el pago: se pregunta también a la vieja y el pago se registra",
     (await st(k7[0])) === "confirmed" && mp.busquedas.length - nb7 === 2
     && (await one("select a.mp_user_id from payments p join mp_accounts a on a.id = p.mp_account_id where p.mp_payment_id = '9307'")) === "1201");

  // 6) Para revisar: el resumen de avisos rechazados y recuperados
  const admin = crypto.randomUUID();
  await q("insert into auth.users (id, email) values ($1, 'admin2@fn.test')", [admin]);
  await q("insert into app_admins (user_id) values ($1) on conflict do nothing", [admin]);
  const rev = await one("select admin_review()", [], admin).catch((e: Error) => ({ error: e.message }));
  ok("Paso 1: Para revisar resume los avisos rechazados (cuántos, el último motivo) y los pagos sin aviso",
     rev?.webhook_alert?.rejected >= 3 && rev.webhook_alert.recovered >= 3 && typeof rev.webhook_alert.rejected_reason === "string"
     && rev.webhook_events.some((e: any) => e.reason === "bad_signature" && e.detail && e.hits >= 1), JSON.stringify(rev?.webhook_alert ?? rev));
}

// ---------- 3d (D49, D57, D58, R-C1): la cuenta secundaria de un integrante ----------
{
  const own3 = crypto.randomUUID(), cli3 = crypto.randomUUID();
  await q("insert into auth.users (id, email, raw_user_meta_data) values ($1, 'andrea-3d@fn.test', '{\"full_name\":\"Andrea\"}'), ($2, 'leo-3d@fn.test', '{\"full_name\":\"Leo\"}')", [own3, cli3]);
  const p3 = Number(await one("select register_provider('Peluquería 3d', 'Calle 3', array['b'], '2284 3', '30333444')", [], own3));
  await q("update providers set status = 'active' where id = $1", [p3]);
  await q("update provider_settings set online = true, notice_min = 0, deposit_pct = 50, pay_mode = 'deposit' where provider_id = $1", [p3]);
  await q("delete from provider_hours where provider_id = $1", [p3]);
  await q("insert into provider_hours select $1, g, 1, '08:00', '21:00' from generate_series(0, 6) g", [p3]);
  const sv3 = Number(await one("insert into services (provider_id, category_id, name, duration_min, price) values ($1, 'b', 'Corte', 30, 10000) returning id", [p3], own3));
  const pablo = Number((await one("select staff_save(null, 'Pablo', 1, $1::bigint[])", [[sv3]], own3)).id);
  mp.codigo("c-3dP", "3001");
  await oauth(own3, "c-3dP");
  const link = async (staff: number) => fn("mp-oauth", new Request("https://fn.test/functions/v1/mp-oauth", {
    method: "POST", headers: { Authorization: `Bearer ${await jwt({ sub: own3, role: "authenticated" })}`, Origin: SITE, "Content-Type": "application/json" },
    body: JSON.stringify({ staff }) }));
  let n3 = 0;
  const book3 = async (staff: number | null) => {
    const day = new Date(Date.now() + 3 * 864e5).toISOString().slice(0, 10);
    const r = await one("select book_slot($1, $2, 0, 0, 'mp', '{}', '{}', $3)", [sv3, `${day}T${String(9 + n3++).padStart(2, "0")}:00:00-03:00`, staff], cli3);
    return r.booking_ids.map(Number) as number[];
  };
  let rr = await link(pablo);
  ok("3d: con las secundarias apagadas, no hay link para el integrante (secondary_off)", rr.status === 409 && (await body(rr)).error === "secondary_off");
  await q("update app_settings set secondary_accounts_on = true");
  const tit = Number(await one("select id from provider_staff where provider_id = $1 and is_default", [p3]));
  rr = await link(tit);
  ok("3d: la titular no pide link (cobra en la principal)", rr.status === 409 && (await body(rr)).error === "staff_is_owner");
  rr = await link(pablo);
  const state = new URL((await body(rr)).url).searchParams.get("state");
  ok("3d: el link de Pablo guarda su integrante en el state", rr.status === 200 && Number(await one("select staff_id from mp_oauth_states where state = $1", [state])) === pablo);
  await q("update mp_oauth_states set created_at = now() - interval '3 hours' where state = $1", [state]);
  mp.codigo("c-3dS", "3002");
  rr = await fn("mp-oauth", new Request(`https://fn.test/functions/v1/mp-oauth?code=c-3dS&state=${state}`));
  const S2 = (await q("select id, is_primary, confirmed_at, status from mp_accounts where provider_id = $1 and mp_user_id = '3002'", [p3]))[0];
  ok("3d: Pablo conecta con el link (vale 24 h): vuelve con mp_staff=1 y queda como secundaria sin confirmar",
     rr.headers.get("location") === `${SITE}/?mp_connected=1&mp_staff=1` && S2?.is_primary === false && S2?.confirmed_at === null && S2?.status === "active",
     String(rr.headers.get("location")));
  const P1 = (await q("select id from mp_accounts where provider_id = $1 and mp_user_id = '3001'", [p3]))[0];
  const llave = async (user: string) => (await (async () => { const row = (await q("select provider_id, access_token, mp_user_id from mp_accounts where provider_id = $1 and mp_user_id = $2", [p3, user]))[0];
    return await utilMod.decryptToken(row.access_token, Number(row.provider_id), row.mp_user_id, "access_token"); })());
  let bb = await book3(pablo);
  rr = await preference(cli3, bb);
  ok("3d: sin confirmar, el turno de Pablo se cobra en la principal", rr.status === 200 && mp.preferencias.at(-1)!.llave === await llave("3001"));
  await one("select mp_confirm($1)", [S2.id], own3);
  bb = await book3(pablo);
  rr = await preference(cli3, bb);
  const pf = mp.preferencias.at(-1)!;
  ok("3d: confirmada, el turno de Pablo se cobra con la llave de Pablo y el aviso dice su cuenta",
     rr.status === 200 && pf.llave === await llave("3002")
     && pf.body.notification_url === `${BASE}/functions/v1/mp-webhook?provider=${p3}&account=${S2.id}&source_news=webhooks`, pf.body.notification_url);
  ok("3d (R-C1): la clave de idempotencia del cobro incluye la cuenta", pf.clave === `pref-${S2.id}-${bb.join("-")}`, pf.clave);
  ok("3d: el cobro queda anotado con la cuenta de Pablo", Number(await one("select mp_account_id from mp_checkouts where $1 = any(booking_ids) order by created_at desc limit 1", [bb[0]])) === Number(S2.id));
  mp.pago({ id: "93001", collector: "3002", status: "approved", amount: 6000, fee: 1000, ref: bb.join(",") });
  rr = await webhook(p3, Number(S2.id), "93001");
  ok("3d: el pago a la cuenta de Pablo confirma el turno, sin revisar", (await one("select status from bookings where id = $1", [bb[0]])) === "confirmed"
     && Number(await one("select mp_account_id from payments where mp_payment_id = '93001'")) === Number(S2.id)
     && (await one("select outcome from payments where mp_payment_id = '93001'")) === "confirmed");
  const bc = await book3(pablo);
  await q("update mp_accounts set status = 'refunds_only' where id = $1", [S2.id]);
  rr = await preference(cli3, bc);
  ok("3d: si la cuenta de Pablo ya no cobra, el turno que era suyo no se cobra en otra (sin respaldo silencioso)",
     rr.status === 409 && (await body(rr)).error === "provider_mp_not_connected");
  ok("3d: la principal sigue siendo la del negocio", Number(await one("select id from mp_accounts where provider_id = $1 and status = 'active' and is_primary", [p3])) === Number(P1.id));
  await q("update app_settings set secondary_accounts_on = false");
}


// ---------- F3 (D51, D71): la reserva sin cuenta (guest-booking) y su email con el enlace (email-send) ----------
{
  const own9 = crypto.randomUUID();
  await q("insert into auth.users (id, email, raw_user_meta_data) values ($1, 'dueno-f3@fn.test', '{\"full_name\":\"Dueño F3\"}')", [own9]);
  const p9 = Number(await one("select register_provider('Barbería Sin Cuenta', 'Calle 9', array['b'], '2284 9', '30999888')", [], own9));
  await q("update providers set status = 'active' where id = $1", [p9]);
  await q("update provider_settings set online = true, notice_min = 0 where provider_id = $1", [p9]);
  await q("delete from provider_hours where provider_id = $1", [p9]);
  await q("insert into provider_hours select $1, g, 1, '08:00', '21:00' from generate_series(0, 6) g", [p9]);
  const sv9 = Number(await one("insert into services (provider_id, category_id, name, duration_min, price) values ($1, 'b', 'Corte', 30, 10000) returning id", [p9], own9));
  mp.codigo("c-f3", "9901");
  await oauth(own9, "c-f3");
  const gb = (extra: Record<string, unknown>) => fn("guest-booking", new Request("https://fn.test/functions/v1/guest-booking", {
    method: "POST", headers: { Origin: SITE, "Content-Type": "application/json" }, body: JSON.stringify(extra) }));
  const day = new Date(Date.now() + 4 * 864e5).toISOString().slice(0, 10);
  const datos = (hh: number, more: Record<string, unknown> = {}) => ({ action: "book", request_id: crypto.randomUUID(), service: sv9,
    start: `${day}T${String(hh).padStart(2, "0")}:00:00-03:00`, first: "Ana", last: "Sin Cuenta", phone: "2284 999 000", email: "ana-f3@fn.test", ...more });
  let rr = await gb(datos(9));
  ok("F3: apagado, guest-booking responde guests_off (409)", rr.status === 409 && (await body(rr)).error === "guests_off");
  await q("update app_settings set guests_on = true");
  rr = await gb({ action: "book", request_id: "no-es-uuid", service: sv9, start: "mañana" });
  ok("F3: un pedido sin request_id ni fecha válidos: bad_request (400)", rr.status === 400 && (await body(rr)).error === "bad_request");
  rr = await gb(datos(9, { phone: "12" }));
  ok("F3: los datos los valida la base (bad_guest_phone)", rr.status === 409 && (await body(rr)).error === "bad_guest_phone");
  const req1 = datos(10);
  rr = await gb(req1);
  const b1 = await body(rr);
  const pf = mp.preferencias.at(-1)!;
  ok("F3: reserva sin sesión: el cobro en Mercado Pago, el token de regreso y el enlace del navegador",
     rr.status === 200 && /^https?:/.test(b1.init_point) && /^[0-9a-f]{64}$/.test(b1.guest_token) && b1.booking_ids?.length === 1, JSON.stringify(b1));
  ok("F3: el monto sale de la base y la preferencia lleva el email del invitado, sin datos personales en metadata",
     pf.body.items?.[0]?.unit_price === Number(await one("select deposit + client_fee + mp_fee from bookings where id = $1", [b1.booking_ids[0]]))
     && pf.body.payer?.email === "ana-f3@fn.test" && JSON.stringify(pf.body.metadata) === JSON.stringify({ booking_ids: b1.booking_ids, guest: true }), JSON.stringify(pf.body));
  rr = await gb(req1);
  const b1b = await body(rr);
  ok("F3: el mismo intento otra vez: los mismos turnos (idempotente)", rr.status === 200 && JSON.stringify(b1b.booking_ids) === JSON.stringify(b1.booking_ids));
  rr = await gb({ action: "pay", token: b1.guest_token });
  ok("F3: «Pagar la seña» con el enlace, recién abierto otro cobro: espera (hold_expired)", rr.status === 409 && (await body(rr)).error === "hold_expired");
  await q("update mp_checkouts set created_at = now() - interval '1 minute' where $1 = any(booking_ids)", [b1.booking_ids[0]]);
  rr = await gb({ action: "pay", token: b1.guest_token });
  ok("F3: «Pagar la seña» con el enlace abre otro cobro", rr.status === 200 && /^https?:/.test((await body(rr)).init_point));
  rr = await gb({ action: "pay", token: "0".repeat(64) });
  ok("F3: con un enlace que no existe, el mismo error", rr.status === 409 && (await body(rr)).error === "hold_expired");
  // el cobro no se puede abrir (Mercado Pago cae): se sueltan los horarios
  mp.estado.preferenciaRota = true;
  rr = await gb(datos(12, { email: "beto-f3@fn.test", phone: "2284 999 111" }));
  mp.estado.preferenciaRota = false;
  ok("F3: si el cobro no se abre, los horarios se sueltan (guest_release)",
     rr.status >= 400 && Number(await one("select count(*) from bookings b join booking_guests g on g.id = b.guest_id where g.email = 'beto-f3@fn.test' and b.status = 'hold'")) === 0);
  // el pago y el email con el enlace
  mp.pago({ id: "99001", collector: "9901", status: "approved", amount: Number(pf.body.items[0].unit_price), fee: 0, ref: b1.booking_ids.join(",") });
  rr = await webhook(p9, null, "99001");
  ok("F3: el pago confirma el turno del invitado", (await one("select status from bookings where id = $1", [b1.booking_ids[0]])) === "confirmed");
  await q("delete from email_outbox where guest_id is null");
  const LKEY = "llave-de-enlaces-de-invitados-de-prueba-0123";
  let ej = await body(await emailRun());
  ok("F3: sin GUEST_LINK_KEY, el email del invitado no sale (queda para el reintento) y no se registra ningún enlace",
     ej.failed === 1 && ej.sent === 0 && Number(await one("select count(*) from guest_links where via = 'email'")) === 0, JSON.stringify(ej));
  Deno.env.set("GUEST_LINK_KEY", LKEY);
  await q("update email_outbox set next_attempt_at = now() where guest_id is not null");
  const antes = rs.enviados.length;
  ej = await body(await emailRun());
  const mail = rs.enviados.slice(antes).find((e) => (e.body.to as string[])[0] === "ana-f3@fn.test")?.body;
  const oid = Number(await one("select id from email_outbox where guest_id is not null and kind = 'conf'"));
  const etok = await hmacHex(LKEY, `tt-guest-email:${oid}`);
  ok("F3: el email de confirmación va al invitado con «Ver mi reserva» y su enlace en el fragmento (sin Mi perfil)",
     ej.sent === 1 && mail?.html.includes(`https://tutiempo.com.ar/turnos#${etok}`) && mail?.html.includes("Ver mi reserva") && !mail?.html.includes("/cuenta")
     && mail?.text.includes(`Ver mi reserva: https://tutiempo.com.ar/turnos#${etok}`) && mail?.html.includes("por tu reserva en TuTiempo"),
     JSON.stringify({ ej, texto: mail?.text }));
  const res = await one("select guest_reservation($1)", [etok]);
  ok("F3: el enlace del email anda y comprueba el email", res?.bookings?.[0]?.status === "confirmed"
     && (await one("select email_verified_at is not null from booking_guests where email = 'ana-f3@fn.test'")) === true);
  ok("F3: en la base, solo el hash del enlace del email", Number(await one("select count(*) from guest_links where token_hash = $1", [etok])) === 0
     && Number(await one("select count(*) from guest_links where outbox_id = $1", [oid])) === 1);
  Deno.env.delete("GUEST_LINK_KEY");
  await q("update app_settings set guests_on = false");
}


// ---------- 7/11 · feriados: holidays-sync trae la lista oficial y la base guarda solo lo que entra ----------
{
  const run = async (key = CRON) => fn("holidays-sync", new Request("https://fn.test/functions/v1/holidays-sync", { method: "POST", headers: { Authorization: `Bearer ${key}` } }));
  const y = Number(new Intl.DateTimeFormat("en-CA", { timeZone: "America/Argentina/Buenos_Aires", year: "numeric" }).format(new Date()));
  let r = await run("otra-clave-cualquiera-de-mas-de-32-caracteres");
  ok("feriados) holidays-sync sin la clave del cron: 403", r.status === 403);
  r = await run();
  let j = await body(r);
  ok("feriados) trae el año en curso y el siguiente", r.status === 200 && j.years?.length === 2 && j.years.every((x: any) => x.count === 4), JSON.stringify(j));
  const dias = async (yy: number) => (await q("select to_char(day, 'MM-DD') d, kind from holidays where extract(year from day) = $1 order by day", [yy])).map((x: any) => `${x.d} ${x.kind}`);
  ok("feriados) entran inamovibles, trasladables y puentes; no los no laborables ni los provinciales",
     JSON.stringify(await dias(y)) === JSON.stringify(["01-01 inamovible", "03-23 puente", "04-02 inamovible", "06-17 trasladable"]), JSON.stringify(await dias(y)));
  await run();
  ok("feriados) una segunda corrida no duplica", Number(await one("select count(*) from holidays where extract(year from day) = $1", [y])) === 4);
  ferModo = "caida";
  r = await run(); j = await body(r);
  ok("feriados) si se caen las dos fuentes, quedan las fechas que ya había y el error de cada una para el admin",
     r.status === 200 && Number(await one("select count(*) from holidays where extract(year from day) = $1", [y])) === 4
     && /ArgentinaDatos respondió 503.*calendario de Google respondió 502/.test(await one("select fetch_error from holiday_years where year = $1", [y])));
  ferModo = "ok"; await run();
  ok("feriados) …y cuando vuelve, se borra el error", (await one("select fetch_error from holiday_years where year = $1", [y])) === null);
  await q("update holiday_years set confirmed_at = now() where year = $1", [y]);
  ferModo = "cambio"; await run();
  ok("feriados) con el año confirmado, un cambio de la fuente no toca nada: queda marcado para revisar",
     (await one("select name from holidays where day = make_date($1, 6, 17)", [y])) === "Paso a la Inmortalidad del Gral. Güemes"
     && (await one("select source_changed from holiday_years where year = $1", [y])) === true);
  // 7/11 (punto 6): ArgentinaDatos caída y el calendario de Google como respaldo (el año siguiente, sin confirmar)
  ferModo = "caida"; icsModo = "ok";
  r = await run(); j = await body(r);
  const sig = await q("select to_char(day, 'MM-DD') d, kind, name from holidays where extract(year from day) = $1 order by day", [y + 1]);
  ok("feriados) si ArgentinaDatos falla, se usa el calendario de Google (sin las observancias)",
     r.status === 200 && JSON.stringify(sig.map((x: any) => `${x.d} ${x.kind}`)) === JSON.stringify(["01-01 nacional", "03-23 puente", "06-15 nacional"]), JSON.stringify(sig));
  ok("feriados) …lee las líneas plegadas del .ics y saca «(trasladado)» del nombre",
     sig.some((x: any) => x.name === "Paso a la Inmortalidad del General Martín Miguel de Güemes"));
  ok("feriados) …y el admin ve que ese año vino de Google, sin error",
     (await one("select fetched_from from holiday_years where year = $1", [y + 1])) === "google" && (await one("select fetch_error from holiday_years where year = $1", [y + 1])) === null);
  ferModo = "ok"; icsModo = "caida";
}

const cfg = fileURLToPath(new URL("./deno.json", import.meta.url));
const util = new URL("../../supabase/functions/_shared/util.ts", import.meta.url).href;
const leer = async (extra: Record<string, string>) => {
  const env = { ...Deno.env.toObject(), ...extra };
  if (!("MP_API_URL" in extra)) delete env.MP_API_URL;
  const out = await new Deno.Command(Deno.execPath(), { args: ["eval", "--config", cfg, `const u = await import("${util}"); console.log(u.MP_API)`], env, clearEnv: true }).output();
  return new TextDecoder().decode(out.stdout).trim();
};
ok("sin el secreto MP_API_URL, las funciones usan la API real de Mercado Pago", (await leer({})) === "https://api.mercadopago.com");
ok("con MP_API_URL (solo pruebas), usan esa", (await leer({ MP_API_URL: "http://mp.falso/" })) === "http://mp.falso");

await db.end();
await mp.cerrar();
await rs.cerrar();
await ferSrv.shutdown();
console.log(F ? `${F} FALLAS` : "TODO OK");
Deno.exit(F ? 1 : 0);
