// F1 · Empleados (D50, D55, D68): los integrantes de cada negocio, en store.STAFF[pid].
// Cada integrante: { id, name, def (el titular: la dueña o el dueño), on (activo; false = «no atiendo» o dado de baja),
// own (horario propio), sort, svcs (claves de los servicios que hace: skey), days (su horario, como cfg().days, o null
// si usa el del negocio) }.
// En vivo: el perfil público trae los activos (get_provider → staff, sin el titular marcado) y el panel, todos los del
// negocio (provider_staff, service_staff, staff_hours). En la demo, cada negocio arranca con su titular.
// Con un solo integrante activo nada cambia para nadie: ni el cliente ni la dueña ven el equipo.
import { LIVE } from "../config.js";
import { pr } from "./prestadores.js";
import { R, cfg, skey } from "./turnero.js";
import { store } from "../store.js";
import { S } from "../state.js";

store.STAFF = store.STAFF || {};

// el titular de la demo: el nombre del negocio, todos los servicios y el horario del negocio (como la migración)
function demoTitular(pid) {
  const prov = pr(pid);
  return {
    id: +pid * 100 + 1,
    name: prov ? prov.name : "Titular",
    def: true,
    on: true,
    own: false,
    sort: 0,
    svcs: prov ? prov.svcs.map(skey) : [],
    days: null,
  };
}
// todos los integrantes del negocio (también los inactivos, si el panel los cargó), en el orden del equipo
export function staffAll(pid) {
  if (!store.STAFF[pid] && !LIVE && pr(pid)) {
    store.STAFF[pid] = [demoTitular(pid)];
  }
  // demo: un servicio nuevo lo hacen todos los que atienden (en vivo lo hace la base, services_default_staff)
  if (!LIVE && store.STAFF[pid] && pr(pid)) {
    const list = store.STAFF[pid];
    pr(pid).svcs.map(skey).forEach((key) => {
      if (!list.some((st) => st.svcs.includes(key))) {
        list.filter((st) => st.on).forEach((st) => st.svcs.push(key));
      }
    });
  }
  return (store.STAFF[pid] || []).slice().sort((a, b) => a.sort - b.sort || a.id - b.id);
}
export const staffActive = (pid) => staffAll(pid).filter((st) => st.on);
// ¿el negocio tiene equipo? (dos o más integrantes activos): recién ahí se ve el equipo en la Agenda, en la reserva…
export const hasTeam = (pid) => staffActive(pid).length > 1;
export const staffById = (pid, id) => staffAll(pid).find((st) => st.id == id) || null;
export const staffName = (pid, id) => (staffById(pid, id) || {}).name || "";
export const titular = (pid) => staffAll(pid).find((st) => st.def) || null;
// los integrantes activos que hacen un servicio (por su clave)
export const whoDoes = (pid, key) => staffActive(pid).filter((st) => st.svcs.includes(key));
// el horario de un integrante como una configuración de agenda: la del negocio con sus días si tiene horario propio
export function staffCfg(pid, id) {
  const conf = cfg(pid);
  const st = staffById(pid, id);
  return st && st.own && st.days ? Object.assign({}, conf, { days: st.days }) : conf;
}
// filas de horario (dow, shift 1 mañana / 2 tarde, opens, closes) → días como cfg().days
export function daysFromRows(rows) {
  const days = {};
  for (let dow = 0; dow < 7; dow++) {
    const mine = (rows || []).filter((row) => row.dow === dow);
    const morning = mine.find((row) => row.shift === 1);
    const afternoon = mine.find((row) => row.shift === 2);
    const hhmm = (value) => String(value).slice(0, 5);
    days[dow] = {
      on: !!morning || !!afternoon,
      m: morning ? R(true, hhmm(morning.opens), hhmm(morning.closes)) : R(false, "09:00", "12:00"),
      t: afternoon ? R(true, hhmm(afternoon.opens), hhmm(afternoon.closes)) : R(false, "15:00", "21:00"),
    };
  }
  return days;
}
// al revés, para staff_hours_save: [{dow, shift, opens, closes}]
export function daysToRows(days) {
  const rows = [];
  for (let dow = 0; dow < 7; dow++) {
    const day = days[dow];
    if (day && day.on) {
      [
        ["m", 1],
        ["t", 2],
      ].forEach(([part, shift]) => {
        if (day[part] && day[part].on) {
          rows.push({ dow, shift, opens: day[part].from, closes: day[part].to });
        }
      });
    }
  }
  return rows;
}
// una copia de los días (para editar sin tocar lo guardado)
export const copyDays = (days) => JSON.parse(JSON.stringify(days));

