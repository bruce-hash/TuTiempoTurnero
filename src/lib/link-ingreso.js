// D64 (S09): los links de los emails (?token_hash=…&type=…) inician sesión. Con una sesión abierta de OTRA cuenta en este
// dispositivo, el link no la reemplaza sin preguntar: se comprueba en un cliente aparte (sbScratch, no toca la sesión de
// la app) y, si es de otra persona, la app pregunta (S.linkAsk, el cuadro en src/ui/ingreso.js, las acciones en
// src/actions/cuentas.js). Después de entrar con un link, «Entraste como <email>».
import { sb, sbScratch } from "../config.js";
import { S } from "../state.js";

const AFTER = "tt_entraste"; // lo que hay que decir después de recargar con la otra cuenta (solo en esta pestaña)

// el texto después de entrar con el link
export function enteredMsg(type, email) {
  const who = email ? `Entraste como ${email}.` : "";
  if (type === "signup") {
    return ("¡Listo! Tu cuenta quedó activada. " + who).trim();
  }
  if (type === "email_change") {
    return "Tu email nuevo quedó confirmado.";
  }
  return who || "¡Listo! Ya entraste.";
}

// aplica el link. Devuelve el texto para mostrar (o "" si hay que preguntar antes). Los errores los tira, como verifyOtp.
export async function applyLink(tokenHash, type) {
  const now = (await sb.auth.getSession()).data.session;
  if (!now || !now.user) {
    const res = await sb.auth.verifyOtp({ token_hash: tokenHash, type: type });
    if (res.error) {
      throw res.error;
    }
    return enteredMsg(type, res.data && res.data.user && res.data.user.email);
  }
  // con una sesión abierta: primero, de quién es el link (sin tocar la sesión de la app)
  const scratch = sbScratch();
  const res = await scratch.auth.verifyOtp({ token_hash: tokenHash, type: type });
  if (res.error) {
    throw res.error;
  }
  const sess = res.data && res.data.session;
  const user = (res.data && res.data.user) || (sess && sess.user);
  if (!sess || !user) {
    throw new Error("invalid");
  }
  const tokens = { access_token: sess.access_token, refresh_token: sess.refresh_token };
  if (user.id === now.user.id) {
    // la misma cuenta (otro link suyo, o el del cambio de email): se toma la sesión nueva, sin preguntar
    const set = await sb.auth.setSession(tokens);
    if (set.error) {
      throw set.error;
    }
    return enteredMsg(type, user.email);
  }
  S.linkAsk = { now: now.user.email || "", other: user.email || "", type: type, tokens: tokens };
  return "";
}

// «Entrar como <la otra>»: la sesión del link pasa a la app y se vuelve a abrir la pantalla con esa cuenta
export async function switchToLink(beforeSwitch) {
  const ask = S.linkAsk;
  S.linkAsk = null;
  if (!ask) {
    return;
  }
  if (beforeSwitch) {
    await beforeSwitch().catch(() => {});
  }
  await sb.auth.signOut({ scope: "local" }).catch(() => {});
  const set = await sb.auth.setSession(ask.tokens);
  if (set.error) {
    throw set.error;
  }
  try {
    sessionStorage.setItem(AFTER, JSON.stringify({ type: ask.type, email: ask.other }));
  } catch (err) {
    // sin sessionStorage: se recarga igual, sin el aviso
  }
  location.replace(location.pathname);
}

// al arrancar después de cambiar de cuenta: el aviso (y, si era un link de recuperación, la contraseña nueva)
export function afterSwitch() {
  let raw = null;
  try {
    raw = sessionStorage.getItem(AFTER);
    sessionStorage.removeItem(AFTER);
  } catch (err) {
    return null;
  }
  try {
    const val = raw ? JSON.parse(raw) : null;
    return val && typeof val.type == "string" ? { type: val.type, email: String(val.email || "") } : null;
  } catch (err) {
    return null;
  }
}
