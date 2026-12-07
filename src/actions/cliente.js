import { registerClick, registerInput, registerSubmit } from "./registro.js";
import { api } from "../api/index.js";
import { LIVE } from "../config.js";
import { $ } from "../lib/dom.js";
import { errMsg } from "../lib/errores.js";
import { ME, pr } from "../lib/prestadores.js";
import { uname } from "../lib/turnero.js";
import { navigate } from "../router.js";
import { S } from "../state.js";
import { store } from "../store.js";
import { go, render } from "../ui/render.js";
import { toast } from "../ui/toast.js";
import { loadList } from "../views/cliente/home.js";
import { comm } from "../lib/comunidad.js";

// v2: borrar avisos (uno, o todos los leídos; 4/11: desde la campanita). En la base quedan guardados, fuera de la lista
const dropMessages = (keep) => {
  const inbox = S.inbox || [];
  const kept = inbox.filter(keep);
  inbox.splice(0, inbox.length, ...kept);
};
// 12/11: después de borrar en la base, la lista se vuelve a pedir (lo que quedó de verdad); mientras tanto, una respuesta
// de antes (el repaso de cada minuto, volver a la app) no la pisa: store.INBOX_EDIT
const inboxKey = () => JSON.stringify((S.inbox || []).map((msg) => [msg.id, msg.read]));
const afterDismiss = () => {
  if (!api.myMessages) {
    return null; // la demo no tiene base
  }
  const before = inboxKey();
  return api.myMessages().then(() => {
    if (inboxKey() !== before) {
      render();
    }
  });
};
registerClick("inboxDel", (ev, el, act) => {
  const id = el.dataset.id;
  store.INBOX_EDIT++;
  dropMessages((msg) => String(msg.id) !== id);
  Promise.resolve(api.m.dismissMessages([+id]))
    .then(afterDismiss)
    .catch(() => {});
  render();
});
// los que están en pantalla ya se vieron (la campanita los marca leídos al abrir): primero se marcan, después se borran
registerClick("inboxClear", (ev, el, act) => {
  store.INBOX_EDIT++;
  (S.inbox || []).forEach((msg) => (msg.read = true));
  dropMessages((msg) => !msg.read);
  Promise.resolve(api.m.readMessages())
    .then(() => api.m.dismissMessages(null))
    .then(afterDismiss)
    .catch(() => {});
  toast("Borramos los avisos leídos");
  render();
});
// "Dejar reseña" desde el aviso: abre la reseña de ese turno en Anteriores y lleva hasta ahí (debajo de la cabecera fija)
registerClick("inboxRate", (ev, el, act) => {
  // 7/11 · Bloque 5: Mis turnos ya no tiene «Anteriores»; la reseña de ese turno se deja en el perfil del profesional,
  // pestaña Reseñas
  const booking = store.BOOK.find((item) => item.mine && item.id === +el.dataset.id);
  if (!booking) {
    return;
  }
  go("perfil", booking.pid);
  S.ptab = "reviews";
  S.rateFor = booking.id;
  S.rateN = 0;
  render();
  // en vivo el perfil puede estar cargándose: se espera a que esté completo (hasta unos 4 s) para llevar hasta la reseña
  let tries = 0;
  const scrollToRate = () => {
    const prov = pr(booking.pid);
    const box = $(".rateform");
    if (box && (!LIVE || (prov && prov.full))) {
      const header = $(".top");
      window.scrollTo(0, Math.max(0, box.getBoundingClientRect().top + window.scrollY - (header ? header.getBoundingClientRect().bottom : 0) - 60));
    } else if (S.view === "perfil" && ++tries < 25) {
      setTimeout(scrollToRate, 150);
    }
  };
  scrollToRate();
});
registerClick("ptab", (ev, el, act) => {
  S.ptab = el.dataset.t;
  S.rateFor = null;
  render();
  return;
});
registerClick("story", (ev, el, act) => {
  const pid = S.view === "perfil" ? S.pid : ME();
  S.story = {
    pid: pid,
    i: +el.dataset.i || 0,
  };
  render();
  return;
});
registerClick("storyClose", (ev, el, act) => {
  S.story = null;
  clearTimeout(store.STORY_T);
  render();
  return;
});
registerClick("storyNext", (ev, el, act) => {
  const media = comm(S.story.pid).media;
  if (S.story.i < media.length - 1) {
    S.story.i++;
  } else {
    S.story = null;
  }
  render();
  return;
});
registerClick("storyPrev", (ev, el, act) => {
  S.story.i = Math.max(0, S.story.i - 1);
  render();
  return;
});
registerClick("storyBook", (ev, el, act) => {
  const pid = S.story.pid;
  S.story = null;
  clearTimeout(store.STORY_T);
  S.ptab = "svc";
  if (S.role === "barbero") {
    render();
    return;
  }
  go("perfil", pid);
  return;
});
registerClick("verTodos", (ev, el, act) => {
  S.cat = "todos";
  S.q = "";
  render();
  return;
});
registerClick("rateOpen", (ev, el, act) => {
  S.rateFor = +el.dataset.id;
  S.rateN = 0;
  render();
  return;
});
// reseña de un turno hecho; en vivo, el perfil se vuelve a pedir completo para que aparezca
registerClick("sendReview", (ev, el, act) => {
  const booking = store.BOOK.find((item) => item.id === +el.dataset.id);
  const body = (($("#rateTxt") || {}).value || "").trim().slice(0, 600);
  if (!booking || !S.rateN) {
    return;
  }
  const stars = S.rateN;
  booking.reviewed = true;
  S.rateFor = null;
  S.rateN = 0;
  if (LIVE) {
    api.m
      .review(booking, stars, body)
      .then(() => {
        const prov = pr(booking.pid);
        if (prov) {
          prov.full = 0;
        }
        toast("¡Gracias! Tu reseña ya está publicada.");
      })
      .catch(() => {
        booking.reviewed = false;
        render();
      });
  } else {
    comm(booking.pid).reviews.unshift({
      n: uname() || "Cliente",
      s: stars,
      t: body,
      d: "hoy",
      reply: "",
    });
    toast("¡Gracias! Tu reseña ya está publicada.");
  }
  render();
  return;
});
registerClick("moreList", (ev, el, act) => {
  loadList(true);
  render();
  return;
});
registerClick("reloadList", (ev, el, act) => {
  S.list = null;
  render();
  return;
});
// C54 (V8): volver a pagar el turno (y los de su serie) que siguen reservados después de un pago que no se completó
registerClick("payRetry", (ev, el, act) => {
  const booking = store.BOOK.find((item) => item.id === S.turnoId);
  if (!booking) {
    return;
  }
  const ids = store.BOOK.filter((item) => item.status === "hold" && (item.id === booking.id || (booking.series && item.series === booking.series)))
    .sort((one, other) => (one.id === booking.id ? -1 : other.id === booking.id ? 1 : one.id - other.id))
    .map((item) => item.id)
    .slice(0, 4);
  el.disabled = true;
  api.payHold(ids).catch((err) => {
    el.disabled = false;
    toast(errMsg(err));
    api.myBookings().then(render).catch(() => {});
  });
});
// 13/11: «Elegir otro horario» después de un pago que no se completó: libera ya el horario apartado (antes quedaba
// tomado hasta 10 minutos) y vuelve al perfil para elegir otro
registerClick("holdRelease", (ev, el, act) => {
  const booking = store.BOOK.find((item) => item.id === S.turnoId);
  if (!booking) {
    return;
  }
  const ids = store.BOOK.filter((item) => item.status === "hold" && (item.id === booking.id || (booking.series && item.series === booking.series))).map((item) => item.id);
  el.disabled = true;
  const pid = booking.pid;
  api
    .releaseHold(ids)
    .catch(() => {})
    .then(() => api.loadProvider(pid, true).catch(() => {}))
    .then(() => {
      S.payBack = null;
      S.payResume = null;
      S.slot = null;
      go("perfil", pid);
      toast("Listo: liberamos ese horario. Elegí otro.");
    });
});
// Paso 1 (v4): desde la pantalla de regreso de Mercado Pago sin sesión: ingresar y volver al turno
registerClick("payLogin", (ev, el, act) => {
  navigate("/ingresar?volver=" + encodeURIComponent("/turno/" + S.turnoId));
});
registerClick("refreshMine", (ev, el, act) => {
  // si volvió de Mercado Pago con el token, que también se consulte el pago (por si el aviso no llegó)
  if (S.payToken) {
    api.checkoutPoke(S.payToken);
  }
  api
    .myBookings()
    .then(render)
    .catch((err) => toast(errMsg(err)));
  return;
});
registerClick("verTurno", (ev, el, act) => {
  S.turnoId = +el.dataset.id;
  S.justBooked = false;
  go("turnoOk");
});
// 4/11 · Bloque 3: "Reservar" en el aviso de un turno ofrecido: al perfil del profesional, con ese día elegido
registerClick("offerBook", (ev, el, act) => {
  S.svc = 0;
  S.slot = null;
  // F1: el turno ofrecido es de una persona del equipo: arranca con ella
  S.staffPick = { pid: +el.dataset.id, id: el.dataset.st ? +el.dataset.st : null };
  go("perfil", el.dataset.id);
  S.day = /^\d{4}-\d\d-\d\d$/.test(el.dataset.d || "") ? el.dataset.d : null;
  render();
});
registerClick("goLocal", (ev, el, act) => {
  go("home");
});
// filtra la lista de clientes del panel mientras se escribe, sin volver a dibujar
registerInput("csearch", (ev) => {
  const query = ev.target.value.trim().toLowerCase();
  let shown = 0;
  document.querySelectorAll(".clist li").forEach((row) => {
    const match = !query || row.dataset.name.includes(query);
    row.hidden = !match;
    if (match) {
      shown++;
    }
  });
  const none = $("#cnone");
  if (none) {
    none.hidden = shown > 0;
  }
  return;
});
registerSubmit("fSearch", (ev) => {
  S.q = ($("#q").value || "").trim().slice(0, 60);
  S.list = null;
  render();
  return;
});
