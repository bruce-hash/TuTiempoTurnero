# Funcionalidad 1 · Profesionales con empleados y agendas individuales

**Fecha:** 29/11/2026 (actualizado el 4/12/2026 con las decisiones del cliente D49, D50 y D52)
**Base analizada:** rama `developer`, commit `9a5e6f0`, en producción en https://tutiempo.com.ar
**Estado: análisis y propuesta; nada de esto está implementado.**
**Mercado Pago:** las afirmaciones sobre MP de este documento (§3.1 y §19) se verificaron contra la documentación oficial el 29/11/2026 y llevan su URL. Ninguna cambia la recomendación.

> **Vocabulario.** El pedido del cliente habla de "modelos", "controladores", "servicios", "Form Requests", "policies" y "componentes Livewire". TuTiempo no es Laravel, así que en este documento se traducen siempre así:
> - modelos → tablas de Postgres con sus claves foráneas;
> - controladores y servicios → funciones SQL `security definer` llamadas por RPC, más Edge Functions de Deno;
> - Form Requests → `check`/constraints/`raise exception` en SQL, más validaciones en `src/lib` y `src/actions`;
> - policies y middleware → RLS, `grant`, `my_provider()`, `is_admin()`, `auth.uid()`;
> - componentes → `src/views` (HTML), `src/actions` (`registerClick`/`registerSubmit`) y `src/ui`.
>
> Todo lo que no existe todavía está marcado como **PROPUESTA**. Las rutas son relativas a la raíz del repo y "mig/X" quiere decir `supabase/migrations/X`.
>
> **Numeración de decisiones.** Las decisiones abiertas de este documento se llaman `F1-DA-n` (§18), porque los números chocan con los de la auditoría y de los otros documentos (IMP I-7): `AUD-DA-n` (auditoria-estado-actual.md), `F2-n`, `F3-n` y `X-n` (impacto-arquitectonico.md §7), como en plan-implementacion.md.

---

## Lo que confirmó el cliente (4/12/2026, D50)

**Flujo del cliente (D50):** el cliente **elige el servicio**, **ve qué empleados lo hacen**, **elige con quién** (o «Cualquiera») y **ve la agenda de esa persona** (con «Cualquiera», la unión de las agendas de quienes hacen el servicio, §2.2). Es el orden que ya proponía este documento: «Lo hacen: …» en cada servicio del perfil, el paso «¿Con quién?» entre el servicio y el día, solo con los integrantes que hacen el servicio elegido, y el turnero de esa persona (§10.2). Lo único que se ajustó es que un integrante que llega preelegido (un link con `con=` o el «Reservar» de una oferta) se aplica **recién después de elegir el servicio** y solo si esa persona lo hace (§10.1, §11).

**Cuenta que cobra prevista desde F1 (D50, para D49):** F1 nace con la cuenta que cobra de cada turno ya modelada, para que las cuentas secundarias de Mercado Pago (D49) se sumen después **sin rehacer F1**: `bookings.charge_account_id` (null = la principal, §5.2), una sola función de la base que la resuelve al reservar (`charge_account_for`, PROPUESTA, que en F1 devuelve siempre la principal, §8.2) y la preferencia de Mercado Pago armada con la cuenta que dice el turno (§8.7). En F1 nadie cobra distinto que hoy. Qué suma D49 después: §19.

**Orden de implementación (D52):** refuerzo de Mercado Pago → F1 (empleados) → cuentas secundarias (D49) → F3 apagado → cobro real de prueba → prender F3 (§19).

Sigue abierto, entre otras cosas, a quién asigna «Cualquiera» (F1-DA-4: D50 confirma que se ofrece; por D49 se recomienda asignar primero a la principal cuando está libre, para que el que atiende y la cuenta que cobra coincidan) y dos puntos de D49 para la etapa de cuentas secundarias (F1-DA-28 y F1-DA-29, §18).

---

## 0. Resumen ejecutivo y recomendación

Hoy cada negocio (`providers`) es **un solo recurso de agenda**:
- un solo horario: `provider_hours` (mig/20261001000001_schema.sql:147-155);
- una sola regla que impide que dos turnos se pisen: `bookings_no_overlap (provider_id with =, during with &&)` (schema.sql:189-191);
- un solo turnero, en la base (`slot_starts`, mig/20261110240000_feriados_cerrados.sql:44-67) y en la app (`slotsFor`, src/lib/turnero.js:155-235);
- un solo usuario con acceso: `providers.owner_id unique` (schema.sql:44) y `my_provider()` (mig/20261001000002_triggers.sql:12-15).

Con ese modelo, Mari no puede dar dos turnos a la misma hora aunque tenga 8 empleados.

**Recomendación (PROPUESTA):** modelar a los empleados como **integrantes de la agenda dentro del mismo negocio**, sin crear 8 profesionales:
- una tabla `provider_staff`, la asignación servicio ↔ integrante en `service_staff` y horarios propios opcionales en `staff_hours`;
- una columna `bookings.staff_id`;
- la regla de no superposición pasa a ser **por integrante** con **una sola constraint de exclusión** que reemplaza a `bookings_no_overlap`: los bloqueos "de todo el local" (`staff_id null`) siguen frenando a todos, sin triggers ni locks nuevos para eso.

Cada negocio existente (también los borrados, inactivos) recibe un **titular** automático. Un profesional sin empleados sigue funcionando exactamente igual: el cliente no ve ningún paso nuevo y los horarios salen de los de siempre.

Dos etapas: **Etapa 1**, empleados **sin cuenta** (el dueño administra todo); **Etapa 2, opcional**, empleado con cuenta y permisos limitados a su agenda, con funciones nuevas (`my_staff()`), **sin ampliar nunca `my_provider()`** (hoy da acceso total: dinero, Mercado Pago, borrar el negocio).

Mercado Pago no cambia en la Etapa 1: el negocio cobra con su cuenta principal, como hoy. Pero F1 deja **prevista la cuenta que cobra** de cada turno (D50): `bookings.charge_account_id` (null = la principal) y una sola función de la base que la resuelve al reservar (`charge_account_for`, que en F1 devuelve siempre la principal). Así las cuentas secundarias que eligió el cliente (D49) se suman después sin rehacer F1 (§19). Hay 29 decisiones propias (§18, `F1-DA-1` a `F1-DA-29`; D50 cerró parte de F1-DA-4, y F1-DA-28 y F1-DA-29 son lo que D49 dejó pendiente) y una compartida con el IMP sobre los datos personales de los integrantes (X-5); las más importantes: D31 por integrante (F1-DA-1), a quién asigna «Cualquiera» (F1-DA-4), vacaciones de un integrante con turnos (F1-DA-6), si el titular puede "no atender" (F1-DA-18) y qué pasa con los turnos cuando cambia quién hace un servicio (F1-DA-19).

---

## 1. Problema actual (cómo funciona hoy)

### 1.1 Profesional ↔ usuario
- `providers.owner_id uuid unique references auth.users on delete set null` (schema.sql:44). Un usuario es dueño de un solo negocio y un negocio tiene un solo usuario.
- `my_provider()` = `select id from providers where owner_id = auth.uid() and status <> 'deleted' limit 1` (triggers.sql:12-15). `owns_provider(pid)` = `pid is not null and (pid = my_provider() or is_admin())` (triggers.sql:17-20).
- El alta pasa por `register_provider`, que rechaza con `already_registered` si existe cualquier fila con `owner_id = uid` (mig/20261101180000_turnos_duracion.sql:76-98, en especial :83).
- No existe ningún concepto de empleado, staff, miembro ni rol por negocio en `supabase/migrations` ni en `src/` (en `src/` "worker" es el service worker y "empleados" solo aparece en un texto legal).
- `my_provider()` aparece en 105 líneas de `supabase/TODO_EN_UNO.sql` (`grep -c`), con 112 apariciones en total (`grep -o … | wc -l`, la cifra de AUD §2.1), contando redefiniciones de una misma función o política: es la base de casi todos los permisos del panel.

### 1.2 Profesional ↔ servicios
- `services.provider_id → providers on delete cascade`, con `duration_min 5..480`, `price ≥ 0` y `active` (schema.sql:101-112). Los adicionales van en `service_addons` (schema.sql:114-123).
- **No hay relación entre un servicio y una persona ni un horario.** Que un servicio "tenga horario" se deduce de que `slot_starts` recorre `provider_hours` del negocio con la duración del servicio.
- En la app, un servicio es una tupla `[nombre, minutos, precio, rubro, id, meta]` (src/api/mapeo.js:15).
- El editor del panel crea y edita servicios con INSERT/UPDATE directos (src/api/live/m-perfil.js:80-82).

### 1.3 Disponibilidad y horarios
- `provider_hours`: PK `(provider_id, dow, shift)` con `shift in (1,2)`, o sea **dos franjas por día como máximo, por negocio** (schema.sql:147-155). El único "descanso" recurrente es el hueco entre esas dos franjas: `buffer_min` está forzado a 0 por `provider_settings_sin_descanso` (turnos_duracion.sql:66-69, C39). El editor de Horarios muestra «Mañana» y «Tarde» por día (src/views/prestador/horarios.js:42-46 y :59).
- Descanso puntual: «Bloquear horario» de la Agenda (`vBlockForm`, src/views/prestador/agenda.js:249-254; `fBlock`, src/actions/prestador-agenda.js:180-215) bloquea una franja de **un día**, con un INSERT `source='block'` por `addBooking` (src/api/live/m-panel.js:39-58). Antes revisa choques con `busy(ME(), day)` de todo el negocio (prestador-agenda.js:188-190). No hay descanso recurrente fuera de las dos franjas. Por D31, un bloqueo corta la secuencia y la vuelve a arrancar donde termina (docs/01-decisiones.md:38).
- `slot_starts(pid, p_day, p_dur, p_ignore)` (feriados_cerrados.sql:44-67): si el feriado está cerrado no devuelve nada (:51); recorre las franjas de `provider_hours` (:52-53); choca contra **todos** los turnos del negocio en `hold/confirmed/done` (:56-58). Es D31: "contra todos los turnos del día, de cualquier servicio" (docs/01-decisiones.md:38). Grant solo a `service_role` (feriados_cerrados.sql:396-401).
- `slot_fits` es **`language sql`** y llama a `slot_starts(pid, local_start::date, dur)` con 3 argumentos (turnos_duracion.sql:42-45). Es la única función `language sql` que llama a alguna de las funciones que F1 cambia (lo verifiqué recorriendo todas las funciones de `TODO_EN_UNO.sql`). Importa por la idempotencia (§5.0).
- `next_free_slot(pid, dur)` usa `slot_starts(pid, …)` (mig/20261110190000_eliminar_bloquear.sql:151-166).
- `provider_busy(pid, from, to)`, con grant a anon, devuelve `(starts_at, ends_at, day_block)` de todo el negocio sin datos del cliente; `day_block` se reconoce por el prefijo `🏖️` (mig/20261001000004_functions.sql:171-184).
- App: `loadProvider` guarda `store.CFGS[pid]` y los ocupados en `store.BOOK` (src/api/live/lectura.js:76-179); `isDayBlock` (turnero.js:119), `busy(pid, date)` (turnero.js:122-123) y `slotsFor(pid, date, dur, ignoreId, anyDate, ownAgenda)` (turnero.js:155-235) son por negocio. **`slotsFor` cierra el día entero si hay cualquier `🏖️` del negocio** (turnero.js:173-179).
- La paridad app ↔ base se prueba en pruebas/e2e.js:207-217, con un solo prestador, un servicio de 60 min y un día.

### 1.4 Reservas y no superposición
- `bookings_no_overlap exclude using gist (provider_id with =, during with &&) where (status in ('hold','confirmed','done'))` (schema.sql:189-191). Nunca se redefinió; ninguna otra migración la nombra. Abarca turnos de la app, manuales, bloqueos y los `hold` de 10 minutos.
- `during` es una columna **generada** desde `starts_at` y `busy_until` (schema.sql:172), y `busy_until` lo completa el trigger `bookings_bi` (triggers.sql:163-177). En un trigger BEFORE, una columna generada todavía vale `NULL` en el INSERT (lo comprobé con un Postgres 16 local): ningún trigger BEFORE nuevo puede leer `new.during`.
- `book_slot` (vigente: mig/20261103040000_comision_total.sql:29-145, unas 117 líneas; ya tiene cuatro versiones: functions.sql:203, mig/20261023215124_cobros.sql:632, mig/20261101120000_cobro_d30.sql:92 y comision_total.sql:29):
  - valida con `slot_fits(p.id, …)` (:101); el primer turno sin lugar da `slot_not_available` y los siguientes de la serie se saltean (:106-107);
  - inserta en `hold` (:116-121);
  - traduce `exclusion_violation` a `slot_taken` en el primer turno y saltea en los demás (:122-125).
- `confirm_payment_core` recorre los turnos del pago `for update` (mig/20261110175000_cuenta_suspendida.sql:456) y, si al confirmar un hold vencido salta `exclusion_violation`, devuelve con motivo `slot_taken` (:470-478).
- Turno manual y bloqueo de franja: INSERT directo con grant por columna (sin `staff_id`, claro) y la política `bookings_manual` (mig/20261001000003_security.sql:132-139). Desde la app van **sin `service_id`** (src/api/live/m-panel.js:39-58). La base no valida ni el horario ni el servicio de un turno manual: solo lo frena la constraint.
- Vacaciones: `block_days` (functions.sql:852-894):
  - arma el bloqueo con `min(opens)`/`max(closes)` de `provider_hours` y saltea los días en que el local no abre (:863-864);
  - saltea el día si ya hay un `🏖️` del negocio (:865-866);
  - recorre **todos** los turnos `app`/`manual` `confirmed`/`hold` del negocio en ese día (:867-873): los `hold` pasan a `expired` y los confirmados a `cancelled_provider` sin devolución (D09, docs/01-decisiones.md:15), con `stamp_refund` y aviso `cancel`;
  - **no toca los `done`**: si hoy hay un turno atendido, el INSERT del bloqueo choca con la constraint;
  - borra **todos** los `source='block'` del día (:886-887) e inserta un bloqueo (:888-889).
- Feriados: `holiday_closed(pid, day)` y `provider_holidays(provider_id, day)` son por negocio (feriados_cerrados.sql:21-29; mig/20261106210000_feriados.sql:30-36).
- Ofertas: `slot_offers` es por negocio, con índices únicos `slot_offers_once (provider_id, starts_at)` y `slot_offers_once_user` (mig/20261104190000_seguidores.sql:21-33). `offer_slot` (vigente: mig/20261107170000_mensajes_seguridad.sql:30-86) rechaza con `offer_taken` si hay cualquier turno vivo del negocio en el hueco (:41-44), con `offer_repeated` por negocio y hora (:49-59), y toma `pg_advisory_xact_lock(hashtext('tt-offer'), pid)` (:48). El aviso al seguidor es un `client_messages` `kind='offer'` con `ref` = id de la oferta (:77-81); en la app, «Reservar» solo lleva negocio y día (src/ui/campanita.js:29-35; src/actions/cliente.js:252-258).
- No hay función para mover un turno (hallazgo F02, docs/00-estado-y-hallazgos.md:391-398), y `authenticated` no tiene UPDATE sobre `bookings`.
- Baja de un negocio: `provider_teardown` marca `status='deleted'`, `owner_id=null`, cancela los turnos futuros de la app y borra los manuales y bloqueos **futuros**; **los turnos pasados quedan** (mig/20261112120000_borrar_profesional.sql:45-54).

