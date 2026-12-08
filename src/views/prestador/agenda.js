import { H } from "../../lib/compat.js";
import { money } from "../../lib/dinero.js";
import { esc } from "../../lib/dom.js";
import { DOW, MESES, NOW, TODAY, addDays, dayLabel, dkey, fromMin, longLabel, nowHM, pad, toMin } from "../../lib/fechas.js";
import { ME, pr } from "../../lib/prestadores.js";
import { busy, canMark, cfg, cli, holidayClosed, isDayBlock, ranges, rangesTxt, skey, slotsFor } from "../../lib/turnero.js";
import { activeId, hasTeam, inLane, laneOf, soleStaff, staffActive, staffById, staffCfg, staffName, whoDoes } from "../../lib/equipo.js";
import { holidayBookingsNote } from "../../lib/feriados.js";
import { S } from "../../state.js";
import { store } from "../../store.js";
import { relBadge } from "../../ui/picker.js";
import { freeGaps } from "../../lib/huecos.js";
import { feeOf } from "./finanzas.js";
import { restOf } from "../../lib/resto.js";
import { restEditor, restSummary } from "./resto.js";
import { cajaClosed, doneActions } from "./deshacer.js";
import { dayState } from "./finanzas.js";
import { ic } from "../../ui/iconos.js";
import { intakeAlerts, intakeRows } from "../../lib/preguntas.js";
import { followersBlockedNote, provActive } from "../../lib/alta.js";

// V4b · "Cargar diferencia": al marcar "Asistió", cómo te pagó el resto (uno o dos medios). Si ya lo anotaste, el resumen
// y "Cambiar"; lo mismo se edita después desde la Caja del día.
function doneRest(item) {
  if (item.type === "block" || !restOf(item)) {
    return "";
  }
  const loaded = !!item.restMethod || !!(item.restParts && item.restParts.length);
  // 10/11 · D42: con la caja de ese día cerrada (o su mes, o de hace más de 7 días) el cobro no se anota ni se cambia
  const state = dayState(item.date);
  if (state !== "open") {
    const why =
      state === "day_closed"
        ? `La caja de ese día está cerrada: para anotar cómo te pagó el resto, primero volvé a abrirla.</p><button type="button" class="btn btn-ghost btn-block" data-act="reopenDay" data-d="${item.date}">Volver a abrir la caja</button>`
        : state === "month_closed"
          ? "El mes de este turno está cerrado en Finanzas: para cambiar el cobro, primero volvé a abrir el mes.</p>"
          : "La caja de hace más de 7 días solo se ve.</p>";
    return `${loaded ? `<div class="restbox rs-done"><span>Resto: ${restSummary(item)}</span></div>` : ""}<p class="note" style="text-align:left;margin:10px 0 8px">${why}`;
  }
  if (!loaded || S.restEd === item.id) {
    return `<div class="restbox">${restEditor(item)}</div>`;
  }
  // 10/11: «Editar cobro» va abajo, junto a «Deshacer asistió» (deshacer.js)
  return `<div class="restbox rs-done"><span>Resto: ${restSummary(item)}</span></div>`;
}

// agenda del prestador: semanas de un período de 31 días y la línea de tiempo del día elegido, con turnos,
// servicios sin turno de hoy, descansos, huecos libres para ofrecer y la hora actual
// 10/11 (propuesta): cada tipo de turno con su ícono y un relleno distinto (no solo el color): por la app (lleno, el
// color del rubro: la reserva paga), agendado por vos (blanco con borde), sin turno (verde), bloqueado (rayado rojo)
const KIND_IC = { app: "celu", man: "editar", walk: "caminar", blk: "bloquear" };
const LEGEND = [["app", "Por la app"], ["man", "Agendado"], ["walk", "Sin turno"], ["blk", "Bloqueado"], ["brk", "No trabajás"], ["gap", "Libre"]];

// 6/12 (D54): un turno (de la app o agendado) que no entra entero en el horario de ese día, o que cae en un día que no
// trabajás. Los bloqueos y los cobros sin turno no cuentan
export function outOfHours(item, rngs) {
  if (item.type === "block" || item.type === "walk" || !item.date && !rngs) {
    return false;
  }
  // F1: con equipo, el horario de quien lo atiende (el suyo propio o el del negocio)
  const list = hasTeam(ME()) || !rngs ? ranges(staffCfg(ME(), laneOf(ME(), item)), new Date(item.date + "T12:00:00").getDay()) : rngs;
  const start = toMin(item.time);
  return !list.some(([from, to]) => start >= from && start + item.dur <= to);
}

