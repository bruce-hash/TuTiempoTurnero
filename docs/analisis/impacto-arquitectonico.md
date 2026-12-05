# Impacto arquitectónico de F1, F2 y F3

**Fecha:** 29/11/2026
**Actualizado:** 4/12/2026, con las decisiones del cliente D48 a D52 (`docs/01-decisiones.md`): varias cuentas de
Mercado Pago con la regla de D49 (ya no es una etapa condicional), la cuenta que cobra prevista desde F1 (D50), F3 sin
CAPTCHA (D51) y el orden de D52 (§6).
**Base analizada:** rama `developer`, commit `9a5e6f0`, en producción en https://tutiempo.com.ar.
**Estado: análisis y propuesta; nada de esto está implementado.**
**Documentos que integra:**
- `docs/analisis/auditoria-estado-actual.md` (AUD);
- `docs/analisis/funcionalidad-empleados.md` (F1);
- `docs/analisis/funcionalidad-multiples-mercado-pago.md` (F2);
- `docs/analisis/funcionalidad-reservas-invitados.md` (F3);
- y se contrasta con `docs/analisis/plan-implementacion.md` (plan), que toma su orden de §6.

**Convenciones**
- Rutas relativas a la raíz del repo. `mig/X` = `supabase/migrations/X`.
- De cada función, tabla o trigger se cita la **última** migración que la define, que es la vigente.
- Todo lo que no existe hoy está marcado **PROPUESTA**. Lo que se cita con archivo:línea existe hoy.
- Las decisiones de cada documento se nombran con prefijo, porque los números chocan entre documentos (ver I-7):
  `F1-DA-n` (F1 §18), `F2-n` (F2 §18), `F3-n` (F3 §18), `AUD-DA-n` (AUD, «Decisiones abiertas»). Las de este documento
  son `X-n` (§7).
- Lo que se afirma sobre Mercado Pago se contrastó el 29/11/2026 con la documentación oficial
  (`https://www.mercadopago.com.ar/developers/es/...`): cada afirmación lleva su URL y su veredicto, y el resumen está
  en §8.1. Las citas de MP son cortas; lo que la doc no dice queda como supuesto para la prueba real (bloque 7).

> **Vocabulario (una sola vez).** El pedido del cliente habla de modelos, controladores, Form Requests, policies y
> componentes Livewire. TuTiempo no es Laravel: acá un "modelo" es una tabla de Postgres con sus claves foráneas; un
> "controlador" o "servicio" es una función SQL `security definer` que la app llama por RPC, o una Edge Function de Deno;
> un "Form Request" es un `check`/constraint/`raise exception` en SQL más la validación de comodidad en `src/lib` y
> `src/actions`; una "policy" o "middleware" es RLS, `grant`, `my_provider()`, `is_admin()` y `auth.uid()`; un
> "componente" es una vista de `src/views` con sus acciones en `src/actions` y piezas de `src/ui`. Desde acá se usan
> solo los nombres reales.

---

## 0. Resumen

- Las tres funcionalidades chocan con el mismo supuesto de hoy: **un negocio = un usuario = una agenda = una cuenta de
  Mercado Pago que cobra = un cliente con sesión** (AUD §0.1, punto 4).
- Se cruzan en **un solo embudo**: la creación del turno (`book_slot`, `mig/20261103040000_comision_total.sql:29-143`),
  la constraint de no superposición (`mig/20261001000001_schema.sql:189-191`), la apertura del cobro
  (`supabase/functions/mp-create-preference/index.ts:17-83`) y el registro del pago (`confirm_payment_core`,
  `mig/20261110175000_cuenta_suspendida.sql:403-527`). Si cada documento redefine esas piezas por su lado, se pisan.
- **Detecté 18 incoherencias** entre los cuatro documentos y el plan (§2.1). Ninguna es de fondo: se resuelven con un
  **modelo unificado** (§2.2). Que este documento mande no alcanza: cada fila de §2.1 dice **qué documento fuente hay
  que corregir** (verificado contra el texto del 29/11) y la lista de pendientes de edición está al final de §2.1. Varias
  ya están alineadas en su documento; las que no, siguen con el texto contradictorio hasta que se editen. El modelo:
  - el integrante vive en `bookings.staff_id`;
  - la cuenta que cobra la resuelve la base en un solo lugar (`charge_account_for`) y queda en
    `bookings.charge_account_id`, prevista desde F1 (D50) y con varias cuentas desde las secundarias (D49), con la
    asignación en `mp_assignments` (nunca `mp_accounts.staff_id`). Puede no ser la del integrante que atiende;
  - el cliente se identifica por `client_id` (cuenta) **o** `guest_id` (invitado), nunca por los dos;
  - hay un solo núcleo de reserva interno, `book_slot_core`, que hacen y usan las tres.
- **Orden (§6), el de D52:**
  - antes de todo: D48 (en curso), decisiones registradas y pruebas que faltan hoy;
  - después: refuerzo de MP (F2 Etapa 1), el refactor sin cambio de comportamiento, F1 Etapa 1, las cuentas secundarias
    (F2 Etapa 2, D49, apagadas), F3 Etapa 1 apagada y el cobro real de prueba, antes de prender las secundarias y
    `guests_on`;
  - al final, si se aprueban: F1 Etapa 2 y F3 Etapa 2.

---

## 1. Mapa de dependencias

### 1.1 Qué toca cada funcionalidad

Leyenda: **R** = se redefine (`create or replace` de la versión vigente); **F** = cambia la firma o el tipo de retorno
(`drop function if exists` + `create`); **N** = pieza nueva; **—** = no la toca. "F2-1" y "F2-2" son las Etapas 1 y 2 de
F2; desde D49, F2-2 son las cuentas secundarias y ya no es condicional. Todo lo que no es "—" es **PROPUESTA** de su
documento.

| Pieza vigente (archivo:línea) | F1 | F2-1 | F2-2 | F3 | Cruce |
|---|---|---|---|---|---|
| `bookings` (`schema.sql:157-191`) | `+staff_id`, FK compuesta, check `bookings_staff_required`, trigger `bookings_staff_guard`; `+charge_account_id` reservada (D50) | — | Llena `charge_account_id` | `+guest_id`, check `bookings_guest_app` | **Las tres** agregan o usan una columna de la tabla central |
| `bookings_no_overlap` (`schema.sql:189-191`) | Se reemplaza por `bookings_no_overlap_lane` | — | — | La usa sin tocarla | F3 tiene que depender del error, no del nombre (I-3) |
| `book_slot` (`comision_total.sql:29-143`) | F (`p_staff`) | — | R (cuenta y plazo) | Se parte en `book_slot_core` y envoltorio | **Las tres**, el cruce más delicado (I-1) |
| `slot_starts` / `slot_fits` (`mig/20261110240000_feriados_cerrados.sql:44-67`; `mig/20261101180000_turnos_duracion.sql:42-45`) | R, envoltorios del titular, y nuevas `staff_slot_*` | — | — | Las usa por el núcleo | — |
| `confirm_payment_core` (`cuenta_suspendida.sql:403-527`) | No la toca (usa `exclusion_violation`) | R (R-W1, `shared_account`) | R (plazo de la cuenta, `account_mismatch`) | No la toca (bloques protegidos fuera) | F2 la redefine dos veces; F3 depende de su contrato (I-4) |
| `checkout_open` (`mig/20261031120000_avisos_mp.sql:76-90`) | — | — | R (una cuenta por cobro) | La usa | — |
| `mp-create-preference` (`index.ts:1-88`) | — | R-C1 (idempotencia con la cuenta) | Cuenta de los turnos | Se extrae a `_shared/preferencia.ts` | Un solo lugar para elegir la cuenta (§2.2) |
| `provider_can_charge` (`mig/20261023215124_cobros.sql:70-74`) | — | — | R (`is_primary`) | — | Lo usan `book_slot` y `get_provider` |
| `get_provider` (`mig/20261110190000_eliminar_bloquear.sql:123-148`) | R (`staff`) | — | R (`services[].can_charge`, `mp_pct`) | — | Dos funcionalidades suman datos por servicio (I-5) |
| `provider_busy` (`mig/20261001000004_functions.sql:173-183`) | F (`staff_id`) | — | — | — | — |
| `block_days` (`functions.sql:852-893`) | F (`p_staff`, filtros por integrante) | — | — | R (marca `app` con `guest_id`) | Dos redefiniciones de la misma función (I-12) |
| `offer_slot` (`mig/20261107170000_mensajes_seguridad.sql:30-85`) | F (`p_staff`) | — | — | — | — |
| `notify_booking` (`eliminar_bloquear.sql:170-202`) | R opcional (`{profesional}`, F1-DA-8) | — | — | R (rama de invitado) | I-12 |
| `my_messages` (`mig/20261104190000_seguidores.sql:272`) | R (oferta con integrante) | — | — | Revisar `user_id` null | I-12 |
| `emails_due` (`mig/20261111140000_reservas_al_profesional.sql:102-157`) | — | R (`mp_linked`) | — | F (columna `guest`) | Una la extiende y otra le cambia el retorno (I-12) |
| `client_messages` / `email_outbox` (`schema.sql:335-342`; `mig/20261026033854_emails.sql:52-67`) y sus listas de `kind` (`client_messages_kind_check`, `mig/20261104190000_seguidores.sql:43-45`; `email_outbox_kind_check`, `reservas_al_profesional.sql:22-24`) | Nuevo `kind` en las dos listas (y en `push_outbox_kind_check`) si se avisa la reasignación (F1-DA-8) | `email_outbox_kind_check` + `mp_linked` (F2 §5.1) | — | `user_id` nullable y `+guest_id`; en la Etapa 2, `kind` nuevo si hay `move_booking` (F3 §2.7) | X-3, I-18 |
| `provider_notices` (kinds, `reservas_al_profesional.sql:18-21`) | — | `+mp_linked`; `mp_reconnect` por llave | — | — | — |
| `mp_accounts` (`cobros.sql:19-40`) | — | — | `is_primary`, `payout_term`, `label`, `confirmed_at` | — | F1 §19 propone otra cosa (I-2) |
| `cancel_by_client` (`functions.sql:370-390`) | — | — | — | Se parte en `cancel_client_core` | — |
| `cancel_by_provider` (`mig/20261101120000_cobro_d30.sql:315-350`) | No se toca | — | — | No se toca | Devuelve con la cuenta del pago (`refund_request`, `cobros.sql:259-288`) |
| `provider_teardown` (`mig/20261112120000_borrar_profesional.sql:45-64`) | No se toca (integrantes quedan) | — | Todas las activas a `refunds_only` (ya lo hace, `:61`) | Cancela también los turnos de invitado (los ve como `app`) | X-5 |
| Turnero de la app (`src/lib/turnero.js:119-235`) | `slotsFor(..., staff)`, día cerrado por integrante | — | `mpPctOf` por cuenta | — | Paridad D31 (`pruebas/e2e.js:207-217`) |
| Reserva en vivo (`src/api/live/admin.js:167-227`) | `p_staff`; `myHoldAt` por integrante (§3.5) | — | — | Camino aparte (`m-invitado.js`) | — |
| Perfil público y confirmación (`src/views/cliente/perfil.js`, `checkout.js`, `src/ui/picker.js`) | «¿Con quién?» | — | «Solo canje» por servicio | «Tus datos» | La misma pantalla recibe tres cambios |
| Panel · Agenda (`src/views/prestador/agenda.js`; `src/api/live/panel.js:31-84`) | Selector de integrante, `staff_id` | — | — | «Reservó sin cuenta», `guest_id` | `bookingFromDb` mapea las dos columnas |
| Perfil → Cobros (`src/views/prestador/perfil.js:149-191`) | — | `lost`, `expiring_at`, `cuenta_en_uso` | Lista de cuentas | — | — |
| Admin (`src/views/admin/revisar.js`, Comisión) | Opcional: cantidad de integrantes | Cuentas caídas, `shared_accounts` | Cuentas por negocio | Interruptor `guests_on` | — |
| Edge Functions nuevas | — | — | — | `guest-booking` | — |
| Demo (`src/demo/`) | Negocio con equipo | `S.mpSt` sembrado | Varias cuentas | Reserva de invitado de ejemplo | Paridad demo/vivo en las tres |

### 1.2 Dónde se cruzan (puntos calientes)

1. **El núcleo de la reserva.** Hoy `book_slot` hace todo en una función de unas 115 líneas (`comision_total.sql:29-143`): sesión (`:44`), antiabuso
   por `client_id` (`:56-61`), % de Mercado Pago del plazo del negocio (`:82`), secuencia D31 (`:101`), insert del hold y
   `exclusion_violation` → `slot_taken` (`:116-125`), «¿puede cobrar?» (`:130`). F1 le agrega el integrante y la
   prueba de candidatos, F2-2 la cuenta y su plazo, F3 la identidad del invitado. Las tres cosas tienen que convivir en
   **un** núcleo.
2. **La constraint de exclusión.** F1 la reemplaza. Para F3 y para `confirm_payment_core` (`:470-478`) lo único que
   importa es que el error siga siendo `exclusion_violation`.
3. **La transacción del pago.** `confirm_payment_core` corre `notify_booking(first_ok,'conf')` y `link_client` dentro de
   su transacción (`cuenta_suspendida.sql:522-525`), y los triggers de `refunds` (`refunds_late_notice` y
   `refunds_expired_notice`, `:530-582`) también. F3 agrega código ahí adentro (avisos al invitado), F2 redefine la
   función y F1 agrega un trigger en `bookings` que corre al confirmar. Si algo de eso tira un error,
   `confirm_payment` lo atrapa y deja el pago **en revisión, sin turno ni devolución hasta que actúe el admin**
   (`mig/20261025200359_cobros_revision.sql:56-68`).
4. **La elección de la cuenta que cobra.** Hoy pasa en tres lugares que suponen "la activa": `book_slot:130`,
   `mp-create-preference/index.ts:35` y el respaldo de `confirm_payment_core:415`. F3 duplica el camino de la
   preferencia (invitado) y F2-2 cambia la regla. Tiene que quedar en un lugar.
5. **Los avisos al cliente.** `notify_booking` sale si `client_id is null` (`eliminar_bloquear.sql:177`) y
   `client_messages.user_id` es `not null` (`schema.sql:338`). F3 abre el camino del invitado; F1 quiere un aviso nuevo
   (reasignación) y nombrar al integrante.