### 1.5 Panel, permisos y avisos
- `bookings_read` le da al dueño todas las columnas, `client_phone` incluido (security.sql:128-131).
- La app abre el panel con `S.barberAuth` (src/router/pantallas.js:174-181). `loadMine()` baja todo de una vez (src/api/live/panel.js:132-288). `ME()` es `S.me || 7` (src/lib/prestadores.js:10).
- La Agenda se pone al día comparando el JSON de todos los turnos mapeados (`refreshAgenda`, panel.js:119-129): cualquier campo que mapee `bookingFromDb` (:49-84) entra en la comparación.
- Pestañas del panel: `PANEL_TABS` tiene 9 entradas (src/router/direcciones.js:16-26) y `BTABS` 8, pensadas para una grilla de 4 × 2 en el celular (src/lib/panel-nav.js:51-62).
- Los avisos al profesional van siempre a `owner_id`: `bookings_push` (mig/20261111130000_aviso_reserva_tarde.sql:5-17); `provider_notices_push` y `provider_notices_email` (mig/20261111140000_reservas_al_profesional.sql:60-97).

### 1.6 Textos que hoy contradicen F1
- Perfil público: «todos sus servicios están acá, con una sola agenda» (src/views/cliente/perfil.js:121).
- Editor del panel: «Tenés una sola agenda para todos tus servicios» (src/views/prestador/perfil.js:53).

### 1.7 Otros efectos de hoy que pesan en F1
- `provider_occupancy` suma minutos ocupados por hora de todo el negocio (functions.sql:603-614). Con varios empleados en paralelo pasa de 60 min por hora.
- `saveSettings` borra e inserta `provider_hours` en pedidos sueltos (m-panel.js:212-218) y `saveProfile` tampoco es atómico (m-perfil.js:16-123). Copiar ese patrón para cada empleado multiplica el riesgo.
- `pruebas/test_cobros.py:958-975` corre `TODO_EN_UNO.sql` **dos veces** sobre una base con datos: toda migración nueva tiene que poder re-ejecutarse completa.

---

## 2. Solución recomendada (PROPUESTA)

### 2.1 Idea central
El negocio sigue siendo **uno**: un perfil, un slug, reseñas, seguidores, sellos, caja, una cuenta principal de Mercado Pago (en F1, la única que cobra; las secundarias de D49 vienen después, §19) y un dueño. Adentro, la agenda deja de ser única y pasa a ser **una por integrante** (`provider_staff`).
- Un turno de la app o manual pertenece a **un** integrante (`bookings.staff_id`).
- Un bloqueo pertenece a un integrante (sus vacaciones o una franja suya) o a **todo el local** (`staff_id null`, como los bloqueos de hoy).

### 2.2 Reglas de comportamiento propuestas

Las reglas marcadas "(F1-DA-n)" no están en el SQL ni en `docs/01-decisiones.md`: se proponen y se deciden en §18.

**Compatibilidad**
- Cada negocio tiene exactamente un **titular** (`provider_staff.is_default = true`), creado por la migración para todos los negocios que ya existen (los borrados, con `active = false`) y por un trigger para los nuevos.
- Los servicios existentes se asignan al titular. Los turnos existentes de la app y manuales pasan al titular.
- Con un solo integrante activo, el cliente **no ve ningún paso nuevo** y el panel se ve igual que hoy.

**Horarios**
- Un integrante con `own_hours = false` usa `provider_hours`, el horario del negocio. Por eso no hace falta migrar horarios.
- Con `own_hours = true`, usa sus filas de `staff_hours` (sin filas para un día = no trabaja ese día). Se mantienen las dos franjas por día.
- Si el horario de un integrante tiene que quedar dentro del del local: F1-DA-5.

**Descansos por integrante**
- Recurrente (por ejemplo, el almuerzo de todos los días): es el hueco entre sus dos franjas. Con `own_hours = true` el dueño lo carga en «Horario de cada integrante» como hoy carga el del negocio («Mañana» 9 a 13, «Tarde» 14 a 18; §10.2). Con `own_hours = false` vale el descanso del negocio. `staff_slot_starts` recorre las franjas del integrante igual que `slot_starts` recorre las del negocio (feriados_cerrados.sql:52-53), así que la secuencia D31 vuelve a arrancar al abrir la segunda.
- Puntual (un trámite, un almuerzo distinto un día): «Bloquear horario» de la Agenda con un selector «Todo el negocio» / integrante. Con integrante, el INSERT `source='block'` lleva su `staff_id` y la constraint de §5.4 lo hace valer solo para él; sin integrante, `staff_id null`, todo el local, como hoy. Como hoy, el bloqueo corta la secuencia D31, pero solo la de ese integrante.
- **Límite que se declara:** dos franjas por día por integrante, como el negocio hoy (schema.sql:147-155). Un integrante con dos descansos fijos en el mismo día (por ejemplo 9-13, 14-17 y 17:30-20) tiene que cargar el segundo como bloqueo puntual cada día. Si eso no alcanza, es F1-DA-27.

**Superposición**
- Dos turnos del **mismo** integrante no se pisan; dos integrantes distintos pueden tener turnos a la misma hora.
- Un bloqueo de todo el local (`staff_id null`) se pisa con cualquier turno del negocio. Dos bloqueos del local no se pisan entre sí (como hoy).
- Lo garantiza una sola constraint de exclusión (§5.4). El error sigue siendo `exclusion_violation`.

**Día cerrado**
- Un día con un `🏖️` **de todo el local** queda cerrado para todos los integrantes; un `🏖️` **de un integrante** cierra el día solo para él. Es la regla que hoy aplica la app (turnero.js:173-179), filtrada por integrante, y pasa a aplicarla también la base en el turnero nuevo (§8.1). Así la paridad no depende de que el rango del bloqueo cubra el horario de cada integrante.

**D31 por integrante (F1-DA-1)**
- La secuencia de horarios se calcula contra los turnos **de ese integrante** más los bloqueos de todo el local. Cambia la frase de D31 «contra todos los turnos del día, de cualquier servicio» (docs/01-decisiones.md:38): Bruno tiene que aprobarlo.

**«Cualquiera» (D50; la asignación es F1-DA-4)**
- Si un servicio lo hacen varios, el cliente puede elegir una persona o «Cualquiera» (confirmado por el cliente, D50).
- Con «Cualquiera», el turnero muestra la **unión** de los horarios válidos de cada integrante que hace el servicio, y **la base elige** al integrante al reservar; si el elegido se ocupa en ese instante, la base prueba con el siguiente candidato. Nunca lo decide el navegador. A quién elige primero sigue abierto (F1-DA-4).

**Cuenta que cobra (D50, prevista para D49; PROPUESTA)**
- Cada turno de la app guarda con qué cuenta de Mercado Pago se cobra la seña: `bookings.charge_account_id` (§5.2), **null = la cuenta principal** del negocio (hoy, la única `active`).
- La resuelve **una sola función de la base**, `charge_account_for` (§8.2), al reservar y antes de pagar: una preferencia de Mercado Pago se crea con la llave de una sola cuenta (D49). El navegador nunca elige la cuenta.
- **En F1 devuelve siempre la principal (null).** Montos, plazo y cuenta quedan como hoy.
- **La cuenta que cobra no es un dato del integrante.** Con D49, con «Cualquiera» y la principal libre la seña va a la principal, pero quién atiende lo decide F1-DA-4: si «Cualquiera» le da el turno a otra persona, el turno queda con un integrante y la plata en la cuenta de otro. Por eso nada en F1 deduce la cuenta de `staff_id` (ni `mp_accounts.staff_id`, ni "la cuenta del que atiende"): la cuenta es una columna propia del turno.

**Series (D15)**
- Toda la serie con el mismo integrante (F1-DA-20). Si una semana ese integrante no está libre, ese turno se saltea, como hoy (`skipped`, comision_total.sql:106-107).

**Feriados (D39)**
- Siguen siendo del **negocio**: cerrado o abierto para todos (F1-DA-21).

**Vacaciones**
- `block_days` suma un integrante opcional: `null` es todo el local (lo de hoy, D09 sin cambios) y un id son las vacaciones de esa persona. Qué pasa con los turnos de esa persona en esos días es F1-DA-6; la propuesta es **no bloquear mientras tenga turnos confirmados** y devolver la lista para reasignar o cancelar (D08).

**Cambio de integrante de un turno**
- `booking_reassign` mueve el turno a otra persona **en el mismo horario y con el mismo precio, seña y pago**, si la nueva persona está activa, hace el servicio y está libre. Deja registro. Si se avisa al cliente es F1-DA-8.

**Cambio de quién hace un servicio (F1-DA-19)**
- Sacarle un servicio a un integrante no toca sus turnos futuros de ese servicio (la propuesta): la función devuelve la lista para que el dueño decida.

**Baja de un integrante**
- Nunca se borra la fila: queda `active = false`.
- No se puede desactivar con turnos futuros `hold`/`confirmed`: la función devuelve la lista y el dueño los reasigna o cancela (`cancel_by_provider`, D08) (F1-DA-17).
- Siempre tiene que quedar al menos un integrante activo. Si el titular puede quedar "sin atender": F1-DA-18.
- Un pago tardío (D28) de un hold vencido de un integrante inactivo se devuelve con `slot_taken` (F1-DA-9).

**Panel**
- Etapa 1: solo el dueño (y el admin). Ve todas las agendas con un selector de integrante, carga turnos a mano eligiendo integrante y administra el equipo.
- Etapa 2 (opcional): el empleado con cuenta ve **solo su agenda** por una RPC con columnas limitadas, nunca por RLS sobre la tabla entera.

### 2.3 Por qué así
- No toca `owner_id`, `my_provider()` ni las políticas y funciones que dependen de ellos (105 líneas / 112 apariciones en `TODO_EN_UNO.sql`, §1.1).
- No cambia dinero: `charge_parts`, los montos y la cuenta que cobra quedan iguales, y `confirm_payment_core` no se redefine. Lo único nuevo del lado del cobro es que la cuenta ya no se da por sentada: sale de `charge_account_for` y queda en el turno (en F1, siempre la principal), para que D49 no obligue a tocar F1 (§19).
- La única invariante dura que cambia (la no superposición) sigue garantizada **declarativamente** por la base, con una sola constraint, y sigue saliendo como `exclusion_violation`, el error que ya atrapan `book_slot` y `confirm_payment_core`. No hace falta ningún advisory lock nuevo.

---

## 3. Alternativas posibles

| Id | Alternativa | Descripción |
|---|---|---|
| **A** | **8 profesionales independientes** | Un `providers` por empleado, cada uno con su cuenta dueña. |
| **B** | **Integrantes dentro del negocio** (recomendada) | `provider_staff` + `service_staff` + `staff_hours` + `bookings.staff_id`. Etapa 1 sin cuenta; etapa 2 con cuenta opcional y permisos limitados. |
| **C** | Integrantes con cuenta obligatoria desde el día 1 | Igual que B, pero cada empleado es un usuario con invitación, rol y panel propio desde el principio. |
| **D** | Negocio "padre" con profesionales "hijos" | `providers.parent_id`; cada empleado sería un `providers` hijo y el perfil público del padre los agrupa. |
| **E** | Capacidad por servicio (N cupos simultáneos, sin persona) | Se reemplaza el EXCLUDE por un control de cantidad: hasta N turnos superpuestos por negocio. |

