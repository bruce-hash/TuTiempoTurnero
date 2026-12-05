# Funcionalidad 3 · Reservas sin cuenta (invitados)

**Fecha:** 29/11/2026
**Base del análisis:** rama `developer`, commit `9a5e6f0`. Producción en https://tutiempo.com.ar.
**Estado: análisis y propuesta; nada de esto está implementado.**
**Actualizado:** 4/12/2026, con las decisiones del cliente D51 (sin CAPTCHA) y D52 (orden de implementación).
**Rutas:** relativas a la raíz del repo. `mig/X` = `supabase/migrations/X`.
**Documentación de Mercado Pago:** lo que se dice de Mercado Pago va con la página oficial (en español) y su veredicto
(confirmada, parcial o no figura). Las páginas se consultaron el 29/11/2026, con copias bajadas ese día **fuera del repo**.
Los ids `MP-n` son los de la tabla de fuentes de `docs/analisis/funcionalidad-multiples-mercado-pago.md`.

> **Sobre los nombres.** El pedido del cliente habla de "modelos", "controladores", "servicios", "Form Requests",
> "policies" y "componentes Livewire". TuTiempo no es Laravel y no tiene nada de eso. Las equivalencias son:
> - modelos → tablas de Postgres, con sus claves foráneas y checks;
> - controladores y servicios → funciones SQL `security definer` que la app llama por RPC, y Edge Functions de Deno;
> - Form Requests → checks, constraints y `raise exception` en SQL, más las validaciones de `src/lib` y `src/actions`;
> - policies y middleware → RLS, grants y `auth.uid()`, `my_provider()`, `is_admin()`;
> - componentes → vistas de `src/views`, acciones de `src/actions` y piezas de `src/ui`.
>
> Desde acá uso solo los nombres reales.

---

## Decisión del cliente (4/12/2026, D51)

**Sin CAPTCHA.** Nada de Turnstile en la reserva del invitado (ni en «Reenviarme el enlace» de la etapa 2). El freno
contra abusos queda en tres cosas:
- **Seña obligatoria:** no hay reserva sin cuenta sin pagar la seña. Un servicio de precio 0 no se ofrece sin cuenta
  (F3-3 (a), §2.5).
- **Los límites de la decisión 36:**
  - por email y por celular: 2 turnos esperando pago y 6 intentos por día;
  - por negocio: 3 turnos esperando pago, más algunos por cada empleado activo, con un máximo (F3-4 y X-2 (b)).
    **El número máximo sigue pendiente.**
- **Retención corta del horario mientras paga:** hoy el hold dura 10 minutos, igual que con cuenta
  (`comision_total.sql:117-121`).

**Riesgo, dicho con honestidad:** sin CAPTCHA, alguien con muchos emails y celulares inventados puede ocupar horarios 10
minutos sin pagar. El tope por negocio limita cuántos a la vez, pero también puede trabar las reservas sin cuenta de ese
negocio mientras dura. Si pasa, el profesional las apaga (interruptor por negocio) y se puede volver a evaluar el CAPTCHA
(§16, riesgos 6 y 7).

El orden de implementación lo fija D52 (§19): refuerzo de Mercado Pago → F1 → cuentas secundarias (D49) → F3 apagado →
cobro real de prueba → prender F3. Las dos se registran en `docs/01-decisiones.md` como D51 y D52.

---

## 0. Resumen ejecutivo y recomendación

Hoy no se puede reservar sin sesión, y no es por un único control: la sesión se pide en toda la cadena.
- `book_slot` corta con `login_required` (`mig/20261103040000_comision_total.sql:44`).
- `mp-create-preference` exige sesión y que el turno sea del usuario (`supabase/functions/mp-create-preference/index.ts:11-12,21`).
- `cancel_by_client` filtra por `client_id = auth.uid()` (`mig/20261001000004_functions.sql:374`).
- Los avisos al cliente dependen de una cuenta: `client_messages.user_id not null` (`mig/20261001000001_schema.sql:338`),
  `email_outbox.user_id not null` (`mig/20261026033854_emails.sql:55`) y `emails_due` con `join auth.users`
  (`mig/20261111140000_reservas_al_profesional.sql:117`).

A favor: `bookings.client_id` ya acepta null (`schema.sql:161`), y ya hay un token sin sesión guardado como hash
(`mp_checkouts`, `checkout_open`, `checkout_status`: `mig/20261031120000_avisos_mp.sql:70-120`).

**Recomendación (PROPUESTA), en dos etapas:**
- **Etapa 1 (reservar, ver y cancelar).**
  - El turno de un invitado es un turno `source='app'` común: `client_id = null` y una columna nueva, `bookings.guest_id`,
    que apunta a `booking_guests` (nombre, apellido, celular, email).
  - Los enlaces de gestión van en `guest_links`, que guarda solo el sha256. Hay dos clases de enlace:
    - el del navegador, que se entrega una vez al reservar;
    - el del email, uno solo por fila de `email_outbox`, derivado por HMAC en `email-send`, así que los reintentos llevan
      el mismo enlace.
  - `book_slot` se parte en un núcleo interno, `book_slot_core`, **uno solo para F1, F2 y F3**, con la firma de
    `docs/analisis/impacto-arquitectonico.md` §2.2.4 (incluye `p_staff`, el integrante de F1). Lo crea el bloque R0 sin
    cambio de comportamiento; F3 lo llama con `p_staff` y no le agrega lógica de integrantes (IMP I-1, I-11).
  - Una Edge Function nueva, `guest-booking`, hace todo el pedido: reserva con `guest_book(…, p_staff)` y abre el cobro
    con el mismo código que `mp-create-preference` (extraído a `_shared/preferencia.ts`), con la cuenta que cobra que el
    turno ya tiene guardada (D49, D50; §19).
  - Anti-abuso (D51, sin CAPTCHA): la seña obligatoria (el pago es la barrera; sin reserva de invitado con seña 0), los
    límites con candado, el hold de 10 minutos e idempotencia por `request_id`. Las lecturas y la cancelación con el
    token no llevan tope, con su justificación (§2.5).
  - Todo detrás de un interruptor global, `app_settings.guests_on`, apagado por defecto. **Prenderlo tiene condiciones**
    (§19): el cobro real (decisión 20), los textos legales (decisión 17) y la retención y el borrado de los datos del
    invitado resueltos (decisión 15, Ley 25.326).
- **Etapa 2.** Pasar las reservas a una cuenta (solo con el token, decisión 14), «Cerrar los otros enlaces», reenviar el
  enlace y, si la decisión 15 no los trae a la etapa 1, el borrado y la retención con anonimización.

**Sin usuarios ficticios** en `auth.users`. **Sin "modificar" en la etapa 1:** hoy nadie puede mover un turno (F02). El
esbozo de `move_booking`, con su costo y dónde entraría, está en §2.7 (decisión 8).

**Orden (D52):** refuerzo de Mercado Pago (F2 Etapa 1) → F1 → cuentas secundarias (D49) → F3 apagado → cobro real de
prueba → prender F3. El refactor R0 sigue entre el refuerzo y F1 (`docs/analisis/plan-implementacion.md` §3.1). Como F3
llega después de las cuentas secundarias, el invitado usa la misma resolución de la cuenta que cobra que las reservas con
cuenta. Ver §19.

Antes de programar hacen falta decisiones de negocio (§18; D51 ya decidió el CAPTCHA, el precio 0 y los límites salvo el
máximo por negocio). Las principales que quedan:
- email obligatorio;
- mandar emails a direcciones sin confirmar, lo que cambia D25;
- el máximo del tope por negocio (D51 lo deja pendiente);
- cuánto vive el enlace;
- qué pasa con un cliente bloqueado (D45) y con una cuenta de negocio (D33);
- la retención y el borrado de los datos del invitado, y si van antes de prender `guests_on`;
- si se hace «modificar» (F02, §2.7);
- el cambio de Términos y Privacidad;
- la prueba con un cobro real de Mercado Pago.

---

## 1. Problema actual (cómo funciona hoy)

### 1.1 Personas y turnos
- **Una persona es un usuario de `auth.users`.** `handle_new_user` le crea perfil y billetera (`mig/20261001000002_triggers.sql:23-38`).
- **`bookings`** (`schema.sql:157-191`):
  - `client_id uuid` acepta null, con `on delete set null` (`:161`);
  - `client_name ≤ 80` y `client_phone ≤ 40` (`:162-163`);
  - no tiene columna de email;
  - `source in ('app','manual','block')` (`:165`);
  - exclusión `bookings_no_overlap` sobre `(provider_id, during)` para `hold`, `confirmed` y `done` (`:190-191`).
- **En la práctica `client_id` siempre está en los turnos de la app:** lo pone `book_slot` con `uid := auth.uid()`
  (`comision_total.sql:35,117-121`).
- **Ya hay turnos `app` con `client_id` null:** los de quien borró su cuenta. `delete_my_account` los deja como
  «Cliente eliminado», borra el celular y borra `auth.users` (`functions.sql:559-572`). Por eso hoy `app` + `client_id null`
  significa "cuenta eliminada", y un invitado necesita una marca propia.
- **Los turnos `manual` y `block` llevan `client_id null`**, como exige la política `bookings_manual` (`mig/20261001000003_security.sql:135-138`).

### 1.2 Cómo se crea un turno (`book_slot`, `comision_total.sql:29-143`)
- Controles de entrada:
  - sesión (`:44`) y medio de pago `mp|cash|reward` (`:45`);
  - serie de hasta 4 turnos (`:46-47`) y adicionales (`:48`, `:63-71`);
  - servicio activo, profesional activo y reserva online prendida (`:49-54`).
- **Anti-abuso por cuenta, sin candado:** como mucho 5 holds vivos (`:56-58`) y 20 intentos en 24 h (`:59-61`), con `client_id = uid`.
  No tiene prueba: `pruebas/test_db.py:242` es `ok("demasiados holds bloqueados", True)`.
- **Preguntas previas** (`p_intake`): se limpian y se guardan (`:31`, `:73-80`).
  - **Hallazgo aparte:** la app en vivo manda siempre `p_intake: {}` (`src/api/live/admin.js:193`).
  - La consulta de la Agenda no pide la columna `intake` (`src/api/live/panel.js:33-35`), aunque `bookingFromDb` la lee (`:80`).
  - O sea: hoy, en vivo, las respuestas no llegan al profesional ni con cuenta. Hay que corregirlo aparte.
- Nombre del turno = `profiles.full_name` (`:83`). El celular no se guarda en los turnos de la app.
- Disponibilidad: `slot_fits` (D31), aviso mínimo y días hacia adelante (`:101-107`).
- Dinero y alta:
  - precio, seña y `charge_parts` (`:109-115`);
  - insert en `hold` por 10 minutos (`:117-121`); una carrera termina en `slot_taken` (`:122-123`).
- Si hay que cobrar y el profesional no puede: `provider_mp_not_connected` (`:130`).
- **Total 0** (premio de sellos, o un servicio de precio 0): confirma en el momento, con `link_client` y `notify_booking` (`:133-139`).
- La seña es fija del 30% para todos (D06, `docs/01-decisiones.md:12`). La fuerza el trigger `ps_fixed_deposit`
  (`mig/20261106150000_profesional_4_11.sql:17-32`).

### 1.3 Triggers de la reserva atados a la cuenta
- **D33:** `block_business_client` (`mig/20261102150000_cuentas_separadas.sql:31-49`). Con `client_id` null no frena nada.
- **D45:** `bookings_blocked` (`mig/20261110190000_eliminar_bloquear.sql:77-85`) y `client_blocks` (`:25-30`) van por `user_id`.
  D45 bloquea «solo a quien tiene cuenta» (`docs/01-decisiones.md:51`).
- **Avisos al profesional** (`bookings_provider_notice`, `reservas_al_profesional.sql:34-56`; `bookings_push`,
  `mig/20261111130000_aviso_reserva_tarde.sql:5-17`): usan `client_name`, **así que ya andan sin cuenta**.

