// Conexión del prestador con su cuenta de Mercado Pago (OAuth de marketplace).
//  POST /mp-oauth            → (usuario logueado) devuelve la URL de autorización. Con {staff} (3d): la URL para que ese
//                               integrante conecte SU cuenta (la dueña se la pasa; vale 24 h y queda sin confirmar).
//  GET  /mp-oauth?code&state → (vuelve de MP) guarda los tokens y redirige al sitio.
// Desplegar con verify_jwt = false: el GET lo abre el navegador al volver de MP; el POST valida el usuario adentro.
import { admin, caller, cors, encryptToken, env, json, MP_API, must } from "../_shared/util.ts";

// vuelta al sitio: ?mp_connected=1, o 0 con el motivo (mp_error) para que la app le diga al prestador qué pasó
// (cancelado, vencido, cuenta_tutiempo, cuenta_en_uso; el resto, "error": el detalle queda en el log)
// (3d: la vuelta del integrante lleva además mp_staff=1: no tiene sesión en TuTiempo)
const back = (site: string, motivo?: string, staff?: boolean) =>
  Response.redirect(`${site}/?mp_connected=${motivo ? `0&mp_error=${motivo}` : "1"}${staff ? "&mp_staff=1" : ""}`, 302);
const STATE_MIN = 15, STAFF_STATE_MIN = 24 * 60;
const b64url = (a: Uint8Array) => btoa(String.fromCharCode(...a)).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");

