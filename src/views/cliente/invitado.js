import { api } from "../../api/index.js";
import { money } from "../../lib/dinero.js";
import { esc } from "../../lib/dom.js";
import { dayLabel } from "../../lib/fechas.js";
import { S } from "../../state.js";
import { render } from "../../ui/render.js";
import { ic } from "../../ui/iconos.js";

// F3 etapa 1 (D71): /turnos, la reserva de quien reservó sin cuenta. Entra con su enlace (el del email o el que quedó
// en este navegador, S.guestTok): ve sus turnos, paga la seña de uno que espera el pago, cancela (la seña no se
// devuelve, como con cuenta) y puede borrar sus datos si no tiene turnos por delante. Un enlace que no anda dice
// siempre lo mismo (vencido, borrado o mal copiado).
function load() {
  const token = S.guestTok;
  if (!token || S.guestLoading) {
    return;
  }
  S.guestLoading = true;
  api
    .guestReservation(token)
    .then((res) => {
      S.guestRes = res || "bad";
    })
    .catch(() => {
      S.guestRes = "error";
    })
    .finally(() => {
      S.guestLoading = false;
      if (S.view === "guestT" && S.guestTok === token) {
        render();
      }
    });
}
export function reloadGuest() {
  S.guestRes = null;
  load();
}

const STATUS = {
  confirmed: ["ok", "Confirmado"],
  hold: ["warnc", "Esperando el pago de la seña"],
  done: ["gray", "Atendido"],
  no_show: ["bad", "No fuiste"],
  cancelled_client: ["gray", "Cancelado por vos"],
  cancelled_provider: ["bad", "Cancelado por el negocio"],
  expired: ["gray", "No se pagó la seña"],
};
function bookingCard(item, res) {
  const [cls, label] = STATUS[item.status] || ["gray", "Cancelado"];
  const asking = S.guestAsk && S.guestAsk.id === item.id;
  const rest = item.status === "confirmed" && item.rest > 0 ? `<div><span>En el local${item.pay_method === "cash" ? " (efectivo o Mercado Pago)" : " (Mercado Pago)"}</span><span>${money(item.rest)}</span></div>` : "";
  const paid = item.paid > 0 ? `<div><span>Seña pagada</span><span>${money(item.paid)}</span></div>` : "";
  const due = item.status === "hold" && item.can_pay ? `<div class="tot"><span>Para confirmarlo, pagás</span><span>${money(item.amount_due)}</span></div>` : "";
  const sum = paid || rest || due ? `<div class="sum" style="margin-top:10px">${paid}${rest}${due}</div>` : "";
  const acts = [];
  if (item.can_pay) {
    acts.push(`<button class="btn btn-pri" data-act="guestPay" data-id="${item.id}">Pagar la seña</button>`);
  }
  if (item.can_cancel && !asking) {
    acts.push(`<button class="btn btn-ghost" data-act="guestCancelAsk" data-id="${item.id}">${item.status === "hold" ? "Soltar el horario" : "Cancelar turno"}</button>`);
  }
  const ask = asking
    ? `<div class="panel warnbox" style="margin-top:10px"><b>${item.status === "hold" ? "¿Soltás este horario?" : "¿Cancelás este turno?"}</b><p class="note" style="text-align:left;margin:6px 0 10px">${
        item.status === "hold" ? "Queda libre para otra persona." : item.paid > 0 ? `La seña (${money(item.paid)}) queda para ${esc(res.provider.name)}: no se devuelve.` : "Queda libre para otra persona."
      }</p><div class="bacts undo-bt"><button class="btn btn-ghost" data-act="guestCancelNo">Volver</button><button class="btn btn-pri" data-act="guestCancelYes" data-id="${item.id}">${item.status === "hold" ? "Soltar" : "Sí, cancelar"}</button></div><div class="err" id="gcerr"></div></div>`
    : "";
  return `<div class="panel"><div class="turnocard"><div class="tdate"><span>${esc(dayLabel(item.day, true))}</span><b>${esc(item.time)}</b></div>
    <div><b>${esc(item.service)}</b>${item.staff_name ? `<div class="hint">${ic("perfil")} Con ${esc(item.staff_name)}</div>` : ""}<div class="chips" style="justify-content:flex-start;margin-top:6px"><span class="chip ${cls}">${label}</span></div></div></div>
    ${sum}${acts.length ? `<div class="bacts undo-bt">${acts.join("")}</div>` : ""}${ask}</div>`;
}

