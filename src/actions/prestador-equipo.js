// F1 · Empleados (D68): las acciones de Perfil → Equipo (src/views/prestador/equipo.js). En vivo todo pasa por api.m
// (staff_save, staff_hours_save, staff_set_active), que vuelve a leer el equipo de la base; en la demo cambia la memoria.
import { registerClick, registerSubmit } from "./registro.js";
import { api } from "../api/index.js";
import { LIVE } from "../config.js";
import { $ } from "../lib/dom.js";
import { isoToLocal, toMin } from "../lib/fechas.js";
import { ME, pr } from "../lib/prestadores.js";
import { cleanName, daysToRows, nameError, staffActive, staffAll, staffById, titular } from "../lib/equipo.js";
import { skey } from "../lib/turnero.js";
import { S } from "../state.js";
import { store } from "../store.js";
import { render } from "../ui/render.js";
import { toast } from "../ui/toast.js";
import { errMsg } from "../lib/errores.js";
import { isFirst, newEdit, staffFuture } from "../views/prestador/equipo.js";

const top = () => window.scrollTo({ top: 0 });
// lo escrito en el editor pasa a S.eqEdit (antes de volver a dibujar y al guardar)
function readEditor() {
  const ed = S.eqEdit;
  if (!ed || !$("#fEquipo")) {
    return ed;
  }
  ed.name = $("#eqn").value;
  if ($("#eqmy")) {
    ed.myName = $("#eqmy").value;
  }
  const keys = pr(ME()).svcs.map(skey);
  ed.svcs = [...document.querySelectorAll("[data-eqs]")]
    .filter((box) => box.checked)
    .map((box) => keys.find((key) => String(key) === box.dataset.eqs))
    .filter((key) => key != null);
  if (ed.own && $("#hd1")) {
    for (let dow = 0; dow < 7; dow++) {
      const day = ed.days[dow];
      day.on = $("#hd" + dow).checked;
      ["m", "t"].forEach((part) => {
        day[part] = {
          on: $("#h" + part + dow).checked,
          from: $("#h" + part + "f" + dow).value || day[part].from,
          to: $("#h" + part + "t" + dow).value || day[part].to,
        };
      });
    }
  }
  return ed;
}
// los errores del editor (S.eqErr), o null si está todo bien
function editorErrors(ed) {
  const pid = ME();
  const err = {};
  const nameErr = nameError(pid, ed.name, ed.id);
  if (nameErr) {
    err.n = nameErr;
  }
  const first = ed.id == null && isFirst(pid);
  if (first && ed.me !== false) {
    const tit = titular(pid);
    const myErr = nameError(pid, ed.myName, tit && tit.id);
    if (myErr) {
      err.my = myErr === "Escribí el nombre." ? "Escribí tu nombre." : myErr;
    } else if (cleanName(ed.myName).toLowerCase() === cleanName(ed.name).toLowerCase()) {
      err.my = "Tu nombre y el de la otra persona tienen que ser distintos. Agregá la inicial del apellido.";
    }
  }
  if (!ed.svcs.length) {
    err.s = "Elegí al menos un servicio.";
  } else {
    // cada servicio tiene que quedar con alguien que lo haga (service_without_staff en la base)
    const others = staffActive(pid).filter((st) => st.id != ed.id);
    const alone = pr(pid).svcs.find((svc) => !ed.svcs.includes(skey(svc)) && !others.some((st) => st.svcs.includes(skey(svc))));
    if (alone && ed.id != null) {
      err.s = `«${alone[0]}» se queda sin nadie que lo haga: dejalo marcado o sumáselo a otra persona.`;
    }
  }
  if (ed.own) {
    const rows = daysToRows(ed.days);
    if (!rows.length) {
      err.h = "Marcá al menos un día con su horario, o elegí el horario del negocio.";
    }
    for (let dow = 0; dow < 7 && !err.h; dow++) {
      const day = ed.days[dow];
      if (!day.on) {
        continue;
      }
      const on = ["m", "t"].filter((part) => day[part].on);
      if (!on.length || on.some((part) => toMin(day[part].to) <= toMin(day[part].from))) {
        err.h = "Revisá los horarios: cada franja tiene que terminar después de empezar.";
      } else if (on.length === 2 && toMin(day.m.from) < toMin(day.t.to) && toMin(day.t.from) < toMin(day.m.to)) {
        err.h = "Revisá los horarios: la mañana y la tarde de un mismo día no se pueden pisar.";
      }
    }
  }
  return Object.keys(err).length ? err : null;
}
// turnos que quedaron con un servicio o un horario que la persona ya no tiene (lo que devuelve la base): se muestran
function noteAffected(lists) {
  const all = [].concat(...lists.filter(Boolean));
  S.eqNote = all.length
    ? all.map((row) => {
        const at = isoToLocal(row.starts_at);
        return { date: at.date, time: at.time, svc: row.service || "", cliente: row.client || "" };
      })
    : null;
}