6. **El turnero de la app.** `slotsFor` (`src/lib/turnero.js:155-235`) tiene que dar lo mismo que la base. F1 lo pasa a
   "por integrante" y F2-2 cambia el % de MP que se muestra por servicio o por integrante.

### 1.3 Grafo de dependencias

```
                   ┌───────────────────────────────┐
                   │ Pruebas que faltan hoy (P0):  │
                   │ antiabuso, test_load, carrera │
                   └──────────────┬────────────────┘
                                  │
F2 Etapa 1 (después de D48) ──────┤   arregla R-W1, R-T1, R-T2… que ya existen
                                  ▼
            Refactor sin cambio de comportamiento (R0):
            book_slot_core + cancel_client_core + _shared/preferencia.ts
                    │
                    ▼
            F1 Etapa 1 (carril por integrante, p_staff en el núcleo,
            charge_account_id y charge_account_for reservados, D50) ──► F1 Etapa 2 (empleado con cuenta)
                    │
                    ▼
            F2 Etapa 2 = cuentas secundarias (D49): la regla dentro de charge_account_for; apagadas
                    │
                    ▼
            F3 Etapa 1 (guest_book sobre el núcleo con p_staff y la cuenta ya resuelta), apagada
                    │
                    ▼
            Cobro real de prueba (también secundarias) ─► prender secundarias y guests_on ─► F3 Etapa 2
```

---

## 2. Coherencia entre los documentos

### 2.1 Incoherencias detectadas y resolución única

La tercera columna resume el texto que tenía cada documento cuando se detectó la incoherencia; varios ya se corrigieron
después. La quinta dice, leída contra los documentos del 29/11, si el documento fuente ya está alineado con la resolución
o qué hay que editar (archivo:línea). La lista de pendientes está debajo de la tabla.

| # | Tema | Qué dice cada documento (cuando se detectó) | Resolución única (PROPUESTA) | Documento a corregir (verificado el 29/11) |
|---|---|---|---|---|
| **I-1** | Firma de `book_slot` y del núcleo | F1 §8.2: `drop` de la firma de 7 parámetros y `book_slot(…, p_staff bigint default null)` con 8. F3 §8.1: `book_slot` "misma firma", envoltorio de `book_slot_core(p_uid, p_guest, p_name, p_phone, p_need_charge, …)`, **sin integrante**. F2 §8.2: `book_slot` resuelve `charge_account_for(...)`. | **Un solo núcleo, hecho una vez** (§2.2.4). R0 crea `book_slot_core` **con la firma completa** de §2.2.4, sin cambio de comportamiento: `p_guest` y `p_staff` tienen que venir nulos (si no, `raise exception`), como dicen el plan (`plan-implementacion.md:467-470`) y F3 §8.1 (`funcionalidad-reservas-invitados.md:573-576`); `book_slot` queda con su firma de 7. F1 completa `p_staff` en el núcleo con `create or replace` de la **misma** firma y pasa `book_slot` a la de 8 (drop de la de 7 y create, como dice F1 §5.0.4). F3 completa `p_guest` igual y llama al núcleo con `p_staff`. F2-2 resuelve la cuenta **dentro** del núcleo, después de elegir el integrante. Desde F1, ninguna migración vuelve a crear la firma de 7. | **F1 §8.2** (`funcionalidad-empleados.md:437-445`): todavía redefine `book_slot` copiando la vigente, sin `book_slot_core` → «completa `p_staff` en el núcleo (misma firma) y pasa `book_slot` a la de 8». **F2 §2.2 y §8.2** (`funcionalidad-multiples-mercado-pago.md:287, 507`): «se resuelve en `book_slot`» → «en el núcleo, después de elegir el integrante». F3 §8.1 (`funcionalidad-reservas-invitados.md:573-583`) y el plan (`plan-implementacion.md:467-472`): ya alineados |
| **I-2** | Dónde se asigna la cuenta de MP a un integrante | F1 §19: `mp_accounts.staff_id` y `mp_accounts_one_active` pasa a `(provider_id, coalesce(staff_id,0))`. F2 §2.2 y §5.2: tabla cerrada `mp_assignments` (`service_id` o `staff_id`), `mp_accounts.is_primary` y `mp_accounts_one_primary`. | **El modelo de F2.** `mp_accounts` no recibe `staff_id`. Con las secundarias (F2-2, D49), `mp_assignments.staff_id` va con FK compuesta `(staff_id, provider_id) → provider_staff(id, provider_id)`, como las de F1 §5.1. Así no se asume una cuenta por empleado: varios integrantes pueden ir a la misma cuenta, o ninguno (la principal). | F1 §19 (`funcionalidad-empleados.md:732-734`): ya alineado. **F2 §5.2** (`funcionalidad-multiples-mercado-pago.md:424-426`): `mp_assignments.staff_id` sin la FK compuesta a `provider_staff`, y `mp_assignment_check` valida solo servicio y cuenta → sumar las dos. **F2 §8.2** (`funcionalidad-multiples-mercado-pago.md:514`): `mp_assign(p_service, p_account)` no deja asignar a un integrante → falta cómo (PROPUESTA de F2) |
| **I-3** | Constraint y turnero en F3 | F3 §5.4: «`bookings_no_overlap` queda igual»; §8.2: `slot_starts`, `slot_fits` y `next_free_slot` "no se tocan". F1 los reemplaza o redefine. | Se lee como "**F3 no los toca**". F3 depende solo de que el choque salga como `exclusion_violation` → `slot_taken`, que F1 garantiza (F1 §5.4). Las pruebas de F3 (§15: «dos invitados al mismo horario → `slot_taken`») corren sobre la constraint que esté vigente. | Ninguno: F3 §5.4 (`funcionalidad-reservas-invitados.md:498`) y §19 (`funcionalidad-reservas-invitados.md:1203-1204`) ya lo dicen así |
| **I-4** | `confirm_payment_core` | F3 §8.2 y §14.7 basan la seguridad del pago en que `confirm_payment_core` «no se toca». F2-1 la redefine (R-W1) y F2-2 otra vez. F1 dice que no la redefine. | F3 sigue sin tocarla. **Contrato que toda redefinición tiene que mantener** (va como invariante, §5): `link_client` solo con `uid` no nulo (`:523`); `notify_booking(first_ok,'conf')` una vez (`:524`); el choque de un hold vencido sale `slot_taken` (`:470-478`). La prueba de F3 «aviso de invitado que falla a propósito» se corre también contra la versión de F2. | Ninguno: F3 §19 (`funcionalidad-reservas-invitados.md:1216-1217`) ya pide correr la prueba contra la versión de F2; el contrato está en `plan-implementacion.md` §1.4 |
| **I-5** | «¿Puede cobrar?» con equipo y varias cuentas | F1 §19: «`book_slot` tendría que exigir que el integrante elegido pueda cobrar, y «Cualquiera» limitarse a los que pueden». F2 §2.2: `get_provider` marca `services[].can_charge` y un servicio sin cuenta queda «solo canje». | Con F2-2 la cuenta depende de **(servicio, integrante)**, no solo del servicio. `get_provider` lo da por integrante (`staff[].services[] = {id, can_charge, mp_pct}`). Con integrante elegido y cuenta que no cobra: `provider_mp_not_connected`, sin respaldo (F2-2). Con «Cualquiera»: la cuenta sale de la regla de D49 (§2.2.3), no del candidato; qué pasa si esa cuenta no puede cobrar es F2-2 (F2 §18.2). El precio con «Cualquiera» es la decisión X-1. Mientras las secundarias estén apagadas, cobra la principal. | F1 §19 (`funcionalidad-empleados.md:737`): ya alineado. **F2 §2.2 y §8.2** (`funcionalidad-multiples-mercado-pago.md:294-297, 508`): `services[].can_charge` y `mp_pct` → por (servicio, integrante) |
| **I-6** | `S.staff` con dos sentidos (interno de F1) | F1 §10.2: `S.staff` = integrante elegido al reservar. F1 §10.3: `S.staff = {id, pid, name}` = empleado con sesión (Etapa 2). | `S.staffPick` (elección del cliente, en `src/state.js`) y `S.staffMe` (sesión del empleado, Etapa 2). | Ninguno: F1 §10.1 (`funcionalidad-empleados.md:520`) ya usa `S.staffPick` y `S.staffMe` |
| **I-7** | Numeración de decisiones | AUD usa DA-1…DA-14 y F1 usa DA-1…DA-26 con otros temas (AUD-DA-1 = cuenta de MP en dos negocios; F1-DA-1 = D31 por integrante). F2 y F3 numeran §18 desde 1. | Prefijos (`F1-DA-n`, `F2-n`, `F3-n`, `AUD-DA-n`) y, al tomarlas, registrarlas como **D48 en adelante** en `docs/01-decisiones.md` (lo pide F3-21). | AUD (`auditoria-estado-actual.md:18, 911-913`), F1 (`funcionalidad-empleados.md:16`), F3 (`funcionalidad-reservas-invitados.md:1084`) y el plan (`plan-implementacion.md:22-23`): ya alineados. **F2**: sin nota de prefijos; se cita como «§18.n» (por ejemplo `funcionalidad-multiples-mercado-pago.md:211`) → sumar que afuera son `F2-n` |
| **I-8** | Cliente bloqueado (D45) que reserva como invitado | AUD-DA-10: bloquear también por email o celular, con `no_slots`. F3-12: aceptar el hueco en la Etapa 1, con `guests_ok` como salida, y evaluar (b) con uso real. | **F3-12 (a)** para la Etapa 1, y AUD-DA-10 pasa a la Etapa 2. D45 dice «Bloquear (solo a quien tiene cuenta …)» (`docs/01-decisiones.md:51`) y `client_blocks` es por `user_id` (`eliminar_bloquear.sql:25-30`). Bloquear por contacto es una regla nueva, que también se esquiva con otro celular (F3 §16.11). Queda en X-4. | Ninguno: AUD-DA-10 (`auditoria-estado-actual.md:928`) ya está tachada con remisión a IMP; F3-12 (`funcionalidad-reservas-invitados.md:1134`) coincide |
| **I-9** | ¿Reasignar necesita "mover turnos"? | AUD-DA-5: «Reasignar necesita mover turnos (F02), que no existe». F1 §8.3: `booking_reassign` cambia **solo el integrante**, mismo horario, precio y pago. | Son cosas distintas: `booking_reassign` (mismo horario, otro integrante) no es `move_booking` (otro horario, F02, `docs/00-estado-y-hallazgos.md:391-398`). La reasignación entra en F1 Etapa 1; mover sigue fuera de alcance. | Ninguno: AUD-DA-5 (`auditoria-estado-actual.md:923`) ya está tachada (IMP I-9) |
| **I-10** | Pasar las reservas de invitado a una cuenta | AUD-DA-12: «adopción por email verificado». F3-14 (a): solo desde el enlace (token), con sesión y el mismo email confirmado; (b) suma las de `email_verified_at`; (c) por email sin verificar, descartada. | **F3-14 (a).** AUD-DA-12 se lee como (b), que queda como opción. | Ninguno: AUD-DA-12 (`auditoria-estado-actual.md:930`) ya remite a F3-14 (a) |
| **I-11** | El integrante en la reserva del invitado | F1 §19: la función del invitado «recibe `p_staff` con las mismas reglas». F3 §8.3: el cuerpo de `guest-booking` no tiene `staff`, y `guest_book` no tiene `p_staff`. | `guest-booking` recibe `staff` (id o `null` = «Cualquiera») y `guest_book(…, p_staff bigint default null)` lo pasa al núcleo **sin lógica propia**. La URL lleva `con=` (F1 §10.1) junto a `sin-cuenta=1` (F3 §2.2). | Ninguno: F3 §8.1 (`funcionalidad-reservas-invitados.md:583`) y §8.3 (`funcionalidad-reservas-invitados.md:652`) ya llevan `p_staff` y `staff` |
| **I-12** | Funciones que redefinen dos funcionalidades | `block_days` (F1 firma nueva; F3 marca `app`), `notify_booking` (F1 opcional; F3), `my_messages` (F1; F3), `emails_due` (F2-1 la extiende; F3 cambia el retorno), `push_due` (F2-1; F1-DA-8 si hay aviso nuevo), `get_provider` (F1; F2-2). | **Regla de fusión:** cada migración copia la versión **vigente en ese momento** (la última que la redefine) y cambia solo lo suyo. Orden fijo (§6), con D52: D48 → F2-1 → R0 → F1 → F2-2 (secundarias) → F3. Prueba en `test_cobros.py` del patrón de las dos corridas (`pruebas/test_cobros.py:958-975`), más una sola sobrecarga en `pg_proc` por nombre. | Ninguno (F3 §19 la aplica, `funcionalidad-reservas-invitados.md:1209, 1216`). La regla se extiende a las listas de `kind` en I-18 |
| **I-13** | Mensaje que sale de `mp-create-preference` para invitados | F2 §19: «`mp-create-preference` sin sesión tiene que leer la cuenta…». F3 §8.3: `mp-create-preference` **sigue exigiendo sesión**; el invitado va por `guest-booking`, y las dos comparten `_shared/preferencia.ts`. | **F3.** `mp-create-preference` no se abre sin sesión. La regla de la cuenta vive en `_shared/preferencia.ts` (y en la base), y la usan los dos caminos. | Ninguno: F2 §8.2 (`funcionalidad-multiples-mercado-pago.md:518`) y §19 (`funcionalidad-multiples-mercado-pago.md:792`) ya remiten a I-13 |
| **I-14** | Avisos de reasignación para invitados | F1-DA-8 (a): aviso nuevo al cliente (nuevos `kind`) y «al invitado le llega por el email que defina F3». F3 §8.2: para invitados, solo `conf`, `r24` y `cancel`. | Si se aprueba F1-DA-8 (a), el `kind` nuevo entra también en la lista de los invitados, porque es de una reserva pagada (el mismo criterio de F3-2). Queda en X-3. | **F3 §8.2** (`funcionalidad-reservas-invitados.md:628`): «para invitados, solo `conf`, `r24` y `cancel`» → sumar «y el `kind` de reasignación si se aprueban F1-DA-8 (a) y X-3 (a)». F1 (`funcionalidad-empleados.md:693`) ya remite a X-3 |
| **I-15** | Tope de holds de invitados por negocio con equipo | F3-4: «3 holds de invitado vivos por negocio». F1: un negocio puede tener hasta 20 integrantes (F1-DA-3). | Sin decidir, un tope fijo por negocio deja el canal de invitados de un negocio con 8 agendas con la misma capacidad que uno de una persona. Queda en X-2. | **F3-4** (`funcionalidad-reservas-invitados.md:1101`): «3 holds de invitado vivos por negocio», sin el caso de un negocio con equipo → remitir a X-2 |
| **I-16** | El precio con «Cualquiera» si cada cuenta tiene su plazo | F1-DA-4: «Cualquiera» lo resuelve la base al reservar. F2-7: plazo de acreditación por cuenta. El costo de MP entra en el total (`charge_parts`, `comision_total.sql:114-115`) y queda en el turno (`mp_fee_pct`, `:120`). | Con F2-2, dos candidatos con cuentas de distinto plazo dan **totales distintos** para el mismo horario, y el cliente ya vio un total en la confirmación (C52, `src/lib/precios.js:9-11`). Queda en X-1. Mientras las secundarias estén apagadas no pasa; con D49 la cuenta de «Cualquiera» además depende de si la principal está libre (§2.2.3). | F1 §19 (`funcionalidad-empleados.md:737`) ya remite a X-1. **F2-7** (`funcionalidad-multiples-mercado-pago.md:759-760`): plazo por cuenta sin el efecto sobre «Cualquiera» → remitir a X-1 |
| **I-17** | Qué ve el empleado de un invitado | F3 §11: «Empleado (F1): ve el turno de invitado como cualquier otro, con los permisos de F1». F1-DA-11: el empleado ve la agenda «sin teléfono ni notas». | Son coherentes, pero hay que dejarlo dicho: con la recomendación de F1-DA-11, en la Etapa 2 de F1 `staff_agenda` no devuelve `client_phone` ni nada de `booking_guests`; y el email del invitado no lo ve nadie del negocio (F3 §2.3). | **F3 §19** (`funcionalidad-reservas-invitados.md:1208`): «nombre y celular, nunca email» choca con la recomendación de F1-DA-11 (`funcionalidad-empleados.md:707`, sin teléfono) → «lo que decida F1-DA-11 (recomendado: nombre, sin celular ni email)». **F1 §8.6 y §12** (`funcionalidad-empleados.md:475, 576`): sumar que `staff_agenda` no lee `booking_guests` |
| **I-18** | Listas de `kind` de los avisos, que recrean varias funcionalidades | F2 §5.1 (`funcionalidad-multiples-mercado-pago.md:377-381`) recrea `email_outbox_kind_check` con `mp_linked` y advierte que, si falta, el insert del trigger deshace `mp_connect` y no se conecta ninguna cuenta. F1-DA-8 (a) (`funcionalidad-empleados.md:704`) pide «nuevos `kind` en `client_messages`, `email_outbox`, `push_outbox`» sin nombrar los checks. F3 §2.7 (`funcionalidad-reservas-invitados.md:349-350`) pide otro `kind` para `move_booking`. Este documento no listaba el check en F2-1 (§1.1 y §6). | Cada check es **una lista completa** que se recrea con `drop constraint if exists` + `add constraint`. Vigentes: `client_messages_kind_check` (`mig/20261104190000_seguidores.sql:43-45`), `email_outbox_kind_check` (`reservas_al_profesional.sql:22-24`) y `push_outbox_kind_check` (`mig/20261112130000_avisos_solos.sql:86-89`, que quedó `not valid`, AUD B-16). La regla de fusión de I-12 vale también para estas listas: cada migración parte de la lista **vigente en ese momento** y suma solo lo suyo, con el orden fijo de §6. Si una copia una lista vieja, borra el `kind` de otro bloque y el insert de ese aviso falla dentro de la transacción que lo dispara (para `mp_linked`, `mp_connect`). Va como invariante (§5, punto 13) y como prueba: un insert por cada `kind` de cada bloque (F2 §15 ya la pide para `mp_linked`, `funcionalidad-multiples-mercado-pago.md:642-644`). | Plan, bloque 1 (`plan-implementacion.md:394-401`): ya alineado. **F1-DA-8** (`funcionalidad-empleados.md:704`): nombrar los tres checks y la regla de fusión. Este documento: corregido en §1.1, §5 y §6 |

