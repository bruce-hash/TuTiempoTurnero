// Servidor de pruebas end-to-end: imita Supabase en local.
//  /rest/v1/*      → PostgREST real (con la base y las políticas RLS reales)
//  /auth/v1/*      → Auth simulado (emite JWT firmados con el mismo secreto que PostgREST)
//  /functions/v1/* → Edge Functions simuladas (Mercado Pago "aprueba" al instante)
//  /storage/v1/*   → Storage simulado (aplica la misma regla de carpeta; el bucket dni, las políticas reales de la base,
//                    con los archivos en disco y su fila en storage.objects, como Storage: borrar por la API saca los dos)
//  /__captcha?key= → H30: prende (con la clave del sitio) o apaga (vacía) el CAPTCHA: config.js trae turnstileSiteKey y
//                    Auth pide un token en signup, token (contraseña), otp, recover y resend, como Supabase con
//                    Turnstile: válido si empieza con "ok-" y una sola vez (lo emite el Turnstile falso de captcha.js)
//  /__google?email=&name= → D32: la cuenta que "elige" el usuario en la ventana de Google (la próxima vez que la app
//                       abra /auth/v1/authorize): crea la cuenta si no existe (como Google con un email nuevo) y vuelve
//                       a la app con ?code=, que se cambia por la sesión en /token?grant_type=pkce
//  /__rutas?modo=inicio → C02: imita un hosting sin el .htaccess (cada dirección de la app redirige a "/"); modo=ok vuelve
//  /__pwa?sw=1&vapid= → Bloque C: con sw=1 la app registra el service worker (por defecto no, para que las demás pruebas
//                    corran igual que siempre) y con vapid= ofrece notificaciones (config.js trae vapidPublicKey)
//  /__down?on=1    → Bloque C: el sitio "se cae" (corta cada conexión) para probar la pantalla sin conexión
//  resto           → archivos del paquete para Hostinger, con la CSP y el fallback de direcciones del .htaccess
//                    (misma regla que Apache: pruebas/fallback.cjs)
// Uso: node e2e_server.js <carpeta web> <puerto> <jwt_secret> <pg_conn> <postgrest_url>
const http = require("http"), fs = require("fs"), os = require("os"), path = require("path"), crypto = require("crypto");
const { Client } = require("pg");
const { resolver } = require("./fallback.cjs");
const [WEB, PORT, SECRET, PGCONN, PGRST, MODO] = process.argv.slice(2);
const db = new Client({ connectionString: PGCONN }); db.connect();
// archivos del bucket dni (los demás buckets no se guardan); se borran al cerrar
const STORE = fs.mkdtempSync(path.join(os.tmpdir(), "tt-storage-"));
const fileOf = (name) => path.join(STORE, "dni", ...name.split("/").filter((part) => part && part !== ".."));
process.on("SIGTERM", () => { fs.rmSync(STORE, { recursive: true, force: true }); process.exit(0) });

