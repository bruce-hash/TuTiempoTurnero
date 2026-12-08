// F1 · Empleados (D68): Perfil → Equipo (/panel/perfil?ver=equipo). Las personas que atienden en el negocio: alta,
// nombre, servicios que hace cada una, su horario (el del negocio o uno propio), «No atiendo» / dar de baja y volver a
// activar. La primera vez que se suma alguien, «¿Vos también atendés?» (D68 (9)) con el nombre de la dueña o el dueño.
// Nada de esto cancela ni mueve turnos: si alguien tiene turnos por delante, se muestran para que se resuelvan antes.
import { LIVE } from "../../config.js";
import { esc } from "../../lib/dom.js";
import { TODAY, dayLabel } from "../../lib/fechas.js";
import { ME, pr } from "../../lib/prestadores.js";
import { STAFF_MAX, staffActive, staffAll, staffById, titular } from "../../lib/equipo.js";
import { cfg, skey } from "../../lib/turnero.js";
import { S } from "../../state.js";
import { store } from "../../store.js";
import { ic } from "../../ui/iconos.js";
import { DNAME } from "./horarios.js";

// los turnos por delante de un integrante (de la app o a mano, confirmados), del más cercano al más lejano
export function staffFuture(pid, id) {
  const today = TODAY();
  return store.BOOK.filter(
    (bk) => bk.pid == pid && bk.staff == id && bk.type !== "block" && !bk.busy && bk.status === "confirmed" && bk.date >= today,
  ).sort((a, b) => (a.date + a.time).localeCompare(b.date + b.time));
}
// «Hace: Corte, Barba» o «Todos los servicios»
function svcsLine(prov, st) {
  const all = prov.svcs.map(skey);
  const mine = prov.svcs.filter((svc) => st.svcs.includes(skey(svc)));
  if (!mine.length) {
    return "Ningún servicio";
  }
  if (all.every((key) => st.svcs.includes(key))) {
    return "Todos los servicios";
  }
  return mine.map((svc) => svc[0]).join(", ");
}
// 3d (D49): la cuenta de Mercado Pago de cada integrante (no la de la titular, que cobra en la principal). Solo en vivo y
// con las cuentas de los integrantes prendidas (D58); S.mpSt sale de my_mp_status (staff_accounts: la última de cada uno)
export const staffMpOn = () => LIVE && !!(S.mpSt && S.mpSt.secondary_on);
export const staffMp = (id) => ((S.mpSt && S.mpSt.staff_accounts) || []).find((acc) => acc.staff_id == id) || null;
function mpLine(st) {
  const acc = staffMp(st.id);
  if (!acc || acc.status !== "active") {
    return "Cobra en tu Mercado Pago";
  }
  if (!acc.confirmed) {
    return "Falta que confirmes su Mercado Pago";
  }
  return acc.can_charge ? "Cobra en su Mercado Pago" : "Su Mercado Pago no cobra: cobra en el tuyo";
}
// la ficha de la cuenta de un integrante (S.eqMp = su id)
function mpPanel() {
  const st = S.eqMp && staffById(ME(), S.eqMp);
  if (!st || st.def || !staffMpOn()) {
    return "";
  }
  const acc = staffMp(st.id);
  const name = esc(st.name);
  const link = S.eqMpLink && S.eqMpLink.id == st.id ? S.eqMpLink.url : "";
  const linkBox = link
    ? `<div class="f"><label for="eqMpUrl">Link para ${name}</label><input id="eqMpUrl" value="${esc(link)}" readonly><span class="hint">Vale 24 horas. ${name} lo abre, entra a su Mercado Pago y lo autoriza. Después lo confirmás acá.</span></div>
       <button type="button" class="btn btn-pri btn-block" data-act="eqMpCopy">Copiar el link</button>`
    : `<button type="button" class="btn btn-pri btn-block" data-act="eqMpLink" data-id="${st.id}">Crear el link para ${name}</button>`;
  let body;
  if (!acc || acc.status !== "active") {
    const lost = acc && acc.error;
    body = `<p class="note" style="text-align:left;margin:0 0 8px">${lost ? `Se cortó la conexión con la cuenta de ${name}. ` : ""}Hoy las señas de los turnos con ${name} se cobran en tu cuenta. Para que se cobren en la suya, pasale un link para que conecte su Mercado Pago.</p>${linkBox}`;
  } else if (!acc.confirmed) {
    body = `<p class="note" style="text-align:left;margin:0 0 8px">${name} conectó su cuenta de Mercado Pago${acc.account ? ` (n° ${esc(acc.account)})` : ""}. Confirmala solo si es de ${name}: desde ese momento, las señas de sus turnos se cobran ahí. Hasta entonces se cobran en tu cuenta.</p>
     <div class="eq2"><button type="button" class="btn btn-ghost" data-act="eqMpOff" data-acc="${acc.id}">No es suya</button><button type="button" class="btn btn-pri" data-act="eqMpOk" data-acc="${acc.id}">Confirmar</button></div>`;
  } else {
    const paid = +acc.future_paid || 0;
    body = `<p class="note" style="text-align:left;margin:0 0 8px">${acc.can_charge ? `Las señas de los turnos con ${name} se cobran en su cuenta de Mercado Pago${acc.account ? ` (n° ${esc(acc.account)})` : ""}. Si le pasás un turno suyo a otra persona, lo pagado queda en su cuenta.` : `La cuenta de ${name} no está cobrando: mientras tanto, sus señas se cobran en tu cuenta. Pasale un link nuevo para que la vuelva a conectar.`}</p>
     ${acc.can_charge ? "" : linkBox}
     ${paid ? `<p class="note" style="text-align:left;margin:8px 0 0">Tiene ${paid} turno${paid === 1 ? "" : "s"} pagado${paid === 1 ? "" : "s"} por delante en su cuenta: no se puede desconectar hasta que pasen o se cancelen.</p>` : `<button type="button" class="btn btn-ghost btn-block" style="margin-top:8px" data-act="eqMpOff" data-acc="${acc.id}">Desconectar su cuenta</button>`}`;
  }
  return `<div class="panel eqmp" role="region" aria-label="Mercado Pago de ${name}"><p class="lbl">${ic("mp")} Mercado Pago de ${name}</p>${body}
   <button type="button" class="lnk" style="margin-top:8px" data-act="eqMpClose">Cerrar</button></div>`;
}
// una persona del equipo
function memberRow(prov, st) {
  const me = st.def;
  const label = me ? `${esc(st.name)} <span class="eqyou">Vos</span>` : esc(st.name);
  const hours = st.own ? "Horario propio" : "Horario del negocio";
  const off = st.on ? (me ? "No atiendo" : "Dar de baja") : "Vuelve a atender";
  const mp = st.on && !me && staffMpOn();
  return `<div class="eqrow${st.on ? "" : " off"}"><div class="eqinfo"><b>${label}</b><span class="hint">${esc(svcsLine(prov, st))} · ${hours}${mp ? ` · ${mpLine(st)}` : ""}</span></div>
   <div class="eqbtns">${mp ? `<button type="button" class="btn btn-ghost btn-sm" data-act="eqMp" data-id="${st.id}">Mercado Pago</button>` : ""}${st.on ? `<button type="button" class="btn btn-ghost btn-sm" data-act="eqEdit" data-id="${st.id}">Editar</button>` : ""}${st.on ? `<button type="button" class="btn btn-ghost btn-sm" data-act="eqOff" data-id="${st.id}">${off}</button>` : `<button type="button" class="btn btn-ghost btn-sm" data-act="eqOn" data-id="${st.id}">${off}</button>`}</div></div>`;
}
// los turnos que hay que resolver antes de dar de baja (o de marcar «No atiendo»)
function futureList(list) {
  return `<ul class="eqlist">${list
    .slice(0, 8)
    .map((bk) => `<li>${esc(dayLabel(bk.date))} ${esc(bk.time)} · ${esc(bk.svc)}${bk.cliente ? " · " + esc(bk.cliente) : ""}</li>`)
    .join("")}${list.length > 8 ? `<li>y ${list.length - 8} más</li>` : ""}</ul>`;
}
// la pregunta antes de «No atiendo» o «Dar de baja»
function offAsk(prov) {
  const ask = S.eqAsk;
  const st = ask && staffById(ME(), ask.id);
  if (!st) {
    return "";
  }
  const list = staffFuture(ME(), st.id);
  if (list.length) {
    const who = st.def ? "Tenés" : `${esc(st.name)} tiene`;
    return `<div class="panel eqask" role="alertdialog" aria-label="Turnos por delante"><b>${who} ${list.length} turno${list.length === 1 ? "" : "s"} por delante</b>
     <p class="note" style="text-align:left;margin:6px 0 0">Antes de ${st.def ? "marcar «No atiendo»" : "darle de baja"}, pasá esos turnos a otra persona del equipo (desde la Agenda, en cada turno) o cancelalos.</p>
     ${futureList(list)}<button type="button" class="btn btn-ghost btn-block" data-act="eqAskNo">Entendido</button></div>`;
  }
  const text = st.def
    ? "Tus clientes ya no te van a poder reservar a vos: reservan con el resto del equipo. Lo volvés a activar cuando quieras."
    : `Tus clientes ya no van a poder reservar con ${esc(st.name)}. Sus turnos pasados quedan en tus finanzas. Lo volvés a activar cuando quieras.`;
  return `<div class="panel eqask" role="alertdialog" aria-label="${st.def ? "No atiendo" : "Dar de baja"}"><b>${st.def ? "¿Marcar «No atiendo»?" : `¿Dar de baja a ${esc(st.name)}?`}</b>
   <p class="note" style="text-align:left;margin:6px 0 0">${text}</p>
   <div class="eq2"><button type="button" class="btn btn-ghost" data-act="eqAskNo">Cancelar</button><button type="button" class="btn btn-pri" data-act="eqOffOk">${st.def ? "No atiendo" : "Dar de baja"}</button></div></div>`;
}
// los días de un horario propio: los mismos campos que Horarios (hd, hm, hmf, hmt…), que nunca están en pantalla a la vez
function daysEditor(days) {
  const order = [1, 2, 3, 4, 5, 6, 0];
  const range = (dow, part, label) => {
    const rng = days[dow][part];
    const off = !days[dow].on || !rng.on;
    return `<div class="rng ${off ? "off" : ""}"><label class="mini"><input type="checkbox" id="h${part}${dow}" ${rng.on ? "checked" : ""} ${days[dow].on ? "" : "disabled"}> ${label}</label><input type="time" id="h${part}f${dow}" value="${rng.from}" aria-label="${label} desde" ${off ? "disabled" : ""}><span class="hint">a</span><input type="time" id="h${part}t${dow}" value="${rng.to}" aria-label="${label} hasta" ${off ? "disabled" : ""}></div>`;
  };
  return `<div class="hdays">${order
    .map((dow) => {
      const day = days[dow];
      return `<div class="hday ${day.on ? "" : "off"}"><div class="hday-h"><label class="chk dname"><input type="checkbox" id="hd${dow}" ${day.on ? "checked" : ""}> ${DNAME[dow]}</label><span class="dclosed">No atiende</span></div>
      <div class="rngs">${range(dow, "m", "Mañana")}${range(dow, "t", "Tarde")}</div></div>`;
    })
    .join("")}</div>`;
}
// la primera vez que se suma alguien: hasta ahora el equipo es solo el titular (la dueña o el dueño), que atiende
export const isFirst = (pid) => {
  const all = staffAll(pid);
  return all.length === 1 && all[0].def && all[0].on;
};
// turnos que quedaron con un servicio o un horario que esa persona ya no tiene (la base no los cambia)
function affectedNote() {
  const list = S.eqNote;
  if (!list || !list.length) {
    return "";
  }
  return `<div class="panel eqask" role="status"><b>${list.length === 1 ? "Un turno quedó" : `${list.length} turnos quedaron`} con un servicio o un horario que esa persona ya no tiene</b>
   <p class="note" style="text-align:left;margin:6px 0 0">Siguen en pie: revisalos en la Agenda y, si hace falta, pasalos a otra persona del equipo o cancelalos.</p>
   ${futureList(list)}<button type="button" class="btn btn-ghost btn-block" data-act="eqNoteOk">Entendido</button></div>`;
}
// alta o edición (S.eqEdit: {id, name, svcs, own, days, ask, me, myName})
function editor(prov) {
  const ed = S.eqEdit;
  const err = S.eqErr || {};
  const isNew = ed.id == null;
  const first = isFirst(ME());
  const ownerEdit = !isNew && (staffById(ME(), ed.id) || {}).def;
  const svcs = prov.svcs
    .map(
      (svc) =>
        `<label><input type="checkbox" data-eqs="${esc(String(skey(svc)))}" ${ed.svcs.includes(skey(svc)) ? "checked" : ""}><span>${esc(svc[0])}</span></label>`,
    )
    .join("");
  return `<form class="panel stack" id="fEquipo" novalidate><p class="lbl" style="margin:0">${isNew ? "Sumar a alguien al equipo" : ownerEdit ? "Tus datos en el equipo" : "Editar"}</p>
   <div class="f"><label for="eqn">${ownerEdit ? "Tu nombre" : "Nombre"}</label><input id="eqn" value="${esc(ed.name)}" maxlength="40" autocomplete="off" placeholder="Ej: Lucía"><span class="hint">Es el nombre que ven tus clientes al elegir con quién reservar.</span><span class="ferr" id="eqerr-n">${esc(err.n || "")}</span></div>
   ${
     first
       ? `<div class="f eqme"><p class="lbl" style="margin:0 0 6px">¿Vos también atendés?</p>
     <div class="seg3 eqseg"><button type="button" data-act="eqMe" data-v="1" aria-pressed="${ed.me !== false}">Sí, atiendo</button><button type="button" data-act="eqMe" data-v="0" aria-pressed="${ed.me === false}">No atiendo</button></div>
     ${
       ed.me !== false
         ? `<label for="eqmy" style="margin-top:8px">Tu nombre</label><input id="eqmy" value="${esc(ed.myName || "")}" maxlength="40" autocomplete="off" placeholder="Ej: Mariana"><span class="hint">Así te ven tus clientes cuando eligen con quién reservar.</span><span class="ferr" id="eqerr-my">${esc(err.my || "")}</span>`
         : `<span class="hint" style="margin-top:6px">Tus clientes reservan solo con tu equipo. Lo cambiás cuando quieras desde acá.</span>`
     }</div>`
       : ""
   }
   <div class="f"><p class="lbl" style="margin:0 0 6px">${ownerEdit ? "Servicios que hacés" : "Servicios que hace"}</p><div class="catpick eqsvcs">${svcs}</div><span class="ferr" id="eqerr-s">${esc(err.s || "")}</span></div>
   <div class="f"><p class="lbl" style="margin:0 0 6px">Horario</p>
    <div class="seg3 eqseg"><button type="button" data-act="eqOwn" data-v="0" aria-pressed="${!ed.own}">El del negocio</button><button type="button" data-act="eqOwn" data-v="1" aria-pressed="${!!ed.own}">Horario propio</button></div>
    ${ed.own ? daysEditor(ed.days) : `<span class="hint" style="margin-top:6px">Atiende los días y horarios de la pestaña Horarios.</span>`}
    <span class="ferr" id="eqerr-h">${esc(err.h || "")}</span></div>
   <div class="err" id="eqerr">${esc(err.g || "")}</div>
   <div class="eq2"><button type="button" class="btn btn-ghost" data-act="eqCancel">Cancelar</button><button type="submit" class="btn btn-pri">${isNew ? "Sumar al equipo" : "Guardar"}</button></div></form>`;
}
export function vBEquipo() {
  const prov = pr(ME());
  const all = staffAll(ME());
  const active = all.filter((st) => st.on);
  const inactive = all.filter((st) => !st.on);
  const team = active.length > 1;
  const intro = team
    ? "Tus clientes eligen con quién reservar (o «Cualquiera»). Cada persona tiene su agenda: dos personas pueden atender a la misma hora."
    : "¿Atiende alguien más en tu negocio? Sumalo y tus clientes van a poder elegir con quién reservar. Cada persona tiene su agenda.";
  return `<div class="stack eqscreen"><button type="button" class="lnk eqback" data-act="eqBack">← Perfil</button>
   <div class="panel"><p class="lbl">${ic("clientes")} Equipo</p><p class="note" style="text-align:left;margin:0 0 10px">${intro}</p>
    <div class="eqrows">${active.map((st) => memberRow(prov, st)).join("")}</div>
    ${S.eqEdit || active.length >= STAFF_MAX ? "" : `<button type="button" class="btn btn-ghost btn-block" style="margin-top:10px" data-act="eqAdd">+ Sumar a alguien</button>`}
    ${active.length >= STAFF_MAX ? `<p class="note" style="text-align:left;margin:10px 0 0">El equipo puede tener hasta ${STAFF_MAX} personas que atienden.</p>` : ""}
   </div>
   ${affectedNote()}${offAsk(prov)}${mpPanel()}${S.eqEdit ? editor(prov) : ""}
   ${inactive.length ? `<div class="panel"><p class="lbl">No atienden</p><div class="eqrows">${inactive.map((st) => memberRow(prov, st)).join("")}</div></div>` : ""}
   ${team ? `<p class="note" style="text-align:left">${ic("agenda")} El precio y la duración de cada servicio son los mismos para todo el equipo. Un servicio nuevo lo hacen todas las personas que atienden; después lo cambiás acá.</p>` : ""}
  </div>`;
}
// la entrada desde Perfil
export function equipoCard() {
  const active = staffActive(ME());
  const tit = titular(ME());
  const line =
    active.length > 1
      ? `${active.length} personas atienden: ${esc(active.map((st) => st.name).join(", "))}`
      : tit && !tit.on
        ? "Marcaste «No atiendo»"
        : "Solo atendés vos";
  return `<div class="panel eqcard"><div class="swrow"><div><b>${ic("clientes")} Equipo</b><div class="hint">${line}</div></div><button type="button" class="btn btn-ghost btn-sm" data-act="toEquipo">${active.length > 1 ? "Ver equipo" : "Sumar a alguien"}</button></div></div>`;
}
// valores iniciales del editor
export function newEdit(pid, st) {
  const prov = pr(pid);
  const conf = cfg(pid);
  if (!st) {
    const tit = titular(pid);
    const myName = tit && tit.name !== prov.name ? tit.name : "";
    return { id: null, name: "", svcs: prov.svcs.map(skey), own: false, days: JSON.parse(JSON.stringify(conf.days)), me: true, myName };
  }
  return { id: st.id, name: st.name, svcs: st.svcs.slice(), own: st.own, days: JSON.parse(JSON.stringify(st.days || conf.days)) };
}