### 1.4 Pago
- `mp-create-preference`:
  - pide sesión (`index.ts:11-12`), y que el turno sea de ese usuario, esté en `hold` y no haya vencido (`:21`);
  - monto desde la base (`:28-30`) y cuenta activa del profesional (`:35-41`);
  - `checkout_open` le da el token de regreso (`:48`) y las `back_urls` van a `/turno/<id>?pago=<token>` (`:52`). Tienen
    que ser https: la API descarta una URL http y deja el campo vacío (confirmada, referencia de «Crear preferencia»,
    https://www.mercadopago.com.ar/developers/es/reference/online-payments/checkout-pro-preferences/preferences/create-preference/post,
    consultada el 29/11/2026). La vuelta es un GET que agrega `payment_id`, `status`, `external_reference` y
    `merchant_order_id` (https://www.mercadopago.com.ar/developers/es/docs/checkout-pro-preferences/configure-back-urls);
    cómo se combinan con una query propia (`?pago=…&mp=…`) no figura en la doc: anda en producción;
  - `auto_return: "approved"` (`:64`) es más acotado de lo que parece (parcial): según la misma referencia, la redirección
    automática es solo para compras aprobadas con tarjeta de crédito, y la guía de `back_urls` dice que tarda hasta 40
    segundos. Con otro medio, o si el comprador cierra antes, puede no haber vuelta. Por eso la confirmación no depende de
    la vuelta (`mp-webhook`, `mp-reconcile`, B1), y para el invitado vale lo mismo;
  - `payer.email = user.email` (`:67`) y `metadata.user_id` (`:69`). `payer` y `payer.email` son opcionales: en la
    referencia de «Crear preferencia» solo `items` (y sus `id`, `title`, `quantity`, `unit_price`) llevan REQUIRED
    (confirmada, MP-8b, misma URL);
  - idempotencia con `pref-<ids>` (`:73`).
- La confirmación no necesita sesión. `mp-webhook` y `mp-reconcile` llaman a la RPC `confirm_payment`
  (`processPayment`, `supabase/functions/_shared/pago.ts:57-61`; `mp-reconcile` usa el mismo `processPayment`,
  `mp-reconcile/index.ts:90`). La vigente (`mig/20261025200359_cobros_revision.sql:32-69`) corre `confirm_payment_core`
  (`mig/20261110175000_cuenta_suspendida.sql:403-527`) dentro de `begin … exception when others` (`cobros_revision.sql:51-68`):
  - `confirm_payment_core` toma `uid := min(client_id)` (`:417`);
  - llama a `link_client` solo con `uid` (`:523`) y a `notify_booking(first_ok,'conf')` siempre (`:524`), **sin capturar
    errores dentro del núcleo**. Un error ahí no llega al webhook: deshace la confirmación del turno y deja el pago en
    `review` («Para revisar»), con el error y sin turno confirmado.
- **La vuelta sin sesión ya anda:**
  - `/turno/<id>?pago=<64 hex>` va a `pagoVuelta` (`src/router/pantallas.js:287-299`);
  - `checkout_status(token)`, con grant a `anon`, devuelve null si el token no existe (`avisos_mp.sql:95-120,273-280`);
  - `mp-reconcile` acepta `{token}` (`supabase/functions/mp-reconcile/index.ts:25-31`).
- En la app:
  - `resumePendingPay` exige `S.user` (`src/lib/cobro-pendiente.js:67`);
  - si no se pudo abrir el cobro, se libera solo `booking_ids[0]` (`src/api/live/admin.js:221`);
  - ante `slot_taken` por un hold propio, la cuenta recupera con `myHoldAt` y paga ese mismo turno (`admin.js:197-205,229-236`).
    Un invitado no tiene nada de esto.

### 1.5 Cancelar y modificar
- `cancel_by_client` (`functions.sql:369-389`):
  - `hold` → `expired`;
  - `confirmed` que no empezó → `cancelled_client`, sin devolución (D07, `docs/01-decisiones.md:13`), con `stamp_refund`;
  - no deja constancia al cliente.
- **Ninguna función mueve un turno.** «Reprogramar» es una reserva nueva (F02, `docs/00-estado-y-hallazgos.md:391-398`).

### 1.6 Avisos al cliente
- `notify_booking` (`eliminar_bloquear.sql:170-202`):
  - sale si `client_id is null` o `source <> 'app'` (`:177`);
  - el texto de `cancel` dice «Reprogramalo cuando quieras desde Mis turnos» (`:185`).
- `mark_booking` siempre llama a `notify_booking(...,'rev')` (`functions.sql:446`).
- Recordatorio de 24 h: `send_scheduled_notices`, con `client_id is not null` y deduplicación por `user_id`
  (`mig/20261106200000_bloques_5_6.sql:18,20`).
- Avisos de devolución:
  - «No pudimos confirmar tu turno» (`refunds_expired_notice`) corta con `client_id null` (`cuenta_suspendida.sql:570`);
  - lo mismo el de pago devuelto o contracargo de `payment_mp_update` (`mig/20261024043027_cobros_ajustes.sql:337`; la función empieza en `:273`).
  - La devolución por cancelación del profesional la avisa `notify_booking` desde `cancel_by_provider`
    (vigente: `mig/20261101120000_cobro_d30.sql:315-351`, aviso en `:334`). El bloque `if b.client_id is not null` (`:335`)
    es de la billetera, que el invitado no tiene.
- Email:
  - `client_messages_email` encola con `new.user_id` (`emails.sql:77-94`);
  - `emails_due` saltea con `no_email` sin `email_confirmed_at` (`reservas_al_profesional.sql:128`). D25: «solo a emails confirmados» (`docs/01-decisiones.md:31`);
  - cada 15 minutos `emails_due` vuelve a entregar la fila que no tuvo `email_result` (`:152`);
  - cron `tt-emails` cada 5 minutos (`emails.sql:195`);
  - el botón del email lleva a `/mis-turnos` (`supabase/functions/_shared/email.ts:33`), que pide sesión.
- Push: necesita sesión (`push_subscribe` → `login_required`, `mig/20261112130000_avisos_solos.sql:33`).
- **Resultado:** hoy un turno con `client_id` null no le avisa nada al cliente por ningún canal.

### 1.7 Frontend
- `reservarT` sin sesión abre la ventana de ingreso con la acción pendiente (`src/actions/reserva.js:160-181`).
- `/<slug>/reservar` pasa por `openCheckout` → `needUser(path)` (`src/router/pantallas.js:90-96,147-149`).
- La URL de la confirmación sale de `describe()` (`src/router/direcciones.js:82-93`).
- **El enrutador no conserva el fragmento.** `startRouter` deja `nextReplace = true` (`src/router.js:94-95`), y `syncUrl` hace
  `history.replaceState(..., target.url)` con una URL sin hash (`src/router.js:33-44`).
- `rememberHere()` guarda `pathname+search` en `sessionStorage` (`src/lib/recarga.js:11-15`).
- Términos: «Para reservar necesitás una cuenta» (`src/views/legal/terminos.js:21`).
  Privacidad: datos «para la creación y administración de la cuenta del usuario, la gestión de turnos…» (`src/views/legal/privacidad.js:17`).

### 1.8 Anti-abuso disponible
- Turnstile solo para Supabase Auth; lo valida Supabase (`src/lib/captcha.js:3-9`). La CSP ya permite `challenges.cloudflare.com` (`public/.htaccess:43`).
  La reserva del invitado no lo usa (D51).
- No hay límites por IP en ningún lado del repo.
- Candados de transacción: hay un precedente en `offer_slot` (`mig/20261107170000_mensajes_seguridad.sql:48`).

---

## 2. Solución recomendada (PROPUESTA)

### 2.1 Principio
Un turno de invitado es **el mismo turno de siempre**: `source='app'`, los mismos estados, el mismo dinero, la misma
exclusión y el mismo cobro. Lleva `client_id = null` y `guest_id`. `client_name` y `client_phone` se completan con los
datos del invitado, así que la Agenda, los avisos al profesional, `block_days` y la Caja siguen andando.

### 2.2 Recorrido del invitado (etapa 1)
1. Elige profesional, servicio, día y horario, como hoy (todo es público).
2. Toca «Reservar». Si `guests_on` está prendido, la ventana de ingreso (`src/ui/ingreso.js`) suma **«Reservar sin cuenta»**.
3. Va a `/<slug>/reservar?servicio=…&dia=…&hora=…&con=…&sin-cuenta=1`. El modo y el integrante elegido (`con=<id>`,
   PROPUESTA de F1 §10.1; sin `con=`, «Cualquiera» o el único integrante) viajan en la URL, así que sobreviven a una
   recarga y a atrás o adelante (IMP I-11).
4. En la confirmación completa «Tus datos» (nombre, apellido, celular, email) y acepta los Términos. Sin CAPTCHA (D51).
   La pantalla repite el email para que lo revise.
5. La app genera un `request_id` (uuid) por intento y lo guarda en `sessionStorage` junto con el formulario.
   «Pagar la seña» llama a `guest-booking` (`action:"book"`), que:
   1. llama a `guest_book(…, p_staff)` (solo `service_role`), que valida, aplica los límites, crea `booking_guests`,
      reserva con el núcleo (que resuelve el integrante con las reglas de F1 y la cuenta que cobra con la misma función
      que las reservas con cuenta, D49/D50) y emite el enlace del navegador;
   2. abre la preferencia con `_shared/preferencia.ts`, con la cuenta que cobra guardada en el turno;
   3. devuelve `init_point`, el token de regreso y el enlace del navegador.
6. La app guarda el enlace en `localStorage` (`tt_reserva`, con vencimiento al terminar el turno) y va a Mercado Pago.
7. A la vuelta (`/turno/<id>?pago=…`, `pagoVuelta`, ya anda sin sesión) se suma «Ver mi reserva».
8. Al confirmarse el pago, `notify_booking` deja el aviso `conf` con `guest_id` y el email sale con «Ver mi reserva» →
   `/turnos#<token del email>`.
9. En `/turnos` el invitado ve su reserva y puede **cancelar** (D07) o, si el hold sigue vivo, **pagar la seña**.

### 2.3 Por qué una tabla aparte (A) y no columnas en `bookings` (B)
- **Un token por reserva.** Hoy el invitado tiene un turno por reserva (sin series en la etapa 1, §18), pero el modelo
  queda listo para una serie de hasta 4 turnos con un solo enlace. En B sería uno por turno.
- **Retención y borrado propios.** `booking_guests` se puede anonimizar sin tocar la agenda.
- **Los datos de contacto fuera de la tabla más leída.** `authenticated` lee `bookings` entera para el profesional
  (`security.sql:128-131`). Hoy el profesional nunca ve el email de un cliente: `bookings` y `provider_clients` no lo
  tienen, y D35 lo dice para Seguidores («ni email ni teléfono»).
  - En B, cerrar `bookings` por columnas es posible y no muy caro: en `src/` hay una sola lectura directa, con las
    columnas explícitas (`src/api/live/panel.js:33-35`), más un insert y un delete (`src/api/live/m-panel.js:42,59`). Lo
    demás pasa por funciones.
  - Igual, un `revoke` de tabla en producción y un grant por columna es un cambio de permisos en la tabla central, y
    cualquier `select=*` futuro fallaría. A evita ese cambio.
- `bookings` recibe solo una FK y un check.

### 2.4 Enlaces de gestión
- **Formato:** 64 hex.
  - Navegador: dos `gen_random_uuid()` sin guiones, como `checkout_open` (`avisos_mp.sql:78`).
  - Email: `HMAC-SHA256(GUEST_LINK_KEY, 'tt-guest-email:' || outbox_id)` en hex, que calcula `email-send`. El secreto vive
    solo en la Edge Function.
- **En la base, solo el sha256** (como `checkout_hash`, `avisos_mp.sql:70-73`), con check `^[0-9a-f]{64}$`.
- **Uno por fila de `email_outbox`** (`guest_links.outbox_id unique`):
  - `email-send` calcula el token y registra el hash con `guest_email_link(outbox_id, hash)` antes de mandar, con
    `on conflict do nothing`;
  - todos los reintentos llevan el mismo enlace, y un envío que nunca llegó no deja un enlace distinto suelto;
  - el texto plano nunca pasa por la base.
- **Vencimiento:** `expires_at`. Recomiendo el fin del último turno + 30 días (decisión 7).
- **Revocación:** `revoked_at`. En la etapa 1, solo el admin (por SQL Editor) y la limpieza. «Cerrar los otros enlaces» es de la etapa 2.
- **Anti-enumeración:** un token con formato inválido, inexistente, vencido o revocado da siempre la misma respuesta
  (`null`), igual que `checkout_status`. El id del turno nunca autoriza nada.
- **Dónde viaja: en el fragmento** (`/turnos#<token>`). No llega al servidor, a los logs de Hostinger ni al `Referer`
  (además está `Referrer-Policy`, `public/.htaccess:35`).
  - Al cargar, `pantallas.js` lee el hash, guarda el token en `sessionStorage` (`tt_reserva_abierta`, solo esa pestaña) y
    en memoria (`S.guestToken`), y deja que `syncUrl` reemplace la URL por `/turnos` sin hash (`src/router.js:36-42`: `current` sin hash en `:36`,
    `replaceState` en `:42`).
  - Una recarga o atrás/adelante en esa pestaña relee el token de `sessionStorage`.
  - Ventaja: el token no queda en la barra ni en la entrada de historial, y no se comparte en una captura.
  - Costo, dicho explícitamente: **el token queda en el `sessionStorage` de esa pestaña** hasta que se cierra, y el del
    navegador queda en `localStorage tt_reserva` hasta que termina el turno.
  - `turnos` ya es palabra reservada (`src/lib/rutas.js:37`), así que no choca con ningún slug.
- **Verificación de contacto:**
  - abrir un enlace del email marca `booking_guests.email_verified_at`, que la etapa 2 usa para pasar las reservas a una cuenta;
  - el celular no se verifica: no hay SMS y D10 dice «Sin WhatsApp».

### 2.5 Anti-abuso (etapa 1; decidido en D51, salvo el máximo por negocio)
- **Seña obligatoria (D51):** una reserva sin cuenta siempre exige pagar la seña. D06 ya la exige en toda reserva por
  Mercado Pago; el **servicio de precio 0** (seña 0) no se ofrece sin cuenta (F3-3 (a), decidido): se rechaza con
  `guest_needs_deposit` **antes de insertar**, con un parámetro del núcleo (§8.1).
  No se admite `p_pay='reward'`, porque los sellos son por cuenta.
- **Sin CAPTCHA (D51).** `guest-booking` no verifica Turnstile ni ningún otro desafío. Los frenos son la seña, los
  límites de abajo y el hold de 10 minutos (el mismo que con cuenta, `comision_total.sql:117-121`), que se libera solo
  (`tt-expire-holds`). Lo que eso no frena está en §16, riesgos 6 y 7.
- **Idempotencia:** `booking_guests.request_id uuid unique`.
  - Repetir un `request_id` con el hold vivo y los mismos datos devuelve los mismos `booking_ids`, emite un enlace del
    navegador nuevo y vuelve a abrir la preferencia, sin gastar límites.
  - Con datos distintos: `bad_request`. Con el hold vencido: `hold_expired`, y la app genera otro `request_id`.
- **Límites con candado de transacción**, siempre en el mismo orden, así que no hay interbloqueos:
  1. `pg_advisory_xact_lock(hashtext('tt-guest'), pid::int)`;
  2. `pg_advisory_xact_lock(hashtext('tt-guest-mail:' || email_key))`;
  3. `pg_advisory_xact_lock(hashtext('tt-guest-tel:' || phone))`.
- **Alcance de cada límite** (los números de D51, «la decisión 36»):
  - por `email_key`, **global** (en todos los negocios): 2 holds vivos y 6 intentos por día (el diseño los cuenta en las
    últimas 24 h, como `book_slot`, `comision_total.sql:59-61`);
  - por celular, **global**: igual;
  - por negocio: 3 holds de invitado vivos a la vez, más algunos por cada integrante activo, con un máximo (X-2 (b)).
    **El máximo sigue pendiente**, y D51 tampoco fija cuántos suma cada integrante (§18, decisión 4). Esto acota el
    acaparamiento de la agenda, pero también permite saturar **el canal de invitados** de ese negocio cada 10 minutos.
    Las cuentas no se ven afectadas (§16, riesgo 6).
- **`email_key`** = email en minúsculas, sin `+etiqueta` en la parte local y, en `gmail.com`/`googlemail.com`, sin puntos.
  Se usa solo para contar. Para mandar se usa el email tal cual.
- **Sin límite por IP en la etapa 1:** el CGNAT de las redes móviles lo vuelve poco útil. Se evalúa con uso real, junto
  con volver a evaluar el CAPTCHA si hay abuso (D51).
- **Al llegar a un tope**, `guest_limit`, y la app ofrece «Ingresá o creá una cuenta para reservar» en lugar de un error seco.
- **Emails a direcciones sin confirmar** (decisión 2): solo los de una reserva **pagada** (`conf`, `r24`, `cancel`). Cada
  uno exige un pago, así que no hace falta un tope por dirección en la etapa 1.
- **Las llamadas con el token (PROPUESTA).** Los límites de arriba cubren solo la **creación** de la reserva.
  `guest_reservation` y `guest_cancel` tienen grant a `anon` (§8.4), así que cualquiera las puede llamar directo por
  PostgREST (`/rest/v1/rpc/…`) con la clave `anon`, que es pública. En el repo no hay ningún tope por llamada para las RPC
  (no hay límites por IP en ningún lado, §1.8, y `supabase/config.toml` solo configura `verify_jwt`). Lo que hace la
  plataforma de Supabase por su cuenta **no lo verifiqué**. Qué pasa con cada una:
  - **Fuerza bruta:** no se puede. El token tiene unos 244 o 256 bits (§14.1) y un fallo no dice nada (`null`). Ningún
    volumen de pedidos lo cambia.
  - **Volumen:** un pedido con token inválido es un `sha256` y una búsqueda por índice único (`guest_links.token_hash`),
    sin escrituras; cuesta lo mismo que `checkout_status`, que ya está en producción con grant a `anon` y sin tope
    (`mig/20261031120000_avisos_mp.sql:280`), y que `get_provider`/`next_free_slot`
    (`mig/20261110190000_eliminar_bloquear.sql:337`). Cada RPC pública de hoy tiene la misma exposición: F3 no la empeora.
  - **Con un token válido** (lo tiene solo el invitado o quien tenga su email): `guest_cancel` hace efecto una sola vez
    (después da `cannot_cancel`), y `guest_reservation` escribe `email_verified_at` **solo si es null** (PROPUESTA: un
    `where email_verified_at is null`, para que repetir la lectura no escriba).
  - **Conclusión:** a estas dos RPC no les hace falta un tope en la etapa 1, y pasarlas por `guest-booking` sumaría una
    Edge Function a cada lectura sin bajar ningún riesgo. Si en producción se ve abuso de volumen, el tope va en la
    plataforma o en una Edge Function, no en la base.
  - **La excepción es «Pagar la seña» (`guest-booking`, `action:"pay"`)**, porque cada llamada abre un `mp_checkouts`
    (`checkout_open`, `avisos_mp.sql:76-90`) y crea una preferencia en Mercado Pago. Mientras el hold esté vivo, un token
    válido podría repetirla sin freno. **PROPUESTA:** `guest_hold_ids` no devuelve nada si ya se abrió un cobro de esos
    turnos hace menos de 15 segundos (`mp_checkouts.created_at`, `avisos_mp.sql:56`), con el mismo criterio que
    `checkout_poke` usa para no consultar a Mercado Pago dos veces seguidas (`avisos_mp.sql:159-165`; `mp-reconcile`
    responde `ok` sin hacer nada, `supabase/functions/mp-reconcile/index.ts:26-29`). Con las cuentas pasa lo mismo hoy en
    `mp-create-preference`, pero ahí hace falta una sesión.

### 2.6 Qué no se hace
- Ni usuarios comunes ni anónimos en `auth.users`.
- Ni push ni campanita para invitados.
- Ni seguidos, lista de espera, sellos ni reseñas para invitados.
- Ni "modificar" mientras no exista `move_booking` (F02). El esbozo está en §2.7.
- Etapa 2: pasar a una cuenta, «Cerrar los otros enlaces», reenviar el enlace e interruptor por negocio (según la
  decisión 5). El borrado de los datos y la anonimización por retención van en la etapa 2 **solo si la decisión 15 lo
  permite**; si no, entran en la etapa 1 (§8.1).

### 2.7 «Modificar con el enlace»: esbozo de `move_booking` (F02, PROPUESTA, fuera de la etapa 1)
El pedido incluye modificar la reserva. Hoy no existe para nadie: «otro horario» es una reserva nueva con su pago
(F02, `docs/00-estado-y-hallazgos.md:391-398`). F02 ya dice qué haría falta: una función que mueva **el mismo turno** en una
transacción y conserve `payment_id`, seña y comisión. Este es el esbozo, para que la decisión 8 se tome con el costo a la
vista. Nada de esto está diseñado en detalle ni probado.

- **Una función para todos.** `move_booking_core(b bookings, p_start timestamptz)` (interna), con dos envoltorios:
  `move_booking(p_booking, p_start)` para las cuentas (`client_id = auth.uid()`, como `cancel_by_client`,
  `mig/20261001000004_functions.sql:374`) y `guest_move(p_token, p_booking, p_start)` para el invitado (token vivo y turno
  de esa reserva, igual que `guest_cancel`; el id nunca autoriza). Mismo patrón que `cancel_client_core` (§8.1).
- **Qué se mueve:** solo un turno `confirmed` que no empezó, del mismo servicio y la misma duración. Es un `update` de
  `starts_at`/`ends_at` (y `busy_until`, que completa un trigger, `mig/20261001000001_schema.sql:170`) en la misma fila:
  `id`, `payment_id` (`mig/20261023215124_cobros.sql:117`), `payment_bookings`, `deposit`, `paid_mp`, `client_fee`,
  `mp_fee` y `mp_payment_id` no cambian, así que las devoluciones posteriores (D08, D17, D18) siguen encontrando el pago.
  Un `hold` no se mueve: se cancela y se reserva de nuevo, porque no hay nada cobrado.
- **La secuencia D31.** El horario nuevo tiene que estar en la secuencia del día **sin contar el turno que se mueve**:
  `slot_starts` ya tiene el parámetro para eso (`p_ignore`, «el que se reprograma»,
  `mig/20261101180000_turnos_duracion.sql:17-18`; vigente en `mig/20261110240000_feriados_cerrados.sql:44,57`), pero
  `slot_fits` no lo pasa (`turnos_duracion.sql:42-45`): hace falta una variante con `p_ignore`. Además valen el aviso
  mínimo, los días hacia adelante y el feriado cerrado, como en `book_slot` (`mig/20261103040000_comision_total.sql:101-104`).
  Con F1, el mismo integrante y su secuencia (`staff_slot_fits`, PROPUESTA de F1). El choque lo frena la constraint de
  exclusión: `exclusion_violation` → `slot_taken`, sin tocar nada.
- **Una diferencia de precio.** El precio depende del horario por el happy hour (`happy_disc`, `comision_total.sql:109`)
  y la comisión es sobre el precio (D34). Si el precio cambia, cambia lo que se debió cobrar online. Opciones en la
  decisión 8; la más simple que no toca dinero es aceptar solo horarios con **el mismo precio** que el turno
  (`move_price_changed` si no).
- **La seña y D07.** Mover no es cancelar: la seña sigue en el turno. Hay que decidir hasta cuánto antes y cuántas
  veces, porque si no, mover sin límite deja vacío D07 (cancelar pierde la seña; mover la conserva). Es regla de negocio:
  decisión 8.
- **Avisos.** Al profesional, un aviso nuevo (`provider_notices`, kind nuevo; hoy los kinds están en
  `mig/20261111140000_reservas_al_profesional.sql:18-21` y la unicidad es `(provider_id, kind, ref)`,
  `mig/20261023215124_cobros.sql:213`, con `on conflict do nothing`, `reservas_al_profesional.sql:49-51`; así que el
  `ref` tiene que llevar el horario nuevo para que dos cambios del mismo turno avisen dos veces). Al cliente, una
  constancia con un kind nuevo en `client_messages` (`client_messages_kind_check`, vigente en
  `mig/20261104190000_seguidores.sql:43-44`) y en `email_outbox` (`reservas_al_profesional.sql:22-24`). El recordatorio de 24 h se deduplica
  por `ref = id` y exige `created_at < starts_at - 24 h` (`mig/20261106200000_bloques_5_6.sql:18-20`): un turno movido
  después de recibirlo no lo vuelve a recibir. Hay que ajustarlo en `send_scheduled_notices`.
- **Frontend:** «Cambiar horario» en `/turno/<id>` (cuentas) y en `/turnos` (invitado), con el turnero de siempre y el
  turno propio fuera de los ocupados; `?reprogramar=<id>` hoy solo lleva al detalle (`src/router/pantallas.js:104-115`).
- **Costo y lugar.** Es una funcionalidad para todos, no solo para invitados: una migración (`move_booking_core`, dos
  envoltorios, `slot_fits` con `p_ignore`, kinds nuevos, `send_scheduled_notices`), pruebas de base con pago y devolución
  después de mover, y frontend en dos pantallas. Tamaño estimado: **M a L** en la escala del plan
  (`docs/analisis/plan-implementacion.md:24`; el bloque 10, F3 Etapa 2, es M). Si se
  aprueba, recomiendo un bloque propio **después del bloque 8** (prender `guests_on`) y después de F1 Etapa 1 (porque
  tiene que respetar el integrante), en paralelo con el bloque 10: no cambia nada del cobro ni de
  `confirm_payment_core`.

En la etapa 1, la pantalla dice «Para cambiar el día, cancelá y reservá de nuevo», con el aviso de D07.

---

## 3. Alternativas posibles

- **A · `bookings.guest_id` + `booking_guests` + `guest_links`.** Es la recomendada (§2).
- **B · Datos del invitado como columnas de `bookings`** (`guest_first`, `guest_email`, `guest_token_hash`, …).
  - A favor: menos tablas.
  - En contra:
    - un token por turno;
    - la retención mezclada con la agenda;
    - para que el profesional no vea el email, hay que pasar los grants de `bookings` a columnas (§2.3).
- **C · Usuarios anónimos de Supabase Auth** (`signInAnonymously`). Reusa `book_slot` y `mp-create-preference` tal cual. En contra:
  - crea filas en `auth.users` (contra el pedido);
  - `handle_new_user` les crea perfil y billetera (`triggers.sql:23-38`);
  - nada filtra `is_anonymous`, y `caller()` los aceptaría como `authenticated` (`supabase/functions/_shared/util.ts:116-140`);
  - la sesión vive en un solo dispositivo;
  - `emails_due` los saltea (`no_email`);
  - D33 y D45 siguen sin aplicarse.
- **D · Cuenta "silenciosa" con enlace mágico.** Es un registro encubierto, y cambia D32/D33.
- **E · No hacer invitados; achicar el registro.** No cumple el pedido. Queda como referencia de costo cero.
- **Variantes de A:**
  - **Canal de email:**
    - **A1 (recomendada):** `client_messages` como depósito del texto, con `user_id` nullable y `guest_id`. Mismos textos (D25) y misma cola.
    - **A2:** una cola `guest_outbox` aparte. Duplica plantillas y reglas.
  - **Enlace:**
    - **fragmento `/turnos#token` (recomendado);**
    - ruta `/turnos/<token>`: queda en los logs del servidor, en `tt_here` (`recarga.js:11-15`) y en el `Referer` del mismo origen.
  - **Enlace del email:**
    - **HMAC por fila de la cola (recomendado);**
    - un token nuevo por intento en `emails_due`: tokens válidos sueltos y texto plano en la respuesta de la RPC.

---

## 4. Ventajas y desventajas

| Criterio | A (recomendada) | B (columnas en bookings) | C (anónimos de Supabase) | D (cuenta silenciosa) |
|---|---|---|---|---|
| Sin usuarios ficticios | Sí | Sí | **No** | **No** |
| Reserva y cobro sin duplicar | Sí (núcleo y `_shared/preferencia.ts`) | Sí | Sí, total | Sí |
| Email fuera de la vista del profesional | Sí, sin tocar grants de `bookings` | Sí, pasando `bookings` a grants por columna | Sí | Sí |
| Un enlace por reserva (serie) | Sí | No (uno por turno) | N/A (sesión) | N/A |
| Gestión desde otro dispositivo | Sí (email) | Sí | **No** | Sí (login) |
| Retención y borrado propios | Sí | Difícil | Atado a `auth.users` | Atado a la cuenta |
| Cambios en tablas existentes | `bookings.guest_id`; `client_messages`/`email_outbox` con `user_id` nullable | Muchas columnas y grants de `bookings` | Filtros `is_anonymous` en todo | Ninguno |
| D33/D45 | Decisión (§18) | Igual | No aplican | Aplican |
| Fricción para el cliente | Baja | Baja | Baja | Media/alta |
| Riesgo de regresión | Medio (núcleo de `book_slot`, `emails_due`) | Medio | Alto (RLS y triggers) | Medio |
| Esfuerzo | Medio (en dos etapas) | Medio-bajo | Bajo al principio, alto después | Medio |

---

## 5. Cambios en la base de datos (PROPUESTA)

**Migración de la etapa 1:** por ejemplo `mig/20261130120000_reservas_invitados.sql`, posterior a la última
(`20261112130000_avisos_solos.sql`).
- Idempotente: `if not exists`, `create or replace`, `drop function if exists` cuando cambia una firma o un tipo de
  retorno, y constraints dentro de `do $$ … if not exists … $$`.
- No borra datos.
- Después: `npm run sql:build` y `npm run sql:check`.

La etapa 2 va en otra migración.

### 5.1 `app_settings.guests_on` (interruptor global, nuevo)
```sql
alter table public.app_settings add column if not exists guests_on boolean not null default false;
```
- El navegador lo lee con el grant de lectura que ya existe (`security.sql:246`), como `stamps_on` en `src/api/live/cuenta.js:232-234`.
- El admin lo cambia con `admin_set_guests(p_on)`, copia de `admin_set_stamps` (`mig/20261103000000_sellos_global.sql:44-53`).
- `guest_book` lo controla en la base y devuelve `guests_off`.

### 5.2 `booking_guests` (nueva)
```sql
create table if not exists public.booking_guests (
  id                bigint generated always as identity primary key,
  provider_id       bigint not null references public.providers(id) on delete cascade,
  request_id        uuid not null unique,                                   -- idempotencia (§2.5)
  first_name        text check (char_length(first_name) between 1 and 40),
  last_name         text check (char_length(last_name) between 1 and 40),
  phone             text check (phone ~ '^[0-9]{8,15}$'),                   -- solo dígitos
  email             text check (char_length(email) <= 254 and email ~ '^[^@\s<>]+@[^@\s<>]+\.[^@\s<>]+$'),
  email_norm        text generated always as (lower(email)) stored,
  email_key         text,                                                   -- para límites (§2.5), lo calcula guest_book
  email_verified_at timestamptz,
  provider_client_id bigint references public.provider_clients(id) on delete set null,
  anonymized_at     timestamptz,
  created_at        timestamptz not null default now(),
  constraint booking_guests_contact check (anonymized_at is not null
           or (first_name is not null and last_name is not null and phone is not null and email is not null))  -- decisión 1
);
create index if not exists booking_guests_email on public.booking_guests (email_key, created_at) where anonymized_at is null;
create index if not exists booking_guests_phone on public.booking_guests (phone, created_at) where anonymized_at is null;
create index if not exists booking_guests_provider on public.booking_guests (provider_id, created_at);
alter table public.booking_guests enable row level security;
revoke all on public.booking_guests from public, anon, authenticated;
grant select, insert, update on public.booking_guests to service_role;   -- H32: pruebas y SQL Editor
```
- No lleva políticas: se lee y se escribe solo con funciones `security definer`.
- En la etapa 2 se suman `claimed_by uuid references auth.users on delete set null` y `claimed_at`.

### 5.3 `guest_links` (nueva)
```sql
create table if not exists public.guest_links (
  id          bigint generated always as identity primary key,
  guest_id    bigint not null references public.booking_guests(id) on delete cascade,
  token_hash  text not null unique check (token_hash ~ '^[0-9a-f]{64}$'),
  via         text not null check (via in ('browser','email')),
  outbox_id   bigint unique references public.email_outbox(id) on delete set null,   -- un enlace por fila de la cola
  created_at  timestamptz not null default now(),
  expires_at  timestamptz not null,
  revoked_at  timestamptz,
  constraint guest_links_via check (via = 'email' or outbox_id is null)
);
create index if not exists guest_links_guest on public.guest_links (guest_id);
alter table public.guest_links enable row level security;
revoke all on public.guest_links from public, anon, authenticated;
grant select, insert, update, delete on public.guest_links to service_role;
```
- El check deja `outbox_id` solo en los enlaces del email. Un `on delete set null` de la limpieza de la cola (90 días, D25)
  no rompe el enlace, que igual vence por `expires_at`.

### 5.4 `bookings` (se modifica)
```sql
alter table public.bookings add column if not exists guest_id bigint references public.booking_guests(id) on delete set null;
create index if not exists bookings_guest on public.bookings (guest_id) where guest_id is not null;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'bookings_guest_app') then
    alter table public.bookings add constraint bookings_guest_app
      check (guest_id is null or (source = 'app' and client_id is null));
  end if;
end $$;
```
- Las filas actuales tienen `guest_id` null, así que el check valida en el momento.
- **No se toca la política `bookings_manual` ni los grants.** El insert de `authenticated` es por columnas y no incluye
  `guest_id` (`security.sql:133-134`). `bookings_no_overlap` queda igual.
- En la etapa 2 el check se ajusta para dejar `client_id` cuando una cuenta se lleva las reservas.

### 5.5 `client_messages` (se modifica, variante A1)
```sql
alter table public.client_messages alter column user_id drop not null;
alter table public.client_messages add column if not exists guest_id bigint references public.booking_guests(id) on delete cascade;
-- check client_messages_who: num_nonnulls(user_id, guest_id) = 1   (con do $$ … if not exists)
create unique index if not exists client_messages_once_guest on public.client_messages (provider_id, guest_id, kind, ref)
  where guest_id is not null and kind <> 'msg';
```
- `client_messages_once` (`schema.sql:432`) deduplica por `user_id`. Con null no deduplica, así que hace falta el índice nuevo.
  Los `insert … on conflict do nothing` existentes lo usan sin cambios.
- `cm_read` (`security.sql:216-217`) queda igual: con `user_id` null no coincide con nadie, y el profesional sigue leyendo por `my_provider()`.

### 5.6 `email_outbox` (se modifica)
```sql
alter table public.email_outbox alter column user_id drop not null;
alter table public.email_outbox add column if not exists guest_id bigint references public.booking_guests(id) on delete cascade;
-- check email_outbox_who: num_nonnulls(user_id, guest_id) = 1
```
- El check `num_nonnulls(message_id, notice_id) = 1` (`cuenta_suspendida.sql:46`) se mantiene: el email del invitado sale de un `message_id`.
- `skip_reason` no cambia en la etapa 1, porque no hay `throttled` (§2.5).

### 5.7 `provider_settings.guests_ok` (si se decide, decisión 5)
```sql
alter table public.provider_settings add column if not exists guests_ok boolean not null default true;
```
- No necesita grant nuevo: `authenticated` tiene `update` de toda la tabla (`security.sql:100`, sin revokes posteriores) y
  la política `ps_write` limita al propio profesional (`:103-105`).
- `ps_read` es público (`:101-102`), y lo necesita el perfil.

### 5.8 Datos existentes
- No se migra nada. Los turnos actuales quedan con `guest_id null` y andan igual.
- Los «Cliente eliminado» (`client_id null`, `guest_id null`) siguen sin avisos.
- Con `guests_on = false`, nada cambia para nadie hasta prenderlo.
- `test_mudanza.py` tiene que pasar.

---

## 6. Nuevas entidades y relaciones (PROPUESTA)

```
providers 1 ──< booking_guests 1 ──< guest_links (browser | email: 1 por email_outbox)
                     │ 1
                     └──< bookings (guest_id, client_id = null)   1 en la etapa 1 (sin series)
booking_guests 1 ──< client_messages (guest_id) 1 ──< email_outbox (guest_id)
booking_guests >── 0..1 provider_clients (provider_client_id)
```
- **`booking_guests`:** el contacto de **una** reserva sin cuenta en **un** negocio. No identifica a una persona entre
  reservas: dos reservas son dos filas. Se agrupan por `email_key` y `phone` solo para los límites.
- **`guest_links`:** las credenciales de acceso, con vencimiento y revocación.

---

## 7. Entidades existentes que se modifican

| Entidad | Cambio | Riesgo |
|---|---|---|
| `app_settings` | + `guests_on` (apagado) | Bajo |
| `bookings` | + `guest_id`, + check `bookings_guest_app` | Bajo: nullable, sin grant de escritura |
| `client_messages` | `user_id` nullable, + `guest_id`, + check, + índice único | Medio: revisar cada lectura que suponga `user_id`, entre ellas `my_messages` (`mig/20261104190000_seguidores.sql:272`), `client_messages_marketing` (`eliminar_bloquear.sql:108-120`) y `send_scheduled_notices` |
| `email_outbox` | `user_id` nullable, + `guest_id`, + check | Medio: `emails_due` pasa a LEFT JOIN |
| `provider_clients` | sin columnas; fichas creadas desde invitados | Medio: unicidad `(provider_id, lower(name))` (`schema.sql:224`) |
| `provider_settings` | + `guests_ok` (si se decide) | Bajo |
| `payments`, `mp_checkouts` | sin cambios (`payments.client_id` ya es nullable, `mig/20261023215124_cobros.sql:83`) | — |

---

## 8. Funciones SQL (RPC) y Edge Functions (PROPUESTA)

Todas `security definer set search_path = public`.

### 8.1 Funciones SQL nuevas (etapa 1)

**El núcleo no lo crea F3.** La firma de `book_slot_core` y de `book_slot` es la única de
`docs/analisis/impacto-arquitectonico.md` §2.2.4 (IMP I-1). En el orden del plan (`docs/analisis/plan-implementacion.md`
§3.1): el bloque 2 (R0) crea `book_slot_core` con la firma completa y exige `p_guest` y `p_staff` nulos; el bloque 3a (F1)
completa `p_staff` y pasa `book_slot` a la firma de 8; el bloque 4 (este) completa `p_guest` con `create or replace` de
**la misma firma**. F3 no vuelve a crear ninguna firma del núcleo ni de `book_slot`.

| Función | Quién la ejecuta | Qué hace |
|---|---|---|
| `book_slot_core(p_uid uuid, p_guest bigint, p_name text, p_phone text, p_need_charge boolean, p_service bigint, p_start timestamptz, p_repeat_weeks int, p_extra int, p_pay text, p_addons bigint[], p_intake jsonb, p_staff bigint)` | nadie de afuera (`revoke` a todos) | Lo crea R0 sobre el cuerpo de `book_slot` (`comision_total.sql:29-143`) y le suma el integrante F1 (IMP §2.2.4, orden interno). Lo que agrega F3: (1) inserta `client_id = p_uid`, `guest_id = p_guest` y `client_phone = p_phone`; (2) los límites por `client_id` (`:56-61`) corren solo con `p_uid`; (3) con `p_need_charge`, si el precio da seña 0, `guest_needs_deposit` **antes del insert**; (4) `link_client`, sellos y el total 0 quedan igual para las cuentas. La elección del integrante (explícito, único o «Cualquiera») es la de F1 y vale igual para el invitado. La cuenta que cobra (D49, D50: `bookings.charge_account_id`, una sola función de la base que la resuelve al reservar) también: el núcleo la guarda en el turno antes del cobro, igual para cuentas e invitados |
| `book_slot(p_service, p_start, p_repeat_weeks, p_extra, p_pay, p_addons, p_intake, p_staff default null)` | `authenticated` | Envoltorio (firma de 8 desde F1): `login_required`, nombre desde `profiles`, núcleo. F3 no lo cambia |
| `guest_book(p_request uuid, p_service, p_start, p_pay, p_addons, p_intake, p_first, p_last, p_phone, p_email, p_staff bigint default null)` | solo `service_role` | Ver detalle abajo. `p_staff` es el id del integrante o `null` («Cualquiera» o el único), y pasa al núcleo **sin lógica propia** (IMP I-11) |
| `guest_reservation(p_token text)` | `anon, authenticated` | **`volatile`** (escribe `email_verified_at`). Valida el formato y busca un enlace vivo. Si no lo encuentra: `null`. Si lo encuentra, datos mínimos: profesional, slug, dirección, servicio, integrante (`staff_name`, como `my_bookings` en F1 §8.4), día y hora en la zona del profesional, estado, seña pagada, resto, `can_cancel`, `can_pay` (hold vivo), nombre de pila y email enmascarado. Teléfono del profesional con la regla de `provider_contact` (turno `confirmed`/`done`, `functions.sql:450-456`), calculada por `guest_id` y no por `auth.uid()`. Un enlace `via='email'` marca `email_verified_at` **solo si es null** (§2.5). **No filtra por `providers.status = 'active'`** (a diferencia de `get_provider`, `eliminar_bloquear.sql:147`): con el profesional suspendido (D43) o borrado, el invitado igual ve y cancela su turno (IMP E-12) |
| `guest_cancel(p_token text, p_booking bigint)` | `anon, authenticated` | Token vivo y turno de esa reserva. Regla de `cancel_by_client` vía `cancel_client_core`: `hold` → `expired`; `confirmed` no empezado → `cancelled_client`, sin devolución (D07), con `stamp_refund`; si no, `cannot_cancel`. Constancia según la decisión 10 |
| `cancel_client_core(b bookings)` | interna | **La crea R0** (bloque 2), sacada de `cancel_by_client` (`functions.sql:375-388`). `cancel_by_client` queda como envoltorio, igual que hoy. F3 solo la usa desde `guest_cancel` |
| `guest_hold_ids(p_token text)` | solo `service_role` | Para «Pagar la seña» desde `/turnos`: los turnos en `hold` vivo de esa reserva |
| `guest_release(p_guest bigint)` | solo `service_role` | Libera **todos** los holds de la reserva si no se pudo abrir el cobro (la cuenta libera solo el primero, `admin.js:221`) |
| `guest_link_issue(p_guest bigint)` | interna | Emite un enlace del navegador: genera, guarda el hash y devuelve el token |
| `guest_email_link(p_outbox bigint, p_hash text)` | solo `service_role` | Lo llama `email-send` antes de mandar. Verifica que la fila sea de invitado e inserta `guest_links(via='email', outbox_id, expires_at)` con `on conflict (outbox_id) do nothing`. Es idempotente |
| `link_guest_client(p_guest bigint)` | interna | Al confirmarse el turno. Reusa una ficha sin `user_id` solo si coinciden el nombre (`lower`) **y** el celular normalizado (`regexp_replace(phone,'\D','','g')`, porque `provider_clients.phone` es texto libre, `schema.sql:213`). Si no, crea una ficha nueva con el celular, con sufijo si el nombre choca, como `link_client` (`functions.sql:192-194`). Guarda `booking_guests.provider_client_id` |
| `admin_set_guests(p_on boolean)` | `authenticated` (adentro, `is_admin()`) | Prende o apaga `guests_on`, como `admin_set_stamps` |
| `guests_purge()` | dentro de `daily_cleanup` (cron `tt-cleanup`, `mig/20261025171952_seguridad.sql:55`) | Borra los enlaces vencidos hace más de 30 días. La anonimización por retención entra acá en la etapa 1 o en la 2 según la decisión 15 |
| `guest_forget(p_token text)` | `anon, authenticated` | **Solo si la decisión 15 lo trae a la etapa 1** (si no, §8.5). Igual que en §8.5 |

**Detalle de `guest_book`:**
1. Si `guests_on` está apagado (y `guests_ok`, si existe): `guests_off`.
2. Si el `request_id` ya existe: aplica la regla de idempotencia (§2.5) y sale.
3. Valida y normaliza (§13). Calcula `email_key`. `p_pay='reward'` → `bad_pay`. Sin series en la etapa 1 (`p_extra = 0`).
4. D45 según la decisión 12 (recomendado: no se mira, X-4 (a)). D33 según la decisión 13: si el email coincide con el
   de una cuenta de negocio (dueño de un prestador no borrado, el criterio de `is_business_account`,
   `mig/20261102150000_cuentas_separadas.sql:14-19`) y se toma la recomendación (c), se rechaza **con el mismo código
   que el tope**, `guest_limit`, para no revelar el tipo de cuenta (X-8 (c), IMP E-8).
5. Toma los candados en orden (§2.5) y aplica los límites sobre `booking_guests` unida a `bookings` (el de negocio,
   con los integrantes activos y el máximo de D51/X-2).
6. Inserta `booking_guests` y llama al núcleo con:
   - `p_uid = null`, `p_guest = id`, `p_need_charge = true`, `p_staff` tal cual llegó;
   - `p_name = left(first || ' ' || last, 80)` (40 + 1 + 40 = 81 > 80, `schema.sql:162`);
   - `p_phone`.

   `guest_book` no recibe ni elige la cuenta que cobra: la resuelve el núcleo con la misma función que las reservas con
   cuenta (D49, D50) y queda en el turno antes de pagar.
7. Emite el enlace del navegador y devuelve `{booking_ids, amount_due, hold_expires_at, guest_token}`.

### 8.2 Funciones SQL que se modifican (etapa 1)

**Regla para todas:** el camino nuevo del invitado va envuelto en `begin … exception when others then raise warning … end`.
Las funciones que dejan avisos corren **dentro de la transacción del pago**:
- `notify_booking` desde `confirm_payment_core` (`cuenta_suspendida.sql:524`);
- `refunds_expired_notice` desde el insert en `refunds`;
- el trigger `client_messages_email` desde el insert en `client_messages`.

Un error en el aviso a un invitado no puede deshacer el registro del pago. `confirm_payment_core` no se toca, y el camino
de las cuentas queda exactamente igual.

| Función (versión vigente) | Cambio |
|---|---|
| `notify_booking` (`eliminar_bloquear.sql:170-202`) | Sale si `client_id is null and guest_id is null`. Con invitado: (1) `rev` no se crea (decisión 11); (2) en `cancel`, en lugar de «Reprogramalo cuando quieras desde Mis turnos: {link}» (`:185`), «Si querés, reservá de nuevo: {link}»; (3) inserta con `user_id null, guest_id`. Todo dentro del bloque protegido |
| `send_scheduled_notices` (`bloques_5_6.sql:13-26`) | El `r24` incluye `client_id is not null or guest_id is not null` y deduplica por `user_id` o `guest_id` |
| `refunds_expired_notice` (`cuenta_suspendida.sql:558-582`) | `client_id is null and guest_id is null` → sale. Con invitado, inserta con `guest_id` (protegido) |
| `payment_mp_update` (`cobros_ajustes.sql:273`, condición en `:337`) | El aviso de pago devuelto o contracargo también con `guest_id` (protegido). Es una redefinición completa de una función larga, con prueba de cada rama |
| `client_messages_email` (`emails.sql:77-94`) | Con `guest_id`: encola con `user_id null, guest_id`. Para invitados, solo `conf`, `r24` y `cancel` |
| `emails_due` (`reservas_al_profesional.sql:102-157`) | LEFT JOIN `auth.users` y LEFT JOIN `booking_guests`; `to_email = coalesce(u.email, g.email)`. Cuentas: `no_email` como hoy. Invitados: `no_email` si `g.email is null` o `g.anonymized_at is not null`. **Devuelve una columna nueva `guest boolean`**: `email-send` deriva el token del `id` de la fila. Cambia el tipo de retorno, así que hace falta `drop function if exists public.emails_due(int)`, crearla y volver a dar `grant execute … to service_role` (hoy el `revoke` está en `emails.sql:219`) |
| `mark_booking` (`functions.sql:421-447`), `undo_attendance` (`mig/20261110230000_deshacer_asistio.sql:98-127`), `client_upcoming` (`eliminar_bloquear.sql:228-235`) | Hoy, con `client_id` null, buscan la ficha por `lower(name)` (`functions.sql:439`), y `client_upcoming` mira solo `manual` (`eliminar_bloquear.sql:233`). Con invitado: por `booking_guests.provider_client_id`. Sellos y reseña siguen salteados (`functions.sql:441-445`) |
| `block_days` (`functions.sql:852-894`) | La marca `'app', r.client_id is not null` (`:884`) pasa a incluir `guest_id is not null`. El celular ya sale de `bookings.client_phone` (`:868`) |
| `cancel_by_client` | Envoltorio de `cancel_client_core` (R0), mismo comportamiento. `book_slot` no se toca en F3 (§8.1) |
| `link_client` (`functions.sql:186-196`) | No adopta por nombre una ficha que figura en algún `booking_guests.provider_client_id` (un `not exists` en el `update` de `:190-191`), para que a una cuenta homónima no se le pegue el historial de un invitado. La adopción de esas fichas queda para `claim_guest_bookings` (etapa 2, con token). Es la PROPUESTA de IMP §2.2.2 |
| Trigger nuevo `bookings_guest_client` (after update of status, con `guest_id` no null y `confirmed`) | Llama a `link_guest_client` dentro del bloque protegido. Así no hay que redefinir `confirm_payment_core` (8 versiones) |

**No se tocan:**
- `confirm_payment_core`, `refund_request` y `cancel_by_provider`: la devolución D08 ya anda con `client_id` null, y el
  aviso sale de `notify_booking`;
- `slot_starts`, `slot_fits` y `next_free_slot`;
- `bookings_provider_notice` y `bookings_push`.

### 8.3 Edge Functions

**Nueva: `supabase/functions/guest-booking/index.ts`** (`verify_jwt = false` en `supabase/config.toml`, como todas, `:2-9`)
- `POST {action:"book", request_id, service, start, staff, pay, addons, intake, first, last, phone, email, app}`
  (`staff`: id del integrante o `null` = «Cualquiera», IMP I-11). Sin CAPTCHA (D51):
  1. CORS como las demás.
  2. `guest_book(..., p_staff = staff)` con la clave de servicio. La Edge Function no valida el integrante ni elige la
     cuenta que cobra: lo hace el núcleo.
  3. `openPreference` de `_shared/preferencia.ts` con:
     - la cuenta que cobra guardada en el turno (`charge_account_id`, D50), como en `mp-create-preference`;
     - `payer.email` del invitado (opcional para MP, MP-8b, §1.4; mandarlo es válido);
     - `metadata = {booking_ids, guest: true}`, sin datos personales;
     - sin `purpose: "wallet_purchase"`, que cortaría el pago como invitado (§16, riesgo 9).

     Si falla, `guest_release`.
  4. Devuelve `{init_point, token, booking, guest_token}`.
- `POST {action:"pay", token, app}`: `guest_hold_ids(token)` y después `openPreference`. Sin `guest_token`. Si
  `guest_hold_ids` no devuelve nada (token inválido, sin hold vivo o un cobro abierto hace menos de 15 s, §2.5), el mismo
  error genérico.
- Los errores son códigos (`slot_taken`, `guest_limit`, `guests_off`, `hold_expired`, …) y nunca dicen
  si un email "existe".

**Se modifica: `mp-create-preference`** (en R0, bloque 2 del plan; F3 lo usa ya hecho)
- El armado de la preferencia (`index.ts:17-83`) pasa a `_shared/preferencia.ts`:
  `openPreference(db, ids, {payerEmail, metadata, app})`.
- Por fuera sigue igual: sesión y `client_id === user.id`.
- Monto, cuenta (la que el turno ya tiene guardada, D49/D50), `marketplace_fee`, `notification_url`, `checkout_open` y
  `back_urls` quedan en un solo lugar.

**Se modifican: `email-send` y `_shared/email.ts`**
- Para cada fila con `guest`:
  1. `token = HMAC-SHA256(GUEST_LINK_KEY, 'tt-guest-email:' + id)` en hex;
  2. `guest_email_link(id, sha256(token))`;
  3. el envío.
- Si `guest_email_link` falla, la fila no se manda (queda para el reintento de los 15 minutos, `reservas_al_profesional.sql:152`).
- `EmailNotice` suma `guest_token?`. Con invitado:
  - botón «Ver mi reserva» → `${site}/turnos#${token}` (el botón se arma aparte de `linkSite`, `email.ts:33,41`);
  - la misma URL en el texto plano;
  - pie «Recibís este email por tu reserva en TuTiempo», sin el link a `/cuenta`.
- Sin `GUEST_LINK_KEY` configurado, las filas de invitado fallan con un error claro y las de cuentas siguen igual.
- **Compatibilidad hacia atrás:** si `emails_due` todavía no devuelve `guest`, `email-send` trata todo como cuenta. Por eso
  la Edge Function se despliega antes que la migración (§19).

**Sin cambios:** `mp-webhook`, `mp-reconcile`, `mp-refunds`, `push-send`, `dni-cleanup` y `holidays-sync`.

### 8.4 Grants
- `guest_reservation` y `guest_cancel` (y `guest_forget`, si la decisión 15 lo trae a la etapa 1): `anon, authenticated`.
  Sin tope por llamada, con la justificación de §2.5.
- `guest_book`, `guest_hold_ids`, `guest_release` y `guest_email_link`: solo `service_role`.
- `admin_set_guests`: `authenticated` (controla `is_admin()` adentro).
- `book_slot_core`, `cancel_client_core`, `guest_link_issue`, `link_guest_client` y la función del trigger: `revoke` a
  `public, anon, authenticated`.

### 8.5 Etapa 2 (PROPUESTA, otra migración)
- `claim_guest_bookings(p_token text)` (`authenticated`). Pasa a la cuenta **solo** la reserva de ese token. Exige:
  - token vivo;
  - `email_confirmed_at` de la cuenta;
  - `lower(email)` de la cuenta = `email_norm` del invitado;
  - que no sea cuenta de negocio (`is_business_account`) y que no esté bloqueada.

  Otra opción (decisión 14): sumar también las reservas con `email_verified_at` no null y el mismo email. Nunca por email
  sin verificar.

  Al pasarla:
  - pone `bookings.client_id`;
  - pone `provider_clients.user_id` en la ficha del invitado (evita la ficha duplicada que crearía `link_client` por `lower(name)`, `functions.sql:186-196`);
  - revoca los enlaces;
  - toca `payments.client_id` según la decisión 14.
- `my_guest_bookings_count()`.
- `guest_links_rotate(p_token)` («Cerrar los otros enlaces»).
- `guest_forget(p_token)` (si la decisión 15 no lo trajo a la etapa 1): según la decisión 15. Anonimiza `booking_guests` y borra `bookings.client_phone` y el celular
  de la ficha creada para el invitado, como `delete_my_account` (`functions.sql:565-569`). No se permite con turnos
  futuros confirmados.
- `guest_resend(p_email)` («Reenviarme el enlace», decisión 16), desde `guest-booking`, sin CAPTCHA (D51), con tope por
  dirección y siempre la misma respuesta.
- Anonimización por retención en `guests_purge` (ídem).

---

## 9. Equivalente a "controladores afectados"

No hay controladores. Los puntos de entrada del lado del servidor son:
- **RPC** (`sb.rpc`): `guest_reservation` y `guest_cancel` (`anon`); `admin_set_guests`; en la etapa 2, `claim_guest_bookings` y otras.
- **Edge Functions** (`sb.functions.invoke`): `guest-booking` (nueva) y `mp-create-preference` (refactor sin cambio externo,
  hecho en R0).
  `email-send` la llama el cron.
- **Tareas programadas:** `tt-emails` cada 5 minutos (`emails.sql:195`), los recordatorios (`send_scheduled_notices`), la
  limpieza diaria (`guests_purge`) y `tt-expire-holds` cada minuto (`mig/20261001000005_storage_seed.sql:41`).

El detalle está en §8.

---

## 10. Pantallas y acciones del frontend afectadas (PROPUESTA)

Equivale a los "componentes". Cada cosa nueva lleva:
- vista;
- `data-act` con `registerClick`/`registerSubmit`;
- escrituras por `api.m.*` → `saved()`, en vivo y en la demo (CLAUDE.md, «Arquitectura del frontend»).

| Archivo | Cambio |
|---|---|
| `src/api/live/cuenta.js` (`:232-234`) | Lee `guests_on` junto a `stamps_on` → `S.guestsOn` |
| `src/ui/ingreso.js`, `src/views/auth/login.js` (`authBody()`) | Con `S.guestsOn` y `S.pending` de reservar: botón «Reservar sin cuenta» (`data-act="guestGo"`) |
| `src/actions/reserva.js` | `guestGo` → `S.guestMode = true` y `go("checkoutT")` |
| `src/router/direcciones.js` (`:82-93`) | `checkoutT` suma `sin-cuenta=1` con `S.guestMode`, junto al `con=` que agrega F1 (F1 §10.1). `reservaInvitado` → `{url:"/turnos", key:"turnos", title:"Tu reserva"}` |
| `src/router/pantallas.js` (`openCheckout`, `:147-149`) | Con `sin-cuenta=1`, `S.guestsOn` y sin sesión: `S.guestMode = true` en lugar de `needUser`. `case "turnos"`: lee `location.hash` (`^#[0-9a-f]{64}$`), si no `sessionStorage tt_reserva_abierta`; `S.guestToken` → `showClient("reservaInvitado")`. Sin token válido: «El enlace no es válido o venció» |
| `src/router.js` (`setMeta`, `:21-27`) | Para `reservaInvitado`, `<meta name="robots" content="noindex">` solo en esa pantalla (se saca al salir) |
| `src/views/cliente/checkout.js` (`#fTurno`) | Con `S.guestMode`: «Tus datos» (inputs de 16 px o más), aceptar Términos y el email repetido a la vista. Sin `captchaBox` (D51) |
| `src/actions/reserva.js` (`fTurno`) | Con `S.guestMode`: valida con `src/lib/invitado.js`, compara precios como hoy (C52), `request_id` en `sessionStorage` y `api.m.guestBook`. Ante `guest_limit`: ofrece ingresar |
| `src/lib/invitado.js` (nuevo) | Funciones puras: `normalizePhone`, `emailKey`, `validGuest`. Y el manejo de `tt_reserva` (`saveGuestToken`, `guestTokens`, `forgetGuestToken`): cada acceso con try/catch, vence al terminar el turno |
| `src/api/live/m-invitado.js` (nuevo) | `api.m.guestBook`, `api.m.guestPay` (`functions.invoke("guest-booking")`) y `api.m.guestCancel` (RPC). **Se importa desde `src/api/index.js`**, como los demás `m-*.js` (`src/api/index.js:3-10`), y lo controla `sin_demo.mjs` |
| `src/api/live/invitado.js` (nuevo) o `cuenta.js` | `guestReservation` (lectura) |
| `src/api/demo.js` / `src/demo/` | Una reserva de invitado de ejemplo con un token fijo de 64 hex (por ejemplo, 64 veces `d`), así `/turnos#ddd…` pasa el mismo control. Las mismas `api.m.*` simuladas |
| `src/views/cliente/reserva-invitado.js` (nuevo) | Profesional, dirección (link a Maps como `src/views/cliente/turno.js:114`), servicio, día, hora, estado, seña, resto, «Cancelar turno» (texto de D07), «Pagar la seña» con hold vivo y «Olvidar en este dispositivo» |
| `src/actions/invitado.js` (nuevo) | `guestCancel`, `guestPayAgain`, `guestForgetHere` |
| `src/views/cliente/pago.js` (`pagoVuelta`) | Con un `tt_reserva` del mismo turno: «Ver mi reserva» |
| `src/lib/cobro-pendiente.js` (`:67`) | `resumePendingPay` acepta un cobro de invitado (sin `S.user`) |
| `src/api/live/panel.js` (`:33-35`, `bookingFromDb`) | Pide `guest_id` → `guest: true` |
| `src/views/prestador/agenda.js` y la ficha del turno | Etiqueta «Reservó sin cuenta» (con `ic()`, D37) y el celular. Sin email |
| `src/views/prestador/bloqueo-dias.js` (`:54,57,71`) | «avisado en la app» / «les avisamos por la app» → «avisado» / «les avisamos» (al invitado le llega un email) |
| `src/views/admin/…` (pantalla de Comisión, junto a sellos) | Interruptor «Reservas sin cuenta» (`admin_set_guests`) |
| `src/lib/errores.js` (`ERRS`) | `guest_limit`, `guests_off`, `guest_needs_deposit`, `hold_expired`, `bad_guest_name`, `bad_guest_phone`, `bad_guest_email`. `errMsg` busca por substring (`:118-130`): ninguna clave nueva puede contener una existente ni quedar tapada por otra |
| `src/views/legal/terminos.js`, `privacidad.js` | §18, decisión 17 |
| `public/robots.txt` | `Disallow: /turnos$`, con `$`, como las rutas exactas del archivo (`/panel$`, `/mis-turnos$`, `/ingresar$`…, `public/robots.txt:6-18`), para no tapar slugs que empiecen con «turnos» |
| Etapa 2 | `src/views/cliente/mis-turnos.js` (tarjeta «Sumar tus reservas sin cuenta») y `api.m.claimGuest` en `m-invitado.js` |

---

## 11. Cambios en las vistas (qué ve cada uno)

- **Cliente sin cuenta:**
  - «Reservar sin cuenta» en la ventana de ingreso;
  - los datos de contacto en la confirmación;
  - la vuelta de Mercado Pago, más «Ver mi reserva»;
  - email de confirmación con «Ver mi reserva»;
  - el recordatorio de 24 h, si reservó con más de 24 h de anticipación (`bloques_5_6.sql:19`);
  - los emails de cancelación y de devolución;
  - la pantalla `/turnos`.

  No ve campanita, Mis turnos, push, sellos, seguir, reseñas ni lista de espera.
- **Cliente con cuenta:** nada cambia. En la etapa 2, la tarjeta para sumar reservas.
- **Profesional:**
  - en la Agenda y la ficha, «Reservó sin cuenta», nombre y apellido y celular, sin email;
  - los avisos de reserva nueva y cancelación, como hoy;
  - en la lista de días bloqueados, el invitado figura como de la app;
  - el interruptor por negocio, si se decide.
- **Empleado (F1):** ve el turno de invitado como cualquier otro de su agenda, con los permisos de F1.
- **Admin:**
  - el interruptor global;
  - «Para revisar · cobros» sin cambios, porque `payments.client_id` null ya se tolera.

  No ve emails de invitados (decisión 19).

---

## 12. Permisos (RLS, grants, roles)

- **Tablas nuevas** (`booking_guests`, `guest_links`):
  - RLS prendida, sin políticas;
  - `revoke all` a `public, anon, authenticated`;
  - grants solo a `service_role` (H32).
- **Acceso del invitado:** solo con funciones `security definer` que reciben el token. **La autorización es tener el
  token**, nunca `auth.uid()` ni el id del turno.
- **`bookings`:**
  - RLS y grants iguales;
  - `anon` no lee turnos (`security.sql:128-131`);
  - el profesional lee `guest_id` (un número);
  - nadie lo escribe desde la app.
- **`client_messages`:** `cm_read` igual.
- **`provider_settings.guests_ok`:** alcanza con el grant de toda la tabla (`security.sql:100`) y `ps_write`.
- **Controles que tratan "sin sesión" como "servidor".** `ps_fixed_deposit` (`profesional_4_11.sql:21-25`) y
  `walkins_cash_guard` (`mig/20261112120000_borrar_profesional.sql:15`) lo hacen.
  - Las funciones de invitados corren con `auth.uid()` null, así que **ningún control de invitados se apoya en `auth.uid()`**.
  - `guest_book` solo la ejecuta `service_role`, desde la Edge Function. Sin CAPTCHA (D51): los frenos son los de §2.5.
  - Las funciones con grant a `anon` solo tocan la reserva del token.
- **Roles nuevos:** ninguno. No se activan los inicios de sesión anónimos de Supabase: `caller()` los aceptaría como
  `authenticated` (`util.ts:138-140`). Dejarlo escrito en `docs/02-puesta-en-marcha.md` como «no activar».

---

## 13. Validaciones

**En la base** (manda la base):
- **Nombre y apellido:**
  - `btrim`, sin control ni `<>`, 1-40 cada uno;
  - `client_name = left(first || ' ' || last, 80)`. Sin el `left`, 40 + 1 + 40 = 81 rompe el check de `schema.sql:162`.
- **Celular:**
  - solo dígitos después de normalizar, 8-15 (el alta pide 8 o más: `src/actions/negocio.js:129-131`);
  - `client_phone ≤ 40` (`schema.sql:163`).
- **Email:** formato básico, ≤ 254. Se guarda tal cual; `email_norm` y `email_key` para comparar y contar.
- **Reserva:**
  - las del núcleo: servicio, profesional activo, online, D31, aviso mínimo, `ahead_days`, adicionales, `p_intake` y exclusión;
  - además: `guests_on` (y `guests_ok`), sin `reward`, sin series en la etapa 1, seña mayor que 0 antes del insert,
    límites e idempotencia;
  - D45/D33 según las decisiones 12 y 13.
- **Token:** `^[0-9a-f]{64}$`, existe, no venció, no está revocado. Si algo falla: `null`, sin decir el motivo.
- **Cancelar:** las reglas de `cancel_by_client` (`functions.sql:375-385`).

**En la app** (solo comodidad):
- las mismas reglas en `src/lib/invitado.js`, con errores por campo (`showFieldErrors`, `src/lib/sesion.js:61`);
- todo texto del invitado pasa por `esc()` en las vistas del cliente y del panel.

---

## 14. Seguridad

1. **Token:**
   - unos 244 bits (navegador) o 256 (HMAC);
   - en la base, solo sha256;
   - con vencimiento y revocación, y la misma respuesta ante cualquier fallo;
   - el mismo nivel que `mp_checkouts`, que ya está en producción.
2. **Dónde viaja:**
   - en el fragmento, que no llega al servidor ni al `Referer`;
   - se saca de la barra al cargar (§2.4);
   - queda en el `sessionStorage` de la pestaña y, el del navegador, en `localStorage` hasta que termina el turno;
   - el service worker no guarda navegaciones (`src/pwa/sw.js:52-55`);
   - en el buzón: quien tenga el email puede cancelar (§16).
3. **Enumeración:** imposible por fuerza bruta. Nada usa ids para autorizar. `/turno/<id>?pago=` ya muestra el id, pero sin
   datos (`checkout_status`, `avisos_mp.sql:95-120`). Las RPC del token no tienen tope por llamada; por qué no hace falta
   y la excepción de «Pagar la seña», en §2.5. La respuesta de D33 tampoco revela el tipo de cuenta (decisión 13 (c)).
4. **Pedidos automatizados** (D51, sin CAPTCHA):
   - nada distingue a una persona de un programa al reservar;
   - límites por `email_key`, celular y negocio, con candados en orden fijo. No son "duros" contra un atacante con muchos
     emails y celulares (§16, riesgos 6 y 7);
   - el hold de 10 minutos se libera solo (`tt-expire-holds`);
   - la seña pone un costo real: ningún turno queda tomado más de 10 minutos sin pagar;
   - si hay abuso: el interruptor por negocio, el global y volver a evaluar el CAPTCHA.
5. **Spam a terceros:** sin pago no sale ningún email al invitado. No hay opcionales ni marketing para invitados.
6. **Datos personales:**
   - el email no llega al profesional;
   - Mercado Pago recibe el email como `payer.email`, como hoy con las cuentas (`mp-create-preference/index.ts:67`);
   - no se guarda la IP.
7. **Dinero:**
   - el monto sale de la base (`mp-create-preference/index.ts:28-30`);
   - **un pago aprobado nunca queda sin turno ni sin devolución:** `confirm_payment_core` no se toca **y** todo lo nuevo que
     corre dentro de su transacción (los avisos al invitado, `client_messages_email`, `bookings_guest_client`) va envuelto
     en `exception when others` (§8.2), con su prueba en `test_cobros.py` (§15).
8. **Hora:** `now()` y `provider_tz` en la base. Nada nuevo con `current_date`.
9. **Sin `service_role` en el frontend:** la clave vive en la Edge Function. `GUEST_LINK_KEY` es secreto de Edge
   Functions, nunca del repo.

---

## 15. Pruebas automatizadas

**Base: archivo nuevo `pruebas/test_invitados.py`**, con su base limpia en `.github/workflows/pruebas.yml`, como `test_cobros` y `test_emails`.
- **Las suites actuales en verde sin tocarlas** (envoltorios de `book_slot` y `cancel_by_client`).
- **Permisos y reserva:**
  - con `guests_on = false`: `guests_off`;
  - `anon` y `authenticated` no pueden ejecutar `guest_book` ni `guest_email_link`;
  - como `service_role`: `hold` con `client_id null`, `guest_id`, `client_name` «Nombre Apellido», `client_phone`
    normalizado e `intake` guardado.
- **Validaciones:**
  - nombre vacío, de 41 caracteres o con `<script>`; celular de 7 dígitos; email sin @;
  - **nombre y apellido de 40 caracteres cada uno**: el turno se crea, con `client_name` de 80.
- **Seña y pago:** servicio de precio 0 → `guest_needs_deposit`, **sin filas** en `bookings` ni en `client_messages`;
  `reward` → `bad_pay`.
- **Exclusión:** dos invitados al mismo horario → `slot_taken`; un invitado contra un turno con cuenta, igual (sobre la
  constraint vigente, la de F1, IMP I-3).
- **Integrante (F1):** invitado con integrante elegido y con «Cualquiera»; un integrante de otro negocio o que no hace el
  servicio → el error de F1 (`staff_not_available`).
- **D33 (si X-8 (c)):** el email de un dueño → `guest_limit`, igual que el tope, sin filas.
- **`link_client`:** una cuenta homónima no adopta la ficha creada para un invitado.
- **Idempotencia:**
  - el mismo `request_id` dos veces → los mismos `booking_ids`, un token nuevo que anda y los límites sin gastar;
  - el mismo `request_id` con otro horario → `bad_request`.
- **Límites:**
  - el tope por `email_key` con `ana+1@gmail.com` y `a.na@gmail.com` cuenta como la misma dirección;
  - el tope por celular;
  - el tope por negocio: 3 sin integrantes extra, más los de cada integrante activo, y nunca más que el máximo (D51, X-2);
  - dos conexiones en paralelo con el mismo email en **negocios distintos** no pasan el tope.
- **Cuenta que cobra (D49, D50):** un invitado y una cuenta que reservan con el mismo integrante y en las mismas
  condiciones guardan la misma `charge_account_id`; `guest_book` no tiene parámetro de cuenta.
- **La prueba que falta hoy:** `too_many_holds` y `too_many_attempts` para cuentas, en lugar del placeholder de `test_db.py:242`.
- **`guest_reservation`:**
  - con token válido, datos mínimos y el email enmascarado;
  - formato inválido, inexistente, vencido o revocado → exactamente `null`;
  - el token de otra reserva no ve nada;
  - el enlace del email marca `email_verified_at`, y una segunda lectura no lo vuelve a escribir;
  - con el profesional suspendido, la reserva se ve y se puede cancelar (IMP E-12).
- **`guest_cancel`:**
  - `hold` → `expired`;
  - `confirmed` futuro → `cancelled_client`, sin devolución;
  - empezado → `cannot_cancel`;
  - turno de otra reserva → `not_found`.
- **`bookings_guest_app`:** `guest_id` en un turno `manual` falla.
- **`block_days`:** el invitado sale `app: true` y recibe su aviso `cancel` con `guest_id`.
- **Fichas:**
  - `mark_booking` y `undo_attendance` usan `provider_client_id`;
  - dos «Juan Pérez» con celulares distintos → dos fichas;
  - el mismo nombre y el mismo celular con otro formato («2284 123456» y «2284123456») → la misma ficha;
  - una ficha a mano con el mismo nombre y **otro** celular no se toca.
- **`guests_purge`:** borra los enlaces vencidos (y, según la decisión 15, anonimiza; con `guest_forget`, sus casos de §8.5).

**`pruebas/test_cobros.py`:**
- Pago de un invitado (`confirm_payment`): confirma y `payments.client_id` queda null.
- D16, D17, D18, D29, D43 (`provider_suspended`) y `slot_taken` con invitado: cada uno deja su `refund_request` **y** su
  `client_messages` con `guest_id`.
- `cancel_by_provider` de un invitado: devolución D08 y aviso.
- **Aviso de invitado que falla a propósito:** por ejemplo, un trigger de prueba que tira error en `client_messages` con
  `guest_id`. El pago queda `processed`, el turno `confirmed` y no hay mensaje. Lo mismo con `bookings_guest_client`.
- `TODO_EN_UNO` dos veces (`test_cobros.py:958-975`): la migración se puede volver a correr.

**`pruebas/test_emails.py`:**
- Para invitados:
  - `conf`, `r24` y `cancel` en `email_outbox` con `user_id null`;
  - sin `rev`;
  - con `to_email` del invitado y `guest = true`.
- `guest_email_link` dos veces con la misma fila → un solo enlace.
- Anonimizado → `no_email`.
- Las cuentas siguen con la regla de `email_confirmed_at`.

**`pruebas/test_push.py`:** ningún `push_outbox` para invitados; el profesional sigue recibiendo `new_booking`/`client_cancel`.

**`pruebas/test_mudanza.py`:** la migración sobre la base de la versión 31; los turnos viejos quedan con `guest_id null`.

**`pruebas/funciones/funciones.ts`** (MP falso):
- **`guest-booking book`:**
  - `init_point`, el token de regreso y el enlace;
  - la preferencia trae `payer.email` del invitado, `metadata` sin `user_id` y el mismo `marketplace_fee` y `notification_url`;
  - si falla MP al crear la preferencia: **todos** los holds liberados;
  - el mismo `request_id` dos veces: la misma reserva.
- **`guest-booking pay`:** con token propio anda; con uno ajeno o vencido, el error genérico; dos `pay` seguidos en menos
  de 15 s abren un solo `mp_checkouts`.
- **`guest-booking book` con `staff`:** la preferencia es del mismo negocio y sale de la cuenta guardada en el turno
  (`charge_account_id`); con una cuenta secundaria (D49), la de ese integrante, igual que con `mp-create-preference`.
- **`mp-create-preference`:** con sesión, sin cambios.
- **`email-send` con invitado:**
  - botón `/turnos#<64 hex>` y sin `/cuenta`;
  - **un reintento manda el mismo enlace**;
  - sin `GUEST_LINK_KEY`, la fila de invitado falla y la de cuenta sale.
- `deno check` de la función nueva.

**`pruebas/funciones/avisos.ts`:** sumar a la tabla los avisos de invitado (`conf`, `r24`, `cancel` del profesional y de
`block_days`, el «no pudimos confirmar» y el de pago devuelto), desde la acción real hasta el Resend falso.

**`pruebas/e2e_server.js`:** simular `guest-booking` (hoy simula `mp-create-preference` con `claims.sub`, `:138-140`).

**`pruebas/e2e.js`:**
- perfil → «Reservar sin cuenta» → datos → pagar (MP falso) → vuelta → «Ver mi reserva» → cancelar;
- el enlace del email abierto en un contexto nuevo, sin `localStorage`;
- token vencido;
- el panel muestra «Reservó sin cuenta».

**`pruebas/rutas.js`** (con el `con=` de F1 en las URL de reservar):
- `/turnos` sin hash, con hash inválido y con hash válido;
- **con hash válido, recargar y seguir viendo la reserva**; atrás y adelante;
- la barra queda en `/turnos` y `tt_here` no tiene el token;
- **recargar `/<slug>/reservar?…&sin-cuenta=1` sin sesión** muestra la confirmación de invitado y no la ventana de ingreso;
- con `guests_on` apagado, `sin-cuenta=1` lleva a ingresar.

**`pruebas/pwa.js`:** `/turnos` no se guarda en la caché.

**`pruebas/unidad.mjs`:** `src/lib/invitado.js`: normalización, `emailKey`, validaciones (nombre de 40 + 40),
`tt_reserva` con un `localStorage` que tira error y vencimiento al terminar el turno.

**`crawl.js`, `ancho.mjs`, `audit_clicks.py`, `sin_demo.mjs`:** las pantallas nuevas con datos de demo; los `data-act`
registrados; `m-invitado.js` en el build.

**`comparar.mjs`:** las diferencias a propósito (ingreso y confirmación).

---

## 16. Riesgos

1. **Refactor de `book_slot`** (5 versiones). Mitigación: el envoltorio con la misma firma y las suites actuales en verde
   sin tocarlas. Va en un bloque propio y compartido con F1, sin cambio de comportamiento (R0, bloque 2 del plan, §19).
2. **Redefinir `payment_mp_update` y `emails_due`.** `emails_due` cambia su tipo de retorno. Mitigación: `drop … if exists`,
   los grants de nuevo y pruebas de cada rama.
3. **Código nuevo dentro de la transacción del pago.** Mitigación: los bloques protegidos (§8.2) y su prueba. Costo: si
   falla el aviso, el invitado no recibe email (queda un `warning` en los logs de la base); se acepta, porque es mejor que
   un pago sin registrar.
4. **`client_messages.user_id` y `email_outbox.user_id` nullable.** Hay que revisar una por una las consultas que suponen
   `user_id` (§7).
5. **El email mal escrito o ajeno.** El dueño de esa dirección recibe el enlace y **puede cancelar el turno**, y el
   invitado pierde la seña (D07).
   - Mitigación en la etapa 1: el email repetido en la confirmación y el enlace del navegador.
   - En la etapa 2: «Cerrar los otros enlaces».
   - Pasar las reservas a una cuenta **nunca** se hace por un email sin verificar (§8.5).
6. **Saturar el canal de invitados de un negocio.** El tope de holds por negocio protege la agenda, pero permite bloquear
   las reservas sin cuenta de ese negocio cada 10 minutos (las cuentas no se ven afectadas).
   - Mitigación (D51): los límites por contacto, el hold de 10 minutos y los interruptores (por negocio, decisión 5, y
     el global).
   - Si pasa, se mide y se ajusta el tope (decisión 4).
7. **Sin CAPTCHA, los límites por contacto se esquivan** (D51). Alguien con muchos emails y celulares inventados puede
   ocupar horarios 10 minutos sin pagar. El tope por negocio limita cuántos a la vez, pero también puede trabar las
   reservas sin cuenta de ese negocio mientras dura (riesgo 6). La seña es la barrera real: nadie se queda con un turno
   sin pagar.
   - Mitigación: si pasa, el profesional apaga las reservas sin cuenta de su negocio (interruptor por negocio) y se puede
     volver a evaluar el CAPTCHA (D51).
8. **Demora del email:** hasta 5 minutos (`emails.sql:195`). El enlace ya está en el navegador desde el primer momento.
9. **Mercado Pago con invitados en una preferencia de marketplace.**
   - **Pagar sin cuenta de MP está confirmado** (MP-8a): «Opción de pagar sin cuenta de Mercado Pago, como usuario
     invitado» (https://www.mercadopago.com.ar/developers/es/docs/checkout-pro/overview, consultada el 29/11/2026). Lo
     único documentado que lo corta es `purpose: "wallet_purchase"` («no será posible recibir pagos de usuarios no
     registrados en Mercado Pago»,
     https://www.mercadopago.com.ar/developers/es/docs/checkout-pro-preferences/additional-settings/mp-wallet). Hoy
     TuTiempo no lo manda (`mp-create-preference/index.ts:53-70`) y `_shared/preferencia.ts` tampoco tiene que mandarlo.
   - **Invitado + `marketplace_fee` no figura en la doc oficial revisada**
     (https://www.mercadopago.com.ar/developers/es/docs/checkout-pro-preferences/how-tos/integrate-marketplace, la guía
     de Split 1:1 y la de `mp-wallet`): ninguna dice que se pueda ni que no. **Sigue como supuesto a confirmar en la
     prueba real** antes de prender `guests_on` (decisión 20).
   - La guía de Split 1:1
     (https://www.mercadopago.com.ar/developers/es/docs/split-payments/split-1-1/integration-configuration/integrate-marketplace)
     dice que la solución «sólo permite realizar pagos con dinero en cuenta entre cuentas de Mercado Pago». Es ambiguo,
     porque hoy se cobra con Checkout Pro y otros medios. No se da por hecho en ningún sentido: va a la misma prueba.
   - No hay entorno de prueba remoto activo (CLAUDE.md, «Despliegue a prueba»: apagado desde el 12/11). Y **con
     credenciales de prueba MP no manda avisos**: «Los pagos de prueba, creados con credenciales de prueba, no enviarán
     notificaciones» (https://www.mercadopago.com.ar/developers/es/docs/checkout-pro/payment-notifications). La prueba
     del invitado tiene que ser un cobro con credenciales productivas; el aviso suelto también se puede probar con
     «Simular» de Tus integraciones. Decisión 20.
10. **Fichas por nombre en el panel:** `store.CLIENTS` se arma por `row.name` (`src/api/live/panel.js:198-200`) y la base
    es única por `lower(name)` (`schema.sql:224`). Una ficha con sufijo no se ve ligada al turno en el panel. Ya pasa con
    las cuentas (`link_client`); F3 lo hace más probable.
11. **D45 se puede esquivar** reservando como invitado. Ya se esquiva hoy creando otra cuenta, porque `client_blocks` es por
    `user_id` (`eliminar_bloquear.sql:25-30`).
12. **Legales:** cambia una regla de los Términos y el uso de los datos de la Privacidad, que es el texto del abogado
    (D13, `docs/01-decisiones.md:19`).
13. **Idempotencia de la preferencia:** `pref-<ids>` (`mp-create-preference/index.ts:73`). Pagar de nuevo un hold reusa la
    clave con otro token de regreso. Es lo mismo que hoy con las cuentas (R-C1 del análisis de F2,
    `docs/analisis/funcionalidad-multiples-mercado-pago.md:246`). No empeora.
14. **Orden de despliegue:** cada pieza se despliega a mano y por separado. Mitigación: el interruptor apagado y el orden
    de §19.
15. **Datos personales sin plazo de borrado.** Con la etapa 1 sola, `booking_guests` guarda nombre, apellido, celular y
    email sin fecha de fin, y el invitado no tiene cómo pedir el borrado desde la app. La Privacidad vigente promete la
    supresión a pedido por `contacto@tutiempo.com.ar` (`src/views/legal/privacidad.js:20`), que hoy se atendería a mano.
    Mitigación: la decisión 15 como condición para prender `guests_on` (§19).
16. **RPC del token sin tope por llamada.** Es la misma exposición que `checkout_status` (§2.5). Mitigación: la entropía
    del token, la respuesta `null` uniforme, cero escrituras con un token inválido y el freno de 15 s en «Pagar la seña».
    Si se ve abuso, el tope va en la plataforma o en una Edge Function.

---

## 17. Impacto sobre funcionalidades existentes

| Funcionalidad | Impacto |
|---|---|
| Reserva con cuenta | Ninguno visible. `book_slot` pasa a ser un envoltorio |
| Demo | Una reserva de invitado de ejemplo, con las mismas `api.m.*` simuladas. Nada de `src/demo/` en producción (`sin_demo.mjs`) |
| Pagos y devoluciones | Mismo circuito. Las devoluciones D08, D16, D17, D18, D29 y D43, iguales; ahora además le avisan al invitado. `confirm_payment_core` sin cambios |
| Notificaciones | Email al invitado (`conf`, `r24`, `cancel`). Push y campanita sin cambios. El profesional recibe todo igual. El texto del panel de días bloqueados deja de decir «por la app» |
| Caja y Finanzas | Los turnos de invitado son turnos `app`: entran igual en la seña cobrada, el resto en el local (`set_rest_*`) y la caja. No revisé `provider_finance` en detalle: lo tiene que cubrir una prueba con un turno de invitado atendido |
| Sellos | Un invitado no suma (`functions.sql:441-445`). Al pasar las reservas a una cuenta (etapa 2), las ya atendidas tampoco (decisión 14) |
| Reseñas | Un invitado no puede reseñar (`reviews_insert`, `security.sql:163-169`). Sin `rev` para invitados. En la etapa 2, ver la decisión 14 |
| Seguidores, ofertas, novedades, lista de espera | No aplican: son por cuenta |
| Feriados | Sin cambios: `slot_starts` no da horarios en feriados cerrados para nadie |
| Bloqueos de clientes (D45) | No alcanzan al invitado (decisión 12) |
| Cuentas de negocio (D33) | Con sesión, el camino de siempre. Sin sesión, decisión 13 |
| Bloqueo de días (D09) | Se cancela sin devolución, como a todos. El invitado recibe el email y el profesional ve su celular |
| Admin | El interruptor global. «Para revisar» sin cambios |
| Borrar profesional | `provider_teardown` cancela los turnos futuros de la app (`borrar_profesional.sql:45-64`; la cancelación de los turnos de la app, en `:50-52`); los de invitado devuelven y avisan igual |
| Borrar cuenta | `delete_my_account` no toca invitados |
| PWA | `/turnos` sin caché, como cualquier navegación |
| Rutas | `/turnos` ya es palabra reservada (`src/lib/rutas.js:37`); el modo invitado viaja como `?sin-cuenta=1` |
| Preguntas previas | `guest_book` las acepta. El hueco que ya existe en vivo (`admin.js:193`, `panel.js:33-35`) es aparte |

---

## 18. Decisiones abiertas para Bruno y el cliente

Ninguna de estas reglas está en el SQL. En `docs/01-decisiones.md` están solo las que decidió el cliente el 4/12/2026
(D51 y D52), marcadas acá como **Decidido**; las demás siguen abiertas. Para cada una hay opciones y una recomendación.
En los otros documentos se citan como **F3-n** (IMP, convenciones). Las que IMP cruzó con F1 y la auditoría llevan su
referencia; donde IMP cambió la recomendación, vale la de IMP y queda marcado **Sin efecto**.

1. **¿Email obligatorio?**
   - a) Sí.
   - b) Opcional, y entonces el enlace queda solo en el navegador.
   - **Recomiendo (a):** es el único canal de aviso, también de las devoluciones.
2. **¿Emails a direcciones sin confirmar?** D25 dice «solo a emails confirmados».
   - a) Sí, solo los de una reserva pagada.
   - b) Verificar antes con un código, lo que necesita un envío inmediato y suma fricción.
   - **Recomiendo (a)**, y actualizar D25.
3. **Servicio de precio 0** (seña 0; la seña del 30% en lo demás ya la fija D06).
   - a) Sin reserva de invitado: solo con cuenta.
   - b) Permitirlo.
   - **Decidido (D51): (a).** La reserva sin cuenta siempre exige pagar la seña.