// F1 · Empleados (3b-2): con equipo, la Agenda se ve de todos o de un integrante (S.astaff). lane: el carril que se
// mira (null: todos); filter: si se filtran los turnos (sin equipo se ve todo, como siempre)
export function agendaLane() {
  const pid = ME();
  if (!hasTeam(pid)) {
    return { team: false, lane: soleStaff(pid), filter: null };
  }
  const lane = activeId(pid, S.astaff);
  return { team: true, lane, filter: lane };
}
// con equipo: «Todos» y un botón por integrante activo
function staffBar(lane) {
  const pid = ME();
  const chip = (id, label) =>
    `<button type="button" data-act="aStaff" data-id="${id == null ? "" : id}" aria-pressed="${lane == id}">${esc(label)}</button>`;
  return `<div class="fchips fchips-wrap agstaff" role="group" aria-label="Agenda de">${chip(null, "Todos")}${staffActive(pid)
    .map((st) => chip(st.id, st.name))
    .join("")}</div>`;
}
export function vBAgendaT() {
  const days = [];
  for (let offset = 0; offset < 31; offset++) {
    days.push(dkey(addDays(offset)));
  }
  if (!S.aday || !days.includes(S.aday)) {
    S.aday = days[0];
  }
  if (S.awk == null || !days.slice(S.awk * 7, S.awk * 7 + 7).includes(S.aday)) {
    S.awk = Math.floor(days.indexOf(S.aday) / 7);
  }
  const weeks = Math.ceil(days.length / 7);
  const weekDays = days.slice(S.awk * 7, S.awk * 7 + 7);
  const shortDate = (date) => {
    const jsDate = /* @__PURE__ */ new Date(date + "T12:00:00");
    return jsDate.getDate() + " " + MESES[jsDate.getMonth()].slice(0, 3);
  };
  const day = S.aday;
  const { team, lane, filter } = agendaLane();
  const conf = lane != null ? staffCfg(ME(), lane) : cfg(ME());
  // lo que ocupa la agenda que se mira (con equipo y un integrante elegido: su carril)
  const busyHere = (date) => busy(ME(), date).filter((item) => inLane(ME(), item, filter));
  const dow = /* @__PURE__ */ new Date(day + "T12:00:00").getDay();
  const dayConf = conf.days[dow];
  const items = busyHere(day).map((item) => H({}, item));
  if (day === TODAY() && filter == null) {
    S.walk.forEach(
      (walk, index) =>
        walk.kind !== "prod" &&
        items.push({
          id: "w" + index,
          time: walk.hora,
          cliente: walk.cliente || "Cliente sin turno",
          svc: walk.svc + " · " + money(walk.precio),
          type: "walk",
          dur: 30,
          status: "done",
        }),
    );
  }
  items.sort((one, other) => one.time.localeCompare(other.time));
  // porcentaje del horario del día ocupado por turnos (null si está cerrado)
  const occupancy = (date) => {
    const dayRngs = ranges(conf, /* @__PURE__ */ new Date(date + "T12:00:00").getDay());
    if (!dayRngs.length) {
      return null;
    }
    const open = dayRngs.reduce((sum, [from, to]) => sum + to - from, 0);
    const used = busyHere(date)
      .filter((item) => item.type !== "block")
      .reduce((sum, item) => sum + item.dur, 0);
    return Math.min(100, Math.round((used / open) * 100));
  };
  const weekNav = `${team ? staffBar(lane) : ""}<div class="pk-month agnav"><button class="pk-nav" data-awk="-1" ${S.awk === 0 ? "disabled" : ""} aria-label="Semana anterior">‹</button><b>${shortDate(weekDays[0])} – ${shortDate(weekDays[weekDays.length - 1])}<span class="hint"> · agenda de 31 días</span></b><button class="pk-nav" data-awk="1" ${S.awk >= weeks - 1 ? "disabled" : ""} aria-label="Semana siguiente">›</button></div><div class="wk agwk">${weekDays
    .map((date) => {
      const jsDate = /* @__PURE__ */ new Date(date + "T12:00:00");
      const occ = occupancy(date);
      const count = busyHere(date).filter((item) => item.type !== "block").length;
      // 10/11: un feriado cerrado sin turnos dice «Feriado»
      // 6/12: un día cerrado con turnos dice cuántos (un turno pagado nunca queda escondido detrás de «Cerrado»)
      const label = occ == null ? (count ? count + '<span class="sm-l"> turno' + (count === 1 ? "" : "s") + "</span>" : "Cerrado") : !count && holidayClosed(ME(), date) ? "Feriado" : count + '<span class="sm-l"> turno' + (count === 1 ? "" : "s") + "</span>";
      return `<button class="wd ${occ == null ? "closed" : ""} ${occ == null && count ? "outh" : ""} ${date === TODAY() ? "today" : ""}" data-aday="${date}" aria-selected="${day === date}"><span>${DOW[jsDate.getDay()]}</span><b>${jsDate.getDate()}</b><i class="av-bar occ"><i style="width:${occ || 0}%"></i></i><small>${label}</small></button>`;
    })
    .join("")}</div>`;
  const bookings = items.filter((item) => item.type !== "block");
  // ingreso estimado del día: precio de los turnos menos la comisión de los reservados por la app, más lo cobrado sin turno
  const income =
    bookings
      .filter((item) => item.status !== "cancelled" && item.type !== "walk")
      .reduce((sum, item) => sum + ((item.price || 0) - (item.src === "app" ? feeOf(item) : 0)), 0) +
    S.walk.reduce((sum, walk) => (day === TODAY() && filter == null ? sum + walk.precio : sum), 0);
  const selected = items.find((item) => String(item.id) === String(S.sel));
  const rngs = ranges(conf, dow);
  // 6/12 (D54): un turno que quedó en un día que no trabajás (cambiaste los horarios después de que reservaron) se sigue
  // viendo, marcado «Fuera de horario». Sin turnos, el día cerrado es solo el aviso
  if (!rngs.length && !bookings.length) {
    return `${weekNav}<div class="panel" style="text-align:center"><b>${esc(longLabel(day))}</b><p class="note">${filter != null ? `${esc(staffName(ME(), filter))} no trabaja este día.` : "Cerrado. Podés abrir este día desde Horarios."}</p></div>`;
  }
  const starts = items.map((item) => toMin(item.time));
  const ends = items.map((item) => toMin(item.time) + item.dur);
  const top = Math.floor(Math.min(...(rngs.length ? [rngs[0][0]] : []), ...starts) / 60) * 60;
  const bottom = Math.ceil(Math.max(...(rngs.length ? [rngs[rngs.length - 1][1]] : []), ...ends) / 60) * 60;
  const outCount = bookings.filter((item) => outOfHours(item, rngs)).length;
  const outHtml = outCount
    ? `<div class="panel warnbox outhbox"><b>${ic("horarios")} ${rngs.length ? `${outCount === 1 ? "Un turno queda" : `${outCount} turnos quedan`} fuera de tu horario` : `Este día no trabajás, pero tenés ${outCount === 1 ? "un turno" : `${outCount} turnos`}`}</b><p class="note" style="text-align:left;margin:4px 0 0">${outCount === 1 ? "Sigue en pie: atendelo o cancelalo" : "Siguen en pie: atendelos o cancelalos"} (si reservó por la app, se le devuelve la seña).${rngs.length ? "" : " Podés abrir este día desde Horarios."}</p></div>`
    : "";
  // alto en píxeles de un minuto en la línea de tiempo
  const pxPerMin = 1.6;
  const height = (bottom - top) * pxPerMin;
  const breaks = [];
  for (let index = 1; index < rngs.length; index++) {
    if (rngs[index][0] > rngs[index - 1][1]) {
      breaks.push([rngs[index - 1][1], rngs[index][0]]);
    }
  }
  // huecos libres de 30 minutos o más (desde ahora, si es hoy), entre lo ocupado, los descansos y los bordes
  // con equipo y «Todos», los huecos no se muestran: un hueco es siempre de alguien (elegí un integrante)
  const gaps = team && lane == null ? [] : freeGaps(day, ME(), lane);
  const nowMin = day === TODAY() ? NOW().getHours() * 60 + NOW().getMinutes() : 0;
  const kindClass = (item) =>
    item.type === "block" ? "blk" : item.type === "walk" ? "walk" : item.src === "manual" ? "man" : "app";
  // dos turnos que se pisan se dibujan en columnas alternadas
  let lastEnd = -1;
  let col = 0;
  const events = items
    .map((item) => {
      const start = toMin(item.time);
      col = start < lastEnd ? 1 - col : 0;
      lastEnd = Math.max(lastEnd, start + item.dur);
      const topPx = (start - top) * pxPerMin;
      const heightPx = Math.max(item.dur * pxPerMin, 30);
      return `<button class="ev ${kindClass(item)} ${outOfHours(item, rngs) ? "outh" : ""} ${item.status === "done" ? "done" : ""} ${item.status === "noshow" ? "ns" : ""} ${String(S.sel) === String(item.id) ? "sel" : ""} ${col ? "c2" : ""}" style="top:${topPx}px;height:${heightPx}px" data-sel="${item.id}">
      <span class="ev-t">${ic(KIND_IC[kindClass(item)])}${item.time}${outOfHours(item, rngs) ? '<span class="ev-out">Fuera de horario</span>' : ""}${item.hold ? '<span class="ev-out ev-pay">En pago</span>' : ""}</span><span class="ev-n">${esc(item.cliente || "Bloqueado")}${team && filter == null ? `<span class="ev-st">${esc(laneOf(ME(), item) == null ? "Todo el negocio" : staffName(ME(), laneOf(ME(), item)))}</span>` : ""}</span>${item.type === "block" ? "" : `<span class="ev-s">${esc(item.svc)}</span>`}
      <span class="ev-ic">${item.att ? "✓" : ""}${item.late ? ic("horarios") : ""}${item.status === "done" ? ic("ok") : ""}${item.status === "noshow" ? "✕" : ""}${item.disc ? "%" : ""}</span></button>`;
    })
    .join("");
  const hourLines = [];
  for (let minute = Math.ceil(top / 60) * 60; minute <= bottom; minute += 60) {
    hourLines.push(
      `<i class="tl-line" style="top:${(minute - top) * pxPerMin}px"></i><span class="tl-h" style="top:${(minute - top) * pxPerMin}px">${pad(minute / 60)}</span>`,
    );
  }
  const breakHtml = breaks
    .map(
      ([from, to]) =>
        `<div class="tl-brk" style="top:${(from - top) * pxPerMin}px;height:${(to - from) * pxPerMin}px">No trabajás · volvés a las ${fromMin(to)}</div>`,
    )
    .join("");
  const active = provActive();
  const gapHtml = gaps.map(([from, to]) => {
    const key = day + "|" + fromMin(from);
    const offered = S.offered && S.offered[key + (lane == null ? "" : "|" + lane)];
    // S19: «Ofrecer» solo con el negocio activo
    const offerBtn = active
      ? `<button class="btn ${offered ? "btn-ghost" : "btn-pri"}" data-act="offerGap" data-g="${key}" data-z="${fromMin(to)}" data-st="${lane == null ? "" : lane}" ${offered ? "disabled" : ""}>${offered ? "✓ Ofrecido" : `${ic("ofrecer")} Ofrecer`}</button>`
      : "";
    return `<div class="tl-gap" style="top:${(from - top) * pxPerMin}px;height:${(to - from) * pxPerMin}px"><span>Libre ${fromMin(from)}–${fromMin(to)}</span>${offerBtn}</div>`;
  }).join("");
  // C38 (V3b): la franja del happy hour de este día, dibujada en la línea de tiempo
  const hh = conf.happy && conf.happy.on && (conf.happy.days || []).includes(dow) ? [toMin(conf.happy.from), toMin(conf.happy.to)] : null;
  const hhHtml = hh
    ? `<div class="tl-hh" style="top:${(Math.max(hh[0], top) - top) * pxPerMin}px;height:${Math.max(0, Math.min(hh[1], bottom) - Math.max(hh[0], top)) * pxPerMin}px"><span>${ic("ofertaflash")} Happy hour −${conf.happy.pct}%</span></div>`
    : "";
  const nowLine =
    day === TODAY() && nowMin > top && nowMin < bottom
      ? `<div class="tl-now" style="top:${(nowMin - top) * pxPerMin}px"><span>${nowHM()}</span></div>`
      : "";
  // 10/11 · Feriados cerrados (D39): ese día nadie reserva; los turnos que ya estaban siguen en la agenda
  const holiday = holidayClosed(ME(), day) ? (store.HOLIDAYS || []).find((h) => h.day === day) || { day, name: "" } : null;
  const kept = bookings.filter((item) => item.type !== "walk" && item.status === "confirmed").length;
  const holidayHtml = holiday
    ? `<div class="panel warnbox holday"><b>${ic("agenda")} Feriado${holiday.name ? ` · ${esc(holiday.name)}` : ""}: tu agenda está cerrada</b><p class="note" style="text-align:left;margin:4px 0 8px">Nadie te puede reservar este día. ${kept ? `${esc(holidayBookingsNote(kept))}: si no vas a trabajar, avisales y cancelalos (con devolución).` : "Si vas a trabajar, abrilo."}</p><button type="button" class="btn btn-pri btn-sm" data-act="holOpen" data-d="${esc(day)}">Voy a trabajar este día</button></div>`
    : "";
  return `${weekNav}${holidayHtml}
${outHtml}
  <div class="stats2"><div><b>${bookings.length}</b><span>Turnos</span></div><div><b>${rngs.length ? occupancy(day) + "%" : "—"}</b><span>Ocupación</span></div><div><b>${money(income)}</b><span>Ingreso estimado</span></div></div>
  <div class="panel tl-panel"><div class="tl-top"><b>${esc(longLabel(day))}</b><span class="hint">${rngs.length ? rangesTxt(rngs) : "Cerrado"}${hh ? ` · ${ic("ofertaflash")} Happy hour ${esc(conf.happy.from)}–${esc(conf.happy.to)} (−${conf.happy.pct}%)` : ""}</span></div>
   <div class="tl-leg">${LEGEND.map(([k, label]) => `<span class="lgi ${k}">${KIND_IC[k] ? ic(KIND_IC[k]) : ""}${label}</span>`).join("")}</div>
   <div class="tl" style="height:${height}px">${hourLines.join("")}${hhHtml}${breakHtml}${gapHtml}${events}${nowLine}</div>
   <p class="note">Tocá un turno para ver el detalle. ${team && lane == null ? "Elegí a alguien del equipo arriba para ver sus huecos libres y ofrecerlos." : active ? `En los huecos libres, “Ofrecer” avisa a tus ${store.COMM.followers} seguidores.` : esc(followersBlockedNote())}</p></div>
  ${selected ? detailCard(selected) : ""}
  ${S.manOpen ? vManualForm(day) : S.blockOpen ? vBlockForm(day) : `<div style="display:grid;grid-template-columns:1fr 1fr;gap:8px"><button class="btn btn-pri" data-act="manOpen">+ Agendar turno</button><button class="btn btn-ghost" data-act="blockOpen">${ic("bloquear")} Bloquear horario</button></div>`}
`;
  // C21 (V3): "Cargar servicio sin turno" salió de la Agenda: queda en Finanzas → Caja del día
}
// detalle de lo elegido en la agenda: cliente, historial, montos y acciones
// E-19: las respuestas del cliente a las preguntas previas del rubro, con los avisos que corresponden
function intakeDetail(item) {
  const rows = item.type === "block" || item.type === "walk" ? [] : intakeRows(item.cat, item.intake);
  if (!rows.length) {
    return "";
  }
  const alerts = intakeAlerts(item.cat, item.intake);
  return `<div class="iqbox"><p class="lbl" style="margin:10px 0 0">Respuestas del cliente</p><dl class="kv iqkv">${rows.map(([label, value]) => `<dt>${esc(label)}</dt><dd>${esc(value)}</dd>`).join("")}</dl>${alerts.map((alert) => `<p class="alert" style="margin-top:8px">${ic("aviso")} ${esc(alert)}</p>`).join("")}</div>`;
}
// F1 (3b-2): con equipo, con quién es (o «Todo el negocio» en un bloqueo del local)
function staffChip(item) {
  if (!hasTeam(ME()) || item.type === "walk") {
    return "";
  }
  const lane = laneOf(ME(), item);
  return `<span class="chip">${ic("perfil")} ${lane == null ? "Todo el negocio" : esc(staffName(ME(), lane) || "Sin integrante")}</span>`;
}
// los que pueden tomar un turno (activos, que hacen ese servicio, salvo el que ya lo tiene)
export function reassignTo(item) {
  const prov = pr(ME());
  const svc = (prov.svcs || []).find((row) => row[0] === item.svc);
  const crew = svc ? whoDoes(ME(), skey(svc)) : staffActive(ME());
  return crew.filter((st) => st.id != laneOf(ME(), item));
}
export const canReassign = (item) =>
  hasTeam(ME()) && typeof item.id == "number" && item.type !== "block" && item.status === "confirmed" && !item.hold &&
  new Date(item.date + "T" + item.time + ":00") > NOW();