// ---------- De la base ----------
// perfil público (get_provider → staff): solo los activos; el titular no viene marcado (el primero del orden lo es casi
// siempre, pero nada depende de eso del lado del cliente)
export function staffFromProvider(pid, rows) {
  // el panel del negocio ya tiene la lista completa (con el titular y los inactivos): el perfil público no la pisa
  if (store.STAFF_PANEL == pid) {
    return;
  }
  const keep = (store.STAFF[pid] || []).filter((st) => !st.on);
  store.STAFF[pid] = (rows || [])
    .map((row) => ({
      id: row.id,
      name: row.name,
      def: false,
      on: true,
      own: !!row.own_hours,
      sort: row.sort || 0,
      svcs: row.services || [],
      days: row.own_hours ? daysFromRows(row.hours) : null,
    }))
    .concat(keep);
}
// panel: todos los integrantes del negocio, con sus servicios y su horario propio
export function staffFromTables(pid, staff, links, hours) {
  store.STAFF_PANEL = pid;
  store.STAFF[pid] = (staff || []).map((row) => ({
    id: row.id,
    name: row.name,
    def: !!row.is_default,
    on: !!row.active,
    own: !!row.own_hours,
    sort: row.sort || 0,
    svcs: (links || []).filter((link) => link.staff_id === row.id).map((link) => link.service_id),
    days: row.own_hours ? daysFromRows((hours || []).filter((h) => h.staff_id === row.id)) : null,
  }));
}

// ---------- Validaciones de la app (la base valida igual) ----------
// el nombre como lo carga la dueña: sin <> ni controles, sin espacios de más, de 1 a 40 letras (staff_clean_name)
export const cleanName = (name) =>
  String(name || "")
    .replace(/[\u0000-\u001f\u007f<>]/g, "")
    .trim()
    .replace(/\s+/g, " ")
    .slice(0, 40);
// error del nombre de un integrante (id: el que se edita, o null si es nuevo), o ""
export function nameError(pid, name, id) {
  const clean = cleanName(name);
  if (!clean) {
    return "Escribí el nombre.";
  }
  const lower = clean.toLowerCase();
  if (staffActive(pid).some((st) => st.id != id && st.name.trim().toLowerCase() === lower)) {
    return "Ya hay alguien del equipo con ese nombre. Agregale la inicial del apellido.";
  }
  return "";
}
export const STAFF_MAX = 20;

// ---------- Carriles (3b-2): cada integrante tiene su agenda; un bloqueo sin integrante es de todo el local ----------
// el integrante de un turno o bloqueo: el suyo; un bloqueo sin integrante es del local (null); un turno de la demo que
// no lo dice es del titular (en vivo todo turno lo trae: bookings_staff_required)
export function laneOf(pid, item) {
  if (item.staff != null) {
    return item.staff;
  }
  if (item.type === "block" || item.busy) {
    return null;
  }
  const tit = titular(pid);
  return tit ? tit.id : null;
}
// ¿ocupa el carril de ese integrante? (sus turnos, sus bloqueos y los del local). Sin integrante, todo
export const inLane = (pid, item, sid) => sid == null || laneOf(pid, item) == null || laneOf(pid, item) == sid;
// el único integrante activo (un negocio sin equipo), o null
export function soleStaff(pid) {
  const list = staffActive(pid);
  return list.length === 1 ? list[0].id : null;
}
// el integrante activo con ese id, o null (lo elegido en la Agenda puede haberse dado de baja)
export const activeId = (pid, id) => (id != null && staffActive(pid).some((st) => st.id == id) ? +id : null);

// ---------- «¿Con quién?» (3b-3): lo que eligió el cliente para el servicio elegido ----------
// S.staffPick = { pid, id } (id null: «Cualquiera»). Devuelve lo que se le pasa a slotsFor: el elegido (si sigue
// activo y hace ese servicio), si no los que hacen ese servicio (Cualquiera). Sin equipo, undefined (lo de siempre).
export function conQuien(prov, svc) {
  if (!prov || !hasTeam(prov.id)) {
    return undefined;
  }
  const service = svc || prov.svcs[S.svc];
  const crew = service ? whoDoes(prov.id, skey(service)).map((st) => st.id) : staffActive(prov.id).map((st) => st.id);
  const pick = S.staffPick && S.staffPick.pid == prov.id ? S.staffPick.id : null;
  return pick != null && crew.includes(+pick) ? +pick : crew;
}
// el integrante elegido (un número) o null si es «Cualquiera»
export const pickedStaff = (prov, svc) => {
  const arg = conQuien(prov, svc);
  return typeof arg == "number" ? arg : null;
};
