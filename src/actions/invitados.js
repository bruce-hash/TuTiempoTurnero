// F3 etapa 1 (D51, D71): las acciones de la reserva sin cuenta.
//  - guestStart: desde la ventana de ingreso con un horario elegido, «Reservar sin cuenta» lleva a la confirmación con
//    los datos del invitado (S.guest). guestLogin: al revés, desde la confirmación a la ventana de ingreso.
//  - guestBook: la reserva (la llama fTurno). En vivo, la Edge Function guest-booking y a Mercado Pago; en la demo, el
//    turno queda confirmado y se abre /turnos.
//  - En /turnos: pagar la seña, cancelar, borrar los datos. «Ver mi reserva» en la vuelta de Mercado Pago.
import { openAuth } from "./auth.js";
import { registerClick, registerInput } from "./registro.js";
import { api } from "../api/index.js";
import { LIVE } from "../config.js";
import { chargeAt, money, payNow } from "../lib/dinero.js";
import { $, safeRedirect } from "../lib/dom.js";
import { errMsg } from "../lib/errores.js";
import { localToIso, toMin } from "../lib/fechas.js";
import { forgetGuestLink, guestData, guestError, randomToken, requestId, saveGuestLink, savedGuestLink } from "../lib/invitados.js";
import { clearPending } from "../lib/pendiente.js";
import { cleanIntake } from "../lib/preguntas.js";
import { refreshPrices } from "../lib/precios.js";
import { pr } from "../lib/prestadores.js";
import { selAdds, selDur, selPrice } from "../lib/servicios.js";
import { cfg, happyAt, priceAt, skey } from "../lib/turnero.js";
import { conQuien, pickedStaff, staffName } from "../lib/equipo.js";
import { navigate, profilePath } from "../router.js";
import { S } from "../state.js";
import { store } from "../store.js";
import { go, render } from "../ui/render.js";
import { toast } from "../ui/toast.js";
import { reloadGuest } from "../views/cliente/invitado.js";

registerClick("guestStart", (ev, el, act) => {
  const pending = S.pending;
  S.authModal = null;
  S.authOnPage = null;
  S.after = null;
  S.afterSoft = false;
  clearPending();
  S.guest = true;
  S.guestErr = null;
  if (pending && pending.a === "reservar" && S.slot && S.pid === pending.pid) {
    go("checkoutT");
    refreshPrices()
      .then((changed) => changed && S.view === "checkoutT" && render())
      .catch(() => {});
    return;
  }
  if (pending && pending.a === "reservar") {
    const params = { servicio: pending.svc, dia: pending.day, hora: pending.time, "sin-cuenta": "1", ...(pending.con ? { con: pending.con } : {}) };
    navigate(profilePath(pr(pending.pid), pending.pid) + "/reservar?" + new URLSearchParams(params));
    return;
  }
  render();
});
registerClick("guestLogin", (ev, el, act) => {
  const prov = pr(S.pid);
  const svc = prov && prov.svcs[S.svc];
  if (!svc || !S.slot) {
    return;
  }
  readGuest();
  openAuth(el, { pending: { a: "reservar", pid: S.pid, svc: String(skey(svc)), day: S.slot.date, time: S.slot.time, con: pickedStaff(prov, svc) } });
});

// lo escrito en «Tus datos» queda guardado mientras se navega (S.guestData)
function readGuest() {
  const field = (id) => ($("#" + id) ? $("#" + id).value : "");
  if ($("#gFirst")) {
    S.guestData = { first: field("gFirst"), last: field("gLast"), phone: field("gPhone"), email: field("gEmail") };
  }
  return guestData(S.guestData || {});
}
registerInput(["gFirst", "gLast", "gPhone", "gEmail"], (ev) => {
  readGuest();
  ev.target.removeAttribute("aria-invalid");
});
function showErr(msg) {
  const box = $("#terr");
  if (box) {
    box.textContent = msg;
  } else {
    toast(msg);
  }
}

// la reserva del invitado (fTurno con S.guest); readIntake y demoStaff vienen de actions/reserva.js
export async function guestBook(form, { readIntake, demoStaff }) {
  const prov = pr(S.pid);
  const svc = prov && prov.svcs[S.svc];
  if (!svc || !S.slot) {
    return;
  }
  const data = readGuest();
  const bad = guestError(data);
  if (bad) {
    showErr(bad[1]);
    const input = $("#" + bad[0]);
    if (input) {
      input.focus();
      input.setAttribute("aria-invalid", "true");
    }
    return;
  }
  readIntake();
  const btn = form.querySelector("button[type=submit]");
  const label = btn ? btn.textContent : "";
  if (btn) {
    btn.disabled = true;
    btn.textContent = "Procesando…";
  }
  try {
    if (!LIVE) {
      demoGuestBook(prov, svc, data, demoStaff);
      return;
    }
    // C52: los precios del momento antes de cobrar (si cambió el total, lo ve y confirma de nuevo)
    const shown = S.payShown;
    if (await refreshPrices()) {
      render();
      if (S.view === "checkoutT" && S.payShown !== shown) {
        showErr(`El precio cambió mientras mirabas: ahora pagás ${money(S.payShown)}${shown != null ? ` (antes ${money(shown)})` : ""}. Revisalo y tocá Pagar de nuevo.`);
        return;
      }
    }
    const staff = pickedStaff(prov, svc);
    const start = localToIso(S.slot.date, S.slot.time);
    const addons = selAdds(prov)
      .map((addon) => addon[3])
      .filter(Boolean);
    const pay = S.payM === "cash" && cfg(prov.id).cash !== false ? "cash" : "mp";
    // el mismo intento (mismo horario, servicio y datos) es el mismo pedido: la base no reserva dos veces
    const key = JSON.stringify([svc[4], start, staff, addons, pay, data]);
    const res = await api.guestBook({
      request_id: requestId(key),
      service: svc[4],
      start,
      staff,
      pay,
      addons,
      intake: cleanIntake(svc[3], S.intake),
      ...data,
    });
    saveGuestLink(res.guest_token);
    safeRedirect(res.init_point);
  } catch (err) {
    const msg = errMsg(err);
    showErr(msg);
    if (btn) {
      btn.disabled = false;
      btn.textContent = label || "Reintentar";
    }
    if (/slot_taken|slot_not_available|hold_expired/.test((err && err.message) || "")) {
      S.guestReq = null;
      try {
        await api.loadProvider(S.pid, true);
      } catch (ignored) {}
      S.slot = null;
      go("perfil", S.pid);
      toast(msg);
    }
  }
}

