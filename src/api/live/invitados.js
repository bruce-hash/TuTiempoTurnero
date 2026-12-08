// F3 etapa 1 (D51, D71): la reserva sin cuenta en vivo. Sin sesión: la reserva y el cobro pasan por la Edge Function
// guest-booking (la base valida todo); lo demás, con el token del enlace, por funciones que puede llamar cualquiera
// (guest_reservation, guest_cancel, guest_forget): un token inválido o vencido da siempre el mismo resultado.
import { call } from "../saved.js";
import { sb } from "../../config.js";
import { isStandalone } from "../../lib/pwa.js";

// el código de error de la Edge Function (nunca su texto)
async function fn(body) {
  const res = await sb.functions.invoke("guest-booking", { body: { ...body, app: isStandalone() } });
  if (res.error || !res.data || !res.data.init_point) {
    const why = await res.error?.context?.json?.().catch(() => null);
    throw new Error((why && why.error) || "pay_open_failed");
  }
  return res.data;
}

export const liveInvitados = {
  guestBook: (data) => fn({ action: "book", ...data }),
  guestPay: (token) => fn({ action: "pay", token }),
  guestReservation: (token) => call(sb.rpc("guest_reservation", { p_token: token })),
  guestCancel: (token, booking) => call(sb.rpc("guest_cancel", { p_token: token, p_booking: booking })),
  guestForget: (token) => call(sb.rpc("guest_forget", { p_token: token })),
};