**Pendientes de edición en los documentos fuente.** Lo que manda es la columna «Resolución única», pero mientras los otros
documentos conserven el texto viejo, quien los lea por separado va a implementar lo contradictorio. Este documento no los
edita; quedan para quien los mantenga, antes del bloque que corresponda (§6):

| Documento | Lugar | Cambio | Incoherencia | Antes del bloque |
|---|---|---|---|---|
| F1 | §8.2 (`funcionalidad-empleados.md:437-445`) | `book_slot` deja de ser una copia de la vigente: F1 completa `p_staff` en `book_slot_core` (misma firma) y `book_slot` pasa a la firma de 8 como envoltorio | I-1 | 3 |
| F1 | §8.6 y §12 (`funcionalidad-empleados.md:475, 576`) | `staff_agenda` no lee `booking_guests` ni el email del invitado | I-17 | 9 |
| F1 | F1-DA-8 (`funcionalidad-empleados.md:704`) | Nombrar `client_messages_kind_check`, `email_outbox_kind_check` y `push_outbox_kind_check`, y la regla de fusión | I-18 | 3 |
| F2 | §2.2 (`funcionalidad-multiples-mercado-pago.md:287, 294-297`) | La cuenta se resuelve en el núcleo, después de elegir el integrante; «¿puede cobrar?» por (servicio, integrante) | I-1, I-5 | 3d |
| F2 | §5.2 (`funcionalidad-multiples-mercado-pago.md:424-426`) | FK compuesta `(staff_id, provider_id) → provider_staff(id, provider_id)` y `mp_assignment_check` que valide también al integrante | I-2 | 3d |
| F2 | §8.2 (`funcionalidad-multiples-mercado-pago.md:507-508, 514`) | Filas de `book_slot` (→ núcleo), `get_provider` (por integrante) y `mp_assign` (falta la asignación a un integrante) | I-1, I-2, I-5 | 3d |
| F2 | Encabezado y §18.7 (`funcionalidad-multiples-mercado-pago.md:759-760`) | Nota de prefijos (`F2-n`); remisión a X-1 | I-7, I-16 | 0 |
| F3 | §8.2 (`funcionalidad-reservas-invitados.md:628`) | Lista de `kind` del invitado: sumar el de reasignación si se aprueban F1-DA-8 (a) y X-3 (a) | I-14 | 4 |
| F3 | §18.4 (`funcionalidad-reservas-invitados.md:1101`) | Remitir a X-2 para negocios con equipo | I-15 | 0 |
| F3 | §19 (`funcionalidad-reservas-invitados.md:1208`) | «nombre y celular» → lo que decida F1-DA-11 (recomendado: nombre, sin celular ni email) | I-17 | 9 |

AUD y el plan no tienen pendientes por estas incoherencias: AUD-DA-5, AUD-DA-10 y AUD-DA-12 ya remiten a IMP
(`auditoria-estado-actual.md:923, 928, 930`), y el plan ya trae la firma completa del núcleo (`plan-implementacion.md:467-470`)
y `email_outbox_kind_check` en el bloque 1 (`:397-401`). Los documentos se siguen editando: las líneas citadas son las del
29/11 y hay que volver a mirarlas antes de cada bloque.

### 2.2 Modelo unificado (PROPUESTA)

**2.2.1 La reserva lleva a lo sumo cuatro "quiénes", cada uno en un solo lugar**

| Dato | Columna | Quién la escribe | Nulo significa |
|---|---|---|---|
| Negocio | `bookings.provider_id` (existe, `schema.sql:159`) | El núcleo, o el insert manual con `bookings_manual` (`security.sql:135-138`) | Nunca nulo |
| Integrante (F1) | `bookings.staff_id` | El núcleo y `booking_reassign`; en los manuales, la app (grant por columna) o el trigger `bookings_staff_guard` | Bloqueo de todo el local (solo `source='block'`, check `bookings_staff_required`) |
| Cliente con cuenta | `bookings.client_id` (existe, `schema.sql:161`) | `book_slot` (`comision_total.sql:117-121`) | Manual, bloqueo, cuenta borrada (`functions.sql:559-572`) **o invitado** |
| Invitado (F3) | `bookings.guest_id` → `booking_guests` | El núcleo, llamado desde `guest_book` | No es invitado |
| Cuenta que cobra (columna desde F1, D50; varias cuentas con las secundarias, D49) | `bookings.charge_account_id` → `mp_accounts` | Solo el núcleo, con `charge_account_for` | La principal (compatibilidad con los holds y los turnos viejos, y todo turno mientras las secundarias estén apagadas) |

Checks que se combinan sin chocar:
- `bookings_staff_required`: `source = 'block' or staff_id is not null` (F1 §5.4);
- `bookings_guest_app`: `guest_id is null or (source = 'app' and client_id is null)` (F3 §5.4).

Un turno de invitado con integrante cumple las dos. `charge_account_id` y `staff_id` son independientes: la cuenta que
cobra puede no ser la del integrante que atiende (§2.2.3). Un turno de invitado **nunca** tiene `client_id` y una cuenta nunca
tiene `guest_id`: eso hace que «Cliente eliminado» (`app` + `client_id null` + `guest_id null`) siga siendo
distinguible (F3 §1.1).

**2.2.2 Cómo se identifica al cliente**
- **Con cuenta:** `auth.uid()` → `bookings.client_id`; ficha `provider_clients` por `link_client`
  (`functions.sql:186-196`), que hoy adopta una ficha sin `user_id` **por nombre** (`:190-191`).
- **Invitado:** `booking_guests` es el contacto de **una** reserva en **un** negocio. No identifica a la persona entre
  reservas (F3 §6). La autorización es el token (sha256 en `guest_links`), nunca el id del turno ni `auth.uid()`. La
  ficha del negocio sale de `link_guest_client` (nombre **y** celular normalizado) y queda en
  `booking_guests.provider_client_id`.
- **Cruce que ningún documento cierra:** `link_client` puede adoptar por nombre la ficha que se creó para un invitado
  (es `user_id null`, `functions.sql:190`), y entonces a una cuenta "Juan Pérez" se le pega el historial de otro "Juan
  Pérez" invitado. **PROPUESTA (técnica, sin regla de negocio nueva):** en `link_client`, no adoptar fichas que figuran
  en algún `booking_guests.provider_client_id` (un `not exists` en el `update` de `:190-191`). La adopción de esas
  fichas queda para `claim_guest_bookings` (F3 Etapa 2), que exige el token.
- **Empleado con cuenta (F1 Etapa 2):** es una cuenta de cliente (`is_business_account` solo mira `owner_id`,
  `mig/20261102150000_cuentas_separadas.sql:14-19`). Su vínculo es `provider_staff.user_id`, nunca `my_provider()`.

**2.2.3 La cuenta que cobra: un solo lugar**
- **Hasta F1 (F2-1 y D50):** la cuenta activa del negocio, como hoy (`mp_accounts_one_active`, `cobros.sql:36`). F1
  ya crea `bookings.charge_account_id` (null = la principal) y la única función que la resuelve,
  `charge_account_for(p_provider, p_service, p_pick, p_staff, p_starts, p_ends, p_ignore)`, con la firma completa que pide
  F2, que en F1 devuelve siempre el id de la cuenta principal (la activa) y el núcleo lo guarda en el turno. No depende del integrante, del servicio ni de si el cliente es invitado.
- **Cuentas secundarias (F2-2, decidido por el cliente en D49; ya no es condicional):** el cuerpo de
  `charge_account_for` aplica la regla de D49 dentro del núcleo, **después** de elegir el integrante, y la cuenta queda
  fija en el turno antes de pagar (una preferencia se crea con la llave de una sola cuenta). Reemplaza la prioridad
  «integrante > servicio > principal» de F2-4:
  - turno reservado con un integrante con secundaria confirmada (Pablo) → la cuenta de Pablo;
  - turno con la principal (Andrea), o con «Cualquiera» y la principal libre → la principal;
  - «Cualquiera» con la principal bloqueada y una secundaria libre → esa secundaria;
  - todos bloqueados → el horario no se ofrece;
  - varias secundarias libres con la principal bloqueada → la que menos turnos tenga ese día, **pendiente de confirmar**
    (F1-DA-28: una sola regla, «menos turnos» o «menos minutos», para esto y para «Cualquiera»);
  - abiertas: integrante sin secundaria conectada, o con la secundaria sin confirmar o revocada (F2 §18.2: la principal o
    sin seña online; nunca un respaldo silencioso), «Cualquiera» en un servicio que la principal no hace (F1-DA-29) y la
    serie con «Cualquiera» (F2 §18.14, recomendado: la cuenta del primer turno).
  El precio (seña + comisión + costo de MP del plazo) se calcula con la cuenta que cobra. Mientras
  `app_settings.secondary_accounts_on` esté apagado (hasta el cobro real de prueba), la función devuelve la principal.
- **La cuenta que cobra puede no ser la del integrante que atiende.** Con «Cualquiera» y la principal libre, la plata va
  a la principal, pero quién atiende lo decide F1-DA-4 (abierta). Si «Cualquiera» le da el turno a otra persona, el turno
  y la plata quedan en personas distintas: por eso `charge_account_id` es una columna aparte de `staff_id`. Si
  «Cualquiera» asigna primero a la principal cuando está libre (recomendación, la decide el cliente), coinciden siempre.
- La Edge Function **nunca elige**: `_shared/preferencia.ts` lee la cuenta de los turnos (`charge_account_id` o la
  principal) y exige que sea la misma en todos (`checkout_open` con `bad_checkout`, F2 §8.2). Así vale igual para
  `mp-create-preference` y para `guest-booking`.

**2.2.4 Firma única del núcleo (PROPUESTA)**

```
book_slot_core(p_uid uuid, p_guest bigint, p_name text, p_phone text, p_need_charge boolean,
               p_service bigint, p_start timestamptz, p_repeat_weeks int, p_extra int, p_pay text,
               p_addons bigint[], p_intake jsonb, p_staff bigint)            -- sin grant para nadie
book_slot(p_service, p_start, p_repeat_weeks, p_extra, p_pay, p_addons, p_intake, p_staff default null)   -- authenticated
guest_book(p_request uuid, p_service, p_start, p_pay, p_addons, p_intake, p_first, p_last, p_phone, p_email,
           p_staff bigint default null)                                      -- solo service_role
```