4. **Límites, su alcance y el CAPTCHA.**
   - **Decidido (D51):**
     - sin CAPTCHA (nada de Turnstile en la reserva del invitado ni en «Reenviarme el enlace»);
     - 2 holds vivos y 6 intentos por día por `email_key` y por celular, en todos los negocios;
     - por negocio, 3 holds de invitado vivos más algunos por cada integrante activo, con un máximo (X-2 (b));
     - el hold de 10 minutos, igual que con cuenta.
   - **Sigue abierto:** el número máximo del tope por negocio (y cuántos suma cada integrante, que D51 tampoco fija).
   - **Recomiendo**, sin cambios: sin límite por IP en la etapa 1, normalizar los alias y, al llegar al tope, ofrecer
     ingresar.
5. **¿Interruptor por negocio (`guests_ok`)?**
   - a) Sí, en la etapa 1. Es barato y es la salida del profesional ante el hueco de D45.
   - b) Solo el global.
   - **Recomiendo (a)**, prendido por defecto.
   - **Pregunta nueva:** D51 nombra el interruptor por negocio como la respuesta si hay abuso. ¿Eso confirma (a), en la
     etapa 1? Con (b), ante un abuso solo queda apagar las reservas sin cuenta de todos los negocios.
6. **Series para invitados:** **recomiendo** no en la etapa 1.
7. **Vida del enlace:** **recomiendo** el fin del último turno + 30 días en la base. En el navegador, `tt_reserva` vence al
   terminar el turno.