registerClick("toEquipo", () => {
  S.perfVer = "equipo";
  S.eqEdit = null;
  S.eqAsk = null;
  S.eqNote = null;
  S.eqErr = null;
  render();
  top();
});
registerClick("eqBack", () => {
  S.perfVer = null;
  S.eqEdit = null;
  S.eqAsk = null;
  S.eqNote = null;
  S.eqMp = null;
  S.eqMpLink = null;
  render();
  top();
});
// ---------- 3d (D49): la cuenta de Mercado Pago de un integrante ----------
registerClick("eqMp", (ev, el) => {
  S.eqMp = S.eqMp == el.dataset.id ? null : +el.dataset.id;
  S.eqMpLink = null;
  S.eqEdit = null;
  S.eqAsk = null;
  render();
});
registerClick("eqMpClose", () => {
  S.eqMp = null;
  S.eqMpLink = null;
  render();
});
registerClick("eqMpLink", (ev, el) => {
  const id = +el.dataset.id;
  el.disabled = true;
  api.m
    .mpStaffLink(id)
    .then((url) => {
      S.eqMpLink = { id, url };
      render();
    })
    .catch((err) => {
      el.disabled = false;
      toast(errMsg(err));
    });
});
registerClick("eqMpCopy", () => {
  const input = $("#eqMpUrl");
  if (!input) {
    return;
  }
  const done = () => toast("Link copiado. Pasáselo por WhatsApp o como prefieras.");
  if (navigator.clipboard && navigator.clipboard.writeText) {
    navigator.clipboard.writeText(input.value).then(done, () => {
      input.select();
      toast("Mantené apretado el link para copiarlo.");
    });
  } else {
    input.select();
    toast("Mantené apretado el link para copiarlo.");
  }
});
// confirmar o desconectar: las dos devuelven el estado nuevo de las cuentas
const mpStaffDo = (call, okMsg) => (ev, el) => {
  el.disabled = true;
  call(+el.dataset.acc)
    .then((st) => {
      if (st) {
        S.mpSt = st;
      }
      S.eqMpLink = null;
      toast(okMsg);
      render();
    })
    .catch(() => {
      el.disabled = false;
    });
};
registerClick("eqMpOk", mpStaffDo((acc) => api.m.mpConfirm(acc), "Listo: desde ahora sus señas se cobran en su cuenta."));
registerClick("eqMpOff", mpStaffDo((acc) => api.m.mpStaffDisconnect(acc), "Listo: sus señas vuelven a cobrarse en tu cuenta."));
registerClick("eqAdd", () => {
  S.eqEdit = newEdit(ME());
  S.eqErr = null;
  S.eqAsk = null;
  render();
  setTimeout(() => $("#eqn") && $("#eqn").focus(), 0);
});
registerClick("eqEdit", (ev, el) => {
  const st = staffById(ME(), el.dataset.id);
  if (!st) {
    return;
  }
  S.eqEdit = newEdit(ME(), st);
  S.eqErr = null;
  S.eqAsk = null;
  render();
  setTimeout(() => $("#fEquipo") && $("#fEquipo").scrollIntoView({ block: "start" }), 0);
});
registerClick("eqCancel", () => {
  S.eqEdit = null;
  S.eqErr = null;
  render();
});
registerClick("eqMe", (ev, el) => {
  readEditor();
  S.eqEdit.me = el.dataset.v === "1";
  render();
});
registerClick("eqOwn", (ev, el) => {
  readEditor();
  S.eqEdit.own = el.dataset.v === "1";
  render();
});
registerClick("eqOff", (ev, el) => {
  S.eqAsk = { id: +el.dataset.id };
  S.eqEdit = null;
  render();
});
registerClick("eqNoteOk", () => {
  S.eqNote = null;
  render();
});
registerClick("eqAskNo", () => {
  S.eqAsk = null;
  render();
});
registerClick("eqOffOk", async () => {
  const pid = ME();
  const st = S.eqAsk && staffById(pid, S.eqAsk.id);
  if (!st) {
    return;
  }
  if (staffFuture(pid, st.id).length) {
    return render();
  }
  if (staffActive(pid).length < 2) {
    S.eqAsk = null;
    toast("Tiene que quedar al menos una persona que atienda.");
    return render();
  }
  try {
    if (LIVE) {
      await api.m.staffSetActive(st.id, false);
    } else {
      st.on = false;
    }
  } catch (err) {
    return;
  }
  S.eqAsk = null;
  toast(st.def ? "Listo: ya no te pueden reservar a vos." : `Listo: ${st.name} ya no atiende.`);
  render();
});
registerClick("eqOn", async (ev, el) => {
  const pid = ME();
  const st = staffById(pid, el.dataset.id);
  if (!st) {
    return;
  }
  if (nameError(pid, st.name, st.id)) {
    return toast("Ya hay alguien del equipo con ese nombre. Cambiale el nombre a uno de los dos.");
  }
  try {
    if (LIVE) {
      await api.m.staffSetActive(st.id, true);
    } else {
      st.on = true;
    }
  } catch (err) {
    return;
  }
  toast(st.def ? "Listo: tus clientes te vuelven a poder reservar." : `Listo: ${st.name} vuelve a atender.`);
  render();
});

