import { registerChange, registerClick, registerSubmit } from "./registro.js";
import { api } from "../api/index.js";
import { LIVE } from "../config.js";
import { money } from "../lib/dinero.js";
import { $ } from "../lib/dom.js";
import { TODAY, addDays, dayLabel, dkey, toMin } from "../lib/fechas.js";
import { ME, pr } from "../lib/prestadores.js";
import { busy, canMark, cfg, cli, freed, overlaps, ranges, slotsFor } from "../lib/turnero.js";
import { hasTeam, inLane, laneOf, staffCfg, staffName } from "../lib/equipo.js";
import { canReassign, manualStaff, reassignTo } from "../views/prestador/agenda.js";
import { errMsg } from "../lib/errores.js";
import { S } from "../state.js";
import { store } from "../store.js";
import { render } from "../ui/render.js";
import { cliStamps, setCliStamps, stampGoal } from "../ui/sellos.js";
import { toast } from "../ui/toast.js";
import { pushCancel } from "../views/prestador/bloqueo-dias.js";
import { feeOf } from "../views/prestador/finanzas.js";
import { pushNotice } from "../views/prestador/mensajes.js";
import { sendOffer } from "./ofrecer.js";

registerClick("selClose", (ev, el, act) => {
  S.sel = null;
  S.bAsk = null;
  S.undoAsk = null;
  render();
});
// “Ofrecer” un hueco libre: a cada seguidor le llega un aviso en la app y un push para reservarlo (4/11; antes se
// guardaba como publicación y no le llegaba a nadie)
registerClick("offerGap", (ev, el, act) => {
  const [day, from] = el.dataset.g.split("|");
  el.disabled = true;
  sendOffer(day, from, el.dataset.z, null, null, el.dataset.st ? +el.dataset.st : null).then((done) => {
    if (!done) {
      el.disabled = false;
    }
  });
});
// el cliente vino: suma la visita y, si el servicio da sellos y reservó por la app, un sello
registerClick("bDone", (ev, el, act) => {
  const booking = store.BOOK.find((item) => item.id === +el.dataset.id);
  if (!booking || booking.status !== "confirmed") {
    return;
  }
  if (!canMark(booking)) {
    toast(errMsg({ message: booking.hold ? "bad_state" : "too_early" }));
    return;
  }
  booking.status = "done";
  api.m.markBooking(booking, "done");
  cli(booking.cliente).v++;
  cli(booking.cliente).last = 0;
  const svc = pr(ME()).svcs.find((row) => row[0] === booking.svc);
  const goal = stampGoal(ME(), svc);
  let stampMsg = "";
  if (
    goal &&
    booking.src === "app" &&
    booking.pay !== "reward" &&
    (!LIVE || (store.CLIENTS[booking.cliente] && store.CLIENTS[booking.cliente].user))
  ) {
    const have = cliStamps(booking.cliente, svc) + 1;
    setCliStamps(booking.cliente, svc, have);
    booking.stamped = true;
    stampMsg = ` Sumó un sello en ${svc[0]} (${Math.min(have, goal)}/${goal})${have >= goal ? ": ¡ya tiene su premio!" : "."}`;
  }
  if (booking.mine) {
    pushNotice(ME(), "rev", booking, booking.stamped ? ` Sumaste 1 sello en tu tarjeta de ${booking.svc}.` : "");
  }
  if (booking.date === TODAY()) {
    S.jobsToday++;
    S.earnToday += booking.price - (booking.src === "app" ? feeOf(booking) : 0);
  }
  toast(
    `${booking.cliente} asistió. ${booking.price > booking.paid ? "Cobrale " + money(booking.price - booking.paid) + " en el local." : ""}${stampMsg}`,
  );
  render();
});
registerClick("bNoShow", (ev, el, act) => {
  const booking = store.BOOK.find((item) => item.id === +el.dataset.id);
  if (!booking || booking.status !== "confirmed") {
    return;
  }
  if (!canMark(booking)) {
    toast(errMsg({ message: booking.hold ? "bad_state" : "too_early" }));
    return;
  }
  booking.status = "noshow";
  api.m.markBooking(booking, "noshow");
  cli(booking.cliente).n++;
  toast(
    booking.paid ? `Marcado como ausente. Te quedás con la seña de ${money(booking.paid)}.` : "Marcado como ausente.",
  );
  render();
});
registerClick("bCancel", (ev, el, act) => {
  S.bAsk = +el.dataset.id;
  render();
});
registerClick("bCancelNo", (ev, el, act) => {
  S.bAsk = null;
  render();
});
// el prestador cancela un turno: al cliente se le devuelve todo (seña y comisión) y los sellos canjeados;
// el horario vuelve a estar libre (a la lista de espera no le llega ningún aviso, AUD-DA-13)
registerClick("bCancelYes", (ev, el, act) => {
  const booking = store.BOOK.find((item) => item.id === +el.dataset.id);
  booking.status = "cancelled";
  booking.byProv = true;
  if (booking.mine) {
    pushCancel(booking);
  }
  api.m.cancelProvider(booking);
  if (booking.pay === "reward" && !booking.stampBack) {
    booking.stampBack = true;
    const svc = pr(ME()).svcs.find((row) => row[0] === booking.svc);
    if (svc) {
      setCliStamps(booking.cliente, svc, cliStamps(booking.cliente, svc) + (booking.rwGoal || stampGoal(ME(), svc)));
    }
  }
  booking.refund = (booking.paid || 0) + (booking.fee || 0) + (booking.mpFee || 0);
  S.bAsk = null;
  const notified = freed(booking);
  toast(
    `Turno cancelado. ${booking.paid ? "Le devolvemos " + money(booking.refund) + " al cliente (todo lo que pagó). " : ""}${notified ? notified + " persona" + (notified > 1 ? "s estaban" : " estaba") + " en lista de espera para ese día." : ""}`,
  );
  render();
});
registerClick("bUnblock", (ev, el, act) => {
  const block = store.BOOK.find((item) => item.id === +el.dataset.id);
  store.BOOK = store.BOOK.filter((item) => item.id !== +el.dataset.id);
  if (block) {
    api.m.delBooking(block);
  }
  toast("Horario desbloqueado");
  render();
});
registerClick("manOpen", (ev, el, act) => {
  S.manOpen = true;
  S.blockOpen = false;
  S.manSvc = 0;
  S.manStaff = null;
  render();
});
// F1 (3b-2): la Agenda de todos o de un integrante
registerClick("aStaff", (ev, el, act) => {
  S.astaff = el.dataset.id ? +el.dataset.id : null;
  S.manStaff = null;
  S.bkStaff = null;
  S.sel = null;
  render();
});
// quién atiende el turno a mano: cambia los horarios libres (lo escrito queda)
registerChange("mst", (ev) => {
  S.manStaff = +ev.target.value;
  S.manName = ($("#mcl") || {}).value || "";
  S.manTel = ($("#mtel") || {}).value || "";
  render();
});
registerChange("bkst", (ev) => {
  S.bkStaff = ev.target.value ? +ev.target.value : "";
});
// «Pasárselo a otra persona del equipo» (D68 (5) y (6))
registerClick("reasOpen", (ev, el, act) => {
  S.reasOpen = +el.dataset.id;
  render();
});
registerClick("reasClose", (ev, el, act) => {
  S.reasOpen = null;
  render();
});
registerClick("bReassign", (ev, el, act) => {
  const booking = store.BOOK.find((item) => item.id === +el.dataset.id);
  const sid = +(($("#rast") || {}).value || 0);
  const showErr = (msg) => {
    const box = $("#raerr");
    if (box) {
      box.textContent = msg;
    }
  };
  if (!booking || !canReassign(booking) || !reassignTo(booking).some((st) => st.id === sid)) {
    return showErr("Ese turno ya no se puede pasar a otra persona.");
  }
  const name = staffName(ME(), sid);
  // lo mismo que controla la base (booking_reassign): dentro de su horario y con ese horario libre en su agenda
  const start = toMin(booking.time);
  const end = start + booking.dur;
  const dow = new Date(booking.date + "T12:00:00").getDay();
  if (!ranges(staffCfg(ME(), sid), dow).some(([from, to]) => start >= from && end <= to)) {
    return showErr(`${name} no trabaja en ese horario.`);
  }
  const clash = busy(ME(), booking.date).some(
    (item) => item.id !== booking.id && inLane(ME(), item, sid) && laneOf(ME(), item) != laneOf(ME(), booking) && overlaps(start, end, toMin(item.time), toMin(item.time) + item.dur),
  );
  if (clash) {
    return showErr(`${name} ya tiene algo en ese horario.`);
  }
  el.disabled = true;
  Promise.resolve(LIVE ? api.m.reassignBooking(booking, sid) : null)
    .then(() => {
      booking.staff = sid;
      S.reasOpen = null;
      toast(`Listo: el turno de ${booking.cliente} ahora es con ${name}.${booking.src === "app" ? " Le avisamos." : ""}`);
      render();
    })
    .catch(() => {
      el.disabled = false; // saved() ya avisó por qué
    });
});
// 4/11 · Bloque 4: agendar a mano otro día (también desde la ficha del cliente): la agenda pasa a ese día y el
// formulario sigue abierto con lo que ya se escribió
registerChange("mday", (ev) => {
  const value = ev.target.value;
  if (!value || value < TODAY() || value > dkey(addDays(30))) {
    ev.target.value = S.aday || TODAY();
    return;
  }
  S.manName = ($("#mcl") || {}).value || "";
  S.manTel = ($("#mtel") || {}).value || "";
  S.manSvc = +(($("#msv") || {}).value || 0);
  if ($("#mst")) {
    S.manStaff = +$("#mst").value;
  }
  S.aday = value;
  render();
  const form = $("#fManual");
  if (form && form.scrollIntoView) {
    form.scrollIntoView({ block: "nearest" });
  }
});
registerClick("manClose", (ev, el, act) => {
  S.manOpen = false;
  render();
});
registerClick("turnosOn", (ev, el, act) => {
  const conf = cfg(ME());
  conf.on = !conf.on;
  api.m.saveSettings(conf);
  toast(conf.on ? "Turnos online activados" : "Turnos online pausados");
  render();
});
registerClick("blockOpen", (ev, el, act) => {
  S.blockOpen = true;
  S.manOpen = false;
  render();
});
registerClick("blockClose", (ev, el, act) => {
  S.blockOpen = false;
  render();
});
registerSubmit("fBlock", (ev) => {
  const day = S.aday || TODAY();
  const from = $("#bkf").value;
  const to = $("#bkt").value;
  if (!from || !to || to <= from) {
    $("#bkerr").textContent = "La hora de fin tiene que ser posterior a la de inicio.";
    return;
  }
  // F1: con equipo, de todo el negocio ("") o de una persona (choca solo con sus turnos)
  const staffSel = $("#bkst");
  const sid = staffSel && staffSel.value ? +staffSel.value : null;
  const clash = busy(ME(), day).filter(
    (item) => item.type !== "block" && inLane(ME(), item, sid) && overlaps(toMin(from), toMin(to), toMin(item.time), toMin(item.time) + item.dur),
  );
  if (clash.length) {
    $("#bkerr").textContent =
      `${sid != null ? `${staffName(ME(), sid)} ya tiene` : "Ya tenés"} ${clash.length} turno${clash.length > 1 ? "s" : ""} en esa franja (${clash.map((item) => item.time).join(", ")}). Cancelalos primero o elegí otro horario.`;
    return;
  }
  {
    const block = {
      id: store.BID++,
      pid: ME(),
      date: day,
      time: from,
      dur: toMin(to) - toMin(from),
      svc: `${from} a ${to} h`,
      cliente: "Horario bloqueado",
      staff: sid,
      type: "block",
      status: "confirmed",
      paid: 0,
      price: 0,
    };
    store.BOOK.push(block);
    api.m.addBooking(block);
  }
  S.blockOpen = false;
  S.bkStaff = null;
  toast(sid != null ? `Horario bloqueado para ${staffName(ME(), sid)}.` : "Horario bloqueado. Nadie puede reservar en esa franja.");
  render();
  return;
});
// turno agendado a mano (sin pago ni comisión); si el cliente no estaba, se suma a la lista
registerSubmit("fManual", (ev) => {
  const day = S.aday || TODAY();
  const prov = pr(ME());
  const svcIndex = +$("#msv").value;
  const svc = prov.svcs[svcIndex];
  const time = ($("#mhr") || {}).value;
  const client = $("#mcl").value.trim();
  if (!time) {
    $("#merr").textContent = "No quedan horarios libres este día.";
    return;
  }
  if (!client) {
    $("#merr").textContent = "Escribí el nombre del cliente.";
    return;
  }
  // F1 · D68 (14): con equipo, quién lo atiende
  const staffSel = $("#mst");
  const staff = hasTeam(ME()) ? (staffSel ? +staffSel.value : null) : manualStaff(svc);
  if (hasTeam(ME()) && staff == null) {
    $("#merr").textContent = "Elegí quién lo atiende.";
    return;
  }
  // 10/11: en un feriado cerrado puede agendar igual (ownAgenda)
  if (!slotsFor(ME(), day, svc[1], undefined, false, true, staff).list.some((slot) => slot.free && slot.time === time)) {
    $("#merr").textContent = "Ese horario se acaba de ocupar. Elegí otro.";
    render();
    return;
  }
  {
    const booking = {
      id: store.BID++,
      pid: ME(),
      date: day,
      time: time,
      dur: svc[1],
      svc: svc[0],
      price: svc[2],
      cliente: client,
      tel: $("#mtel").value.trim(),
      src: "manual",
      staff: staff,
      type: "local",
      status: "confirmed",
      paid: 0,
    };
    store.BOOK.push(booking);
    api.m.addBooking(booking);
  }
  S.manOpen = false;
  S.manName = "";
  S.manTel = "";
  if (!store.CLIENTS[client]) {
    store.CLIENTS[client] = {
      v: 0,
      n: 0,
      last: null,
      spend: svc[2],
      tel: $("#mtel").value.trim(),
      notes: "",
      bday: "",
    };
    api.m.upsertClient(client, store.CLIENTS[client]);
  }
  S.manStaff = null;
  toast(`Agendado: ${client}, ${dayLabel(day)} ${time}${hasTeam(ME()) ? ` con ${staffName(ME(), staff)}` : ""}`);
  render();
  return;
});
