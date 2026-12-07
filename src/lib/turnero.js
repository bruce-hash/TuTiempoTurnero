import { LIVE } from "../config.js";
import { esc } from "./dom.js";
import { NOW, TODAY, addDays, dayLabel, dkey, fromMin, toMin } from "./fechas.js";
import { noticeOk } from "./aviso-minimo.js";
import { ME, pr } from "./prestadores.js";
import { closedHolidayOn } from "./feriados.js";
import { S } from "../state.js";
import { store } from "../store.js";
import { notif } from "../ui/toast.js";
import { ic } from "./iconos.js";
import { hasTeam, inLane, laneOf, soleStaff, staffActive, staffCfg } from "./equipo.js";

// Franja horaria de un turno de atención (mañana o tarde).
export const R = (enabled, start, end) => ({
  on: enabled,
  from: start,
  to: end,
});
const dayCfg = (enabled, morning, afternoon) => ({
  on: enabled,
  m: morning,
  t: afternoon,
});
// Clave estable de un servicio: su id (en vivo) o su nombre (en la demo).
export function skey(svc) {
  if (svc) {
    return svc[4] || svc[0];
  } else {
    return "";
  }
}
// Configuración de agenda de un prestador cuando todavía no se cargó la suya (en vivo la trae la base).
export const defCfg = () => ({
  on: true,
  cash: true,
  guests: true,
  stamps: {
    on: !LIVE,
    goals: {},
  },
  days: {
    0: dayCfg(false, R(true, "09:00", "13:00"), R(false, "15:00", "21:00")),
    1: dayCfg(true, R(true, "09:00", "12:00"), R(true, "15:00", "21:00")),
    2: dayCfg(true, R(true, "09:00", "12:00"), R(true, "15:00", "21:00")),
    3: dayCfg(true, R(true, "09:00", "12:00"), R(true, "15:00", "21:00")),
    4: dayCfg(true, R(true, "09:00", "12:00"), R(true, "15:00", "21:00")),
    5: dayCfg(true, R(true, "09:00", "12:00"), R(true, "15:00", "21:00")),
    6: dayCfg(true, R(true, "09:00", "13:00"), R(false, "15:00", "21:00")),
  },
  step: 30,
  ahead: 31,
  notice: 60,
  pay: "sena",
  pct: 50,
  term: "instant",
  buffer: 0,
  happy: {
    on: true,
    pct: 20,
    days: [1, 2, 3, 4],
    from: "09:00",
    to: "12:00",
  },
  strict: false,
});
// Franjas de atención de un día de la semana, en minutos desde las 0 h, de la más temprana a la más tarde.
export function ranges(conf, dow) {
  const day = conf.days[dow];
  if (!day || !day.on) {
    return [];
  } else {
    return [day.m, day.t]
      .filter((shift) => shift && shift.on && shift.from && shift.to && toMin(shift.to) > toMin(shift.from))
      .map((shift) => [toMin(shift.from), toMin(shift.to)])
      .sort((left, right) => left[0] - right[0]);
  }
}
export const rangesTxt = (list) => list.map(([from, to]) => fromMin(from) + "–" + fromMin(to)).join(" y ");
store.CFGS = {};
store.BOOK = [];
store.WAIT = [];
store.BID = 1;
store.CLIENTS = {};
store.SID = 1;
// Configuración de agenda de cada prestador, creada la primera vez que se pide (en la demo, con valores de ejemplo).
export const cfg = (pid) =>
  (store.CFGS[pid] ||= (() => {
    const conf = defCfg();
    if (+pid != 7 && +pid != 21) {
      conf.happy.on = false;
    }
    if (!LIVE && pr(pid)) {
      pr(pid).svcs.forEach((svc) => {
        if (+pid != 7 || svc[0] !== "Arreglo de barba") {
          conf.stamps.goals[skey(svc)] = +pid == 21 ? 20 : 15;
        }
      });
    }
    if (+pid == 21) {
      conf.happy = {
        on: true,
        pct: 15,
        days: [2, 3],
        from: "09:00",
        to: "12:00",
      };
    }
    return conf;
  })());
export const cli = (name) =>
  (store.CLIENTS[name] ||= {
    v: 0,
    n: 0,
    last: null,
    spend: 0,
    tel: "",
    notes: "",
    bday: "",
  });
export const uname = () =>
  S.user ? (S.user.name.split(" ")[0] + " " + (S.user.name.split(" ")[1] || "").charAt(0) + ".").trim() : "";