### 3.1 A · 8 profesionales: por qué no
- `owner_id unique` (schema.sql:44) y `register_provider` → `already_registered` (turnos_duracion.sql:83) obligan a **8 cuentas de usuario distintas**. Mari tendría que entrar y salir de 8 cuentas.
- El DNI del dueño es único entre negocios (`provider_private_dni_unique`, mig/20261025194744_dni.sql:45). Con «Exigir DNI» (D26) harían falta 8 DNI.
- 8 slugs y 8 perfiles: el cliente ve 8 negocios, con reseñas, seguidores, sellos (`loyalty_cards` por `provider_id`) y caja repartidos.
- Mercado Pago: 8 OAuth, o la **misma cuenta de MP en 8 negocios**. Esto último está permitido (solo es único `(provider_id, mp_user_id)`, cobros.sql:33) y dispara el riesgo **R-W1**: un aviso del panel sin `?provider` se atribuye al primer negocio encontrado (supabase/functions/mp-webhook/index.ts:38-42), `confirm_payment_core` no encuentra el turno y **devuelve el pago como `unknown_booking`** (cuenta_suspendida.sql:441-443, :492-496).
  - Del lado de MP, si dos autorizaciones del mismo vendedor a la misma aplicación conviven al renovar (o si una invalida a la otra) **no figura en la doc oficial revisada** (https://www.mercadopago.com.ar/developers/es/reference/authentication/oauth/_oauth_token/post, consultada el 29/11/2026: solo dice que cada `refresh_token` «puede ser usado una vez y solo por el client_id con el que está asociado»). Queda como supuesto a confirmar en la prueba real con MP (F2 §18.8); refuerza que A no conviene.
- Los avisos irían a 8 cuentas, no a Mari. No resuelve el "panel central del dueño".

### 3.2 C · cuenta obligatoria desde el día 1
- Cumple todo el pedido, pero suma de entrada invitaciones (hoy no hay ninguna Edge Function que las haga; `src/main.js:126-136` acepta seis tipos de enlace de Auth, `signup|recovery|email|email_change|invite|magiclink`, pero no hay flujo de alta de empleados), D33 (`is_business_account` solo mira `owner_id`, mig/20261102150000_cuentas_separadas.sql:14-19), privacidad de datos de clientes, un panel nuevo y avisos por persona.
- Mari puede necesitar empleados que nunca entran a la app. Conviene que la cuenta sea **opcional**: es B en dos etapas.

### 3.3 D · padre e hijos
- Rompe `owner_id unique`, obliga a redefinir `my_provider()` (hoy `limit 1` sin `order by`), duplica configuración, caja y Mercado Pago por hijo y necesita un perfil agregado nuevo. Es más grande que B y deja abierto R-W1 si se comparte la cuenta de MP.

### 3.4 E · capacidad
- No cumple «el cliente ve quién lo hace» ni «agenda individual», ni horarios ni vacaciones por persona. Una constraint de exclusión no expresa "hasta N superposiciones": habría que hacerlo con triggers y locks. Se descarta.

---

## 4. Ventajas y desventajas

| Criterio | A · 8 profesionales | **B · integrantes (rec.)** | C · cuenta obligatoria | D · padre/hijos | E · capacidad |
|---|---|---|---|---|---|
| Cumple el flujo del cliente (servicio → quién → horario) | Parcial (8 perfiles) | **Sí** | Sí | Sí | No |
| Panel central del dueño | No | **Sí** | Sí | Parcial | Sí (sin personas) |
| Agenda, horario y vacaciones por persona | Sí | **Sí** | Sí | Sí | No |
| Permisos limitados para el empleado | No (cada uno es dueño, con permiso total) | Etapa 2 | Sí | Parcial | No |
| Cambios en la base | Ninguno | Medios (4 tablas, 2 columnas, 1 constraint, ~12 funciones) | Medios + auth + invitaciones | Altos (`owner_id`, `my_provider`) | Medios (triggers con lock) |
| Toca `my_provider()` u `owner_id` | No | **No** | No (con helpers nuevos) | Sí | No |
| Toca dinero o Mercado Pago | Sí (R-W1 si se comparte) | **No cambia montos ni cuenta** (deja prevista la cuenta que cobra, D50) | No | Sí | No |
| Compatibilidad con negocios actuales | Total | **Total (titular automático)** | Total | Media | Media |
| DNI y alta (D26) | 8 verificaciones | Una | Una | Una por hijo | Una |
| Reseñas, seguidores y sellos | Repartidos en 8 | Del negocio | Del negocio | Repartidos o agregados | Del negocio |
| Riesgo de seguridad | Bajo en la base, alto en lo operativo | Bajo | Medio | Medio-alto | Bajo |
| Esfuerzo | Nulo en código, alto en operación | Medio | Alto | Alto | Medio |

---

## 5. Cambios necesarios en la base de datos (PROPUESTA)

Va en migraciones nuevas, posteriores a la última (`20261112130000_avisos_solos.sql`), por ejemplo:
- `supabase/migrations/20261129120000_empleados.sql`: tablas, columnas, datos y la constraint;
- `supabase/migrations/20261129120100_empleados_turnero.sql`: turnero, bloqueos, ofertas, panel;
- `supabase/migrations/20261129120200_empleados_reserva.sql`: `book_slot`, aparte, para que su diff sea mínimo y legible.

Después, `npm run sql:build` y `npm run sql:check`. No se borra ningún dato.

### 5.0 Idempotencia: lo que obliga `TODO_EN_UNO.sql` corrido dos veces

`test_cobros.py:958-975` corre el archivo entero dos veces sobre una base con datos. En la segunda corrida **las migraciones viejas se vuelven a ejecutar antes que las nuevas**. Reglas:
1. `create table if not exists`, `add column if not exists`, `create index if not exists`.
2. **Cada `add constraint` dentro de un bloque `do $$ … if not exists (select 1 from pg_constraint where conname = …) … $$`**. Sin guarda, la segunda corrida da "already exists".
3. **No agregar parámetros a `slot_starts` ni a `slot_fits`.** En la segunda corrida, turnos_duracion.sql:18 y feriados_cerrados.sql:44 vuelven a crear `slot_starts` de 4 argumentos mientras existe la nueva; `slot_fits` es `language sql`, se valida al crearse (turnos_duracion.sql:42-45) y su llamada `slot_starts(pid, d, dur)` queda ambigua ("function … is not unique", lo reproduje con Postgres 16) y la corrida se corta. Se crean funciones **nuevas** (`staff_slot_starts`, `staff_slot_fits`) y las viejas conservan su firma.
4. Para las funciones `plpgsql` que sí cambian de firma (`book_slot`, `block_days`, `offer_slot`): `drop function if exists <firma vieja>` y `create or replace` con el parámetro nuevo **al final y con default**. En la segunda corrida las migraciones viejas recrean la firma vieja, pero la nueva migración la vuelve a borrar, y ninguna función `language sql` las llama (verificado), así que el estado final es el mismo. Una prueba lo comprueba (una sola sobrecarga de cada una, §15).
5. `provider_busy` cambia el tipo de retorno: `drop function if exists public.provider_busy(bigint, date, date)` + `create`, como ya hace functions.sql:171-172.
6. Los índices de `slot_offers` se reemplazan por otros con **nombre nuevo** y `drop index if exists` de los viejos (la segunda corrida recrea los viejos con `if not exists` y la migración nueva los vuelve a sacar).

### 5.1 Tablas nuevas

**`provider_staff`**
```sql
create table if not exists public.provider_staff (
  id          bigint generated always as identity primary key,
  provider_id bigint not null references public.providers(id) on delete cascade,
  name        text   not null check (char_length(btrim(name)) between 1 and 40),
  is_default  boolean not null default false,          -- el titular
  active      boolean not null default true,
  own_hours   boolean not null default false,          -- false: usa provider_hours
  sort        smallint not null default 0,
  user_id     uuid null references auth.users(id) on delete set null,   -- etapa 2; null en la etapa 1
  created_at  timestamptz not null default now(),
  removed_at  timestamptz null,
  unique (id, provider_id)                             -- para las claves foráneas compuestas (mismo negocio)
);
create unique index if not exists provider_staff_default on public.provider_staff (provider_id) where is_default;
create unique index if not exists provider_staff_name on public.provider_staff (provider_id, lower(btrim(name))) where active;
create unique index if not exists provider_staff_user on public.provider_staff (user_id) where user_id is not null;   -- etapa 2 (F1-DA-12)
create index if not exists provider_staff_provider on public.provider_staff (provider_id, active, sort);
```
- Nombre único entre activos: F1-DA-22. Si se mantiene, `staff_save` y `staff_set_active` (al reactivar) lo verifican antes y dan `name_taken`, nunca un `unique_violation` crudo.
- La foto del integrante queda fuera de la Etapa 1 (F1-DA-10).

**`service_staff`**: quién hace cada servicio.
```sql
create unique index if not exists services_id_provider on public.services (id, provider_id);   -- para la FK compuesta
create table if not exists public.service_staff (
  service_id  bigint not null,
  staff_id    bigint not null,
  provider_id bigint not null references public.providers(id) on delete cascade,
  primary key (service_id, staff_id),
  foreign key (service_id, provider_id) references public.services(id, provider_id) on delete cascade,
  foreign key (staff_id, provider_id) references public.provider_staff(id, provider_id) on delete cascade
);
create index if not exists service_staff_staff on public.service_staff (staff_id);
```
- Las dos claves foráneas compuestas garantizan, sin trigger, que servicio e integrante son del mismo negocio. Se escribe solo por RPC, que pone `provider_id`.

**`staff_hours`**: horario propio, solo si `own_hours`.
```sql
create table if not exists public.staff_hours (
  staff_id bigint   not null references public.provider_staff(id) on delete cascade,
  dow      smallint not null check (dow between 0 and 6),
  shift    smallint not null check (shift in (1,2)),
  opens    time not null,
  closes   time not null,
  check (closes > opens),
  primary key (staff_id, dow, shift)
);
```
- Semántica: con `own_hours = false` las filas no se usan (vale `provider_hours`). Con `own_hours = true`, un día sin filas es un día que no trabaja.

**`booking_staff_log`**: registro de reasignaciones. Hoy ninguna tabla guarda "quién cambió un turno".
```sql
create table if not exists public.booking_staff_log (
  id bigint generated always as identity primary key,
  booking_id bigint not null references public.bookings(id) on delete cascade,
  from_staff bigint references public.provider_staff(id),
  to_staff   bigint not null references public.provider_staff(id),
  by_user    uuid references auth.users(id) on delete set null,
  at         timestamptz not null default now()
);
```

### 5.2 Columnas nuevas en tablas existentes
- `bookings.staff_id bigint null`, con clave foránea compuesta `foreign key (staff_id, provider_id) references provider_staff(id, provider_id)` **con la acción por defecto (NO ACTION)**, que se verifica al final de la sentencia. En una prueba local con Postgres 16 el borrado en cascada de un negocio pasó también con RESTRICT, pero NO ACTION no depende del orden de las cascadas y alcanza para lo que se busca (los integrantes no se borran). Así no hay riesgo para `delete from public.providers` de tools/produccion/limpieza-2-borrar.sql:136. Índice `bookings_staff_time (staff_id, starts_at) where staff_id is not null`. Con MATCH SIMPLE (el default), un bloqueo del local con `staff_id null` no se controla, que es lo buscado.
- `slot_offers.staff_id bigint null`, con la misma FK compuesta contra `(id, provider_id)`. `null` = negocio de un solo integrante.
- **`bookings.charge_account_id bigint null references public.mp_accounts(id)`** (D50, PROPUESTA): la cuenta de Mercado Pago que cobra la seña de ese turno; **null = la principal** (hoy, la cuenta `active` del negocio, `mp_accounts_one_active`, cobros.sql:36). Es la misma columna que define F2 §5.2 (funcionalidad-multiples-mercado-pago.md:507), solo que la crea F1 (`add column if not exists`, así la etapa de D49 no la vuelve a crear):
  - la escribe **solo** el núcleo de la reserva con lo que devuelve `charge_account_for` (§8.2), en el mismo INSERT del turno. No entra en el grant de insert por columna de `authenticated` (security.sql:133-134) ni hay grant de update: un turno a mano o un bloqueo quedan con null;
  - **no depende de `staff_id`**: es una columna aparte a propósito (§2.2, «Cuenta que cobra»);
  - que la cuenta sea del mismo negocio lo garantiza su único escritor (`charge_account_for` solo devuelve cuentas del negocio) y lo vuelve a mirar `checkout_open`, que ya busca la cuenta con `provider_id = pid` (avisos_mp.sql:88);
  - `payments.mp_account_id` (cobros.sql:81) sigue siendo **la cuenta que efectivamente cobró**, la que usan las devoluciones y consultas; `charge_account_id` es la que **tiene que** cobrar, fijada antes de pagar;
  - la FK es simple, con la acción por defecto, como la de F2; las filas de `mp_accounts` no se borran (se marcan `purged`), y el borrado en cascada de un negocio borra turnos y cuentas en la misma sentencia (NO ACTION se verifica al final de la sentencia, como en `staff_id`).
- Nada en `services` (salvo el índice único `(id, provider_id)`), `provider_hours` ni `provider_settings`.

### 5.3 Datos existentes (en la misma migración, en este orden)
1. Crear el titular de **todos** los negocios, también los borrados (sus turnos pasados quedan, borrar_profesional.sql:50-54, y sin titular `bookings_staff_required` no valida):
   ```sql
   insert into public.provider_staff (provider_id, name, is_default, active)
   select p.id, left(p.name, 40), true, p.status <> 'deleted' from public.providers p
   where not exists (select 1 from public.provider_staff s where s.provider_id = p.id and s.is_default);
   ```
   Si `providers.name` pudiera quedar vacío tras `btrim`, usar `coalesce(nullif(left(btrim(p.name), 40), ''), 'Titular')` para no romper el check. El nombre del titular no se ve mientras haya un solo integrante; el dueño lo cambia desde el panel.
2. Asignar todos los servicios al titular: `insert into service_staff (service_id, staff_id, provider_id) select … on conflict do nothing`.
3. Completar `bookings.staff_id = titular` donde `source in ('app','manual') and staff_id is null`.
   - Los triggers de `bookings` que corren en UPDATE son todos `update of <columnas>` sin `staff_id`: `bookings_bi` (triggers.sql:177), `bookings_unhide` (eliminar_bloquear.sql:102), `bookings_provider_notice` (reservas_al_profesional.sql:55), `bookings_rest_guard`/`_log` (mig/20261110220000_caja_7_dias.sql:126, :147), `bookings_activity` y `bookings_push` (de status). **Ninguno se dispara**: no salen avisos ni cambia la caja.
   - El trigger nuevo de 5.4 se crea **después** de este paso.
4. Los `block` existentes quedan con `staff_id null`: de todo el local, que es lo que significan hoy. Todos los turnos existentes (también los `hold` abiertos al desplegar) quedan con `charge_account_id` null: cobran con la principal, la misma cuenta que los habría cobrado antes de la migración. No hay backfill.
5. Trigger `providers_default_staff` (after insert on providers): crea el titular de cada negocio nuevo. Así no se redefine `register_provider`.
6. Trigger `services_default_staff` (after insert on services): asigna el servicio nuevo a los integrantes activos del negocio. Con uno solo es lo de hoy y `saveProfile` (inserts directos, m-perfil.js:82) sigue andando sin cambios; con equipo, la propuesta es asignarlo **a todos** los activos y que el dueño lo achique en el mismo editor (F1-DA-23). Así nunca queda un servicio activo sin nadie por el camino del editor.

### 5.4 No superposición: el reemplazo de `bookings_no_overlap`

**Una sola constraint**, con un "carril" por integrante y un carril que abarca a todos para los bloqueos del local:
```sql
alter table public.bookings drop constraint if exists bookings_no_overlap;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'bookings_no_overlap_lane') then
    alter table public.bookings add constraint bookings_no_overlap_lane exclude using gist (
      provider_id with =,
      (case when staff_id is null then '(,)'::int8range else int8range(staff_id, staff_id, '[]') end) with &&,
      during with &&)
    where (status in ('hold','confirmed','done'));
  end if;
  if not exists (select 1 from pg_constraint where conname = 'bookings_staff_required') then
    alter table public.bookings add constraint bookings_staff_required check (source = 'block' or staff_id is not null);
  end if;
end $$;
```
- Dos turnos del mismo integrante: carriles iguales → choque. De integrantes distintos: carriles disjuntos → no chocan. Un bloqueo del local (`'(,)'`, rango sin límites) se pisa con cualquier carril. Dos bloqueos del local chocan entre sí, como hoy. Lo probé con Postgres 16 y `btree_gist` (ya instalado: lo usa la constraint vieja).
- El error sigue siendo `exclusion_violation`: **`book_slot` (comision_total.sql:122-125) y `confirm_payment_core` (cuenta_suspendida.sql:475-478) siguen funcionando sin cambiar su manejo de errores.**
- Sin advisory locks ni triggers para el cruce: la exclusión la resuelve el índice, también con transacciones concurrentes (la segunda espera a la primera y falla si choca). Esto evita el bloqueo mutuo posible entre `block_days` y `confirm_payment_core` que tendría un lock tomado a mitad de transacción, y no serializa todas las reservas del negocio.
- La expresión va escrita en la constraint (no en una función), para que ningún `create or replace` futuro cambie el índice por debajo.
- Los datos existentes no se pisaban por negocio, así que menos por integrante: la constraint nueva se crea sin conflicto. `bookings_staff_required` valida al crearse; por el paso 5.3.1 (titular también para los borrados) no queda ninguna fila `app`/`manual` sin integrante.
- Se pierde la protección de la constraint vieja **durante** la migración solo si se corre en partes: drop y add van en la misma transacción.

**Trigger `bookings_staff_guard`** (PROPUESTA, uno solo, `before insert or update of status, staff_id`): completa y valida, en este orden y en la misma función, así no depende del orden alfabético de los triggers (Postgres los ejecuta por nombre) ni lee `new.during`:
1. Completar: si `source in ('app','manual')` y `staff_id is null`, pone el único integrante activo del negocio; si hay más de uno, `raise exception 'staff_required'`. Así una app vieja sigue agendando a mano en negocios de una persona.
2. Integrante inactivo: **solo** si es un compromiso nuevo, o sea un INSERT con estado vivo, un UPDATE que pasa de `hold`/`expired` a `confirmed`, o un cambio de `staff_id` en un turno vivo. Lee el integrante con `select active … for share` (la FK solo toma `for key share`, que no choca con el UPDATE de `active`; `staff_set_active` toma `for update`, así la baja y una reserva simultánea se ordenan sin bloqueo mutuo). Si está inactivo: `raise exception 'staff_unavailable' using errcode = 'exclusion_violation'`. Así `confirm_payment_core` devuelve el pago tardío como `slot_taken` sin redefinirse (F1-DA-9), y **«Deshacer asistió»** (`undo_attendance`, `done → confirmed`, mig/20261110230000_deshacer_asistio.sql:114) **no** se frena por un integrante desactivado.
3. Que el integrante sea del mismo negocio ya lo garantiza la FK compuesta (§5.2).

### 5.5 RLS y grants de las tablas nuevas
Las **cuatro** tablas: `enable row level security`, `revoke all … from public, anon, authenticated` y grants explícitos (H32).

| Tabla | Lectura | Escritura |
|---|---|---|
| `provider_staff` | `grant select (id, provider_id, name, is_default, active, own_hours, sort)` a `authenticated`, con política `provider_id = my_provider() or is_admin()`. **Sin grant a anon**: el público lee los integrantes solo por `get_provider` (security definer). **`user_id` sin grant**: en la Etapa 2 el dueño ve si un integrante está vinculado por una RPC (`my_staff_links()`) | Solo por RPC |
| `service_staff` | `grant select` a `authenticated`, dueño o admin | Solo por RPC |
| `staff_hours` | `grant select` a `authenticated`, dueño o admin | Solo por RPC |
| `booking_staff_log` | `grant select` a `authenticated`, dueño o admin | Solo por RPC |

- `grant select` a `service_role` en las cuatro, por si una Edge Function las lee (hoy ninguna; evita el error de H32).
- `bookings`: sumar `staff_id` al grant de insert por columna de `authenticated` (security.sql:133-134), para el turno manual desde la app. La política `bookings_manual` no cambia: la FK compuesta impide un integrante de otro negocio y el trigger completa el titular si falta.

### 5.6 Índices y rendimiento
- `bookings_staff_time (staff_id, starts_at)` para el turnero por integrante. El índice GiST de la constraint nueva reemplaza al viejo.
- `next_free_slot` hoy corre `slot_starts` hasta 31 días por tarjeta del listado. Con 8 integrantes son hasta 8 × 31 recorridos. **Propuesta:** recorrer por día y cortar en el primer integrante con hueco; con un solo integrante, el costo es el de hoy. Medirlo con `pruebas/test_load.py` reparado (§15).

---

## 6. Nuevas entidades y relaciones ("nuevos modelos")

```
providers 1 ──< provider_staff >──┐
    │                │            │ (etapa 2) 0..1 auth.users
    │                ├──< staff_hours        (solo se usan si own_hours; si no, provider_hours)
    │                ├──< service_staff >── services
    │                ├──< slot_offers.staff_id
    │                └──< bookings.staff_id  (null solo en bloqueos de todo el local)
    └──< bookings ──< booking_staff_log
```
- **`provider_staff`**: integrante de la agenda de un negocio. Tiene servicios (`service_staff`), horario propio opcional (`own_hours` + `staff_hours`) y turnos (`bookings.staff_id`). En la Etapa 2 puede estar vinculado a una cuenta (`user_id`).
- **`service_staff`**: relación N:M servicio ↔ integrante, siempre dentro del mismo negocio (FK compuestas).
- **`staff_hours`**: hasta 2 franjas por día y por integrante.
- **`booking_staff_log`**: historial de cambios de integrante de un turno.

---

## 7. Entidades existentes que se modifican

| Entidad | Cambio | Compatibilidad |
|---|---|---|
| `bookings` | `+ staff_id` (FK compuesta, NO ACTION); constraint `bookings_no_overlap_lane` reemplaza a `bookings_no_overlap`; check `bookings_staff_required`; trigger `bookings_staff_guard` | Los turnos existentes pasan al titular. Los bloqueos siguen siendo de todo el local |
| `slot_offers` | `+ staff_id`; los índices únicos (seguidores.sql:31-32) se reemplazan por `slot_offers_once_staff (provider_id, coalesce(staff_id,0), starts_at) where target_user is null` y `slot_offers_once_user_staff (provider_id, coalesce(staff_id,0), starts_at, target_user) where target_user is not null` | Las ofertas existentes quedan con `staff_id null` |
| `services` | Índice único `(id, provider_id)` y trigger `services_default_staff` | `saveProfile` sigue igual |
| `providers` | Trigger `providers_default_staff` | Ninguna columna cambia |
| `provider_hours` | Ningún cambio de esquema: "el horario del negocio, y el de los integrantes sin horario propio" | — |
| `provider_settings` | Ninguno. `notice_min`, `ahead_days`, `online` y `cash_ok` siguen siendo del negocio | — |
| `provider_holidays` / `holidays` | Ninguno (feriados del negocio, F1-DA-21) | — |
| `walkins`, `cash_closings`, `expenses` | Ninguno en la Etapa 1 (F1-DA-14) | — |
| `reviews`, `follows`, `loyalty_*`, `client_blocks`, `provider_clients` | Ninguno: siguen siendo del negocio | — |
| `bookings` (cobro) | `+ charge_account_id` (FK a `mp_accounts`, null = la principal; D50, §5.2) | Todos los turnos existentes quedan en null = la principal, como cobran hoy |
| `mp_accounts` | Ninguno en F1. La cuenta que cobra está en el turno, no en el integrante: F1 no le agrega `staff_id`. Lo que suma D49 (cuentas secundarias), en §19 | — |

---

## 8. Funciones SQL (RPC) y Edge Functions ("servicios y controladores")

Todas las funciones nuevas o redefinidas son `security definer set search_path = public`, con `revoke` y `grant execute` explícitos, y "hoy" en la zona del negocio (`provider_tz`, como `block_days`, functions.sql:857). Reglas de firma: §5.0.

### 8.1 Turnero (base)

| Función | Cambio (PROPUESTA) |
|---|---|
| `staff_hours_of(p_staff, p_dow)` (nueva, interna) | Franjas del integrante: `staff_hours` si `own_hours`, si no `provider_hours` de su negocio. Sin grant a anon |
| `staff_slot_starts(pid, p_staff, p_day, p_dur, p_ignore default null)` (nueva) | La cuenta de `slot_starts` con: `holiday_closed` (igual); día cerrado si hay un `🏖️` del local ese día o uno del integrante (regla de §2.2, como turnero.js:173-179); franjas de `staff_hours_of`; choque contra `bookings` vivos con `staff_id = p_staff or (provider_id = pid and staff_id is null)`. Grant solo a `service_role` |
| `staff_slot_fits(pid, p_staff, local_start, dur)` (nueva, `plpgsql` o `sql`) | `exists` sobre `staff_slot_starts` |
| `slot_starts` / `slot_fits` | **Misma firma.** El cuerpo pasa a llamar a `staff_slot_starts` con el titular, así un negocio de una persona da lo mismo que hoy. Nada nuevo las llama; quedan por compatibilidad (e2e.js:211 las usa) |
| `staff_candidates(pid, p_service, local_start, dur)` (nueva, interna) | Para «Cualquiera»: los integrantes activos que hacen el servicio y tienen ese comienzo en su secuencia, **ordenados** por la regla de F1-DA-4 |
| `next_free_slot(pid, dur)` (vigente: eliminar_bloquear.sql:151-166) | Por día, el mínimo entre los integrantes activos que hacen algún servicio activo. Se mantienen el bloqueado (D45), `online` y `provider_can_charge` |
| `provider_busy(pid, from, to)` | Suma la columna `staff_id` (drop + create, §5.0). Sigue sin datos del cliente. Un cliente viejo ignora la columna |
| `get_provider(pid)` (vigente: eliminar_bloquear.sql:123-147) | Suma `'staff'`: integrantes activos `{id, name, sort, services:[ids], own_hours, hours:[…]}`. Si el cliente está bloqueado (D45), `hours: []` como hoy. Un servicio activo sin integrante activo no se ofrece (no aparece en ningún `services` de `staff`) |
| `provider_closed_days`, `happy_disc` | Sin cambios (por negocio) |

### 8.2 Reserva

**`book_slot(…, p_staff bigint default null)`**: redefinición de la vigente (comision_total.sql:29-145), quinta versión. `drop function if exists public.book_slot(bigint, timestamptz, int, int, text, bigint[], jsonb)` y recrear con 8 parámetros, con los grants de functions.sql:1137 y cobros.sql:944 sobre la firma nueva.
- Con `p_staff`: tiene que ser activo, del negocio y estar en `service_staff` del servicio; si no, `staff_not_available`.
- Sin `p_staff`: si el servicio tiene un solo integrante activo, ese; si tiene varios, «Cualquiera»: para el **primer** turno recorre `staff_candidates(...)` en orden y prueba el INSERT con un subbloque por candidato; si da `exclusion_violation`, pasa al siguiente; si se terminan, `slot_taken`. Así dos «Cualquiera» simultáneos no terminan en `slot_taken` mientras haya otro integrante libre.
- Si el servicio no tiene ningún integrante activo: `staff_not_available`.
- Resto de la serie: `staff_slot_fits(p.id, v_staff, lt, dur)` con el mismo integrante y el mismo manejo de `skipped` de hoy.
- El INSERT agrega `staff_id = v_staff` y `charge_account_id = v_acct` (abajo).
- **Cuenta que cobra (D50, PROPUESTA).** Antes del INSERT del primer turno, el núcleo de la reserva (este `book_slot`, o `book_slot_core` si se adopta IMP I-1) resuelve la cuenta con **una sola función**:
  - `charge_account_for(p_provider bigint, p_service bigint, p_pick bigint, p_staff bigint, p_starts timestamptz, p_ends timestamptz, p_ignore bigint default null) returns bigint` (nueva, interna: sin grant a anon ni authenticated, la llaman otras funciones `security definer`; **la misma firma que usa F2 §2.2**). `p_pick` es lo que eligió el cliente (un integrante, o null = «Cualquiera»), `p_staff` el integrante que va a atender (el elegido, o el candidato que está probando «Cualquiera»), `p_starts`/`p_ends` el turno, `p_service` el servicio y `p_ignore` el turno que se está creando (para no contarlo): con eso D49 puede saber si la principal está libre para ese turno (`staff_slot_fits`). Devuelve el **id concreto** de la cuenta que cobra, y el núcleo lo guarda en `bookings.charge_account_id` (F2 §2.2). Los turnos de antes de F1 quedan con null, que se lee como «la cuenta que estaba activa».
  - **En F1 devuelve siempre la cuenta principal (la activa del negocio).** Recibe los datos que va a necesitar D49 (servicio, lo que eligió el cliente, integrante y horario), así la regla de D49 se agrega con `create or replace` de la misma firma y ni `book_slot` ni las Edge Functions vuelven a cambiar (§19).
  - Con «Cualquiera», se resuelve **para el candidato que se prueba**, dentro de su subbloque, porque la cuenta puede depender de a quién se asigna (D49).
  - Se resuelve **una vez, con el primer turno**, y la serie entera queda con la misma cuenta: un cobro es de una sola cuenta (D49). En F1 da igual (siempre la principal); con D49, el caso de una serie con «Cualquiera» en la que la principal está libre unas semanas y otras no queda para la etapa de D49 (§19).
  - El costo de Mercado Pago (`v_mpct`) sale del plazo **de la cuenta resuelta**. En F1 es el de hoy, `mp_term_pct(st.payout_term)` (comision_total.sql:82), porque la cuenta es siempre la principal; dónde se guarda el plazo de una secundaria lo define la etapa de D49. «¿Puede cobrar?» (`provider_can_charge`, comision_total.sql:130) mira la misma cuenta; en F1, lo de hoy.
- **No cambian los montos**: `happy_disc`, `charge_parts`, seña, comisión y premio siguen como están; la cuenta y el plazo son los de hoy, solo que salen de `charge_account_for`. Se copia la versión vigente y se cambian solo esas líneas (migración aparte).

**Turno manual y bloqueo de franja** (INSERT directo desde `addBooking`, m-panel.js:39-58)
- La app manda `staff_id`; si no lo manda, el trigger `bookings_staff_guard` completa el único integrante o da `staff_required` (§5.4).
- Los turnos a mano no tienen `service_id` hoy: con integrante explícito, la base no valida que "haga el servicio" (como hoy no valida el servicio). Si se quiere una RPC `add_manual_booking(...)` que valide horario, servicio y feriado: F1-DA-15.

### 8.3 Panel del dueño (nuevas, con `my_provider()`)

| Función | Qué hace |
|---|---|
| `staff_save(p_id bigint, p_name text, p_sort int, p_services bigint[])` | Alta o edición de un integrante y sus servicios en **una** transacción. `p_id null` = alta. Limpia el nombre de `<>` y controles (como `block_days`, functions.sql:861). Errores: `bad_name`, `name_taken`, `bad_service`, `too_many_staff` (F1-DA-3), `service_without_staff` (si deja un servicio activo sin nadie). Devuelve los turnos futuros de servicios que se le sacaron (F1-DA-19) |
| `staff_hours_save(p_staff, p_own boolean, p_hours jsonb)` | Reemplaza el horario de forma **atómica** (a diferencia de m-panel.js:212-218). Valida dow, shift, `closes > opens` y que las franjas no se pisen. **No cancela turnos**: devuelve los futuros que quedan fuera del horario nuevo |
| `staff_set_active(p_staff, p_active)` | `select … for update` del integrante. Desactivar: no con turnos futuros `hold`/`confirmed` (`staff_has_bookings`, con la lista); no si es el último activo (`last_staff`); no si deja un servicio activo sin nadie (`service_without_staff`). Si el titular se puede desactivar: F1-DA-18. Reactivar: verifica el nombre (`name_taken`) y el tope |
| `booking_reassign(p_booking, p_staff)` | Turnos `hold`/`confirmed` futuros del negocio, `source in ('app','manual')`. El destino: distinto del actual, activo y, si el turno tiene `service_id`, que haga el servicio (los manuales sin servicio: cualquier integrante activo). `update bookings set staff_id` (la constraint frena el choque → `slot_taken`) y fila en `booking_staff_log`. **No toca** precio, seña ni pago. Si debe respetar la secuencia D31 del destino: F1-DA-7 |
| `service_staff_set(p_service, p_staff bigint[])` | Desde el editor de servicios. Al menos uno si el servicio está activo (`service_without_staff`). Devuelve los turnos futuros de integrantes que dejan de hacerlo (F1-DA-19) |
| `block_days(p_from, p_to, p_reason, p_staff bigint default null)` | `null` = todo el local, **igual que hoy** (D09), con dos ajustes: el rango del bloqueo es el mínimo/máximo de las franjas del negocio y de los integrantes activos con horario propio, y el día se saltea solo si nadie trabaja. Con integrante: sus franjas (`staff_hours_of`) y **filtrado por `staff_id`** en el `exists` del `🏖️` (:865-866), en el recorrido de turnos (:870-873) y en el `delete` de bloqueos (:886-887); los de todo el local se filtran por `staff_id is null`, así no se pisan los bloqueos de unos y otros. Turnos de ese integrante en esos días: según F1-DA-6 (propuesta: `staff_has_bookings` con la lista, los `hold` vencen como hoy). Drop de la firma de 3 parámetros (§5.0) |
| `offer_slot(p_starts, p_ends, p_user default null, p_staff default null)` | Con equipo exige integrante (`staff_required`); con uno solo, ese. `offer_taken` mira el carril del integrante (sus turnos y los bloqueos del local), `offer_repeated` mira también `staff_id`. Guarda `slot_offers.staff_id`. Se mantiene su lock `tt-offer` (mensajes_seguridad.sql:48), que es de las ofertas, no de la agenda |
| `my_messages` (vigente: seguidores.sql:272) | El `slot` de una oferta suma `staff` (id y nombre) para que «Reservar» llegue con el integrante elegido |
| `provider_occupancy` (functions.sql:603-614) | Según F1-DA-24: por integrante (devuelve `staff_id`) o normalizada por la cantidad de integrantes activos |

Sin cambios: `cancel_by_provider` (cobro_d30.sql:315-350), `mark_booking`, `undo_attendance`, `set_rest_*`, `cancel_by_client`, `confirm_payment_core`, `refund_request`, `expire_holds` y los crons.

### 8.4 Lectura para el cliente
- `my_bookings` (vigente: eliminar_bloquear.sql:205): sumar `staff_id` y `staff_name`: el nombre para «Corte con Lucía» en Mis turnos y en el detalle; el id para que `myHoldAt` reconozca el hold propio por integrante (§10.1).
- `notify_booking` / `message_templates`: un comodín `{profesional}` opcional (F1-DA-8). Si no se agrega, los textos no cambian.

### 8.5 Avisos
- Etapa 1, sin cambios: todo al dueño (`bookings_push`, `bookings_provider_notice`). Opcional: el nombre del integrante en el cuerpo del aviso al dueño (`booking_who`, reservas_al_profesional.sql:28-31).
- Etapa 2 (F1-DA-13): `bookings_push` encolaría también a `provider_staff.user_id`; `provider_notices` no tiene destinatario por persona (`unique (provider_id, kind, ref)`, cobros.sql:205-214), así que haría falta una columna de destinatario o usar solo push para el empleado.

### 8.6 Etapa 2 · empleado con cuenta (PROPUESTA, separada)
- Helper `my_staff()` → el id del puesto activo de `auth.uid()`. **`my_provider()` y `owns_provider()` no se tocan.**
- `staff_agenda(p_from, p_to)` → solo sus turnos, con columnas acotadas (F1-DA-11).
- `staff_mark(p_booking, p_status)`, si se le permite marcar «Asistió»/«No vino» (hoy `mark_booking` exige `owns_provider` y toca caja y sellos; F1-DA-11).
- `my_staff_links()` para que el dueño vea qué integrantes están vinculados sin dar grant sobre `user_id`.
- Vinculación: Edge Function nueva `staff-invite` que usa `caller()` (supabase/functions/_shared/util.ts:116-180), verifica que quien llama sea el dueño (`providers.owner_id = user.id`, como mp-oauth/index.ts:23) y emite un **código de un solo uso** guardado como sha256 (como `mp_checkouts.token_hash`, mig/20261031120000_avisos_mp.sql:52), con vencimiento; el empleado lo canjea con sesión en `staff_claim(p_code)`. Ver F1-DA-12.
- D33: `is_business_account` solo mira `owner_id` (cuentas_separadas.sql:14-19): la cuenta de un empleado sigue siendo "cliente". F1-DA-12.

### 8.7 Edge Functions
- Etapa 1: **`mp-create-preference` toma la cuenta del turno** (D50, PROPUESTA). Hoy usa siempre la activa del negocio (`activeAccount(db, pid)`, index.ts:35). Con F1 lee `charge_account_id` junto con los montos de los turnos (index.ts:18-19): todos los turnos del cobro tienen que tener la misma (si no, `bad_request`, como hoy con dos negocios distintos); null → la activa del negocio, exactamente lo de hoy; un id → esa cuenta (`accountById`, _shared/util.ts:214), que tiene que ser del negocio y estar activa (si no, `provider_mp_not_connected`). `checkout_open` hace la misma comprobación contra `p_account` (`bad_checkout`). En F1 todos los turnos traen null: **cobra la misma cuenta que hoy**. Si cuando se programe F1 ya existe `_shared/preferencia.ts` (PROPUESTA de F3 §8.3 que adopta F2, funcionalidad-multiples-mercado-pago.md:596), el cambio va ahí. `mp-webhook`, `mp-reconcile` y `mp-refunds` no cambian: siguen con la cuenta del aviso y la de `payments.mp_account_id`, y no dependen del integrante.
- `email-send` y `push-send`: sin cambios, salvo textos si se agrega `{profesional}` (los arma el SQL).
- Etapa 2: `staff-invite` (nueva).

---

## 9. Controladores afectados (equivalencia)

En TuTiempo los "controladores" son las RPC de §8 y las Edge Functions.
- **Se crean:** `staff_hours_of`, `staff_slot_starts`, `staff_slot_fits`, `staff_candidates`, `charge_account_for` (en F1 devuelve siempre la cuenta principal, D50; firma de F2 §2.2), `staff_save`, `staff_hours_save`, `staff_set_active`, `booking_reassign`, `service_staff_set`, los triggers `providers_default_staff`, `services_default_staff` y `bookings_staff_guard`; en la Etapa 2, `my_staff`, `my_staff_links`, `staff_agenda`, `staff_claim`, opcionalmente `staff_mark` y la Edge Function `staff-invite`.
- **Se redefinen (misma firma):** `slot_starts`, `slot_fits` (envoltorio del titular), `next_free_slot`, `get_provider`, `my_bookings`, `my_messages`, `provider_occupancy`.
- **Se redefinen (firma nueva, drop de la vieja):** `book_slot`, `block_days`, `offer_slot`, `provider_busy` (retorno).
- **Se ajustan para leer la cuenta del turno (D50, sin cambio de comportamiento en F1):** `checkout_open` (misma firma) y la Edge Function `mp-create-preference` (§8.7).
- **Opcionales:** `notify_booking` y `booking_who`.
- **No se tocan:** `confirm_payment_core`, `cancel_by_provider`, `cancel_by_client`, `mark_booking`, `undo_attendance`, `register_provider`, `my_provider`, `owns_provider` y las demás Edge Functions de Mercado Pago (`mp-webhook`, `mp-reconcile`, `mp-refunds`, `mp-oauth`).

---

## 10. Pantallas y acciones del frontend ("componentes")

Regla de la arquitectura (CLAUDE.md): cada función nueva lleva vista + `data-act` + `registerClick`/`registerSubmit` + `api.m.*` en vivo y en la demo. Las piezas del panel van en la parte `panel` (src/partes/panel.js) y lo compartido en `src/lib/`.

### 10.1 Datos (`src/api`, `src/store.js`, `src/lib`)
- `src/api/live/lectura.js` (`loadProvider`, :76-179): leer `staff` de `get_provider` en `store.STAFF[pid]`, y `staff_id` de `provider_busy` en cada ocupado de `store.BOOK` (`staff`).
- `src/api/mapeo.js:15-29`: los integrantes de cada servicio en `meta.staff = [ids]`, sin agregar un índice nuevo a la tupla.
- `src/api/live/panel.js`: `bookingsQuery` (:31-42) y `bookingFromDb` (:49-84) suman `staff_id` (con eso, `refreshAgenda`, :119-129, ya detecta una reasignación hecha desde otro dispositivo, porque compara el JSON de cada turno); `loadMine` carga `provider_staff`, `service_staff` y `staff_hours` del negocio.
- `src/api/live/admin.js` (`book`, :167-227): manda `p_staff` (o null para «Cualquiera») y muestra el integrante que devolvió la base.
- `src/api/live/admin.js` (`myHoldAt`, :229-240): hoy busca el hold propio solo por negocio, día y hora (`item.status === "hold" && item.pid == pid && item.date === date && item.time === time`, :231) y `book` lo usa antes de reservar con un cobro guardado (:175-181) y después de un `slot_taken`/`slot_not_available` (:197-205). Con equipo, un cliente con un hold con Lucía que pide a Mara a la misma hora **pagaría el de Lucía**. **PROPUESTA:** `myHoldAt(pid, date, time, staff)` reusa el hold solo si `staff` (lo que eligió el cliente, `S.staffPick`) es igual al `staff` del hold, o si eligió «Cualquiera» y el integrante del hold hace el servicio (`meta.staff`). La comparación va como función pura en `src/lib/equipo.js`. Necesita `staff_id` en `my_bookings` (§8.4) y en el mapeo de `myBookings` (src/api/live/cuenta.js:121-178, `staff: row.staff_id`). Con un solo integrante el resultado es el de hoy. Aparte, y desde antes de F1: tampoco compara el servicio.
- `src/api/live/m-panel.js`: `addBooking` (:39-58) manda `staff_id`; nuevos `staffSave`, `staffHoursSave`, `staffSetActive`, `bookingReassign`, `serviceStaffSet`; `blockDays` con integrante (hoy en m-cliente.js:144-151).
- `src/lib/turnero.js`:
  - `cfg(pid)` (:83) más un `staffCfg(pid, staffId)` que usa las franjas propias si `own_hours`;
  - `isDayBlock` / `busy` (:119-123): con integrante, sus turnos más lo de `staff` null; el día cerrado solo con un `🏖️` del local o de ese integrante;
  - `slotsFor(...)` (:155-235): `staffId` como **último** argumento (o un objeto de opciones), sin cambiar la cuenta D31;
  - `nextFree`/`freeCount` (:236-251): con «Cualquiera», la unión.
  - La unión de horarios y lo que es cuenta pura van a un módulo nuevo `src/lib/equipo.js`.
- `src/lib/pendiente.js:17-45`: `reservar` acepta `staff` (id con la regex de ids, como `pid`, :27); hoy `svc` viaja como texto (:33-36), no como id. `src/actions/pendiente.js:44-50` lo pasa.
- Direcciones: `src/router/direcciones.js:82-93` (`checkoutT`, `/reservar`) y `src/router/pantallas.js:147-173`: parámetro `con=<id>` en `/<slug>/reservar?servicio=&dia=&hora=&con=` y en `/<slug>?servicio=&con=`. Es un query param: no hace falta reservar slugs. Si el integrante no existe o no hace el servicio, se ignora. Por el orden de D50 (servicio → quién → agenda), `con=` sin `servicio=` no saltea la elección del servicio: queda guardado y se aplica cuando el cliente elige un servicio que esa persona hace; si elige otro, ve «¿Con quién?» sin preselección.
- `src/lib/errores.js`: códigos nuevos `staff_not_available`, `staff_required`, `staff_unavailable`, `staff_has_bookings`, `last_staff`, `service_without_staff`, `name_taken`, `too_many_staff`. `errMsg` busca por substring (:118-130): ordenar para que `staff_required` no lo capture otra clave y viceversa.
- Campanita: `msgAction` (src/ui/campanita.js:29-35) pasa `data-staff` en «Reservar» de una oferta y `offerBook` (src/actions/cliente.js:252-258) lo pone en `S.staffPick`, con la misma regla que `con=`: vale una vez elegido un servicio que esa persona hace (D50).
- Estado (IMP I-6): `S.staffPick` es el integrante que elige el cliente al reservar (id, o `null` = «Cualquiera»); `S.staffMe` es el empleado con sesión de la Etapa 2 (§10.3). Son dos claves distintas en `src/state.js` para que una no pise a la otra.
- Demo (`src/demo/`): sembrar un negocio con 3 o 4 integrantes ("Mari"), servicios repartidos y un horario propio; las acciones en vivo con su equivalente detrás de `if (!LIVE)` (por ejemplo `fTurno` en src/actions/reserva.js:276-386). Sin esto, `crawl`, `ancho` y `audit_clicks` no ven las pantallas nuevas.

### 10.2 Vistas y acciones

| Pantalla | Archivo | Cambio |
|---|---|---|
| Perfil público, paso 1 | `src/views/cliente/perfil.js:78-123` | Con más de un integrante activo, cada servicio muestra "Lo hacen: Lucía, Mara". Sale «con una sola agenda» (:121) |
| Paso nuevo «¿Con quién?» | `src/ui/picker.js:39-136` (entre servicio y día, el orden de D50) | Chips de los integrantes que hacen **el servicio elegido** + «Cualquiera» (D50). Solo con 2 o más. Acción `pickStaff` en `src/actions/reserva.js`. Estado `S.staffPick` en `src/state.js`. Cambiar de servicio vuelve a mostrar el paso y borra la elección si la persona no hace el nuevo |
| Turnero | `src/ui/picker.js`, `src/lib/turnero.js` | La agenda del integrante elegido (D50) o, con «Cualquiera», la unión |
| Barra de reserva y confirmación | `src/ui/bookbar.js:10-21`, `src/views/cliente/checkout.js:18-156`, `src/ui/ticket.js:11-31` | "Con Lucía" o "Con quien esté libre". El precio no cambia (lo calcula la base). No se muestra qué cuenta cobra |
| Mis turnos y detalle | `src/views/cliente/turno.js`, `src/api/live/cuenta.js:121-180` | Nombre del integrante (de `my_bookings`) |
| Panel · Agenda | `src/views/prestador/agenda.js:52-204`, `src/actions/prestador-agenda.js` | Selector de integrante arriba de la línea de tiempo («Todos» = lista por hora; uno = su línea de tiempo). En el celular, un integrante por vez (390 px, `pruebas/ancho.mjs`) |
| Panel · Turno a mano | `agenda.js:228-247`, `prestador-agenda.js:155` y `:219-277` (`fManual`), **y la ficha del cliente** (`src/actions/prestador-clientes.js:264`, que usa el mismo `#fManual`) | Selector de integrante (solo si hay más de uno) y validación con `slotsFor(..., ownAgenda, staff)` |
| Panel · Ficha del turno | `src/views/prestador/agenda.js` | «Cambiar de profesional» → `booking_reassign` (acción `reassign`) |
| Panel · Equipo | Nuevo `src/views/prestador/equipo.js` + `src/actions/prestador-equipo.js` | Lista, alta, edición, servicios, activar/desactivar con la lista de turnos a resolver. **No como novena pestaña**: `BTABS` está pensado para 4 × 2 (panel-nav.js:51-62). Propuesta: sección dentro de Perfil, `/panel/perfil?ver=equipo` (el mismo patrón `ver` que Clientes → Bloqueados, direcciones.js:177), con acceso también desde el menú de cuenta (`src/ui/render.js:345-362`). Registrar en `src/partes/panel.js` y en `router/direcciones.js` + `router/pantallas.js` |
| Panel · Horarios | `src/views/prestador/horarios.js`, `src/actions/prestador-horarios.js` | "Horario del negocio" (lo de hoy) + "Horario de cada integrante" (usar el del negocio / propio, con «Mañana» y «Tarde» como hoy: el hueco entre las dos es su descanso, §2.2) → `staff_hours_save` |
| Panel · Bloquear horario (descanso puntual) | `src/views/prestador/agenda.js:249-254` (`vBlockForm`), `src/actions/prestador-agenda.js:180-215` (`fBlock`) | Selector «Todo el negocio» / integrante (solo con más de uno). El control de choques (:188-190) mira los turnos de ese integrante, o de todos si es del negocio. `addBooking` manda `staff_id` (null = todo el local). Equivalente en la demo |
| Panel · Bloquear días | `src/views/prestador/bloqueo-dias.js`, `prestador-horarios.js:115-176` (`fDayBlock`) | «Todo el negocio» / integrante |
| Panel · Perfil → Servicios | `src/views/prestador/perfil.js:19-56`, `src/api/live/m-perfil.js:62-116` | Checks «Lo hacen» por servicio (con más de un integrante) → `service_staff_set`. Sale «una sola agenda» (:53) |
| Panel · Estadísticas | Vista de ocupación | Con el ajuste de `provider_occupancy` (F1-DA-24) |
| Panel · Seguidores → Ofrecer | `src/actions/ofrecer.js`, `src/lib/huecos.js` | Huecos por integrante; con equipo, se elige integrante |
| Admin | `src/views/admin/prestadores.js` | Opcional: cantidad de integrantes |

### 10.3 Etapa 2 (empleado con cuenta)
- `src/api/live/cuenta.js:17-91` (`session()`): además de `my_provider`, consultar `my_staff()` → `S.staffMe = {id, pid, name}` (no `S.staffPick`, que es la elección del cliente al reservar, §10.1).
- **No** prender `S.barberAuth` para el empleado: `isBusiness()` (src/lib/cuentas.js:7) lo trataría como cuenta de negocio, el router le abriría el panel (pantallas.js:174-181) y `ME()` cae en 7 sin `S.me` (prestadores.js:10).
- Pantalla propia (por ejemplo `/mi-agenda`, a reservar en `src/lib/rutas.js` y `reserved_slugs()`, revisando los slugs de producción) en una parte nueva `src/partes/equipo.js`, con `staff_agenda`, nunca `loadMine()`.
- El manejador `[data-role-view]` de la demo que sigue en producción (src/actions/toques.js:20-28) prende `S.barberAuth`. No da datos (manda la RLS), pero conviene sacarlo antes de que haya roles.

---

## 11. Cambios en las vistas (qué ve cada uno)

**Cliente**
- Negocio de una persona: nada cambia.
- Negocio con equipo, en el orden de D50: elige el servicio y ve quién lo hace; «¿Con quién?» con esas personas y «Cualquiera»; la agenda de esa persona (o la unión con «Cualquiera»); «con Lucía» en la confirmación, en Mis turnos y, si se decide, en los avisos (F1-DA-8).
- Link con `con=` de una persona que ya no está (o que no hace el servicio elegido): ve «¿Con quién?» sin preselección. Oferta de un seguidor: «Reservar» abre el perfil con el integrante ya elegido, que vale al elegir un servicio que esa persona hace.

**Dueño**
- Equipo (en Perfil), Agenda con selector, turno a mano con integrante (también desde la ficha del cliente), «Cambiar de profesional», horarios, descansos (las dos franjas y «Bloquear horario» por integrante) y vacaciones por integrante, asignación de servicios. Avisos como hoy.

**Empleado**
- Etapa 1: no entra como empleado; si tiene cuenta, es una cuenta de cliente común.
- Etapa 2: su agenda, con lo que decida F1-DA-11. Sin finanzas, caja, Mercado Pago, clientes, mensajes masivos ni configuración.

**Admin**
- Igual que hoy; opcional, la cantidad de integrantes. «Para revisar» sin cambios.

---

## 12. Permisos (RLS, grants, roles)

- **Invariante:** `my_provider()` y `owns_provider()` siguen significando "dueño (o admin)". Hay controles por `owner_id` que no pasan por `my_provider()` (providers_read/update, security.sql:40-51; mp-oauth/index.ts:23), así que ampliar `my_provider()` daría accesos incoherentes.
- Tablas nuevas: RLS + `revoke all` + grants a `authenticated` (dueño o admin) y `service_role` (§5.5). **Sin grant a anon**: el público ve integrantes solo por `get_provider`. Escritura solo por RPC con `my_provider()`. El admin lee por `is_admin()`; no hay RPC de admin para escribir.
- `bookings`: lectura y escritura del dueño como hoy; `staff_id` al grant de insert por columna; **`charge_account_id` no** (solo la escribe el núcleo de la reserva, §5.2); **no** se agrega política para empleados.
- `charge_account_for`: sin grant a anon ni authenticated (la llaman funciones `security definer`).
- Etapa 2: el empleado lee su agenda **solo por RPC** (`staff_agenda`). No se agrega `or staff_id in (…)` a `bookings_read` (security.sql:130-131), porque daría la fila entera: `client_phone`, `intake`, `client_id`.
- `provider_staff.user_id` sin grant de lectura para nadie salvo `service_role`; el dueño lo consulta por `my_staff_links()`.
- Storage: la Etapa 1 no tiene fotos de integrantes. Si se agregan, en el bucket `media` bajo la carpeta del negocio (las políticas actuales), nunca en la del DNI.

---

## 13. Validaciones

### Base

| Dónde | Validación |
|---|---|
| `provider_staff` | Nombre de 1 a 40 caracteres, sin `<>` ni controles (limpieza en `staff_save`). Un titular por negocio (índice parcial). Nombre único entre activos (F1-DA-22) con `name_taken`. Tope (F1-DA-3). Al menos un integrante activo (`last_staff`) |
| `service_staff` | Mismo negocio (FK compuestas). Un servicio activo con al menos un integrante activo en `service_staff_set`, `staff_save` y `staff_set_active` (`service_without_staff`); el editor de servicios cubre el alta con `services_default_staff` |
| `staff_hours` | dow 0..6, shift 1..2, `closes > opens`, franjas del día sin pisarse (en la función) |
| `bookings` | `bookings_staff_required`; FK compuesta (mismo negocio); `bookings_staff_guard` (completar titular, integrante activo solo en compromisos nuevos); `bookings_no_overlap_lane` |
| `book_slot` | Integrante activo, del negocio y que haga el servicio; con «Cualquiera», el primer candidato libre; serie con el mismo integrante; el horario en su secuencia D31; `charge_account_id` de `charge_account_for`, el mismo en toda la serie (en F1, null) |
| `checkout_open` / `mp-create-preference` | Todos los turnos del cobro con la misma cuenta (null = la principal), del negocio y activa (`bad_checkout`, `bad_request`, `provider_mp_not_connected`) |
| `booking_reassign` | Turno futuro y vivo del negocio; destino distinto, activo, que haga el servicio (si el turno tiene `service_id`); choque → `slot_taken` |
| `block_days` con integrante | Según F1-DA-6 (propuesta: `staff_has_bookings`) |
| `offer_slot` | Con equipo, integrante obligatorio; `offer_taken`/`offer_repeated` por integrante |
| Hora | Todo "hoy" con `provider_tz` (`(now() at time zone tz)::date`, como functions.sql:857), nunca `current_date` |

### App
- `fManual` y el editor de horarios validan antes de mandar, como hoy (`slotsFor`, franjas válidas), con `showFieldErrors` (src/lib/sesion.js:61).
- Todo nombre de integrante con `esc()`.
- `cleanPending` valida el id del integrante con regex numérica; la base lo vuelve a validar.
- El navegador no elige el integrante de «Cualquiera»: manda `null` y muestra lo que devolvió la base.

---

## 14. Seguridad

- **Superficie pública nueva:** nombres de los integrantes y qué servicios hacen (por `get_provider`), y el `staff_id` de los ocupados en `provider_busy`. Ningún dato de clientes. `provider_busy` ya responde por cualquier `pid` sin mirar el estado del negocio (functions.sql:173-184); no empeora, queda anotado.
- **Nada de `service_role` en el navegador.** Todas las escrituras van por RPC con `my_provider()`.
- **Inyección de HTML:** `esc()` en las vistas; en los emails el HTML ya se escapa (supabase/functions/_shared/email.ts:16-17); en SQL, el nombre se limpia de `<>` y controles.
- **Integridad entre negocios:** FK compuestas `(staff_id, provider_id)` y `(service_id, provider_id)` en `bookings`, `service_staff` y `slot_offers`. Aprovechando la migración se podría hacer lo mismo con `bookings.service_id`, que hoy no se controla en los manuales (security.sql:132-139); no es necesario para F1.
- **Concurrencia:** la exclusión por carril la resuelve el índice GiST, sin locks nuevos. La baja de un integrante y una reserva simultánea se ordenan con `for update` / `for share` sobre la fila del integrante (un solo recurso, sin bloqueo mutuo). Hoy no hay ninguna prueba concurrente de `book_slot`: se agrega (§15).
- **Etapa 2:** nada de `user_metadata` para decidir quién es empleado. La vinculación sale solo de `provider_staff.user_id`, escrito por `staff_claim` con un código hasheado, de un solo uso y con vencimiento.
- **Datos personales de los integrantes (ya en la Etapa 1):** el nombre de cada integrante pasa a ser **público** por `get_provider` (§8.1), y queda en `provider_staff` después de la baja (la fila nunca se borra, `active = false`, §2.2) y después del borrado del negocio: `provider_teardown` marca `status='deleted'` y no borra la fila de `providers` (borrar_profesional.sql:53), así que el `on delete cascade` de `provider_staff` no corre. Hoy `provider_teardown` sí borra otros datos personales del negocio (`provider_clients`, celular y DNI de `provider_private`, :55 y :62). Qué se hace con los nombres es la decisión **X-5** del IMP (impacto-arquitectonico.md §7), que este documento adopta (§18). Si se elige su recomendación (a), anonimizar al borrar el negocio obliga a redefinir `provider_teardown` (una línea más; hoy §17 la da como "sin cambios") y hay que sumar a `/privacidad` (src/views/legal/privacidad.js) y a `docs/11-legales.md` que el negocio publica el nombre de pila de sus integrantes.
- **Legales, Etapa 2:** `/privacidad` no menciona que un empleado vea datos del turno. Si los ve, hay que sumarlo (docs/11-legales.md). Si cambia una regla de `docs/01-decisiones.md` (D31, D09), se revisan los textos legales (CLAUDE.md).

---

## 15. Pruebas automatizadas

Ningún bloque cierra con pruebas en rojo (CLAUDE.md).

| Suite | Casos nuevos |
|---|---|
| **`pruebas/test_empleados.py`** (nueva, con base limpia propia en el loop de `.github/workflows/pruebas.yml:58-64`) | 1) La migración crea un titular por negocio (también los borrados, inactivos), asigna servicios y turnos, sin cambio de horarios. 2) Dos integrantes a la misma hora: OK; el mismo: `slot_taken`. 3) Bloqueo del local frena a todos; de un integrante, solo a ese; dos bloqueos del local se pisan → error. 4) `staff_slot_starts`: horario propio, el del negocio si no tiene, D31 contra sus turnos y los bloqueos del local, `🏖️` del local cierra para todos y el de un integrante solo para él, feriado cerrado; con dos franjas propias, la secuencia vuelve a arrancar al abrir la segunda (descanso, §2.2). 5) `book_slot`: integrante que no hace el servicio → `staff_not_available`; integrante de otro negocio → `staff_not_available` (y la FK lo frena igual en un INSERT directo); servicio sin integrantes → `staff_not_available`; «Cualquiera» elige según F1-DA-4 y, con el primero ocupado, el siguiente; serie con el mismo integrante y salteo. 6) Turno manual sin integrante: con uno → titular; con varios → `staff_required`. **El trigger completa antes de validar** (manual sin `staff_id` con el titular libre: OK). 7) `booking_reassign`: libre OK, ocupado `slot_taken`, otro negocio `not_found`, manual sin servicio, registro en `booking_staff_log`, precio y pago sin cambios. 8) `staff_set_active`: con turnos futuros → `staff_has_bookings`; último activo → `last_staff`; reactivar con nombre tomado → `name_taken`. 9) Pago tardío de un hold vencido de un integrante desactivado → devolución `slot_taken`, nunca sin turno ni sin devolución. 10) **«Deshacer asistió» de un turno de un integrante desactivado: funciona.** 11) `block_days` con integrante: no toca los bloqueos ni los turnos de otros ni los del local; un cierre del local no se saltea porque un integrante ya tenía vacaciones ese día; desbloquear el local no borra los bloqueos propios; con turnos del integrante, según F1-DA-6. 12) `block_days` del local con un integrante con horario propio fuera del horario del local: ese integrante no queda reservable ese día. 13) Quitar un servicio a un integrante con turnos futuros: según F1-DA-19. 14) RLS: anon no lee las tablas nuevas; `get_provider` da los integrantes activos sin `user_id`; otro negocio no escribe; grants a `service_role` (H32). 15) `provider_busy` con `staff_id` y sin datos del cliente. 16) `next_free_slot` con varios integrantes. 17) `provider_occupancy` según F1-DA-24. 18) `offer_slot` por integrante: `offer_taken` y `offer_repeated` por carril; `my_messages` trae el integrante. 19) Bloqueo de franja (descanso puntual) de un integrante: frena solo sus turnos y corta solo su secuencia D31. 20) `my_bookings` trae `staff_id` y `staff_name`. 21) Según X-5: si se elige (a), `provider_teardown` deja los nombres de los integrantes anonimizados y los turnos pasados siguen leyéndose. 22) **Cuenta que cobra (D50):** todo turno de `book_slot` queda con `charge_account_id` null en F1 (con integrante elegido, con «Cualquiera», en serie y con premio); los manuales y bloqueos también; `authenticated` no puede escribir la columna; `checkout_open` con turnos de cuentas distintas → `bad_checkout`; montos y `mp_fee_pct` idénticos a los de antes de F1 |
| `pruebas/funciones/` (`npm run test:funciones`) | `mp-create-preference` con turnos en null cobra con la cuenta activa, como hoy; con turnos de cuentas distintas → `bad_request`; con una cuenta que no es del negocio o no está activa → `provider_mp_not_connected` |
| `pruebas/test_db.py` | Ajustar :125 (`provider_busy` pasa a 4 columnas) y los manuales si alguna prueba inserta con varios integrantes. Agregar a `reserved_slugs` (:814) la ruta de la Etapa 2 si se crea |
| `pruebas/test_cobros.py` | Holds de dos integrantes a la misma hora se confirman los dos. `cancel_by_provider` y D08 sin cambios con integrante. **Re-ejecución (:958-975):** después de las dos corridas, una sola sobrecarga de `slot_starts`, `slot_fits`, `book_slot`, `block_days`, `offer_slot` y `provider_busy` (`select count(*) from pg_proc where proname = …`), un solo titular por negocio y las constraints nuevas presentes |
| `pruebas/test_mudanza.py` | La base v31 migrada hasta la última: titulares, `staff_id` completo y constraints válidas sobre datos viejos, **con un negocio borrado que tiene turnos pasados** |
| `pruebas/test_emails.py`, `test_push.py`, `funciones/avisos.ts` | Si se agrega `{profesional}`: texto esperado. Si no, que no cambie nada |
| `pruebas/test_load.py` | Repararlo: usa `dt.date.today()` (:52) y sus negocios no tienen `mp_accounts` (las reservas fallarían con `provider_mp_not_connected`). Sumarlo al CI. Casos: 60 reservas al mismo integrante → gana 1; a 8 integrantes → 1 por integrante; 2 «Cualquiera» simultáneos con 2 libres → ganan los dos; baja de un integrante simultánea con una reserva suya; medir `next_free_slot` con 8 integrantes |
| `pruebas/e2e.js` | Paridad del turnero por integrante (extender :207-217: `staff_slot_starts` vs `slotsFor(...,staff)`), con un integrante con horario propio, otro sin, y un `🏖️` de un integrante. Flujo servicio → «¿Con quién?» → horario → pago. Panel: Equipo, agenda por integrante, turno a mano (Agenda y ficha del cliente), reasignar, bloquear días y «Bloquear horario» de un integrante, refresco de una reasignación desde otra sesión. **`myHoldAt` por integrante:** con un hold propio con Lucía, pedir a Mara a la misma hora no abre el pago del hold de Lucía; volver a pedir a Lucía (o «Cualquiera») sí |
| `pruebas/rutas.js` | `/<slug>/reservar?...&con=` válido, inválido y de otro negocio; recarga y atrás/adelante; `/panel/perfil?ver=equipo` con y sin sesión |
| `pruebas/unidad.mjs` | `cleanPending` con `staff`; unión de horarios de `src/lib/equipo.js`; la comparación del hold propio por integrante de `myHoldAt` (§10.1); `slotsFor` con integrante (hoy no tiene prueba unitaria) |
| `crawl.js`, `ancho.mjs`, `audit_clicks.py` | Con la demo sembrada; cada `data-act` nuevo registrado; nada pasa de 390 px (Agenda con selector, chips de «¿Con quién?», grilla de pestañas sin cambios) |
| `comparar.mjs` | Excepciones "a propósito" para los textos que salen («una sola agenda») y las pantallas nuevas |
| `partes.mjs`, `sin_demo.mjs` | Equipo en la parte `panel`, nada pasa de 500 kB, nada de `src/demo/` en producción |