Orden interno del núcleo, que respeta lo que cada documento ya diseñó:
1. Validaciones de entrada de hoy (`comision_total.sql:45-54`). El antiabuso por `client_id` corre solo con `p_uid`
   (F3); los límites del invitado ya los aplicó `guest_book` con sus candados.
2. Adicionales e intake, como hoy (`:63-80`).
3. Elección del integrante (F1 §8.2): explícito y validado, el único del servicio o la lista de candidatos de
   «Cualquiera».
4. Por candidato: cuenta con `charge_account_for` (regla de D49, que con «Cualquiera» mira si la principal está libre y
   no solo al candidato; en F1, la principal), % de MP del plazo de esa cuenta, `charge_parts`, insert del hold con
   `staff_id`, `guest_id` y `charge_account_id`, en un subbloque que ante `exclusion_violation` pasa al siguiente candidato
   (F1 §8.2).
5. «¿Puede cobrar?» (`:130`): con las secundarias, por la cuenta resuelta.
6. Total 0 (`:133-139`): solo cuentas, porque `p_need_charge` lo frena antes del insert para invitados (F3 §2.5).

Con un negocio de una persona, una cuenta y un cliente con cuenta, cada paso da lo mismo que hoy.

---

## 3. Casos obligatorios

### Caso 1 · Cliente sin cuenta reserva un servicio que hace un empleado específico

**Supuestos:** F1 Etapa 1 y F3 Etapa 1 desplegadas, `guests_on = true` y `guests_ok = true` (si existe, F3-5), servicio
de precio > 0. Todo es **PROPUESTA** salvo lo citado.

**Flujo**
1. El cliente abre el perfil público. `get_provider` (hoy `eliminar_bloquear.sql:123-148`) trae además `staff` con los
   servicios de cada integrante (F1 §8.1).
2. Elige el servicio y, en «¿Con quién?» (F1 §10.2), a Lucía. Ve el turnero de Lucía: `slotsFor(..., staff)` contra sus
   ocupados y los bloqueos de todo el local que da `provider_busy` con `staff_id` (F1 §8.1).
3. Toca «Reservar». No tiene sesión: la ventana de ingreso (`src/ui/ingreso.js`) suma «Reservar sin cuenta» (F3 §2.2).
4. Va a `/<slug>/reservar?servicio=…&dia=…&hora=…&con=<id de Lucía>&sin-cuenta=1`. El modo y el integrante viajan en la
   URL: sobreviven a una recarga (F3 §2.2.3; F1 §10.1).
5. Completa «Tus datos», sin CAPTCHA (D51). La app genera un `request_id` y lo guarda en `sessionStorage`.
6. `guest-booking` (`action:"book"`): `guest_book(..., p_staff = Lucía)` → `book_slot_core`.
   El núcleo valida que Lucía esté activa, sea del negocio y haga el servicio, y que el horario esté en **su**
   secuencia D31 (`staff_slot_fits`). Resuelve la cuenta que cobra con `charge_account_for` (la de Lucía si tiene
   secundaria confirmada, D49; si no, según F2 §18.2) e inserta el hold con `staff_id`, `guest_id`,
   `charge_account_id` y `client_id = null`.
7. La misma Edge Function abre la preferencia (`_shared/preferencia.ts`) y devuelve `init_point`, el token de regreso y
   el enlace del navegador. La app guarda el enlace en `localStorage tt_reserva` y va a Mercado Pago.
8. Sigue el Caso 3 (pago, vuelta, confirmación, email).

**Datos que quedan registrados**

| Tabla | Columnas | Cuándo |
|---|---|---|
| `booking_guests` | `provider_id`, `request_id`, `first_name`, `last_name`, `phone` (solo dígitos), `email`, `email_key` | En `guest_book` |
| `bookings` | `source='app'`, `status='hold'`, `staff_id`, `guest_id`, `client_id=null`, `client_name` = `left(nombre+apellido, 80)`, `client_phone`, `price`, `deposit`, `client_fee`, `mp_fee`, `mp_fee_pct`, `hold_expires_at = now()+10 min`, `intake` | En el núcleo |
| `guest_links` | `token_hash`, `via='browser'`, `expires_at` | En `guest_book` |
| `mp_checkouts` | `token_hash`, `booking_ids`, `provider_id`, `mp_account_id` (existe: columna en `avisos_mp.sql:55`, insert de `checkout_open` en `:87-88`) | En `checkout_open` |
| `bookings.mp_preference_id` | id de la preferencia | Después de crearla (`mp-create-preference/index.ts:79`, se mantiene en `preferencia.ts`) |

**Validaciones y bloqueos en la base**
- `guests_off` si el interruptor está apagado. Sin CAPTCHA (D51): el freno son la seña obligatoria, los límites y el
  hold de 10 minutos.
- `bad_guest_name` / `bad_guest_phone` / `bad_guest_email`; `bad_pay` con `reward`; sin series (`p_extra = 0`).
- `guest_needs_deposit` **antes del insert** si la seña da 0 (F3-3).
- Límites con candados en orden fijo (provider → email_key → celular) → `guest_limit` (F3 §2.5), con los valores de
  D51 (F3-4 y X-2 (b); el máximo por negocio, pendiente).
- `staff_not_available` si Lucía no está activa, no es del negocio o no hace el servicio (F1 §8.2). La FK compuesta
  `(staff_id, provider_id)` frena igual cualquier insert con un integrante de otro negocio (F1 §5.2).
- `slot_not_available` (fuera de su secuencia, aviso mínimo, días adelante, feriado cerrado; `comision_total.sql:101-107`).
- `slot_taken` si Lucía se ocupa en ese momento (`bookings_no_overlap_lane`, Caso 5).
- `provider_not_available` / `online_booking_off` (`comision_total.sql:51-54`); `provider_mp_not_connected` (`:130`).

**Qué ve cada actor**
- **Invitado:** «Con Lucía» en la confirmación, MP, la vuelta con «Ver mi reserva», el email y `/turnos#token` con el
  nombre del integrante (`guest_reservation` suma `staff_name`, como `my_bookings` en F1 §8.4).
- **Dueño:** en la Agenda, en la columna de Lucía, «Reservó sin cuenta», nombre, apellido y celular, sin email (F3 §11).
  El aviso de reserva nueva le llega cuando se confirma, como hoy (`bookings_provider_notice`,
  `reservas_al_profesional.sql:34-56`), que usa `client_name` y anda sin cuenta.
- **Lucía (F1 Etapa 2):** su turno en `staff_agenda`, sin teléfono (I-17).
- **Admin:** nada nuevo.

**Riesgos y mitigación**
- *Cliente viejo en caché sin `con=`*: la base aplica «Cualquiera» o `staff_required` (F1 §16.7). No toca dinero.
- *Lucía desactivada entre que se mira y se reserva*: `staff_not_available`. El hold no se crea.
- *El invitado pierde la pestaña antes de pagar*: el mismo `request_id` devuelve los mismos `booking_ids` y otro enlace
  del navegador, sin gastar límites (F3 §2.5). Un invitado no tiene `myHoldAt` (`src/api/live/admin.js:229-240`, es por
  sesión).
- *Email mal escrito*: el email repetido en pantalla y el enlace del navegador (F3 §16.5).

### Caso 2 · Profesional con varios empleados: qué cuenta de MP recibe el pago

**Desde el 4/12/2026 el cliente eligió varias cuentas (D49)**, en lugar de la recomendación de F2 («una sola cuenta por
negocio + liquidación interna», F2-1 (a)). Lo que sigue describe primero lo que hay hasta las cuentas secundarias
(F2 Etapa 1, «B reforzada», y F1), donde hay **una sola cuenta que cobra por negocio**, cualquiera sea el empleado o el
servicio: `mp_accounts_one_active` (`cobros.sql:36`), `provider_can_charge` (`:70-74`) y `activeAccount` en
`mp-create-preference/index.ts:35`. Después, la regla de D49. La liquidación interna (F2 C3) probablemente ya no haga
falta.

**Flujo (Etapa 1, y mientras las secundarias estén apagadas)**
1. Cualquier reserva de Mari (con cuenta o invitado, con Lucía, Mara o «Cualquiera») crea el hold con el % de MP del
   plazo del negocio (`comision_total.sql:82`).