// la demo: el turno queda confirmado con la seña pagada y se abre /turnos con su enlace (el email no se manda)
function demoGuestBook(prov, svc, data, demoStaff) {
  const date = S.slot.date;
  const time = S.slot.time;
  const dur = selDur(prov);
  const price = priceAt(prov.id, selPrice(prov), date, time);
  const paid = payNow(prov.id, price, "");
  const charge = chargeAt(prov.id, paid, price);
  const staff = demoStaff(prov, conQuien(prov), date, time, dur);
  const booking = {
    staff,
    staffName: staff == null ? "" : staffName(prov.id, staff),
    id: store.BID++,
    pid: prov.id,
    cat: svc[3],
    addons: selAdds(prov).map((addon) => addon.slice(0, 3)),
    intake: Object.assign({}, S.intake),
    buf: cfg(prov.id).buffer || 0,
    date,
    time,
    dur,
    svc: svc[0],
    sk: skey(svc),
    price,
    disc: happyAt(prov.id, date, toMin(time)),
    cliente: `${data.first} ${data.last}`,
    tel: data.phone,
    guest: true,
    src: "app",
    type: "local",
    status: "confirmed",
    paid,
    pay: S.payM === "cash" && cfg(prov.id).cash !== false ? "cash" : "mp",
    mine: false,
    late: 0,
    series: 0,
    fee: paid > 0 ? charge.fee : 0,
    mpFee: paid > 0 ? charge.mp : 0,
  };
  store.BOOK.push(booking);
  const token = randomToken();
  store.GUESTS = store.GUESTS || {};
  store.GUESTS[token] = { pid: prov.id, first: data.first, last: data.last, email: data.email, phone: data.phone, ids: [booking.id] };
  saveGuestLink(token);
  S.guestTok = token;
  S.guestRes = null;
  S.guestGone = false;
  S.guestAsk = null;
  S.slot = null;
  S.adds = [];
  S.intake = {};
  S.guest = false;
  go("guestT");
  window.scrollTo(0, 0);
  toast("Seña pagada. Turno confirmado. En la demo no se manda el email con el enlace.");
}

// ---------- /turnos ----------
registerClick("guestReload", () => reloadGuest());
registerClick("guestPay", (ev, el, act) => {
  el.disabled = true;
  api
    .guestPay(S.guestTok)
    .then((res) => safeRedirect(res.init_point))
    .catch((err) => {
      el.disabled = false;
      toast(errMsg(err));
      reloadGuest();
    });
});
registerClick("guestCancelAsk", (ev, el, act) => {
  S.guestAsk = { id: +el.dataset.id };
  render();
});
registerClick("guestCancelNo", () => {
  S.guestAsk = null;
  render();
});
registerClick("guestCancelYes", (ev, el, act) => {
  el.disabled = true;
  api
    .guestCancel(S.guestTok, +el.dataset.id)
    .then((res) => {
      S.guestAsk = null;
      toast(res && res.status === "released" ? "Listo, soltaste el horario." : "Listo, cancelaste el turno. Te mandamos la constancia por email.");
      reloadGuest();
    })
    .catch((err) => {
      el.disabled = false;
      const box = $("#gcerr");
      if (box) {
        box.textContent = errMsg(err);
      }
    });
});
registerClick("guestForgetAsk", () => {
  S.guestAsk = { forget: true };
  render();
});
registerClick("guestForgetNo", () => {
  S.guestAsk = null;
  render();
});
registerClick("guestForgetYes", (ev, el, act) => {
  el.disabled = true;
  api
    .guestForget(S.guestTok)
    .then(() => {
      forgetGuestLink();
      S.guestAsk = null;
      S.guestGone = true;
      render();
    })
    .catch((err) => {
      el.disabled = false;
      const box = $("#gferr");
      if (box) {
        box.textContent = errMsg(err);
      }
    });
});
// la vuelta de Mercado Pago sin sesión, de una reserva sin cuenta hecha en este navegador
registerClick("guestOpen", () => {
  const token = savedGuestLink();
  if (token) {
    S.guestTok = token;
    S.guestRes = null;
    S.guestGone = false;
  }
  navigate("/turnos");
});