---

## 16. Riesgos

1. **Cambiar la invariante central** (`bookings_no_overlap`). Mitigación: drop y add en la misma transacción, una sola constraint declarativa, el mismo error `exclusion_violation`, pruebas concurrentes y de mudanza. Si la migración falla, rollback entero.
2. **Bloqueo de la tabla `bookings`** al crear la constraint, el check y el backfill. La tabla es chica (producción desde el 12/11), pero conviene un horario de poco uso. Bruno despliega.
3. **Idempotencia de `TODO_EN_UNO.sql`**: sobrecargas y constraints sin guarda rompen la segunda corrida (§5.0). Mitigación: las reglas de §5.0 y la prueba de sobrecargas en test_cobros.
4. **Redefinir `book_slot`** (unas 117 líneas, quinta versión). Riesgo de cambiar dinero sin querer. Mitigación: migración aparte con diff mínimo, `test_cobros.py` (D30/D34, seña fija) y `chargeFor` ↔ `charge_parts` en verde.
5. **Paridad app ↔ base del turnero** (D31). Hoy la cubre una sola prueba e2e. Mitigación: la regla de día cerrado igual en las dos (§2.2), prueba de paridad por integrante y unitarias.
6. **Rendimiento de `next_free_slot`** con muchos integrantes. Mitigación: cortar en el primer hueco y medir con `test_load.py`.
7. **Clientes viejos en caché del service worker** (la PWA avisa la versión nueva, `src/lib/pwa.js`, pero hasta que se actualiza):
   - el turnero viejo calcula D31 contra **todos** los ocupados del negocio y con `provider_hours` (turnero.js:155-232): en un negocio con equipo **oculta** horarios válidos (de otros integrantes libres y los horarios propios) y **muestra** algunos que la base rechaza con `slot_not_available` (los de la secuencia "del negocio" que no coinciden con la de ningún integrante);
   - cierra el día entero ante el `🏖️` de un solo integrante;
   - reserva sin `p_staff`: con varios integrantes que hacen el servicio, la base aplica «Cualquiera» (si F1-DA-4 lo permite; si no, `staff_required`);
   - el turno a mano da `staff_required` en negocios con equipo.
   Ninguno toca dinero ni rompe la invariante: la base manda. En negocios de una persona, nada cambia.
