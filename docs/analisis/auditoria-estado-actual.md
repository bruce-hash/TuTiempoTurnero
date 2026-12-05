# Auditoría técnica del estado actual · TuTiempo

**Fecha:** 29/11/2026
**Base auditada:** rama `developer`, commit `9a5e6f0` («Merge pull request #108 from bruce-hash/fix/www-a-raiz»), en
producción en https://tutiempo.com.ar.
**Estado: análisis y propuesta; nada de esto está implementado.** Esta auditoría describe lo que hay. Todo lo que no
existe todavía está marcado como **PROPUESTA**.

**Convenciones de este documento**
- Rutas relativas a la raíz del repo. `mig/X` = `supabase/migrations/X`. `TODO:<n>` = línea de `supabase/TODO_EN_UNO.sql`
  (solo para ubicar algo; la fuente es la migración).
- De cada función, tabla, trigger o política se cita la **última** migración que la redefine, que es la vigente.
- «F1», «F2» y «F3» son las tres funcionalidades pedidas:
  - **F1** · profesionales con empleados y agendas individuales (detalle: `docs/analisis/funcionalidad-empleados.md`);
  - **F2** · varias cuentas de Mercado Pago por profesional (detalle: `docs/analisis/funcionalidad-multiples-mercado-pago.md`);
  - **F3** · reservas sin cuenta, como invitado (detalle: `docs/analisis/funcionalidad-reservas-invitados.md`).
- Este documento es la foto del sistema actual que comparten los tres. Las soluciones concretas están en esos documentos.
- Las decisiones abiertas de este documento son `AUD-DA-n` (con prefijo, IMP I-7); `MP-n` (y `F-…`, `F2-…`) es una
  afirmación sobre la documentación de Mercado Pago, contrastada con la doc oficial el 29/11/2026: §5.9 da para cada una el
  veredicto (confirmada, parcial, refutada o no encontrada), la URL y una cita corta. En el texto, «doc de MP:
  `docs/…`» o «`reference/…`» es una ruta que empieza en `https://www.mercadopago.com.ar/developers/es/`.

---

## 0. Resumen y alcance

### 0.1 En diez líneas

1. TuTiempo no es Laravel: es **Supabase** (Postgres 16 con RLS, funciones SQL `security definer`, pg_cron, Vault y pg_net)
   + **Edge Functions en Deno** + un **frontend estático** con Vite y módulos ES sin framework, servido por Hostinger.
2. Las reglas de negocio, de dinero y de seguridad viven en la base: 66 migraciones idempotentes, unas 270 funciones
   (233 `security definer`, **todas** con `set search_path`) y 65 `create policy`.
3. El sistema es sólido en lo que la base garantiza: no superposición de turnos por constraint, dinero calculado en la base,
   pago aprobado que siempre termina confirmado, devuelto o en revisión, llaves de MP cifradas, tokens sin sesión guardados como hash.
4. El modelo es **un negocio = un usuario = una agenda = una cuenta de MP que cobra**. Las tres funcionalidades chocan con ese supuesto.
5. **F1:** no existe ningún concepto de empleado. La no superposición, los horarios, el turnero, las vacaciones, los feriados
   y los permisos son por `provider_id` y por `providers.owner_id unique`.
6. **F2:** ya se guardan varias cuentas por negocio, pero solo como historial. Una sola cobra (`mp_accounts_one_active`) y
   el plazo de acreditación es del negocio.
7. **F3:** toda la cadena pide sesión: `book_slot`, `mp-create-preference`, `cancel_by_client`, la RLS de `bookings` y los
   avisos (`user_id not null` contra `auth.users`). Hay un precedente bueno: el token de cobro de `mp_checkouts`.
8. Hallazgos más serios de hoy, sin las funcionalidades nuevas: una cuenta de MP compartida entre dos negocios puede hacer
   que se devuelva un pago legítimo (R-W1); una renovación de llave que falla puede perder la llave nueva (R-T1) o apagar la
   cuenta sin que nadie se entere (R-T2); la app y la base no aplican igual el aviso mínimo (I4).
9. Las pruebas de base (`test_db`, `test_cobros`, `test_emails`, `test_push`) pasan en un Postgres local. Hay huecos: el
   antiabuso de `book_slot` no tiene prueba, `test_load.py` está roto y no hay prueba concurrente de reservas.
10. No hay ninguna decisión de negocio sobre empleados, invitados ni varias cuentas en `docs/01-decisiones.md`: hay que
    tomarlas antes de programar (ver «Decisiones abiertas para Bruno y el cliente»).

### 0.2 Qué se revisó

- **Base:** `supabase/migrations/*.sql` (esquema, RLS, grants, funciones, triggers, cron) y `supabase/TODO_EN_UNO.sql`.
- **Edge Functions:** `supabase/functions/` (`mp-oauth`, `mp-create-preference`, `mp-webhook`, `mp-reconcile`, `mp-refunds`,
  `email-send`, `push-send`, `dni-cleanup`, `holidays-sync`) y `_shared/` (`util.ts`, `pago.ts`, `email.ts`, `webpush.ts`).
- **Frontend:** `src/` (estado, store, api demo/live, router, vistas, acciones, piezas de `src/ui`, lógica de `src/lib`, PWA).
- **Pruebas y CI:** `pruebas/` y `.github/workflows/pruebas.yml`.
- **Documentación:** `CLAUDE.md`, `docs/00-estado-y-hallazgos.md`, `docs/01-decisiones.md`, `docs/02-puesta-en-marcha.md`,
  `docs/10-despliegue-prueba.md`, `docs/11-legales.md`, textos legales de `src/views/legal/`.
- **Documentación pública de Mercado Pago** (Argentina): OAuth, Split 1:1 y 1:N, Webhooks e IPN, preferencias de Checkout Pro
  y devoluciones. La primera versión de este documento no pudo abrir el sitio de MP. **El 29/11/2026 se consultaron las páginas
  oficiales** (`https://www.mercadopago.com.ar/developers/es/…`, guías y referencia de la API, con copias de trabajo fuera del
  repo) y cada afirmación quedó con su veredicto, su URL y una cita corta en §5.9. Ninguna afirmación de este documento salió
  refutada; algunas se acotan (MP-4, MP-7, MP-12d, `auto_return`, la firma de la `notification_url`) y otras quedan como «no
  figura en la doc oficial revisada» (`source_news=webhooks`, reautorización, invitado con `marketplace_fee`): esas siguen
  siendo supuestos a confirmar en la prueba real con MP.
- **Ejecutado localmente** (sin tocar nada remoto): `node tools/todo_en_uno.mjs --check` (idéntico a las 66 migraciones),
  `node pruebas/unidad.mjs` (OK) y, sobre un Postgres 16 descartable con `pruebas/supabase_emulation.sql` +
  `supabase/TODO_EN_UNO.sql`: `test_db.py` (708 OK), `test_cobros.py` (265 OK), `test_emails.py` (54 OK), `test_push.py` (137 OK).

### 0.3 Qué no se revisó

- **Producción.** No se corrió nada contra el proyecto remoto (regla de `CLAUDE.md`). No se conocen cantidades reales de
  profesionales, turnos ni cuentas de MP, ni la configuración del dashboard de Supabase Auth.
- **Pruebas de navegador, Deno, Apache y LiteSpeed** (`test:e2e`, `test:rutas`, `test:funciones`, `test:avisos`,
  `test:htaccess`, etc.): el entorno de la auditoría no tenía `node_modules`, Deno ni PostgREST. Se describen por su código.
- `test_load.py` no se pudo terminar (ver §6.4 y §7).
- Detalle en §9.

---

## 1. Arquitectura general

### 1.1 Stack real

| Capa | Qué es | Dónde |
|---|---|---|
| Base y reglas | Postgres 16 en Supabase: tablas, RLS, `grant`, funciones SQL (`security definer` con `search_path`), triggers, pg_cron, Vault, pg_net | `supabase/migrations/*.sql` (66 archivos), concatenados en `supabase/TODO_EN_UNO.sql` |
| Autenticación | Supabase Auth (email y contraseña, Google, PKCE), Turnstile para Auth | `src/config.js:11-20`, `src/lib/captcha.js` |
| Servidor | Edge Functions en Deno, sin `verify_jwt` (verifican la sesión con `caller()` o el cron con `cronOnly()`) | `supabase/functions/*`, `supabase/functions/_shared/util.ts:116-196`, `supabase/config.toml` |
| Integraciones | Mercado Pago (OAuth, Checkout Pro marketplace), Resend (email), Web Push (VAPID), Cloudflare Turnstile, ArgentinaDatos / `.ics` de Google (feriados) | §2.8 y §5 |
| Frontend | HTML + módulos ES con Vite (Node 22), sin framework; `dist/` se sube a Hostinger | `index.html`, `src/`, `vite.config.mjs` |
| Hosting | Hostinger estático, `.htaccess` con fallback a `index.html`, CSP y `Referrer-Policy` | `public/.htaccess` |
| Pruebas | Python (base), Deno (Edge Functions), Node + Playwright (navegador), Apache y OpenLiteSpeed (`.htaccess`) | `pruebas/`, `.github/workflows/pruebas.yml` |

La organización de carpetas y la responsabilidad de cada una, incluidas `tools/` y `pruebas/funciones/`, están en §6.5.

### 1.2 Equivalencias con los términos del pedido

El pedido del cliente habla de modelos Eloquent, controladores, Form Requests, middleware, policies, jobs, Blade y
Livewire. **Nada de eso existe en TuTiempo.** Desde acá se usan solo los nombres reales, con esta correspondencia:

| Término del pedido | Equivalente real en TuTiempo | Ejemplo |
|---|---|---|
| Modelo Eloquent / relación | Tabla de Postgres con claves foráneas, checks y triggers | `bookings.provider_id → providers` (`mig/20261001000001_schema.sql:159`) |
| Controlador / servicio | Función SQL `security definer` que la app llama por RPC, o Edge Function de Deno | `book_slot` (`mig/20261103040000_comision_total.sql:29`), `mp-create-preference` |
| Form Request / validación | `check`, constraints y `raise exception '<código>'` en SQL; validaciones de formularios en `src/lib` y `src/actions` | `raise exception 'login_required'` (`comision_total.sql:44`); `src/lib/validar.js:1-23` |
| Middleware / policy / gate | RLS, `grant`/`revoke`, helpers `my_provider()`, `owns_provider()`, `is_admin()`, `auth.uid()` | `mig/20261001000002_triggers.sql:6-20`; `mig/20261001000003_security.sql` |
| Job / evento / notificación | Triggers, pg_cron, colas `*_outbox` que procesan Edge Functions | `email_outbox` → `email-send`; `push_outbox` → `push-send` |
| Vista Blade / componente Livewire | Funciones `v*()` que arman HTML en `src/views`, acciones `registerClick/registerSubmit` en `src/actions`, piezas en `src/ui` | `src/views/cliente/checkout.js`, `src/actions/reserva.js`, `src/ui/picker.js` |
| Rutas web | Router con History API: `src/router.js` + `src/router/direcciones.js` (de estado a URL) + `src/router/pantallas.js` (de URL a estado) | `src/router/pantallas.js:247-393` |
| Seeders / factories | `supabase/seed/ejemplos.NO-USAR-EN-PRODUCCION.sql` y el modo demo de `src/demo/` | — |

### 1.3 Flujo de una escritura típica

1. La persona toca un elemento con `data-act` → el listener único (`src/actions/toques.js`) busca la acción en el registro
   (`src/actions/registro.js:7-18`).
2. La acción cambia el estado `S` / `store` en memoria y llama `api.m.<función>()`, envuelta en `saved()`
   (`src/api/saved.js:24-58`).
3. En vivo, `api.m.*` llama una RPC (`security definer`) o, para lo poco que se escribe directo, una tabla con RLS y grants
   por columna. En la demo, `demoApi.m` es un `Proxy` vacío (`src/api/demo.js:107-112`) y la lógica corre en la acción.
4. Si la base rechaza, `saved()` muestra `errMsg(error)` (`src/lib/errores.js:118-130`), recarga desde la base y vuelve a dibujar.
5. Los efectos secundarios (avisos, emails, push, contadores) los hacen triggers en la base, nunca el navegador.

---

## 2. Backend

### 2.1 Tablas y relaciones principales

**Propiedad y helpers (la base de toda la autorización)**
- `providers.owner_id uuid unique references auth.users on delete set null` (`mig/20261001000001_schema.sql:44`): un
  usuario es dueño de a lo sumo un negocio y cada negocio tiene un solo usuario.
- `is_admin()`: hay fila en `app_admins` con `user_id = auth.uid()` (`mig/20261001000002_triggers.sql:6-9`).
- `my_provider()`: `select id from providers where owner_id = auth.uid() and status <> 'deleted' limit 1`
  (`triggers.sql:12-15`). El `limit 1` no tiene `order by`; hoy da igual por el `unique`.
- `owns_provider(pid)` = `pid is not null and (pid = my_provider() or is_admin())` (`triggers.sql:17-20`).
- Ninguna migración posterior redefine estos helpers. En `TODO_EN_UNO.sql` hay 112 apariciones de `my_provider()` y 64 de
  `owner_id` (conteo crudo, incluye versiones redefinidas).

**Tablas del negocio**

| Tabla | Clave / reglas | Cita |
|---|---|---|
| `providers` | `slug` único con formato y no reservado; `status in ('pending','active','suspended','deleted')`; nunca se borra la fila (baja = `status='deleted'`, `owner_id = null`) | `schema.sql:42-67`; `mig/20261112120000_borrar_profesional.sql:53` |
| `provider_private` | teléfono, DNI, meta mensual, espejo `mp_connected`/`mp_user_id`, motivo de suspensión | `schema.sql:70-78`; `mig/20261025194744_dni.sql:14-15,195-196`; `mig/20261110175000_cuenta_suspendida.sql:20-24` |
| `provider_settings` | `online`, `ahead_days` (1..90, 31 por defecto), `notice_min`, seña forzada a 30% (`ps_fixed_deposit`), `buffer_min = 0` forzado, `cash_ok`, `payout_term` **por negocio**, `setup_done` | `schema.sql:129-144`; `mig/20261106150000_profesional_4_11.sql:16-31`; `mig/20261101180000_turnos_duracion.sql:66-69`; `mig/20261101120000_cobro_d30.sql:28-29` |
| `provider_hours` | PK `(provider_id, dow, shift)` con `shift in (1,2)`: dos franjas por día, sin cruzar medianoche | `schema.sql:147-155` |
| `services` / `service_addons` | servicio del negocio (duración 5..480, precio ≥ 0), adicionales; sin relación con personas ni horarios | `schema.sql:101-123` |
| `categories` / `provider_categories` | rubros; columnas copiadas del negocio (`city_id` sin FK a `cities`) | `schema.sql:21-27,89-97` |
| `holidays` / `holiday_years` / `provider_holidays` | feriados; cerrados por defecto salvo `open = true` por negocio | `mig/20261106210000_feriados.sql:13-46`; `mig/20261110240000_feriados_cerrados.sql:21-29` |
| `bookings` | el turno (ver abajo) | `schema.sql:157-196` + alters |
| `provider_clients` | ficha del cliente; `user_id` opcional; **único `(provider_id, lower(name))`** | `schema.sql:208-225` |
| `client_blocks` | bloqueo por cuenta `(provider_id, user_id)` | `mig/20261110190000_eliminar_bloquear.sql:25-39` |
| `slot_offers`, `waitlist`, `follows`, `reviews`, `loyalty_cards`, `loyalty_events` | ofertas, lista de espera, seguidores, reseñas, sellos (todo por cuenta) | `mig/20261104190000_seguidores.sql:21-40`; `schema.sql:198-205,272-291,354-362` |
| `walkins`, `products`, `expenses`, `fixed_expenses`, `cash_closings`, `cash_day_log`, `stock_adjustments` | Caja, ventas, gastos, stock | `schema.sql:237-249`; `mig/20261110210000_stock_compra_venta.sql`; `mig/20261110220000_caja_7_dias.sql` |
| `profiles` | nombre, teléfono, interruptores de avisos; **el email vive en `auth.users`** | `schema.sql:30-35` + alters |
| `mp_accounts`, `mp_oauth_states`, `mp_checkouts`, `payments`, `payment_bookings`, `refunds`, `mp_webhook_events`, `mp_webhook_status` | cobros (ver §5) | `mig/20261023215124_cobros.sql`; `mig/20261031120000_avisos_mp.sql`; `mig/20261111000000_mp_firma.sql` |
| `client_messages`, `provider_notices`, `email_outbox`, `push_subscriptions`, `push_outbox` | avisos (ver §2.7) | `schema.sql:335-344`; `cobros.sql:205-221`; `mig/20261026033854_emails.sql:52-70`; `mig/20261028160000_push.sql:37-109` |
| `wallets`, `wallet_movements` | **legacy** (no hay saldo ni cashback desde la v25), `handle_new_user` todavía crea la billetera | `schema.sql:312-325,328`; `triggers.sql:33` |

**`bookings`, el corazón**
- `client_id uuid` **nullable** `→ auth.users on delete set null` (`schema.sql:161`); `client_name ≤ 80`, `client_phone ≤ 40`
  (`:162-163`). No hay columna de email.
- `source in ('app','manual','block')` (`:165`, nunca redefinido).
- `status in ('hold','confirmed','done','no_show','cancelled_client','cancelled_provider','cancelled_refunded','expired')`
  (`cobros.sql:14-16`).
- `during = tstzrange(starts_at, busy_until, '[)')` generada (`schema.sql:172`); `busy_until` la calcula el trigger
  `bookings_bi` (`triggers.sql:162-177`).
- Dinero (todo entero en pesos): `price`, `deposit`, `client_fee`, `mp_fee`, `mp_fee_pct`, `paid_mp`, `app_fee`,
  `paid_mp_fee`, `payment_id → payments`, `pay_method in ('mp','cash','reward')`, `rest_method`, `rest_parts`.
- **No superposición** (`schema.sql:189-191`, nunca redefinida):
  ```sql
  constraint bookings_no_overlap exclude using gist (provider_id with =, during with &&)
    where (status in ('hold','confirmed','done'))
  ```
  El negocio entero es **un solo recurso**; incluye los `hold` de 10 minutos y los bloqueos.
- No tiene `updated_at`, `cancelled_at` ni `cancelled_by`: no hay auditoría de cambios de estado (solo `cash_day_log` para el resto cobrado).

### 2.2 Funciones SQL / RPC principales

| Función | Qué hace | Permiso | Cita (vigente) |
|---|---|---|---|
| `register_provider` | alta real del negocio (la política `providers_insert` es vía secundaria); `already_registered` si existe cualquier fila con `owner_id = uid` | sesión | `mig/20261101180000_turnos_duracion.sql:76-122` (`:83`) |
| `setup_step`, `my_setup` | alta en 5 pasos | dueño | `mig/20261102090000_alta_por_pasos.sql:27-67`; `cuenta_suspendida.sql:332` |
| `book_slot` | reserva online (hold de 10 min o confirmada si el total es 0) | `authenticated` | `comision_total.sql:29-143` |
| `slot_starts`, `slot_fits`, `next_free_slot` | turnero D31 en la base | `slot_starts` solo `service_role` | `feriados_cerrados.sql:44-67,398-403`; `turnos_duracion.sql:42-45`; `eliminar_bloquear.sql:149-166` |
| `provider_busy` | ocupados anónimos para el turnero público | `anon`, `authenticated` | `mig/20261001000004_functions.sql:173-184,1134-1136` |
| `provider_closed_days`, `holiday_closed`, `holiday_decide` | feriados | `anon` / dueño | `feriados_cerrados.sql:21-29,71-80,115-142` |
| `charge_parts` | seña + comisión + costo de MP (la cuenta de dinero) | `anon` (para mostrar) | `comision_total.sql:13-24` |
| `cancel_by_client` | cancela el turno propio (D07: sin devolución) o libera el hold | `client_id = auth.uid()` | `functions.sql:370-390` |
| `cancel_by_provider` | cancela con devolución total (D08) | `owns_provider` | `cobro_d30.sql:315-349` |
| `mark_booking`, `undo_attendance`, `set_rest_method`, `set_rest_parts` | asistió / no vino / deshacer / resto cobrado | `owns_provider` / `my_provider` | `functions.sql:421-447`; `mig/20261110230000_deshacer_asistio.sql:98-174` |
| `block_days` | vacaciones: un `block` por día con horario, cancela sin devolución (D09) | dueño | `functions.sql:852-892` |
| `confirm_payment` / `confirm_payment_core` | registra un pago aprobado: confirma, devuelve o deja en revisión | `service_role` | `mig/20261025200359_cobros_revision.sql:32-69`; `cuenta_suspendida.sql:403-527` |
| `refund_request`, `refunds_due`, `refund_result` | devoluciones | `service_role` | `cobros.sql:259-288,500-536` |
| `mp_connect`, `mp_disconnect`, `my_mp_status`, `purge_mp_accounts`, `provider_can_charge` | cuentas de MP | ver §5 | `cobros.sql:70-74,541-626` |
| `checkout_open`, `checkout_status`, `checkout_poke`, `checkouts_due` | cobros abiertos y vuelta sin sesión (D28) | `checkout_status` para `anon` | `avisos_mp.sql:76-173,280` |
| `notify_booking`, `send_scheduled_notices` | avisos al cliente (confirmación, recordatorio, reseña, cancelación) | interno / cron | `eliminar_bloquear.sql:170-206`; `mig/20261106200000_bloques_5_6.sql:13-26` |
| `send_client_messages`, `offer_slot`, `notify_followers` | mensajes y ofertas del profesional | dueño | `mig/20261107170000_mensajes_seguridad.sql:30-131` |
| `block_client`, `remove_client`, `unblock_client` | D45 | dueño | `eliminar_bloquear.sql:274+` |
| `provider_finance`, `provider_month_*`, `my_cash_day` | Finanzas y Caja | dueño | varias (`mig/20261102120000_finanzas_v4.sql`, `caja_7_dias.sql`) |
| `delete_my_account`, `delete_my_provider` → `provider_teardown` | bajas | sesión / `owns_provider` | `functions.sql:541-573`; `borrar_profesional.sql:45-66` |
| `admin_*` (unas 37) | panel de TuTiempo; casi todas con `if not is_admin() then raise exception 'forbidden'` | admin | p. ej. `cuenta_suspendida.sql:51-89` |

Verificado parseando la última definición de cada una de las ~270 funciones de `TODO_EN_UNO.sql`: 233 son `security
definer` y **ninguna** carece de `set search_path`. 39 usan `my_provider()` y 6 usan `owns_provider()`
(`attendance_undo_check`, `cancel_by_provider`, `mark_booking`, `provider_contact`, `provider_teardown`, `undo_attendance`).

### 2.3 Edge Functions

| Función | Entrada y autorización | Qué hace | Cita |
|---|---|---|---|
| `mp-oauth` | POST con sesión (solo el dueño, por `owner_id`); GET de vuelta por `state` | OAuth con PKCE, cifra llaves y llama `mp_connect` | `supabase/functions/mp-oauth/index.ts:19-84` |
| `mp-create-preference` | sesión; `client_id === user.id` | preferencia de Checkout Pro con la cuenta activa y `marketplace_fee` | `mp-create-preference/index.ts:11-83` |
| `mp-webhook` | pública, firma `x-signature` | registra el pago con la llave de la cuenta que cobró | `mp-webhook/index.ts:22-149`; `_shared/pago.ts:34-80` |
| `mp-reconcile` | cron (`CRON_SECRET`) o `{token}` sin sesión | busca pagos sin aviso por `external_reference` | `mp-reconcile/index.ts:25-96` |
| `mp-refunds` | `CRON_SECRET` | devoluciones, purga y renovación de llaves | `mp-refunds/index.ts:10-48` |
| `email-send` | `CRON_SECRET` | cola `email_outbox` → Resend | `email-send/index.ts` |
| `push-send` | `CRON_SECRET` | cola `push_outbox` → Web Push (VAPID, `_shared/webpush.ts`) | `push-send/index.ts` |
| `dni-cleanup` | `CRON_SECRET` | borra fotos del DNI (D24) | `dni-cleanup/index.ts` |
| `holidays-sync` | cron | feriados de ArgentinaDatos, respaldo `.ics` de Google | `holidays-sync/index.ts` |

`caller()` verifica el JWT ES256/RS256 con el JWKS del proyecto o HS256 contra Auth y **rechaza todo lo que no sea
`role = authenticated`** (`_shared/util.ts:116-173`, en especial `:138`). `cronOnly()` compara `CRON_SECRET` en tiempo
constante (`util.ts:191-196`). `projectKey()` usa las claves nuevas si existen.

### 2.4 Validaciones

- **En la base (la que manda):** checks de columnas (formato de slug, largos, rangos de dinero ≥ 0, `duration_min 5..480`,
  `stamp_goal 15..20`, `buffer_min = 0`, etc.), `exclude` de superposición y `raise exception '<código>'` en las funciones
  (`login_required`, `slot_not_available`, `slot_taken`, `too_many_holds`, `provider_mp_not_connected`, `business_account`,
  `no_slots`, `day_closed`, `forbidden`…). Los códigos que la app tiene que reconocer usan `errcode` cuando corresponde
  (por ejemplo `28000` para `login_required`, `comision_total.sql:44`).
- **En el frontend (comodidad, nunca seguridad):** `src/lib/validar.js:1-23` (email y contraseña); celular a mano en cada
  formulario (p. ej. `src/actions/negocio.js:129-131`); montos con `parsePesos`/`parseWhole` (`src/lib/montos.js`);
  errores por campo con `showFieldErrors` (`src/lib/sesion.js:61`).
- **Huecos de validación en la base (hoy):**
  - `bookings_manual` no verifica que `service_id` sea del mismo negocio (la columna está en el grant de insert,
    `security.sql:132-139`); hoy la app no lo manda (`src/api/live/m-panel.js:39-50`).
  - Nada exige `source='app' ⇒ client_id is not null` ni liga `status` con el dinero; `discount_pct` y `rest_parts`
    (`mig/20261102180000_cargar_diferencia.sql:14`) no tienen check (`rest_parts` lo valida solo `set_rest_parts`).
  - Los turnos manuales no pasan por `slot_fits` ni por los feriados: solo los frena la constraint.

### 2.5 Permisos: RLS, grants y roles

- `security.sql:11-23` empieza con `revoke all` de tablas, secuencias y funciones para `anon` y `authenticated`, más
  `alter default privileges … revoke`, y prende RLS en las tablas iniciales. Cada tabla nueva lleva su RLS, `revoke all` y
  grants explícitos (ejemplos: `avisos_mp.sql:66-68`, `eliminar_bloquear.sql:32-37`); H32 sumó los grants a `service_role`
  (`mig/20261027190000_permisos_servidor.sql`).
- **Roles reales:** `anon`, `authenticated`, `service_role` (Edge Functions) y, dentro de `authenticated`, tres "papeles"
  deducidos: admin (`app_admins`), dueño de negocio (`owner_id`) y cliente (todo lo demás). **No hay roles por negocio.**
- **Tres patrones repetidos:**
  1. Dueño: `provider_id = (select my_provider()) or (select is_admin())`. Unas 37 políticas con nombre más 5 tablas en un
     loop (`provider_clients`, `products`, `walkins`, `expenses`, `message_templates`, `security.sql:151-157`).
     `cm_read`, `lc_read` y `le_read` (`TODO:916,938,941`) usan `my_provider()` **sin** la rama admin.
  2. Cliente: `client_id = auth.uid()` / `user_id = auth.uid()` (`bookings_read`, `waitlist_self`, `follows_self`,
     `payments_read`, `refunds_read`, `client_messages`, sellos, avatares).
  3. Admin: `is_admin()` dentro de las funciones `admin_*`.
- **Controles por `owner_id` directo**, fuera de `my_provider()`: `providers_read`/`providers_update`
  (`security.sql:40-50`), `photo_owner_check` (`TODO:925-929`), `get_provider` y `provider_closed_days`
  (`TODO:10458,11278`), `mp-oauth` (`index.ts:23`), y los avisos al profesional (§2.7).
- **D33** (cuenta de cliente **o** de negocio): `is_business_account(uid)` y el trigger `block_business_client` en
  `bookings` (solo `source='app'`), `follows`, `reviews` y `waitlist` (`mig/20261102150000_cuentas_separadas.sql:14-50`);
  `providers_no_client_history` (`:53-64`). Con `client_id` nulo, `is_business_account(null)` da false y deja pasar.
- **Lecturas públicas a tener en cuenta:** `provider_settings` con `ps_read using (true)` para cualquiera, incluso negocios
  no activos (`security.sql:99-102`), y `get_provider` devuelve la fila entera (`eliminar_bloquear.sql:135`);
  `provider_busy` responde por cualquier `pid` sin mirar el estado del negocio y muestra los holds (`functions.sql:173-184`).
- **Grant de `profiles`:** `grant select, update (full_name, phone, avatar_path)` da select de toda la fila (la lista de
  columnas solo se aplica al update), limitado a la fila propia por `profiles_self` (`security.sql:113-117`). No expone datos
  de terceros.

### 2.6 Triggers, cron y colas

**Triggers relevantes en `bookings`**

| Trigger | Qué hace | Cita |
|---|---|---|
| `bookings_bi` | calcula `busy_until` | `triggers.sql:162-177` |
| `bookings_activity` | ajusta `providers.activity` | `triggers.sql:181-193` |
| `bookings_no_business` | D33 | `cuentas_separadas.sql:45-49` |
| `bookings_blocked` | D45: frena solo si `source='app' and client_id = auth.uid()` y está bloqueado; deja pasar lo que llega sin sesión (webhook) | `eliminar_bloquear.sql:77-88` |
| `bookings_unhide` | vuelve a mostrar la ficha | `eliminar_bloquear.sql:91-103` |
| `bookings_push` | push al dueño: reserva nueva / cancelación del cliente (solo turnos futuros) | `mig/20261111130000_aviso_reserva_tarde.sql:5-17` |
| `bookings_provider_notice` | campanita y email al dueño (`new_booking`, `client_cancel`) | `mig/20261111140000_reservas_al_profesional.sql:34-56` |
| `bookings_rest_guard`, `bookings_rest_log` | caja del día cerrada / registro | `caja_7_dias.sql:113-148` |

**Cron (pg_cron, con Vault y pg_net para llamar Edge Functions)**

| Tarea | Frecuencia | Cita |
|---|---|---|
| `tt-expire-holds` | cada minuto | `mig/20261001000005_storage_seed.sql:41` |
| `tt-notices` (recordatorio del día anterior) | cada 10 min | `storage_seed.sql:43`; `bloques_5_6.sql:13-26` |
| `tt-emails` → `email-send` | cada 5 min | `emails.sql:195` |
| `tt-push` → `push-send` (más disparo inmediato `push_outbox_kick`) | cada minuto | `push.sql:201-219` |
| `tt-refunds` → `mp-refunds` (devoluciones, purga, renovación) | cada 10 min | `mig/20261025171952_seguridad.sql:16-31,50-57` |
| `tt-mp-sync` → `mp-reconcile` | cada 2 min | `avisos_mp.sql:195-217` (cron en `:215`) |
| `tt-holiday-notices` (aviso 7 días antes) | diario | `mig/20261106210000_feriados.sql:389` |
| `tt-holidays` → `holidays-sync` | semanal (lunes) | `feriados.sql:392` |
| `daily_cleanup` (colas viejas, `mp_oauth_states`) | diario | `push.sql:348-366` |

**Patrón de cola:** un trigger inserta en `email_outbox`/`push_outbox` con deduplicación por origen; una función `*_due`
(solo `service_role`) reserva filas; la Edge Function envía y llama `*_result` con reintentos y motivo de salteo. Las colas
tienen RLS sin políticas y `revoke` a `anon`/`authenticated` (`emails.sql:68-70`; `push.sql:88-109`).

### 2.7 Notificaciones

| Canal | Destino | Cómo | Cita |
|---|---|---|---|
| Bandeja del cliente | `client_messages.user_id not null → auth.users` | `notify_booking`, `send_scheduled_notices`, mensajes, ofertas | `schema.sql:338`; `eliminar_bloquear.sql:170-206` |
| Campanita del profesional | `provider_notices (provider_id, kind, ref)` — **sin destinatario por persona** | triggers varios | `cobros.sql:205-221`; `reservas_al_profesional.sql:18-21` |
| Email | `email_outbox.user_id not null`; la dirección sale de `auth.users` al enviar y solo si `email_confirmed_at` no es nulo | `client_messages_email`, `provider_notices_email` → `emails_due` → `email-send` → Resend | `emails.sql:52-98`; `reservas_al_profesional.sql:78-157` (`:117`, `:128`) |
| Web Push | `push_subscriptions.user_id not null`, hasta 10 por cuenta | `client_messages_push`, `bookings_push`, `provider_notices_push` → `push_due` → `push-send` | `push.sql:37-109`; `mig/20261112130000_avisos_solos.sql:29-283` |

- **No hay SMS ni WhatsApp** (D10, `docs/01-decisiones.md:16`).
- **Todo aviso al profesional va a `providers.owner_id`** (`aviso_reserva_tarde.sql:10`; `reservas_al_profesional.sql:64,83`).
- **Con `client_id` nulo no sale ningún aviso al cliente:** `notify_booking` corta (`eliminar_bloquear.sql:177`),
  `send_scheduled_notices` filtra (`bloques_5_6.sql:18`), `refunds_expired_notice` corta (`cuenta_suspendida.sql:570`),
  `payment_mp_update` saltea (`mig/20261024043027_cobros_ajustes.sql:337`), `push_enqueue` vuelve sin error
  (`mig/20261103020000_seguidor_nuevo.sql:45`). Al profesional sí le llegan reserva nueva y cancelación (usan `client_name`).
- Email: sin disparo inmediato (hasta 5 min de demora), 50 por corrida con 550 ms entre envíos (techo de unos 600 por hora),
  `Idempotency-Key: tt-email-<id>`, reintentos a 5 min, 15 min, 1 h y 3 h (`email-send/index.ts:14-44`; `emails.sql:166-167`).
  Sin límite por destinatario ni `List-Unsubscribe`.
- Plantilla del email: todo escapado y solo son links las direcciones del sitio con ruta `(?:/[A-Za-z0-9_/-]*)?`
  (`_shared/email.ts:16-24`): una query con `?` o `=` queda cortada. El botón lleva a `/mis-turnos` o `/panel/agenda`,
  que piden sesión (`email.ts:33`).

### 2.8 Integraciones externas (resumen; Mercado Pago en §5)

| Integración | Uso | Dónde |
|---|---|---|
| Mercado Pago | OAuth de vendedores, Checkout Pro marketplace con `marketplace_fee`, webhooks, consulta, devoluciones | §5 |
| Resend | email transaccional (`RESEND_API_KEY`, `EMAIL_FROM`, `EMAIL_REPLY_TO`; `EMAIL_API_URL` solo pruebas) | `supabase/functions/email-send`, `_shared/email.ts` |
| Web Push | cifrado aes128gcm y VAPID propios (`VAPID_PUBLIC_KEY`, `VAPID_PRIVATE_KEY`, `VAPID_SUBJECT`), probado contra RFC 8291/8292 | `_shared/webpush.ts`; `pruebas/funciones/webpush_rfc.ts` |
| Cloudflare Turnstile | **solo** en las llamadas a Supabase Auth (signUp, signIn, reset, resend); lo valida Supabase. No hay CAPTCHA en RPC ni Edge Functions | `src/lib/captcha.js:43-113`; CSP en `public/.htaccess:43` |
| Feriados | ArgentinaDatos y, de respaldo, `.ics` de Google; el admin confirma por año | `supabase/functions/holidays-sync`; `feriados.sql`; `feriados_cerrados.sql` |
| Google (Auth) | `signInWithOAuth` (sin CAPTCHA) | `src/actions/auth.js:79-100` |

---

## 3. Frontend

### 3.1 Capas

1. **Estado** `S`: objeto plano global creado por `fresh()` (`src/state.js:4-123`); `resetState()` lo reemplaza
   (`:126-130`). Nombres cortos heredados del `app.cjs` (`pid`, `me`, `svc`, `day`, `slot`, `rep`, `payM`).
2. **Datos** `store` (`src/store.js:3-16`) y `P` (prestadores cargados, `:18`); `upsertP` muta el mismo objeto
   (`src/api/mapeo.js:5-14`).
   - Un **servicio es una tupla** `[nombre, minutos, precio, rubro, id, meta]` (`src/api/mapeo.js:15-29`); un turno es un
     objeto suelto armado en tres lugares (`src/api/live/cuenta.js:121-180`, `panel.js:49-84`, `lectura.js:161-177`).
     **No hay ningún campo de empleado.**
3. **API** `api = LIVE ? liveApi : demoApi` (`src/api/index.js:14`). Las escrituras `api.m.*` de los módulos
   `m-cliente.js`, `m-perfil.js`, `m-panel.js`, `m-admin.js` tienen que importarse desde `src/api/index.js:7-10` (lo
   controla `pruebas/sin_demo.mjs:40-60`). Toda escritura pasa por `saved()` (`src/api/saved.js:24-58`).
4. **Vistas** `v*()` que arman HTML con template strings y `esc()` (por ejemplo `src/views/cliente/perfil.js:86`).
   `render()` dibuja todo desde `S` y llama `syncUrl()` (`src/ui/render.js:150-166`).
5. **Acciones** registradas por nombre (`src/actions/registro.js:7-18`, error si se registra dos veces); un listener de
   toques (`src/actions/toques.js`), uno de formularios, uno de cambios.

**División del código** (`src/partes.js:9-46`): `panel`, `admin` y `negocio` se bajan con `import()` al abrirse; nada de
import estático a una parte desde fuera; lo compartido va a `src/lib/`. Ningún JS de más de 500 kB (`pruebas/partes.mjs:44`).

### 3.2 Router y flujos

- Una pantalla nueva = su ruta en `src/router/direcciones.js` (estado → URL, `describeClient` `:62-158`, `describe`
  `:159-185`) y en `src/router/pantallas.js` (URL → estado, `applyUrl` `:247-393`). `syncUrl()` hace `pushState` o
  `replaceState` (`src/router.js:30-55`) y `rememberHere()` guarda `pathname+search` en `sessionStorage`
  (`src/lib/recarga.js:11-15`).
- Palabras reservadas para slugs: `src/lib/rutas.js:4-40` ↔ `reserved_slugs()` (vigente en `alta_por_pasos.sql:69-77`),
  comprobado por `pruebas/test_db.py:813-816`. `turnos` está reservada y libre como primer segmento; `turno` (singular) la
  usa la vuelta del pago; `equipo`, `empleado`, `invitado`, `gestionar`, `reserva` **no** están reservadas.

| Ruta | Comportamiento | Cita |
|---|---|---|
| `/<slug>`, `/p/<id>` | perfil público | `pantallas.js:374-391` |
| `/<slug>/reservar?servicio=&dia=&hora=` | pide sesión (`needUser`); no lleva adicionales, serie ni empleado | `pantallas.js:147-173` |
| `/turno/<id>?pago=<64 hex>&mp=&app=1` | **anda sin sesión** (`pagoVuelta` con `checkout_status`); sin token pide sesión | `pantallas.js:281-306` (regex `:287`) |
| `/mis-turnos`, `/cuenta`, `/cuenta/ajustes` | piden sesión; una cuenta de negocio va al panel | `pantallas.js:307-329` |
| `/ingresar`, `/crear-cuenta?volver=` | ingreso y registro (D32) | `pantallas.js:330-341` |
| `/panel/<pestaña>` | solo con `S.barberAuth` | `pantallas.js:174-224` |
| `/admin/<pestaña>` | solo con `S.isAdmin` | `pantallas.js:225-245` |
| `?reprogramar=<id>` | en vivo **no mueve** el turno: lleva al detalle (F02) | `pantallas.js:104-116` |

**Flujo de reserva (cliente):** perfil (`loadProvider`: `get_provider` + `provider_busy` + `provider_closed_days`,
`src/api/live/lectura.js:76-179`) → servicio (`pickSvc`, `src/lib/servicios.js:9-16`) → día y horario (`src/ui/picker.js`,
`slotsFor` en `src/lib/turnero.js:155-233`) → «Reservar»: sin sesión abre la ventana de ingreso con la acción pendiente
(`src/actions/reserva.js:160-181`; `src/lib/pendiente.js:12-75`) → confirmación (`src/views/cliente/checkout.js`) →
`liveApi.book` → `book_slot` → `openPayment` → `mp-create-preference` → Mercado Pago (`src/api/live/admin.js:19-30,167-227`)
→ vuelta `/turno/<id>?pago=<token>` y confirmación sola al volver (`src/lib/cobro-pendiente.js`).

### 3.3 Vistas, acciones y componentes reutilizables

- Piezas compartidas en `src/ui/`: `picker.js` (turnero), `bookbar.js`, `ticket.js`, `ingreso.js`, `menu-cuenta.js`,
  `campanita.js`, `toast.js`, `fotos.js`, `resenas.js`, `sellos.js`, `avisos.js`; íconos con `ic()` (`src/lib/iconos.js`).
- Lógica pura reutilizable en `src/lib/`: `turnero.js`, `cobro.js` (`chargeFor` ↔ `charge_parts`), `fechas.js`,
  `dinero.js`, `resto.js`, `fijos.js`, `feriados.js`, `huecos.js`, `pendiente.js`, `errores.js`.
- Panel del profesional: Agenda (línea de tiempo de **un** prestador, `src/views/prestador/agenda.js:52-204`), Horarios,
  Finanzas y Caja, Productos, Estadísticas, Clientes, Trabajos, Perfil (pestañas fijas en `src/lib/panel-nav.js:53-62`).
  `loadMine()` baja todo de una vez, leyendo tablas con RLS y RPCs (`src/api/live/panel.js:132-288`).

### 3.4 Validaciones del frontend

Ver §2.4. Además, `errMsg` busca **por substring** en el orden del objeto `ERRS` (`src/lib/errores.js:3-130`): un código
nuevo no puede contener uno existente (`weak`, `forbidden`, `no_slots`, `bad_day`…), y lo que no coincide termina en
«Algo salió mal».

### 3.5 Responsive

Celular primero. Desde 1024 px, `src/styles/compu.css:4-20` convierte contenedores con `display:contents` en grilla de dos
columnas. Campos de 16 px o más por debajo de 1024 px (`src/styles/celular.css:5-14`). `pruebas/ancho.mjs` exige que
ninguna pantalla pase el ancho de la ventana en 390 y 1366 px.

### 3.6 Demo y en vivo

- `demoApi.m` es un `Proxy` vacío (`src/api/demo.js:107-112`): en la demo la lógica vive en la acción, detrás de `if (!LIVE)`
  (por ejemplo `fTurno`, `src/actions/reserva.js:272-386`). La demo reimplementa partes del backend en `src/demo/` (16 archivos).
- Nada de `src/demo/` llega a producción: el plugin `tutiempo:sin-demo` reemplaza `src/demo/index.js` (`vite.config.mjs:60-77`)
  y lo comprueba `pruebas/sin_demo.mjs`. `src/lib/panel-nav.js:4,37` importa `seedStore` y sobrevive solo por `LIVE`.
- Las pruebas de clics, crawl y ancho corren **sobre la demo** (`pruebas/crawl.js:1-6`, `pruebas/ancho.mjs:1-5`): una pantalla
  nueva sin datos de demo queda fuera de esas pruebas.
- No hay prueba de paridad entre las claves de `demoApi` y `liveApi`.

### 3.7 PWA

`src/pwa/sw.js` guarda solo archivos propios con hash (`:40-43`), nunca navegaciones (red o `/offline.html`, `:52-55`), nada
de otro origen (`:50`), nada con `Authorization` (`:51`). Push abre solo direcciones relativas del mismo origen (`:81,100-112`).
Una URL con token no queda en la caché del service worker, pero sí en el historial y en `sessionStorage` (§3.2).

---

## 4. Base de datos

### 4.1 Tablas, FKs, índices y restricciones

Inventario en §2.1. Puntos que importan para la integridad:

- **FKs de dinero con `on delete restrict`:** `payments.provider_id`, `payments.mp_account_id`, `payment_bookings`,
  `refunds.*` (`cobros.sql:80-81,106-127`). Por eso `providers` y `mp_accounts` nunca se borran: se marcan.
- **Unicidades clave:** `providers.owner_id` (`schema.sql:44`), `providers.slug`, `provider_clients (provider_id, lower(name))`
  (`schema.sql:224`), `mp_accounts (provider_id, mp_user_id)` (`cobros.sql:33`), `mp_accounts_one_active (provider_id) where
  status='active'` (`cobros.sql:36`), `payments.mp_payment_id` (`cobros.sql:79`), `mp_checkouts.token_hash`
  (`avisos_mp.sql:52`), `client_messages_once (provider_id, user_id, kind, ref) where kind <> 'msg'` (`schema.sql:432`),
  `provider_notices (provider_id, kind, ref)`.
- **Exclusión:** `bookings_no_overlap` (§2.1).
- **Índices de lectura:** `bookings_provider_time (provider_id, starts_at)`, `bookings_client (client_id, starts_at desc)`,
  `bookings_holds`, `bookings_series`, `bookings_done_recent`, `bookings_payment` (`schema.sql:193-196,400`; `cobros.sql:118`);
  en `providers`, gin de `search`, trigram de `name`, `(city_id, status)` (`schema.sql:64-67`).
- **Triggers de integridad de dinero:** `refunds_cap` (nunca más que el pago ni que lo cobrado por turno, `cobros.sql:151-180`),
  `mp_accounts_encrypted` (rechaza llaves en texto plano, `seguridad.sql:84-101`), `ps_fixed_deposit`.
- **Checks `not valid`:** `push_outbox_kind_check` (`avisos_solos.sql:86-89`) no se revalidó.

### 4.2 Datos existentes (lo que se sabe de producción)

- **Un solo proyecto de Supabase**, el que antes era de prueba, pasó a producción el 12/11 (D12/D47; `CLAUDE.md`;
  `docs/10-despliegue-prueba.md:3-8`). La limpieza de datos de prueba está en `tools/produccion/` y el paso a paso en
  `docs/12-dia-del-cambio.md`.
- Hay **profesionales reales con cuentas de Mercado Pago conectadas** y clientes con turnos. **No se conocen cantidades**: no
  se consultó producción.
- La **comisión del 4%** de producción (D34/D47) vive solo en `app_settings` de la base de producción; las migraciones dejan
  7% por defecto (`cobro_d30.sql:19-21`). Una base nueva arranca en 7%.
- **Filas que ya existen con `client_id` nulo:** turnos `manual` y `block` (por política, `security.sql:136-138`) y, por el
  código, turnos `source='app'` de clientes que borraron su cuenta (`delete_my_account` pone `client_name = 'Cliente
  eliminado'`, cancela los futuros y borra `auth.users`, `functions.sql:559-573`; la FK deja `client_id` en null). Que existan
  en producción es una **inferencia**: no se pudo comprobar.
- Pueden quedar datos legacy: `bookings.mp_payment_id` de antes del Bloque 1 (todavía lo leen `refund_request` y
  `purge_mp_accounts`), `wallets`, cuentas `legacy` en `mp_accounts`.
- **Toda migración nueva tiene que conservar estos datos**: un profesional sin empleados, con una sola cuenta de MP, y las
  reservas con cuenta tienen que seguir funcionando igual. `test_mudanza.py` aplica las migraciones una por una sobre una base v31.

### 4.3 Posibles problemas de integridad

1. **Semántica escondida en texto:** el bloqueo de día se reconoce por `service_name like '🏖️%'` en la base
   (`functions.sql:176-178,861-866`; `feriados_cerrados.sql:131-133`) y en la app (`src/lib/turnero.js:119`).
2. **Identificación de clientes sin cuenta por nombre:** `mark_booking` y `undo_attendance` ligan la ficha por `lower(name)`
   (`functions.sql:432-439`; `deshacer_asistio.sql:114-125`); `link_client` adopta una ficha manual con el mismo nombre y le
   pega el `user_id` (`functions.sql:186-196`); el frontend indexa `store.CLIENTS` por nombre exacto (`src/api/live/panel.js:198-218`)
   y no coincide con el `lower(name)` ni con el sufijo `" (xxxx)"` que agrega `link_client`. Hoy ya mezcla fichas.
3. **Datos copiados** (consistencia por triggers): `client_name`/`service_name` en `bookings`; `rating_*` y `followers` en
   `providers`; columnas de `provider_categories` (con `city_id` sin FK); `provider_private.mp_connected`/`mp_user_id`.
4. **Sin coherencia estado ↔ dinero** en `bookings` (§2.4).
5. **`current_date` (UTC)** en las políticas `waitlist_self` y `cash_closings_owner` (`security.sql:148,256`), contra la regla de
   hora de Buenos Aires. Con márgenes amplios es probablemente inocuo.
6. **Borrar servicios:** hay grant de delete en `services`; `bookings.service_id` queda null, `loyalty_cards` se borra en
   cascada (`schema.sql:413`). El editor del panel nunca borra (desactiva, `src/api/live/m-perfil.js:52-61`), pero la base lo permite.
7. **Columnas legacy** (§7, D-1).

---

## 5. Integraciones en detalle: Mercado Pago

### 5.1 OAuth (`supabase/functions/mp-oauth/index.ts`)

- POST (`:19-42`): exige sesión; busca el negocio por `owner_id = user.id` (`:23`): **solo el dueño conecta**. `state =
  crypto.randomUUID()` (`:28`), PKCE S256 (`:30-31`), guardado en `mp_oauth_states(state, provider_id, code_verifier)`
  (`:32`; tabla en `mig/20261001000006_mercadopago.sql:5-14`, sin campo de destino más fino que `provider_id`).
- GET (`:44-84`): borra el state antes de validar (un solo uso), vence a los 15 min (`:48-54`), canjea con `code_verifier`
  (`:55-60`), **rechaza la cuenta de TuTiempo** (`MP_OWNER_USER_ID`, H12, `:64-70`), cifra y llama `mp_connect` (`:73-78`).
- `mp_connect` (`cobros.sql:541-559`): **pasa a `refunds_only` toda otra cuenta activa del negocio** (`:549-550`) y hace upsert
  por `(provider_id, mp_user_id)`.
- PKCE (F2-PKCE, confirmada, doc de MP: `docs/security/oauth/creation`, consultada el 29/11/2026): el código sigue la doc
  (verifier de 64 caracteres base64url, challenge `BASE64URL(SHA256)`, `code_challenge_method=S256`, `mp-oauth/index.ts:30-40,59`).
  Pero PKCE es opcional: MP solo lo exige si en «Detalles de aplicación» está activado «Usar el flujo de código de
  autorización con PKCE», y la doc no dice si lo valida cuando no lo está. Esa casilla va a la lista de configuración del
  panel de §9. PKCE protege contra la intercepción del `code`; no ata el flujo al navegador (el verifier vive en el servidor,
  ligado al `state`).
- Lo que dice la doc de MP (consultada el 29/11/2026; veredictos y citas en §5.9):
  - el `authorization_code` vale 10 minutos (MP-1, confirmada, `docs/security/oauth/creation`). No choca con el código: los
    15 minutos de `mp-oauth/index.ts:50` son del `state`, que se crea antes de que exista el `code`;
  - el access token dura **180 días por defecto, según `expires_in`** (MP-2, confirmada,
    `reference/authentication/oauth/_oauth_token/post`);
  - cada `refresh_token` es de **un solo uso**: «Después de que un refresh_token es usado, se vuelve inválido» (MP-3,
    confirmada en la referencia de `/oauth/token` y en `docs/security/oauth/renewal`, que pide almacenarlo de nuevo). La
    introducción de OAuth (`docs/security/oauth/introduction`) dice lo contrario («puede ser reutilizado», MP-3b): la doc se
    contradice, dos páginas contra una, y el diseño tiene que suponer un solo uso igual;
  - **corregido (MP-4, parcial):** la doc no dice que el `refresh_token` solo llegue con `offline_access`; dice que la
    **renovación** solo funciona si la respuesta trae `scope` con `offline_access` (`docs/security/oauth/renewal`). «Acceso
    offline» es un permiso de la aplicación que viene activado por defecto (MP-4-app). La URL de autorización de la doc
    tampoco lleva scope, así que **que `mp-oauth` no pida scope no es un defecto**; lo que falta es revisar la casilla del
    panel y, opcionalmente, guardar o revisar el `scope` de la respuesta al conectar, que hoy `mp-oauth` no mira;
  - existe el tópico `mp-connect` («Vinculación de aplicaciones»), con `action` `application.authorized` /
    `application.deauthorized`, el vendedor en `user_id`, un `id` para idempotencia y la misma firma `x-signature` que los
    pagos (MP-5 y MP-5-formato, confirmadas, `docs/checkout-api-orders/optional-notifications`). **El repo no lo procesa**
    (`mp-webhook/index.ts:121` ignora todo lo que no es `payment`) y el webhook está configurado solo con «Pagos»
    (`docs/02-puesta-en-marcha.md:80`). Ojo: según «Gestionar Access Token» (`docs/security/oauth/management`) también
    invalidan los tokens el cambio de contraseña del vendedor, la limpieza por fraude y la de sesión, y la doc no dice que
    esos casos manden `mp-connect` (F2-REVOC-COBERTURA, parcial): `mp-connect` cubre la desvinculación, el resto se detecta
    cuando falla la renovación o un cobro (A-3);
  - la doc de OAuth no documenta revocación por el integrador (MP-6, confirmada revisando todo el apartado OAuth y la
    referencia, `docs/security/oauth/apis-map`): solo el vendedor puede revocar, o se elimina la aplicación, que corta a todos;
  - **no figura en la doc oficial revisada** (`docs/security/oauth/management`, creation, renewal y la referencia) qué pasa
    con la llave anterior cuando el mismo vendedor vuelve a autorizar (F2-REAUT) ni si dos autorizaciones del mismo vendedor
    a la misma app conviven (F2-DOBLE). Siguen siendo supuestos a confirmar en la prueba real con MP.
- **Lo que el código ya supone** (esto sí se puede citar): el vencimiento se guarda con el `expires_in` que devuelve MP
  (`mp-oauth/index.ts:77`; `_shared/util.ts:337`), no con 180 días fijos; el comentario de `accountToken` dice «Las llaves
  duran 180 días» y «MP entrega un refresh_token nuevo cada vez y el viejo deja de servir» (`util.ts:302-303`), y el MP
  falso de las pruebas hace que cada refresh_token sirva una sola vez (`pruebas/funciones/mp_falso.ts:2-3`). Los dos
  supuestos coinciden con la doc (MP-2 y MP-3, confirmadas). Un detalle para la renovación: `/oauth/token` responde **400**
  (no 401) cuando el grant fue revocado («podría ser porque el authorization_code o refresh_token son inválidos, han
  expirado, han sido revocados», referencia de `/oauth/token`).

### 5.2 Tokens

- Cifrado AES-256-GCM, formato `v<n>:<iv>:<ct>`, claves `MP_TOKENS_KEY` y `_V2…_V9` (se escribe con la más alta)
  (`_shared/util.ts:234-282`). **AAD = `tutiempo:<providerId>:<mpUserId>:<field>`** (`util.ts:261-262`): una llave no se
  puede mover a otro negocio sin re-cifrar desde una Edge Function (la base no tiene la clave).
- Solo `service_role` lee `mp_accounts` (`cobros.sql:38-40`); ninguna llave llega al navegador.
- Renovación (`accountToken`, `util.ts:302-351`): si faltan menos de 15 días; un solo proceso a la vez con
  `mp_account_refresh_claim` (60 s, `cobros_ajustes.sql:17-24`); si falla, relee por si otro la renovó (`util.ts:342-346`); si
  no, `mp_account_error` y una cuenta activa vencida pasa a `refunds_only` (`cobros_ajustes.sql:41-47`).
- `mp-refunds` renueva hasta 20 llaves por corrida, activas y `refunds_only` (`mp-refunds/index.ts:44-48`).

### 5.3 Preferencias (`mp-create-preference/index.ts`)

- Exige sesión y que cada turno sea `client_id === user.id`, `hold` y vigente (`:11-22`); hasta 4 turnos (`:14`); un solo
  prestador (`:23-24`); la cuenta **activa** con `charge:true` (`:35-41`; `activeAccount` con `maybeSingle`, `util.ts:210-213`).
- Monto **siempre de la base**: `amount = Σ(deposit − paid_wallet) + Σ client_fee + Σ mp_fee` (`:28-30`), los valores que
  escribió `book_slot` con `charge_parts` (`comision_total.sql:110-121`). Es la misma suma que `due` en `confirm_payment_core`
  (`cuenta_suspendida.sql:417-419`): si cambia una, cambia la otra.
- `checkout_open(ids, acc.id)` (`:48`; `avisos_mp.sql:76-92`) devuelve un token de dos UUID v4 sin guiones y guarda su sha256.
  Si la cuenta no es del negocio, guarda `mp_account_id = null` sin error (`:89`).
- La preferencia (`:53-70`): un ítem; `external_reference = ids.join(",")` (`:55`); `marketplace_fee = fee` (`:56`);
  `binary_mode`; sin `ticket`/`atm`; `notification_url = …/mp-webhook?provider=<pid>&account=<acc.id>&source_news=webhooks`
  (`:62`); `back_urls` con el token (`:51-52`); vence con el primer hold (`:44,65-66`); `payer.email = user.email` (`:67`);
  `metadata: {booking_ids, user_id}` (`:69`); `X-Idempotency-Key: pref-<ids>` (`:73`).
- Lo que dice la doc de MP (consultada el 29/11/2026; veredictos y citas en §5.9; la referencia de «Crear preferencia» es
  `reference/online-payments/checkout-pro-preferences/preferences/create-preference/post`):
  - la preferencia de marketplace lleva `marketplace_fee` y se crea «utilizando necesariamente el token de acceso para cada
    vendedor» (MP-7, parcial, `docs/checkout-pro-preferences/how-tos/integrate-marketplace` y
    `docs/split-payments/split-1-1/integration-configuration/integrate-marketplace`). Ninguna página dice con esas palabras que
    haya **un solo cobrador**: es una **deducción** (la preferencia se crea con la llave de un vendedor y la respuesta trae un
    único `collector_id`). La comisión de MP se descuenta primero de lo del vendedor y la del marketplace sale del saldo que
    queda (F2-COMISION-MP, confirmada). `marketplace_fee` es un monto fijo en moneda local, no un porcentaje;
  - Checkout Pro admite pagar **sin cuenta de MP, como invitado** (MP-8a, confirmada, `docs/checkout-pro/overview`); solo se
    corta con `purpose: "wallet_purchase"`, que TuTiempo no manda. `payer.email` es opcional: en la referencia solo `items` y
    sus campos llevan REQUIRED (MP-8b, confirmada);
  - `external_reference`: «máximo de 64 caracteres y solo debe contener números, letras, guiones (-) y guiones bajos (_)»
    (MP-9, confirmada). **La coma no está entre los caracteres permitidos**, así que `ids.join(",")` (`:55`) queda fuera de lo
    documentado aunque hoy funcione (B-5). El largo no es problema: hasta 4 ids;
  - `notification_url`: hasta 248 caracteres y con https; MP no la valida, así que una URL mal armada no frena la preferencia
    (MP-10, confirmada). La de TuTiempo ronda los 110 caracteres. La que va en la preferencia tiene prioridad sobre la del
    panel (F2-MP-10, confirmada, `docs/checkout-pro/payment-notifications`);
  - la referencia dice que `marketplace_fee` «solo se puede enviar si también se ha definido un marketplace válido», y las
    guías de marketplace lo muestran solo con `items` (MP-11, contradicción confirmada). TuTiempo hace lo mismo que la guía
    (`mp-create-preference/index.ts:56`) y en producción cobra; **no conviene tocarlo sin una prueba real**;
  - `back_urls` tienen que ser https (las http se descartan); la vuelta es un GET con `payment_id`, `status`,
    `external_reference` y `merchant_order_id` (F-back_urls, confirmada, `docs/checkout-pro-preferences/configure-back-urls`).
    La doc no dice cómo se combinan con una query propia (`?pago=…&mp=…`): funciona en producción, pero no está documentado;
  - **acotado (F-auto_return, parcial):** `auto_return` solo redirige sola «después de que la compra sea aprobada con tarjeta
    de crédito», tarda hasta 40 segundos y además aparece «Volver al sitio». Con otros medios, o si el comprador cierra antes,
    la vuelta puede no ocurrir. Esto respalda B1 (`cobro-pendiente.js`) y `mp-reconcile`: la confirmación no puede depender de
    la vuelta;
  - `expiration_date_to` es el límite para pagar (F-expiracion, parcial, `docs/checkout-pro-preferences/additional-settings/term-of-preference`).
    El formato documentado es `yyyy-MM-dd'T'HH:mm:ssz` (ejemplo `2017-02-28T12:00:00.000-04:00`) y el código manda
    `hold_expires_at` como sale de la base (microsegundos y `+00:00`); en producción anda. La doc no dice qué pasa con un pago
    empezado antes del vencimiento que se aprueba después: lo cubre `confirm_payment_core`;
  - `binary_mode: true` deja el pago solo aprobado o rechazado y puede bajar la tasa de aprobación (F-binary_mode, confirmada
    en `docs/checkout-pro-preferences/additional-settings/binary-mode`; la referencia no lo lista entre los campos del pedido).

### 5.4 Webhook y registro del pago

- `mp-webhook` (`index.ts:22-149`): `provider` y `account` salen de la query (`:30-31`). **Aviso del panel sin `?provider`**:
  busca por `body.user_id` con `accountsByMpUser` y se queda con `found[0].provider_id` (`:34-42`; `util.ts:227-232`).
- Firma: `MP_WEBHOOK_SECRET` (varias claves por coma), `x-signature` con `ts` y `v1`, plantilla `id:…;request-id:…;ts:…;`,
  tiempo constante, antigüedad máxima 10 min (`:55-114`). IPN viejo con una firma que no valida → `ipn_ignored` con 200
  (`:64,88,105-107`). La doc confirma la plantilla, el HMAC SHA256 en hex, `data.id` de la query en minúsculas y que se
  saca del manifest lo que falta (F-x-signature, confirmada, `docs/checkout-pro/payment-notifications`); los 10 minutos son
  una decisión de TuTiempo (la doc solo dice que se «puede» usar `ts` como tolerancia, sin valor).
- **Firma de los avisos a la `notification_url` (F-firma-notification_url, parcial):** la doc explica la validación por firma
  dentro de «Configuración a través de Tus integraciones»; la sección «Configuración al crear preferencias» no la menciona.
  Que los avisos a la `notification_url` lleguen firmados se apoya en una frase general («Mercado Pago siempre incluirá la
  clave secreta en las notificaciones Webhooks», `docs/your-integrations/notifications/webhooks`) y en lo observado en
  producción (`mp_webhook_status`), no en una regla explícita.
- H06 (avisos rechazados por firma) está **diagnosticado y mitigado**: eran IPN, que traen `x-Signature` pero «no permiten la
  validación mediante la clave secreta» (F-H06-IPN, confirmada, `docs/your-integrations/notifications/ipn`). El arreglo es
  `source_news=webhooks` e `ipn_ignored` (`docs/00-estado-y-hallazgos.md:90-95`; `mig/20261111120000_mp_ipn.sql`).
  **`source_news=webhooks` no figura en la doc oficial revisada** (`docs/your-integrations/notifications/webhooks`,
  `docs/checkout-pro/payment-notifications` y la de IPN; F-source_news-webhooks, no encontrada): solo está documentado
  `source_news=ipn`. Se usa por simetría y se sostiene por lo observado en producción, así que **el manejo de `ipn_ignored`
  no se saca nunca**. Queda observarlo en producción.
- Tópicos (F-topicos, parcial): el evento «Pagos» es el tópico `payment` y cubre la creación y los cambios de estado. Las
  órdenes comerciales solo hacen falta con «dos medios de pago», que TuTiempo no usa: ignorarlas está bien. En Webhooks la
  orden llega como `type=topic_merchant_order_wh` (`merchant_order` es el nombre de IPN); los comentarios de
  `mp-webhook/index.ts:46,121` dicen «merchant_order», pero el código igual la ignora. Los contracargos tienen su propio
  tópico (`topic_chargebacks_wh`), sin suscribir.
- Reintentos (F-reintentos, confirmada, `docs/checkout-pro/payment-notifications`): MP espera 200 o 201 en 22 segundos; si
  no, reintenta a los 15 min, 30 min, 6 h, 48 h y 96 h. Coincide con el diseño: 200 para `ipn_ignored`, 500 en un cambio de
  estado fallido.
- `processPayment` (`_shared/pago.ts:34-80`): ARS; **el `collector_id` tiene que ser el `mp_user_id` de la cuenta que consultó**
  o va a revisión con `wrong_collector` sin confirmar ni devolver (`:40-52`); aprobado → `confirm_payment`; devoluciones y
  contracargos → `payment_mp_update` (D17/D18).
- `confirm_payment` (`cobros_revision.sql:32-69`): idempotente por `mp_payment_id`; los errores pasajeros suben (MP reintenta) y
  **cualquier otro error deja el pago en revisión, nunca lo pierde** (`:55-67`).
- `confirm_payment_core` (`cuenta_suspendida.sql:403-527`): `pid = coalesce(p_provider, min(provider_id))`, `acct =
  coalesce(p_account, la activa)` (`:414-415`); D30 (`mp_term_match` contra `provider_settings.payout_term`, `:431-440`); turnos de
  otro negocio → `other_provider` (`:441-443`); comisión distinta → `fee_missing`/`fee_mismatch`; D16 (menos → devuelve todo;
  más → revisa); por turno: `booking_unavailable`, `booking_past` (D29), `provider_suspended` (D43), `slot_taken` (choque con la
  exclusión); cada turno no confirmado queda `expired` con su `refund_request`. **Si ningún turno del pago es de ese negocio, se
  pide la devolución automática de todo como `unknown_booking`** (`:492-496`). No mira el estado de la cuenta `acct`.

### 5.5 Conciliación (`mp-reconcile`)

Con cron (`checkouts_due(30)`, reserva de 2 min, `skip locked`) o con `{token}` sin sesión, limitado por `checkout_poke` a una
consulta cada 15 s (`mp-reconcile/index.ts:25-38`; `avisos_mp.sql:125-165`). Busca por `external_reference` y procesa igual
que el aviso; backoff 2, 3, 5, 10, 15, 30 min y luego cada hora; cierra a los 3 días. Deja de preguntar en cuanto **una** cuenta
responde 200, aunque no encuentre nada (`mp-reconcile/index.ts:96`).

### 5.6 Devoluciones (`mp-refunds`)

`refunds_due(50)`, con la llave de **la cuenta que cobró** (`rf.mp_account_id`, `mp-refunds/index.ts:13-20`), `POST
/v1/payments/:id/refunds` con `X-Idempotency-Key: refund-<id>` (`:25-29`), backoff hasta 24 h y `failed` a los 3 días
(`cobros.sql:529-535`, D19). Lo que dice la doc de MP (consultada el 29/11/2026; citas en §5.9):
- Plazo: hasta 180 días desde la aprobación del pago (MP-12a, confirmada en la guía
  `docs/checkout-pro-preferences/additional-settings/refunds-and-cancellations`; la referencia
  `reference/online-payments/checkout-pro-preferences/create-refund/post` solo trae el error «Payment-too-old-to-be-refunded»).
  Los 3 días de D19 y la purga a 180 días quedan dentro.
- Saldo: sin saldo suficiente en la cuenta, la devolución se rechaza (MP-12b, confirmada); en Split 1:1 el saldo que importa es
  el del vendedor.
- Reparto: en Split 1:1 la devolución «será dividida y restada de la cuenta del vendedor y de la cuenta del Marketplace, de
  forma proporcional» (MP-12c, confirmada, `docs/split-payments/split-1-1/integration-configuration/integrate-marketplace`).
  Consecuencia para §5.8: cada devolución le descuenta a TuTiempo su parte del `marketplace_fee` en la proporción que decide
  MP, que en una devolución parcial (un pago con varios turnos, `least(client_fee, app_fee)`) puede no coincidir con lo que
  registra la base. La misma página dice que, si el vendedor no tiene dinero, el marketplace devuelve su parte y decide si
  cubre el resto: eso es una **decisión de negocio abierta** que no está en D08 (no se resuelve acá).
- **Acotado (MP-12d, parcial):** el endpoint y `X-Idempotency-Key` coinciden con la doc, pero `mp-refunds` siempre manda
  `{ amount: rf.amount }` (`mp-refunds/index.ts:28`). Para la referencia eso es una devolución **parcial** aunque el monto sea
  el total; la guía dice que la total va con el body vacío. La doc no aclara si un `amount` igual al total cuenta como total y
  lista errores como «Partial refund unsupported for this transaction». **Riesgo sin confirmar**: hoy funciona en producción;
  conviene sumar una devolución total a la prueba real antes de proponer cambios.

Quién devuelve cuánto: cancela el profesional → todo (`paid_mp + least(client_fee, app_fee) + paid_mp_fee`,
`cobro_d30.sql:330-332`); cancela el cliente → nada (D07, `functions.sql:370-391`).

### 5.7 Desconexión y purga

- `mp_disconnect()` (`cobros.sql:563-575`): solo el dueño; pasa **todas** las activas a `refunds_only` y vence los holds sin
  preferencia. Los holds con preferencia siguen y, si se pagan, se consultan con la cuenta del aviso.
- `purge_mp_accounts()` (`cobros.sql:604-626`): borra llaves de cuentas `refunds_only` sin holds con preferencia recientes, sin
  turnos futuros pagados con esa cuenta, sin devoluciones abiertas y sin pagos de los últimos 180 días. La fila nunca se borra.

### 5.8 Comisión

- Comisión de TuTiempo = `round(precio × %)` (D34), con el % en `app_settings.deposit_commission_pct` (7 por defecto, 4 en
  producción); costo de MP por plazo en `app_settings.mp_pct_*`; total = ⌈(seña + comisión) / (1 − %MP)⌉ (D30)
  (`cobro_d30.sql:20-89`; `comision_total.sql:13-24`). Solo el admin cambia los % (`admin_set_fees`).
- Viaja como `marketplace_fee` (`mp-create-preference/index.ts:56`). El balance del admin se calcula desde `bookings`
  (`booking_fee`, `mig/20261110170000_balance_gastos_admin.sql:163-182`), no desde lo que informa MP. Como MP descuenta las
  devoluciones en proporción entre vendedor y marketplace (MP-12c, §5.6), en devoluciones parciales el balance puede
  apartarse de lo que MP le acreditó a TuTiempo.
- Un turno ya reservado conserva su `client_fee`, `mp_fee` y `mp_fee_pct`.

### 5.9 Fuentes de Mercado Pago

**Estado de las fuentes:** cada afirmación se contrastó el **29/11/2026** con la documentación oficial para desarrolladores
de Argentina (guías y referencia de la API, en español). Veredictos: **confirmada** (la doc lo dice), **parcial** (lo dice
en parte o con otro alcance: se corrigió el texto), **refutada** (la doc dice otra cosa) y **no encontrada** (no figura en
las páginas revisadas: queda como supuesto a confirmar en la prueba real con MP). Las citas son cortas y textuales; la página
entera está en la URL. Las filas `F2-…` corrigen a `docs/analisis/funcionalidad-multiples-mercado-pago.md`, no a este
documento: se listan para que la tabla quede completa.

En la columna URL, `B/` = `https://www.mercadopago.com.ar/developers/es/`.

**OAuth y cuentas conectadas**

| Id | Afirmación | Veredicto | URL | Cita corta | Usada en |
|---|---|---|---|---|---|
| MP-1 | El `authorization_code` vence a los 10 minutos | confirmada | `B/docs/security/oauth/creation` (también `B/docs/security/oauth/introduction` y la referencia de `/oauth/token`) | «tiene una validez de 10 minutos» | §5.1 |
| MP-2 | El access token dura 180 días | confirmada: 180 días **por defecto**, según `expires_in` | `B/reference/authentication/oauth/_oauth_token/post` (la ruta vieja `B/reference/oauth/_oauth_token/post` redirige acá) | «De forma predeterminada, el tiempo de caducidad es de 180 días (15552000 segundos)» | §5.1, §5.2 |
| MP-2b | Las credenciales valen 6 meses; si no se renuevan, hay que repetir la vinculación | confirmada | `B/docs/split-payments/split-1-1/integration-configuration/create-configuration` | «será necesario repetir el proceso de vinculación» | F2 |
| MP-3 | Cada renovación devuelve un `refresh_token` nuevo y el anterior deja de servir | confirmada | `B/reference/authentication/oauth/_oauth_token/post` y `B/docs/security/oauth/renewal` | «Después de que un refresh_token es usado, se vuelve inválido» | §5.1, A-2 |
| MP-3b | La introducción de OAuth dice que el `refresh_token` se puede reutilizar | confirmada (la doc se contradice; dos páginas contra una dicen un solo uso) | `B/docs/security/oauth/introduction` | «tiene una duración de 6 meses y puede ser reutilizado» | §5.1 |
| MP-4 | El `refresh_token` solo llega con el scope `offline_access` | parcial: la **renovación** solo funciona si la respuesta trae `scope` con `offline_access` | `B/docs/security/oauth/renewal` | «Solo es posible utilizar este flujo si la aplicación retornar el parámetro `scope` indicando el valor `offline_access`» | §5.1, §9 |
| MP-4-app | `offline_access` depende de la configuración de la aplicación | confirmada: permiso «acceso offline», activado por defecto | `B/docs/checkout-pro-preferences/additional-content/your-integrations/application-details` | «Por defecto, tu aplicación se crea con todos los permisos activados» | §5.1, §9 |
| MP-5 | Existe el tópico `mp-connect` (vinculación y desvinculación) | confirmada | `B/docs/checkout-api-orders/optional-notifications` (también `B/docs/your-integrations/notifications/webhooks`) | «Notifica cuando una cuenta se vincula o desvincula a través de OAuth» | §5.1, M-5 |
| MP-5-formato | El aviso trae `action` `application.authorized`/`deauthorized`, `user_id` e `id` para idempotencia, con la misma firma | confirmada | `B/docs/checkout-api-orders/optional-notifications` | «application.authorized (vinculación) y application.deauthorized (desvinculación)» | §5.1, M-5 |
| MP-6 | No hay endpoint para que el integrador revoque un token | confirmada (negativa; revisado todo el apartado OAuth y la referencia) | `B/docs/security/oauth/apis-map` | «Crear y refrescar token» (única acción) | §5.1 |
| F2-REVOC-COBERTURA | `mp-connect` alcanza para detectar una revocación | parcial: cubre autorizar y desautorizar; cambio de contraseña, fraude y limpieza de sesión no consta que avisen | `B/docs/security/oauth/management` | «el vendedor puede revocar todas tus credenciales» | §5.1, A-3, M-5 |
| F2-REAUT | Qué pasa con la llave anterior cuando el mismo vendedor vuelve a autorizar | no encontrada | `B/docs/security/oauth/management` (y creation, renewal, referencia) | — | §5.1, §9 |
| F2-DOBLE | Dos autorizaciones del mismo vendedor a la misma app conviven | no encontrada | `B/reference/authentication/oauth/_oauth_token/post` | «puede ser usado una vez y solo por el client_id con el que está asociado» (no dice más) | §5.1, §9 |
| F2-PKCE | `mp-oauth` usa PKCE S256 como dice la doc | confirmada; PKCE es opcional y solo se exige si se activa en «Detalles de aplicación» | `B/docs/security/oauth/creation` | «comenzará a requerir como obligatorios los campos `code_challenge` y `code_method`» | §5.1, §9 |
| F2-LOGIN | Para autorizar, el vendedor ingresa en MP con su cuenta | confirmada | `B/docs/security/oauth/creation` | «deberá iniciar sesión en su cuenta para realizar la autorización» | F2 |
| MP-16 | `GET /users/me` sirve para comprobar una llave y solo un 401 marca revocada | parcial: `/users/me` aparece solo como ejemplo de header (en `api.mercadolibre.com`); el 401 no está documentado | `B/docs/checkout-pro-preferences/additional-content/credentials` | «si realizas un llamado GET al recurso `/users/me`» | F2 |
| MP-14 | Una aplicación guarda llaves de muchos vendedores, una por `user_id`, cada una por OAuth | parcial: confirmado un token por vendedor obtenido por OAuth; no dice que sea única por `user_id` ni qué pasa con la anterior | `B/docs/split-payments/split-1-1/integration-configuration/integrate-marketplace`; `…/create-configuration` | «utilizando necesariamente el token de acceso para cada vendedor que fue obtenido a través de OAuth» | §8.2 |
| F2-COLAB | (omisión de F2) Colaboradores de MP como alternativa para el personal | no encontrada en F2; según la doc, opera **una** cuenta, no da cuentas que cobren por separado | `B/docs/collaborators` | «la cuenta del colaborador estará siempre vinculada a la cuenta de quien realizó la invitación» | F2 |

**Preferencias, marketplace y Split**

| Id | Afirmación | Veredicto | URL | Cita corta | Usada en |
|---|---|---|---|---|---|
| MP-7 | Una preferencia de marketplace tiene un solo cobrador (el dueño del access token) y un `marketplace_fee` | parcial: `marketplace_fee` y token del vendedor confirmados; «un solo cobrador» es deducción | `B/docs/checkout-pro-preferences/how-tos/integrate-marketplace`; `B/docs/split-payments/split-1-1/integration-configuration/integrate-marketplace` | «completa el parámetro `marketplace_fee` con el monto que se cobrará» | §5.3, §8.2 |
| F2-COMISION-MP | La comisión de MP se descuenta primero y la del marketplace sale del saldo | confirmada | `B/docs/split-payments/split-1-1/integration-configuration/integrate-marketplace` | «primero se descuenta la comisión de Mercado Pago» | §5.3 |
| F2-SPLIT11-UNO | Checkout Pro / Split 1:1 no reparte un pago entre varias cuentas | confirmada (negativa; revisadas las dos guías de marketplace) | `B/docs/checkout-api-orders/resources/split-payments-1-n` | «funcionalidad de Checkout API (vía API Orders)» | §8.2 |
| MP-13 | Split 1:N existe solo en Checkout API (Orders), con tarjeta y por acuerdo comercial | confirmada | `B/docs/checkout-api-orders/resources/split-payments-1-n`; `B/docs/split-payments/split-1-1/prerequisites` | «Solo puedes integrar este producto si tu contacto comercial te compartió toda la información» | §8.2 |
| F2-MP13 | (F2) No hay doc pública del 1:N: checkout, medios y autorización desconocidos | refutada: la guía existe (Orders, tarjeta de crédito y débito en Argentina, consentimiento con `receiver_id`, hasta 10 secundarios) | `B/docs/checkout-api-orders/resources/split-payments-1-n` | «el vendedor primario debe establecer un consentimiento formal con cada vendedor secundario» | F2 |
| F2-1N-ACUERDO | El 1:N es solo para cartera asesorada, por acuerdo comercial | confirmada | `B/docs/split-payments/split-1-1/prerequisites` | «disponible únicamente para vendedores de cartera asesorada» | §8.2 |
| F2-1N-DEVOL | En el 1:N las devoluciones son por participante | confirmada (también total de la order de una vez) | `B/docs/checkout-api-orders/resources/split-payments-1-n` | «reembolso parcial o total por participante» | F2 |
| MP-7b | Split 1:1 pide KYC 6 a cada vendedor conectado | parcial: el KYC 6 es de la cuenta que integra; el bloqueo por cuenta sale de MP-15 | `B/docs/split-payments/split-1-1/prerequisites` | «Para integrar, necesitas una cuenta de vendedor en Mercado Pago con un nivel de identificación KYC 6» | F2 |
| MP-15 | Error 400 `collector_does_not_comply_with_current_regulation` («identity validation required») | parcial: el error existe como 400; el texto «identity validation required» no figura | `B/reference/online-payments/checkout-pro-preferences/preferences/create-preference/post` | «tiene requisitos pendientes de validación de identidad y cumplimiento regulatorio» | F2 |
| MP-8a | Checkout Pro admite pagar sin cuenta de MP (invitado) | confirmada (solo lo corta `purpose: "wallet_purchase"`) | `B/docs/checkout-pro/overview`; `B/docs/checkout-pro-preferences/additional-settings/mp-wallet` | «Opción de pagar sin cuenta de Mercado Pago, como usuario invitado» | §5.3, §8.3 |
| MP-8b | `payer.email` es opcional | confirmada (solo `items` lleva REQUIRED) | `B/reference/online-payments/checkout-pro-preferences/preferences/create-preference/post` (la ruta vieja `B/reference/preferences/_checkout_preferences/post` da 404) | «items [array REQUIRED]» | §5.3, §8.3 |
| F3-MP-invitado-marketplace | Un invitado puede pagar una preferencia con `marketplace_fee` | no encontrada | `B/docs/checkout-pro-preferences/how-tos/integrate-marketplace` | — | §8.3, §9 |
| MP-9 | `external_reference`: hasta 64 caracteres, letras, números, `-` y `_` (sin coma) | confirmada | `B/reference/online-payments/checkout-pro-preferences/preferences/create-preference/post` | «máximo de 64 caracteres y solo debe contener números, letras, guiones (-) y guiones bajos (_)» | §5.3, B-5 |
| F2-MP-9 | (F2) La referencia no trae la regla de `external_reference` | refutada | ídem | ídem | F2 |
| MP-10 | `notification_url`: hasta 248 caracteres, https | confirmada (y MP no la valida) | ídem | «La cantidad máxima de caracteres permitidos … es de 248» | §5.3 |
| F2-MP-10 | La `notification_url` de la preferencia tiene prioridad sobre la del panel | confirmada | `B/docs/checkout-pro/payment-notifications` | «tendrán prioridad por sobre aquellas configuradas a través de Tus integraciones» | §5.3 |
| MP-11 | `marketplace_fee` exige un `marketplace` válido (la referencia) y las guías lo muestran sin él | confirmada (la contradicción está en la doc) | referencia de «Crear preferencia» y guía de MP-7 | «solo se puede enviar si también se ha definido un marketplace válido» | §5.3, §9 |
| F-back_urls | `back_urls` con https; la vuelta trae `payment_id`, `status`, `external_reference` | confirmada (la combinación con una query propia no está documentada) | referencia de «Crear preferencia»; `B/docs/checkout-pro-preferences/configure-back-urls` | «Aquellas URLs con protocolo HTTP (sin "s") son automáticamente descartadas» | §5.3 |
| F-auto_return | `auto_return: "approved"` devuelve al comprador al sitio | parcial: solo con pago aprobado con tarjeta de crédito, hasta 40 s | referencia de «Crear preferencia» | «después de que la compra sea aprobada con tarjeta de crédito» | §5.3 |
| F-expiracion | La preferencia vence con el primer hold | parcial: el significado sí; el formato que manda el código no es el del ejemplo | `B/docs/checkout-pro-preferences/additional-settings/term-of-preference` | «la fecha de vencimiento definiendo un límite máximo de pago» | §5.3 |
| F-binary_mode | `binary_mode: true`: solo aprobado o rechazado | confirmada (en la guía; la referencia no lo lista en el pedido) | `B/docs/checkout-pro-preferences/additional-settings/binary-mode` | «el pago solo puede ser aprobado o rechazado» | §5.3 |

**Avisos (Webhooks e IPN)**

| Id | Afirmación | Veredicto | URL | Cita corta | Usada en |
|---|---|---|---|---|---|
| F-x-signature | Firma `x-signature` con `ts` y `v1`, plantilla `id:…;request-id:…;ts:…;` | confirmada (los 10 min de tolerancia son de TuTiempo) | `B/docs/checkout-pro/payment-notifications` | «id:[data.id_url];request-id:[x-request-id_header];ts:[ts_header];» | §5.4 |
| F-firma-notification_url | Los avisos a la `notification_url` llegan firmados con la clave de Webhooks | parcial: solo por una frase general y lo observado en producción | `B/docs/your-integrations/notifications/webhooks` | «Mercado Pago siempre incluirá la clave secreta en las notificaciones Webhooks» | §5.4 |
| F-H06-IPN | Los IPN no validan con la clave de Webhooks y llegan además del Webhook | confirmada (traen `x-Signature` igual) | `B/docs/your-integrations/notifications/ipn` | «a pesar de recibir el header x-Signature, no permiten la validación mediante la clave secreta» | §5.4 |
| F-source_news-webhooks | `source_news=webhooks` hace que lleguen solo Webhooks | no encontrada: solo está documentado `source_news=ipn` | `B/docs/your-integrations/notifications/ipn` (y webhooks, payment-notifications) | «es posible agregar el parámetro source_news=ipn» | §5.4 |
| F-topicos | Solo se procesa `payment`; `merchant_order` se ignora | parcial: en Webhooks la orden es `topic_merchant_order_wh` | `B/docs/checkout-pro/payment-notifications` | «identifica estas notificaciones como `payment` y `topic_merchant_order_wh`» | §5.4 |
| F-reintentos | Fuera de 200/201, MP reintenta | confirmada (15 min, 30 min, 6 h, 48 h, 96 h) | `B/docs/checkout-pro/payment-notifications` | «debes devolver un `HTTP STATUS 200 (OK)` o `201 (CREATED)`» | §5.4 |
| F-prueba-real | Lo que la doc no contesta se resuelve con una prueba real | parcial: con credenciales de prueba no llega ningún aviso | `B/docs/checkout-pro/payment-notifications` | «Los pagos de prueba, creados con credenciales de prueba, no enviarán notificaciones» | §6.4, §9 |

**Devoluciones**

| Id | Afirmación | Veredicto | URL | Cita corta | Usada en |
|---|---|---|---|---|---|
| MP-12a | Devoluciones hasta 180 días | confirmada (desde la aprobación; está en la guía, no en la referencia) | `B/docs/checkout-pro-preferences/additional-settings/refunds-and-cancellations` | «dentro de los 180 días posteriores a la aprobación del pago» | §5.6 |
| MP-12b | Sin saldo suficiente, la devolución se rechaza | confirmada | ídem | «Es necesario contar con saldo suficiente en la cuenta» | §5.6 |
| MP-12c | En Split 1:1 la devolución se reparte en proporción | confirmada | `B/docs/split-payments/split-1-1/integration-configuration/integrate-marketplace` | «de forma proporcional para las partes involucradas» | §5.6, §5.8 |
| MP-12d | `mp-refunds` devuelve con `POST /v1/payments/:id/refunds`, la llave que cobró e idempotencia | parcial: mandar `amount` es una devolución parcial para la doc | `B/reference/online-payments/checkout-pro-preferences/create-refund/post` (la ruta vieja `B/reference/chargebacks/_payments_id_refunds/post` no es la vigente) | «Si el campo de suma ha sido completado, creará un reembolso parcial» | §5.6 |
| F2-MP12 | (F2) En Split 1:1 la devolución sale solo del vendedor | parcial: es proporcional; fuente equivocada en F2 | `B/docs/split-payments/split-1-1/integration-configuration/integrate-marketplace` | «corresponde a la cuenta del Marketplace reembolsar el equivalente a su parte» | F2 |
| F2-REVOCA | Con la autorización revocada, la devolución desde esa cuenta falla | confirmada (la llave deja de existir; también con un cambio de contraseña) | `B/docs/security/oauth/management` | «desencadena la eliminación de todos los tokens» | F2 |

**URL que cambian respecto de la versión anterior de esta tabla:** la referencia de preferencias
(`reference/preferences/_checkout_preferences/post`, hoy 404) pasa a
`reference/online-payments/checkout-pro-preferences/preferences/create-preference/post`; la de devoluciones
(`reference/chargebacks/_payments_id_refunds/post`) pasa a `reference/online-payments/checkout-pro-preferences/create-refund/post`;
`docs/split-payments/landing` es una portada de marketing sin esta información y se reemplaza por las guías de marketplace;
la de `/oauth/token` pasa a `reference/authentication/oauth/_oauth_token/post`; el 1:N está en
`docs/checkout-api-orders/resources/split-payments-1-n` (`split-payments-1-n/overview` redirige ahí).

**Lo que sigue abierto** (no figura en la doc revisada; supuestos a confirmar en la prueba real con MP, con un cobro con
credenciales productivas o con «Simular» de Tus integraciones, porque con credenciales de prueba no llegan avisos):
`source_news=webhooks`, la reautorización del mismo vendedor (F2-REAUT, F2-DOBLE), el pago de un invitado con
`marketplace_fee` (F3), si MP sigue aceptando la coma en `external_reference` (hoy la acepta, la doc no), una devolución total mandando `amount` (MP-12d), qué
código devuelve una llamada de solo lectura con un token revocado (MP-16) y el formato de `mp-connect` con un evento real.

**PROPUESTA:** que Bruno guarde una copia (PDF o texto) de estas páginas en una carpeta de docs: las copias de esta
verificación quedaron fuera del repo y la doc de MP cambia de ruta seguido (tres URL de la tabla anterior ya no eran las
vigentes).

---

## 6. Patrones, convenciones, errores y pruebas

### 6.1 Patrones de diseño

- **La base es el servidor de reglas.** Dinero, estados y permisos se calculan y verifican en SQL; el navegador solo muestra
  (`chargeFor` copia `charge_parts` para mostrar, `src/lib/cobro.js:19-31`; C52 vuelve a pedir precios antes de cobrar,
  `src/lib/precios.js:26-34`, `src/actions/reserva.js:34-47`).
- **Escrituras por RPC `security definer`**; las pocas escrituras directas tienen grants por columna y políticas estrictas
  (`bookings_manual`, `provider_clients`).
- **Outbox** para efectos externos (email, push), con deduplicación en el origen y reintentos.
- **Idempotencia** de punta a punta en cobros (`mp_payment_id` único, `X-Idempotency-Key`, `confirm_payment` reentrante).
- **Tokens sin sesión guardados como hash** (`mp_checkouts.token_hash`, `checkout_status` con respuesta mínima y `null` igual
  para formato inválido o inexistente).
- **Paridad app ↔ base** probada en pares: `slotsFor` ↔ `slot_starts` (`pruebas/e2e.js:207-217`), `chargeFor` ↔ `charge_parts`
  (`pruebas/unidad.mjs`), `RESERVED_SLUGS` ↔ `reserved_slugs()` (`test_db.py:816`).
- **Migraciones idempotentes** (`if not exists`, `create or replace`, `on conflict`), nunca borran datos; `TODO_EN_UNO.sql`
  regenerado y verificado por CI.

### 6.2 Separación de responsabilidades

Clara en la base y en el frontend (estado / datos / api / vistas / acciones). Puntos donde se mezcla:
- `saveSettings` y `saveProfile` hacen varios pedidos sueltos desde el navegador sin transacción (`src/api/live/m-panel.js:212-218`;
  `src/api/live/m-perfil.js:16-123`).
- La demo reimplementa reglas en las acciones y en `src/demo/` sin prueba de paridad.
- El manejador `[data-role-view]` de la demo sigue en el listener de producción (`src/actions/toques.js:20-28`): solo cambia
  estado local (prende `S.barberAuth`), la RLS sigue siendo el límite.

### 6.3 Convenciones y manejo de excepciones

- Variables en inglés, comentarios y textos en español rioplatense; vistas `v*()`, acciones camelCase por `data-act`,
  formularios `f*`; montos enteros; fechas con `TODAY()/NOW()` y `localToIso`/`isoToLocal` (`src/lib/fechas.js:93-102`); sin
  emojis en la interfaz salvo los rubros (`pruebas/unidad.mjs:149-157`).
- **Errores:** la base lanza `raise exception '<código>'` (con `errcode` cuando importa); la Edge Function devuelve el código; la
  app lo traduce con `errMsg` por substring (`src/lib/errores.js:118-130`); `saved()` lo muestra, recarga y relanza con `__shown`.
  En los cobros, `confirm_payment` atrapa todo error no pasajero y deja el pago en revisión. Los triggers de avisos nunca deben
  romper el camino de `confirm_payment_core` (`push_outbox_kick` atrapa cualquier error, `push.sql:205-208`).

### 6.4 Estrategia de pruebas y CI

- `.github/workflows/pruebas.yml` corre en cada PR, en cada push a `developer`/`main`, a mano y todas las noches a las 23:30 de
  Argentina (`:5-14`). Jobs: `base` (4 bases limpias + `test_mudanza`, `:24-83`), `frontend` (`:85-120`), `windows` (`:122-144`),
  `navegador` con PostgREST 12.2.3 (`:146-215`), `funciones` con Deno 2.1.4 (`:217-272`), `apache` con `httpd:2.4.62` y
  OpenLiteSpeed (`:274-316`).
- Suites: `test_db.py` (1846 líneas, secuencial con estado global), `test_cobros.py` (1011), `test_emails.py`, `test_push.py`,
  `test_mudanza.py`; `funciones/funciones.ts` (Edge Functions reales con un MP falso, `mp_falso.ts`), `funciones/avisos.ts`,
  `webpush_rfc.ts`; `e2e.js` (2409), `rutas.js`, `captcha.js`, `pwa.js`, `partes.mjs`, `verificar_local.mjs`, `crawl.js`,
  `comparar.mjs`, `unidad.mjs`, `ancho.mjs`, `sin_demo.mjs`, `htaccess.mjs`, `litespeed.mjs`, `audit_clicks.py`.
- **Huecos verificados:**
  - `ok("demasiados holds bloqueados", True)` es un placeholder que siempre pasa (`test_db.py:242`); no hay prueba de
    `too_many_holds` ni `too_many_attempts`.
  - No hay prueba concurrente de dos `book_slot` sobre el mismo horario (`test_db.py:111-114` es secuencial y casi siempre lo frena
    `slot_fits`, no la constraint); el único threading es de `cancel_by_provider` (`test_cobros.py:741-750`).
  - `test_load.py` no está en el CI ni en `package.json`, usa `dt.date.today()` (`:52`, prohibido por `CLAUDE.md`) y sus negocios no
    tienen `mp_accounts`: por la lectura del código, las 60 reservas simultáneas terminarían todas en `provider_mp_not_connected`
    (inferido; no se pudo correr completo).
  - La paridad del turnero cubre un prestador, un servicio de 60 min y un día (`e2e.js:207-217`).
  - `e2e_server.js` simula las Edge Functions (`:137-158`); lo real se prueba solo en `funciones.ts`.
  - Ninguna prueba cubre una cuenta de MP compartida entre dos negocios (`funciones.ts:330-356` prueba el aviso del panel con uno).
  - `comparar.mjs` compara contra una referencia de octubre (`REF = "1368349"`, `:19`) con unas 38 excepciones.
  - **No hay entorno de prueba remoto**: `desplegar-prueba.yml:27` y `verificar-prueba.yml:30` solo corren con
    `PRUEBA_ACTIVA = si`, y el proyecto de prueba es hoy producción. F2 y F3 no se pueden validar contra MP real sin tocar producción.
    Además, según la doc de MP, los pagos con credenciales de prueba no mandan avisos (F-prueba-real, §5.9): la prueba del
    webhook (firma, `source_news`, invitado) tiene que ser un cobro con credenciales productivas o usar «Simular» de Tus integraciones.

### 6.5 Estructura de carpetas

Junta lo que §1.1, §3.1 y §3.6 dicen por partes. Las cantidades son archivos al commit `9a5e6f0`.

**Frontend (`src/`, se edita acá y nunca en `dist/`)**

| Carpeta | Responsabilidad | Ejemplos / cita |
|---|---|---|
| `src/` (raíz) | arranque y piezas globales: `main.js` (`boot`), `config.js` (`CFG`, `LIVE`, `sb`), `state.js` (`S`), `store.js` (datos en memoria y `P`), `router.js`, `partes.js` (carga de partes) | `src/state.js:4-123`; `src/store.js:3-18`; `src/partes.js:9-46` |
| `src/lib/` (43) | lógica pura y reutilizable, sin HTML: turnero, cobro, fechas, dinero, validaciones, sesión, PWA, push, captcha, y lo que comparten varias partes (`panel-nav.js`, `comunidad.js`, `finanzas-base.js`, `mensajes-def.js`, `sena.js`) | `src/lib/turnero.js:155-233`; `src/lib/cobro.js:19-31`; `src/lib/validar.js:1-23` |
| `src/api/` (4 + `live/`) | acceso a datos con la misma interfaz en demo y en vivo: `index.js` elige (`:14`) y suma las escrituras `api.m.*`; `saved.js` envuelve toda escritura; `mapeo.js` traduce filas a las estructuras de la app | `src/api/index.js:7-14`; `src/api/saved.js:24-58`; `src/api/mapeo.js:15-29` |
| `src/api/live/` (9) | lecturas (`lectura.js`, `panel.js`, `cuenta.js`, `admin.js`) y escrituras por área (`m-cliente.js`, `m-perfil.js`, `m-panel.js`, `m-admin.js`) contra Supabase | `src/api/live/panel.js:132-288` |
| `src/views/` | funciones `v*()` que solo arman HTML con `esc()`, por público: `cliente/` (8), `prestador/` (20), `admin/` (8), `auth/` (4), `legal/` (3) | `src/views/cliente/perfil.js:86` |
| `src/actions/` (29) | listeners únicos (`toques.js`, `formularios.js`, `cambios.js`), el registro (`registro.js`) y un módulo por pantalla que registra sus acciones | `src/actions/registro.js:7-18` |
| `src/router/` (2) | `direcciones.js` (estado → URL, título, descripción) y `pantallas.js` (URL → estado) | `src/router/direcciones.js:62-185`; `src/router/pantallas.js:247-393` |
| `src/ui/` (14) | piezas de interfaz compartidas entre pantallas: `render.js`, `picker.js`, `ingreso.js`, `campanita.js`, `avisos.js`, `iconos.js`… | `src/ui/render.js:150-166` |
| `src/partes/` (3) | puntos de entrada de las partes que se bajan con `import()`: `panel.js`, `admin.js`, `negocio.js` (importan las vistas y acciones de su parte) | `src/partes/panel.js:1-4`; `src/partes.js:9-46` |
| `src/demo/` (16) | modo demo: datos de ejemplo, barra «Ver como» y reglas reimplementadas; no llega a producción | `src/demo/index.js:1-2`; `vite.config.mjs:60-77`; `pruebas/sin_demo.mjs` |
| `src/pwa/` (1) | plantilla del service worker; el build la escribe en `/sw.js` con la versión y los archivos | `src/pwa/sw.js`; `vite.config.mjs:42-56` |
| `src/styles/` (11) | CSS en orden de cascada (`tokens.css`, `base.css`, …, `celular.css`, `compu.css`) | `src/styles/compu.css:4-20` |
| `src/marca/` (3) | logo del manual en SVG (isotipo, logotipo, imagotipo); de acá salen los íconos de la app y el logo de los emails | `tools/iconos.mjs:1-7` |

**Servidor y base (`supabase/`)**

| Carpeta | Responsabilidad | Ejemplos / cita |
|---|---|---|
| `supabase/migrations/` (66) | toda regla de negocio, dinero y seguridad: tablas, RLS, grants, funciones, triggers, cron; idempotentes y en orden | §2 y §4; `supabase/TODO_EN_UNO.sql` es su concatenación (`tools/todo_en_uno.mjs:1-5`) |
| `supabase/functions/<nombre>/` (9) | una Edge Function de Deno por carpeta (`index.ts`): MP, email, push, DNI, feriados | §2.3 |
| `supabase/functions/_shared/` (4) | código común de las Edge Functions: `util.ts` (entorno, `caller()`, `cronOnly()`, cifrado de llaves, `accountToken`), `pago.ts` (registro de un pago, lo usan `mp-webhook` y `mp-reconcile`), `email.ts` (HTML y texto del email), `webpush.ts` (aes128gcm y VAPID) | `_shared/util.ts:116-196,234-351`; `_shared/pago.ts:1-4`; `_shared/email.ts:1-4`; `_shared/webpush.ts:1-4` |
| `supabase/seed/` | prestadores ficticios, solo para pruebas locales | `supabase/seed/ejemplos.NO-USAR-EN-PRODUCCION.sql` |
| `supabase/config.toml` | configuración de la CLI: `verify_jwt = false` en cada función | `supabase/config.toml:2-9` |

**Lo que se sube tal cual, herramientas y pruebas**

| Carpeta | Responsabilidad | Ejemplos / cita |
|---|---|---|
| `public/` | se copia sin cambios al build: `.htaccess` (www → raíz, HTTPS, archivos ocultos, fallback a `index.html`), `config.example.js` (se copia como `config.js` si falta), `vendor/supabase.js`, `fonts/`, `icons/`, `manifest.webmanifest`, `offline.html`/`offline.js`, `robots.txt`, `sitemap.xml` | `public/.htaccess:15-29`; `vite.config.mjs:86,106` |
| `tools/` | scripts de mantenimiento, ninguno llega al sitio: `todo_en_uno.mjs` (`npm run sql:build` / `sql:check`, también en el CI), `iconos.mjs` (PNG de `public/icons/` desde `src/marca/`), `vapid.mjs` (par de claves VAPID, no guarda nada), y los del despliegue a prueba apagado: `preparar_prueba.mjs`, `funciones_a_desplegar.sh`, `subir_prueba.sh` | `package.json:24,31-32`; `.github/workflows/pruebas.yml:49`; `.github/workflows/desplegar-prueba.yml:91,111,127`; `tools/vapid.mjs:1-3` |
| `tools/produccion/` | lo del paso a producción del 12/11: `limpieza-1-listar.sql` (solo lectura) y `limpieza-2-borrar.sql` (una transacción), que corre Bruno en el SQL Editor; `prueba/` (`.htaccess` con 301 al dominio principal y un `sw.js` que desinstala la app vieja) para `public_html/prueba` | `tools/produccion/limpieza-1-listar.sql:1-8`; `limpieza-2-borrar.sql:1-8`; `tools/produccion/prueba/.htaccess:1-12`; `prueba/sw.js:1-3` |
| `pruebas/` | pruebas de base (Python), de navegador y de frontend (Node + Playwright) y sus servidores falsos | §6.4 |
| `pruebas/funciones/` | Edge Functions reales con Deno: `funciones.ts` (MP), `avisos.ts` (cada push y email de punta a punta), `webpush_rfc.ts` (vectores RFC 8291/8292) y los servicios falsos `mp_falso.ts`, `push_falso.ts`, `resend_falso.ts`, con su `deno.json` | `pruebas/funciones/funciones.ts:1-4`; `avisos.ts:1-4`; `mp_falso.ts:1-6`; `package.json:25-27` |
| `docs/` | decisiones, hallazgos, puesta en marcha, legales; `docs/analisis/` tiene este documento y los de F1, F2, F3, IMP y el plan | — |

Para las funcionalidades nuevas, cada pieza tiene su carpeta natural (**PROPUESTA**, detalle en F1, F2 y F3): la regla en una
migración nueva de `supabase/migrations/`, la lógica de comodidad en `src/lib/`, la pantalla en `src/views/` + `src/actions/`
(dentro de la parte que corresponda, §3.1), la demo en `src/demo/`, y una Edge Function nueva con su carpeta y lo común en
`_shared/`.

---

## 7. Hallazgos, deuda técnica y riesgos

Priorizados por impacto en las reglas no negociables (dinero, pago sin turno ni devolución, seguridad) y después por
probabilidad. «CONFIRMADO» = camino verificado en el código; «PLAUSIBLE» = depende de condiciones que no se pueden ver desde el repo.

### 7.1 Alta

| # | Hallazgo | Evidencia | Qué conviene hacer (PROPUESTA) |
|---|---|---|---|
| A-1 | **R-W1 (CONFIRMADO como camino de código).** La misma cuenta de MP se puede conectar en dos negocios (solo es único `(provider_id, mp_user_id)`). Un aviso del panel sin `?provider` se atribuye a `found[0]`; `confirm_payment_core` corre con el negocio equivocado, no encuentra turnos y **devuelve todo como `unknown_booking`**; el aviso correcto llega después como `already_processed`. `refunds_late_notice` le avisa al profesional equivocado y el cliente no recibe nada. | `cobros.sql:33,36`; `mp-webhook/index.ts:34-42`; `pago.ts:42`; `cuenta_suspendida.sql:414,441-443,492-496,534-553,567`; `cobros_revision.sql:42-46` | Deducir el negocio de los turnos del `external_reference` cuando el aviso no trae `?provider`, y nunca pedir `unknown_booking` si los turnos existen en otro negocio de la misma cuenta. Decidir si se permite la misma cuenta de MP en dos negocios. Sumar la prueba. |
| A-2 | **R-T1 (CONFIRMADO).** No se revisa el resultado de `mp_account_refreshed`. MP rota el refresh_token en cada renovación y el usado «se vuelve inválido» (MP-3, confirmada en la doc de MP, `reference/authentication/oauth/_oauth_token/post`, consultada el 29/11/2026; el código lo supone, `util.ts:302-303`); si la escritura falla, la llave nueva se pierde, la vieja no sirve y la cuenta queda inservible. | `_shared/util.ts:333-339`; `cobros_ajustes.sql:26-34` | Revisar el error, reintentar la escritura y registrar el fallo; avisar (ver A-3). |
| A-3 | **R-T2 (CONFIRMADO).** Una llave que no se pudo renovar pasa a `refunds_only` sin aviso al profesional, Perfil muestra «sin conectar» genérico y **tampoco aparece en «Para revisar» del admin** si no tiene devoluciones pendientes. El negocio deja de cobrar en silencio. | `cobros_ajustes.sql:41-47`; `cobros.sql:582`; `src/views/prestador/perfil.js:187`; `mp_ipn.sql:43-49` | Aviso `mp_reconnect` automático al vencer (campanita, push y email) y mostrar la cuenta en «Para revisar». Con la doc de MP (F2-REVOC-COBERTURA, §5.9), este aviso es la red principal: el cambio de contraseña, la limpieza por fraude y la de sesión invalidan tokens sin que conste un `mp-connect`, así que va antes que M-5. Ojo: `/oauth/token` responde 400 (no 401) con un grant revocado. |
| A-4 | **R-D1 (PLAUSIBLE, toca la regla de "pago sin registrar").** La purga solo respeta holds en estado `hold`, pero `tt-expire-holds` los vence cada minuto: el margen real es ~1 minuto, no 1 hora. No mira `mp_checkouts` abiertos (que se consultan hasta 3 días). Una cuenta `refunds_only` sin pagos en 180 días podría purgarse con un cobro todavía sin registrar, y después `mp-reconcile` no tiene llave. | `cobros.sql:613-618`; `storage_seed.sql:41`; `functions.sql:311-317`; `avisos_mp.sql:132-133`; `util.ts:219-223` | Que la purga no toque cuentas con `mp_checkouts` abiertos (`closed_at is null`). |

### 7.2 Media

| # | Hallazgo | Evidencia |
|---|---|---|
| M-1 | **Paridad del turnero rota en el aviso mínimo (I4).** La app aplica `notice_min` solo al día de hoy y con `<=`; la base lo aplica por instante absoluto con `<`. Con un aviso mayor a lo que queda del día (hasta 2880 min), la app muestra libres horarios de mañana que la base rechaza con `slot_not_available`. | `src/lib/turnero.js:218`; `comision_total.sql:102`; `schema.sql:134` |
| M-2 | **`saveSettings` no es atómico:** upsert, borrar todas las `provider_hours` e insertar, en tres pedidos. Si falla el último, el negocio queda sin horarios. `saveProfile` tampoco es atómico. | `src/api/live/m-panel.js:212-218`; `src/api/live/m-perfil.js:16-123` |
| M-3 | **Clientes identificados por nombre** (ver §4.3, punto 2): mezcla de fichas hoy, con turnos manuales y con homónimos. | `functions.sql:186-196,432-439`; `panel.js:198-218`; `schema.sql:224` |
| M-4 | **Lista de espera sin aviso en vivo** aunque la app promete «te avisamos con una notificación». | `src/actions/reserva.js:190`; `functions.sql:387-389`; `cobro_d30.sql:347-349` |
| M-5 | **Desautorizaciones de MP no detectadas:** no se procesa `mp-connect` ni está activado el tópico (se activa en Webhooks → tópicos opcionales → «Vinculación de aplicaciones»; formato documentado, MP-5-formato). `mp-connect` cubre solo la desvinculación: el resto de las invalidaciones las detecta A-3. | `mp-webhook/index.ts:121`; `docs/02-puesta-en-marcha.md:80` |
| M-6 | **R-W2:** `?provider` y `?account` no están firmados; además, pedidos sin firma con cualquier `?provider` llegan a `discard()` y `checkout_hint(pid)`, y el tope global de 500 eventos por hora de `mp_webhook_events` se puede agotar para esconder rechazos reales. | `mp-webhook/index.ts:30-31,44-52,63-66,116-118`; `mp_firma.sql:30` |
| M-7 | **Pruebas faltantes o rotas** (§6.4): antiabuso sin prueba, `test_load.py` roto, sin prueba concurrente de reservas. | `test_db.py:242`; `test_load.py:52` |
| M-8 | **Supuesto «sin sesión = servidor de confianza»:** `ps_fixed_deposit` y `walkins_cash_guard` no actúan con `auth.uid()` nulo. Una función nueva para invitados (que corre sin sesión) los saltearía. | `profesional_4_11.sql:22-25`; `borrar_profesional.sql:14-15` |
| M-9 | **`mp-reconcile` corta en la primera cuenta que responde**, aunque no encuentre el pago: un checkout sin `mp_account_id` podría no consultarse nunca con la cuenta vieja que lo cobró. | `mp-reconcile/index.ts:96`; `avisos_mp.sql:88-89` |
| M-10 | **Sin auditoría de estados de turnos** (`cancelled_at`, `cancelled_by`, quién hizo qué). | `schema.sql:157-196` |
| M-11 | **Funciones muy redefinidas:** `push_due` 9 veces, `confirm_payment_core` 8, `provider_notices_push` y `admin_review` 7, `cancel_by_provider`, `admin_set_provider`, `my_provider_notices` 5, `book_slot` y otras 4. Cada cambio es otro `create or replace` entero de más de 150 líneas. | `supabase/migrations/*.sql` |

### 7.3 Baja

| # | Hallazgo | Evidencia |
|---|---|---|
| B-1 | Una serie que no puede abrir el cobro libera solo el primer hold; los otros quedan hasta 10 min. | `src/api/live/admin.js:217-223` |
| B-2 | Servicio con precio 0 (o seña que redondea a 0, precio ≤ 1) se confirma sin pago y sin `provider_can_charge`. Con F3 sería un vector de spam. | `comision_total.sql:110-111,130-139` |
| B-3 | El tope de 5 holds se controla una vez antes de la serie: un cliente puede llegar a 8 holds vivos; los conteos no tienen lock. | `comision_total.sql:46-47,56-61` |
| B-4 | `provider_busy` responde por cualquier `pid`, sin mirar el estado del negocio, y muestra los holds. | `functions.sql:173-184,1134-1136` |
| B-5 | `external_reference` con comas, fuera de lo que admite la doc de MP (MP-9, confirmada: solo letras, números, `-` y `_`, `reference/online-payments/checkout-pro-preferences/preferences/create-preference/post`, consultada el 29/11/2026). Sigue en prioridad baja porque hoy la coma funciona en producción, pero ya no es especulativo: **PROPUESTA** pasar a `-` o `_` (el parser aceptando `,` y `-`) es la forma de quedar dentro de lo documentado (confirmarlo con un cobro real). | `mp-create-preference/index.ts:55`; `pago.ts:45,56` |
| B-6 | `X-Idempotency-Key: pref-<ids>` no incluye la cuenta ni el monto (R-C1). | `mp-create-preference/index.ts:73` |
| B-7 | `payment_review` por `wrong_collector` no guarda `mp_account_id`: no se puede devolver desde la app. | `cobros_ajustes.sql:88-90`; `mp_ipn.sql:30` |
| B-8 | `ME()` cae en el id 7 sin `S.me` en vivo. Hoy lo tapa `S.barberAuth`. | `src/lib/prestadores.js:10` |
| B-9 | Turnos manuales sin `service_id`; `bookings_manual` no verifica que el servicio sea del negocio. | `src/api/live/m-panel.js:39-58`; `security.sql:132-139` |
| B-10 | `block_days` bloquea `[min(opens), max(closes))` del día; la app cierra el día entero. Si después se amplía el horario, la base da turnos que la app muestra cerrados. | `functions.sql:863,886-889`; `src/lib/turnero.js:119,172-178` |
| B-11 | `current_date` (UTC) en dos políticas. | `security.sql:148,256` |
| B-12 | El cliente no recibe constancia de su propia cancelación. | `functions.sql:370-390` |
| B-13 | D25 dice que las novedades del profesional van por email; el SQL no las encola. **Manda el SQL**; hay que corregir el documento. | `docs/01-decisiones.md:31`; `emails.sql:81` |
| B-14 | Retención: `provider_notices` quedan tras la baja del negocio (la fila no se borra); `client_messages` hasta que se borra la cuenta. Cuerpos con nombre, dirección y montos. | `borrar_profesional.sql:53`; `push.sql:348-366` |
| B-15 | Email: hasta 5 min de demora, techo ~600/h, sin límite por destinatario ni `List-Unsubscribe`. | `emails.sql:195`; `email-send/index.ts:14-26` |
| B-16 | `push_outbox_kind_check` quedó `not valid`. | `avisos_solos.sql:86-89` |
| B-17 | `provider_settings` legible por cualquiera, incluso de negocios no activos. | `security.sql:99-102`; `eliminar_bloquear.sql:135` |
| B-18 | `vendor/supabase.js` 2.45.4 viejo (H16, sigue abierto). | `docs/00-estado-y-hallazgos.md:203-205`; `public/vendor/supabase.js` |
| B-19 | Freno de ingreso (5 intentos / 30 s) y reenvío (60 s) solo en el navegador; el límite real son los Rate Limits del dashboard, que no se ven en el repo. | `src/actions/auth.js:231-246`; `src/lib/sesion.js:138` |

### 7.4 Deuda técnica (sin riesgo inmediato)

- **D-1 · Legacy:** `wallets`/`wallet_movements` y la billetera de `handle_new_user`; `bookings.paid_wallet`, `cashback`,
  `refund_pending`, `mp_payment_id`; `provider_settings.step_min`, `strict_no_show`, `stamps_goal`, `stamps_reward`,
  `stamps_services`, `pay_mode`/`deposit_pct` forzados; `buffer_min` siempre 0; en `book_slot`, `bal`/`w`/`left_w` y la rama
  `pay_mode = 'full' or v_full` con `v_full := false` fijo (`comision_total.sql:37,95,113,128`).
- **D-2 · Código muerto en el frontend:** acción `reprog` (`src/actions/reserva.js:241-256`), cuestionario previo (`readIntake`,
  `p_intake: {}` siempre, `src/api/live/admin.js:193`), `defCfg().pct = 50` y `cfgToDb` con 50% (`src/lib/turnero.js:51`;
  `src/api/mapeo.js:80`), suma de `booking.buf` en `slotsFor` (`turnero.js:203`, inocuo por `buffer_min = 0`).
- **D-3 · Documentación desactualizada:** cabecera de `pruebas/e2e.js:2` (login por código, cashback); `docs/00:10` («34 tablas,
  45 políticas, 76 funciones»); H19 sin marcar resuelto; cuerpo de H38; D30 («el prestador elige su seña», «plazo automático»);
  H06 descrito como abierto en notas antiguas; **`docs/05` no existe** (la auditoría de seguridad de la serie S se menciona en
  `docs/01-decisiones.md:41,46,49` y `docs/11-legales.md:51,74`, pero no está en el repo); faltan `docs/03` y `docs/04`; hay dos `docs/12-*`.
- **D-4 · Archivos grandes:** `e2e.js` 2409 líneas, `test_db.py` 1846, `20261001000004_functions.sql` 1153, `20261023215124_cobros.sql`
  955, `src/actions/admin.js` 661.
- **D-5 · Riesgo latente en Auth:** si alguien activa «Anonymous sign-ins» en el dashboard (una vía tentadora para F3), esos
  usuarios tienen `role = authenticated` y `auth.uid()` no nulo: `caller()` y `book_slot` los aceptarían. Ningún archivo menciona
  `is_anonymous` (`util.ts:138`; `comision_total.sql:44`).

---

## 8. Lo que condiciona directamente a las tres funcionalidades

### 8.1 F1 · Profesionales con empleados y agendas individuales

**Lo que la facilita**
- La no superposición ya es una sola constraint de exclusión (`schema.sql:189-191`): se puede reemplazar por una de clave
  compuesta sin locks nuevos (**PROPUESTA** en `docs/analisis/funcionalidad-empleados.md`).
- El turnero está concentrado en `slot_starts` (base) y `slotsFor` (app), con prueba de paridad (`e2e.js:207-217`).
- `bookings_manual` y los bloqueos ya distinguen `source`; las vacaciones (`block_days`) y los feriados (`holiday_closed`) son
  piezas aisladas.
- El cobro, las devoluciones y la caja no dependen de "quién atiende": con una cuenta de MP central (opción B) no cambia nada de §5.
- El precedente `useProvider(pid)`/`STORE[pid]` (`src/lib/panel-nav.js:16-50`) ya cambia el contexto del panel en la demo.

**Lo que la bloquea**
- **Ningún concepto de empleado** en tablas, funciones, `src/` ni decisiones (búsqueda de `staff|employee|empleado|member|equipo`
  sin resultados de modelo).
- **Todo es por `provider_id`:** `bookings_no_overlap`, `provider_hours` (dos franjas por día), `slot_starts`, `slot_fits`,
  `next_free_slot`, `provider_busy`, `block_days`, `provider_holidays`, `slot_offers`, `waitlist`, `happy_disc`
  (`functions.sql:34-40`), y en la app `cfg(pid)`, `busy(pid, date)`, `slotsFor(pid, …)` (`src/lib/turnero.js:83,122-123,155`).
  Con 8 empleados, dos turnos simultáneos chocan.
- **Permisos todo o nada:** `my_provider()`/`owns_provider()` dan acceso total (finanzas, caja, `mp_disconnect`, DNI, mensajes
  masivos, `provider_teardown`). **No hay que ampliarlos nunca**: un acceso de empleado necesita helpers nuevos y cambiar las
  políticas una por una. Además hay controles por `owner_id` directo (§2.5).
- **D33:** `is_business_account` solo mira `owner_id`; la app trata como cuenta de negocio a quien tenga `barberAuth`
  (`src/lib/cuentas.js:7`). Hay que decidir si un empleado con cuenta puede reservar.
- **Avisos al dueño solamente** (`owner_id`), sin destinatario por persona en `provider_notices`; plantillas sin `{profesional}`.
- **No existe mover un turno** (F02, `docs/00-estado-y-hallazgos.md:391-398`) ni cambiar quién lo atiende. Son dos cosas
  distintas (IMP I-9): pasar un turno a otro integrante en el mismo horario, precio y pago necesita una función nueva
  (**PROPUESTA** `booking_reassign`, `docs/analisis/funcionalidad-empleados.md:149,448`), pero no depende de F02.
- **Frontend:** servicio como tupla (23 usos de `[4]`), agenda de un solo prestador (`agenda.js`), textos «una sola agenda»
  (`src/views/cliente/perfil.js:121`; `src/views/prestador/perfil.js:53`), `cleanPending` y la URL de reserva sin empleado
  (`src/lib/pendiente.js:32-37`; `pantallas.js:147-173`), `ME()` con fallback 7.
- **Crear 8 negocios** en lugar de empleados rompe `owner_id unique`, el DNI único, el perfil público y — con una cuenta de MP
  compartida — dispara A-1.

### 8.2 F2 · Varias cuentas de Mercado Pago por profesional

**Lo que la facilita**
- Ya hay una fila por (negocio, cuenta de MP) con su ciclo de vida (`active`, `refunds_only`, `purged`) (`cobros.sql:19-36`).
- **Trazabilidad por cuenta** en `payments.mp_account_id`, `refunds.mp_account_id`, `mp_checkouts.mp_account_id`; la
  `notification_url` lleva `&account=`; las devoluciones usan la llave de la cuenta que cobró; la purga es por cuenta.
- El control `collector_id = mp_user_id` de la cuenta consultada (`pago.ts:40-52`) ya protege contra cobros cruzados.
- La doc de MP confirma un token por vendedor, obtenido por OAuth, y que la preferencia se crea con ese token (MP-14, parcial,
  `docs/split-payments/split-1-1/integration-configuration/integrate-marketplace`, consultada el 29/11/2026). No dice que haya
  una sola llave válida por `user_id` ni qué pasa con la anterior si el mismo vendedor vuelve a autorizar (F2-REAUT, no
  encontrada). Varias cuentas para un mismo profesional es una asociación nuestra: MP no la menciona, ni a favor ni en contra.

**Lo que la bloquea**
- `mp_accounts_one_active` (`cobros.sql:36`) y `mp_connect`, que degrada la anterior (`:549-550`).
- Todo supone "la activa": `activeAccount()` con `maybeSingle` (`util.ts:210-213`, falla con dos filas), `my_mp_status` con
  subconsulta escalar (`cobros.sql:581`), `provider_can_charge` (`:70-74`), `book_slot` (`comision_total.sql:130`),
  `mp_accounts_sync` (`:55-67`), `mp_disconnect` (todas), los respaldos de `confirm_payment_core` (`cuenta_suspendida.sql:415`),
  `confirm_payment` y `refund_request` legacy.
- **El plazo de acreditación es del negocio** (`provider_settings.payout_term`) y lo usan `book_slot` y `mp_term_match`: con
  varias cuentas, el plazo es de cada cuenta.
- **Un pago = un cobrador** en Checkout Pro: es una deducción de la doc de MP (MP-7, parcial: la preferencia se crea con el
  token de un vendedor y trae un único `collector_id`), y ninguna guía de marketplace de Checkout Pro ofrece repartir un pago
  entre varias cuentas (F2-SPLIT11-UNO, confirmada). Split 1:N existe solo en Checkout API por Orders (`POST /v1/orders`), con
  tarjeta de crédito y débito en Argentina, consentimiento por `receiver_id` y acuerdo comercial de cartera asesorada (MP-13,
  confirmada, `docs/checkout-api-orders/resources/split-payments-1-n`): usarlo obligaría a dejar Checkout Pro. Una serie o
  carrito con turnos de cuentas distintas no puede ir en una sola preferencia.
- `mp_oauth_states` no tiene destino (empleado o servicio) y `mp-oauth` solo deja conectar al dueño.
- AAD atado a `provider_id`: mover una cuenta entre negocios exige re-cifrar.
- La pantalla muestra una sola cuenta (`src/views/prestador/perfil.js:167-189`); `canCharge` y `mpPctOf(pid)` son por negocio
  (`src/api/live/lectura.js:111`; `src/lib/dinero.js:29`); textos legales en singular (`src/views/legal/terminos.js:34`).
- Riesgos previos que crecen con más cuentas: A-1 (R-W1), A-2, A-3, A-4, M-9, B-6, B-7.

### 8.3 F3 · Reservas sin cuenta (invitados)

**Lo que la facilita**
- `bookings.client_id` ya acepta null (`schema.sql:161`) y existen `client_name`/`client_phone`; `payments.client_id` es nullable
  y `confirm_payment_core` tolera `uid` nulo (`cuenta_suspendida.sql:523`).
- **Precedente de token sin sesión:** `mp_checkouts.token_hash` (sha256 de ~244 bits), `checkout_status` para `anon` con respuesta
  mínima y `null` igual para inexistente, `mp-reconcile` con `{token}` sin sesión y límite de 15 s por token
  (`avisos_mp.sql:50-165,280`; `mp-reconcile/index.ts:25-31`); la ruta `/turno/<id>?pago=` ya anda sin sesión.
- Checkout Pro admite pago como invitado (MP-8a, confirmada, `docs/checkout-pro/overview`, consultada el 29/11/2026; no hay que
  mandar `purpose: "wallet_purchase"`) y `payer.email` es opcional (MP-8b, confirmada en la referencia de «Crear preferencia»).
  **No figura en la doc oficial revisada** (`docs/checkout-pro-preferences/how-tos/integrate-marketplace`) si un invitado puede
  pagar una preferencia con `marketplace_fee` (F3-MP-invitado-marketplace): sigue siendo un supuesto a confirmar con un cobro
  real antes de prender invitados. Tampoco está claro qué significa, para Checkout Pro, la frase de la guía de Split 1:1 «sólo
  permite realizar pagos con dinero en cuenta entre cuentas de Mercado Pago» (en producción se cobra con Checkout Pro): va a
  la prueba real, no se da por hecho.
- El email ya admite dos orígenes (`message_id` o `notice_id`, `cuenta_suspendida.sql:42-46`): un tercero sigue el mismo patrón.
- El service worker no guarda navegaciones; `Referrer-Policy: strict-origin-when-cross-origin` (`public/.htaccess:35`).
- Los avisos al profesional ya funcionan con `client_id` nulo (usan `client_name`).

**Lo que la bloquea**
- **Sesión en toda la cadena:** `book_slot` (`login_required`, grant solo a `authenticated`), `mp-create-preference`
  (`caller()`, `client_id === user.id`, `payer.email`, `metadata.user_id`), `cancel_by_client`, `bookings_read`, `my_bookings`,
  `resumePendingPay` (`src/lib/cobro-pendiente.js:67`), la ventana de ingreso obligatoria (`src/actions/reserva.js:170-180`).
- **Avisos imposibles sin cuenta:** `client_messages.user_id`, `email_outbox.user_id` y `push_*.user_id` son NOT NULL contra
  `auth.users`; `emails_due` hace INNER JOIN y exige `email_confirmed_at` (regla D25 «solo a emails confirmados»). Un invitado que
  paga y cuyo turno termina devuelto no se entera por ningún canal.
- **Controles que se apagan con `client_id` nulo:** antiabuso de `book_slot` (`too_many_*`), D33 (`block_business_client`), D45
  (`bookings_blocked`, bloqueo solo por cuenta), reseñas, sellos, `provider_contact`, `link_client`. Como los holds ocupan el
  horario en la exclusión, **sin un límite nuevo se puede acaparar la agenda**. No hay rate limiting por IP ni Turnstile del lado
  servidor para RPC.
- **Ambigüedad de datos existentes:** un turno `source='app'` con `client_id` nulo hoy significa «cuenta eliminada»; hace falta un
  marcador explícito de invitado. `block_days` mostraría al invitado como «agendado a mano» (`functions.sql:884`).
- **Fichas por nombre** (M-3): invitados homónimos se mezclan.
- **Guards «sin sesión = servidor»** (M-8) y el riesgo de «Anonymous sign-ins» (D-5).
- **Modificar** no existe (F02); cancelar hoy no tiene plazo y no devuelve nada (D07).
- **Email:** los links solo admiten ruta sin query (`_shared/email.ts:23-24`) y el botón/pie llevan a pantallas con sesión.
- **Legales:** «Para reservar necesitás una cuenta» (`src/views/legal/terminos.js:21`); `/privacidad` habla solo de datos de la
  cuenta (`src/views/legal/privacidad.js:17`); temas abiertos L8 (retención), L10 (D07 y Ley 24.240) y L14 (menores) en
  `docs/11-legales.md`.

---

## Decisiones abiertas para Bruno y el cliente

Ninguna de estas reglas está en el SQL ni en `docs/01-decisiones.md`. Son de negocio y no se pueden inventar. Las listas
completas por funcionalidad están en los documentos de F1, F2 y F3; acá van las que cruzan la auditoría.

**Numeración.** Estas decisiones se llaman `AUD-DA-n`. Los números chocan con los de F1 (`F1-DA-1` = D31 por integrante;
`AUD-DA-1` = cuenta de MP en dos negocios), así que, como resolvió IMP I-7 (`docs/analisis/impacto-arquitectonico.md:16-17,159`)
y usa el plan (`docs/analisis/plan-implementacion.md:22-23`), siempre van con prefijo: `AUD-DA-n`, `F1-DA-n`, `F2-n`, `F3-n`,
`X-n`. La columna «Sigue en» dice dónde quedó cada una en el plan; **donde IMP la resolvió distinto, manda IMP** (el plan
lo dice en `plan-implementacion.md:13-14`) y la recomendación de acá queda sin efecto, marcada abajo.

| # | Decisión | Opciones | Recomendación | Sigue en |
|---|---|---|---|---|
| AUD-DA-1 | ¿Se permite la misma cuenta de MP conectada en dos negocios? | (a) sí, como hoy, arreglando A-1; (b) no: unicidad de `mp_user_id` entre negocios activos | (b) para cuentas que cobran, salvo un caso real que lo justifique; en cualquier caso arreglar A-1. Antes de aplicar una restricción, revisar con una consulta de solo lectura (que corre Bruno) si ya hay cuentas compartidas en producción. | F2-3 |
| AUD-DA-2 | F1: ¿el empleado tiene cuenta y acceso al panel? | (a) empleado sin cuenta, solo como agenda (el dueño administra); (b) con cuenta y permisos limitados | (a) primero; (b) en una segunda etapa con helpers nuevos, sin tocar `my_provider()`. | F1-DA-2 |
| AUD-DA-3 | F1: con empleado con cuenta, ¿puede reservar como cliente (D33)? | sí / no / solo en otros negocios | Decidirlo antes de la etapa (b); no afecta a (a). | F1-DA-12 |
| AUD-DA-4 | F1: ¿a quién le llegan los avisos de reservas y cancelaciones? | dueño / empleado / los dos | Al dueño como hoy en la etapa (a). | F1-DA-13 |
| AUD-DA-5 | F1: vacaciones de un empleado con turnos ya tomados | cancelar con devolución (D08), cancelar sin devolución (D09), reasignar | ~~No hay regla: decidir. Reasignar necesita mover turnos (F02), que no existe.~~ **Sin efecto (IMP I-9):** reasignar no es mover. **PROPUESTA** `booking_reassign` cambia solo el integrante, con el mismo horario, precio y pago, y entra en F1 Etapa 1; mover de horario (F02) sigue fuera de alcance. La decisión sigue abierta como F1-DA-6, con recomendación (c): no dejar bloquear hasta reasignar o cancelar. | F1-DA-6 (IMP I-9) |
| AUD-DA-6 | F2: ¿varias cuentas cobrando a la vez o una central? | (B) una cuenta por negocio, reparto fuera de MP; (A) cuenta por servicio o por empleado | (B) ahora, reforzada (A-1…A-4); (A) solo si el cliente lo necesita de verdad. | F2-1 |
| AUD-DA-7 | F2 (si se elige A): ¿quién conecta cada cuenta y qué pasa con una serie que mezcla cuentas? | el dueño conecta todas / cada empleado la suya; prohibir mezclar / partir el cobro | El dueño conecta; prohibir mezclar en una serie (un cobro = una cuenta). | F2-6 |
| AUD-DA-8 | F3: ¿qué datos pide la reserva de invitado y se verifica el contacto? | nombre + celular; + email; verificar email con link o código; usar el pago de MP como prueba | Pedir nombre, apellido, celular y email; definir con Bruno si el email se verifica (D25 hoy exige emails confirmados). | F3-1, F3-2 |
| AUD-DA-9 | F3: ¿cómo se frena el abuso (acaparar horarios)? | tope por email/celular normalizado; Turnstile validado en una Edge Function; tope por negocio; holds más cortos | Tope por contacto + Turnstile del lado servidor; los números los decide Bruno. | F3-4, X-2 |
| AUD-DA-10 | F3: un cliente bloqueado (D45) o una cuenta de negocio (D33), ¿pueden reservar como invitado? | permitir / bloquear también por email o celular | ~~Bloquear por contacto si se agrega, respondiendo siempre `no_slots` (D45).~~ **Sin efecto (IMP I-8 y E-8):** para D45, F3-12 (a) / X-4 (a): en la Etapa 1 se acepta el hueco, con `guests_ok` como salida del profesional, y bloquear por contacto (con `no_slots`) pasa a la Etapa 2 solo si hay casos (D45 bloquea solo cuentas, `docs/01-decisiones.md:51`). Para D33, X-8 (c): rechazar con un error genérico, para no revelar que el email es de una cuenta de negocio. | F3-12 / X-4; F3-13 / X-8 |
| AUD-DA-11 | F3: ¿el invitado puede modificar, o solo cancelar? ¿Aplica D07 igual? | solo cancelar con D07; modificar con `move_booking` (no existe) | Solo ver y cancelar en la primera etapa; D07 igual, sujeto a la revisión legal pendiente. | F3-8, F3-9 |
| AUD-DA-12 | F3: retención y borrado de datos del invitado; ¿se puede «adoptar» la reserva al crear cuenta? | plazos de retención; adopción por email verificado | Retención: definir con el abogado (L8) y actualizar `/privacidad` y `/terminos` (sigue en F3-15). ~~Adopción por email verificado.~~ **Sin efecto (IMP I-10):** la adopción va por F3-14 (a): solo desde el enlace de la reserva (token), con sesión y el mismo email confirmado. La adopción por email verificado queda como opción (b) de F3-14, no como recomendación. | F3-14 (IMP I-10), F3-15 |
| AUD-DA-13 | Lista de espera: ¿se avisa o se cambia el texto? | implementar el aviso; cambiar el texto de `reserva.js:190` | Cambiar el texto ya; el aviso es una funcionalidad aparte. | AUD-DA-13 (plan) |
| AUD-DA-14 | D25: ¿las novedades del profesional van por email? | sí (cambiar el SQL) / no (corregir la decisión) | Corregir la decisión para que coincida con el SQL, salvo que el cliente lo pida. | AUD-DA-14 (plan) |

---

## 9. Lo que no se pudo verificar

- **Producción:** cantidad de profesionales, turnos, cuentas de MP conectadas; si hay cuentas de MP compartidas entre negocios
  (A-1); si hay turnos `source='app'` con `client_id` nulo; el valor real de `app_settings` (se sabe por D47 que la comisión es 4%).
- **Configuración del dashboard de Supabase Auth:** Turnstile obligatorio, Rate Limits, confirmación de email, «Secure password
  change», Google, «Anonymous sign-ins» (documentado en `docs/02-puesta-en-marcha.md:70-78,130-148,446,706-728` y
  `docs/12-dia-del-cambio.md:244-252`, pero no visible en el repo).
- **Configuración de la aplicación de MP** (la revisa Bruno en Tus integraciones): «Permisos de la aplicación → acceso
  offline» activado (viene así por defecto, MP-4-app); la casilla «Usar el flujo de código de autorización con PKCE» en
  «Detalles de aplicación» (sin ella MP no exige PKCE, F2-PKCE); tópicos de webhook activos («Pagos» y, si se procesa,
  «Vinculación de aplicaciones», M-5); que no esté activo el cobro con «dos medios de pago» (la guía de devoluciones dice que
  cada medio tiene su propio `payment_id` y el modelo actual supone un pago por cobro); si el cobro con `marketplace_fee` sin
  `marketplace` es el comportamiento estable (MP-11). **PROPUESTA** opcional: que `mp-oauth` guarde o revise el `scope` de la
  respuesta al conectar.
- **Documentación de MP:** se verificó el 29/11/2026 contra las páginas oficiales (§5.9, con URL, veredicto y cita). Lo que
  **no figura en la doc oficial revisada** y queda para la prueba real con MP: qué pasa con el token anterior cuando el mismo
  vendedor reautoriza y si dos autorizaciones del mismo vendedor conviven (`docs/security/oauth/management`), si un invitado
  puede pagar una preferencia con `marketplace_fee` (`docs/checkout-pro-preferences/how-tos/integrate-marketplace`), el efecto
  real de `source_news=webhooks` (`docs/your-integrations/notifications/ipn`), una devolución total mandando `amount` (MP-12d) y
  el formato de `mp-connect` con un evento real. Esa prueba tiene que hacerse con credenciales productivas o con «Simular»:
  con credenciales de prueba MP no manda avisos (F-prueba-real).
- **Pruebas no ejecutadas en esta auditoría:** navegador (`test:e2e`, `test:rutas`, `test:captcha`, `test:pwa`, `test:partes`,
  `test:comparar`, `test:verificar`), Edge Functions (`test:funciones`, `test:avisos`, `test:webpush`), `.htaccess`
  (`test:htaccess`, `test:litespeed`) y `test_load.py` (cortado por el entorno; el diagnóstico de §6.4 es inferido).
- **Hallazgos de seguridad de la serie S** (S01…S21): el documento que los contiene (`docs/05`) no está en el repo; no se sabe
  cuáles siguen abiertos.
- **R-T3** (renovación que tarda más de 60 s) y **R-C1** (idempotencia de preferencias): dependen del comportamiento de MP.