8. **Modificar la reserva** (AUD-DA-11). El pedido lo incluye; hoy no existe para nadie (F02). Esbozo y costo en §2.7.
   - a) Etapa 1 sin modificar: «Para cambiar el día, cancelá y reservá de nuevo», con el aviso de D07 (pierde la seña).
   - b) `move_booking` para todos (cuentas e invitados), en un bloque propio después del bloque 8 y de F1 Etapa 1
     (§2.7, tamaño M a L). Si se elige, hay que decidir además:
     - **hasta cuánto antes** se puede mover (como referencia, la reserva ya usa el aviso mínimo del negocio,
       `notice_min`, `comision_total.sql:102`) y **cuántas veces** (si no hay límite, mover reemplaza a cancelar y D07
       queda sin efecto);
     - **si el horario nuevo tiene otro precio** (happy hour): b1) solo a un horario del mismo precio
       (`move_price_changed`); b2) recalcular el precio y que la diferencia vaya al resto que se cobra en el local,
       conservando la seña y la comisión ya cobradas (la comisión es sobre el precio, D34, así que quedaría calculada
       sobre el precio viejo); b3) cobrar o devolver la diferencia online (otro cobro o una devolución parcial: toca el
       circuito de pagos y `confirm_payment_core`).
   - **Recomiendo (a) en la etapa 1.** Si el cliente lo quiere ya, (b) con b1 y un solo cambio por turno: es lo único que
     no mueve dinero. b3 no la recomiendo sin un análisis aparte.