2. La preferencia se crea con la llave de la cuenta activa; `notification_url` lleva `?provider=&account=`
   (`mp-create-preference/index.ts:62`). La referencia de «Crear preferencia» pide https y hasta 248 caracteres, y no
   valida la URL (MP-10 confirmada, §8.1); la de TuTiempo ronda los 110. El `source_news=webhooks` que también lleva no
   figura en la doc oficial revisada, que solo documenta `source_news=ipn`
   (https://www.mercadopago.com.ar/developers/es/docs/your-integrations/notifications/ipn): se sostiene por lo
   observado en producción, y el manejo de `ipn_ignored` de `mp-webhook` no se saca.
   Que la preferencia tenga **un solo cobrador** (el dueño de la llave) es una deducción, no una frase de la doc: la
   guía de marketplace pide crearla con el token de cada vendedor y la respuesta trae un único `collector_id` (MP-7
   parcial, §8.1).
3. `confirm_payment_core` registra `payments.mp_account_id = acct` (`cuenta_suspendida.sql:450-453`) y, con R-W1
   arreglado (F2 §2.1.1), el negocio sale de los turnos aunque la cuenta esté en dos negocios.
4. La devolución, si hay, sale de la cuenta **del pago** (`refund_request`, `cobros.sql:259-288`: la cuenta del pago se
   lee en `:270` y se guarda en el insert de `refunds`, con `mp_account_id`, en `:279-283`). Del lado de MP, la
   devolución de un pago con `marketplace_fee` se descuenta **en proporción** de la cuenta del vendedor y de la de
   TuTiempo, y necesita saldo en la cuenta del vendedor; si no hay, el marketplace devuelve su parte y decide qué hace
   con el resto (MP-12b y MP-12c confirmadas; doc de MP,
   https://www.mercadopago.com.ar/developers/es/docs/split-payments/split-1-1/integration-configuration/integrate-marketplace,
   consultada el 29/11/2026). No cambia el diseño de este documento; qué hace TuTiempo cuando el vendedor no tiene
   saldo no figura en F2 §18.11 ni en D08 y no se decide acá.

**Con las cuentas secundarias (F2 Etapa 2, D49; PROPUESTA en su forma, decidida en su regla):**
1. Andrea es la principal (la dueña). Vincula a Pablo: Pablo conecta **su propio** Mercado Pago por OAuth
   (`mp_oauth_states.target` = su integrante) y Andrea lo confirma desde su panel (`mp_confirm`) antes de que cobre. La
   secundaria queda asignada al integrante en `mp_assignments` (nunca `mp_accounts.staff_id`, I-2). La asignación por
   servicio de F2 §5.2 no la usa la regla de D49.
2. Al reservar, el núcleo elige el integrante y después la cuenta con la regla de D49 (§2.2.3):
   - turno con Pablo → la cuenta de Pablo;
   - turno con Andrea, o con «Cualquiera» y Andrea libre → Andrea, **aunque el turno lo termine atendiendo Pablo** si
     F1-DA-4 lo asigna así (la cuenta que cobra no es la del integrante que atiende);
   - Andrea bloqueada y Pablo libre → Pablo; los dos bloqueados → el horario no se ofrece;
   - varias secundarias libres con Andrea bloqueada → la de menos turnos ese día (pendiente, F1-DA-28);
   - integrante sin secundaria o con la secundaria sin confirmar o revocada → abierta (F2 §18.2).
3. Queda en `bookings.charge_account_id` (null = principal), fija antes de pagar, con el plazo de **esa** cuenta
   (`mp_accounts.payout_term` o el del negocio) en `mp_fee_pct`: el precio se calcula con la cuenta que cobra.
4. `checkout_open` exige una sola cuenta por cobro. Una serie es del mismo servicio y del mismo integrante (F1-DA-20);
   con «Cualquiera», toda la serie con la cuenta del primer turno (F2 §18.14, recomendado).
5. `confirm_payment_core` compara la comisión con el plazo de `acct` y marca `account_mismatch` si el aviso es de otra
   cuenta del mismo negocio (F2 §8.2).

**Datos que quedan registrados:** `mp_assignments` (quién, qué, cuándo, `created_by`), `mp_account_log`
(`assign`/`unassign`/`confirm`, F2 §5.1), `bookings.charge_account_id`, `mp_checkouts.mp_account_id`,
`payments.mp_account_id`, `refunds.mp_account_id` (los tres de hoy, `cobros.sql:81,127`; `avisos_mp.sql:55`).

**Validaciones y bloqueos:** `mp_assignment_check` (mismo negocio, cuenta activa y confirmada); la secundaria sin
confirmar no cobra; no se da de baja a un integrante ni se desconecta su Mercado Pago con turnos pagados a futuro
(`staff_has_paid_bookings`, `account_has_paid_bookings`, D49); con `app_settings.secondary_accounts_on` apagado, todo
cobra en la principal; `provider_mp_not_connected` sin respaldo; `bad_checkout` con cuentas mezcladas;
`collector_id === mp_user_id` (`supabase/functions/_shared/pago.ts:42-52`); `primary_required` al desconectar.

**Qué ve cada actor**
- **Cliente o invitado:** nada sobre cuentas. Si la cuenta de ese (servicio, integrante) no cobra: «solo canje» o
  `provider_mp_not_connected` («Este profesional todavía no toma turnos online», `src/lib/errores.js:56`). Nunca
  `no_slots`, que es de D45.
- **Dueño (la principal):** lista de cuentas, secundarias para confirmar, en qué cuenta se cobró cada turno y aviso en la
  cabecera del panel si algo no cobra (F2 §10.2).
- **Empleado:** nada de Mercado Pago (F2 §12; `my_provider()` no se amplía).
- **Admin:** `account_mismatch`, `shared_accounts`, cuentas caídas.

**Riesgos y mitigación**
- *Plata en la cuenta de otra persona* (F2 §16.2, F2-11): confirmación de la principal, bitácora, las guardas de D49 (que
  no frenan una revocación hecha desde Mercado Pago) y la decisión F2-11 antes de prender las secundarias.
- *Turno y plata en personas distintas* con «Cualquiera» (observación de D49): el diseño lo permite; el panel tiene que
  mostrar en qué cuenta se cobró cada turno.
- *«Cualquiera» con cuentas de distinto plazo* (I-16): con D49 la cuenta depende de si la principal está libre en ese
  horario, así que el total puede cambiar de un horario a otro: X-1.
- *Baja de un integrante con secundaria*: no se puede con turnos pagados a futuro (D49); sin ellos, `staff_set_active(false)`
  no borra la asignación, nadie reserva con él y lo pagado queda donde está (F2-5).
- *Las secundarias llegan a producción antes del cobro real de prueba* (observación de D52): salen apagadas
  (`secondary_accounts_on`) o se validan en el proyecto de prueba aparte.
- *Funciones con dos cuentas activas* que esperan una fila: `and is_primary` en todas las subconsultas (F2 §8.2).

### Caso 3 · Invitado reserva un servicio que requiere seña

Toda reserva por Mercado Pago lleva la seña del 30% (D06, `docs/01-decisiones.md:12`), calculada por la base:
`deposit_pct` de `provider_settings` (`comision_total.sql:111`), que la app no puede cambiar (`ps_fixed_deposit`,
`mig/20261106150000_profesional_4_11.sql:17-32`). La comisión es sobre el precio (D34) y el costo de MP va encima
(`charge_parts`, `:114-115`).

**Flujo**
1. **Reserva:** Caso 1, pasos 1 a 7. `amount_due` = seña + comisión + costo de MP, de la base.
2. **Pago:** el invitado paga en Checkout Pro con `payer.email` = el suyo (F3 §8.3). Checkout Pro admite pagar sin
   cuenta de Mercado Pago, como invitado (MP-8a confirmada; doc de MP,
   https://www.mercadopago.com.ar/developers/es/docs/checkout-pro/overview, consultada el 29/11/2026), y solo lo corta
   `purpose: "wallet_purchase"`, que TuTiempo no manda (`mp-create-preference/index.ts:53-70`). En la referencia,
   `payer.email` es opcional (MP-8b confirmada, §8.1): mandar el del invitado es válido. La preferencia vence con el
   hold (`expiration_date_to`, `mp-create-preference/index.ts:44,66`): es el límite para pagar (F-expiracion parcial;
   https://www.mercadopago.com.ar/developers/es/docs/checkout-pro-preferences/additional-settings/term-of-preference).
   El código manda `hold_expires_at` tal como sale de la base, con microsegundos y `+00:00`, un formato que el ejemplo de
   la doc no muestra (en producción anda), y la doc no dice qué pasa con un pago empezado antes y aprobado después: lo
   cubre `confirm_payment_core` (paso 7). `binary_mode` (`:57`) deja el pago solo aprobado o rechazado y puede bajar la
   tasa de aprobación (F-binary_mode confirmada;
   https://www.mercadopago.com.ar/developers/es/docs/checkout-pro-preferences/additional-settings/binary-mode).
3. **Vínculo pago ↔ reserva:** `external_reference = ids` unidos con coma (`:55`). La referencia de «Crear preferencia»
   admite hasta 64 caracteres y solo letras, números, `-` y `_` (MP-9 confirmada; doc de MP,
   https://www.mercadopago.com.ar/developers/es/reference/online-payments/checkout-pro-preferences/preferences/create-preference/post,
   consultada el 29/11/2026): la coma queda fuera de lo documentado, aunque hoy funciona en producción (ver el
   separador del 7b, §6). `mp_checkouts` con el token de regreso
   (`checkout_open`, `avisos_mp.sql:76-90`). El webhook (`mp-webhook`) o la consulta (`mp-reconcile`) llaman a
   `confirm_payment` → `confirm_payment_core`, **sin sesión**.
4. **Confirmación:** el hold pasa a `confirmed` con `payment_id` (`cuenta_suspendida.sql:470-473`). Como `uid` es null,
   `link_client` no corre (`:523`); `notify_booking(first_ok,'conf')` sí (`:524`) y, con F3, toma la rama del
   invitado: `client_messages(user_id null, guest_id)` → `client_messages_email` → `email_outbox(guest_id)`, todo en el
   bloque protegido. El trigger `bookings_guest_client` crea o reusa la ficha (`link_guest_client`).
5. **Vuelta de MP:** `/turno/<id>?pago=<token>` → `pagoVuelta` (`src/router/pantallas.js:287-299`), que ya anda sin
   sesión con `checkout_status` (`avisos_mp.sql:95-120`, grant a anon). Con `tt_reserva` del mismo turno, «Ver mi
   reserva» (F3 §10). La vuelta no está garantizada: según la referencia, `auto_return` redirige solo cuando la compra se
   aprueba con tarjeta de crédito (F-auto_return parcial, §8.1). Por eso la confirmación sigue sin depender de la vuelta
   (B1, `mp-reconcile`, paso 7).
6. **Email:** `email-send` deriva el token del email con HMAC, registra su hash (`guest_email_link`) y manda «Ver mi
   reserva» → `/turnos#<token>` (F3 §2.4).
7. **Pago tardío (D28, `docs/01-decisiones.md:34`):** si el aviso no llega, la app pregunta (2, 3, 5… min, hasta 3
   días) y `mp-reconcile` acepta `{token}` sin sesión (`supabase/functions/mp-reconcile/index.ts:25-31`). Cuando llega,
   `confirm_payment_core` decide por turno (`cuenta_suspendida.sql:456-478`):
   - hold vencido y horario libre → **se confirma** (D28);
   - horario tomado → `slot_taken`;
   - turno ya empezado → `booking_past` (D29);
   - profesional suspendido → `provider_suspended` (D43);
   - cancelado o pagado por otro pago → `booking_unavailable`;
   - llegó menos → `amount_short` (D16), todo se devuelve.

   Con F1: el integrante de un hold vencido que fue desactivado → `staff_unavailable` con `errcode
   exclusion_violation` → `slot_taken` (F1 §5.4, F1-DA-9).
8. **Aviso de la devolución al invitado:** `refunds_expired_notice` (`cuenta_suspendida.sql:558-582`) hoy sale con
   `client_id null` (`:570`). F3 lo extiende a `guest_id` (protegido). Al profesional le avisa `refunds_late_notice`
   (`:530-553`), que ya anda.
9. **Devolución por cancelación del profesional (D08):** `cancel_by_provider` (`cobro_d30.sql:315-350`) pide la
   devolución total (`:330-332`) y avisa con `notify_booking(...,'cancel')` (`:334`), que F3 extiende al invitado con el
   texto sin «Mis turnos». `mp-refunds` la ejecuta con la llave de la cuenta del pago.
10. **El invitado cancela (D07):** `guest_cancel` → `cancel_client_core`: `hold` → `expired`; `confirmed` futuro →
    `cancelled_client` **sin devolución** (`functions.sql:375-386`, D07 `docs/01-decisiones.md:13`).

**Datos que quedan registrados:** los del Caso 1, más `payments` (con `client_id null`, nullable desde
`cobros.sql:83`), `payment_bookings` (resultado y motivo por turno), `refunds` (con `mp_account_id` del pago),
`client_messages`/`email_outbox` con `guest_id`, `guest_links(via='email', outbox_id)`,
`booking_guests.email_verified_at` (al abrir el enlace del email) y `provider_notices` (`new_booking` o `mp_refunded`).

**Validaciones y bloqueos**
- El monto sale de la base (`mp-create-preference/index.ts:28-30`); `fee_mismatch`, `amount_over` y `mp_term_mismatch`
  siguen igual (`cuenta_suspendida.sql:431-448`).
- `collector_id` (`pago.ts:42`), firma del webhook y `already_processed` (`cobros_revision.sql:42-46`). La firma sigue
  lo documentado (F-x-signature confirmada); que los avisos a la `notification_url` de la preferencia vengan firmados se
  apoya en una frase general de la doc y en lo observado en producción (F-firma-notification_url parcial, §8.1).
- `guest_hold_ids` / «Pagar la seña» solo con un hold vivo de ese token.
- Token: formato, existencia, vencimiento y revocación, con respuesta `null` uniforme (F3 §2.4).

**Qué ve cada actor**
- **Invitado:** MP, la vuelta, el email `conf`, el `r24` (si reservó con más de 24 h), `/turnos`. Si se devuelve: el
  email «No pudimos confirmar tu turno… Te devolvemos…». Si cancela el profesional: el email de cancelación con el monto.
- **Dueño:** el turno confirmado con «Reservó sin cuenta»; el aviso `mp_refunded` si se devolvió; en «Caja del día» y
  Finanzas, la seña como cualquier turno `app`. F3 §17 dice que no revisó `provider_finance` en detalle: lo tiene que
  cubrir una prueba.
- **Admin:** «Para revisar · cobros» igual que hoy (`payments.client_id null` ya se tolera).

**Riesgos y mitigación**
- *Un error en el aviso del invitado deshace el registro del pago:* el pago termina en revisión
  (`cobros_revision.sql:56-68`), sin turno confirmado y sin devolución automática. Mitigación: los bloques
  `exception when others` de F3 §8.2 y la prueba «aviso de invitado que falla a propósito».
- *El email no llega:* el enlace del navegador ya está desde el principio (F3 §16.8); demora de hasta 5 min (cron
  `tt-emails`, `emails.sql:195`).
- *Pagar un hold que el invitado mismo liberó:* `cancel_by_client` deja el hold en `expired`
  (`functions.sql:377`) y `confirm_payment_core` confirma un `expired` con el horario libre (`:462-473`). Es lo mismo que
  hoy con las cuentas; con el invitado pesa igual. No se cambia (sería una regla nueva), pero queda anotado y probado.
- *Invitado con `marketplace_fee`:* el pago como invitado está documentado (MP-8a, paso 2), pero la combinación
  invitado + `marketplace_fee` no figura en la doc oficial revisada
  (https://www.mercadopago.com.ar/developers/es/docs/checkout-pro-preferences/how-tos/integrate-marketplace, la guía de
  Split 1:1 y la de `mp-wallet`; F3 §16.9; F2-8). Sigue como **supuesto a confirmar** con un cobro real antes de prender
  `guests_on` (bloque 7). Ese cobro tiene que ser con credenciales productivas o con «Simular» de Tus integraciones: con
  credenciales de prueba MP no manda avisos (F-prueba-real, §8.1). La guía de Split 1:1 dice además que «sólo permite
  realizar pagos con dinero en cuenta entre cuentas de Mercado Pago», algo ambiguo frente a lo que se cobra hoy con
  Checkout Pro: se suma a la misma prueba, sin darlo por hecho.

### Caso 4 · El profesional cambia los empleados asignados a un servicio

**Flujo (PROPUESTA, F1 §8.3):** el dueño edita «Lo hacen» en el servicio → `service_staff_set(p_service, p_staff[])`,
o lo hace desde el integrante con `staff_save(..., p_services)`. Una transacción, con `my_provider()`.

**Qué pasa con cada cosa**

| Objeto | Qué pasa (F1-DA-19 (a), recomendada) | Por qué en la base |
|---|---|---|
| Turnos **confirmados** futuros del integrante al que se le saca el servicio | **Quedan con él.** La función devuelve la lista; el dueño puede `booking_reassign` (mismo horario, otro integrante que haga el servicio y esté libre) o `cancel_by_provider` (devolución total, D08) | `bookings_staff_guard` solo controla que el integrante esté **activo**, y solo en compromisos nuevos (F1 §5.4); no mira `service_staff` |
| **Holds** en curso de ese integrante y servicio | Se pueden pagar y se confirman: la elección fue válida al reservar | `confirm_payment_core` solo vuelve a chequear la exclusión (`cuenta_suspendida.sql:470-478`) y el trigger de integrante activo |
| **Series** (D15) | Cada turno de la serie es una fila con el mismo integrante (F1-DA-20); quedan con él, como los confirmados | La serie se crea entera en una llamada (`comision_total.sql:99-127`): no hay "próximas semanas" que crear después |
| **Ofertas** a seguidores (`slot_offers`) | No se tocan. Una oferta es un hueco con integrante (F1 §8.3), no un servicio. Al tocar «Reservar», `book_slot` valida integrante + servicio y da `staff_not_available` si ya no lo hace | `slot_offers` no reserva nada (`seguidores.sql:21-29`) |
| **Asignación de cuenta de MP** (cuentas secundarias, D49) | No cambia: es por integrante, no por el par. Lo ya reservado mantiene `charge_account_id` (F2-5 (a)) | La cuenta queda fija en el turno |
| **Servicio activo sin nadie** | Se rechaza: `service_without_staff` | En `service_staff_set`, `staff_save` y `staff_set_active` (F1 §13) |
| **Desactivar al integrante** (no es lo mismo que sacarle un servicio) | `staff_has_bookings` con la lista si tiene futuros `hold`/`confirmed`; `last_staff` si es el último | `staff_set_active` con `for update` del integrante (F1 §8.3) |

**Datos que quedan registrados:** `service_staff` (estado nuevo); `booking_staff_log` por cada reasignación
(`from_staff`, `to_staff`, `by_user`, `at`). **PROPUESTA:** que `service_staff_set` también deje una fila de bitácora
del cambio de asignación, porque hoy ninguna tabla guarda "quién cambió qué" de la agenda (AUD M-10). No es
imprescindible para la Etapa 1.

**Qué ve cada actor**
- **Dueño:** la lista de turnos afectados al guardar, con «Cambiar de profesional» y «Cancelar».
- **Cliente o invitado:** nada, salvo que se reasigne o cancele su turno: en ese caso, el aviso de F1-DA-8 / X-3 o el de
  cancelación de siempre.
- **Perfil público:** desde el próximo `get_provider`, el integrante ya no aparece en ese servicio. Un cliente con el
  perfil abierto puede intentar reservar con él → `staff_not_available` (la base manda).

**Riesgos y mitigación**
- *Perfil viejo en pantalla:* `refreshPrices` vuelve a pedir el perfil cada minuto (`src/lib/precios.js:37-55`) y la
  base valida igual.
- *El dueño no resuelve la lista:* los turnos se atienden con el integrante original, que sigue activo. No es un
  error de datos.
- *Carrera entre `staff_set_active(false)` y una reserva:* el integrante se lee `for share` en el trigger y `for update`
  en la baja, un solo recurso y sin bloqueo mutuo (F1 §14).

### Caso 5 · Dos personas reservan a la vez el mismo horario

**Mecanismo:** la exclusión la resuelve el índice GiST de la constraint. Una inserción que choca con otra fila **todavía
sin confirmar** espera a que esa transacción termine: si confirma, la segunda falla con `exclusion_violation`; si
vuelve atrás, la segunda pasa. Es el comportamiento de hoy con `bookings_no_overlap` (`schema.sql:189-191`), atrapado
en `book_slot` (`comision_total.sql:122-125`) y en `confirm_payment_core` (`cuenta_suspendida.sql:475-476`). No hace
falta ningún advisory lock para el cruce (F1 §5.4).

| Situación | Qué lo impide | Qué ve el que gana | Qué ve el que pierde |
|---|---|---|---|
| **a) Mismo empleado** (Lucía, 10:00) | `bookings_no_overlap_lane`: mismo `provider_id`, carriles `int8range(Lucía,Lucía,'[]')` iguales, `during` se pisa → `exclusion_violation` → `slot_taken` | Va a MP | «Ese horario se acaba de ocupar. Elegí otro.» (`src/lib/errores.js:5`). Con cuenta, antes intenta `myHoldAt` por si el hold es suyo (`admin.js:197-205`) |
| **b) Negocio sin empleados** (solo el titular) | La misma constraint: todo va al carril del titular. Da lo mismo que hoy | Igual | Igual |
| **c) «Cualquiera»** con Lucía y Mara libres | El núcleo recorre `staff_candidates` en orden. El segundo choca con Lucía (espera y falla), el subbloque atrapa `exclusion_violation` y prueba con Mara (F1 §8.2) | Turno con Lucía | **Turno con Mara**, sin error. Solo da `slot_taken` si no queda ningún candidato |
| **d) Empleado contra un bloqueo del local** que se crea a la vez | El bloqueo del local va en el carril `'(,)'`, que se pisa con todos | El primero en confirmar | `slot_taken`, o el bloqueo choca (`block_days` sobre un turno `done`, F1 §16.12, se hereda) |
| **e) Invitado contra cliente con cuenta** | La misma constraint; la de F3 no cambia nada | Igual | Igual. El invitado no tiene `myHoldAt`: ve `slot_taken` |
| **f) Dos invitados del mismo negocio** | Primero `pg_advisory_xact_lock(hashtext('tt-guest'), pid)` (F3 §2.5) **serializa** los invitados del negocio; después la constraint | Igual | Espera breve y `slot_taken` |
| **g) Pago tardío contra una reserva nueva** | `confirm_payment_core` intenta pasar el hold vencido a `confirmed`: si otro tomó el horario, `exclusion_violation` → `slot_taken` → devolución | El que tiene el hold vivo | Devolución total y aviso («No pudimos confirmar tu turno…», `cuenta_suspendida.sql:558-582`) |