8. **Pago tardío de un integrante desactivado** devuelto como `slot_taken`: el texto al cliente no es exacto (F1-DA-9). El dinero queda bien.
9. **`provider_occupancy` y estadísticas** dan números raros si no se ajustan junto con la Etapa 1 (F1-DA-24).
10. **Etapa 2:** el riesgo es dar de más. Acceso solo por RPC; `my_provider()` no se toca.
11. **Deuda que se arrastra:** el día bloqueado se reconoce por el prefijo `🏖️` (functions.sql:176-177; turnero.js:119). Sigue funcionando por integrante, pero es frágil; más adelante, una columna `block_kind` (fuera de alcance).
12. **Un bloqueo del local de hoy con un turno ya atendido** choca con la constraint (block_days no toca los `done`), igual que hoy: se hereda, no empeora.
13. **Tocar el camino del cobro sin necesitarlo todavía** (`charge_account_id`, `charge_account_for`, `checkout_open` y `mp-create-preference`, D50). Mitigación: en F1 todo resuelve a la cuenta principal (la activa, la misma que cobra hoy), que es lo de hoy; pruebas de que los montos y la cuenta no cambian (§15) y `test:funciones` en verde. A cambio, D49 no obliga a rehacer F1.
14. **Suponer que la cuenta que cobra es la del integrante que atiende.** Con D49 y «Cualquiera» pueden ser personas distintas (§2.2). Mitigación: la cuenta es una columna propia del turno y ninguna función la deduce de `staff_id`.