9. **Cancelación del invitado:** **recomiendo** la misma regla D07. Sigue «validar con abogado» (L10, `docs/11-legales.md:53`),
   y pesa más en una compra a distancia sin cuenta.
10. **¿Constancia por email cuando el invitado cancela?** Hoy una cuenta no la recibe (`functions.sql:384-388`).
    **Recomiendo** que sí para el invitado, que no tiene otro lugar donde verlo. Para las cuentas, que decida Bruno.
11. **Pedido de reseña (`rev`) al invitado:** **recomiendo** no mandarlo.
12. **D45:** ¿un cliente bloqueado puede reservar como invitado?
    - a) Aceptar el hueco: D45 bloquea «solo a quien tiene cuenta», `docs/01-decisiones.md:51`.
    - b) Bloquear también por celular o email, siempre con `no_slots`.
    - **Recomiendo (a)** en la etapa 1, con `guests_ok` como salida, y evaluar (b) con uso real. Coincide con IMP X-4 (a)
      (IMP I-8); la recomendación de la auditoría de bloquear por contacto (AUD-DA-10) quedó sin efecto para la etapa 1.
13. **D33:** ¿alguien con una cuenta de negocio puede reservar sin sesión con ese email? (IMP X-8, E-8)
    - a) Rechazarlo con `business_account` si el email coincide con el de un dueño. **Sin efecto (IMP X-8):** esa
      respuesta dice que el email es de una cuenta de negocio (enumeración).
    - b) Aceptar el hueco, como en D45.
    - c) Rechazarlo con un error genérico.
    - **Recomiendo (c), como IMP X-8.** La forma más simple: el mismo código que el tope, `guest_limit` (§8.1, paso 4),
      con el mensaje «Ingresá o creá una cuenta para reservar», que a un dueño lo lleva a ingresar y ahí ve el aviso de
      D33 (`blockBusiness`, `src/actions/cuentas.js:12-23`). Ninguna respuesta distinta de «aceptado» es del todo
      indistinguible. Sin CAPTCHA (D51), probar muchos emails solo lo frenan los topes por contacto, y la respuesta es
      la misma que la del tope.
