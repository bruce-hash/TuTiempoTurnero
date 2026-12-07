import { registerClick, registerSubmit } from "./registro.js";
import { api } from "../api/index.js";
import { parseWhole } from "../lib/dinero.js";
import { $ } from "../lib/dom.js";
import { TODAY, addDays, dayLabel, dkey, nowHM, pad, toMin } from "../lib/fechas.js";
import { ME } from "../lib/prestadores.js";
import { busy, cfg, isDayBlock, ranges } from "../lib/turnero.js";
import { inLane, laneOf, staffCfg, staffName } from "../lib/equipo.js";
import { S } from "../state.js";
import { store } from "../store.js";
import { render } from "../ui/render.js";
import { toast } from "../ui/toast.js";
import { blockDays } from "../views/prestador/bloqueo-dias.js";
import { lowWindows } from "../views/prestador/estadisticas.js";
import { savedState, savedText } from "../views/prestador/horarios.js";
import { DEPOSIT_PCT } from "../lib/sena.js";

// 4/11 · Bloque 4: desde arriba de Horarios, directo al bloqueo de días
registerClick("toDayBlock", (ev, el, act) => {
  const box = $("#fDayBlock");
  if (box && box.scrollIntoView) {
    box.scrollIntoView({ block: "start", behavior: "smooth" });
    const first = $("#dbf");
    if (first) {
      first.focus({ preventScroll: true });
    }
  }
});
registerClick("dbConfirm", (ev, el, act) => {
  const ask = S.dbAsk;
  if (!ask) {
    return;
  }
  blockDays(ask.from, ask.to, ask.why, ask.staff);
  return;
});
registerClick("dbAskNo", (ev, el, act) => {
  S.dbAsk = null;
  render();
  return;
});
registerClick("dbCancelClose", (ev, el, act) => {
  S.dbCancelled = null;
  render();
  return;
});
registerClick("dbQuick", (ev, el, act) => {
  const from = ($("#dbf") || {}).value || dkey(addDays(1));
  S.db = {
    from: from,
    to: dkey(addDays(+el.dataset.d, from)),
    why: ($("#dbr") || {}).value || "Vacaciones",
    staff: ($("#dbst") || {}).value ? +$("#dbst").value : null,
  };
  render();
  return;
});
registerClick("dbDel", (ev, el, act) => {
  const ids = el.dataset.ids.split(",").map(Number);
  const blocks = store.BOOK.filter((booking) => ids.includes(booking.id));
  store.BOOK = store.BOOK.filter((booking) => !ids.includes(booking.id));
  blocks.forEach((block) => api.m.delBooking(block));
  const days = new Set(blocks.map((block) => block.date)).size;   // un día puede estar en partes (H39)
  toast(`Desbloqueaste ${days} día${days > 1 ? "s" : ""}.`);
  render();
  return;
});
// completa el happy hour con los días y horas de las franjas más tranquilas (se guarda solo, C37)
registerClick("hhSuggest", (ev, el, act) => {
  const wins = lowWindows();
  if (!wins.length) {
    toast("Todavía no hay datos suficientes");
    return;
  }
  const dows = [...new Set(wins.map((win) => win.dow))];
  const fromH = Math.min(...wins.map((win) => win.h));
  const toH = Math.max(...wins.map((win) => win.e));
  $("#hhon").checked = true;
  [0, 1, 2, 3, 4, 5, 6].forEach((dow) => {
    $("#hhd" + dow).checked = dows.includes(dow);
  });
  $("#hhf").value = pad(fromH) + ":00";
  $("#hht").value = pad(toH) + ":00";
  toast("Cargamos tus horarios más flojos.");
  scheduleHorarios();
});
registerClick("copyMon", (ev, el, act) => {
  const mon = [
    $("#hmf1").value,
    $("#hmt1").value,
    $("#hm1").checked,
    $("#htf1").value,
    $("#htt1").value,
    $("#ht1").checked,
  ];
  [2, 3, 4, 5, 6, 0].forEach((dow) => {
    if ($("#hd" + dow).checked) {
      $("#hmf" + dow).value = mon[0];
      $("#hmt" + dow).value = mon[1];
      $("#hm" + dow).checked = mon[2];
      $("#htf" + dow).value = mon[3];
      $("#htt" + dow).value = mon[4];
      $("#ht" + dow).checked = mon[5];
      ["m", "t"].forEach((part) => {
        const on = $("#h" + part + dow).checked;
        $("#h" + part + "f" + dow).disabled = !on;
        $("#h" + part + "t" + dow).disabled = !on;
        $("#h" + part + dow)
          .closest(".rng")
          .classList.toggle("off", !on);
      });
    }
  });
  toast("Copiado a los días abiertos.");
  scheduleHorarios();
});
// bloquear días: valida (hasta 92 días, no en el pasado) y, si hay turnos esos días, pide confirmar antes
registerSubmit("fDayBlock", (ev) => {
  const pid = ME();
  // F1: con equipo, de todo el negocio o de una persona (su horario y sus turnos)
  const staff = ($("#dbst") || {}).value ? +$("#dbst").value : null;
  const conf = staff != null ? staffCfg(pid, staff) : cfg(pid);
  const from = $("#dbf").value;
  const to = $("#dbt").value;
  const reason = ($("#dbr").value.trim() || "Día libre").slice(0, 40);
  const showErr = (msg) => {
    $("#dberr").textContent = msg;
  };
  if (!from || !to) {
    return showErr("Elegí desde y hasta.");
  }
  if (from < TODAY()) {
    return showErr("No se pueden bloquear días que ya pasaron.");
  }
  if (to < from) {
    return showErr("“Hasta” tiene que ser igual o posterior a “Desde”.");
  }
  const nDays =
    Math.round(
      /* @__PURE__ */ (new Date(to + "T12:00:00") - /* @__PURE__ */ new Date(from + "T12:00:00")) / 864e5,
    ) + 1;
  if (nDays > 92) {
    return showErr("Podés bloquear hasta 3 meses de una vez.");
  }
  const openDays = [];
  const affected = [];
  for (let offset = 0; offset < nDays; offset++) {
    const date = dkey(addDays(offset, from));
    if (!ranges(conf, /* @__PURE__ */ new Date(date + "T12:00:00").getDay()).length) {
      continue;
    }
    const dayBookings = busy(pid, date).filter((item) => inLane(pid, item, staff));
    if (!dayBookings.some((item) => isDayBlock(item) && (laneOf(pid, item) == null || laneOf(pid, item) == staff))) {
      openDays.push(date);
      dayBookings.filter((item) => item.type !== "block" && item.type !== "walk" && item.status === "confirmed").forEach((item) =>
        affected.push(item),
      );
    }
  }
  if (!openDays.length) {
    return showErr("Esos días ya estaban cerrados o bloqueados.");
  }
  S.db = {
    from: from,
    to: to,
    why: reason,
    staff: staff,
  };
  // D68 (4): los días libres de una persona no cancelan turnos: primero se los pasás a otro del equipo o los cancelás
  if (staff != null && affected.length) {
    affected.sort((one, other) => (one.date + one.time).localeCompare(other.date + other.time));
    return showErr(
      `${staffName(pid, staff)} tiene ${affected.length === 1 ? "un turno" : `${affected.length} turnos`} esos días (${affected
        .slice(0, 5)
        .map((item) => `${dayLabel(item.date)} ${item.time}`)
        .join(", ")}${affected.length > 5 ? "…" : ""}). Pasáselos a otra persona del equipo o cancelalos desde la Agenda, y después bloqueá los días.`,
    );
  }
  if (affected.length) {
    S.dbAsk = {
      from: from,
      to: to,
      why: reason,
      list: affected.sort((one, other) => (one.date + one.time).localeCompare(other.date + other.time)),
      staff: staff,
    };
    render();
    return;
  }
  blockDays(from, to, reason, staff);
  return;
});
// guardar horarios: valida cada día y el happy hour; con errores los marca y no guarda nada
registerSubmit("fHorarios", (ev) => {
  clearTimeout(autoTimer);
  autoTimer = null;
  saveHorarios(false);
});
// C37 (V3b): Horarios se guarda solo, sin botón. Cada cambio espera un momento (por si sigue tocando) y guarda; si
// algo no cierra, marca el error al lado del campo y no guarda hasta que se corrija.
let autoTimer = null;
export function scheduleHorarios() {
  clearTimeout(autoTimer);
  const status = $("#hSaved");
  if (status) {
    status.textContent = "Guardando…";
  }
  autoTimer = setTimeout(() => {
    autoTimer = null;
    saveHorarios(true);
  }, 700);
}
// un toque fuera del formulario (otra pestaña del panel, el menú) con un guardado esperando: se guarda antes de que la
// pantalla cambie y el formulario desaparezca (fase de captura: corre antes que el listener de toques)
document.addEventListener(
  "click",
  (ev) => {
    if (autoTimer && !(ev.target.closest && ev.target.closest("#fHorarios"))) {
      clearTimeout(autoTimer);
      autoTimer = null;
      saveHorarios(true);
    }
  },
  true,
);
document.addEventListener("change", (ev) => {
  if (ev.target.closest && ev.target.closest("#fHorarios")) {
    scheduleHorarios();
  }
});
function saveHorarios(auto) {
  if (!$("#fHorarios")) {
    return;
  }
  const conf = cfg(ME());
  const errs = {};
  const days = {};
  let anyOpen = false;
  for (const dow of [0, 1, 2, 3, 4, 5, 6]) {
    const open = $("#hd" + dow).checked;
    const readRange = (part) => ({
      on: $("#h" + part + dow).checked,
      from: $("#h" + part + "f" + dow).value || conf.days[dow][part].from,
      to: $("#h" + part + "t" + dow).value || conf.days[dow][part].to,
    });
    const morning = readRange("m");
    const afternoon = readRange("t");
    days[dow] = {
      on: open,
      m: morning,
      t: afternoon,
    };
    if (open) {
      anyOpen = true;
      if (!morning.on && !afternoon.on) {
        errs["d" + dow] = "Activá el turno mañana, el de la tarde o los dos.";
      } else if (morning.on && toMin(morning.to) <= toMin(morning.from)) {
        errs["d" + dow] = "La mañana tiene que terminar después de empezar.";
      } else if (afternoon.on && toMin(afternoon.to) <= toMin(afternoon.from)) {
        errs["d" + dow] = "La tarde tiene que terminar después de empezar.";
      } else if (morning.on && afternoon.on && toMin(afternoon.from) < toMin(morning.to)) {
        errs["d" + dow] = "La tarde tiene que empezar cuando termina la mañana o después.";
      }
    }
  }
  if (!anyOpen) {
    errs.days = "Activá al menos un día.";
  }
  const pct = parseWhole($("#hhp").value);
  if ($("#hhon").checked) {
    const from = $("#hhf").value;
    const to = $("#hht").value;
    if (!pct || pct < 1 || pct > 90) {
      errs.hh = "El descuento tiene que ser un número entre 1 y 90.";
    } else if (!from || !to || toMin(to) <= toMin(from)) {
      errs.hh = "El happy hour tiene que terminar después de empezar.";
    } else if (![0, 1, 2, 3, 4, 5, 6].some((dow) => $("#hhd" + dow).checked)) {
      errs.hh = "Elegí al menos un día para el happy hour.";
    }
  }
  document.querySelectorAll("#fHorarios .ferr").forEach((el) => (el.textContent = ""));
  if (Object.keys(errs).length) {
    Object.entries(errs).forEach(([key, msg]) => {
      const el = $("#herr-" + key);
      if (el) {
        el.textContent = msg;
      }
    });
    const first = $("#herr-" + Object.keys(errs)[0]);
    if (first && first.scrollIntoView) {
      first.scrollIntoView({
        block: "center",
      });
    }
    if (auto) {
      $("#hSaved").textContent = "No se guardó: revisá lo marcado en rojo.";
    } else {
      toast("Revisá lo marcado en rojo. Tus cambios siguen ahí.");
    }
    return;
  }
  conf.days = days;
  // C39: sin descanso entre turnos; D31: el paso ya no se usa para la reserva online (queda el que tenía)
  conf.buffer = 0;
  conf.ahead = 31;
  conf.notice = +$("#hno").value;
  // 4/11 · Bloque 4: seña fija del 30% (la base no acepta otra) y el plazo de Mercado Pago que eligió
  conf.pay = "sena";
  conf.pct = DEPOSIT_PCT;
  conf.term = (document.querySelector('#fHorarios input[name="hterm"]:checked') || {}).value || conf.term || "instant";
  conf.strict = false;
  conf.happy = {
    on: $("#hhon").checked,
    pct: pct || conf.happy.pct,
    from: $("#hhf").value,
    to: $("#hht").value,
    days: [0, 1, 2, 3, 4, 5, 6].filter((dow) => $("#hhd" + dow).checked),
  };
  S.hErr = null;
  // 4/11: "Guardando…" hasta que la base confirma; después "✓ Cambios guardados · hh:mm" (o el error), sin volver a
  // dibujar la pantalla (para no sacarle el foco a quien sigue tocando)
  S.hSaving = true;
  S.hSaveErr = false;
  const showSaved = () => {
    const el = $("#hSaved");
    if (el) {
      el.className = "hsaved " + savedState();
      el.textContent = savedText();
    }
  };
  Promise.resolve(api.m.saveSettings(conf))
    .then(() => {
      S.hSaving = false;
      S.hSavedAt = nowHM();
      showSaved();
    })
    .catch(() => {
      S.hSaving = false;
      S.hSaveErr = true;
      showSaved();
    });
  // el foco queda donde estaba (el render vuelve a dibujar el formulario)
  const focused = document.activeElement && document.activeElement.id;
  render();
  if (focused && document.getElementById(focused)) {
    document.getElementById(focused).focus();
  }
  if (!auto) {
    toast("Horarios guardados. Ya se ven en tu perfil.");
  }
}
