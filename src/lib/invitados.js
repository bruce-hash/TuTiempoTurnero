// F3 etapa 1 (D51, D71): reservas sin cuenta. Lo que la app necesita saber y validar; todo lo decide la base
// (guest_book, guest_reservation, guest_cancel, guest_forget), que vuelve a validar los datos.
//  - guestsOn(): el interruptor de TuTiempo (app_settings.guests_on; apagado por defecto, también en la demo).
//  - guestAllowed(prov, svc, conf) (conf = cfg(prov.id)): si ese turno se puede reservar sin cuenta: el negocio no las apagó (provider_settings.guests_ok),
//    cobra con Mercado Pago y el servicio tiene seña (D51: un servicio de precio 0 no se ofrece sin cuenta).
//  - guestError(data): los mismos controles de guest_book (nombre y apellido de 1 a 40, celular de 8 a 15 números,
//    un email con @ y punto).
//  - El enlace del invitado: el token vive en el fragmento (/turnos#<token>, nunca llega a un servidor) y, en este
//    navegador, en localStorage (tt_guest) hasta 30 días, para volver desde la vuelta de Mercado Pago. Nada personal.
import { S } from "../state.js";

const KEY = "tt_guest";
const KEEP_MS = 30 * 24 * 60 * 60 * 1000;
export const TOKEN_RE = /^[0-9a-f]{64}$/;

export const guestsOn = () => S.guestsOn === true;

export function guestAllowed(prov, svc, conf) {
  if (!guestsOn() || !prov || !svc || S.user) {
    return false;
  }
  return (conf || {}).guests !== false && prov.canCharge !== false && (+svc[2] || 0) > 0;
}

// quita lo que la base también quita (controles, < y >) y los espacios de los costados
const clean = (text) => String(text || "").replace(/[\u0000-\u001f\u007f<>]/g, "").trim();
export const phoneDigits = (text) => String(text || "").replace(/\D/g, "");

export function guestData(raw) {
  return {
    first: clean(raw.first).slice(0, 40),
    last: clean(raw.last).slice(0, 40),
    phone: phoneDigits(raw.phone).slice(0, 15),
    email: String(raw.email || "").trim().slice(0, 254),
  };
}

// el primer problema, con el id del campo para llevar el foco (o null si está todo bien)
export function guestError(data) {
  if (!data.first) {
    return ["gFirst", "Escribí tu nombre."];
  }
  if (!data.last) {
    return ["gLast", "Escribí tu apellido."];
  }
  if (!/^[0-9]{8,15}$/.test(data.phone)) {
    return ["gPhone", "Revisá el celular: con la característica, sin el 0 ni el 15 (por ejemplo 2284 123456)."];
  }
  if (!/^[^@\s<>]+@[^@\s<>]+\.[^@\s<>]+$/.test(data.email)) {
    return ["gEmail", "Revisá el email: ahí te llega la confirmación y el enlace de tu reserva."];
  }
  return null;
}

// el enlace de este navegador
export function saveGuestLink(token) {
  if (!TOKEN_RE.test(token || "")) {
    return;
  }
  try {
    localStorage.setItem(KEY, JSON.stringify({ t: token, at: Date.now() }));
  } catch (ignored) {}
}
export function savedGuestLink() {
  try {
    const raw = JSON.parse(localStorage.getItem(KEY) || "null");
    if (raw && TOKEN_RE.test(raw.t || "") && Date.now() - (+raw.at || 0) < KEEP_MS) {
      return raw.t;
    }
  } catch (ignored) {}
  return null;
}
export function forgetGuestLink() {
  try {
    localStorage.removeItem(KEY);
  } catch (ignored) {}
}
// un token nuevo al azar (la demo; en vivo lo da la base)
export function randomToken() {
  const bytes = new Uint8Array(32);
  crypto.getRandomValues(bytes);
  return Array.from(bytes, (b) => b.toString(16).padStart(2, "0")).join("");
}
// el pedido de reserva: uno por intento (mismo horario y mismos datos = mismo pedido, la base no reserva dos veces)
export function requestId(key) {
  if (!S.guestReq || S.guestReq.key !== key) {
    S.guestReq = { key, id: crypto.randomUUID ? crypto.randomUUID() : uuid4() };
  }
  return S.guestReq.id;
}
function uuid4() {
  const h = randomToken();
  return `${h.slice(0, 8)}-${h.slice(8, 12)}-4${h.slice(13, 16)}-${"89ab"[parseInt(h[16], 16) % 4]}${h.slice(17, 20)}-${h.slice(20, 32)}`;
}