export const isDayBlock = (booking) => booking.type === "block" && String(booking.svc || "").startsWith("🏖️");
// lo que ocupa un horario: como en la base (bookings_no_overlap), ni los cancelados ni los vencidos. 16/11: «Mis turnos» trae
// también los vencidos del cliente (un pago que no se completó), y ese horario le quedaba tapado solo a él
export const busy = (pid, date) =>
  store.BOOK.filter((booking) => booking.pid == pid && booking.date === date && booking.status !== "cancelled" && booking.status !== "expired");
// F1 · Empleados (3b-2): lo que ocupa el carril de un integrante (sus turnos, sus bloqueos y los de todo el local)
export const busyLane = (pid, date, sid) => busy(pid, date).filter((booking) => inLane(pid, booking, sid));
export function overlaps(a1, a2, b1, b2) {
  return a1 < b2 && b1 < a2;
}
export function happyAt(pid, date, min) {
  const happy = cfg(pid).happy;
  if (!happy.on) {
    return 0;
  }
  const dow = /* @__PURE__ */ new Date(date + "T12:00:00").getDay();
  if (happy.days.includes(dow) && min >= toMin(happy.from) && min < toMin(happy.to)) {
    return happy.pct;
  } else {
    return 0;
  }
}
// 10/11 · Feriados cerrados por defecto (D39): ¿ese día es un feriado cerrado para el prestador? La misma regla que
// holiday_closed en la base. El profesional usa su lista (Horarios → Próximos feriados, con lo que eligió); en vivo, el
// perfil público trae las fechas cerradas (provider_closed_days); en la demo, los otros prestadores no abren ninguno.
export function holidayClosed(pid, date) {
  const today = TODAY();
  if (LIVE ? S.me && pid == S.me && store.HOLIDAYS : pid == ME()) {
    return closedHolidayOn(store.HOLIDAYS, date, today);
  }
  if (!LIVE) {
    return date >= today && (store.HOLIDAYS || []).some((h) => h.day === date);
  }
  return date >= today && ((store.CFGS[pid] || {}).closedDays || []).includes(date);
}
// Horarios de un día para un servicio de `dur` minutos: libres u ocupados (contando el descanso entre turnos) y con
// el descuento de happy hour. Si el día está cerrado, devuelve el motivo. ownAgenda: el profesional agenda a mano (un
// feriado cerrado no le impide cargar un turno: lo decide él).
// staff (F1): el integrante (su horario y su carril, como staff_slot_starts en la base). Una lista de integrantes es
// «Cualquiera»: un horario está libre si alguno lo tiene libre (como staff_candidates). Sin decir nada (undefined), el
// único activo o, con equipo, cualquiera de los activos; null, todo el negocio junto.
export function slotsFor(pid, date, dur, ignoreId, anyDate, ownAgenda, staff) {
  if (staff === undefined && hasTeam(pid)) {
    staff = staffActive(pid).map((st) => st.id);
  }
  if (Array.isArray(staff)) {
    return slotsAny(pid, date, dur, ignoreId, anyDate, ownAgenda, staff);
  }
  const sid = staff != null ? staff : staff === null ? null : soleStaff(pid);
  const conf = sid != null ? staffCfg(pid, sid) : cfg(pid);
  const dow = /* @__PURE__ */ new Date(date + "T12:00:00").getDay();
  if (!conf.on) {
    return {
      closed: true,
      reason: "El profesional no tiene turnos online activos",
      list: [],
    };
  }
  const shifts = ranges(conf, dow);
  if (!shifts.length) {
    return {
      closed: true,
      reason: "Cerrado",
      list: [],
    };
  }
  // vacaciones del local, o del integrante (sin integrante, solo las del local cierran el día)
  if (busyLane(pid, date, sid).some((booking) => (isDayBlock(booking) || booking.dayBlock) && (sid != null || laneOf(pid, booking) == null))) {
    return {
      closed: true,
      reason: "El profesional no atiende este día",
      list: [],
    };
  }
  if (!anyDate && date > dkey(addDays(conf.ahead - 1))) {
    return {
      closed: true,
      reason: "Todavía no abrió la agenda",
      list: [],
    };
  }
  if (!ownAgenda && holidayClosed(pid, date)) {
    return {
      closed: true,
      holiday: true,
      reason: "Es feriado: el profesional no atiende este día",
      list: [],
    };
  }
  const now = NOW();
  const nowMin = now.getHours() * 60 + now.getMinutes();
  const taken = busyLane(pid, date, sid).filter((booking) => booking.id !== ignoreId);
  // D31 (V3): los horarios empiezan en la apertura y se suceden cada "duración del servicio". Si un turno ya tomado (o
  // un bloqueo) corta la secuencia, vuelve a arrancar donde termina ese turno. La misma cuenta que slot_starts en la base.
  // Los turnos tomados se muestran como ocupados, a su hora. C39: sin descanso entre turnos.
  const list = [];
  const shown = new Set();
  const endOf = (booking) => toMin(booking.time) + booking.dur + (booking.busy ? 0 : booking.buf || 0);
  for (const [from, to] of shifts) {
    let start = from;
    while (start + dur <= to) {
      const clash = taken.filter((booking) => overlaps(start, start + dur, toMin(booking.time), endOf(booking)));
      if (clash.length) {
        clash.forEach((booking) => {
          if (!shown.has(booking.time) && toMin(booking.time) >= from && toMin(booking.time) < to) {
            shown.add(booking.time);
            list.push({ time: booking.time, free: false, disc: happyAt(pid, date, toMin(booking.time)) });
          }
        });
        start = Math.max(start + 1, ...clash.map(endOf));
        continue;
      }
      // el cliente: aviso mínimo como la base (noticeOk). El profesional que agenda a mano: lo de hoy que ya pasó o
      // empieza dentro del aviso queda afuera, como siempre (la base no le pide aviso)
      if (ownAgenda ? !(date === TODAY() && start <= nowMin + conf.notice) : noticeOk(date, fromMin(start), conf.notice, now)) {
        list.push({
          time: fromMin(start),
          free: true,
          disc: happyAt(pid, date, start),
        });
      }
      start += dur;
    }
  }
  list.sort((a, b) => toMin(a.time) - toMin(b.time));
  return {
    closed: false,
    list: list,
  };
}
// «Cualquiera» (una lista de integrantes): la unión de los horarios de cada uno. Cerrado solo si lo está para todos
function slotsAny(pid, date, dur, ignoreId, anyDate, ownAgenda, crew) {
  if (!crew.length) {
    return { closed: true, reason: "Nadie del equipo hace este servicio", list: [] };
  }
  const each = crew.map((sid) => slotsFor(pid, date, dur, ignoreId, anyDate, ownAgenda, sid));
  const open = each.filter((res) => !res.closed);
  if (!open.length) {
    return each[0];
  }
  const byTime = new Map();
  open.forEach((res) =>
    res.list.forEach((slot) => {
      const have = byTime.get(slot.time);
      if (!have || (slot.free && !have.free)) {
        byTime.set(slot.time, slot);
      }
    }),
  );
  return { closed: false, list: [...byTime.values()].sort((a, b) => toMin(a.time) - toMin(b.time)) };
}
export const freeCount = (pid, date, dur, ignoreId, staff) => slotsFor(pid, date, dur, ignoreId, false, false, staff).list.filter((slot) => slot.free).length;
export function nextFree(pid, dur, ig, staff) {
  const conf = cfg(pid);
  for (let day = 0; day < conf.ahead; day++) {
    const date = dkey(addDays(day));
    const slot = slotsFor(pid, date, dur, ig, false, false, staff).list.find((item) => item.free);
    if (slot) {
      return {
        date: date,
        time: slot.time,
        disc: slot.disc,
      };
    }
  }
  return null;
}
export const priceAt = (pid, price, date, time) => Math.round(price * (1 - happyAt(pid, date, toMin(time)) / 100));
export function seriesDates(date, weeks, count) {
  const dates = [];
  for (let rep = 1; rep <= count; rep++) {
    dates.push(dkey(addDays(weeks * 7 * rep, date)));
  }
  return dates;
}
// Se liberó un horario: saca de la lista de espera a los de ese día (sin aviso a nadie, AUD-DA-13).
export function freed(booking) {
  const waiting = store.WAIT.filter((entry) => entry.pid == booking.pid && entry.date === booking.date);
  if (waiting.length) {
    store.WAIT = store.WAIT.filter((entry) => entry.pid != booking.pid || entry.date !== booking.date);
    notif(
      `<span class="mp" style="background:var(--ok)">${ic("campana")}</span><div><b>Se liberó un turno</b><br><span class="hint">${esc(pr(booking.pid).name)} · ${esc(dayLabel(booking.date))} ${booking.time}. El horario vuelve a estar disponible.</span></div>`,
    );
  }
  return waiting.length;
}

// 10/11 · punto 7: «Asistió» y «No vino» se marcan desde 12 h antes del turno (la base, mark_booking, rechaza antes con
// too_early) y con la seña ya pagada (un turno en espera de pago no está confirmado todavía)
export const canMark = (item) => !item.hold && new Date(item.date + "T" + item.time + ":00") - NOW() <= 12 * 3600e3;