**Orden de candados (no hay ciclos):**
- `guest_book`: advisory del negocio → del email → del celular → insert (espera de la constraint) → `for share` del
  integrante en el trigger;
- `book_slot`: insert → `for share` del integrante;
- `staff_set_active`: `for update` del integrante y lectura de `bookings` (MVCC, sin esperar inserciones);
- `confirm_payment_core`: `for update` de los turnos ordenados por `starts_at` (`:456`) → update → `for share` del
  integrante;
- `block_days`: recorre y actualiza por `starts_at` (`functions.sql:867-873`).

Ninguno toma un candado que otro tome en orden inverso.

**Riesgos y mitigación**
- *No hay ninguna prueba concurrente de reservas* (AUD M-7). **PROPUESTA (P0):** `test_load.py` reparado (hoy usa
  `date.today()` y negocios sin `mp_accounts`, F1 §15) con los casos a, c, e, f, g y dos conexiones de Postgres reales.
- *Pérdida de capacidad del canal de invitados por la serialización (f):* es por negocio y dura lo que dura la
  transacción (milisegundos), no el hold.
- *`myHoldAt` con equipo:* busca el hold propio solo por negocio, día y hora (`admin.js:229-240`). Con F1, un cliente
  con un hold con Lucía que pide Mara a la misma hora pagaría el de Lucía. **PROPUESTA:** filtrar también por
  integrante. No está en F1 §10.1.

---

## 4. Otros escenarios relevantes