registerSubmit("fEquipo", async (ev) => {
  ev.preventDefault();
  const pid = ME();
  const ed = readEditor();
  const err = editorErrors(ed);
  S.eqErr = err;
  if (err) {
    return render();
  }
  const name = cleanName(ed.name);
  const was = ed.id == null ? null : staffById(pid, ed.id);
  const first = ed.id == null && isFirst(pid);
  const tit = titular(pid);
  const rows = ed.own ? daysToRows(ed.days) : [];
  let ownerOff = false;
  try {
    if (LIVE) {
      // «¿Vos también atendés?»: primero el nombre de la dueña o el dueño (así ya no es el del negocio)
      if (first && ed.me !== false && tit) {
        await api.m.staffSave(tit.id, cleanName(ed.myName), null);
      }
      const res = await api.m.staffSave(ed.id, name, ed.svcs);
      const id = (res && res.id) || ed.id;
      let hoursRes = null;
      if (ed.own || (was && was.own)) {
        hoursRes = await api.m.staffHoursSave(id, ed.own, rows);
      }
      noteAffected([res && res.affected, hoursRes && hoursRes.affected]);
    } else {
      if (first && ed.me !== false && tit) {
        tit.name = cleanName(ed.myName);
      }
      const list = (store.STAFF[pid] = staffAll(pid));
      const target = was || { id: Math.max(0, ...list.map((st) => st.id)) + 1, def: false, on: true, sort: list.length };
      Object.assign(target, { name, svcs: ed.svcs.slice(), own: !!ed.own, days: ed.own ? JSON.parse(JSON.stringify(ed.days)) : null });
      if (!was) {
        list.push(target);
      }
      S.eqNote = null;
    }
    // «No atiendo» en el alta del primer integrante: si la dueña tiene turnos por delante, se le muestran antes
    if (first && ed.me === false && tit) {
      if (staffFuture(pid, tit.id).length) {
        S.eqAsk = { id: tit.id };
      } else if (LIVE) {
        await api.m.staffSetActive(tit.id, false);
        ownerOff = true;
      } else {
        tit.on = false;
        ownerOff = true;
      }
    }
  } catch (e) {
    return;
  }
  S.eqEdit = null;
  S.eqErr = null;
  toast(was ? "Listo: guardado." : ownerOff ? `Listo: ${name} atiende y vos no.` : `Listo: ${name} ya está en tu equipo.`);
  render();
});
