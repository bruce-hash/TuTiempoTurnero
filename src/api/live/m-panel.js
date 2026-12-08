import { LM, liveApi } from "./index.js";
import { cfgToDb } from "../mapeo.js";
import { medioToDb } from "../../lib/medios.js";
import { saved } from "../saved.js";
import { sb } from "../../config.js";
import { TODAY, fromMin, localToIso, toMin } from "../../lib/fechas.js";
import { S } from "../../state.js";

// Escrituras del panel del prestador (agenda, clientes, caja, productos, gastos, avisos y horarios), todas por saved().
// Lo que crea una fila guarda su id en el objeto de la app.
Object.assign(LM, {
  // F1 · Empleados (D68): el equipo desde el panel. Cada una vuelve a leer el equipo de la base y devuelve lo que contestó
  // (los turnos futuros afectados, que el panel muestra para que la dueña decida: ninguna cancela ni mueve turnos)
  staffSave: (id, name, services) =>
    saved(sb.rpc("staff_save", { p_id: id || null, p_name: name, p_services: services })).then(async (res) => {
      await liveApi.loadStaff(S.me);
      return res;
    }),
  staffHoursSave: (id, own, rows) =>
    saved(sb.rpc("staff_hours_save", { p_staff: id, p_own: !!own, p_hours: rows || [] })).then(async (res) => {
      await liveApi.loadStaff(S.me);
      return res;
    }),
  staffSetActive: (id, active) =>
    saved(sb.rpc("staff_set_active", { p_staff: id, p_active: !!active })).then(async (res) => {
      await liveApi.loadStaff(S.me);
      return res;
    }),
  serviceStaffSet: (service, ids) =>
    saved(sb.rpc("service_staff_set", { p_service: service, p_staff: ids })).then(async (res) => {
      await liveApi.loadStaff(S.me);
      return res;
    }),
  // 7/11 · Feriados: Abro (true) / Cierro (false). Cierro devuelve lo mismo que block_days ({blocked, cancelled}).
  holidayDecide: (day, open) => saved(sb.rpc("holiday_decide", { p_day: day, p_open: open })),
  // 4/11 · Bloque 3: ofrecer un hueco libre a todos los seguidores (user null) o a uno. Devuelve {id, sent}.
  // F1: staff, de quién es el hueco (sin él, el único activo: con equipo la base pide staff_required)
  offerSlot: (day, from, to, user, staff) =>
    saved(
      sb.rpc("offer_slot", { p_starts: localToIso(day, from), p_ends: localToIso(day, to), p_user: user || null, p_staff: staff == null ? null : staff }),
    ),
  // F1 (D68 (5)): pasar un turno a otra persona del equipo (mismo horario; al cliente de la app le llega el aviso)
  reassignBooking: (booking, staff) => saved(sb.rpc("booking_reassign", { p_booking: booking.id, p_staff: staff })),
  // D45: eliminar de la lista (contacto a mano: se borra; cliente de la app: sale de Clientes), bloquear y desbloquear.
  // cancel: con turnos futuros, true los cancela con la devolución de siempre y false los deja.
  removeClient: (client, cancel) => saved(sb.rpc("remove_client", { p_client: client.id, p_cancel: cancel == null ? null : !!cancel })),
  blockClient: (user, cancel) => saved(sb.rpc("block_client", { p_user: user, p_cancel: cancel == null ? null : !!cancel })),
  unblockClient: (user) => saved(sb.rpc("unblock_client", { p_user: user })),
  markBooking: (booking, status) =>
    saved(
      sb.rpc("mark_booking", {
        p_booking: booking.id,
        p_status: status === "noshow" ? "no_show" : "done",
      }),
    ),
  // 10/11 · punto 4: deshacer «Asistió» (to: "confirmed" o "noshow"); nunca devuelve nada de Mercado Pago
  undoAttendance: (booking, to) =>
    saved(sb.rpc("undo_attendance", { p_booking: booking.id, p_to: to === "noshow" ? "no_show" : "confirmed" })),
  cancelProvider: (booking) =>
    saved(
      sb.rpc("cancel_by_provider", {
        p_booking: booking.id,
      }),
    ),
  // turno agendado a mano o bloqueo de horario (sin dinero: la política de la base no lo permite)
  addBooking: (booking) =>
    saved(
      sb
        .from("bookings")
        .insert({
          provider_id: S.me,
          client_name: booking.cliente,
          client_phone: booking.tel || null,
          service_name: booking.svc,
          source: booking.type === "block" ? "block" : "manual",
          status: "confirmed",
          starts_at: localToIso(booking.date, booking.time),
          ends_at: localToIso(booking.date, fromMin(toMin(booking.time) + booking.dur)),
          price: booking.price || 0,
          // F1: quién lo atiende (un bloqueo sin integrante es de todo el local)
          staff_id: booking.staff == null ? null : booking.staff,
        })
        .select("id")
        .single(),
    ).then((row) => {
      booking.id = row.id;
    }),
  delBooking: (booking) => saved(sb.from("bookings").delete().eq("id", booking.id)),
  upsertClient: (name, client) =>
    client.id
      ? saved(
          sb
            .from("provider_clients")
            .update({
              phone: client.tel || null,
              notes: client.notes || null,
              birthday: client.bday || null,
              profile: client.profile || {},
            })
            .eq("id", client.id),
        )
      : saved(
          sb
            .from("provider_clients")
            .insert({
              provider_id: S.me,
              name: name,
              phone: client.tel || null,
              notes: client.notes || null,
              birthday: client.bday || null,
              profile: client.profile || {},
            })
            .select("id")
            .single(),
        ).then((row) => {
          client.id = row.id;
        }),
  contacted: (names) =>
    saved(
      sb
        .from("provider_clients")
        .update({
          contacted_at: /* @__PURE__ */ new Date().toISOString(),
        })
        .eq("provider_id", S.me)
        .in("name", names),
    ),
  addWalk: (walk) =>
    saved(
      sb
        .from("walkins")
        .insert({
          provider_id: S.me,
          at: localToIso(walk.date || TODAY(), walk.hora),
          kind: walk.kind === "prod" ? "product" : "service",
          description: walk.svc,
          amount: walk.precio,
          tip: walk.propina || 0,
          method: medioToDb(walk.medio),
          client_name: walk.cliente || null,
          product_id: walk.pid || null,
          qty: walk.kind === "prod" ? walk.qty || 1 : null,
        })
        .select("id")
        .single(),
    ).then((row) => {
      walk.id = row.id;
    }),
  delWalk: (walk) => (walk.id ? saved(sb.from("walkins").delete().eq("id", walk.id)) : Promise.resolve()),
  // C25 (V4): editar algo cargado sin turno
  updWalk: (walk) =>
    walk.id
      ? saved(
          sb
            .from("walkins")
            .update({
              at: localToIso(walk.date || TODAY(), walk.hora),
              description: walk.svc,
              amount: walk.precio,
              method: medioToDb(walk.medio),
              client_name: walk.cliente || null,
            })
            .eq("id", walk.id),
        )
      : Promise.resolve(),
  // …y cómo se cobró el resto de un turno
  setRestMethod: (booking, medio) => saved(sb.rpc("set_rest_method", { p_booking: booking.id, p_method: medioToDb(medio) })),
  // V4b: el resto en uno o dos medios ([[medio, monto], …]); la base controla que no pase del resto
  setRestParts: (booking, parts) =>
    saved(sb.rpc("set_rest_parts", { p_booking: booking.id, p_parts: parts.map(([medio, amount]) => ({ method: medioToDb(medio), amount })) })),
  // C35 (V4): borrar un producto (las ventas y compras ya cargadas quedan, sin producto)
  delProduct: (prod) => (prod.id ? saved(sb.from("products").delete().eq("id", prod.id)) : Promise.resolve()),
  // 7/11: editar nombre y precios (las ventas y compras ya cargadas guardan su monto)
  editProduct: (prod) =>
    prod.id
      ? saved(sb.from("products").update({ name: prod.n, price: prod.p, cost: prod.cost == null ? null : prod.cost }).eq("id", prod.id))
      : Promise.resolve(),
  // 10/11 · punto 9: el stock lo cambia la base. La compra suma al stock y carga el gasto del mes juntos (product_buy);
  // devuelve el stock que quedó y el gasto
  buyProduct: (prod, qty, cost, expense) =>
    saved(sb.rpc("product_buy", { p_product: prod.id, p_qty: qty, p_cost: cost })).then((res) => {
      if (expense && res) {
        expense.id = res.expense_id;
      }
      return res;
    }),
  // «Ajustar stock» (roto, vencido, uso en el local): solo resta y queda anotado; no es venta ni gasto
  adjustStock: (prod, qty, reason) => saved(sb.rpc("product_adjust", { p_product: prod.id, p_qty: qty, p_reason: reason })),
  // el producto nuevo con su stock inicial y, con precio de compra, el gasto «Stock inicial» (product_add)
  addProduct: (prod, expense) =>
    saved(
      sb.rpc("product_add", {
        p_name: prod.n,
        p_price: prod.p,
        // C36: precio de compra (opcional)
        p_cost: prod.cost == null ? null : prod.cost,
        p_stock: prod.stock,
        p_min: prod.min,
      }),
    ).then((res) => {
      prod.id = res.id;
      if (expense) {
        expense.id = res.expense_id;
        expense.prodId = res.id;
      }
    }),
  addExpense: (expense) =>
    saved(
      sb
        .from("expenses")
        .insert({
          provider_id: S.me,
          concept: expense.c,
          amount: expense.m,
          category: expense.cat,
          spent_on: expense.d,
          product_id: expense.prodId || null,
          qty: expense.qty || null,
        })
        .select("id")
        .single(),
    ).then((row) => {
      expense.id = row.id;
    }),
  delExpense: (expense) => saved(sb.from("expenses").delete().eq("id", expense.id)),
  // C31: un gasto fijo nuevo o cambiado desde un mes ("AAAA-MM"), y dejar de repetirlo; después, los gastos de la base
  saveFixed: (item, fromYm) =>
    saved(sb.rpc("fixed_expense_save", { p_id: typeof item.id === "number" ? item.id : null, p_concept: item.c, p_category: item.cat, p_amount: item.m, p_from: fromYm + "-01" })).then(() =>
      liveApi.reloadExpenses(),
    ),
  stopFixed: (item, fromYm) => saved(sb.rpc("fixed_expense_stop", { p_id: item.id, p_from: fromYm + "-01" })).then(() => liveApi.reloadExpenses()),
  saveTemplate: (tpl) =>
    saved(
      sb.from("message_templates").upsert({
        provider_id: S.me,
        key: tpl.k,
        enabled: tpl.on,
        body: tpl.txt,
      }),
    ),
  // los horarios se reemplazan enteros: se borran los del prestador y se insertan los nuevos
  saveSettings: (conf) => {
    const rows = cfgToDb(S.me, conf);
    return saved(sb.from("provider_settings").upsert(rows.st))
      .then(() => saved(sb.from("provider_hours").delete().eq("provider_id", S.me)))
      .then(() => (rows.hours.length ? saved(sb.from("provider_hours").insert(rows.hours)) : null));
  },
  setGoal: (goal) =>
    saved(
      sb
        .from("provider_private")
        .update({
          monthly_goal: goal,
        })
        .eq("provider_id", S.me),
    ),
});