Deno.serve(async (req) => {
  const h = cors(req);
  if (req.method === "OPTIONS") return new Response("ok", { headers: h });
  const db = admin();
  const redirectUri = `${env("SUPABASE_URL")}/functions/v1/mp-oauth`;
  try {
    if (req.method === "POST") {
      const user = await caller(req);
      if (!user) return json({ error: "login_required" }, 401, h);
      // con la clave del servidor: un error (por ejemplo, sin permiso sobre providers) es 500, nunca "no es prestador"
      const p = must("buscar el prestador del usuario", await db.from("providers").select("id").eq("owner_id", user.id).neq("status", "deleted").maybeSingle());
      if (!p) {
        console.warn("mp-oauth: not_a_provider", JSON.stringify({ user: user.id }));
        return json({ error: "not_a_provider" }, 403, h);
      }
      // 3d: el link para la cuenta de un integrante (la base dice si se puede: interruptor, integrante, principal conectada)
      const body = await req.json().catch(() => ({}));
      const staff = Number.isInteger(body?.staff) && body.staff > 0 ? body.staff as number : null;
      if (staff) {
        const why = must("ver si el integrante puede conectar su cuenta", await db.rpc("mp_staff_link_check", { p_provider: p.id, p_staff: staff })) as string | null;
        if (why) return json({ error: why }, 409, h);
      }
      const state = crypto.randomUUID();
      // PKCE: verificador secreto que se guarda acá y desafío (SHA-256) que viaja a Mercado Pago
      const verifier = b64url(crypto.getRandomValues(new Uint8Array(48)));
      const challenge = b64url(new Uint8Array(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(verifier))));
      must("guardar el state del OAuth", await db.from("mp_oauth_states").insert({ state, provider_id: p.id, code_verifier: verifier, created_by: user.id, staff_id: staff }));
      const u = new URL("https://auth.mercadopago.com/authorization");
      u.searchParams.set("client_id", env("MP_CLIENT_ID"));
      u.searchParams.set("response_type", "code");
      u.searchParams.set("platform_id", "mp");
      u.searchParams.set("state", state);
      u.searchParams.set("redirect_uri", redirectUri);
      u.searchParams.set("code_challenge", challenge);
      u.searchParams.set("code_challenge_method", "S256");
      return json({ url: u.toString() }, 200, h);
    }
    // GET: vuelta desde Mercado Pago
    const url = new URL(req.url);
    const code = url.searchParams.get("code") ?? "";
    const state = url.searchParams.get("state") ?? "";
    const site = env("SITE_URL");
    const st = must("leer el state del OAuth", await db.from("mp_oauth_states").select("provider_id, created_at, code_verifier, created_by, staff_id").eq("state", state).maybeSingle());
    must("borrar el state del OAuth", await db.from("mp_oauth_states").delete().eq("state", state));
    const forStaff = !!st?.staff_id;
    if (!st || !code || Date.now() - new Date(st.created_at).getTime() > (forStaff ? STAFF_STATE_MIN : STATE_MIN) * 60 * 1000) {
      console.warn("mp-oauth: vuelta de MP rechazada", JSON.stringify({ motivo: !st ? "state_desconocido" : !code ? "sin_code" : "state_vencido" }));
      // sin code: el prestador no autorizó en Mercado Pago (MP vuelve con error=access_denied)
      return back(site, !st ? "error" : !code ? "cancelado" : "vencido", forStaff);
    }
    const r = await fetch(`${MP_API}/oauth/token`, {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ client_id: env("MP_CLIENT_ID"), client_secret: env("MP_CLIENT_SECRET"), grant_type: "authorization_code", code, redirect_uri: redirectUri,
                             ...(st.code_verifier ? { code_verifier: st.code_verifier } : {}) }),
    });
    const tok = await r.json();
    if (!r.ok || !tok.access_token) { console.error("MP oauth", r.status, tok); return back(site, "error", forStaff); }
    const mpUser = String(tok.user_id ?? "");
    // H12: la cuenta de Mercado Pago de TuTiempo (la que recibe las comisiones) no puede ser la de un prestador.
    // Sin MP_OWNER_USER_ID configurado no se conecta ninguna cuenta (mejor cerrado que abierto).
    const owner = Deno.env.get("MP_OWNER_USER_ID") ?? "";
    if (!owner || mpUser === owner) {
      console.error("mp-oauth rechazada", owner ? "cuenta de TuTiempo" : "falta MP_OWNER_USER_ID", st.provider_id);
      return back(site, owner ? "cuenta_tutiempo" : "error", forStaff);
    }
    // Llaves por cuenta (Bloque 1), cifradas (Bloque 2a): la misma cuenta actualiza su llave; otra cuenta crea una fila
    // nueva y la anterior queda para devoluciones y consultas (mp_connect). mp_connected lo actualiza la base.
    // 3d: la cuenta de un integrante va como su secundaria (sin confirmar: no cobra hasta que la dueña la confirme)
    const { error } = await db.rpc(forStaff ? "mp_connect_staff" : "mp_connect", {
      p_provider: st.provider_id, p_mp_user_id: mpUser, ...(forStaff ? { p_staff: st.staff_id } : {}),
      p_access: await encryptToken(tok.access_token, st.provider_id, mpUser, "access_token"),
      p_refresh: tok.refresh_token ? await encryptToken(tok.refresh_token, st.provider_id, mpUser, "refresh_token") : null,
      p_expires_in: Number(tok.expires_in) || 0,
      p_actor: st.created_by ?? null,
    });
    // la misma cuenta de Mercado Pago ya cobra en otro negocio (Etapa 1)
    if (error && /account_in_use/.test(error.message ?? "")) {
      console.warn("mp-oauth: cuenta en uso en otro negocio", JSON.stringify({ provider: st.provider_id }));
      return back(site, "cuenta_en_uso", forStaff);
    }
    if (error) { console.error(forStaff ? "mp_connect_staff" : "mp_connect", error); return back(site, "error", forStaff); }
    return back(site, undefined, forStaff);
  } catch (e) {
    console.error("mp-oauth", e instanceof Error ? e.message : e);
    // la vuelta de MP la abre el navegador: al sitio con el aviso, no un JSON
    if (req.method === "GET") return back(env("SITE_URL"), "error");
    return json({ error: "server_error" }, 500, h);
  }
});
