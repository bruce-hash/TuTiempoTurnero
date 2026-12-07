// Mensajes para la gente: la clave es un código de error de la base (raise exception) o un pedazo del mensaje en
// inglés de Supabase Auth; errMsg busca la primera que aparezca en el error.
const ERRS = {
  login_required: "Ingresá para continuar.",
  slot_taken: "Ese horario se acaba de ocupar. Elegí otro.",
  slot_not_available: "Ese horario ya no está disponible.",
  online_booking_off: "Este profesional pausó los turnos online.",
  too_many_holds: "Tenés reservas sin pagar. Terminá de pagar o esperá 10 minutos.",
  service_not_found: "Ese servicio ya no existe.",
  provider_not_available: "Este perfil ya no está disponible.",
  // 13/11: lo que devuelve mp-create-preference cuando no se puede abrir el cobro (antes todo era «Algo salió mal»)
  hold_expired: "El horario ya se liberó. Elegí otro.",
  mp_error: "Mercado Pago no pudo abrir el cobro. Probá de nuevo en unos minutos.",
  pay_open_failed: "No pudimos abrir Mercado Pago. Probá de nuevo en unos minutos.",
  // y los de book_slot que no tenían texto propio (también terminaban en «Algo salió mal»)
  too_many_attempts: "Hiciste muchas reservas sin pagar en las últimas 24 horas. Probá de nuevo más tarde.",
  busy_retry: "Hay mucha gente reservando en este momento. Probá de nuevo en unos segundos.",
  bad_repeat: "Ese turno no se puede repetir así. Elegí otra opción.",
  bad_addon: "Uno de los adicionales ya no está disponible. Elegí de nuevo.",
  bad_pay: "Elegí cómo pagás el resto.",
  cannot_cancel: "Ese turno ya no se puede cancelar.",
  already_registered: "Ya tenés un perfil de profesional.",
  bad_dni: "El DNI tiene que tener 7 u 8 números, sin puntos.",
  // D65 (S11): el nombre del negocio no puede incluir estas palabras (la lista vive en la base)
  name_not_allowed: "Ese nombre no se puede usar: no puede incluir «TuTiempo», «Mercado Pago» ni «soporte».",
  dni_taken: "Ese DNI ya está registrado en otro negocio de TuTiempo. Si es tuyo, escribinos.",
  dni_too_many: "Probaste varios DNI hoy. Probá de nuevo mañana o escribinos.",
  dni_locked: "Tu DNI ya está verificado: para cambiarlo, escribinos.",
  dni_missing: "Falta el número de DNI: el profesional lo carga en su panel, en Perfil.",
  dni_photos_missing: "Faltan las fotos del DNI (frente y dorso): el profesional las sube en su panel, en Perfil.",
  bad_dni_file: "Subí una foto (JPG, PNG o WEBP) o un PDF.",
  category_required: "Elegí al menos un rubro.",
  delete_provider_first: "Primero eliminá tu perfil de profesional.",
  "Invalid login credentials": "Email o contraseña incorrectos.",
  "Email not confirmed": "Confirmá tu email: te mandamos un link.",
  "Token has expired or is invalid": "Código incorrecto o vencido. Pedí uno nuevo.",
  // 4/11: el código de reautenticación (cambiar contraseña)
  reauthentication_not_valid: "El código no es correcto o venció. Revisalo o pedí uno nuevo.",
  "invalid nonce": "El código no es correcto o venció. Revisalo o pedí uno nuevo.",
  reauthentication_needed: "Confirmá el cambio con el código que te mandamos por email.",
  "User already registered": "Ese email ya tiene cuenta. Ingresá o recuperá tu contraseña.",
  "Password should be at least": "La contraseña tiene que tener al menos 8 caracteres, con letras y números.",
  "Password should contain": "La contraseña tiene que tener letras y números.",
  weak: "Esa contraseña es muy común o apareció en filtraciones. Elegí otra.",
  "New password should be different": "La contraseña nueva tiene que ser distinta de la anterior.",
  // H30: CAPTCHA (Turnstile) sin resolver, o rechazado por Supabase Auth
  captcha_missing: "Completá la verificación de seguridad y probá de nuevo.",
  "captcha protection": "No pudimos comprobar la verificación de seguridad. Probá de nuevo.",
  "For security purposes": "Por seguridad, esperá un minuto antes de pedirlo de nuevo.",
  "rate limit": "Demasiados intentos. Esperá un rato y probá de nuevo.",
  "Auth session missing": "El link venció o ya se usó. Pedí uno nuevo.",
  "Signups not allowed": "Por ahora no se pueden crear cuentas nuevas.",
  "Unable to validate email address": "Ese email no es válido.",
  "Email link is invalid or has expired": "El link venció o ya se usó. Pedí uno nuevo.",
  cash_not_allowed: "Para este turno hay que pagar con Mercado Pago.",
  // D33: cuentas separadas
  business_account: "Las cuentas de negocio no pueden reservar. Para reservar, ingresá con tu cuenta personal.",
  client_history: "Esta cuenta ya se usó como cliente: el negocio va en una cuenta aparte.",
  provider_mp_not_connected: "Este profesional todavía no toma turnos online.",
  mp_not_connected: "Tu cuenta de Mercado Pago ya estaba desconectada.",
  note_required: "Escribí una nota que explique cómo se resolvió.",
  cannot_reprocess: "Ese pago ya no se puede reprocesar: sus turnos cambiaron o ya tiene una devolución.",
  cannot_retry: "Esa devolución ya no se puede reintentar.",
  too_many_cash: "Ya tenés 4 turnos para pagar en efectivo. Pagá este con Mercado Pago.",
  bad_photo_path: "No pudimos guardar la foto.",
  too_many_messages: "Llegaste al límite de mensajes por hoy. Probá mañana.",
  bad_message: "Escribí un mensaje (hasta 500 letras).",
  not_enough_stamps: "Todavía no tenés todos los sellos.",
  reward_not_available: "Este servicio no es el premio de la tarjeta.",
  stamp_today: "Ya le sumaste un sello a mano hoy.",
  client_without_app: "Este contacto no tiene la app: los sellos se guardan en su cuenta.",
  stamps_off: "Las tarjetas de sellos están apagadas.",
  bad_reward: "Elegí servicios tuyos para la tarjeta de sellos.",
  no_stamp_card: "Ese servicio no tiene tarjeta de sellos.",
  bad_stamp_goal: "Cada tarjeta lleva de 15 a 20 sellos.",
  forbidden: "No tenés permiso para hacer eso.",
  // 4/11 · Bloque 3: ofrecer un hueco a los seguidores (offer_slot)
  offer_repeated: "Ese horario ya lo ofreciste.",
  offer_taken: "Ese horario ya no está libre.",
  offer_past: "Ese horario ya pasó.",
  offer_limit: "Llegaste al límite de hoy: 5 ofertas a todos tus seguidores y 10 a seguidores puntuales. Mañana podés seguir.",
  not_follower: "Esa persona ya no te sigue.",
  // D45: lo que ve quien fue bloqueado (sin decir que lo bloquearon) y el aviso al profesional
  no_slots: "No hay turnos disponibles con este profesional.",
  follow_unavailable: "No se puede seguir a este profesional.",
  has_upcoming: "Tiene turnos reservados: elegí si los cancelás o los dejás.",
  // S19 / S01 (8/11): un negocio suspendido o pendiente no escribe a sus seguidores ni a sus clientes
  not_active: "Con tu negocio sin aprobar o suspendido no podés mandar avisos ni ofrecer turnos.",
  bad_offer: "Elegí un horario libre de los próximos días.",
  bad_commission: "La comisión tiene que estar entre 0% y 30%.",
  bad_site_url: "Escribí solo https:// y el dominio, sin barra al final ni nada después.",
  // 10/11 (D43): el motivo de la suspensión que ve el profesional
  reason_too_long: "El motivo puede tener hasta 280 letras.",
  empty_note: "Escribí la nota.",
  too_many_notes: "Ese profesional ya tiene demasiadas notas.",
  month_closed: "El mes está cerrado: reabrilo para cambiarlo.",
  // 10/11 · punto 4 (deshacer «Asistió») y punto 8 (la Caja de los últimos 7 días)
  day_closed: "La caja de ese día está cerrada: volvé a abrirla para corregirla.",
  stamp_redeemed: "No se puede deshacer: el cliente ya usó el sello de este turno en un canje.",
  day_too_old: "Esa caja es de hace más de 7 días: solo se puede ver.",
  // 10/11 · punto 7: marcar «Asistió» o «No vino»
  too_early: "Todavía falta para ese turno: «Asistió» y «No vino» se marcan desde 12 horas antes.",
  bad_state: "Ese turno ya cambió (se canceló, se marcó o sigue esperando el pago). Mirá la Agenda de nuevo.",
  not_done: "Primero marcá «Asistió»: el resto se anota en un turno atendido.",
  period_not_over: "Todavía no terminó: se cierra cuando termina.",
  already_closed: "Ya estaba cerrado.",
  year_closed: "El año está cerrado: reabrí el año primero.",
  bad_amount: "Escribí un monto válido.",
  empty_concept: "Escribí el concepto.",
  bad_day: "Fecha inválida.",
  // 10/11 · punto 9: el stock lo lleva la base (compra, venta, ajuste)
  no_stock: "No alcanza el stock de ese producto. Revisalo en Productos.",
  stock_locked: "El stock cambia solo con una compra, una venta o un ajuste.",
  product_not_found: "Ese producto ya no está en tu lista.",
  bad_qty: "Escribí la cantidad con números enteros (1 o más).",
  bad_reason: "Elegí el motivo: roto, vencido o uso en el local.",
  // gastos fijos (C31, D44): se cambian solo desde el mes actual y desde «Gastos fijos»
  bad_month: "Los gastos fijos se cambian desde el mes actual en adelante.",
  fixed_expense: "Ese gasto es fijo: cambialo desde «Gastos fijos».",
  // F1 · Empleados (D68)
  staff_has_bookings: "Tiene turnos por delante: primero pasalos a otra persona del equipo o cancelalos.",
  // 3d (D49): cuentas de Mercado Pago de los integrantes
  staff_has_paid_bookings: "Tiene turnos pagados por delante cobrados en su cuenta de Mercado Pago: primero cancelalos (se devuelven desde su cuenta).",
  account_has_paid_bookings: "Hay turnos pagados por delante cobrados en esa cuenta: no se puede desconectar hasta que pasen o se cancelen.",
  secondary_off: "Por ahora, todas las señas se cobran en tu cuenta de Mercado Pago.",
  staff_is_owner: "Tus turnos se cobran en tu cuenta de Mercado Pago.",
  last_staff: "Tiene que quedar al menos una persona que atienda.",
  service_without_staff: "Cada servicio tiene que quedar con al menos una persona que lo haga.",
  name_taken: "Ya hay alguien del equipo con ese nombre. Agregale la inicial del apellido.",
  too_many_staff: "El equipo puede tener hasta 20 personas que atienden.",
  bad_name: "Escribí el nombre.",
  bad_hours: "Revisá los horarios: cada franja tiene que terminar después de empezar y no pisarse con la otra.",
  staff_required: "Elegí quién atiende.",
  staff_unavailable: "Esa persona ya no atiende en este negocio. Elegí otra.",
  staff_no_service: "Esa persona no hace ese servicio.",
  same_staff: "Ese turno ya es con esa persona.",
  outside_hours: "Ese horario queda fuera del horario de esa persona.",
  not_reassignable: "Ese turno ya no se puede pasar a otra persona.",
  bad_staff: "Esa persona no es de tu equipo.",
  // F3 (D71): reservas sin cuenta (guest_limit no dice por qué: tope o email de una cuenta de negocio)
  guests_off: "Por ahora no se puede reservar sin cuenta acá. Ingresá o creá una cuenta para reservar.",
  guest_limit: "No pudimos tomar esta reserva sin cuenta. Ingresá o creá una cuenta para reservar.",
  guest_needs_deposit: "Este servicio no se puede reservar sin cuenta. Ingresá o creá una cuenta.",
  bad_guest_name: "Escribí tu nombre y tu apellido.",
  bad_guest_phone: "Revisá el celular: con la característica, sin el 0 ni el 15.",
  bad_guest_email: "Revisá el email.",
  has_bookings: "Primero cancelá los turnos que tenés por delante.",
};
export function errMsg(err) {
  const text = (err && (err.message || err.error_description || err.msg)) || String(err || "");
  for (const key in ERRS) {
    if (text.includes(key)) {
      return ERRS[key];
    }
  }
  if (/Failed to fetch|NetworkError|network/i.test(text)) {
    return "Sin conexión. Revisá internet y probá de nuevo.";
  } else {
    return "Algo salió mal. Probá de nuevo en un momento.";
  }
}