14. **Pasar las reservas a una cuenta (etapa 2):**
    - a) Solo desde el enlace (token), con sesión y el mismo email confirmado.
    - b) Además, todas las que tengan `email_verified_at` y el mismo email.
    - c) Por email sin verificar. **Descartada**: entrega turnos ajenos y el derecho a cancelarlos y a reseñarlos.
    - **Recomiendo (a)**, como IMP I-10. La «adopción por email verificado» de la auditoría (AUD-DA-12) es la opción (b)
      y quedó sin efecto como recomendación.
    - Sub-decisiones:
      - **¿`payments.client_id` pasa a la cuenta?** Hoy queda null (`cobros.sql:83`) y la política de lectura va por
        `client_id` (`:194-195`). **Recomiendo** que sí, cuando todos los turnos de ese pago pasan a la misma cuenta.
      - **¿Se puede reseñar lo atendido como invitado?** **Recomiendo** que sí, porque con (a) está probado que es la misma persona.
      - **¿Sellos por lo atendido antes?** **Recomiendo** que no.
15. **Retención y borrado de los datos del invitado, y en qué etapa.** ¿A cuántos días del último turno se anonimiza,
    puede pedirlo él (`guest_forget`) y **tiene que estar antes de prender `guests_on`**?
    - Con la etapa 1 sola, `guests_purge` borra solo enlaces: los datos de `booking_guests` (nombre, apellido, celular,
      email) quedan sin plazo y el invitado no tiene cómo pedir el borrado desde la app. La Privacidad vigente promete la
      supresión a pedido por email (`src/views/legal/privacidad.js:20`, Ley 25.326).
    - Opciones de etapa:
      - a) Traer a la etapa 1 la anonimización por retención en `guests_purge` y `guest_forget(p_token)` (§8.1). Es una
        función, una rama de `guests_purge` y sus pruebas; no toca dinero.
      - b) Dejarlos en la etapa 2, y antes de prender `guests_on` tener el plazo aprobado por el abogado y un
        procedimiento escrito para atender a mano los pedidos que lleguen por email (lo corre Bruno en el SQL Editor).
      - c) No prender `guests_on` hasta la etapa 2.
    - **Recomiendo (a):** es barato y no deja un pedido legal atado a una tarea manual. En cualquier caso, **esta decisión
      tomada y aprobada por el abogado es condición para prender `guests_on`** (§19), junto con la 17 y la 20.
    - En el repo no hay un plazo para esto.
    - Como referencia interna, las cuentas de MP desconectadas se guardan 180 días después del último pago para poder
      devolver (`docs/02-puesta-en-marcha.md:392-393`).
    - **Recomiendo** 180 días por esa misma razón, y que se pueda borrar sin turnos futuros.
    - Hay que confirmarlo con el abogado (Ley 25.326).
    - También decidir si al anonimizar el nombre de la agenda pasa a «Cliente eliminado», como en `delete_my_account`
      (`functions.sql:565,568`; L8), o se conserva, como en los turnos a mano.