---

## 17. Impacto sobre funcionalidades existentes

| Funcionalidad | Impacto |
|---|---|
| **Negocios de una persona** | Ninguno visible: titular automático, horarios de siempre, sin paso nuevo |
| **Demo** | Sembrar un negocio con equipo y las acciones equivalentes (paridad demo/vivo); sin eso, crawl, ancho y clicks no ven lo nuevo |
| **Pagos / Mercado Pago** | Ninguno visible en la Etapa 1: cobra la cuenta principal (`mp_accounts_one_active`, cobros.sql:36); un cobro sigue siendo de un negocio, de una cuenta y de hasta 4 turnos (avisos_mp.sql:53). Lo nuevo es interno (D50): `bookings.charge_account_id` (null), `charge_account_for` y `mp-create-preference`/`checkout_open` leyendo la cuenta del turno. `confirm_payment_core` sin cambios; un pago aprobado sigue terminando en turno o devolución |
| **Seña, comisión, costo de MP** | Ninguno: `book_slot` con `charge_parts` y el plazo de la principal, como hoy |
| **Notificaciones** | Etapa 1: todo al dueño. Opcional: nombre del integrante. Reasignar: según F1-DA-8. Etapa 2: F1-DA-13 |
| **Caja / Finanzas** | Sin cambios (del negocio); desglose por integrante, F1-DA-14. «Deshacer asistió» sigue andando con integrantes desactivados (§5.4) |
| **Estadísticas** | `provider_occupancy` según F1-DA-24 |
| **Sellos** | Sin cambios: `loyalty_cards (provider_id, user_id, service_id)` |
| **Reseñas** | Del negocio (F1-DA-16) |
| **Seguidores** | Del negocio |
| **Feriados (D39)** | Del negocio (F1-DA-21). El turnero nuevo mantiene `holiday_closed` |
| **Vacaciones / bloqueo de días (D09)** | Suma "un integrante" (F1-DA-6). El del local queda igual, pero ya no pisa ni lo pisan los bloqueos propios |
| **Ofertas (D35)** | `slot_offers.staff_id`, `offer_slot` por integrante, «Reservar» con el integrante |
| **Bloqueo de clientes (D45)** | Del negocio: un bloqueado no reserva con ningún integrante |
| **Cuentas separadas (D33)** | Etapa 1: sin cambios. Etapa 2: F1-DA-12 |
| **Baja de un negocio** | `provider_teardown` sin cambios, salvo que X-5 (a) pida anonimizar los nombres de los integrantes (§14); los titulares de negocios borrados quedan inactivos; `limpieza-2-borrar.sql` sigue borrando en cascada (FK NO ACTION) |
| **Lista de espera** | Sigue por negocio y día |
| **Reprogramar (F02)** | Sigue sin existir. `booking_reassign` cambia la persona, no el horario |
| **Admin** | Sin cambios funcionales |
| **Legales** | Etapa 1: el nombre público de los integrantes y qué pasa con él después de la baja (X-5, §14); si cambia D31 o D09, revisar. Etapa 2: «qué ve el empleado» |