// «Cambiar de profesional» (D68 (5) y (6)): mismo horario, otra persona del equipo; al cliente de la app le llega el aviso
function reassignBox(item, isBooking) {
  if (!isBooking || !canReassign(item)) {
    return "";
  }
  const crew = reassignTo(item);
  if (S.reasOpen !== item.id) {
    return crew.length ? `<button type="button" class="lnk" style="font-size:13px;margin-top:6px" data-act="reasOpen" data-id="${item.id}">Pasárselo a otra persona del equipo →</button>` : "";
  }
  return `<div class="reasbox"><label class="lbl" for="rast" style="margin:10px 0 6px">Pasar el turno a</label><select id="rast">${crew
    .map((st) => `<option value="${st.id}">${esc(st.name)}</option>`)
    .join("")}</select><p class="note" style="text-align:left;margin:6px 0 8px">El horario no cambia.${item.src === "app" ? " Al cliente le avisamos con quién es ahora." : ""}</p><div class="bacts"><button type="button" class="btn btn-ghost" data-act="reasClose">Volver</button><button type="button" class="btn btn-pri" data-act="bReassign" data-id="${item.id}">Pasar el turno</button></div><div class="err" id="raerr"></div></div>`;
}
// 3d (D49): la seña se cobró en la cuenta de un integrante (con «Cualquiera» o tras pasárselo a otra persona, quien
// atiende y la cuenta que cobró pueden no coincidir; una devolución sale de esa cuenta)
function chargeLine(item) {
  if (!item.chargeAcc || !(item.paid > 0)) {
    return "";
  }
  const acc = ((S.mpSt && S.mpSt.staff_accounts) || []).find((row) => row.id == item.chargeAcc);
  const who = acc ? acc.staff_name : (staffById(ME(), item.staff) || {}).name;
  return `<p class="note" style="text-align:left;margin:6px 0 0">${ic("mp")} La seña se cobró en la cuenta de Mercado Pago de ${esc(who || "un integrante")}.</p>`;
}
function detailCard(item) {
  const isBooking = typeof item.id == "number";
  const stats = item.cliente ? cli(item.cliente) : null;
  const origin =
    item.type === "block"
      ? `${ic("bloquear")} Bloqueado`
      : item.type === "walk"
        ? `${ic("caminar")} Sin turno`
        : item.src === "manual"
          ? `${ic("editar")} Agendado por vos`
          : item.guest
            ? `${ic("celu")} Reservó por TuTiempo, sin cuenta`
            : `${ic("celu")} Reservó por TuTiempo`;
  return `<div class="panel detail"><div style="display:flex;justify-content:space-between;gap:8px;align-items:start"><div><b style="font-size:17px">${esc(item.time)} · ${esc(item.cliente || "Horario bloqueado")}</b><div class="hint">${isDayBlock(item) ? `${ic("descanso")} ${esc(item.svc.replace(/^🏖️\s*/, ""))}` : esc(item.svc || "")}${(item.addons || []).length ? " + " + (item.addons || []).map((addon) => esc(addon[0])).join(" + ") : ""}</div></div><button class="xbtn" data-act="selClose" aria-label="Cerrar">✕</button></div>
   <div class="chips" style="justify-content:flex-start;margin-top:8px"><span class="chip gray">${origin}</span>${staffChip(item)}${outOfHours(item) ? `<span class="chip warnc">${ic("horarios")} Fuera de horario</span>` : ""}${item.cliente && item.type !== "block" && item.type !== "walk" ? relBadge(item.cliente) : ""}${item.type === "local" && item.status === "confirmed" ? '<span class="chip ok">✓ Confirmado</span>' : ""}${item.pay === "cash" ? `<span class="chip">${ic("efectivo")} Resto en efectivo</span>` : item.pay === "reward" ? `<span class="chip ok">${ic("premio")} Premio de sellos (gratis)</span>` : ""}${item.late ? `<span class="chip">${ic("horarios")} Llega ${item.late} min tarde</span>` : ""}${item.disc ? `<span class="chip ok">Happy hour −${item.disc}%</span>` : ""}</div>
   ${intakeDetail(item)}
   ${chargeLine(item)}${reassignBox(item, isBooking)}
   ${stats && item.type !== "block" && item.type !== "walk" ? `<p class="note" style="text-align:left;margin:8px 0 0">Historial: ${stats.v} turno${stats.v === 1 ? "" : "s"} · ${stats.n} falta${stats.n === 1 ? "" : "s"}</p>` : ""}
   ${item.cliente && store.CLIENTS[item.cliente] && item.type !== "block" && item.type !== "walk" ? `<button class="lnk" style="font-size:13px;margin-top:6px" data-cli="${esc(item.cliente)}">Ver cliente →</button>` : ""}
   ${item.price ? `<div class="sum" style="margin-top:10px"><div><span>Precio</span><span>${money(item.price)}</span></div><div><span>Seña pagada (Mercado Pago)</span><span>${money(item.paid || 0)}</span></div>${item.price > (item.paid || 0) ? `<div class="tot"><span>A cobrar en el local${item.pay === "cash" ? " (efectivo)" : item.src === "app" ? " (Mercado Pago)" : ""}</span><span>${money(item.price - (item.paid || 0))}</span></div>` : ""}</div>` : ""}
   ${isBooking && item.status === "confirmed" && item.type !== "block" ? (S.bAsk === item.id ? `<div class="bacts"><span class="hint">¿Cancelar? Se le devuelve todo al cliente.</span><button class="btn btn-ghost" data-act="bCancelNo">No</button><button class="btn btn-bad" data-act="bCancelYes" data-id="${item.id}">Sí, cancelar</button></div>` : canMark(item)
          ? `<div class="bacts" style="margin-top:12px"><button class="btn btn-ok" data-act="bDone" data-id="${item.id}">✓ Asistió</button><button class="btn btn-ghost" data-act="bNoShow" data-id="${item.id}">No vino</button><button class="btn btn-ghost" data-act="bCancel" data-id="${item.id}">Cancelar</button></div>`
          : `<p class="note mark-later">${item.hold ? "Está esperando el pago de la seña: «Asistió» y «No vino» aparecen cuando se confirma." : "«Asistió» y «No vino» se marcan desde 12 horas antes del turno."}</p><div class="bacts" style="margin-top:8px"><button class="btn btn-ghost" data-act="bCancel" data-id="${item.id}">Cancelar</button></div>`) : isBooking && item.type === "block" ? `<div class="bacts" style="margin-top:12px"><button class="btn btn-ghost" data-act="bUnblock" data-id="${item.id}">Desbloquear</button></div>` : item.status === "done" ? `<p class="note" style="text-align:left;margin-top:10px">${ic("ok")} Atendido</p>` + (isBooking ? doneActions(item, cajaClosed(item) ? "" : doneRest(item)) : "") : item.status === "noshow" ? '<p class="note" style="text-align:left;margin-top:10px">✕ No vino</p>' : ""}
  </div>`;
}
// agendar a mano un turno para un cliente que escribió o llamó (sin comisión)
function vManualForm(day) {
  const prov = pr(ME());
  if (!prov.svcs.length) {
    return '<div class="panel"><p class="note">Cargá tus servicios en Perfil para poder agendar.</p></div>';
  }
  const svcIndex = Math.min(S.manSvc || 0, prov.svcs.length - 1);
  const dur = prov.svcs[svcIndex][1];
  // F1 · D68 (14): con equipo se elige quién lo atiende (de los que hacen ese servicio); arranca con el de la Agenda
  const staff = manualStaff(prov.svcs[svcIndex]);
  const team = hasTeam(ME());
  // 10/11: en un feriado cerrado el profesional puede agendar igual (lo decide él); se le recuerda que es feriado
  const free = team && staff == null ? [] : slotsFor(ME(), day, dur, undefined, false, true, staff).list.filter((slot) => slot.free);
  const crew = team ? whoDoes(ME(), skey(prov.svcs[svcIndex])) : [];
  const staffField = team
    ? `<div class="f"><label for="mst">Lo atiende</label>${crew.length ? `<select id="mst">${crew.map((st) => `<option value="${st.id}" ${st.id == staff ? "selected" : ""}>${esc(st.name)}</option>`).join("")}</select>` : '<p class="note" style="text-align:left;margin:0">Nadie del equipo hace este servicio. Elegí quién lo hace en Perfil → Equipo.</p>'}</div>`
    : "";
  const holidayNote = holidayClosed(ME(), day) ? `<p class="note" style="text-align:left;margin:-4px 0 10px">${ic("agenda")} Es feriado y tu agenda está cerrada para las reservas por la app. Podés agendar igual.</p>` : "";
  // 4/11 · Bloque 4: el día se elige acá (hoy o cualquiera de los 31 de la agenda), no solo el que se está mirando
  const last = dkey(addDays(30));
  return `<form class="panel" id="fManual" novalidate><p class="lbl">Agendar turno · ${esc(dayLabel(day))}</p>
   <p class="note" style="text-align:left;margin:-4px 0 10px">Para clientes que te escriben o te llaman. No paga comisión. Si el cliente tiene la app, le llegan los avisos ahí.</p>${holidayNote}
   <div class="f"><label for="mday">Día</label><input id="mday" type="date" min="${TODAY()}" max="${last}" value="${day}"></div>
   <div class="f"><label for="msv">Servicio</label><select id="msv">${prov.svcs.map((svc, index) => `<option value="${index}" ${index === svcIndex ? "selected" : ""}>${esc(svc[0])} · ${svc[1]} min</option>`).join("")}</select></div>
   ${staffField}
   <div class="f"><label for="mhr">Horario libre</label>${free.length ? `<select id="mhr">${free.map((slot) => `<option>${slot.time}</option>`).join("")}</select>` : `<p class="note" style="text-align:left;margin:0">${team && staff != null ? `${esc(staffName(ME(), staff))} no tiene horarios libres este día.` : "No quedan horarios libres este día."}</p>`}</div>
   <div class="opts" style="grid-template-columns:repeat(2,minmax(0,1fr))"><div class="f"><label for="mcl">Cliente *</label><input id="mcl" autocomplete="off" placeholder="Nombre" value="${esc(S.manName || "")}"></div><div class="f"><label for="mtel">Celular</label><input id="mtel" inputmode="tel" autocomplete="off" placeholder="Opcional" value="${esc(S.manTel || "")}"></div></div>
   <div class="err" id="merr"></div>
   <div style="display:grid;grid-template-columns:1fr 2fr;gap:8px"><button type="button" class="btn btn-ghost" data-act="manClose">Cancelar</button><button class="btn btn-pri" type="submit" ${free.length ? "" : "disabled"}>Agendar</button></div></form>`;
}
// quién atiende el turno a mano: lo elegido en el formulario, si no lo de la Agenda, si no el primero que hace el
// servicio (nunca alguien inactivo: whoDoes son los activos). Sin equipo, el único activo
export function manualStaff(svc) {
  if (!hasTeam(ME())) {
    return soleStaff(ME());
  }
  const crew = svc ? whoDoes(ME(), skey(svc)) : staffActive(ME());
  const pick = [S.manStaff, S.astaff].find((id) => id != null && crew.some((st) => st.id == id));
  return pick != null ? +pick : crew.length ? crew[0].id : null;
}
function vBlockForm(day) {
  // F1: con equipo, el bloqueo es de todo el negocio o de una persona
  const pick = activeId(ME(), S.bkStaff !== undefined && S.bkStaff !== null ? S.bkStaff : S.astaff);
  const staffField = hasTeam(ME())
    ? `<div class="f"><label for="bkst">Para</label><select id="bkst"><option value="">Todo el negocio</option>${staffActive(ME())
        .map((st) => `<option value="${st.id}" ${st.id == pick ? "selected" : ""}>${esc(st.name)}</option>`)
        .join("")}</select></div>`
    : "";
  return `<form class="panel" id="fBlock" novalidate><p class="lbl">Bloquear horario · ${esc(dayLabel(day))}</p>${staffField}
   <div class="opts" style="grid-template-columns:repeat(2,minmax(0,1fr))"><div class="f"><label for="bkf">Desde</label><input id="bkf" type="time" value="13:00"></div><div class="f"><label for="bkt">Hasta</label><input id="bkt" type="time" value="14:00"></div></div>
   <div class="err" id="bkerr"></div>
   <div style="display:grid;grid-template-columns:1fr 2fr;gap:8px"><button type="button" class="btn btn-ghost" data-act="blockClose">Cancelar</button><button class="btn btn-pri" type="submit">Bloquear</button></div></form>`;
}