16. **Recuperar el enlace (etapa 2).** El pedido incluye «consultar». Si el invitado perdió el navegador y el email no le
    llegó, hoy no tiene salida. **Recomiendo** «Reenviarme el enlace»:
    - sin CAPTCHA (D51) y con tope por dirección;
    - siempre la misma respuesta («si hay una reserva con ese email, te lo mandamos»);
    - un email que solo sale si hay una reserva pagada.
17. **Textos legales:**
    - Términos: cambiar «Para reservar necesitás una cuenta» (`terminos.js:21`) y explicar el enlace.
    - Privacidad (texto del abogado, D13): sumar la reserva sin cuenta, el enlace guardado en el navegador y la retención.
    - Menores (L14): con invitados no hay ningún control.
    - Retención y borrado del invitado: el plazo y el canal que salgan de la decisión 15.
    - **Recomiendo** pasárselo al abogado antes de prender `guests_on`, junto con la decisión 15, y registrarlo en
      `docs/11-legales.md`.
18. **¿Email inmediato?** **Recomiendo** dejar el cron de 5 minutos en la etapa 1 y medir.
19. **¿El admin ve el email del invitado para soporte?** **Recomiendo** que no en la etapa 1.
20. **Prueba con Mercado Pago real:** ¿proyecto de prueba aparte o un cobro controlado en producción con un negocio interno?
    **Recomiendo** volver a prender un proyecto de prueba (docs/10) antes de F2 y F3, **con credenciales productivas de
    Mercado Pago** (un cobro chico y controlado): con credenciales de prueba MP no manda avisos al webhook
    (https://www.mercadopago.com.ar/developers/es/docs/checkout-pro/payment-notifications, 29/11/2026). Ajuste por la
    verificación de la doc: el proyecto de prueba solo no alcanza si cobra con credenciales de prueba.
    Qué tiene que contestar: que un invitado pague una preferencia con `marketplace_fee` (no figura en la doc, §16 riesgo 9),
    que el aviso llegue firmado a la `notification_url` y que la vuelta con `?pago=…&mp=…` funcione.
    - D52 fija **cuándo** (después de F3 apagado y antes de prender F3), no **dónde**: la pregunta de arriba sigue abierta.
21. **Registrar todo como decisión** en `docs/01-decisiones.md` antes de programar. D51 y D52 ya están (4/12/2026); el
    resto de esta lista, no.

---

## 19. Dependencias con las otras dos funcionalidades y orden

**Con F1 (empleados)**
- El núcleo de reserva recibe el integrante (elegido o «Cualquiera», según F1). `guest_book(…, p_staff)` y
  `guest-booking` (`staff`) lo pasan **sin lógica propia** (IMP I-11). El refactor del núcleo se hace **una sola vez**, en
  R0, con la firma de IMP §2.2.4; F1 completa `p_staff` y F3 completa `p_guest`, cada uno con `create or replace` de la
  misma firma (§8.1).
- Si F1 cambia `bookings_no_overlap` a "por integrante", F3 no se entera: depende solo de que el choque salga como
  `exclusion_violation` → `slot_taken` (IMP I-3). El invitado reserva un turno común.
- En `/turnos` y en los emails hay que mostrar con quién es el turno (`guest_reservation` con `staff_name`, §8.1). Para los
  emails hace falta el marcador que agregue F1 (hoy hay `{nombre}`, `{barberia}`, `{dia}`, `{hora}`, `{direccion}`,
  `{link}`, `eliminar_bloquear.sql:193-196`; IMP X-7).
- Lo que el empleado ve de un invitado (nombre y celular, nunca email) lo define F1 (IMP I-17).
- `block_days` se redefine sobre la versión de F1 (IMP I-12). Un `move_booking` (§2.7) tendría que respetar el integrante.

**Con F2 (varias cuentas de Mercado Pago)**
- `guest-booking` y `mp-create-preference` comparten `_shared/preferencia.ts`. `mp-create-preference` no se abre sin
  sesión (IMP I-13).
- **La cuenta que cobra (D49, D50, D52).** Con el orden de D52, F3 llega **después** de las cuentas secundarias. Entonces:
  - la cuenta que cobra se fija al reservar, antes de pagar, con la única función de la base que la resuelve (D50:
    `bookings.charge_account_id`, null = la principal), y queda guardada en el turno;
  - `guest_book` llama al mismo núcleo y obtiene la misma cuenta que una reserva con cuenta con ese integrante y horario
    (las reglas de D49; por ejemplo, el turno con Pablo lo cobra la cuenta de Pablo);
  - la preferencia del invitado sale de la cuenta guardada en el turno. **El camino del invitado nunca elige la cuenta
    por su cuenta**: ni `guest_book`, ni `guest-booking`, ni `action:"pay"`;
  - el precio (seña, comisión de TuTiempo y costo de MP del plazo) es el de esa cuenta (D49), igual que con cuenta;
  - la regla de D49 de no dar de baja a un empleado ni desconectar su Mercado Pago con turnos pagados a futuro cuenta
    también los turnos de invitados (son turnos `app` comunes).
- `checkout_open`, `mp_checkouts`, `payments.mp_account_id` y `refund_request` no cambian para invitados: la devolución sale
  de la cuenta que cobró.
- `emails_due` se redefine sobre la versión de F2 Etapa 1 (IMP I-12), y la prueba «aviso de invitado que falla a
  propósito» se corre contra la versión de `confirm_payment_core` que deje F2 (IMP I-4).

**Orden de bloques (D52).** El cliente fijó el orden: refuerzo de Mercado Pago → F1 (empleados) → cuentas secundarias
(D49) → F3 apagado → cobro real de prueba → prender F3. Los números de bloque son los de
`docs/analisis/plan-implementacion.md` §0 y §3.1; lo que cambia D52 es que las cuentas secundarias (hoy bloque 11, F2
Etapa 2, que iba al final) pasan antes de F3. Cada etapa de código en su rama, con su PR a `developer` y sus pruebas, y
antes de cualquier migración en producción se avisa a Bruno. Lo que le toca a F3:
1. **Bloque 0:** decisiones de §18 registradas en `docs/01-decisiones.md`, junto con las de F1, F2 y X-n (D51 y D52 ya
   están).
2. **P0:** las pruebas que faltan hoy (antiabuso de `book_slot` en lugar de `test_db.py:242`, `test_load.py`, carrera).
3. **Bloque 1 · refuerzo de Mercado Pago (F2 Etapa 1):** arregla riesgos de hoy y deja `confirm_payment_core`,
   `emails_due` y `push_due` en la versión sobre la que se construye F3.
4. **Bloque 2 · R0:** `book_slot_core` (firma de IMP §2.2.4), `cancel_client_core` y `_shared/preferencia.ts`, sin cambio de
   comportamiento y con las suites actuales en verde.
5. **Bloques 3a y 3b · F1 Etapa 1:** `p_staff` en el núcleo y en `book_slot`, la constraint por integrante y `con=`. Con
   la cuenta que cobra ya prevista (D50: `charge_account_id` y la función que la resuelve, que en F1 devuelve siempre
   la principal).
6. **Cuentas secundarias (D49; bloque 11 del plan):** la función que resuelve la cuenta pasa a aplicar las reglas de
   D49, y `_shared/preferencia.ts` cobra con la cuenta guardada en el turno. F3 se construye sobre esto (arriba, «Con F2»).
7. **Bloque 4 · F3 Etapa 1, base:** §5 y §8.1-8.2, con `test_invitados`, `test_db`, `test_cobros`, `test_emails`,
   `test_push` y `test_mudanza`.
8. **Bloque 5 · F3 Etapa 1, Edge Functions:** `guest-booking`, `email-send` y `_shared/email.ts` (`test:funciones`,
   `test:avisos`).
9. **Bloque 6 · F3 Etapa 1, frontend**, en vivo y en la demo, con los textos del panel y los legales (`test:unidad`,
   `crawl`, `ancho`, `clicks`, `sin-demo`, `e2e`, `rutas`, `captcha` (la suite de hoy, sin casos de invitado), `pwa`,
   `partes`, `comparar`). Todo con `guests_on` apagado.
10. **Bloque 7 · cobro real de prueba** (decisión 20).
11. **Bloque 8 · prender `guests_on`.**
12. **Bloque 10 · F3 Etapa 2**, cuando la etapa 1 tenga uso real. Si se aprueba la decisión 8 (b), `move_booking` va en un
    bloque propio en paralelo (§2.7).

Con este orden, F3 no tiene que rehacer `guest_book` ni `guest-booking` cuando llegan `p_staff` o las cuentas
secundarias: las dos ya están en el núcleo y en `_shared/preferencia.ts`.

**Observación de D52:** las cuentas secundarias llegan a producción antes del cobro real de prueba (bloque 7). Conviene
que salgan apagadas (o probadas en el proyecto de prueba aparte) hasta ese cobro real; el cobro de invitado se prueba en
el mismo bloque 7.

**Condiciones para prender `guests_on`** (bloque 8):
- bloques 4, 5 y 6 en producción;
- el cobro de invitado aprobado con Mercado Pago real, con credenciales productivas y su aviso recibido (decisión 20);
- los textos legales aprobados por el abogado (decisión 17);
- **la retención y el borrado de los datos del invitado resueltos** (decisión 15): con la opción (a), `guest_forget` y la
  anonimización ya desplegadas en el bloque 4; con (b), el plazo aprobado y el procedimiento manual escrito;
- las decisiones de F3 registradas en `docs/01-decisiones.md` (D51 y D52 ya lo están), con el máximo del tope por
  negocio fijado (decisión 4).

**Orden de despliegue de la etapa 1** (lo hace Bruno; cada pieza se despliega a mano; es el de
`docs/analisis/plan-implementacion.md` §3.2, pasos 5 a 9, después de los bloques 1, 2, 3a y 3b y de las cuentas
secundarias, D52):
1. El secreto de Edge Functions `GUEST_LINK_KEY` (sin secreto de CAPTCHA, D51).
2. Las Edge Functions:
   - `email-send`: tolera un `emails_due` sin la columna `guest`;
   - `guest-booking`: no la llama nadie todavía.

   (`mp-create-preference` refactorizada ya salió con R0, bloque 2, y cobra con la cuenta guardada en el turno desde las
   cuentas secundarias.)
3. La migración del bloque 4. Con `guests_on = false` nada cambia para nadie.
4. El frontend del bloque 6: sin `guests_on`, no muestra «Reservar sin cuenta».
5. Las condiciones de arriba.
6. Prender `guests_on` desde el admin.

Al revés no anda: si la base llegara antes que `email-send`, un email de invitado saldría con «Ver mis turnos» → `/mis-turnos`
(`email.ts:33`), que pide sesión. El interruptor apagado evita que eso pase aunque el orden falle.