const b64u = (b) => Buffer.from(b).toString("base64").replace(/=/g, "").replace(/\+/g, "-").replace(/\//g, "_");
function sign(payload) {
  const h = b64u(JSON.stringify({ alg: "HS256", typ: "JWT" })), p = b64u(JSON.stringify(payload));
  const s = b64u(crypto.createHmac("sha256", SECRET).update(h + "." + p).digest());
  return `${h}.${p}.${s}`;
}
function verify(tok) {
  try { const [h, p, s] = tok.split("."); const ok = b64u(crypto.createHmac("sha256", SECRET).update(h + "." + p).digest()) === s;
    const c = JSON.parse(Buffer.from(p.replace(/-/g, "+").replace(/_/g, "/"), "base64")); return ok && c.exp > Date.now() / 1000 ? c : null } catch { return null }
}
const ANON = sign({ role: "anon", iss: "supabase", exp: Math.floor(Date.now() / 1000) + 86400 * 30 });
const OTP = {}; // email → código
const GOOGLE = { email: "", name: "" }, CODES = {}; // D32: la cuenta de Google elegida y los ?code= de la vuelta (code → email)
const HASH = {}, MAIL = {}; // links de email simulados: token_hash → {email, type}; último link por email
const mail = (email, type) => { const h = crypto.randomBytes(16).toString("hex"); HASH[h] = { email, type }; MAIL[email] = Object.assign(MAIL[email] || {}, { [type]: h }); return h };

async function userRow(where, val) { const r = await db.query(`select id, email, encrypted_password, raw_user_meta_data, created_at from auth.users where ${where} = $1`, [val]); return r.rows[0] }
function userObj(u) { return { id: u.id, aud: "authenticated", role: "authenticated", email: u.email, email_confirmed_at: new Date().toISOString(), user_metadata: u.raw_user_meta_data || {}, app_metadata: { provider: "email" }, created_at: new Date(u.created_at || Date.now()).toISOString() } }
function session(u) {
  const exp = Math.floor(Date.now() / 1000) + 3600;
  return { access_token: sign({ sub: u.id, role: "authenticated", aud: "authenticated", email: u.email, exp }), token_type: "bearer", expires_in: 3600, expires_at: exp, refresh_token: "r-" + u.id, user: userObj(u) };
}
const send = (res, code, obj, headers = {}) => { res.writeHead(code, { "Content-Type": "application/json", ...headers }); res.end(obj === undefined ? "" : JSON.stringify(obj)) };
const body = (req) => new Promise((ok) => { const c = []; req.on("data", (d) => c.push(d)); req.on("end", () => ok(Buffer.concat(c))) });
const LOG = [];
const CONFIRM = true; // igual que Supabase con "Confirm email" activado
let CAPTCHA = ""; // H30: clave del sitio de Turnstile ("" = sin CAPTCHA)
const PWA = { sw: false, vapid: "" }; // Bloque C
let ROUTES = "ok"; // C02: "inicio" imita un hosting sin el .htaccess, que manda al inicio cada dirección de la app
let DOWN = false; // Bloque C: /__down?on=1 simula el sitio caído (sin conexión): cierra toda conexión salvo /__down
// Bloque 1 (4/11): modo "tarde" del Mercado Pago simulado (GET /__mp?modo=tarde|ya), como el real: la vuelta llega antes
// que el aviso del pago (el turno sigue en "hold") y trae los parámetros que agrega Mercado Pago; el pago se confirma
// recién cuando la app le pide a mp-reconcile que consulte (o con /__mp?confirmar=1, como un aviso que llega después)
let MP_MODO = "ya";
let MP_PEND = null;
let LAST_CHECKOUT = null; // Paso 1: el último cobro abierto ({ token, booking }), para probar la vuelta sin sesión (/__checkout)
const REAUTH = {}; // 4/11: códigos de reautenticación pendientes, por usuario
const USED = new Set(); // tokens ya usados (Cloudflare acepta cada uno una sola vez)
const CAPTCHA_PATHS = ["/signup", "/otp", "/recover", "/resend"];

async function auth(req, res, url) {
  const p = url.pathname.replace("/auth/v1", ""); const raw = await body(req); const j = raw.length ? JSON.parse(raw.toString() || "{}") : {};
  if (CAPTCHA && (CAPTCHA_PATHS.includes(p) || (p === "/token" && url.searchParams.get("grant_type") === "password"))) {
    const token = (j.gotrue_meta_security || {}).captcha_token;
    const valid = typeof token === "string" && token.startsWith("ok-") && !USED.has(token);
    LOG.push({ captcha: p, token: token || null, valid });
    if (!valid) return send(res, 400, { code: 400, error_code: "captcha_failed", msg: "captcha protection: request disallowed (captcha verification process failed)", message: "captcha protection: request disallowed (captcha verification process failed)" });
    USED.add(token);
  }
  if (p === "/otp") {
    // como Supabase: con create_user false (shouldCreateUser), un email sin cuenta no recibe nada y no se crea
    LOG.push({ otp: j.email, create_user: j.create_user });
    const exists = !!(await userRow("email", j.email));
    if (!exists && j.create_user === false) return send(res, 422, { code: 422, error_code: "otp_disabled", msg: "Signups not allowed for otp", message: "Signups not allowed for otp" });
    OTP[j.email] = "123456"; if (!exists) await db.query("insert into auth.users (email, raw_user_meta_data) values ($1, $2)", [j.email, JSON.stringify({ full_name: j.email.split("@")[0] })]); return send(res, 200, {}) }
  if (p === "/verify" && j.token_hash) { const t = HASH[j.token_hash]; if (!t || (t.type !== j.type && !(t.type === "signup" && j.type === "email"))) return send(res, 403, { error_code: "otp_expired", msg: "Email link is invalid or has expired", message: "Email link is invalid or has expired" });
    delete HASH[j.token_hash]; if (t.type === "signup") await db.query("update auth.users set email_confirmed_at = now() where email = $1", [t.email]).catch(() => {}); return send(res, 200, session(await userRow("email", t.email))) }
  if (p === "/verify") { if (OTP[j.email] !== j.token) return send(res, 403, { error: "invalid", msg: "Token has expired or is invalid", message: "Token has expired or is invalid" });
    await db.query("update auth.users set email_confirmed_at = coalesce(email_confirmed_at, now()) where email = $1", [j.email]); return send(res, 200, session(await userRow("email", j.email))) }  // el código confirma el email
  if (p === "/signup") { if (await userRow("email", j.email)) return send(res, 422, { msg: "User already registered", message: "User already registered" });
    await db.query("insert into auth.users (email, encrypted_password, raw_user_meta_data) values ($1,$2,$3)", [j.email, j.password, JSON.stringify(j.data || {})]);
    if (CONFIRM) { mail(j.email, "signup"); return send(res, 200, userObj(await userRow("email", j.email))) }  // como Supabase con "Confirm email": sin sesión hasta tocar el link
    return send(res, 200, session(await userRow("email", j.email))) }
  // D32: "Continuar con Google" (flujo PKCE de supabase-js): la ventana de Google elige la cuenta de /__google y
  // vuelve a redirect_to con ?code=; la app lo cambia por la sesión (grant_type=pkce)
  if (p === "/authorize" && req.method === "GET") {
    if (url.searchParams.get("provider") !== "google" || !GOOGLE.email) return send(res, 400, { msg: "google no preparado (/__google)" });
    if (!(await userRow("email", GOOGLE.email))) {
      await db.query("insert into auth.users (email, email_confirmed_at, created_at, raw_user_meta_data) values ($1, now(), now(), $2)", [GOOGLE.email, JSON.stringify({ full_name: GOOGLE.name, provider: "google" })]);
    }
    const code = "g" + crypto.randomBytes(8).toString("hex"); CODES[code] = GOOGLE.email;
    LOG.push({ google: GOOGLE.email });
    const back = new URL(url.searchParams.get("redirect_to") || "http://localhost:" + PORT + "/"); back.searchParams.set("code", code);
    res.writeHead(302, { Location: back.toString() }); return res.end();
  }
  if (p === "/token") {
    const gt = url.searchParams.get("grant_type");
    if (gt === "pkce") { const email = CODES[j.auth_code]; delete CODES[j.auth_code]; const u = email && (await userRow("email", email)); return u ? send(res, 200, session(u)) : send(res, 400, { error: "invalid_grant", message: "invalid flow state" }) }
    if (gt === "password") { const u = await userRow("email", j.email); if (!u || u.encrypted_password !== j.password) return send(res, 400, { error: "invalid_grant", error_description: "Invalid login credentials", message: "Invalid login credentials" }); return send(res, 200, session(u)) }
    if (gt === "refresh_token") { const u = await userRow("id", (j.refresh_token || "").slice(2)); return u ? send(res, 200, session(u)) : send(res, 400, { error: "invalid_grant" }) }
  }
  const claims = verify((req.headers.authorization || "").slice(7));
  if (p === "/user" && req.method === "GET") { if (!claims || !claims.sub) return send(res, 401, { msg: "no session" }); return send(res, 200, userObj(await userRow("id", claims.sub))) }
  // 4/11 · Bloque 2: reautenticación (cambiar contraseña). Como Supabase: manda un código de 6 números al email y
  // updateUser lo pide como nonce. Acá el código es siempre 123456 y se exige cada vez que viene uno.
  if (p === "/reauthenticate" && req.method === "GET") { if (!claims || !claims.sub) return send(res, 401, { msg: "no session" }); REAUTH[claims.sub] = "123456"; LOG.push({ reauth: claims.sub }); return send(res, 200, {}) }
  if (p === "/user" && req.method === "PUT") { if (!claims || !claims.sub) return send(res, 401, {}); const u = await userRow("id", claims.sub); const md = Object.assign({}, u.raw_user_meta_data, j.data || {});
    if (j.password && j.nonce !== undefined) { if (!REAUTH[claims.sub] || REAUTH[claims.sub] !== j.nonce) return send(res, 400, { code: 400, error_code: "reauthentication_not_valid", msg: "Reauthentication failed: invalid nonce", message: "Reauthentication failed: invalid nonce" }); delete REAUTH[claims.sub] }
    if (j.password) { if (String(j.password).length < 8) return send(res, 422, { msg: "Password should be at least 8 characters", message: "Password should be at least 8 characters" }); await db.query("update auth.users set encrypted_password=$1 where id=$2", [j.password, claims.sub]) }
    await db.query("update auth.users set raw_user_meta_data=$1 where id=$2", [JSON.stringify(md), claims.sub]); return send(res, 200, userObj(await userRow("id", claims.sub))) }
  if (p === "/logout") return send(res, 204);
  if (p === "/resend") { if (await userRow("email", j.email)) mail(j.email, j.type || "signup"); return send(res, 200, {}) }
  if (p === "/recover") { if (await userRow("email", j.email)) mail(j.email, "recovery"); return send(res, 200, {}) }
  send(res, 404, { msg: "not mocked " + p });
}

async function functions(req, res, url) {
  const name = url.pathname.split("/").pop(); const claims = verify((req.headers.authorization || "").slice(7)); const j = JSON.parse((await body(req)).toString() || "{}");
  LOG.push({ fn: name, body: j });
  // Paso 1: la pantalla de regreso pide consultar el pago (sin sesión); acá el pago ya quedó confirmado al crear el cobro
  if (name === "mp-reconcile") {
    // modo "tarde": la consulta a Mercado Pago encuentra el pago y lo registra (como mp-reconcile real)
    if (MP_PEND && j.token === MP_PEND.token) {
      await db.query("select public.confirm_payment($1::bigint[], $2, $3, p_provider => $4, p_fee_mp => $5)", MP_PEND.pay);
      MP_PEND = null;
    }
    return send(res, 200, { ok: true });
  }
  // F3 (D71): la reserva sin cuenta, sin sesión, como la Edge Function guest-booking (guest_book o guest_hold_ids y el
  // cobro); acá Mercado Pago «aprueba» en el acto, como en mp-create-preference
  if (name === "guest-booking") {
    const known = ["guests_off", "guest_limit", "guest_needs_deposit", "hold_expired", "bad_guest_name", "bad_guest_phone", "bad_guest_email", "slot_taken", "slot_not_available", "bad_staff", "staff_unavailable"];
    try {
      let ids, guestToken = null;
      if (j.action === "book") {
        const r = (await db.query("select public.guest_book($1::uuid, $2::bigint, $3::timestamptz, $4, $5::bigint[], $6::jsonb, $7, $8, $9, $10, $11::bigint) as r",
          [j.request_id, j.service, j.start, j.pay === "cash" ? "cash" : "mp", j.addons && j.addons.length ? j.addons : null, j.intake ? JSON.stringify(j.intake) : null, j.first, j.last, j.phone, j.email, j.staff ?? null])).rows[0].r;
        ids = r.booking_ids.map(Number); guestToken = r.guest_token;
      } else if (j.action === "pay") {
        ids = ((await db.query("select public.guest_hold_ids($1) as ids", [j.token])).rows[0].ids || []).map(Number);
        if (!ids.length) return send(res, 409, { error: "hold_expired" });
      } else return send(res, 400, { error: "bad_request" });
      const r = (await db.query("select coalesce(sum(deposit + client_fee + mp_fee - paid_wallet),0)::int as amount, coalesce(sum(client_fee),0)::int as fee, min(provider_id) as pid from public.bookings where id = any($1::bigint[]) and guest_id is not null and status = 'hold'", [ids])).rows[0];
      const tok = (await db.query("select public.checkout_open($1::bigint[], coalesce((select min(charge_account_id) from public.bookings where id = any($1::bigint[])), (select id from public.mp_accounts where provider_id = $2 and status = 'active' and is_primary))) as t", [ids, r.pid])).rows[0].t;
      await db.query("select public.confirm_payment($1::bigint[], $2, $3, p_provider => $4, p_fee_mp => $5)", [ids, "mp-guest-" + Date.now(), r.amount, r.pid, r.fee]);
      const site = req.headers.origin || "http://localhost:" + PORT;
      return send(res, 200, { init_point: `${site}/turno/${ids[0]}?pago=${tok}&mp=success`, token: tok, booking: ids[0], booking_ids: ids, guest_token: guestToken });
    } catch (e) {
      return send(res, 409, { error: known.find((c) => String(e.message).includes(c)) || "bad_request" });
    }
  }
  if (!claims || !claims.sub) return send(res, 401, { error: "login_required" });
  if (name === "mp-create-preference") {
    const r = await db.query("select coalesce(sum(deposit + client_fee + mp_fee - paid_wallet),0)::int as amount, coalesce(sum(client_fee),0)::int as fee, min(provider_id) as pid from public.bookings where id = any($1::bigint[]) and client_id = $2 and status = 'hold'", [j.booking_ids, claims.sub]);
    // como la función real: solo cobra la cuenta activa del prestador
    if (!(await db.query("select public.provider_can_charge($1) as ok", [r.rows[0].pid])).rows[0].ok) return send(res, 409, { error: "provider_mp_not_connected" });
    // como la función real (Paso 1): anota el cobro con su token de regreso, y la vuelta va a la pantalla del turno
    const tok = (await db.query("select public.checkout_open($1::bigint[], coalesce((select min(charge_account_id) from public.bookings where id = any($1::bigint[])), (select id from public.mp_accounts where provider_id = $2 and status = 'active' and is_primary))) as t", [j.booking_ids, r.rows[0].pid])).rows[0].t;
    LAST_CHECKOUT = { token: tok, booking: j.booking_ids[0] };
    const pay = [j.booking_ids, "mp-test-" + Date.now(), r.rows[0].amount, r.rows[0].pid, r.rows[0].fee];
    const site = req.headers.origin || "http://localhost:" + PORT;
    if (MP_MODO === "tarde") {
      MP_PEND = { token: tok, pay };
      const extra = `&collection_id=1${Date.now() % 1e9}&collection_status=approved&payment_id=1${Date.now() % 1e9}&status=approved&external_reference=${j.booking_ids.join(",")}&payment_type=credit_card&merchant_order_id=2${Date.now() % 1e9}&preference_id=pref-test&site_id=MLA&processing_mode=aggregator&merchant_account_id=null`;
      return send(res, 200, { init_point: `${site}/turno/${j.booking_ids[0]}?pago=${tok}&mp=success${j.app ? "&app=1" : ""}${extra}`, token: tok, booking: j.booking_ids[0] });
    }
    // simula que Mercado Pago aprobó el pago y llamó al webhook (con la comisión que informa MP)
    await db.query("select public.confirm_payment($1::bigint[], $2, $3, p_provider => $4, p_fee_mp => $5)", pay);
    // la versión de referencia de test:comparar no conoce la vuelta del Paso 1: a ella, la de antes
    return send(res, 200, { init_point: MODO === "vuelta-vieja" ? `${site}/?mp=success&b=${j.booking_ids[0]}` : `${site}/turno/${j.booking_ids[0]}?pago=${tok}&mp=success${j.app ? "&app=1" : ""}`, token: tok, booking: j.booking_ids[0] });
  }
  // 3d: el link para la cuenta de un integrante; acá «el integrante lo abre y autoriza» en el acto (queda sin confirmar)
  if (name === "mp-oauth" && j.staff) {
    const pid = (await db.query("select id from public.providers where owner_id=$1 and status<>'deleted'", [claims.sub])).rows[0]?.id;
    const why = (await db.query("select public.mp_staff_link_check($1, $2) as why", [pid, j.staff])).rows[0].why;
    if (why) return send(res, 409, { error: why });
    await db.query("select public.mp_connect_staff($1::bigint, $2::bigint, $3::text, 'v1:aXY=:VEVTVC10b2tlbg==', null, 15552000)", [pid, j.staff, "mp-staff-" + j.staff]);
    return send(res, 200, { url: `/?mp_connected=1&mp_staff=1` });
  }
  if (name === "mp-oauth") { await db.query("select public.mp_connect(id, 'mp-test-' || id, 'v1:aXY=:VEVTVC10b2tlbg==', null, 15552000) from public.providers where owner_id=$1 and status<>'deleted'", [claims.sub]); return send(res, 200, { url: `/?mp_connected=1` }) }
  send(res, 404, {});
}

// consulta con los permisos del usuario del token (rol authenticated y sus claims), como PostgREST: aplica la RLS real
// (una conexión aparte: la transacción no se mezcla con las consultas de otros pedidos)
async function asUser(claims, sql, params) {
  const c = new Client({ connectionString: PGCONN }); await c.connect();
  try {
    await c.query("begin");
    await c.query("select set_config('request.jwt.claims', $1, true)", [JSON.stringify(claims)]);
    await c.query("set local role authenticated");
    const r = await c.query(sql, params); await c.query("commit"); return r;
  } finally { await c.end() }
}
async function storage(req, res, url) {
  const claims = verify((req.headers.authorization || "").slice(7)); const raw = await body(req);
  // bucket dni (H10): la subida, el listado y las URL firmadas pasan por storage.objects con las políticas de la base
  const list = url.pathname.match(/^\/storage\/v1\/object\/list\/dni$/);
  if (req.method === "POST" && list) {
    if (!claims || !claims.sub) return send(res, 403, { message: "unauthorized" });
    const prefix = (JSON.parse(raw.toString() || "{}").prefix || "").replace(/\/$/, "");
    const r = await asUser(claims, "select substr(name, length($1) + 2) as name from storage.objects where bucket_id = 'dni' and name like $1 || '/%' order by name", [prefix]);
    return send(res, 200, r.rows.map((row) => ({ name: row.name, id: row.name, metadata: {} })));
  }
  const signed = url.pathname.match(/^\/storage\/v1\/object\/sign\/dni\/(.+)$/);
  if (req.method === "POST" && signed) {
    if (!claims || !claims.sub) return send(res, 403, { message: "unauthorized" });
    const r = await asUser(claims, "select 1 from storage.objects where bucket_id = 'dni' and name = $1", [decodeURIComponent(signed[1])]);
    if (!r.rows.length) return send(res, 400, { message: "Object not found" });
    LOG.push({ signed: signed[1], expiresIn: JSON.parse(raw.toString() || "{}").expiresIn });
    return send(res, 200, { signedURL: `/object/sign/dni/${signed[1]}?token=prueba` });
  }
  const m = url.pathname.match(/^\/storage\/v1\/object\/(media|dni|avatars)\/(.+)$/);
  if (req.method === "POST" && m && m[1] === "dni") {
    if (!claims || !claims.sub) return send(res, 403, { message: "unauthorized" });
    const name = decodeURIComponent(m[2]);
    try { await asUser(claims, "insert into storage.objects (bucket_id, name) values ('dni', $1)", [name]) }
    catch (e) { return send(res, 403, { message: "new row violates row-level security policy" }) }
    fs.mkdirSync(path.dirname(fileOf(name)), { recursive: true }); fs.writeFileSync(fileOf(name), raw);
    LOG.push({ upload: "dni/" + m[2] }); return send(res, 200, { Key: "dni/" + m[2] });
  }
  // borrar por la API (storage.from("dni").remove(rutas)): la fila y el archivo. La service_role borra cualquiera; un
  // usuario, lo que le dejen las políticas de la base (en dni, nada)
  if (req.method === "DELETE" && url.pathname === "/storage/v1/object/dni") {
    if (!claims) return send(res, 403, { message: "unauthorized" });
    const names = (JSON.parse(raw.toString() || "{}").prefixes || []).map(String);
    const sql = "delete from storage.objects where bucket_id = 'dni' and name = any($1) returning name";
    const r = claims.role === "service_role" ? await db.query(sql, [names]) : await asUser(claims, sql, [names]);
    for (const row of r.rows) fs.rmSync(fileOf(row.name), { force: true });
    LOG.push({ remove: r.rows.map((row) => row.name) });
    return send(res, 200, r.rows.map((row) => ({ name: row.name, bucket_id: "dni" })));
  }
  if (req.method === "POST" && m) {
    if (!claims || !claims.sub) return send(res, 403, { message: "unauthorized" });
    const folder = m[2].split("/")[0];
    const r = m[1] === "media" ? await db.query("select id::text from public.providers where owner_id=$1 and status<>'deleted'", [claims.sub]) : { rows: [{ id: claims.sub }] };
    if (!r.rows[0] || r.rows[0].id !== folder) return send(res, 403, { message: "new row violates row-level security policy" });
    LOG.push({ upload: m[1] + "/" + m[2] }); return send(res, 200, { Key: m[1] + "/" + m[2] });
  }
  if (req.method === "GET") { res.writeHead(200, { "Content-Type": "image/png" }); return res.end(Buffer.from("89504e470d0a1a0a", "hex")) }
  send(res, 404, {});
}

function proxy(req, res, url) {
  const target = new URL(PGRST + url.pathname.replace("/rest/v1", "") + url.search);
  const headers = { ...req.headers }; delete headers.host;
  const auth = (headers.authorization || "").slice(7); if (!verify(auth)) headers.authorization = "Bearer " + ANON;
  const pr = http.request(target, { method: req.method, headers }, (r) => { res.writeHead(r.statusCode, r.headers); r.pipe(res) });
  pr.on("error", (e) => send(res, 502, { message: e.message })); req.pipe(pr);
}

const HT = fs.readFileSync(path.join(WEB, ".htaccess"), "utf8");
const CSP = HT.match(/Content-Security-Policy "([^"]+)"/)[1].replace(/https:\/\/\*\.supabase\.co/g, "").replace(/wss:\/\/\*\.supabase\.co/g, "").replace("upgrade-insecure-requests", "");
const TYPES = { ".html": "text/html; charset=utf-8", ".js": "application/javascript", ".cjs": "application/javascript", ".css": "text/css", ".woff2": "font/woff2", ".txt": "text/plain", ".png": "image/png", ".webmanifest": "application/manifest+json" };
http.createServer(async (req, res) => {
  const url = new URL(req.url, "http://localhost");
  try {
    if (url.pathname === "/__log") return send(res, 200, LOG);
    if (url.pathname === "/__checkout") return send(res, 200, LAST_CHECKOUT || {});
    if (url.pathname === "/__mp") {
      if (url.searchParams.get("modo")) MP_MODO = url.searchParams.get("modo");
      if (url.searchParams.get("confirmar") && MP_PEND) { await db.query("select public.confirm_payment($1::bigint[], $2, $3, p_provider => $4, p_fee_mp => $5)", MP_PEND.pay); MP_PEND = null; }
      return send(res, 200, { modo: MP_MODO, pendiente: !!MP_PEND });
    }
    if (url.pathname === "/__down") { DOWN = url.searchParams.get("on") === "1"; return send(res, 200, { down: DOWN }) }
    if (DOWN) return req.socket.destroy();
    if (url.pathname === "/__pwa") { PWA.sw = url.searchParams.get("sw") === "1"; PWA.vapid = url.searchParams.get("vapid") || ""; return send(res, 200, PWA) }
    if (url.pathname === "/__google") { GOOGLE.email = url.searchParams.get("email") || ""; GOOGLE.name = url.searchParams.get("name") || ""; return send(res, 200, GOOGLE) }
    if (url.pathname === "/__rutas") { ROUTES = url.searchParams.get("modo") === "inicio" ? "inicio" : "ok"; return send(res, 200, { rutas: ROUTES }) }
    if (url.pathname === "/__captcha") { CAPTCHA = url.searchParams.get("key") || ""; return send(res, 200, { captcha: CAPTCHA }) }
    // ¿existe el archivo del bucket dni? (las pruebas miran el disco, no solo storage.objects)
    if (url.pathname === "/__dni") { const name = url.searchParams.get("name") || ""; return send(res, 200, { exists: !!name && fs.statSync(fileOf(name), { throwIfNoEntry: false })?.isFile() === true }) }
    if (url.pathname === "/__mail") return send(res, 200, MAIL[url.searchParams.get("email")] || {});
    if (url.pathname.startsWith("/rest/v1")) return proxy(req, res, url);
    if (url.pathname.startsWith("/auth/v1")) return await auth(req, res, url);
    if (url.pathname.startsWith("/functions/v1")) return await functions(req, res, url);
    if (url.pathname.startsWith("/storage/v1")) return await storage(req, res, url);
    const f = url.pathname;
    if (f === "/config.js" || f === "/config.cjs") { res.writeHead(200, { "Content-Type": "application/javascript" }); return res.end(`window.TT_CONFIG={supabaseUrl:"http://localhost:${PORT}",supabaseAnonKey:"${ANON}",city:"olavarria"${CAPTCHA ? `,turnstileSiteKey:${JSON.stringify(CAPTCHA)}` : ""},serviceWorker:${PWA.sw}${PWA.vapid ? `,vapidPublicKey:${JSON.stringify(PWA.vapid)}` : ""}};`) }
    const { status, file: fp } = resolver(WEB, f);
    // C02: el hosting roto redirige a "/" toda dirección de la app que no es un archivo (lo que el .htaccess resuelve)
    if (ROUTES === "inicio" && fp && f !== "/" && f !== "/index.html" && fp.endsWith("index.html") && !fs.existsSync(path.join(WEB, f))) {
      res.writeHead(302, { Location: "/" }); return res.end();
    }
    if (!fp) { res.writeHead(status, { "Content-Security-Policy": CSP }); return res.end("no") }
    res.writeHead(200, { "Content-Type": TYPES[path.extname(fp)] || "application/octet-stream", "Content-Security-Policy": CSP });
    fs.createReadStream(fp).pipe(res);
  } catch (e) { console.error(e); send(res, 500, { message: e.message }) }
}).listen(+PORT, () => console.log("e2e server on " + PORT + " anon=" + ANON.slice(0, 20)));