---

## 18. Decisiones abiertas para Bruno y el cliente

Ninguna de estas reglas está en el SQL. En `docs/01-decisiones.md` están solo las que decidió el cliente el 4/12/2026 (D49, D50 y D52), marcadas **Decidida** abajo; el resto hay que decidirlas antes de programar. La recomendación es la que asume el resto del documento.

**Decidido el 4/12/2026**
- **D50 · flujo del cliente:** servicio → qué empleados lo hacen → con quién (o «Cualquiera») → la agenda de esa persona. Cierra la parte "¿se ofrece «Cualquiera»?" de F1-DA-4 (se ofrece; la opción d queda descartada). **A quién asigna** sigue abierto.
- **D50 · cuenta que cobra prevista en F1:** `bookings.charge_account_id` (null = la principal) y una sola función que la resuelve al reservar, que en F1 devuelve siempre la principal (§2.2, §5.2, §8.2).
- **D49 · varias cuentas de Mercado Pago, elegida por el cliente** (reemplaza la recomendación de F2-1 (a), «una sola cuenta por negocio + liquidación interna»). No cambia F1: se suma después, como dice §19. Lo que deja pendiente o sin decir está en F1-DA-28 y F1-DA-29.
- **D52 · orden:** refuerzo de Mercado Pago → F1 → cuentas secundarias (D49) → F3 apagado → cobro real de prueba → prender F3 (§19).

Equivalencias con los otros documentos (como las registra plan-implementacion.md §2): F1-DA-2 = AUD-DA-2; F1-DA-6 = AUD-DA-5 (e IMP I-9); F1-DA-8 se cruza con X-3 y X-7; F1-DA-9 con X-6; F1-DA-12 = AUD-DA-3; F1-DA-13 = AUD-DA-4. X-5 es del IMP y se repite acá porque afecta a la Etapa 1.