| # | Escenario | Qué pasa con el diseño unificado | Dónde se decide o se cubre |
|---|---|---|---|
| **E-1** | **Baja de un empleado con turnos futuros** | `staff_set_active(false)` → `staff_has_bookings` con la lista; el dueño reasigna (`booking_reassign`) o cancela (`cancel_by_provider`, D08 con devolución). Nunca se borra la fila. Un pago tardío de un hold vencido suyo se devuelve como `slot_taken`. Con las secundarias (D49), un integrante no se da de baja mientras tenga turnos pagados a futuro (`staff_has_paid_bookings`), también los cobrados en su cuenta y reasignados a otro; sin ellos, su asignación de cuenta queda sin uso. | F1-DA-17, F1-DA-9, D49 |
| **E-2** | **Empleado de vacaciones con turnos** | `block_days(..., p_staff)` con turnos confirmados → `staff_has_bookings` (F1-DA-6 (c)). Los holds vencen como hoy (`functions.sql:874-876`). El bloqueo del local sigue con D09 (cancelación sin devolución, `settle_by_provider`). Un invitado afectado por un bloqueo del local recibe el email de cancelación (F3 §8.2, `block_days`). | F1-DA-6, D09 |
| **E-3** | **Feriados y cierres** | Siguen siendo del negocio (F1-DA-21): `holiday_closed` vale para todos los integrantes y para los invitados (`staff_slot_starts` lo mantiene). D39: un feriado **nunca** cancela turnos. Un pago tardío de un hold de un día que después quedó cerrado se confirma si el horario sigue libre, porque `confirm_payment_core` no mira feriados; es coherente con D39. | D39, F1-DA-21 |
| **E-4** | **Reprogramación** | No existe (F02). `booking_reassign` cambia la persona, no el horario. El invitado: «cancelá y reservá de nuevo», que con D07 pierde la seña (F3-8). | F02, F3-8 |
| **E-5** | **Cancelación por el profesional con seña paga de un invitado** | `cancel_by_provider` → devolución total (D08), con la llave de la cuenta del pago (`refund_request`, `cobros.sql:259-288`) → `notify_booking('cancel')` con la rama del invitado (email sin «Mis turnos»). El bloque de la billetera (`cobro_d30.sql:335`) no aplica. Si la cuenta del pago fue revocada (F2-2, la de un integrante), la devolución reintenta y a los 3 días queda fallida (D19), para «Resuelto a mano» (D20). Además de la revocación, un cambio de contraseña del vendedor puede borrar sus tokens (F2-REVOCA confirmada, https://www.mercadopago.com.ar/developers/es/docs/security/oauth/management), y la devolución necesita saldo en la cuenta del vendedor (MP-12b, §8.1). Los 3 días de D19 quedan dentro de los 180 días que da MP desde la aprobación (MP-12a, §8.1). | D08, D19, D20, F2-11 |
| **E-6** | **Invitado que después crea una cuenta** | Etapa 1: son dos identidades; sus reservas no aparecen en Mis turnos. Riesgo de que `link_client` le pegue la ficha de un invitado homónimo: mitigación de §2.2.2. Etapa 2: `claim_guest_bookings` solo con el token y el mismo email confirmado (F3-14 (a)); `payments.client_id`, reseñas y sellos según F3-14. | F3-14, §2.2.2 |
| **E-7** | **Cliente bloqueado (D45) que reserva como invitado** | Pasa en la Etapa 1: `bookings_blocked` mira `client_id = auth.uid()` (`eliminar_bloquear.sql:77-85`). Salida del profesional: `guests_ok = false` (F3-5). Ya se esquiva hoy con otra cuenta. | X-4 (I-8) |
| **E-8** | **Cuenta de negocio (D33) que reserva como invitado** | F3-13 recomienda rechazar con `business_account` si el email es de un dueño. **Riesgo nuevo:** esa respuesta dice que un email es de una cuenta de negocio (enumeración). Sin CAPTCHA (D51) nada lo encarece, lo que refuerza X-8 (c); la alternativa es aceptar el hueco como en D45. | X-8 |
| **E-9** | **Sellos, reseñas y lista de espera de invitados** | No suman sellos (`loyalty_cards` por `user_id`; `mark_booking` los saltea sin `client_id`, `functions.sql:441-445`), no reseñan (`reviews_insert` exige `client_id = auth.uid()`, `security.sql:163-169`), no hay `rev` (F3-11) ni lista de espera. Con equipo, sellos y reseñas siguen siendo del negocio (F1-DA-16). | F3-11, F3-14, F1-DA-16 |
| **E-10** | **Seguidores y ofertas** | Solo cuentas (`follows`, `slot_offers.target_user`). Con F1, la oferta lleva integrante (`slot_offers.staff_id`) y «Reservar» llega con él (`my_messages`, `msgAction`). Se reserva con `book_slot`, así que hereda la resolución de integrante y de cuenta. | F1-DA-26 |
| **E-11** | **Desconexión de una cuenta de MP con holds abiertos** | `mp_disconnect` vence los holds sin preferencia y deja seguir los que tienen preferencia; si se pagan, se confirman con la cuenta que cobró (`cobros.sql:563-575`). Con invitados, igual. «Pagar la seña» desde `/turnos` sin cuenta activa → `provider_mp_not_connected`. Con las secundarias, `mp_disconnect(p_account)` solo vence los holds de esa cuenta (índice `charge_account_id where status='hold'`) y no se puede desconectar una secundaria con turnos pagados a futuro (`account_has_paid_bookings`, D49). La purga no borra una llave con `mp_checkouts` abiertos (R-D1). | F2 §2.1.6, §5.2 |
| **E-12** | **Suspensión del profesional (D43)** | No hay reservas nuevas (`provider_not_available`, `comision_total.sql:51-52`), `mp-create-preference` no cobra (`index.ts:39`) y un pago que llega se devuelve con `provider_suspended` (`cuenta_suspendida.sql:467-468`). Vale igual para invitados y para todos los integrantes. **PROPUESTA:** `guest_reservation` no filtra por `status='active'` (a diferencia de `get_provider`, `eliminar_bloquear.sql:147`), para que el invitado pueda ver y cancelar su turno. | D43 |
| **E-13** | **Caja y Finanzas por empleado** | Etapa 1: del negocio, sin cambios (`walkins`, `cash_closings`, `provider_finance` en `mig/20261102180000_cargar_diferencia.sql:70`). El turno de invitado entra como cualquier turno `app`. El desglose por integrante era la liquidación interna (F2 C3): lectura de `bookings` por `staff_id`, sin tocar cobros. Con D49 la seña de cada integrante con secundaria ya entra en su cuenta, así que probablemente no haga falta. Las ventas sin turno (`walkins`) no tienen integrante; si se quieren por persona, columna nueva (F1-DA-14). | F1-DA-14, F2-1 |
| **E-14** | **Límites antiabuso de invitados** | Sin CAPTCHA (D51): `request_id`, topes por `email_key`, celular y negocio con candados en orden (D51: 2 holds y 6 intentos por día por email y por celular; por negocio 3 más algunos por integrante activo, con un máximo pendiente), seña obligatoria con `guest_needs_deposit` y hold de 10 minutos. Riesgo aceptado: con muchos emails y celulares inventados se pueden ocupar horarios 10 minutos sin pagar y el tope por negocio puede trabar las reservas sin cuenta de ese negocio mientras dura; salida: `guests_ok` del negocio y volver a evaluar el CAPTCHA. El antiabuso de las cuentas (`comision_total.sql:56-61`) no tiene prueba (`pruebas/test_db.py:242`). | F3-4, X-2 |
| **E-15** | **Borrado de datos personales** | Cuenta: `delete_my_account` deja «Cliente eliminado» y borra el celular (`functions.sql:559-572`). Invitado: `guest_forget` y la anonimización por retención en la Etapa 2 (F3-15). Integrantes: sus nombres son públicos (`get_provider`) y quedan en `provider_staff` aunque se den de baja o se borre el negocio (`provider_teardown` no borra la fila de `providers`, solo la marca, `borrar_profesional.sql:53`). | X-5 |
| **E-16** | **Admin** | `admin_set_guests` (interruptor), «Para revisar» con `shared_account`, cuentas caídas y `account_mismatch` (F2), y opcionalmente la cantidad de integrantes (F1). El admin no ve emails de invitados (F3-19). Ninguna función de admin escribe integrantes. | F3-19 |
| **E-17** | **Cliente viejo en la caché del service worker** | Turnero viejo con equipo: oculta y muestra horarios de más; reserva sin `p_staff` (→ «Cualquiera» o `staff_required`); sin «Reservar sin cuenta» porque no conoce `guests_on`. La base manda en todo y nada toca dinero (F1 §16.7). | F1 §16.7 |
| **E-18** | **Precios que cambian mientras el cliente mira** (C52) | `refreshPrices` compara servicios, `cfg` y comisiones (`src/lib/precios.js:14-17`). Con F2-2 tiene que comparar también el `mp_pct` por (servicio, integrante); con «Cualquiera», X-1. | C52, X-1 |
| **E-19** | **Preguntas previas** (hallazgo de F3) | En vivo la app manda `p_intake: {}` (`src/api/live/admin.js:193`) y la Agenda no pide `intake` (`src/api/live/panel.js:33-35`): hoy no llegan ni con cuenta. Es independiente de F1, F2 y F3. Conviene corregirlo antes (P0) o declararlo fuera de alcance. | AUD D-2 |

---

## 5. Invariantes que ninguna etapa puede romper

1. **Un pago aprobado nunca queda sin turno y sin devolución registrada.** Siempre termina confirmado, devuelto o en
   revisión (`confirm_payment`, `cobros_revision.sql:56-68`). Todo lo nuevo que corre dentro de esa transacción
   (avisos al invitado, `bookings_guest_client`, `bookings_staff_guard`, el aviso `mp_linked`) no puede tirar un error
   que la deshaga. La única excepción a propósito es `staff_unavailable`, que sale como `exclusion_violation` y termina
   en devolución.
2. **Dinero entero, calculado en la base.** Precio, seña (D06, `deposit_pct` con `ps_fixed_deposit`), comisión sobre el
   precio (D34) y costo de MP (`charge_parts`) los calcula el núcleo y quedan en el turno. El navegador solo muestra
   (`chargeFor`, `src/lib/cobro.js:19`). Ningún integrante, cuenta ni invitado cambia la fórmula.
3. **Lo que se ve es lo que se paga (C52).** Con «Cualquiera» y varias cuentas, nunca un total distinto del mostrado sin
   que la app lo vuelva a mostrar (X-1).
4. **No superposición declarativa.** Una sola constraint de exclusión, que sale como `exclusion_violation` → `slot_taken`
   en `book_slot` y en `confirm_payment_core`. Ningún trigger ni lock reemplaza a la constraint. Un bloqueo del local
   choca con todo.
5. **Un cobro = un negocio = una cuenta = hasta 4 turnos** (`checkout_open`, `avisos_mp.sql:82-85`). La cuenta la elige
   la base y queda fija antes de crear la preferencia. Las devoluciones salen de la cuenta del pago
   (`refund_request`, `cobros.sql:259-288`). Nunca hay respaldo silencioso hacia otra cuenta. La cuenta que cobra puede
   no ser la del integrante que atiende (D49): son dos columnas (`charge_account_id`, `staff_id`).
6. **El integrante y la cuenta de un hold no cambian solos.** `confirm_payment_core` no reasigna un hold vencido a otro
   integrante ni a otra cuenta: confirma o devuelve.
7. **`my_provider()` es el negocio del dueño con sesión** (`mig/20261001000002_triggers.sql:12-15`) **y
   `owns_provider()` es "dueño o admin"** (`:17-20`); ninguna de las dos se amplía. El empleado accede solo por RPC propias (`my_staff()`, `staff_agenda`); el dinero y Mercado Pago son del
   dueño.
8. **La autorización del invitado es el token.** Solo se guarda su sha256, vence y se revoca, y ante cualquier fallo la
   respuesta es la misma (`null`). Ningún id autoriza nada. Ningún control de invitados se apoya en `auth.uid()` (AUD M-8).
9. **Los datos de contacto del invitado no llegan al negocio** salvo nombre, apellido y celular. El email no lo ve el
   profesional, ni un empleado, ni el admin en la Etapa 1.
10. **D45 responde `no_slots` y solo D45 lo usa.** Una cuenta de MP que no cobra se ve como «solo canje» o
    `provider_mp_not_connected`, nunca como `no_slots` (F2 §2.2).
11. **Seguridad de tablas nuevas:** RLS prendida, `revoke all … from public, anon, authenticated` y grants explícitos,
    también a `service_role` (H32). Funciones `security definer` con `set search_path = public` y `revoke execute` antes
    del grant. Nada de `service_role` en el frontend; secretos (`GUEST_LINK_KEY`, `MP_TOKENS_KEY`) solo en Edge
    Functions. F3 no usa Turnstile (D51).
12. **Hora de Buenos Aires / zona del negocio** (`provider_tz`, como `functions.sql:857`) para todo "hoy". Nada de
    `current_date`.
13. **Migraciones idempotentes, sin borrar datos, re-ejecutables dos veces** (`test_cobros.py:958-975`): constraints con
    guarda en `pg_constraint`, `drop function if exists` de cada firma vieja y **una sola sobrecarga por función**
    después de las dos corridas. Las listas de `kind` (`client_messages_kind_check`, `email_outbox_kind_check`,
    `push_outbox_kind_check`, `provider_notices_kind_check`) se recrean desde la lista vigente más lo nuevo, nunca desde
    una copia vieja (I-18).
14. **Compatibilidad total:** un negocio de una persona, con una cuenta, y un cliente con cuenta, se comportan igual
    que hoy. Todo lo nuevo para el público arranca apagado (`guests_on = false` y `secondary_accounts_on = false` hasta
    el cobro real de prueba) o invisible (un solo integrante).
15. **Paridad:** demo ↔ vivo (`api.m.*` en los dos, nada de `src/demo/` en producción, `test:sin-demo`) y turnero de la
    app ↔ base (D31, `e2e.js:207-217`, por integrante).
16. **D39: un feriado nunca cancela turnos.** D09 y D08 no cambian para el bloqueo del local ni para la cancelación del
    profesional.
17. **Cuentas separadas (D33):** una cuenta de negocio no reserva. Un empleado con cuenta (F1 Etapa 2) no pasa a ser
    cuenta de negocio salvo que se decida (F1-DA-12).

---

## 6. Orden recomendado de implementación

**Orden tomado por el cliente el 4/12/2026 (D52):** refuerzo de Mercado Pago → F1 (empleados) → cuentas secundarias
(D49) → F3 apagado → cobro real de prueba → prender F3. Cada etapa de código en su rama (`feature/<bloque>` o, para
D48, `fix/sin-aviso-costo-mp`) desde `developer`, con su PR y las pruebas que pide `CLAUDE.md`. Bruno despliega a mano y
en orden, y antes de cualquier migración en producción se le avisa. P0 y R0 no los nombra D52: son requisitos previos de
F1 y van donde hacen falta.

| # | Bloque | Contenido | Depende de | Por qué en este lugar |
|---|---|---|---|---|
| **D48** | Sin aviso del costo de MP | `confirm_payment_core` deja de sumar `mp_cost_mismatch`; se siguen guardando `mp_cost` y `mp_cost_expected`; los abiertos se resuelven; el admin no muestra el motivo | — | Chico y ya empezado; redefine `confirm_payment_core` antes que el bloque 1, que copia su versión (I-12) |
| **0** | Decisiones | D48 a D52 ya están; registrar como D53+ las que se tomen (F1-DA-1/4/6/18/19/28/29, F2-2/3/5/7/9/11/12/14, F3-1/2/5/12/15, X-1, X-3…X-5 y el máximo de X-2) | — | F1, F2 y F3 dicen que no se programa sin decisión (`CLAUDE.md`: «No inventes reglas de negocio») |
| **P0** | Pruebas que faltan hoy | Prueba del antiabuso de `book_slot` (en lugar de `test_db.py:242`); `test_load.py` reparado y en el CI; prueba concurrente de reservas (Caso 5); arreglo o decisión sobre `p_intake` (E-19) | — | Fija el comportamiento actual antes de partir `book_slot` y de cambiar la constraint. Puede ir en paralelo con el 1; tiene que estar antes del 2 |
| **1** | **Refuerzo de MP** (F2 Etapa 1, «B reforzada») | R-W1 en `confirm_payment_core`, `account_in_use`, R-T1, R-T2, R-T3, R-D1, `mp_account_log`, `mp_linked` (con `provider_notices_kind_check`, `email_outbox_kind_check`, `provider_notices_email` y `emails_due` en la misma migración, I-18), R-V1, R-Q1, R-C1 | D48 | Primero por D52: arregla riesgos **de hoy** (AUD A-1…A-4). Además deja `confirm_payment_core`, `emails_due` y `push_due` en la versión sobre la que se construye después (I-4, I-12), y la bitácora y los avisos que usa cada secundaria |
| **2** | **R0 · refactor sin cambio de comportamiento** | `book_slot_core` (con la firma completa de §2.2.4; `p_guest` y `p_staff` tienen que venir nulos, I-1), `book_slot` como envoltorio de la misma firma, `cancel_client_core`, `_shared/preferencia.ts` (con R-C1 de F2-1) | 1, P0 | F1, las secundarias y F3 necesitan el núcleo; hacerlo una vez evita varios refactors de la función más delicada (F1 §16.4; F3 §16.1). Se prueba con las suites actuales **sin tocarlas** |
| **3** | **F1 Etapa 1** | Tablas, titular para todos, `bookings_no_overlap_lane`, `bookings_staff_guard`, turnero por integrante (base y app), `p_staff` en el núcleo (`create or replace`, misma firma) y en `book_slot` (firma de 8), «Cualquiera», `block_days`/`offer_slot`/`provider_busy` con firma nueva, `booking_reassign`, Equipo en Perfil, demo con equipo, `myHoldAt` por integrante; **`bookings.charge_account_id` y `charge_account_for` con su firma completa, que devuelve siempre la principal (D50)** | 2 | Cambia la invariante central (la constraint) y la firma de `book_slot`: mejor antes de que F3 sume un segundo camino de reserva. La regla de D49 es por integrante, así que necesita F1 (I-2). F3 nace con `p_staff` (F1 §19, F3 §19) |
| **3d** | **Cuentas secundarias** (F2 Etapa 2, D49; antes el 11) | `is_primary`, `mp_assignments` por integrante (con `staff_id` → `provider_staff`), plazo por cuenta, el cuerpo de `charge_account_for` con la regla de D49, `mp_confirm`, las guardas `staff_has_paid_bookings` y `account_has_paid_bookings`, `checkout_open` con una cuenta, `get_provider` con el plazo por integrante, `app_settings.secondary_accounts_on` **apagado** | 2, 3 | Por D52 va antes de F3: F3 nace con la cuenta ya resuelta en el núcleo y `preferencia.ts`, así vale para cuentas e invitados en un solo lugar y no se rehace. Llega a producción antes del cobro real: sale apagado (o se valida en el proyecto de prueba aparte) |
| **4** | **F3 Etapa 1 · base** | `guests_on`/`guests_ok`, `booking_guests`, `guest_links`, `bookings.guest_id`, `client_messages`/`email_outbox` con `guest_id`, `guest_book(..., p_staff)` sin lógica de cuentas ni CAPTCHA (D51), avisos protegidos, `emails_due` con `guest` (sobre la versión de F2-1), `block_days` sobre la versión de F1, `link_client` sin adoptar fichas de invitados (§2.2.2) | 3, 3d | Se apoya en el núcleo con integrante y cuenta, y en las funciones ya redefinidas por F1, F2-1 y las secundarias (I-12) |
| **5** | **F3 Etapa 1 · Edge Functions** | `guest-booking` (con `staff`, sin Turnstile), `email-send` y `_shared/email.ts`. **Se despliegan antes que la migración 4** (F3 §19) | 4 (en el repo); en producción, antes que 4 | `email-send` tolera un `emails_due` sin `guest` |
| **6** | **F3 Etapa 1 · frontend** | Ventana de ingreso, `?sin-cuenta=1&con=`, «Tus datos» sin CAPTCHA, `/turnos#token`, «Reservó sin cuenta» en la Agenda del integrante, textos legales, demo | 5 | Con `guests_on` apagado no se ve nada |
| **7** | **Cobro real de prueba** | Proyecto de prueba aparte (F2-8, F3-20), con credenciales productivas o «Simular» de Tus integraciones (con credenciales de prueba MP no manda avisos, F-prueba-real). Lo que la doc oficial no contesta (§8.1): invitado con `marketplace_fee`; la coma en `external_reference`; `source_news=webhooks`; qué pasa con la llave anterior cuando el mismo vendedor vuelve a autorizar (F2-REAUT) y si conviven dos autorizaciones del mismo `mp_user_id` (F2-DOBLE); qué código da una llave revocada en una llamada de solo lectura (MP-16); si una devolución con `amount` igual al total cuenta como total (MP-12d); el «dinero en cuenta» de la guía de Split 1:1. Además, confirmar con un evento real el aviso `mp-connect`, cuyo formato ya está documentado (MP-5-formato), y la reconexión. **Con D49, también una cuenta secundaria:** cobro con su llave, devolución desde su cuenta, guardas | 1, 3d y 6 | Sin esto no se prenden las secundarias ni `guests_on` |
| **8** | Prender las secundarias y `guests_on` | Desde el admin, cada uno con sus condiciones: las secundarias si el 7 aprobó sus casos (y F2-11 decidida); `guests_on` después de los textos legales aprobados (F3-17) y la retención (F3-15) | 7 | — |
| **9** | **F1 Etapa 2** (opcional) | `my_staff()`, `staff_agenda`, `staff-invite`/`staff_claim`, avisos al empleado | 3 | No toca dinero; necesita F1-DA-11/12/13 |
| **10** | **F3 Etapa 2** | `claim_guest_bookings`, `guest_forget`, `guest_resend`, retención | 8 y uso real | Necesita F3-14/15/16 y el abogado |

**Numeración del plan.** `plan-implementacion.md` (§0) parte el bloque 3 en 3a (base), 3b (frontend) y 3c (liquidación
por integrante; con D49 probablemente no se hace), numera las cuentas secundarias como **3d** (antes 11) para no mover los
bloques 4 a 8, agrega el bloque D48 al principio y el 7b (tópico `mp-connect` y separador) después del 7. Es la misma
secuencia: 3 = 3a + 3b, y 7b va después de 7. F3 ya usa esa numeración para los bloques 4 a 8.

**El 7b y el bloque 1 con la doc de MP (29/11/2026).** El orden no cambia; cambia en qué se apoyan:
- *Tópico `mp-connect`:* existe y su formato está documentado (`action` `application.authorized` /
  `application.deauthorized`, el vendedor en `user_id`, un `id` para idempotencia y la misma firma `x-signature`; MP-5 y
  MP-5-formato confirmadas,
  https://www.mercadopago.com.ar/developers/es/docs/checkout-api-orders/optional-notifications). El 7b ya no depende de
  descubrir el formato en el bloque 7, solo de confirmarlo con un evento real.
- *Qué detecta `mp-connect`:* solo la vinculación y la desvinculación. «Gestionar Access Token» enumera otras
  invalidaciones (cambio de contraseña del vendedor, limpieza por fraude, limpieza de sesión) y no dice que manden
  `mp-connect` (F2-REVOC-COBERTURA parcial,
  https://www.mercadopago.com.ar/developers/es/docs/security/oauth/management). **Cambia el peso de una
  recomendación:** el aviso por renovación fallida (R-T2, bloque 1) es la red principal y queda antes del 7b, que es un
  complemento. `/oauth/token` responde 400, no 401, cuando el grant fue revocado, así que la regla «solo un 401 explícito
  marca la cuenta como revocada» vale para la llamada de solo lectura (cuyo código tampoco está documentado, MP-16) y
  nunca para la renovación.
- *Separador de `external_reference`:* con MP-9 confirmada (la referencia no admite la coma), pasar a `-` (escribir con
  `-` y aceptar `,` y `-` al leer, R-X1) deja de ser especulativo y pasa a ser la forma de quedar dentro de lo
  documentado. **Cambia la prioridad:** sigue baja, pero confirmada contra la doc; hace falta igual el cobro real del
  bloque 7, porque la coma funciona hoy en producción.
- *R-T1 (bloque 1):* la referencia de `/oauth/token` dice que el `refresh_token` es de un solo uso y que el usado «se
  vuelve inválido» (MP-3 confirmada,
  https://www.mercadopago.com.ar/developers/es/reference/authentication/oauth/_oauth_token/post); la introducción de
  OAuth dice lo contrario (MP-3b). El diseño supone un solo uso (guardar siempre el nuevo), así que R-T1 sigue en
  prioridad alta y no espera a la prueba real.

**Por qué no otro orden**
- *F3 antes que F1:* se puede, pero obliga a rehacer `guest_book`, `guest-booking` y la rama de invitado de
  `block_days` cuando llegue `p_staff`, y la prueba de paridad del turnero se haría dos veces.
- *F2 Etapa 2 antes que F1:* la asignación por integrante no tendría a quién apuntar, y F1 §19 terminaría proponiendo
  `mp_accounts.staff_id` (I-2).
- *F1 antes que F2 Etapa 1:* F1 no toca dinero, pero dejaría vivos R-W1 y R-T2, que son riesgos de hoy (AUD A-1, A-3).
- *Las secundarias después de F3 (como decía este documento antes de D52):* obligaría a volver sobre `guest_book`,
  `guest-booking` y la preferencia del invitado cuando llegara la regla de D49. Con D52 F3 nace con la cuenta ya resuelta
  en el núcleo; el costo es que las secundarias llegan a producción antes del cobro real de prueba, y por eso salen
  apagadas.

---

## 7. Decisiones abiertas para Bruno y el cliente

Estas reglas **no están** en el SQL ni en `docs/01-decisiones.md` y no salen de un solo documento: aparecen al cruzarlos.
Las de cada funcionalidad siguen en su documento.

| # | Decisión | Opciones | Recomendación |
|---|---|---|---|
| **X-1** | «Cualquiera» con las cuentas secundarias (D49), cuando la cuenta que resuelve la regla cambia según el horario y las cuentas tienen **distinto plazo** (el total cambia, I-16) | a) Ofrecer «Cualquiera» solo si todos los candidatos dan el mismo total; si no, el cliente elige a la persona. b) La base elige y, si el total difiere del mostrado, devuelve `price_changed` y la app vuelve a mostrar el total antes de ir a MP. c) Plazo por negocio para todas las cuentas (contra F2-7) | **a**: más simple y sin sorpresas para el cliente. Con D49 ya aplica (no es condicional); revisarla con la regla: el precio de cada horario sale de la cuenta que la regla resuelve |
| **X-2** | Tope de holds de invitados por negocio con equipo (I-15) | a) Fijo por negocio (F3-4: 3). b) Por integrante activo (por ejemplo, 3 por integrante, con un máximo). c) Fijo y más alto para todos | **Tomada (D51): b.** Pendiente: cuántos por integrante y el máximo |
| **X-3** | Aviso de reasignación de integrante (F1-DA-8 (a)) para invitados (I-14) | a) También al invitado, por email (es de una reserva pagada). b) Solo a cuentas. c) A nadie | **a**, si se aprueba F1-DA-8 (a): el invitado no tiene otro canal |
| **X-4** | D45 y el invitado (I-8) | a) Aceptar el hueco en la Etapa 1, con `guests_ok` (F3-12). b) Bloquear por celular o email del perfil del bloqueado, siempre con `no_slots` (AUD-DA-10) | **a** en la Etapa 1 y medir; **b** en la Etapa 2 si hay casos |
| **X-5** | Datos personales de los **integrantes** (nombre público en `get_provider`, retención tras la baja o el borrado del negocio, E-15) | a) Nombre de pila público con consentimiento del integrante y anonimizado («Integrante») al borrar el negocio. b) Igual, más anonimizar al desactivar. c) Sin cambios | **a**, y sumarlo a `/privacidad` y a `docs/11-legales.md` (F1 §14 solo lo prevé para la Etapa 2) |
| **X-6** | Pago tardío de un hold de «Cualquiera» cuyo integrante ya se ocupó, con otro libre | a) Devolver (`slot_taken`), como hoy. b) Reasignar al libre dentro de `confirm_payment_core` | **a**: mantiene la invariante 6 y no redefine `confirm_payment_core` para esto |
| **X-7** | ¿Qué es "el profesional" en los avisos al invitado? (`{barberia}` hoy, `eliminar_bloquear.sql:193-196`) | a) Negocio + «con Lucía» si hay equipo (F1-DA-8 (c)). b) Solo el negocio | **a**, con el mismo comodín para cuentas e invitados |
| **X-8** | D33 en el camino del invitado (E-8) | a) Rechazar con `business_account` (F3-13), que revela que el email es de un negocio. b) Aceptarlo, como el hueco de D45. c) Rechazar con un error genérico | **c**: mismo efecto que (a) sin revelar el tipo de cuenta |
| **X-9** | Numeración: registrar las decisiones de los cuatro documentos como D48+ con un solo índice (I-7) | — | D48 a D52 ya están (4/12/2026); el resto, desde D53, en el bloque 0 |

