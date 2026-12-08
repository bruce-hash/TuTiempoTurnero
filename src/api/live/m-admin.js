import { LM } from "./index.js";
import { saved } from "../saved.js";
import { sb } from "../../config.js";

// Escrituras del administrador (todas por funciones de la base que verifican el rol) y, al final, sellos y
// mensajes del prestador a sus clientes.
Object.assign(LM, {
  // 7/11 · Feriados: corregir, borrar, confirmar el año y volver a traer la lista de la fuente
  adminHolidaySave: (day, name, kind) => saved(sb.rpc("admin_holiday_save", { p_day: day, p_name: name, p_kind: kind })),
  adminHolidayDelete: (day) => saved(sb.rpc("admin_holiday_delete", { p_day: day })),
  adminHolidaysConfirm: (year) => saved(sb.rpc("admin_holidays_confirm", { p_year: year })),
  adminHolidaysFetch: () => saved(sb.rpc("admin_holidays_fetch")),
  // D34: comisión de TuTiempo (% del precio del turno) y % de Mercado Pago por plazo
  adminSetFees: (pct, mp) =>
    saved(
      sb.rpc("admin_set_fees", {
        p_commission: pct,
        p_instant: mp.instant,
        p_d10: mp.d10,
        p_d18: mp.d18,
        p_d35: mp.d35,
      }),
    ),
  adminSetSiteUrl: (url) => saved(sb.rpc("admin_set_site_url", { p_url: url })),
  adminSetRequireDni: (on) => saved(sb.rpc("admin_set_require_dni", { p_on: on })),
  // C29: tarjetas de sellos para toda la plataforma
  adminSetStamps: (on) => saved(sb.rpc("admin_set_stamps", { p_on: on })),
  // 3d (D58): cuentas de Mercado Pago de los integrantes, para toda la plataforma
  adminSetSecondary: (on) => saved(sb.rpc("admin_set_secondary_accounts", { p_on: on })),
  // F3 (D71): las reservas sin cuenta para toda la plataforma (apagadas por defecto)
  adminSetGuests: (on) => saved(sb.rpc("admin_set_guests", { p_on: on })),
  // D62 (S04): cuántas reservas sin pagar de cuentas nuevas por negocio y desde cuántos días una cuenta deja de ser nueva
  adminSetNewHolds: (max, days) => saved(sb.rpc("admin_set_new_holds", { p_max: max, p_days: days })),
  // C41/C42 (V6): "Avisarle" a un prestador activo sin Mercado Pago (aviso en la app y push; uno por día)
  // v2 (3/11): con el texto que eligió el admin (si no, el de siempre)
  adminNudgeMp: (prov) => saved(sb.rpc("admin_nudge_mp", { p_provider: prov.id, p_body: prov.body || null })),
  // v2 (3/11): avisos del panel de TuTiempo vistos o borrados (admin_alert_marks)
  adminAlertMark: ({ keys, dismiss }) => saved(sb.rpc("admin_alert_mark", { p_keys: keys, p_dismiss: !!dismiss })),
  // 10/11 (D43): al suspender, el motivo que ve el profesional (opcional)
  adminSetProvider: (providerId, status, verified, reason) =>
    saved(
      sb.rpc("admin_set_provider", {
        pid: providerId,
        p_status: status,
        p_verified: verified,
        p_reason: reason || null,
      }),
    ),
  adminAddNote: (providerId, body) =>
    saved(
      sb.rpc("admin_add_note", {
        pid: providerId,
        p_body: body,
      }),
    ),
  adminDelNote: (noteId) =>
    saved(
      sb.rpc("admin_delete_note", {
        p_id: noteId,
      }),
    ),
  adminRefundRetry: (refundId) => saved(sb.rpc("admin_refund_retry", { p_refund: refundId })),
  adminRefundCreate: (paymentId, amount, note) =>
    saved(sb.rpc("admin_refund_create", { p_payment: paymentId, p_booking: null, p_amount: amount, p_note: note })),
  adminReprocess: (paymentId, note) => saved(sb.rpc("admin_reprocess", { p_payment: paymentId, p_note: note })),
  adminResolve: (kind, id, note) => saved(sb.rpc("admin_resolve", { p_kind: kind, p_id: id, p_note: note })),
  adminDeleteProvider: (providerId) =>
    saved(
      sb.rpc("admin_delete_provider", {
        pid: providerId,
      }),
    ),
  adminClose: (kind, period) =>
    saved(
      sb.rpc("admin_close", {
        p_kind: kind,
        p_period: period,
      }),
    ),
  adminReopen: (kind, period) =>
    saved(
      sb.rpc("admin_reopen", {
        p_kind: kind,
        p_period: period,
      }),
    ),
  adminAddExp: (day, concept, amount) =>
    saved(
      sb.rpc("admin_add_expense", {
        p_day: day,
        p_concept: concept,
        p_amount: amount,
      }),
    ),
  adminDelExp: (expenseId) =>
    saved(
      sb.rpc("admin_delete_expense", {
        p_id: expenseId,
      }),
    ),
  // D44: cambiar un gasto variable; crear, cambiar o dejar de repetir un gasto fijo desde el mes actual (ym = AAAA-MM)
  adminUpdExp: (expenseId, concept, amount) =>
    saved(sb.rpc("admin_update_expense", { p_id: expenseId, p_concept: concept, p_amount: amount })),
  adminFixedSave: (fixedId, concept, amount, ym) =>
    saved(sb.rpc("admin_fixed_save", { p_id: fixedId, p_concept: concept, p_amount: amount, p_from: ym + "-01" })),
  adminFixedStop: (fixedId, ym) => saved(sb.rpc("admin_fixed_stop", { p_id: fixedId, p_from: ym + "-01" })),
  // fotos del DNI de un prestador: enlaces firmados que vencen a los 5 minutos
  adminDni: async (userId) => {
    const res = await sb.storage.from("dni").list(userId, {
      limit: 10,
    });
    if (res.error) {
      throw res.error;
    }
    // URL firmada de 2 minutos por archivo: se piden al tocar "Ver DNI" y no se guardan
    const urls = [];
    for (const file of res.data || []) {
      const signed = await sb.storage.from("dni").createSignedUrl(userId + "/" + file.name, 120);
      if (signed.data) {
        urls.push({
          side: file.name.startsWith("frente-") ? "Frente" : file.name.startsWith("dorso-") ? "Dorso" : "Archivo",
          url: signed.data.signedUrl,
        });
      }
    }
    return urls;
  },
  giveStamp: (client, svcId) =>
    saved(
      sb.rpc("give_stamp", {
        p_client: client.id,
        p_service: svcId,
      }),
    ),
  redeemStamps: (client, svcId) =>
    saved(
      sb.rpc("redeem_stamps", {
        p_client: client.id,
        p_service: svcId,
      }),
    ),
  // goals: { idServicio: sellos para el premio }; sin valor, el servicio no da sellos
  saveStampGoals: (prov, goals) =>
    Promise.all(
      prov.svcs
        .filter((svc) => svc[4])
        .map((svc) =>
          saved(
            sb
              .from("services")
              .update({
                stamp_goal: goals[svc[4]] || null,
              })
              .eq("id", svc[4]),
          ),
        ),
    ),
  sendMessages: (clientIds, body) =>
    saved(
      sb.rpc("send_client_messages", {
        p_client_ids: clientIds,
        p_body: body,
      }),
    ),
  // v2: borrar avisos de Mis turnos (los ids, o null = todos los leídos); quedan en la base, fuera de la lista
  dismissMessages: (ids) => saved(sb.rpc("dismiss_messages", { p_ids: ids })),
  // marcar como leídos no es importante: si falla no se avisa
  readMessages: () =>
    sb.rpc("mark_messages_read").then(
      () => {},
      () => {},
    ),
});