| # | Decisión | Opciones | Recomendación |
|---|---|---|---|
| **F1-DA-1** | D31 por integrante | a) La secuencia se calcula contra los turnos del integrante (y los bloqueos del local). b) Contra todo el negocio (no tendría sentido tener empleados) | **a**, y actualizar el texto de D31 |
| **F1-DA-2** | ¿Empleados con cuenta? | a) Etapa 1 sin cuenta y Etapa 2 opcional. b) Obligatoria desde el inicio. c) Nunca | **a** |
| **F1-DA-3** | Tope de integrantes por negocio | 10 / 20 / sin tope | **20** |
| **F1-DA-4** | «Cualquiera»: ~~¿se ofrece?~~ **se ofrece (Decidida, D50)**; ¿a quién se asigna? **Decidida (6/12, D55): a, menos minutos ocupados ese día; si empatan, orden fijo** (propuesta: la principal primero y después `sort`). Queda a confirmar el choque con D49 descripto en esta fila | a) Menos minutos tomados ese día, después `sort`. b) Siempre `sort` (prioridad del dueño). c) Al azar. ~~d) No ofrecer «Cualquiera»~~ (descartada por D50). e) **Primero a la principal (el titular, la dueña de la cuenta principal) si está libre** y, si no, a, b o c entre los demás | Antes: **a**, probando el siguiente candidato si el elegido se ocupa en ese instante. **Observación de D49:** con «Cualquiera» y la principal libre la seña va a la cuenta principal; si «Cualquiera» le da el turno a otra persona, el turno y la plata quedan en personas distintas (el modelo lo permite, §2.2). Para que coincidan se recomienda **e** (con a entre los demás). Queda para que decida el cliente |
| **F1-DA-5** | Horario propio: ¿dentro del horario del local? | a) Libre. b) Dentro del del local | **a**; el cierre del local igual vale para todos (§2.2) |
| **F1-DA-6** | Vacaciones de un integrante con turnos confirmados en esos días | a) Como D09 (cancelar sin devolución automática). b) Cancelar con devolución total (D08). c) No dejar bloquear: primero reasignar o cancelar (D08) | **c** (protege al cliente y no cambia D09, que sigue para todo el local). Los `hold` vencen como hoy |
| **F1-DA-7** | Reasignar: ¿respetar la secuencia D31 del destino o alcanza con libre? | a) Libre y dentro de su horario. b) En su secuencia | **a** (decisión del dueño, como el turno a mano) |
| **F1-DA-8** | ¿Avisar al cliente cuando cambia el integrante? ¿Nombrarlo en los avisos? | a) Aviso nuevo (app, email y push: nuevos `kind` en `client_messages`, `email_outbox`, `push_outbox`). b) No avisar. c) Solo nombrarlo en los avisos de siempre (`{profesional}`) | **a + c** |
| **F1-DA-9** | Pago tardío de un integrante desactivado | a) Devolución `slot_taken` (sin redefinir `confirm_payment_core`). b) Motivo propio `staff_unavailable` | **a** en la Etapa 1 |
| **F1-DA-10** | ¿Foto del integrante? | Sí / no | **No en la Etapa 1** |
| **F1-DA-11** | Etapa 2: ¿qué ve y hace el empleado? | Agenda; ¿teléfono y notas?; ¿«Asistió»/«No vino» (toca caja y sellos)?; ¿turno a mano?; ¿bloquear su horario? | Agenda con nombre y servicio, **sin teléfono ni notas**; nada que toque dinero |
| **F1-DA-12** | Etapa 2: cuenta del empleado y D33 | a) Sigue siendo cliente. b) Pasa a cuenta de negocio. ¿Uno o varios negocios? ¿Código o email? | **a**, un solo negocio, **código** |
| **F1-DA-13** | Avisos al empleado | Solo dueño / también push / también email | Dueño siempre; empleado por push en la Etapa 2 |
| **F1-DA-14** | Finanzas por integrante | Ahora / más adelante / nunca | **Más adelante** |
| **F1-DA-15** | Turno a mano por RPC con validación de horario, servicio y feriado (hoy solo lo frena la constraint, y va sin `service_id`) | Ahora / más adelante | **Más adelante**; en la Etapa 1, integrante explícito y la constraint |
| **F1-DA-16** | Reseñas por integrante | Sí / no | **No** |
| **F1-DA-17** | Baja de un integrante con turnos | a) Reasignar o cancelar antes (D08). b) Cancelar todo con devolución | **a** |
| **F1-DA-18** | El titular ¿tiene que atender? (Mari puede solo administrar) | a) El titular es un integrante más: se puede desactivar ("no atiende") si queda otro activo; deja de aparecer al cliente y en «Cualquiera». b) El titular no se desactiva nunca (hay que sacarle cada servicio). c) Al cargar el primer empleado, preguntar «¿Vos también atendés?» | **a + c** |
| **F1-DA-19** | Turnos futuros cuando a un integrante se le saca un servicio | a) El turno queda con él (fue válido al reservarse); la función devuelve la lista. b) No dejar sacarlo hasta reasignar o cancelar | **a** |
| **F1-DA-20** | Serie (D15) | a) Toda con el mismo integrante (se saltea la semana que no está libre). b) Cada semana con quien esté libre | **a** |
| **F1-DA-21** | Feriados (D39) por integrante | a) Del negocio: cerrado o abierto para todos. b) Cada integrante puede abrirlo | **a** |
| **F1-DA-22** | Nombre de integrante único en el negocio | Sí / no | **Sí** (entre activos; evita dos «Lucía» indistinguibles para el cliente) |
| **F1-DA-23** | Servicio nuevo con equipo: ¿a quién se asigna por defecto? | a) A todos los activos. b) Solo al titular. c) A nadie (no se ofrece hasta asignarlo) | **a** |
| **F1-DA-24** | `provider_occupancy` con equipo | a) Por integrante. b) Del negocio dividido por la cantidad de integrantes activos | **a** (b mezcla horarios distintos) |
| **F1-DA-25** | Precio y duración por integrante (un "senior" más caro) | a) Iguales para todos (F1). b) Por integrante | **a**; b cambia dinero y `book_slot`, sería otra funcionalidad |
| **F1-DA-26** | Ofertas a seguidores con equipo | a) Siempre de un integrante. b) También «con cualquiera» | **a** |
| **F1-DA-27** | Descansos de un integrante: ¿alcanzan dos franjas por día más el bloqueo puntual? | a) Sí: dos franjas en `staff_hours` (el hueco es el descanso) y «Bloquear horario» por integrante para lo puntual; se declara el límite (§2.2). b) `shift in (1,2,3)` en `staff_hours` (y en `provider_hours`, para no tener dos modelos), con el editor y `cfg`/`slotsFor` de src/lib/turnero.js adaptados. c) Tabla nueva de descansos recurrentes (`staff_breaks`: integrante, día, desde, hasta) que el turnero de la base y de la app restan | **a** en la Etapa 1: es el mismo límite que tiene hoy el negocio (schema.sql:147-155) y no suma piezas al turnero, que tiene que dar lo mismo en la base y en la app. b o c solo con un caso real |
| **F1-DA-28** (D49, **decidida 6/12, D55**) | Varias cuentas secundarias libres con la principal bloqueada: ¿a cuál va la seña? **La de menos minutos ocupados ese día (el mismo criterio que «Cualquiera»)** | D49 dice «la que menos turnos tenga ese día (igual que «Cualquiera»)», **pendiente de confirmar** con el cliente. Además, F1-DA-4 a cuenta **minutos** tomados y esta regla **turnos** | Una sola regla para los dos casos (la que salga de F1-DA-4), así quién atiende y quién cobra no se calculan distinto. Se decide antes de la etapa de cuentas secundarias, no de F1 |
| **F1-DA-29** (D49, **decidida 6/12, D56: a**) | «Cualquiera» en un servicio que la principal no hace: ¿a qué cuenta va la seña? **Se elige entre los que lo hacen y la seña va a la cuenta del que atiende.** D49 habla de «Cualquiera» con la principal libre, pero no dice este caso | a) A la del integrante asignado (la principal no puede tomar ese turno, así que no cuenta como libre). b) A la principal igual | **a**, a confirmar con el cliente antes de la etapa de cuentas secundarias; F1 no cambia con ninguna |
| **X-5** (IMP §7) | Datos personales de los integrantes: nombre público en `get_provider` y retención después de la baja o del borrado del negocio (§14) | Las de impacto-arquitectonico.md §7: a) nombre de pila público con consentimiento del integrante y anonimizado («Integrante») al borrar el negocio. b) Igual, más anonimizar al desactivar. c) Sin cambios | **a** (la del IMP), con `/privacidad` y `docs/11-legales.md` actualizados. Hay que decidirla antes de la Etapa 1, no de la 2 |

---

## 19. Dependencias con las otras dos funcionalidades

**F2 · Varias cuentas de Mercado Pago (D49)**

El cliente eligió **cobrar con varias cuentas de Mercado Pago** (D49, 4/12/2026), en lugar de la recomendación de F2-1 (a) («una sola cuenta por negocio + liquidación interna»). Roles: la **principal** es la cuenta de la dueña (en F1, la del titular); cada empleado que cobre tiene una **secundaria**, vinculada por la dueña. F1 no necesita D49 para funcionar, pero **nace preparada** (D50), así D49 se suma después sin rehacer F1.

*Lo que deja F1 (PROPUESTA, §5.2, §8.2, §8.7):*
- `bookings.charge_account_id` (null = la principal), escrita solo por el núcleo de la reserva;
- `charge_account_for(...)`, la única función que decide la cuenta, llamada al reservar y antes de pagar, que en F1 devuelve siempre la cuenta principal. Recibe todo lo que necesita la regla de D49: el servicio, el integrante que va a atender, el comienzo, la duración y si el cliente eligió «Cualquiera»;
- el costo de Mercado Pago (`v_mpct`) calculado con el plazo de la cuenta resuelta (en F1, el de hoy);
- `checkout_open` y `mp-create-preference` cobrando con la cuenta del turno (todos los turnos del cobro con la misma).

*Lo que suma después la etapa de D49 (PROPUESTA; F1 no cambia):*
- **Cuentas secundarias.** Cada secundaria conecta su propio Mercado Pago (OAuth) y la principal la **confirma desde su panel** antes de que cobre (D49). El modelo de cuentas es el de F2 §5.2 (`is_primary`, `mp_accounts_one_primary` en lugar de `mp_accounts_one_active`, `mp_oauth_states.target`). El vínculo secundaria ↔ integrante va en una tabla cerrada de esa etapa (F2 §5.2 propone `mp_assignments`, solo por RPC, con la FK compuesta `(staff_id, provider_id) → provider_staff(id, provider_id)` de §5.1); **nunca** en `bookings` ni como `mp_accounts.staff_id`. La regla de D49 no usa el servicio: la prioridad «integrante > servicio > principal» de F2-4 (IMP §2.2.3) no es parte de lo que decidió el cliente.
- **La regla**, dentro de `charge_account_for` (`create or replace`, misma firma; D49):
  - turno con un integrante que tiene una secundaria confirmada → esa cuenta;
  - turno con la principal (el titular) → la principal (null);
  - «Cualquiera» y la principal libre en ese horario → la principal, **aunque atienda otro integrante** (lo decide F1-DA-4; recomendación: asignar primero a la principal, §18);
  - «Cualquiera», la principal bloqueó ese horario y una secundaria está libre → la de esa secundaria, que es la del candidato asignado;
  - varias secundarias libres con la principal bloqueada → la que tenga menos minutos ocupados ese día (F1-DA-28, D55);
  - los dos bloqueados → ese horario no se ofrece: ya lo da el turnero de F1, porque no hay ningún candidato libre.
  - «Cualquiera» en un servicio que la principal no hace: se elige entre los que lo hacen y la seña va a la cuenta del que atiende (F1-DA-29, D56).
- **Los resguardos de D49:**
  - la cuenta se fija al reservar, antes de pagar: ya lo hace F1;
  - una secundaria sin confirmar por la principal no cobra;
  - no se puede dar de baja a un integrante ni desconectar su Mercado Pago mientras tenga **turnos pagados a futuro**: en `staff_set_active` (que en F1 ya frena con cualquier turno futuro, `staff_has_bookings`, F1-DA-17) y en la desconexión de la cuenta, que es de esa etapa;
  - el precio (seña + comisión de TuTiempo + costo de Mercado Pago del plazo) se calcula con la cuenta que va a cobrar: en la base, con el plazo de esa cuenta (dónde se guarda, en esa etapa); en la app, hoy `chargeAt(pid, …)` usa el plazo del negocio (src/lib/dinero.js:25), así que esa etapa tiene que mostrar el de la cuenta resuelta para que el cliente no vea un precio y pague otro (C52); y `confirm_payment_core`, que hoy compara el costo informado con `provider_settings.payout_term` para `mp_term_mismatch` (cuenta_suspendida.sql:432), pasa a compararlo con el plazo de la cuenta del turno.
- **Turno y plata pueden quedar en personas distintas.** Con «Cualquiera» y la principal libre, la seña va a la principal aunque atienda un empleado. El modelo lo permite porque la cuenta es una columna del turno y no se deduce de `staff_id` (§2.2).
- Una preferencia sigue siendo de **una** cuenta (`checkout_open` y `mp-create-preference`, F2 §2.2): por eso la cuenta se resuelve una vez y vale para toda la serie (§8.2). Que una preferencia de Checkout Pro tenga un solo cobrador es una **deducción**, no una frase de MP: la guía pide crearla «utilizando necesariamente el token de acceso para cada vendedor que fue obtenido a través de OAuth» y solo ofrece `marketplace_fee` (https://www.mercadopago.com.ar/developers/es/docs/checkout-pro-preferences/how-tos/integrate-marketplace y https://www.mercadopago.com.ar/developers/es/docs/split-payments/split-1-1/integration-configuration/integrate-marketplace, consultadas el 29/11/2026). Repartir un pago entre varias cuentas existe solo en el Split 1:N, que es de Checkout API por Orders, con tarjeta y por acuerdo comercial (https://www.mercadopago.com.ar/developers/es/docs/checkout-api-orders/resources/split-payments-1-n, consultada el 29/11/2026), así que no sirve para repartir una serie entre integrantes.
- Lo que D49 supone de MP está confirmado solo en parte: un token por vendedor obtenido por OAuth, sí (mismas guías); que un negocio tenga varias cuentas es un modelado nuestro que MP no menciona. Además, la devolución de un turno sale de la cuenta que lo cobró (`payments.mp_account_id`), y esa llave deja de existir si el empleado revoca la autorización o, según el caso, cambia su contraseña de MP (https://www.mercadopago.com.ar/developers/es/docs/security/oauth/management, consultada el 29/11/2026). Es un riesgo de la etapa de D49 (F2 §16.2), no cambia nada de F1.
- «¿Puede cobrar?» pasa a ser por cuenta: la propuesta de F2 e IMP I-5 (integrante elegido con una cuenta que no cobra → `provider_mp_not_connected`, sin respaldo; con «Cualquiera», la base saltea los candidatos que no pueden cobrar) se revisa contra la regla de D49 en esa etapa. El precio con «Cualquiera» cuando las cuentas tienen distinto plazo sigue siendo X-1.

**Orden de implementación (D52)**
1. Refuerzo de Mercado Pago (F2 Etapa 1, «B reforzada», plan-implementacion.md Bloque 1).
2. F1 (empleados), con la cuenta que cobra ya prevista (D50).
3. Cuentas secundarias (D49).
4. F3 (reservas sin cuenta) apagado.
5. Cobro real de prueba.
6. Prender F3.

Cada etapa de código va en su rama con su PR a `developer`, y antes de cualquier migración en producción se avisa a Bruno (D52). **Observación:** con este orden las cuentas secundarias llegan a producción antes del cobro real de prueba; conviene que salgan **apagadas** (o probadas en el proyecto de prueba aparte) hasta ese cobro real. Como en F1 `charge_account_for` devuelve siempre la principal, F1 sola no tiene ese problema.

**F3 · Reservas sin cuenta (invitado)**
- La reserva del invitado (función nueva, distinta de `book_slot`) recibe `p_staff` con las mismas reglas: integrante activo que haga el servicio, «Cualquiera» elegido por la base con reintento. **Sin series en la Etapa 1 de F3** (F3-6; `p_extra = 0`, funcionalidad-reservas-invitados.md:505; IMP Caso 1): la regla «toda la serie con el mismo integrante» (F1-DA-20) solo aplica cuando F3 admita series.
- Conviene que **comparta** con `book_slot` una función interna de "elegir integrante y validar horario" (`staff_candidates` + `staff_slot_fits`), para no duplicar la lógica.
- La reserva del invitado también resuelve la cuenta con `charge_account_for` y la guarda en `bookings.charge_account_id` (D50): con D49, un invitado que elige a un empleado paga en la cuenta que dice la misma regla.
- El enlace con token del invitado muestra el integrante. Si se avisa la reasignación (F1-DA-8), al invitado le llega por el email que defina F3, porque `client_messages.user_id` es NOT NULL (schema.sql:338).
- La constraint `bookings_no_overlap_lane` y el trigger valen igual para invitados: la superposición no depende de `client_id`.
- **Orden (D52):** F1 y las cuentas secundarias antes que F3, así la reserva del invitado nace con `p_staff` y con la cuenta que cobra; F3 entra apagado y se prende después del cobro real de prueba.
