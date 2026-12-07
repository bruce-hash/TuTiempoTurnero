import { PAGE } from "../config.js";
import { activity, norm, rot } from "../lib/prestadores.js";
import { CATS, catInfo } from "../lib/rubros.js";
import { P, store } from "../store.js";
import { S } from "../state.js";
import { demoFollowers } from "../demo/seguidores.js";
import { hoursUntil } from "../lib/fechas.js";

// Modo demo: el listado y los conteos salen de los datos de ejemplo en memoria; el resto no hace nada (api.m.* son
// funciones vacías y las pantallas cambian los datos directamente cuando no es LIVE).
export const demoApi = {
  live: false,
  async counts() {
    const isActive = (prov) => !prov.deleted && (prov.status || "active") === "active";
    const counts = {};
    CATS.forEach(([cat]) => (counts[cat] = P.filter((prov) => isActive(prov) && prov.cats.includes(cat)).length));
    counts.todos = P.filter(isActive).length;
    return counts;
  },
  async listProviders({ cat: cat, q: query, after: offset }) {
    const needle = norm(query || "");
    let list = P.filter(
      (prov) => !prov.deleted && (prov.status || "active") === "active" && (cat === "todos" || prov.cats.includes(cat)),
    );
    if (needle) {
      list = list.filter((prov) =>
        norm(
          prov.name +
            " " +
            prov.addr +
            " " +
            prov.svcs.map((svc) => svc[0]).join(" ") +
            " " +
            prov.cats.map((id) => catInfo(id).name).join(" "),
        ).includes(needle),
      );
    }
    list = list.sort((left, right) => activity(right) - activity(left) || rot(left.id) - rot(right.id));
    const from = offset || 0;
    return {
      items: list.slice(from, from + PAGE),
      next: from + PAGE < list.length ? from + PAGE : null,
      total: list.length,
    };
  },
  async loadProvider() {},
  // F1: en la demo el equipo está en memoria (src/lib/equipo.js)
  async loadStaff() {},
  // D33: en la demo, el historial de cliente sale de sus turnos y de a quién sigue
  async clientHistory() {
    const bookings = store.BOOK.filter((booking) => booking.mine).length;
    const follows = Object.values(S.followingBy || {}).filter(Boolean).length;
    return { bookings, follows, reviews: 0, any: bookings + follows > 0 };
  },
  async myBookings() {},
  async book() {
    return null;
  },
  async session() {
    return null;
  },
  // Paso 1: en la demo no hay Mercado Pago (la reserva se confirma sin salir de la app)
  async checkoutStatus() {
    return null;
  },
  async checkoutPoke() {},
  async payHold() {},
  async releaseHold() {},
  // Bloque C: en la demo no hay notificaciones push
  async pushRegistered() {
    return false;
  },
  async pushSubscribeQuiet() {},
  async pushTest() {
    return null;
  },
  async pushTestStatus() {
    return { status: "gone" };
  },
  // 4/11 · Bloque 3: seguidores de ejemplo (el número sigue siendo el de la demo)
  async followers() {
    store.FOLLOWERS = demoFollowers();
    return store.FOLLOWERS;
  },
  async myOffers() {},
  // 4/11 · Bloque 4: en la demo no hay ventas guardadas de otros días
  async walkinsOn(day) {
    store.WALKDAY[day] = store.WALKDAY[day] || [];
    return store.WALKDAY[day];
  },
  async refreshCommunity() {
    return false;
  },
  async providerIdBySlug(slug) {
    const prov = P.find((item) => item.slug === slug);
    return prov ? prov.id : null;
  },
  // 10/11: en la demo no hay base: el aviso de deshacer «Asistió» usa lo que sabe la app
  async undoCheck() {
    return null;
  },
  // 10/11 · punto 8: en la demo no hay registro de cambios de la caja
  async cashDay() {
    return null;
  },
  // F3 (D71): en la demo, el invitado y su enlace viven en memoria (store.GUESTS, token → datos y turnos); los turnos, en
  // store.BOOK. La reserva la crea la acción (src/actions/invitados.js), como las demás reservas de la demo.
  async guestReservation(token) {
    const guest = (store.GUESTS || {})[token];
    const prov = guest && !guest.gone && P.find((item) => item.id === guest.pid);
    if (!prov) {
      return null;
    }
    const bookings = guest.ids.map((id) => store.BOOK.find((item) => item.id === id)).filter(Boolean);
    return {
      first_name: guest.first,
      email: guest.email.replace(/^(.)[^@]*(@.*)$/, "$1•••$2"),
      provider: { id: prov.id, name: prov.name, slug: prov.slug, address: prov.addr, active: true, phone: prov.tel || null },
      bookings: bookings.map((item) => ({
        id: item.id,
        service: item.svc,
        staff_name: item.staffName || null,
        day: item.date,
        time: item.time,
        status: item.status === "cancelled" ? "cancelled_client" : item.status,
        price: item.price,
        deposit: item.paid,
        paid: item.paid,
        rest: Math.max(item.price - item.paid, 0),
        pay_method: item.pay,
        amount_due: 0,
        hold_expires_at: null,
        can_cancel: item.status === "confirmed" && hoursUntil(item) > 0,
        can_pay: false,
      })),
    };
  },
  async guestCancel(token, id) {
    const guest = (store.GUESTS || {})[token];
    const item = guest && !guest.gone && guest.ids.includes(id) && store.BOOK.find((booking) => booking.id === id);
    if (!item || item.status !== "confirmed" || hoursUntil(item) <= 0) {
      throw new Error("cannot_cancel");
    }
    item.status = "cancelled";
    return { status: "cancelled", kept_by_provider: item.paid };
  },
  async guestForget(token) {
    const guest = (store.GUESTS || {})[token];
    if (!guest || guest.gone) {
      throw new Error("not_found");
    }
    if (guest.ids.some((id) => store.BOOK.some((item) => item.id === id && item.status === "confirmed" && hoursUntil(item) > 0))) {
      throw new Error("has_bookings");
    }
    guest.gone = true;
    guest.ids.forEach((id) => {
      const item = store.BOOK.find((booking) => booking.id === id);
      if (item) {
        item.cliente = "Cliente eliminado";
        item.tel = "";
      }
    });
    return { status: "forgotten" };
  },
  // en la demo Finanzas sale de lo que está en memoria
  async finance() {
    return store.FIN;
  },
  m: new Proxy(
    {},
    {
      get: () => async () => {},
    },
  ),
};