---

## 8. Lo que no se pudo verificar

- **Producción:** si hay cuentas de MP compartidas entre negocios (AUD-DA-1), cuántos negocios tienen más de una persona
  trabajando, el valor de `app_settings`. No se corrió nada remoto.
- **Comportamiento de Mercado Pago:** el 29/11/2026 se contrastó con la documentación oficial (§8.1). Ninguna afirmación
  de este documento salió refutada. Siguen sin respuesta en la doc, y por eso van a la prueba real (bloque 7): invitado
  con `marketplace_fee`, la coma en `external_reference` (fuera de lo documentado, pero aceptada hoy),
  `source_news=webhooks`, la llave anterior al volver a autorizar, dos autorizaciones del mismo `mp_user_id`, el código
  de una llave revocada en una llamada de solo lectura y la devolución total con `amount`.
- **Rendimiento de `next_free_slot` con 8 integrantes:** hay que medirlo con `test_load.py` reparado (F1 §5.6).
- **Lo que este documento propone y los otros no** (no probado en una base): el `not exists` de `link_client`
  (§2.2.2), `myHoldAt` por integrante (§3.5), la firma unificada del núcleo (§2.2.4) y que `guest_reservation` no filtre
  por estado (E-12). Son cambios chicos, pero hay que probarlos en el bloque que los traiga.
- **Estado de los otros documentos:** la columna «Documento a corregir» de §2.1 y sus pendientes se verificaron leyendo
  los documentos el 29/11; se siguen editando, así que las líneas citadas pueden correrse.
- **Pruebas de navegador, Edge Functions y Apache:** este análisis no corrió ninguna. Se apoya en el código y en lo que
  corrieron AUD y F1 (Postgres 16 local).

### 8.1 Fuentes de Mercado Pago (consultadas el 29/11/2026)

Las URL van sin el prefijo `https://www.mercadopago.com.ar/developers/es/`. Solo están las afirmaciones que usa este
documento; las demás (OAuth, PKCE, Split 1:N, Colaboradores) son de AUD y F2 y no cambian nada de acá.

| Id | Qué se afirma acá | Veredicto | Fuente | Cita corta | Dónde |
|---|---|---|---|---|---|
| MP-8a | Checkout Pro admite pagar como invitado | Confirmada | `docs/checkout-pro/overview`; `docs/checkout-pro-preferences/additional-settings/mp-wallet` | «Opción de pagar sin cuenta de Mercado Pago, como usuario invitado»; solo lo corta `purpose: "wallet_purchase"` | Caso 3, paso 2 |
| MP-8b | `payer.email` es opcional | Confirmada | `reference/online-payments/checkout-pro-preferences/preferences/create-preference/post` | Solo `items` (y su `id`, `title`, `quantity`, `unit_price`) lleva REQUIRED | Caso 3, paso 2 |
| F3-MP-invitado-marketplace | Un invitado puede pagar una preferencia con `marketplace_fee` | **No figura** en la doc revisada: supuesto a confirmar en el bloque 7 | `docs/checkout-pro-preferences/how-tos/integrate-marketplace` | — | Caso 3, riesgos; bloque 7 |
| MP-9 | `external_reference`: hasta 64 caracteres, letras, números, `-` y `_` (sin coma) | Confirmada | `reference/.../create-preference/post` | «máximo de 64 caracteres y solo debe contener números, letras, guiones (-) y guiones bajos (_)» | Caso 3, paso 3; 7b |
| MP-10 | `notification_url`: https y hasta 248 caracteres | Confirmada | `reference/.../create-preference/post` | «máxima de caracteres … 248 … Es obligatorio el uso del protocolo ("https")»; «esta URL no es validada» | Caso 2, paso 2 |
| F-source_news-webhooks | `source_news=webhooks` deja solo avisos de Webhooks | **No figura** en la doc revisada (solo `source_news=ipn`): se sostiene por lo observado en producción | `docs/your-integrations/notifications/ipn` | «es posible agregar el parámetro source_news=ipn» | Caso 2, paso 2; bloque 7 |
| F-x-signature | Firma `x-signature` (`ts`, `v1`, plantilla `id;request-id;ts`) | Confirmada. Los 10 minutos de tolerancia son decisión de TuTiempo (`mp-webhook/index.ts:112`), la doc no da un valor | `docs/checkout-pro/payment-notifications` | «id:[data.id_url];request-id:[x-request-id_header];ts:[ts_header];» | Caso 3, validaciones |
| F-firma-notification_url | Los avisos a la `notification_url` de la preferencia vienen firmados | Parcial: se apoya en una frase general y en lo observado (`mp_webhook_status`), no en una regla para `notification_url` | `docs/your-integrations/notifications/webhooks` | «Mercado Pago siempre incluirá la clave secreta en las notificaciones Webhooks» | Caso 3, validaciones |
| F-expiracion | `expiration_date_to` es el límite para pagar | Parcial: el formato que manda el código no es el del ejemplo; la doc no dice qué pasa con un pago empezado antes | `docs/checkout-pro-preferences/additional-settings/term-of-preference` | «la fecha de vencimiento definiendo un límite máximo de pago» | Caso 3, paso 2 |
| F-binary_mode | `binary_mode`: solo aprobado o rechazado | Confirmada (puede bajar la tasa de aprobación) | `docs/checkout-pro-preferences/additional-settings/binary-mode` | «el pago solo puede ser aprobado o rechazado» | Caso 3, paso 2 |
| F-auto_return | La vuelta a TuTiempo después de pagar | Parcial: solo con compra aprobada con tarjeta de crédito | `reference/.../create-preference/post`; `docs/checkout-pro-preferences/configure-back-urls` | «aprobada con tarjeta de crédito» | Caso 3, paso 5 |
| F-prueba-real | La prueba del webhook con un cobro real | Parcial: con credenciales de prueba no llegan avisos | `docs/checkout-pro/payment-notifications` | «Los pagos de prueba, creados con credenciales de prueba, no enviarán notificaciones» | Caso 3, riesgos; bloque 7 |
| MP-7 | Una preferencia de marketplace tiene un solo cobrador | Parcial: deducido (token del vendedor, un `collector_id`), no escrito así | `docs/checkout-pro-preferences/how-tos/integrate-marketplace`; `docs/split-payments/split-1-1/integration-configuration/integrate-marketplace` | «utilizando necesariamente el token de acceso para cada vendedor» | Caso 2 |
| MP-11 | `marketplace_fee` sin `marketplace` | Confirmada la contradicción: la referencia exige `marketplace`, las guías no lo mandan, TuTiempo tampoco (`mp-create-preference/index.ts:56`). No se toca sin prueba real | `reference/.../create-preference/post` | «solo se puede enviar si también se ha definido un marketplace válido» | Caso 2 |
| MP-14 | Una llave por vendedor, obtenida por OAuth | Confirmada en parte: la doc no dice que sea única por `user_id`; varias cuentas por negocio (F2-2) es un modelado de TuTiempo | `docs/split-payments/split-1-1/integration-configuration/integrate-marketplace` | «el token de acceso para cada vendedor que fue obtenido a través de OAuth» | Caso 2 (F2-2) |
| MP-12a | Devoluciones hasta 180 días | Confirmada (desde la aprobación del pago) | `docs/checkout-pro-preferences/additional-settings/refunds-and-cancellations` | «dentro de los 180 días posteriores a la aprobación del pago» | E-5 |
| MP-12b | La devolución necesita saldo del vendedor | Confirmada | `docs/checkout-pro-preferences/additional-settings/refunds-and-cancellations` | «Es necesario contar con saldo suficiente en la cuenta» | Caso 2, paso 4; E-5 |
| MP-12c / F2-MP12 | Cómo se reparte la devolución | Confirmada: en proporción entre vendedor y marketplace (no sale solo del vendedor) | `docs/split-payments/split-1-1/integration-configuration/integrate-marketplace` | «de forma proporcional para las partes involucradas» | Caso 2, paso 4 |
| MP-12d | `mp-refunds` devuelve el total | Parcial: manda siempre `amount` (`mp-refunds/index.ts:28`), que para la referencia es devolución parcial; no aclara si un `amount` igual al total cuenta como total | `reference/online-payments/checkout-pro-preferences/create-refund/post` | «Si el campo de suma ha sido completado, creará un reembolso parcial» | Bloque 7 |
| F2-REVOCA | Revocar borra las llaves; también un cambio de contraseña | Confirmada | `docs/security/oauth/management` | «desencadena la eliminación de todos los tokens» | E-5 |
| MP-3 / MP-3b | El `refresh_token` es de un solo uso | Confirmada en la referencia y en «Renovar»; la introducción de OAuth dice lo contrario | `reference/authentication/oauth/_oauth_token/post`; `docs/security/oauth/introduction` | «Después de que un refresh_token es usado, se vuelve inválido» / «puede ser reutilizado» | Bloque 1 (R-T1) |
| MP-5 / MP-5-formato | Tópico `mp-connect` y su formato | Confirmada | `docs/checkout-api-orders/optional-notifications` | «application.authorized (vinculación) y application.deauthorized (desvinculación)» | 7b |
| F2-REVOC-COBERTURA | `mp-connect` detecta la revocación | Parcial: solo vinculación y desvinculación; `/oauth/token` responde 400 con un grant revocado | `docs/security/oauth/management` | «cada vez que un vendedor autorice o desautorice tu aplicación» | 7b; bloque 1 (R-T2) |
| MP-16 | Llamada de solo lectura (`GET /users/me`) y el 401 | Parcial: aparece solo como ejemplo de header, en `api.mercadolibre.com`; el código de una llave revocada no está documentado | `docs/checkout-pro-preferences/additional-content/credentials` | «si realizas un llamado GET al recurso `/users/me`» | 7b; bloque 7 |
| F2-REAUT | La llave anterior cuando el vendedor vuelve a autorizar | **No figura** en la doc revisada: a la prueba real | `docs/security/oauth/management` | — | Bloque 7 |
| F2-DOBLE | Dos autorizaciones del mismo `mp_user_id` conviven | **No figura** en la doc revisada: a la prueba real | `reference/authentication/oauth/_oauth_token/post` | «solo por el client_id con el que está asociado» | Bloque 7 |