export function vGuest() {
  if (!S.guestTok) {
    return badLink();
  }
  const res = S.guestRes;
  if (!res) {
    load();
    return '<div class="narrow" style="margin-top:24px"><div class="skel" style="min-height:240px"></div></div>';
  }
  if (res === "error") {
    return `<div class="narrow" style="margin-top:24px"><div class="panel" style="text-align:center"><div class="hero-ic">${ic("aviso")}</div><h1 class="h1">No pudimos abrir tu reserva</h1><p class="note">Revisá tu conexión y probá de nuevo.</p><button class="btn btn-pri btn-block" data-act="guestReload">Reintentar</button></div></div>`;
  }
  if (res === "bad" || S.guestGone) {
    return S.guestGone ? forgotten() : badLink();
  }
  const prov = res.provider || {};
  const list = res.bookings || [];
  const ahead = list.some((item) => item.status === "confirmed" && item.can_cancel);
  const forgetAsk = S.guestAsk && S.guestAsk.forget;
  return `<div class="narrow stack guest" style="margin-top:16px">
   <h1 class="h1">Tu reserva en ${esc(prov.name || "TuTiempo")}</h1>
   <p class="lead" style="margin:0">Hola, ${esc(res.first_name || "")}. Reservaste sin cuenta: entrás con el enlace que te mandamos a <b>${esc(res.email || "")}</b>.</p>
   ${prov.address ? `<p class="hint" style="margin:0">${ic("ubicacion")} ${esc(prov.address)}</p>` : ""}
   ${list.map((item) => bookingCard(item, res)).join("") || '<div class="panel"><p class="note">No hay turnos en esta reserva.</p></div>'}
   ${prov.phone ? `<p class="note" style="text-align:left;margin:0">¿Tenés que avisar algo? Llamá o escribile al negocio: <b>${esc(prov.phone)}</b>.</p>` : ""}
   <p class="note" style="text-align:left;margin:0">Si no vas, la seña no se devuelve. Si cancela el negocio, te devolvemos todo lo que pagaste a tu Mercado Pago.</p>
   ${prov.slug && prov.active ? `<a class="btn btn-ghost btn-block" href="/${esc(prov.slug)}">Reservar otro turno en ${esc(prov.name)}</a>` : ""}
   <div class="panel"><p class="lbl">Tus datos</p>
    <p class="note" style="text-align:left;margin:0 0 8px">Los borramos solos a los 180 días de tu último turno. ${ahead ? "Para borrarlos antes, primero cancelá los turnos que tenés por delante." : "Si querés, borralos ahora: el negocio deja de ver tu nombre, tu celular y tu email, y este enlace deja de andar."}</p>
    ${
      forgetAsk
        ? `<div class="bacts undo-bt"><button class="btn btn-ghost" data-act="guestForgetNo">Volver</button><button class="btn btn-pri" data-act="guestForgetYes">Sí, borrar mis datos</button></div><div class="err" id="gferr"></div>`
        : `<button class="btn btn-ghost btn-block" data-act="guestForgetAsk" ${ahead ? "disabled" : ""}>Borrar mis datos</button>`
    }</div>
  </div>`;
}
function badLink() {
  return `<div class="narrow" style="margin-top:24px"><div class="panel" style="text-align:center"><div class="hero-ic">${ic("buscar")}</div><h1 class="h1">Este enlace ya no anda</h1>
   <p class="note">El enlace de una reserva sin cuenta vence 30 días después del turno. Si tenés un turno por delante, abrí el enlace del último email de tu reserva.</p>
   <button class="btn btn-pri btn-block" data-go="home">Ir al inicio</button></div></div>`;
}
function forgotten() {
  return `<div class="narrow" style="margin-top:24px"><div class="panel" style="text-align:center"><div class="hero-ic">${ic("ok")}</div><h1 class="h1">Borramos tus datos</h1>
   <p class="note">El negocio ya no ve tu nombre, tu celular ni tu email, y el enlace dejó de andar.</p>
   <button class="btn btn-pri btn-block" data-go="home">Ir al inicio</button></div></div>`;
}
