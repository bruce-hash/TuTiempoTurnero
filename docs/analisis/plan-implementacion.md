# Plan de implementación de F1, F2 y F3

**Fecha:** 29/11/2026
**Actualizado:** 4/12/2026, con las decisiones del cliente **D48 a D52** (`docs/01-decisiones.md`): el orden de D52, varias
cuentas de Mercado Pago con la regla de D49, la «cuenta que cobra» prevista desde F1 (D50), F3 sin CAPTCHA (D51) y el
bloque de D48.
**Base analizada:** rama `developer`, commit `9a5e6f0`, en producción en https://tutiempo.com.ar.
**Estado: análisis y propuesta; nada de esto está implementado** (el bloque D48 está empezado en su rama). Ningún bloque
empieza sin las decisiones de la Etapa 0 ni sin la autorización de Bruno (`CLAUDE.md`, «Forma de trabajo»), y antes de
cualquier migración en producción se le avisa a Bruno (D52).

**Documentos que integra:**
- `docs/analisis/auditoria-estado-actual.md` (AUD);
- `docs/analisis/funcionalidad-empleados.md` (F1);
- `docs/analisis/funcionalidad-multiples-mercado-pago.md` (F2);
- `docs/analisis/funcionalidad-reservas-invitados.md` (F3);
- `docs/analisis/impacto-arquitectonico.md` (IMP): modelo unificado (§2.2), invariantes (§5) y orden (§6). Este plan lo
  sigue. Donde un documento de funcionalidad y el IMP no coinciden, manda la resolución del IMP (§2.1, I-1 a I-18).

**Convenciones**
- Rutas relativas a la raíz del repo. `mig/X` = `supabase/migrations/X`.
- Lo que existe hoy se cita con archivo:línea, y de cada función, tabla o trigger se cita la última migración que la
  define, que es la vigente.
- Todo lo que no existe todavía es **PROPUESTA**, aunque no lo repita en cada línea: tablas, columnas, funciones, Edge
  Functions, archivos y pruebas nuevas salen de F1, F2, F3 o del IMP, con la sección citada.
- Las decisiones se nombran con el prefijo de su documento, porque los números chocan (IMP I-7): `AUD-DA-n`, `F1-DA-n`,
  `F2-n` (F2 §18), `F3-n` (F3 §18) y `X-n` (IMP §7).
- Tamaño relativo: **S** (horas a un par de días, un área), **M** (varias áreas, riesgo acotado), **L** (base + Edge
  Functions + frontend, o una invariante central). No hay fechas.

> **Vocabulario (una sola vez).** El pedido del cliente habla de modelos, controladores, Form Requests, policies y
> componentes Livewire. TuTiempo no es Laravel. Acá un "modelo" es una tabla de Postgres con sus claves foráneas. Un
> "controlador" o "servicio" es una función SQL `security definer` que la app llama por RPC, o una Edge Function de Deno.
> Un "Form Request" es un `check`, una constraint o un `raise exception` en SQL, más la validación de comodidad en
> `src/lib` y `src/actions`. Una "policy" o "middleware" es RLS, `grant`, `my_provider()`, `is_admin()` y `auth.uid()`.
> Un "componente" es una vista de `src/views` con sus acciones en `src/actions` y piezas de `src/ui`. Desde acá se usan
> solo los nombres reales.

---

## 0. Resumen

El orden es el de D52: **refuerzo de Mercado Pago → F1 (empleados) → cuentas secundarias (D49) → F3 apagado → cobro
real de prueba → prender F3**. P0 y R0 no los nombra D52: son requisitos previos de F1 y van donde hacen falta (§3.1).

| # | Bloque | Rama (PROPUESTA) | Tamaño | Depende de | Lo ve el cliente |
|---|---|---|---|---|---|
| **D48** | Sin aviso del costo de MP (`mp_cost_mismatch`) | `fix/sin-aviso-costo-mp` (en curso) | S | — | No; el admin deja de ver ese motivo en «Para revisar» |
| **0** | Decisiones registradas (D48 a D52 ya están; el resto, a medida que se tomen) | `feature/decisiones-d48` | S | — | No (documentos) |
| **P0** | Pruebas que faltan hoy (requisito de 2 y 3a) | `feature/p0-pruebas-reserva` | M | 0 (solo E-19) | No |
| **1** | Refuerzo de MP · F2 Etapa 1 «B reforzada» | `feature/mp-refuerzo-cuentas` | L | D48 (en `developer`) | **Sí**: avisos de MP al profesional; pagos que hoy se pueden devolver por error dejan de devolverse |
| **2** | R0 · refactor sin cambio de comportamiento (requisito de F1) | `feature/nucleo-reserva` | M | 1, P0 | No |
| **3a** | F1 Etapa 1 · base, con la cuenta que cobra prevista (D50) | `feature/empleados-base` | L | 2 | No (titular automático, todo igual) |
| **3b** | F1 Etapa 1 · frontend | `feature/empleados-pantallas` | L | 3a | **Sí**: equipo, agendas en paralelo, «¿Con quién?» |
| 3c | Liquidación por integrante (F2 C3): **con D49 probablemente no hace falta** | `feature/liquidacion-equipo` | S | 3b | Solo si se pide |
| **3d** | Cuentas secundarias de MP (D49; antes bloque 11) | `feature/mp-varias-cuentas` | L | 2, 3a, 3b | No hasta el bloque 8: sale apagado (§3.1) |
| **4** | F3 Etapa 1 · base | `feature/invitados-base` | L | 3a, 3d | No (`guests_on` apagado) |
| **5** | F3 Etapa 1 · Edge Functions | `feature/invitados-funciones` | M | 4 (en el repo) | No |
| **6** | F3 Etapa 1 · frontend | `feature/invitados-pantallas` | L | 3b, 5 | No hasta el bloque 8 |
| **7** | Cobro real de prueba (también con cuentas secundarias) | `feature/prueba-mp-real` | M | 1, 3d, 6 | No |
| 7b | Tópico `mp-connect` y separador (F2 §2.1.8-9) | `feature/mp-connect` | S | 7 | No |
| **8** | Prender las cuentas secundarias y `guests_on` | — (acciones del admin) | S | 7; para `guests_on`, además legales y retención (F3-15) | **Sí**: cada integrante cobra en su cuenta; reservas sin cuenta |
| 9 | F1 Etapa 2 · empleado con cuenta (opcional) | `feature/empleados-cuenta` | L | 3b | Sí, si se aprueba |
| 10 | F3 Etapa 2 | `feature/invitados-etapa2` | M | 8 y uso real | Sí |
| 11 | — (pasó a 3d: con D49 ya no es condicional ni va al final) | — | — | — | — |
| 12 | Mover un turno, `move_booking` (F02; solo si se aprueba F3-8 (b)) | `feature/mover-turno` | M a L | 3b, 6, 8 | Sí, si se aprueba |

Las cuentas secundarias se numeran **3d** para no mover la numeración de los bloques 4 a 8, que usan también F3 y el IMP.
El orden y su justificación están en §3. Lo que se puede entregar al cliente antes de terminar todo, en §5.

**«Modificar la reserva» (parte del pedido) queda fuera de la Etapa 1, para cuentas y para invitados.** Hoy nadie puede
mover un turno: en vivo, «otro horario» es una reserva nueva con su pago y `?reprogramar=<id>` solo lleva al detalle
(`src/router/pantallas.js:104-115`; `docs/00-estado-y-hallazgos.md:391-398`, F02). Mientras F3-8 no se decida por (b), el
invitado ve «Para cambiar el día, cancelá y reservá de nuevo» con el aviso de D07 (bloque 6). Si se aprueba (b), va el
bloque 12 (F3 §2.7).

---

## 1. Reglas que valen para todos los bloques

### 1.1 Forma de trabajo (`CLAUDE.md`)
- Cada bloque en `feature/<bloque>` desde `developer`, con PR a `developer`. Nunca commit a `main`. Commits chicos, en
  español.
- Al terminar cada bloque **se detiene y entrega**: qué hizo, archivos tocados, cómo probarlo, resultado de las pruebas y
  riesgos. No empieza el siguiente sin autorización.
- Ningún bloque termina con pruebas en rojo. El CI (`.github/workflows/pruebas.yml`) corre todo en cada PR.
- Producción la despliega **Bruno**: migraciones con `supabase db push`, Edge Functions con `supabase functions deploy`,
  `npm run build` y subida de `dist/` a Hostinger. Nadie más corre SQL contra un proyecto remoto.
- Cada bloque actualiza `CLAUDE.md` («Estructura»: los módulos nuevos, como hacen los bloques anteriores) y, si cerró un
  hallazgo, `docs/00-estado-y-hallazgos.md`.

### 1.2 Migraciones
- **Nombre:** `AAAAMMDDHHMMSS_<nombre>.sql` con la fecha y hora **del momento en que se crea** (`supabase migration new`).
  Tiene que ser posterior a la última que exista. Hoy la última es `mig/20261112130000_avisos_solos.sql`. Los nombres de
  este plan van sin fecha (`<ts>_mp_refuerzo_cuentas.sql`) a propósito: los ejemplos de F1 §5
  (`20261129120000_empleados.sql`) y de F3 §5 (`20261130120000_reservas_invitados.sql`) son anteriores a los del bloque
  1, que va primero. Si se tomaran tal cual, el orden de las migraciones quedaría al revés del orden de los bloques.
- **Idempotentes y re-ejecutables dos veces** sobre una base con datos (`pruebas/test_cobros.py:958-975`), con las reglas
  de F1 §5.0:
  - `if not exists` en tablas, columnas e índices; cada `add constraint` dentro de un `do $$` con guarda en
    `pg_constraint`;
  - **no agregar parámetros a `slot_starts` ni a `slot_fits`**: `slot_fits` es `language sql` y su llamada queda ambigua en
    la segunda corrida (F1 §5.0.3). Se crean funciones nuevas (`staff_slot_starts`, `staff_slot_fits`);
  - firma nueva = `drop function if exists <firma vieja>` + `create` + otra vez `revoke … from public, anon, authenticated`
    y `grant` (como `confirm_payment`, `mig/20261023215124_cobros.sql:291`, citado en F2 §5);
  - **una sola sobrecarga por función** al final de las dos corridas, comprobado con `pg_proc` en `test_cobros.py`.
- **Regla de fusión (IMP I-12):** cada `create or replace` copia la versión **vigente en ese momento** y cambia solo lo
  suyo. Las funciones que redefinen dos funcionalidades (`block_days`, `notify_booking`, `my_messages`, `emails_due`,
  `push_due`, `get_provider`) se redefinen en el orden fijo de los bloques, que con D52 es: D48 → F2-1 → R0 → F1 →
  cuentas secundarias (3d) → F3. `confirm_payment_core` la redefinen D48, el bloque 1 y el 3d, en ese orden: el bloque 1
  copia la versión de D48 (sin `mp_cost_mismatch`), no la de `mig/20261110175000_cuenta_suspendida.sql`.
- **Listas de `kind` (IMP I-18 e invariante 13):** `provider_notices_kind_check`, `client_messages_kind_check`,
  `email_outbox_kind_check` y `push_outbox_kind_check` son listas completas que se recrean con `drop constraint if
  exists` + `add constraint` desde la lista **vigente** más lo nuevo. Todo bloque que encola un aviso nuevo desde un
  trigger suma su `kind` al check de la cola **en la misma migración**: si falta, el insert falla dentro de la transacción
  que lo dispara (en el bloque 1, `mp_connect`). Cada bloque prueba un insert por cada `kind` nuevo.
- **Sin borrar datos.** Los cambios de datos (titulares, `staff_id`, `is_primary`) van en la misma migración y en el orden
  de F1 §5.3 o F2 §5.2.
- Después de cada migración: `npm run sql:build` y `npm run sql:check` (`package.json:31-32`; el CI lo verifica en
  `.github/workflows/pruebas.yml:48`).

### 1.3 Reglas no negociables que cada bloque verifica
Son las de `CLAUDE.md` más las 17 invariantes de IMP §5. Las que más pesan en este plan:
- **Dinero entero, calculado en la base.** Ningún integrante, cuenta ni invitado cambia la cuenta de `charge_parts`
  (`mig/20261103040000_comision_total.sql:114-115`). La app solo muestra (`chargeFor`, `src/lib/cobro.js`).
- **Un pago aprobado nunca queda sin turno ni sin devolución.** Hoy `confirm_payment` deja en revisión todo error de
  `confirm_payment_core` (`mig/20261025200359_cobros_revision.sql:56-68`). Todo lo nuevo que corre dentro de esa
  transacción va en un bloque `exception when others`, salvo `staff_unavailable`, que sale a propósito como
  `exclusion_violation` (F1 §5.4).
- **Tablas nuevas:** RLS prendida, `revoke all … from public, anon, authenticated`, grants explícitos también a
  `service_role` (H32). Funciones `security definer` con `set search_path = public`.
- **Hora:** `provider_tz` o `America/Argentina/Buenos_Aires`; nada de `current_date` (las pruebas, con `dt.datetime.now(TZ)`).
- **Nada de `service_role` en el frontend.** Secreto nuevo (`GUEST_LINK_KEY`) solo en Edge Functions. F3 no usa
  Turnstile (D51), así que no hay `TURNSTILE_SECRET_KEY`.
- **Compatibilidad:** un negocio de una persona, con una cuenta de MP y clientes con cuenta, funciona exactamente igual
  después de cada bloque. Lo nuevo para el público arranca apagado (`guests_on = false` y las cuentas secundarias hasta
  el cobro real de prueba, §3.1) o invisible (un solo integrante).

### 1.4 Contrato de `confirm_payment_core` (IMP I-4, invariantes 1 y 6)
La redefinen el bloque D48 (deja de sumar `mp_cost_mismatch`), el bloque 1 (R-W1) y el bloque 3d (`account_mismatch`).
Las tres versiones tienen que mantener:
- `link_client` solo con `uid` no nulo (`mig/20261110175000_cuenta_suspendida.sql:523`);
- `notify_booking(first_ok, 'conf')` una vez (`:524`);
- el choque de un hold vencido sale `slot_taken` y termina en devolución (`:470-478`);
- no reasigna un hold vencido a otro integrante ni a otra cuenta (X-6 (a)).

La prueba de F3 «aviso de invitado que falla a propósito» (F3 §15) se corre en el bloque 4 contra la versión vigente,
que con el orden de D52 ya es la del 3d (antes se pedía correrla otra vez en el bloque 11).

### 1.5 Paridad demo ↔ vivo
Cada función nueva lleva vista, `data-act`, `registerClick`/`registerSubmit` y `api.m.*` en vivo y en la demo
(`CLAUDE.md`, «Arquitectura del frontend»). Lo de la demo vive en `src/demo/` y nunca llega a producción
(`npm run test:sin-demo`). Sin datos de demo nuevos, `test:crawl`, `test:ancho` y `test:clicks` no ven las pantallas
nuevas (F1 §17).

### 1.6 Qué pruebas corre cada bloque
| Si el bloque toca… | Corre |
|---|---|
| Migraciones | `npm run sql:check`, `pruebas/test_db.py`, `pruebas/test_cobros.py`, `pruebas/test_emails.py`, `pruebas/test_push.py`, `pruebas/test_mudanza.py` y las suites nuevas (`test_load.py` desde P0, `test_empleados.py` desde 3a, `test_invitados.py` desde 4) |
| Edge Functions o cobros | `npm run test:funciones`, `npm run test:avisos`, `npm run test:webpush`, `deno check --config pruebas/funciones/deno.json supabase/functions/*/index.ts` |
| Frontend | `npm run test:unidad`, `npm run test:crawl`, `npm run test:ancho`, `npm run test:clicks`, `npm run test:sin-demo` |
| Cualquier cosa que llegue al navegador | `npm run test:e2e`, `npm run test:rutas`, `npm run test:captcha`, `npm run test:verificar`, `npm run test:pwa`, `npm run test:partes`, `npm run test:comparar` |
| `public/.htaccess` | `npm run test:htaccess`, `npm run test:litespeed` (ningún bloque lo prevé) |

Los nombres de los scripts son los de `package.json`. Las suites Python nuevas se suman al loop de bases limpias de
`.github/workflows/pruebas.yml:58-64` (hoy `tt tt_cobros tt_emails tt_push`), cada una con su base.

### 1.7 Despliegue y reversibilidad: qué quiere decir en este plan
- **Orden general:** secretos → Edge Functions compatibles con la base vieja y la nueva → migración → frontend. Cuando una
  Edge Function nueva necesita la migración, va al revés y el bloque lo dice.
- **Un cambio en `supabase/functions/_shared/`** obliga a desplegar de nuevo **cada** Edge Function que lo importa.
- **Migraciones:** no hay "bajada". Una migración ya aplicada se corrige con otra hacia adelante. Por eso "reversible"
  quiere decir, según el caso:
  - *el comportamiento se puede apagar* (un interruptor, como `guests_on`);
  - *la versión anterior del frontend o de la Edge Function sigue andando con la base nueva*, así que se puede volver a
    subir;
  - *irreversible*: la base guarda datos que la versión anterior no sabe leer (por ejemplo, turnos de dos integrantes a la
    misma hora). Se dice explícitamente.

---

## 2. Etapa 0 · Decisiones abiertas para Bruno y el cliente

Ninguna de estas reglas estaba en el SQL ni en `docs/01-decisiones.md`. Este plan **no las responde**: repite las
opciones y la recomendación de cada documento. El **4/12/2026** el cliente tomó **D48 a D52** (las registra en
`docs/01-decisiones.md` otra persona; acá solo se citan): las filas que esas decisiones contestan dicen **«Tomada (Dnn)»**
con lo decidido, y el resto sigue abierto con su recomendación. Las decisiones nuevas se registran con el formato de la
tabla existente (`| Dnn | Tema | Estado | Detalle |`), numeradas desde **D53** en el orden en que se tomen. Un bloque no
empieza hasta que sus decisiones estén marcadas «Tomada».

**Lo que decidió el cliente el 4/12/2026 (resumen; el texto que vale es el de `docs/01-decisiones.md`):**
- **D48:** `mp_cost_mismatch` ya no va a «Para revisar» ni a las alertas del admin; se sigue guardando el costo real (bloque D48).
- **D49:** varias cuentas de MP con la regla del cliente: la principal es la dueña (Andrea); cada secundaria (Pablo)
  conecta su propio MP y la principal la confirma. Turno con Pablo → cuenta de Pablo; con Andrea, o con «Cualquiera» y
  Andrea libre → Andrea; Andrea bloqueada y Pablo libre → Pablo; los dos bloqueados → el horario no se ofrece. La cuenta
  se fija al reservar, antes de pagar; el precio se calcula con la cuenta que cobra; no se da de baja a un empleado ni se
  desconecta su MP con turnos pagados a futuro (bloque 3d).
- **D50:** flujo de F1 (servicio → quiénes lo hacen → con quién o «Cualquiera» → agenda de esa persona) y la cuenta que
  cobra prevista desde F1 (`bookings.charge_account_id`, null = la principal, y una sola función que la resuelve; bloque 3a).
- **D51:** F3 sin CAPTCHA; freno: seña obligatoria, límites de F3-4 con el tope por negocio de X-2 (b) y el hold de 10
  minutos (bloques 4 a 6 y 8).
- **D52:** el orden de este plan (§3.1) y avisar a Bruno antes de cualquier migración en producción.

### 2.1 Antes de P0 y del bloque 1

| Id (y equivalentes) | Pregunta | Opciones | Recomendación | Bloquea |
|---|---|---|---|---|
| **Orden** (IMP §6) | ¿En qué orden se programa? | — | **Tomada (D52):** refuerzo de MP → F1 → cuentas secundarias → F3 apagado → cobro real de prueba → prender F3; cada etapa en su rama con PR a `developer` | Todos |
| **E-19** (IMP §4; AUD D-2) | Preguntas previas (`p_intake`): en vivo la app manda siempre `{}` (`src/api/live/admin.js:193`) y la Agenda no pide `intake` (`src/api/live/panel.js:33-35`) | a) Arreglarlo en P0. b) Declararlo fuera de alcance y dejarlo anotado | IMP: arreglarlo antes (P0) o declararlo fuera de alcance | P0 |
| **F2-1** (AUD-DA-6) | ¿Hace falta cobrar en varias cuentas o alcanza con saber cuánto generó cada uno? | a) Una cuenta por negocio + liquidación interna (C3). b) Varias cuentas por servicio. c) Por empleado (necesita F1) | **Tomada (D49): varias cuentas**, una principal (la dueña) y secundarias por integrante, con la regla del cliente. Reemplaza la recomendación (a) de F2. La pregunta de facturación que F2 ponía como condición de (b)/(c) no la contesta D49: queda anotada para Bruno | 1 (sigue con una sola cuenta), 3c (probablemente no se hace), 3d |
| **F2-3** (AUD-DA-1) | ¿La misma cuenta de MP en dos negocios? | a) No, solo para conexiones nuevas (`account_in_use`). b) Sí, con R-W1 arreglado | **a**, y arreglar R-W1 igual. Antes, Bruno corre una consulta de solo lectura en producción para saber si ya hay cuentas compartidas. Con D49 vale también para cada secundaria | 1 |
| **F2-10** | Controles ante un cambio de cuenta (R-S1) | a) Bitácora y aviso por email y campanita. b) Además, confirmar en el panel toda cuenta nueva. c) Además, sesión reciente | **a** en el bloque 1 (abierta). **b para las secundarias: Tomada (D49)**, la principal las confirma antes de que cobren (bloque 3d) | 1, 3d |

### 2.2 Antes del bloque 3 (F1 Etapa 1)

| Id (y equivalentes) | Pregunta | Opciones | Recomendación |
|---|---|---|---|
| **F1-DA-1** | D31 por integrante | a) La secuencia se calcula contra los turnos del integrante y los bloqueos del local. b) Contra todo el negocio | **a**, y cambiar el texto de D31 (`docs/01-decisiones.md:38`) |
| **F1-DA-2** (AUD-DA-2) | ¿Empleados con cuenta? | a) Etapa 1 sin cuenta, Etapa 2 opcional. b) Obligatoria. c) Nunca | **a** |
| **F1-DA-3** | Tope de integrantes por negocio | 10 / 20 / sin tope | **20** |
| **F1-DA-4** | «Cualquiera»: ¿se ofrece? ¿a quién se asigna? | a) Menos minutos tomados ese día, después `sort`. b) Siempre `sort`. c) Al azar. d) No ofrecerlo | **Se ofrece: Tomada (D50).** **A quién se asigna: abierta.** Recomendación: **a**, probando el siguiente candidato si el elegido se ocupa en ese instante. Con D49 pesa en la plata: ver «F1-DA-4 y la plata» en §2.4 |
| **F1-DA-5** | Horario propio, ¿dentro del del local? | a) Libre. b) Dentro | **a** (el cierre del local vale igual para todos) |
| **F1-DA-6** (AUD-DA-5, IMP I-9) | Vacaciones de un integrante con turnos confirmados | a) Como D09. b) Cancelar con devolución (D08). c) No dejar bloquear hasta reasignar o cancelar | **c** |
| **F1-DA-7** | Reasignar: ¿respetar la secuencia D31 del destino? | a) Libre y dentro de su horario. b) En su secuencia | **a** |
| **F1-DA-8** (y X-3, X-7) | ¿Avisar al cliente cuando cambia el integrante? ¿Nombrarlo en los avisos? | a) Aviso nuevo (nuevos `kind`). b) No avisar. c) Solo `{profesional}` en los avisos de siempre | **a + c**. Si es (a), X-3: también al invitado por email. X-7: «negocio + con Lucía» |
| **F1-DA-9** (y X-6) | Pago tardío de un hold de un integrante desactivado, o de «Cualquiera» con el integrante ocupado | a) Devolución `slot_taken`. b) Motivo propio o reasignar dentro de `confirm_payment_core` | **a** (no redefine `confirm_payment_core`) |
| **F1-DA-10** | ¿Foto del integrante? | Sí / no | **No** en la Etapa 1 |
| **F1-DA-14** | Finanzas por integrante | Ahora / más adelante / nunca | **Más adelante** (decide el bloque 3c). Con D49 la seña de cada integrante con cuenta propia ya entra en su Mercado Pago, así que el 3c probablemente no haga falta |
| **F1-DA-15** | Turno a mano por RPC con validación de horario y servicio | Ahora / más adelante | **Más adelante** |
| **F1-DA-16** | Reseñas por integrante | Sí / no | **No** |
| **F1-DA-17** | Baja de un integrante con turnos | a) Reasignar o cancelar antes (D08). b) Cancelar todo con devolución | **a**. Con D49, además, el integrante con cuenta secundaria no se da de baja mientras tenga turnos pagados a futuro (guarda del bloque 3d) |
| **F1-DA-18** | ¿El titular tiene que atender? | a) Se puede desactivar si queda otro. b) Nunca se desactiva. c) Preguntar «¿Vos también atendés?» | **a + c** |
| **F1-DA-19** | Turnos futuros cuando a un integrante se le saca un servicio | a) Quedan con él; la función devuelve la lista. b) No dejar sacarlo | **a** |
| **F1-DA-20** | Serie (D15) | a) Toda con el mismo integrante. b) Cada semana con quien esté libre | **a** |
| **F1-DA-21** | Feriados (D39) por integrante | a) Del negocio. b) Cada integrante | **a** |
| **F1-DA-22** | Nombre único entre activos | Sí / no | **Sí** |
| **F1-DA-23** | Servicio nuevo con equipo: ¿a quién se asigna? | a) A todos los activos. b) Al titular. c) A nadie | **a** |
| **F1-DA-24** | `provider_occupancy` con equipo | a) Por integrante. b) Normalizada | **a** |
| **F1-DA-25** | Precio y duración por integrante | a) Iguales. b) Por integrante | **a** (b es otra funcionalidad: toca dinero) |
| **F1-DA-26** | Ofertas a seguidores con equipo | a) Siempre de un integrante. b) También «con cualquiera» | **a** |
| **X-5** | Datos personales de los integrantes (nombre público en `get_provider`, retención) | a) Nombre de pila con consentimiento, anonimizado al borrar el negocio. b) Igual, más al desactivar. c) Sin cambios | **a**, y sumarlo a `/privacidad` y `docs/11-legales.md` |

### 2.3 Antes de los bloques 4 a 6 (F3 Etapa 1)

| Id (y equivalentes) | Pregunta | Opciones | Recomendación |
|---|---|---|---|
| **F3-1** (AUD-DA-8) | ¿Email obligatorio? | a) Sí. b) Opcional | **a** |
| **F3-2** (AUD-DA-8) | ¿Emails a direcciones sin confirmar? (D25 dice «solo a emails confirmados», `docs/01-decisiones.md:31`) | a) Sí, solo los de una reserva pagada. b) Verificar antes con un código | **a**, y cambiar D25 |
| **F3-3** | Servicio de precio 0 | a) Solo con cuenta (`guest_needs_deposit`). b) Permitirlo | **Tomada (D51): a**. Seña obligatoria: no hay reserva sin cuenta sin pagar seña, y un servicio de precio 0 no se ofrece sin cuenta |
| **F3-4** (AUD-DA-9) y **X-2** | Límites y su alcance; con equipos de hasta 20, el tope por negocio | F3-4: 2 holds y 6 intentos en 24 h por `email_key` y por celular, 3 holds por negocio, sin IP. X-2: a) fijo por negocio, b) por integrante activo con un máximo, c) fijo más alto | **Tomada (D51):** F3-4 como está y X-2 **b** (3 holds por negocio más algunos por cada integrante activo, con un máximo). **Pendiente:** cuántos por integrante y el número máximo. El hold sigue durando 10 minutos, igual que con cuenta |
| **CAPTCHA** (F3 §8.3, Turnstile en `guest-booking`) | ¿CAPTCHA en la reserva sin cuenta? | a) Turnstile en «Tus datos», verificado en `guest-booking`. b) Sin CAPTCHA | **Tomada (D51): b, sin CAPTCHA.** Ni `captchaBox("guest")`, ni `TURNSTILE_SECRET_KEY`, ni `captcha_failed`. El riesgo que queda está escrito en el bloque 8 |
| **F3-5** | ¿Interruptor por negocio (`guests_ok`)? | a) Sí, prendido por defecto. b) Solo el global | **a**. D51 cuenta con él como salida si hay abuso: **confirmar** que se hace (sigue abierta) |
| **F3-6** | Series para invitados | Sí / no | **No** en la Etapa 1 |
| **F3-7** | Vida del enlace | — | Fin del último turno + 30 días; `tt_reserva` vence al terminar el turno |
| **F3-8** (AUD-DA-11, IMP E-4) | ¿Modificar la reserva? Hoy no existe para nadie (F02, `docs/00-estado-y-hallazgos.md:391-398`) | a) Etapa 1 sin modificar: «Para cambiar el día, cancelá y reservá de nuevo», con el aviso de D07 (pierde la seña). b) `move_booking` para todos, cuentas e invitados (bloque 12, F3 §2.7), decidiendo además hasta cuánto antes, cuántas veces y qué pasa si el horario nuevo tiene otro precio (b1: solo al mismo precio, `move_price_changed`; b2: la diferencia al resto del local; b3: cobrar o devolver la diferencia online) | **a** en la Etapa 1. Si el cliente lo quiere ya, **b con b1 y un solo cambio por turno**: es lo único que no mueve dinero. b3 no, sin un análisis aparte (F3 §18, decisión 8) |
| **F3-9** (AUD-DA-11) | Cancelación del invitado | — | La misma regla D07 (`docs/01-decisiones.md:13`), con la revisión legal pendiente (L10) |
| **F3-10** | ¿Constancia por email cuando cancela el invitado? | Sí / no | **Sí** para el invitado; para las cuentas, que decida Bruno |
| **F3-11** | ¿Pedido de reseña al invitado? | Sí / no | **No** |
| **F3-12** (AUD-DA-10, X-4, IMP I-8) | ¿Un cliente bloqueado (D45) puede reservar como invitado? | a) Aceptar el hueco, con `guests_ok` de salida. b) Bloquear por celular o email, con `no_slots` | **a** en la Etapa 1; b en la Etapa 2 si hay casos |
| **F3-13** (AUD-DA-10) y **X-8** | Cuenta de negocio (D33) que reserva como invitado | a) Rechazar con `business_account` (revela el tipo de cuenta). b) Aceptar el hueco. c) Rechazar con un error genérico | IMP: **c** (F3 recomendaba a) |
| **F3-15** (AUD-DA-12) | Retención y borrado de los datos del invitado, y **en qué etapa**. Con la Etapa 1 sola, `guests_purge` borra solo enlaces y los datos de `booking_guests` (nombre, apellido, celular, email) quedan sin plazo; la Privacidad vigente promete la supresión a pedido por email (`src/views/legal/privacidad.js:20`, Ley 25.326) | a) Traer a la Etapa 1 (bloques 4 y 6) `guest_forget(p_token)` y la anonimización por retención en `guests_purge`. b) Dejarlos en la Etapa 2 (bloque 10) y, antes de prender `guests_on`, tener el plazo aprobado por el abogado y un procedimiento escrito para atender a mano los pedidos por email (lo corre Bruno en el SQL Editor). c) No prender `guests_on` hasta la Etapa 2. Plazo: en el repo no hay ninguno | **a**, con **180 días** después del último turno y sin turnos futuros confirmados (la misma razón que las cuentas de MP desconectadas, `docs/02-puesta-en-marcha.md:392-393`). Confirmar con el abogado. Decidir también si al anonimizar el nombre pasa a «Cliente eliminado», como `delete_my_account` (`mig/20261001000004_functions.sql:565,568`). **Sea cual sea la opción, es condición del bloque 8** (F3 §18, decisión 15; §19) |
| **F3-17** | Textos legales (`src/views/legal/terminos.js:21`, `privacidad.js:17`, menores L14) | — | Pasárselos al abogado antes de prender `guests_on`, junto con F3-15, y registrarlo en `docs/11-legales.md` |
| **F3-18** | ¿Email inmediato? | — | Cron de 5 minutos en la Etapa 1 |
| **F3-19** | ¿El admin ve el email del invitado? | Sí / no | **No** en la Etapa 1 |
| **F3-20** y **F2-8** | Prueba con MP real | Proyecto de prueba aparte / cobro controlado en producción | **Proyecto de prueba aparte** (`docs/10-despliegue-prueba.md`) |
| **F3-21** y **X-9** | Registrar todo como D48+ | — | D48 a D52 ya están; el resto, desde D53, en el bloque 0 |

### 2.4 Antes del bloque 3d (cuentas secundarias, D49)

| Id (y equivalentes) | Pregunta | Recomendación | Bloquea |
|---|---|---|---|
| **F2-4** | Prioridad de asignación | **Tomada (D49): la regla del cliente** (reemplaza «integrante > servicio > principal» de F2): turno con una secundaria → esa cuenta; con la principal, o «Cualquiera» con la principal libre → la principal; principal bloqueada y una secundaria libre → la secundaria; todos bloqueados → no se ofrece. La asignación por servicio de F2 §5.2 no la pide D49 | 3d |
| **F2-6** (AUD-DA-7) | ¿Quién conecta la cuenta del empleado? | **Tomada (D49):** cada secundaria conecta su propio Mercado Pago (OAuth) y la principal la confirma desde su panel antes de que cobre | 3d |
| **Varias secundarias libres** (D49) y **F1-DA-28** | Principal bloqueada y más de una secundaria libre: ¿«menos turnos» o «menos minutos»? | **PENDIENTE DE CONFIRMAR con el cliente:** D49 dice la que menos **turnos** tenga ese día, igual que «Cualquiera»; F1-DA-4 (a) recomendaba «menos **minutos**». F1-DA-28: una sola regla para los dos lugares | 3a (orden de candidatos), 3d |
| **F1-DA-29** | «Cualquiera» en un servicio que la principal no hace | Abierta (F1): la regla de D49 supone que la principal puede atender; decidir a qué cuenta va y a quién se asigna | 3d |
| **F1-DA-4 y la plata** (D49, observación) | Con «Cualquiera» y la principal libre, la seña va a la principal, pero quién atiende lo decide F1-DA-4 (abierta). Si «Cualquiera» le da el turno a otra persona, el turno y la plata quedan en personas distintas | El diseño lo permite igual (`charge_account_id` aparte de `staff_id`, D50). **Recomendación:** que «Cualquiera» asigne primero a la principal cuando está libre, para que coincidan. Lo decide el cliente | 3a (orden de candidatos), 3d |
| **F2-2** (F2 §18.2; no lo cubre D49) | Integrante sin secundaria conectada, o con la secundaria sin confirmar o revocada: ¿cobra la principal o no hay seña online? ¿Y «Cualquiera» si la titular no atiende (F1-DA-18)? | Abierta. Opciones de F2: cobrar en la principal (null = la principal, como en F1 y D50) o no cobrar seña online (sin respaldo silencioso). Confirmar con el cliente | 3d |
| **F2-14** (F2 §18.14) | Serie (D15) reservada con «Cualquiera»: ¿cada semana resuelve su cuenta? | Recomendación de F2: toda la serie usa la cuenta del primer turno (`checkout_open` exige una sola cuenta por cobro) | 3d |
| **F2-5** | Reasignar un turno o un servicio con turnos reservados | a) Lo pagado queda en la cuenta que cobró (`charge_account_id` no cambia) | 3d |
| **F2-7** | Plazo de acreditación por cuenta | Por cuenta (cambia D30, `docs/01-decisiones.md:36`). D49 pide que el precio salga con la cuenta que cobra, que es lo que hace el plazo por cuenta: confirmar | 3d |
| **F2-9** | D03, quién paga la comisión (`docs/01-decisiones.md:9`, «Abierta») | Cerrarla antes de multiplicar cuentas | 3d |
| **F2-11** | Integrante que revoca su cuenta desde Mercado Pago con turnos pagados (la guarda de D49 frena la desconexión desde TuTiempo, no la revocación desde MP) | a) Devolución a mano, el dueño responde ante el cliente; escrito en los términos. Falta decidir además (verificación del 29/11/2026, MP-12c y F2-MP12, §8.1): si la cuenta que cobró no tiene saldo, MP deja que TuTiempo devuelva solo su parte y decida sobre el resto; eso también toca D08 | 3d (antes de prender las secundarias, bloque 8) |
| **F2-12** | `bookings.charge_account_id` visible como id opaco | a) Aceptarlo. La columna existe desde el 3a (D50) | 3a, 3d |
| **X-1** (IMP I-16) | «Cualquiera» con cuentas de distinto plazo: con D49 la cuenta de «Cualquiera» depende de si la principal está libre en ese horario, así que el total puede cambiar de un horario a otro | a) Ofrecer «Cualquiera» solo si todos los candidatos dan el mismo total. Revisarla con D49: el precio de cada horario sale de la cuenta que resuelve la regla y se muestra en la confirmación (C52) | 3d |
| **Pregunta de facturación** (F2-1) | Cada secundaria cobra a su nombre: ¿quién factura la seña? | No la contesta D49; anotarla para Bruno antes de prender las secundarias | 8 (secundarias) |

### 2.5 Antes de los bloques 9 y 10

| Id (y equivalentes) | Pregunta | Recomendación | Bloquea |
|---|---|---|---|
| **F1-DA-11** | Qué ve y hace el empleado con cuenta | Agenda con nombre y servicio, **sin teléfono ni notas**, nada que toque dinero (y IMP I-17: sin datos de `booking_guests`) | 9 |
| **F1-DA-12** (AUD-DA-3) | Cuenta del empleado y D33 | a) Sigue siendo cliente, un solo negocio, vinculación por **código** | 9 |
| **F1-DA-13** (AUD-DA-4) | Avisos al empleado | Dueño siempre; empleado por push | 9 |
| **F3-14** (AUD-DA-12, IMP I-10) | Pasar reservas de invitado a una cuenta | a) Solo con el token, sesión y el mismo email confirmado; `payments.client_id` pasa a la cuenta; puede reseñar; sin sellos por lo anterior | 10 |
| **F3-15** (AUD-DA-12) | Retención y borrado del invitado: la decisión se toma **antes del bloque 4** (§2.3), porque condiciona el bloque 8. Acá solo cuenta si salió (b): `guest_forget` y la anonimización van en el bloque 10 | 10 (si F3-15 (b)) |
| **F3-16** | Recuperar el enlace | «Reenviarme el enlace» con tope por dirección y respuesta única. F3 lo pedía con Turnstile; D51 sacó el CAPTCHA de la reserva sin cuenta: si se quiere uno solo para el reenvío, se decide acá | 10 |

### 2.6 Otras de la auditoría, independientes de F1, F2 y F3
- **D48** · aviso del costo de Mercado Pago: **Tomada (D48)**. El pago cuya comisión de MP no coincide con ningún plazo
  de la tabla ya no va a «Para revisar» ni a las alertas del admin; se siguen guardando `payments.mp_cost` y
  `mp_cost_expected` (los usa el Balance); los avisos de ese tipo que ya existen se marcan resueltos;
  `mp_term_mismatch` y los demás motivos no cambian. Se programa en el bloque D48.
- **AUD-DA-13** · lista de espera: la app promete un aviso que no existe (`src/actions/reserva.js:190`). Recomendación:
  cambiar el texto ya. Si se decide, entra en P0 como cambio chico de frontend.
- **AUD-DA-14** · D25 dice que las novedades del profesional van por email y el SQL no las encola (AUD B-13). Recomendación:
  corregir la decisión para que coincida con el SQL. Es solo un cambio de `docs/01-decisiones.md`, en el bloque 0.
- **AUD M-1** · el aviso mínimo no se aplica igual en la app (`src/lib/turnero.js:218`) y en la base
  (`comision_total.sql:102`). No es una regla nueva sino una diferencia de paridad. Recomendación de este plan: decidir
  en la Etapa 0 si se arregla en P0, porque el bloque 3a amplía la prueba de paridad del turnero y la heredaría.

### 2.7 Decisiones vigentes cuyo texto cambia
Si se toman las recomendaciones: **D31** (F1-DA-1), **D25** (F3-2 y AUD-DA-14), **D30** (F2-7, con el bloque 3d; además,
el «Para revisar» de `mp_cost_mismatch` que nació con D30 lo saca D48, `mig/20261101120000_cobro_d30.sql:13`). D45
no cambia en la Etapa 1 (X-4 (a)). Si cambia una regla de seña, comisión, devoluciones o borrado de datos, también
cambian `/privacidad` y `/terminos` (`CLAUDE.md`, «7/11 · Legales»).

---

## 3. Orden recomendado y por qué

### 3.1 Orden de los bloques (D52; IMP §6)
```
D48 sin aviso del costo de MP (en curso; se fusiona antes del bloque 1)
0 decisiones ─► 1 refuerzo MP ──────────────┐
          └───► P0 pruebas ─────────────────┴─► 2 R0 ─► 3a F1 base ─► 3b F1 pantallas ─┬─► 3d cuentas secundarias (apagadas)
                                                                                      ├─► 3c liquidación (con D49, probablemente no)
                                                                                      └─► 9 F1-E2 (opcional)
3d ─► 4 F3 base ─► 5 F3 funciones ─► 6 F3 pantallas ─► 7 cobro real de prueba (también secundarias) ─► 7b mp-connect
                                                                         │
                                                                         └─► 8 prender secundarias y guests_on ─┬─► 10 F3-E2
                                                                                                                └─► 12 move_booking (solo si F3-8 b)
```
- **D48 primero:** es chico, no depende de nada y ya está empezado (`fix/sin-aviso-costo-mp`). Redefine
  `confirm_payment_core`, que el bloque 1 vuelve a redefinir: con la regla de fusión (§1.2), D48 se fusiona antes y el
  bloque 1 copia su versión.
- **P0, requisito de R0 y de F1:** fija el comportamiento de hoy (antiabuso, concurrencia) antes de partir `book_slot` y de
  cambiar la constraint de no superposición. Hoy el antiabuso no tiene prueba (`pruebas/test_db.py:242` es
  `ok("demasiados holds bloqueados", True)`) y `test_load.py` usa `dt.date.today()` (`pruebas/test_load.py:52`). D52 no
  lo nombra; como el bloque 1 no toca `book_slot`, P0 puede ir en paralelo con el 1, pero tiene que estar en `developer`
  antes del 2.
- **Bloque 1 primero entre los grandes (D52):** arregla riesgos **de hoy** (AUD A-1 a A-4) y no depende de nada más que
  de D48. Además deja `confirm_payment_core`, `emails_due` y `push_due` en la versión sobre la que construyen F1, las
  secundarias y F3 (IMP I-4, I-12), y la bitácora, los avisos y R-T2 que después usa cada cuenta secundaria.
- **R0, requisito de F1:** D52 tampoco lo nombra, pero F1, las secundarias y F3 necesitan el núcleo de la reserva y
  `_shared/preferencia.ts`. Hacerlo una vez evita refactorizar varias veces la función más delicada (`book_slot`, unas 115
  líneas, `comision_total.sql:29-143`). Para el cliente es parte de la etapa F1.
- **F1 antes que las secundarias (D52):** la regla de D49 es por integrante, así que necesita F1 (sin F1 se terminaría
  proponiendo `mp_accounts.staff_id`, IMP I-2). F1 deja prevista la cuenta que cobra (D50): `bookings.charge_account_id`
  y una sola función que la resuelve, que en F1 devuelve siempre la principal. Las secundarias solo completan esa función.
- **Secundarias antes que F3 (D52):** F3 nace con la cuenta ya resuelta en el núcleo, así que `guest_book` y
  `guest-booking` no tienen lógica de cuentas propia ni hay que rehacerlos después. El orden de fusión queda D48 → F2-1 →
  R0 → F1 → 3d → F3 (§1.2).
- **F1 antes que F3:** F1 cambia la constraint central y la firma de `book_slot`. Si F3 llegara antes, habría que rehacer
  `guest_book`, `guest-booking` y la rama de invitado de `block_days` cuando llegue `p_staff` (IMP §6, «Por qué no otro
  orden»).
- **Observación de D52 (las secundarias antes del cobro real):** con este orden el bloque 3d llega a producción antes del
  bloque 7. **Las secundarias salen apagadas** (interruptor global, PROPUESTA del 3d) **o se validan en el proyecto de
  prueba aparte** hasta ese cobro real; se prenden en el bloque 8 solo si el 7 aprobó sus casos.
- **3a y 3b separados (PROPUESTA de este plan, no está en el IMP):** la base de F1 se puede desplegar sola porque, con un
  solo integrante por negocio, nada cambia y los clientes viejos siguen andando (F1 §16.7). Así el cambio de la constraint
  se despliega y se observa antes de que exista ningún equipo.
- **Cada etapa en su rama con su PR a `developer`** (D52), y antes de cualquier migración en producción se le avisa a
  Bruno.

### 3.2 Orden de despliegue en producción (lo hace Bruno)
Antes de cada paso con migración se le avisa a Bruno (D52).

| Paso | Qué | Por qué en ese lugar |
|---|---|---|
| 1 | Bloque D48: migración → frontend (admin) | La migración deja de sumar el motivo y resuelve los abiertos; el admin anterior anda igual con la base nueva |
| 2 | Bloque 1: migración → Edge Functions → frontend | `mp_connect` nueva conserva la llamada de 5 argumentos por el default de `p_actor` (F2 §5.1) |
| 3 | Bloque 2: migración y `mp-create-preference` (cualquier orden) | Mismo comportamiento por fuera |
| 4 | Bloque 3a: migración sola, en horario de poco uso | Cambia la constraint de `bookings` (F1 §16.2); `charge_account_id` queda null y la función devuelve la principal |
| 5 | Bloque 3b: frontend | Llama a `book_slot` con `p_staff`, que existe desde el paso 4 |
| 6 | Bloque 3d: migración (con las secundarias apagadas) → Edge Functions (todas las que importan `_shared/util.ts` y `_shared/preferencia.ts`, más `mp-oauth`) → frontend | Compatible mientras cada negocio tenga solo la principal; apagado hasta el paso 11 |
| 7 | Bloque 5: secreto `GUEST_LINK_KEY`, después `email-send` y `guest-booking` | `email-send` nueva tolera un `emails_due` sin la columna `guest` (F3 §8.3); `guest-booking` no la llama nadie todavía. Sin Turnstile (D51) |
| 8 | Bloque 4: migración | Con `guests_on = false` no cambia nada para nadie |
| 9 | Bloque 6: frontend | Sin `guests_on`, no muestra «Reservar sin cuenta» |
| 10 | Bloque 7 en el proyecto de prueba aparte (con cuentas secundarias); textos legales y retención del invitado (F3-15) aprobados | Condiciones del paso 11 (bloque 8) |
| 11 | Bloque 8: prender las secundarias (si el 7 aprobó sus casos) y `admin_set_guests(true)` (con sus condiciones) | Cada interruptor se puede apagar en cualquier momento |

Al revés no anda: si la migración del bloque 4 llegara antes que `email-send`, un email de invitado saldría con «Ver mis
turnos» → `/mis-turnos` (`supabase/functions/_shared/email.ts:33`), que pide sesión (F3 §19). El interruptor apagado evita
que eso pase aunque el orden falle.

---

## 4. Bloques

### Bloque D48 · Sin aviso del costo de Mercado Pago · **S** (en curso)

- **Objetivo:** aplicar D48. El pago cuya comisión de MP no coincide con ningún plazo de la tabla deja de ir a «Para
  revisar» y a las alertas del admin, sin perder el dato del costo real.
- **Rama:** `fix/sin-aviso-costo-mp` (ya creada desde `developer`; al 4/12 todavía sin commits propios). PR a `developer`.
- **Archivos:** migración nueva; `src/views/admin/revisar.js` (hoy explica el motivo en `:51` y lo muestra con el costo en
  `:109`); su equivalente en `src/demo/` si la demo siembra ese motivo; `pruebas/test_cobros.py` y, si cambia la
  pantalla, `pruebas/e2e.js`.
- **Migración:** `<ts>_sin_aviso_costo_mp.sql`, con la fecha y hora de cuando se crea (§1.2):
  - `confirm_payment_core` (`create or replace`, misma firma, copiando la vigente,
    `mig/20261110175000_cuenta_suspendida.sql:403-527`): deja de sumar `mp_cost_mismatch` a `reasons` (hoy en `:436-438`)
    y sigue guardando `payments.mp_cost` y `mp_cost_expected` (los usa el Balance). `mp_term_mismatch` (`:433-435`) y los
    demás motivos no cambian. Un pago sin otros motivos queda `confirmed` en vez de `review`;
  - los pagos que ya están en revisión solo por ese motivo quedan resueltos (`review_resolved_at`,
    `mig/20261023215124_cobros.sql:93`; el índice `payments_review` de `:103` deja de verlos); los que tienen además otro
    motivo siguen abiertos por ese otro. Sin borrar datos (`review_reasons` queda como registro);
  - **a confirmar con Bruno:** el aviso `mp_cost` al profesional («Mercado Pago te cobró …», `cuenta_suspendida.sql:503-510`)
    hoy sale de la misma condición (`'mp_cost_mismatch' = any(reasons)`). D48 habla del admin y no dice nada de ese aviso:
    si se mantiene, se dispara con una variable propia en lugar de `reasons`; si se saca, es una regla más que se registra.
- **Funcionalidades:** el admin deja de ver ese motivo en «Para revisar»; nada cambia para el cliente ni para el
  profesional (salvo lo que se decida del aviso `mp_cost`).
- **Dependencias:** ninguna. Se fusiona **antes** del bloque 1, que vuelve a redefinir `confirm_payment_core` sobre esta
  versión (§1.2).
- **Pruebas:** las de base y cobros (§1.6) y las de frontend si cambia `revisar.js`. Casos: un pago con un costo de MP que
  no es de ningún plazo queda `confirmed`, con `mp_cost` y `mp_cost_expected` guardados y sin `mp_cost_mismatch`; un pago
  con `mp_term_mismatch` sigue en revisión con su aviso `mp_term`; un pago viejo en revisión solo por `mp_cost_mismatch`
  queda resuelto y uno con dos motivos sigue abierto; `TODO_EN_UNO.sql` dos veces y una sola sobrecarga de
  `confirm_payment_core`.
- **Criterios de aceptación:** ningún pago nuevo entra a «Para revisar» por `mp_cost_mismatch`; el Balance sigue leyendo
  el costo real; las pruebas de D16, D17, D18, D28, D29 y D43 siguen en verde sin cambios.
- **Riesgos:** redefinir `confirm_payment_core` (AUD M-11): copiar la vigente y diff mínimo, con el contrato de §1.4.
  Dejar de mirar un costo distinto del esperado: el dato sigue en `payments` y en el Balance.
- **Despliegue:** aviso a Bruno → migración → frontend del admin. Reversible en el frontend; la migración se corrige
  hacia adelante.

### Bloque 0 · Decisiones registradas · **S**

- **Objetivo:** que ningún bloque programe una regla de negocio sin decisión (`CLAUDE.md`: «No inventes reglas de
  negocio»).
- **Archivos:** `docs/01-decisiones.md` (D48 a D52 ya las registra otra persona; las que se tomen después, desde D53, y
  los textos de §2.7); `docs/11-legales.md` (pendientes de F3-17 y X-5); `docs/02-puesta-en-marcha.md` (no activar
  «Anonymous sign-ins», F3 §12; AUD D-5).
- **Migraciones:** ninguna.
- **Funcionalidades:** ninguna.
- **Dependencias:** respuestas de Bruno y del cliente. La consulta de solo lectura de F2-3 la corre Bruno.
- **Pruebas:** ninguna (solo documentos). `npm run test:unidad` si se tocó algo en `src/` (no debería).
- **Criterios de aceptación:** cada decisión de §2.1 a §2.3 figura como «Tomada» o «Abierta» con su número D48+ y su
  prefijo de origen; las de §2.4 tienen que estar tomadas antes del 3d, y las de §2.5 pueden quedar «Abiertas» hasta su
  bloque.
- **Riesgos:** decisiones a medias que se descubren programando. Mitigación: un bloque que encuentra una regla sin decidir
  se detiene y pregunta.
- **Despliegue:** nada.

### Bloque P0 · Pruebas que faltan hoy · **M**

- **Objetivo:** fijar con pruebas el comportamiento actual de la reserva antes de tocarla.
- **Archivos:**
  - `pruebas/test_db.py`: reemplazar el placeholder de `:242` por pruebas reales de `too_many_holds` y `too_many_attempts`
    (`comision_total.sql:56-61`).
  - `pruebas/test_load.py`: "hoy" de Buenos Aires en lugar de `dt.date.today()` (`:52`); `mp_accounts` para sus negocios
    (hoy no tienen, AUD §6.4), por ejemplo con el patrón de `conectar_mp` de `pruebas/test_db.py:35-37`.
  - Prueba concurrente de reservas (IMP Caso 5): dos conexiones de Postgres reales contra el mismo horario, casos a, b, e y
    g de hoy (los de integrantes e invitados se suman en 3a y 4). Puede vivir en `test_load.py` o en una suite aparte.
  - `.github/workflows/pruebas.yml`: sumar la suite al job `base` con su base limpia (`:58-64`).
  - Si se decidió E-19 (a): `src/api/live/admin.js:193` (mandar el `intake` real) y `src/api/live/panel.js:33-35` (pedir
    la columna).
  - Si se decidió AUD-DA-13: el texto de `src/actions/reserva.js:190`.
- **Migraciones:** ninguna.
- **Funcionalidades:** ninguna nueva.
- **Dependencias:** E-19 y AUD-DA-13 decididas (si no, esas dos partes quedan afuera).
- **Pruebas:** las Python de base (§1.6); con cambios de frontend, también las de frontend y navegador.
- **Criterios de aceptación:**
  - `test_db.py` falla si se saca el control de `too_many_holds` o de `too_many_attempts` de `book_slot`;
  - la prueba concurrente da exactamente un ganador sobre el mismo horario y el otro recibe `slot_taken`, en el CI;
  - `test_load.py` corre en el CI con el "hoy" de Buenos Aires (también entre las 21 y las 24 h).
- **Riesgos:** pruebas concurrentes inestables. Mitigación: sincronizar los hilos con una barrera y esperar el resultado de
  las dos transacciones; nada de `sleep` como sincronización.
- **Despliegue:** nada en la base ni en las funciones. Si entró E-19 o AUD-DA-13, un build del frontend (reversible: se
  vuelve a subir el anterior).

### Bloque 1 · Refuerzo de Mercado Pago, F2 Etapa 1 «B reforzada» · **L**

- **Objetivo:** que la cuenta de MP que cobra quede bien atribuida, que su vencimiento se avise y que no se pierdan llaves
  ni cobros sin registrar. En este bloque sigue habiendo **una** cuenta que cobra por negocio (`mp_accounts_one_active`,
  `mig/20261023215124_cobros.sql:36`). Las secundarias de D49 llegan en el 3d y usan lo que deja este bloque (bitácora,
  `mp_linked`, `mp_reconnect`, R-T1, R-T2, R-T3, `account_in_use`) para cada cuenta.
- **Archivos:**
  - Base: migración nueva (abajo).
  - Edge Functions: `supabase/functions/mp-oauth/index.ts` (`created_by` en el state, `p_actor`, `cuenta_en_uso` en la
    vuelta; hoy todo error vuelve como `mp_error=error`); `supabase/functions/mp-webhook/index.ts` (todas las filas de
    `accountsByMpUser`, hoy solo las de `found[0]`, `:38-42`; `mp_webhook_ok` por cada negocio);
    `supabase/functions/_shared/util.ts` (`accountToken` revisa el resultado de `mp_account_refreshed`, hoy no lo mira,
    `:333-338`, R-T1); `supabase/functions/mp-create-preference/index.ts` (`X-Idempotency-Key` con la cuenta, hoy
    `pref-<ids>`, `:73`, R-C1); `supabase/functions/mp-reconcile/index.ts` (R-Q1); `supabase/functions/mp-refunds/index.ts`
    (R-T3).
  - Frontend: `src/views/prestador/perfil.js` (`lost`, `expiring_at`, `cuenta_en_uso` en `MP_BACK`, F2 §10.1);
    `src/ui/campanita.js` (`mp_reconnect` y `mp_linked` llevan a Perfil); `src/views/admin/revisar.js` (cuentas caídas,
    `shared_accounts`, motivo `shared_account`); `src/demo/` (sembrar `S.mpSt`, que hoy no existe en la demo) y
    `src/actions/prestador-perfil.js` (paridad).
  - Pruebas: `pruebas/test_cobros.py`, `pruebas/funciones/funciones.ts`, `pruebas/funciones/mp_falso.ts`,
    `pruebas/funciones/avisos.ts`, `pruebas/test_emails.py`, `pruebas/test_db.py`, `pruebas/test_mudanza.py`,
    `pruebas/e2e.js`, `pruebas/e2e_server.js`.
- **Migración:** `<ts>_mp_refuerzo_cuentas.sql` (F2 §5.1):
  - tabla `mp_account_log` (`provider_id` y `mp_account_id` con `on delete set null`, `action` con check, `actor`,
    `detail jsonb` acotado, índice `(provider_id, created_at desc)`); RLS sin políticas, `revoke all`, grants a
    `service_role`; nunca guarda llaves;
  - `mp_oauth_states.created_by uuid`;
  - `mp_connect`: `drop` de la firma de 5 y nueva con `p_actor uuid default null`; advisory lock por `mp_user_id`;
    `account_in_use` (si F2-3 (a)); log; aviso `mp_linked`. Grant solo a `service_role`;
  - `mp_disconnect()` (misma firma, log), `mp_account_error` (pasa a `plpgsql`, aviso `mp_reconnect` con ref por llave en un
    bloque que nunca falla, log);
  - check de `provider_notices.kind` (vigente en `mig/20261111140000_reservas_al_profesional.sql:18-21`) + `mp_linked`;
  - **email de `mp_linked`: tres piezas en esta misma migración** (F2 §5.1). El aviso nace dentro de `mp_connect` y el
    trigger `provider_notices_email` corre en esa transacción, así que una pieza que falte o no manda el email o corta la
    conexión:
    - **`email_outbox_kind_check`**: la versión vigente (`reservas_al_profesional.sql:22-24`;
      `supabase/TODO_EN_UNO.sql:11880-11882`) solo admite `conf, r24, r2, rev, bday, cancel, account, new_booking,
      client_cancel`. Se vuelve a crear con `drop constraint if exists` + `add constraint` sumando `mp_linked` (mismo
      patrón, idempotente). Sin esto, el insert del trigger falla, `mp_connect` se deshace y `mp-oauth` lo devuelve como
      `mp_error=error` (`supabase/functions/mp-oauth/index.ts:79`): **ninguna cuenta se podría conectar**;
    - **`provider_notices_email`** (vigente en `reservas_al_profesional.sql:78-97`; hoy ignora todo kind que no sea
      `suspended`, `reactivated`, `new_booking` o `client_cancel`, `:82`): suma `mp_linked` y lo encola con
      `kind = 'mp_linked'`, como `account` (`notice_id`, dueño, vence a los 3 días, `:92-94`). **No se mapea a
      `account`**: pasaría el check, pero `emails_due` le pondría el asunto de la reactivación y su regla de `stale`
      (F2 §5.1);
    - **`emails_due`** (vigente en `reservas_al_profesional.sql:102-157`): asunto propio y regla de `stale` (negocio
      borrado); no es opcional (`email_optional`, `mig/20261026033854_emails.sql:73-74`, no lo incluye). El asunto sale del
      SQL (`supabase/functions/email-send/index.ts:17`), así que `email-send` no cambia;
  - **push de `mp_linked` con el tipo `cobros`:** `provider_notices_push` ya manda como `cobros` todo kind sin caso propio
    (`reservas_al_profesional.sql:60-74`, el `else 'cobros'` de `:67`) y `cobros` está en `push_outbox_kind_check`
    (vigente en `avisos_solos.sql:86-89`), así que **`push_outbox_kind_check` no cambia**. El texto lo elige `push_due`
    (vigente en `mig/20261112130000_avisos_solos.sql`) mirando el kind del aviso de origen, como ya hace con `mp_connect`
    (`avisos_solos.sql:261-263`), y el del `mp_reconnect` previo al vencimiento. Si se prefiriera un tipo de push propio,
    habría que sumarlo a `push_outbox_kind_check` en esta migración: si no, el insert de `push_enqueue` corta
    `mp_connect` igual que el del email;
  - `my_mp_status` (`lost`, `expiring_at`), `admin_review` (cuentas caídas, `shared_accounts`), `purge_mp_accounts`
    (no purga con `mp_checkouts` abiertos, R-D1), `payment_review` (cuenta por el cobrador, R-V1);
  - `confirm_payment_core` (misma firma, sobre la versión del bloque D48): si los turnos son de otro negocio con el mismo
    `mp_user_id`, cambia `pid`/`acct` y suma `shared_account` (R-W1). Respeta el contrato de §1.4.
- **Funcionalidades:** R-W1, `account_in_use`, R-T1, R-T2, R-T3, R-D1, R-S1 (bitácora y `mp_linked`), R-V1, R-Q1, R-C1. R-R1
  (tópico `mp-connect`) y R-X1 (separador) quedan para el bloque 7b, porque dependen de una prueba real (F2 §2.1.8-9).
  - R-T1 se apoya en que cada `refresh_token` sirve una sola vez y el usado «se vuelve inválido» (MP-3, confirmada en la
    referencia de `/oauth/token`, §8.1). La introducción de OAuth dice lo contrario (MP-3b), pero el diseño supone un solo
    uso igual: guardar siempre el nuevo. Esto no depende de la prueba real.
  - **R-T2 es la red principal ante una llave que dejó de servir**, no el 7b: según la doc, el cambio de contraseña del
    vendedor, la limpieza por fraude y la de sesión también invalidan los tokens, y la doc no dice que manden `mp-connect`
    (F2-REVOC-COBERTURA, parcial, §8.1). `mp-connect` cubre solo la desvinculación. Con un grant revocado, `/oauth/token`
    responde **400**, no 401 («inválidos, han expirado, han sido revocados»): R-T2 no puede esperar un 401 de la renovación.
    (Ajuste por la verificación del 29/11/2026: el orden 1 → 7b no cambia, cambia el peso de cada uno).
- **Dependencias:** bloque D48 en `developer` (por `confirm_payment_core`); F2-3 y F2-10 (a) decididas. F2-1 ya está
  tomada (D49) y no cambia el alcance de este bloque. P0 puede ir en paralelo (§3.1).
- **Pruebas:** todas las de base y de Edge Functions (§1.6), más las de frontend y navegador por Perfil y «Para revisar».
  Casos nuevos (F2 §15): la misma cuenta en dos negocios con un aviso sin `?provider` se confirma en el negocio de los
  turnos, sin devolución y con `shared_account` (también con el hold vencido y el horario libre); `account_in_use` con dos
  conexiones de Postgres a la vez; `mp_reconnect` una vez por llave y otra vez después de reconectar y volver a vencer; un
  error dentro del aviso no frena `mp_account_error`; la purga respeta un checkout abierto; `payment_review` con
  `wrong_collector`; log y `mp_linked`; una sola firma de `mp_connect`, `mp_disconnect` y `payment_review` en `pg_proc`;
  `TODO_EN_UNO.sql` dos veces; R-W1 de punta a punta en `funciones.ts` con una fila de llave muerta; R-T1 con una
  escritura que falla. **`mp_connect` con el aviso `mp_linked` no falla** (`test_cobros.py`): conecta y deja una fila en
  `email_outbox` con `kind = 'mp_linked'` y otra en `push_outbox` con `kind = 'cobros'`, más un control que lee con
  `pg_get_constraintdef` los dos checks vigentes y verifica que admiten los kinds que encolan `provider_notices_email` y
  `provider_notices_push` (F2 §15). `test_emails.py`: el email de `mp_linked` aceptado por `email_outbox_kind_check`,
  con su asunto, reintento, `stale` con el negocio borrado y sin apagarse con el interruptor de los opcionales.
  `avisos.ts`: push, campanita y email de `mp_linked` desde la conexión real por `mp-oauth`, y el push del `mp_reconnect`
  previo y del vencido.
- **Criterios de aceptación:**
  - ningún caso de `test_cobros.py` termina con un pago aprobado sin turno confirmado y sin devolución registrada;
  - un `mp_user_id` activo en otro negocio no se puede conectar (`cuenta_en_uso` en la vuelta) y los duplicados que ya
    existan aparecen en «Para revisar» sin tocarse;
  - la conexión que no se puede renovar avisa al dueño (campanita y push) desde el primer fallo, y Perfil muestra «La
    conexión vence el …» o «Venció la conexión»;
  - cada conexión, reconexión y desconexión deja una fila en `mp_account_log` con `actor`, sin llaves;
  - conectar una cuenta nueva sigue andando (`mp_connected=1`) y deja el email `mp_linked` en la cola.
- **Riesgos:**
  - un kind nuevo que no entra en `email_outbox_kind_check` o `push_outbox_kind_check` corta `mp_connect` (la conexión
    falla para todos): las tres piezas en la misma migración y la prueba de `pg_get_constraintdef`;
  - redefinir `confirm_payment_core` (8 versiones, AUD M-11, más la de D48): copiar la vigente, diff mínimo, la batería
    de D16, D17, D18, D28, D29 y D43 de `test_cobros.py` en verde;
  - comportamiento de MP con la misma cuenta en dos negocios, no documentado en el repo (F2 §16.1): `shared_accounts` en el
    admin y la prueba real del bloque 7;
  - firmas duplicadas: la prueba de `pg_proc`.
- **Despliegue (Bruno):** 1) consulta de solo lectura de cuentas compartidas (F2-3); 2) aviso a Bruno y migración,
  compatible con las Edge Functions de hoy; 3) Edge Functions: todas las que importan `_shared/util.ts` (cambia `accountToken`), más `mp-oauth`,
  `mp-webhook`, `mp-reconcile`, `mp-refunds` y `mp-create-preference`; 4) frontend. **Reversible** en funciones y frontend
  (la versión anterior anda con la base nueva). La migración se corrige hacia adelante; `account_in_use` solo afecta
  conexiones nuevas.

### Bloque 2 · R0, refactor sin cambio de comportamiento · **M**

- **Objetivo:** dejar un solo núcleo de reserva, un solo núcleo de cancelación del cliente y un solo armado de la
  preferencia, sin que cambie nada por fuera.
- **Archivos:** migración nueva; `supabase/functions/_shared/preferencia.ts` (nuevo, PROPUESTA de F3 §8.3);
  `supabase/functions/mp-create-preference/index.ts` (pasa a usarlo); `pruebas/test_cobros.py` (conteo de firmas).
- **Migración:** `<ts>_nucleo_reserva.sql`:
  - `book_slot_core` con **la firma completa de IMP §2.2.4** (`p_uid, p_guest, p_name, p_phone, p_need_charge, p_service,
    p_start, p_repeat_weeks, p_extra, p_pay, p_addons, p_intake, p_staff`), sin grant para nadie. En este bloque,
    `p_guest` y `p_staff` tienen que venir `null` (si no, `raise exception`): así F1 y F3 completan el comportamiento con
    `create or replace` de la **misma** firma, sin volver a cambiarla (PROPUESTA de este plan para no rehacer la firma
    dos veces). El cuerpo es el de `book_slot` vigente (`comision_total.sql:29-143`), con el orden de IMP §2.2.4 y los
    límites por `client_id` (`:56-61`) solo con `p_uid`;
  - `book_slot` con la **misma firma de 7 parámetros**, como envoltorio: `login_required`, nombre desde `profiles`, núcleo;
  - `cancel_client_core(b bookings)`, sacada de `cancel_by_client` (`mig/20261001000004_functions.sql:370-390`), y
    `cancel_by_client` como envoltorio.
- **Funcionalidades:** ninguna nueva. `openPreference(db, ids, {payerEmail, metadata, app})` en `_shared/preferencia.ts`
  conserva lo de hoy: monto de la base, cuenta activa (`index.ts:35`), `checkout_open`, `back_urls`, `marketplace_fee`,
  `notification_url` y la clave de idempotencia con la cuenta del bloque 1. `marketplace_fee` sigue sin `marketplace`,
  como hoy (`mp-create-preference/index.ts:56`) y como las guías, aunque la referencia lo exige: la contradicción está en
  la doc oficial (MP-11, confirmada, §8.1) y no se toca sin la prueba real.
- **Dependencias:** bloque 1 (la idempotencia con la cuenta ya está y `confirm_payment_core` en su versión nueva) y P0
  (las pruebas del antiabuso y de concurrencia fijan lo que este refactor no puede cambiar).
- **Pruebas:** todas las de base y de Edge Functions **sin cambiar ninguna prueba existente**, más: una sola sobrecarga de
  `book_slot`, `book_slot_core`, `cancel_by_client` y `cancel_client_core`; `book_slot_core` no ejecutable por `anon` ni
  `authenticated`; `TODO_EN_UNO.sql` dos veces; `npm run test:e2e` (reserva y pago en vivo con el simulador).
- **Criterios de aceptación:** las suites actuales pasan sin modificarse; `chargeFor` ↔ `charge_parts` sigue en verde; el
  diff del cuerpo de `book_slot` → `book_slot_core` es un movimiento de código, sin otra lógica que la de §2.2.4.
- **Riesgos:** cambiar dinero sin querer (F1 §16.4, F3 §16.1). Mitigación: migración aparte con diff mínimo y las pruebas
  de D30/D34 y seña fija en verde.
- **Despliegue:** migración y `mp-create-preference` en cualquier orden. **Reversible** en la Edge Function; la migración
  no cambia el comportamiento.

### Bloque 3a · F1 Etapa 1, base · **L**

- **Objetivo:** que cada negocio tenga integrantes con agenda propia en la base, con un **titular** automático para todos,
  sin que cambie nada para un negocio de una persona, y con la **cuenta que cobra** de cada turno ya prevista (D50), para
  que las cuentas secundarias (3d, D49) se sumen después sin rehacer nada.
- **Archivos:** tres migraciones (F1 §5); `pruebas/test_empleados.py` (nueva); `pruebas/test_db.py` (`:125`,
  `provider_busy` con 4 columnas); `pruebas/test_cobros.py`; `pruebas/test_mudanza.py`; `pruebas/test_load.py`;
  `.github/workflows/pruebas.yml` (base limpia para `test_empleados.py`).
- **Migraciones:**
  - `<ts>_empleados.sql` (F1 §5.1-5.5):
    - tablas `provider_staff` (`unique (id, provider_id)`, titular único por índice parcial, nombre único entre activos si
      F1-DA-22, `user_id` sin grant), `service_staff` (FK compuestas `(service_id, provider_id)` y `(staff_id, provider_id)`),
      `staff_hours`, `booking_staff_log`; RLS, `revoke all`, grants de lectura a `authenticated` (dueño o admin) y a
      `service_role`, sin grant a `anon`;
    - índice único `services (id, provider_id)`; `bookings.staff_id` con FK compuesta NO ACTION e índice
      `bookings_staff_time`; `slot_offers.staff_id`;
    - datos en el orden de F1 §5.3: titular para **todos** los negocios (también los borrados, inactivos), servicios al
      titular, `bookings.staff_id` = titular en `app`/`manual`; triggers `providers_default_staff` y
      `services_default_staff`;
    - en la misma transacción: `drop constraint bookings_no_overlap` (`mig/20261001000001_schema.sql:189-191`) y
      `bookings_no_overlap_lane` + check `bookings_staff_required` con guarda; después, el trigger `bookings_staff_guard`;
    - `staff_id` en el grant de insert por columna de `authenticated` (`mig/20261001000003_security.sql:133-134`);
    - **D50:** `bookings.charge_account_id bigint references mp_accounts(id) on delete restrict` (null = la principal), como
      `payments.mp_account_id` (`mig/20261023215124_cobros.sql:81`), con el índice `(charge_account_id) where status =
      'hold'` de F2 §5.2. **No** entra en el grant de insert por columna de `authenticated`: la escribe solo el núcleo.
      Todos los turnos existentes quedan en null.
  - `<ts>_empleados_turnero.sql` (F1 §8.1, §8.3): `staff_hours_of`, `staff_slot_starts`, `staff_slot_fits`,
    `staff_candidates`; `slot_starts`/`slot_fits` con la misma firma como envoltorio del titular; `next_free_slot`;
    `provider_busy` (drop + create, suma `staff_id`); `get_provider` (+ `staff`); `block_days(..., p_staff default null)`
    (drop de la firma de 3) con F1-DA-6; `offer_slot(..., p_staff default null)` e índices nuevos de `slot_offers`;
    `my_messages`, `my_bookings` (+ `staff_name`), `provider_occupancy` (F1-DA-24); RPC del panel `staff_save`,
    `staff_hours_save`, `staff_set_active`, `booking_reassign`, `service_staff_set`. Si F1-DA-8 (a): `kind` nuevo en
    `client_messages`, `email_outbox` y `push_outbox`, y su texto en `notify_booking`/`push_due`; si (c), el comodín
    `{profesional}`.
  - `<ts>_empleados_reserva.sql` (F1 §8.2): `book_slot_core` con `p_staff` (`create or replace`, misma firma de R0):
    integrante explícito validado, el único del servicio o «Cualquiera» con un subbloque por candidato ante
    `exclusion_violation`; resto de la serie con el mismo integrante. `book_slot`: `drop` de la firma de 7 y `create` de la
    de 8 (`p_staff default null`), con sus grants. **Nada de dinero cambia.**
  - **D50, en la misma migración:** una sola función interna que resuelve la cuenta que cobra, `charge_account_for`
    (nombre de F2 §8.2), sin grant para `anon` ni `authenticated`, **creada desde ahora con la firma completa que pide F2**
    para que el 3d cambie solo el cuerpo (§1.2): `charge_account_for(p_provider, p_service, p_pick, p_staff, p_starts,
    p_ends, p_ignore) returns bigint` (negocio, servicio, lo que eligió el cliente —un integrante o «Cualquiera»—, el
    integrante asignado, el horario y el turno a ignorar; tipos y detalle en F1 y F2). **En F1 devuelve siempre el id de la
    cuenta principal (la activa)**, que el núcleo guarda en el turno. El núcleo la llama después de elegir el
    integrante y guarda el resultado en `charge_account_id`; el % de MP sigue saliendo del plazo del negocio, como hoy.
    `checkout_open` y `mp-create-preference` no cambian en este bloque (la cuenta de los turnos y la activa son la misma).
- **Funcionalidades:** agenda por integrante, no superposición por carril, bloqueos del local que frenan a todos,
  vacaciones por integrante, «Cualquiera», reasignación con registro. Todo invisible mientras haya un solo integrante.
- **Dependencias:** bloque 2; F1-DA-1, 3, 4, 5, 6, 7, 8, 9, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26 y X-5 decididas (el
  flujo y que «Cualquiera» se ofrece ya están en D50; a quién asigna «Cualquiera» sigue abierto y, con D49, conviene
  decidirlo junto con «F1-DA-4 y la plata», §2.4).
- **Pruebas:** todas las de base (§1.6) más `test_empleados.py` con los 18 casos de F1 §15 (titulares, carriles, bloqueos,
  `staff_slot_starts`, `book_slot` con y sin integrante, turno manual, reasignación, bajas, pago tardío de un integrante
  desactivado → devolución `slot_taken`, «Deshacer asistió» con integrante desactivado, `block_days`, RLS, `provider_busy`,
  `next_free_slot`, ofertas); `test_cobros.py` (dos integrantes a la misma hora se confirman los dos; una sola sobrecarga de
  `slot_starts`, `slot_fits`, `book_slot`, `block_days`, `offer_slot`, `provider_busy` y `charge_account_for` después de
  dos corridas; todo turno nuevo, con o sin integrante, queda con `charge_account_id` null; `authenticated` no puede
  escribir la columna ni ejecutar `charge_account_for`);
  `test_mudanza.py` con un negocio borrado que tiene turnos pasados; `test_load.py` (60 reservas al mismo integrante → gana
  1; a 8 integrantes → 1 por integrante; dos «Cualquiera» con dos libres → ganan los dos; medir `next_free_slot` con 8).
  Navegador: `npm run test:e2e` con la paridad de `e2e.js:207-217` intacta (con un solo integrante, `slot_starts` da lo de
  hoy).
- **Criterios de aceptación:**
  - después de la migración, cada negocio tiene exactamente un titular y no queda ningún turno `app`/`manual` sin
    `staff_id`;
  - `bookings.charge_account_id` existe, todos los turnos la tienen en null y la única función que la resuelve devuelve
    la principal (D50);
  - las suites actuales pasan sin cambios de comportamiento, salvo el ajuste de columnas de `provider_busy`;
  - dos turnos del mismo integrante chocan con `slot_taken`, de dos integrantes no, y un bloqueo del local choca con todos;
  - un pago tardío de un hold de un integrante desactivado termina en devolución, nunca sin turno ni devolución.
- **Riesgos:** cambiar la invariante central (F1 §16.1): drop y add en una transacción, misma familia de error
  (`exclusion_violation`), pruebas concurrentes y de mudanza. Bloqueo de `bookings` al crear la constraint (F1 §16.2):
  horario de poco uso. Idempotencia (F1 §16.3): reglas de §1.2. Rendimiento de `next_free_slot` (F1 §16.6): medirlo.
- **Despliegue:** solo la migración, en horario de poco uso. El frontend de hoy sigue andando: manda `book_slot` sin
  `p_staff` y la base usa el único integrante; `provider_busy` trae una columna de más que la app ignora (F1 §16.7).
  **Reversible solo mientras ningún negocio tenga un segundo integrante:** hasta entonces una migración correctiva podría
  volver a la constraint vieja (todos los turnos están en el titular). Cuando exista un equipo con turnos en paralelo, no
  hay vuelta atrás.

### Bloque 3b · F1 Etapa 1, frontend · **L**

- **Objetivo:** que el dueño arme su equipo y el cliente elija con quién, con el flujo que confirmó el cliente (D50):
  elige el servicio, ve qué integrantes lo hacen, elige con quién (o «Cualquiera») y ve la agenda de esa persona.
- **Archivos (F1 §10):**
  - Datos: `src/api/live/lectura.js` (`store.STAFF[pid]`, `staff_id` de los ocupados); `src/api/mapeo.js` (`meta.staff`, sin
    índice nuevo en la tupla); `src/api/live/panel.js` (`staff_id` en `bookingsQuery` y `bookingFromDb`; `provider_staff`,
    `service_staff`, `staff_hours` en `loadMine`); `src/api/live/admin.js` (`p_staff` en `book`; **`myHoldAt` también
    por integrante**, hoy solo por negocio, día y hora, `:229-240`, IMP §3.5); `src/api/live/m-panel.js` (`staff_id` en
    `addBooking`; `staffSave`, `staffHoursSave`, `staffSetActive`, `bookingReassign`, `serviceStaffSet`, `blockDays` con
    integrante).
  - Lógica: `src/lib/turnero.js` (`staffCfg`, `busy`/`isDayBlock` por integrante, `slotsFor(..., staffId)` como último
    argumento); `src/lib/equipo.js` (nuevo: unión de horarios de «Cualquiera»); `src/lib/pendiente.js` (`staff` con la
    regex de ids); `src/lib/errores.js` (`staff_not_available`, `staff_required`, `staff_unavailable`,
    `staff_has_bookings`, `last_staff`, `service_without_staff`, `name_taken`, `too_many_staff`, sin claves que se tapen
    entre sí: `errMsg` busca por substring, `src/lib/errores.js:118-130`).
  - Estado y rutas: `src/state.js` (**`S.staffPick`**, IMP I-6); `src/router/direcciones.js` y `src/router/pantallas.js`
    (`con=<id>` en `/<slug>?servicio=&con=` y `/<slug>/reservar?…&con=`; Equipo en `/panel/perfil?ver=equipo`).
  - Vistas y acciones: `src/views/cliente/perfil.js` (sale «una sola agenda», `:121`); `src/ui/picker.js` («¿Con quién?»,
    acción `pickStaff` en `src/actions/reserva.js`); `src/ui/bookbar.js`, `src/views/cliente/checkout.js`,
    `src/ui/ticket.js` («Con Lucía»); `src/views/cliente/turno.js` y `src/api/live/cuenta.js` (`staff_name`);
    `src/views/prestador/agenda.js` y `src/actions/prestador-agenda.js` (selector de integrante, turno a mano, «Cambiar de
    profesional»); `src/actions/prestador-clientes.js` (el mismo `#fManual`); `src/views/prestador/equipo.js` y
    `src/actions/prestador-equipo.js` (nuevos, en la parte `src/partes/panel.js`); `src/views/prestador/horarios.js`,
    `src/actions/prestador-horarios.js`, `src/views/prestador/bloqueo-dias.js`; `src/views/prestador/perfil.js` («Lo
    hacen» por servicio, sale «una sola agenda»); `src/actions/ofrecer.js` y `src/lib/huecos.js`; `src/ui/campanita.js` y
    `src/actions/cliente.js` (`data-staff` en «Reservar» de una oferta).
  - Demo: `src/demo/` con un negocio con 3 o 4 integrantes, servicios repartidos y un horario propio; acciones equivalentes
    detrás de `if (!LIVE)`.
  - Legales: `src/views/legal/privacidad.js` y `docs/11-legales.md` según X-5.
- **Migraciones:** ninguna.
- **Funcionalidades:** Equipo en Perfil, Agenda por integrante, turno a mano con integrante, reasignar, horarios y
  vacaciones por integrante, asignación de servicios, «¿Con quién?» con «Cualquiera», el integrante en Mis turnos.
- **Dependencias:** 3a desplegado en el entorno de pruebas.
- **Pruebas:** todas las de frontend y navegador (§1.6). Casos de F1 §15: paridad del turnero **por integrante** en
  `pruebas/e2e.js` (extender `:207-217`, con un integrante con horario propio, otro sin, y un `🏖️` de uno); flujo servicio
  → «¿Con quién?» → horario → pago; panel completo; refresco de una reasignación desde otra sesión; `pruebas/rutas.js` con
  `con=` válido, inválido y de otro negocio; `pruebas/unidad.mjs` (`cleanPending` con `staff`, `src/lib/equipo.js`,
  `slotsFor` con integrante); `test:ancho` en 390 px con el selector y los chips; `test:partes` (Equipo en la parte
  `panel`, nada pasa de 500 kB); `test:comparar` con las excepciones a propósito.
- **Criterios de aceptación:**
  - un negocio de una persona no muestra ningún paso nuevo (lo verifica `test:comparar`);
  - con equipo, la app muestra exactamente los horarios que acepta la base, para cada integrante y para «Cualquiera»;
  - un cliente con un hold con Lucía que pide a Mara a la misma hora no paga el hold de Lucía;
  - ninguna pantalla pasa de 390 px y cada `data-act` nuevo tiene su acción (`test:clicks`).
- **Riesgos:** clientes viejos en caché del service worker que ocultan o muestran horarios de más (F1 §16.7): la base
  manda, no toca dinero, y la PWA avisa la versión nueva (`src/lib/pwa.js`). `provider_occupancy` con números raros si no
  se ajusta junto (F1 §16.9).
- **Despliegue:** build y subida a Hostinger, después de 3a. **Reversible**: el build anterior anda con la base nueva;
  con equipos ya cargados, el anterior muestra horarios inexactos pero la base sigue validando.

### Bloque 3c · Liquidación por integrante (opcional; con D49, probablemente no hace falta) · **S**

**Con D49 este bloque probablemente no se hace.** La liquidación interna era la alternativa a cobrar en varias cuentas
(F2-1 (a)); el cliente eligió varias cuentas, así que la seña de cada integrante con secundaria ya entra en su Mercado
Pago (bloque 3d). Solo tendría sentido si el cliente pide además «cuánto generó cada uno» en Finanzas, por ejemplo para
los integrantes sin cuenta propia. Se deja descripto por si se pide.

- **Objetivo:** «cuánto generó cada uno» sin tocar Mercado Pago (F2 §3, alternativa C3).
- **Archivos:** la migración (abajo); la vista en Finanzas (`src/views/prestador/finanzas.js`), su lectura en
  `src/api/live/` y la equivalente en `src/demo/` (paridad, §1.5); `pruebas/test_empleados.py`; `pruebas/unidad.mjs` si
  la vista suma algo en `src/lib`.
- **Migración:** `<ts>_liquidacion_equipo.sql` con **una** función de lectura de `bookings` agrupada por `staff_id`
  (PROPUESTA; nombre a definir en el bloque), `security definer` con `set search_path = public`, filtrada por
  `my_provider()`, con `revoke … from public, anon` y `grant execute` solo a `authenticated`. Sin tablas ni columnas
  nuevas.
- **Funcionalidades:** en Finanzas, por integrante y por mes, la cantidad de turnos atendidos y los montos que ya están en
  cada turno (enteros, los mismos que suma `provider_finance`, `mig/20261102180000_cargar_diferencia.sql:70-90`, suma de turnos en
  `:78-84`). Solo
  lectura: no cambia la caja ni el cierre del mes. `walkins` no tiene integrante (IMP E-13), así que las ventas sin turno
  quedan afuera salvo que se decida otra cosa (sería una regla nueva: va a §2.2 antes de empezar).
- **Dependencias:** 3b y F1-DA-14 = «ahora» (antes también F2-1 (a), que ya no es lo decidido: D49). Si F1-DA-14 = «más
  adelante», el bloque no se hace.
- **Pruebas:** las de base (§1.6) y `test_empleados.py` (la suma por integrante de los turnos atendidos es igual a lo de
  `provider_finance` del negocio para los turnos; un negocio de una persona da una sola fila, la del titular; un dueño no
  lee la liquidación de otro negocio); las de frontend y navegador (§1.6), con `test:ancho` en 390 px.
- **Criterios de aceptación:** la suma de las filas por integrante coincide con el total de turnos de Finanzas del mismo
  mes; ningún monto se calcula en el navegador (la vista solo muestra lo que devuelve la base); `anon` no ejecuta la
  función.
- **Riesgos:** que el cliente lea la liquidación como «lo que cobró cada uno» cuando la seña entró en otra cuenta (la
  principal o, con D49, la que resolvió la regla, que puede no ser la del integrante que atendió): el texto de la pantalla
  lo dice. Turnos reasignados: la función lee `bookings.staff_id`, es decir quien figura
  en el turno (`booking_staff_log` queda como registro); si el cliente quiere otro criterio, es una regla nueva y se
  pregunta antes. Integrantes desactivados con
  turnos del mes: siguen apareciendo con su nombre.
- **Despliegue:** migración → frontend. Reversible (solo lectura).

### Bloque 3d · Cuentas secundarias de Mercado Pago (D49; antes bloque 11) · **L**

Con D49 este bloque deja de ser condicional y deja de ir al final: va después de F1 y antes de F3 (D52). Todo es
**PROPUESTA**; sale de F2 §5.2, §8.2 y §10.2 y de IMP §2.2.3, adaptado a la regla del cliente. Nombres de roles de D49:
**principal** = la dueña del negocio (Andrea); **secundaria** = la cuenta de un integrante, vinculada por la principal
(Pablo). Toda secundaria se trata igual.

- **Objetivo:** que la seña de cada turno vaya a la cuenta que dice la regla de D49, resuelta en la base al reservar,
  antes de pagar, y fija en el turno (`bookings.charge_account_id`, que existe desde el 3a).
- **La regla (D49), dentro de `charge_account_for`:**
  - turno reservado con un integrante que tiene secundaria confirmada → esa cuenta;
  - turno con la principal, o con «Cualquiera» y la principal libre (sin turno ni bloqueo en ese horario) → la principal
    (null);
  - «Cualquiera» con la principal bloqueada y una secundaria libre → esa secundaria;
  - todos bloqueados → el horario no se ofrece (ya lo hace el turnero de F1: no hay candidatos);
  - varias secundarias libres con la principal bloqueada → la que menos turnos tenga ese día, **PENDIENTE DE CONFIRMAR**
    (F1-DA-28, §2.4);
  - integrante sin secundaria conectada, o con la secundaria sin confirmar o revocada → abierta (F2-2, §2.4: la principal
    o sin seña online); «Cualquiera» en un servicio que la principal no hace → abierta (F1-DA-29);
  - serie con «Cualquiera» → la cuenta del primer turno (F2-14, recomendación).
  La cuenta que cobra **puede no ser la del integrante que atiende**: con «Cualquiera» y la principal libre, la plata va a
  la principal aunque F1-DA-4 le dé el turno a otro. Por eso `charge_account_id` vive aparte de `staff_id` (D50). Si
  «Cualquiera» asigna primero a la principal cuando está libre (recomendación de §2.4), las dos coinciden siempre.
- **Archivos:** migración `<ts>_mp_cuentas_secundarias.sql`; `supabase/functions/mp-oauth/index.ts` (`target` = el
  integrante, `label`, `replace`); `supabase/functions/_shared/util.ts` (`activeAccount` con `maybeSingle` falla con dos
  activas, `:210-213`); `_shared/preferencia.ts` (la cuenta de los turnos, la misma en todos); `src/views/prestador/perfil.js`
  (lista de cuentas: la principal y las secundarias con su integrante, su plazo y su estado) y la pantalla de Equipo del 3b
  («Conectar su Mercado Pago», «Confirmar»); `src/api/live/m-perfil.js`, `src/main.js` (vuelta `?mp_connected=1`),
  `src/ui/picker.js`, `src/lib/dinero.js`, `src/lib/cobro.js`, `src/lib/precios.js`, `src/views/prestador/panel.js`, el
  admin y la demo (F2 §10.2, paridad §1.5); `src/lib/errores.js` (los códigos nuevos de las guardas).
- **Migración (F2 §5.2 con IMP I-2, I-5, y D49):**
  - `mp_accounts` + `label`, `payout_term`, `is_primary`, `confirmed_at`, con los datos de la activa;
    `mp_accounts_one_primary` antes de `drop index mp_accounts_one_active`;
  - `mp_assignments` **por integrante** (`staff_id` con FK compuesta `(staff_id, provider_id)` → `provider_staff(id,
    provider_id)`), trigger `mp_assignment_check`, cerrada (I-2: nunca `mp_accounts.staff_id`). La asignación por servicio
    de F2 §5.2 no la pide D49: queda fuera salvo que se decida;
  - `mp_oauth_states.target`, `label`, `replace_account`;
  - `charge_account_for`: `create or replace` de **la misma firma del 3a**, ahora con la regla de D49; la sigue llamando
    solo el núcleo, después de elegir el integrante. `bookings.charge_account_id` ya existe (3a): no se agrega nada;
  - **precio con la cuenta que cobra (D49):** el núcleo toma el % de MP del plazo de esa cuenta
    (`mp_accounts.payout_term`, F2-7; si es null, el del negocio) para `charge_parts` y lo guarda en el turno
    (`mp_fee_pct`). La fórmula no cambia (invariante 2); cambia solo de qué cuenta sale el plazo;
  - `mp_account_can_charge` (una secundaria sin `confirmed_at` no cobra); `and is_primary` en todas las subconsultas que
    esperan una fila (F2 §8.2); `get_provider` con lo que la app necesita para mostrar el precio por integrante y para
    «Cualquiera» (`staff[].can_charge`, `staff[].mp_pct`; X-1);
  - `checkout_open` con una sola cuenta por cobro (`bad_checkout`); `confirm_payment_core` (sobre la versión del bloque
    1) con el plazo de `acct` para `mp_term_mismatch` y `account_mismatch` (contrato de §1.4);
  - `mp_connect` (otra firma), `mp_confirm` (la principal confirma la secundaria desde su panel, F2-10 (b)),
    `mp_disconnect(p_account)`, `mp_assign`, `mp_account_term`;
  - **guardas de D49** (códigos PROPUESTA): `mp_disconnect(p_account)` de una secundaria devuelve
    `account_has_paid_bookings` si hay turnos `confirmed` futuros con `charge_account_id` = esa cuenta; `staff_set_active(false)`
    (y la baja del integrante) devuelve `staff_has_paid_bookings` si tiene turnos pagados a futuro. F1 ya frena la baja con
    `staff_has_bookings` (turnos futuros que atiende), pero un turno reasignado sigue cobrado en la cuenta del integrante
    (F2-5): la guarda mira también `charge_account_id`. Qué cuenta como «sus turnos pagados» (los que atiende, los
    cobrados en su cuenta o los dos) se confirma con el cliente; para la plata importa la cuenta, porque una devolución
    sale de la cuenta que cobró (`refund_request`, `cobros.sql:259-288`). La guarda no frena una revocación hecha desde
    Mercado Pago (F2-11);
  - **interruptor global apagado:** `app_settings.secondary_accounts_on` (F2), apagado hasta el cobro real de prueba,
    con su función de admin como `admin_set_guests`: con el interruptor apagado, `charge_account_for` devuelve la principal y no
    se puede conectar una secundaria. Es la forma de cumplir la observación de D52 (§3.1). Alternativa: no prender nada
    en producción y validar las secundarias solo en el proyecto de prueba aparte;
  - avisos: el de cuenta nueva es el `mp_linked` del bloque 1. Si hace falta un `kind` nuevo (por ejemplo, «Pablo conectó
    su Mercado Pago, falta que lo confirmes»), entra en los checks de las colas en esta misma migración (§1.2).
- **Funcionalidades:** en Perfil, la lista de cuentas del negocio (principal y secundarias, con su integrante, plazo y
  estado); en Equipo, el link para que un integrante conecte su Mercado Pago y «Confirmar» para la principal; la reserva
  cobra en la cuenta que da la regla de D49, fija en el turno; el precio que ve el cliente sale del plazo de esa cuenta;
  no se puede dar de baja a un integrante ni desconectar su Mercado Pago con turnos pagados a futuro; si la cuenta que
  corresponde no puede cobrar, lo que decida F2-2 (la principal o sin seña online; nunca un respaldo silencioso).
- **Dependencias:** 2, 3a y 3b; D49 (tomada) y, de §2.4, F1-DA-28, F1-DA-29, «F1-DA-4 y la plata», F2-2, F2-5, F2-7,
  F2-9, F2-12, F2-14 y X-1 decididas. F2-11 y la pregunta de facturación tienen que estar
  decididas antes de **prender** las secundarias (bloque 8), no para programar. Ya no depende del bloque 7: a cambio, sale
  apagado.
- **Pruebas:** todas las de base, Edge Functions, frontend y navegador. Casos de F2 §15 (Etapa 2) y, uno por línea de la
  regla de D49: turno con Pablo → cuenta de Pablo; con Andrea → la principal; «Cualquiera» con Andrea libre → la
  principal, también cuando el turno lo atiende Pablo (`charge_account_id` ≠ cuenta del integrante); Andrea bloqueada y
  Pablo libre → Pablo; los dos bloqueados → el horario no aparece (`slot_starts` y `slotsFor`); varias secundarias libres
  → la de menos turnos (si se confirma F1-DA-28); integrante sin secundaria → lo que decida F2-2; serie con «Cualquiera»
  → la cuenta del primer turno (F2-14). Además: la cuenta queda fija en el hold
  antes de crear la preferencia y la preferencia sale con la llave de esa cuenta; una secundaria sin confirmar no cobra;
  `mp_disconnect` y `staff_set_active(false)` con un turno pagado a futuro → error, y sin él → pasan; el total del turno
  sale del plazo de la cuenta que cobra (`chargeFor` ↔ `charge_parts` en `unidad.mjs` y `e2e.js`, con dos plazos
  distintos); «Cualquiera» según X-1; un hold de antes de la migración cobra con la principal; una devolución D08 de un
  turno cobrado por Pablo sale de la cuenta de Pablo; con el interruptor apagado todo da la principal; una sola sobrecarga
  de cada función y `TODO_EN_UNO.sql` dos veces.
- **Criterios de aceptación:** nunca hay respaldo silencioso hacia otra cuenta; una secundaria sin confirmar no cobra; un
  negocio con una sola cuenta funciona igual que antes; con el interruptor apagado nada cambia para nadie; el total que
  ve el cliente es el que cobra la cuenta resuelta; `no_slots` sigue siendo solo de D45.
- **Riesgos:** la plata en la cuenta de otra persona (F2 §16.2, F2-11): confirmación de la principal, bitácora del bloque
  1 y las guardas, que no cubren una revocación desde Mercado Pago; funciones que esperan una sola activa (F2 §8.2); más
  llaves que mantener vivas (R-T3 ya paginado en el bloque 1); **las secundarias llegan a producción antes del cobro real
  de prueba (D52)**: salen apagadas hasta que el bloque 7 apruebe sus casos; turno y plata en personas distintas con
  «Cualquiera» (observación de D49): el panel tiene que decir en qué cuenta se cobró cada turno; el precio de «Cualquiera»
  puede cambiar de un horario a otro (X-1). Según la doc oficial (§8.1): la llave de un integrante deja de existir si
  revoca la autorización y también puede caer si cambia la contraseña (F2-REVOCA); en Split 1:1 la devolución se
  descuenta en proporción del vendedor y de TuTiempo, y si el vendedor no tiene saldo TuTiempo devuelve su parte y decide
  sobre el resto (MP-12c y F2-MP12, parcial: no sale solo del vendedor, como decía F2). Que haya una sola llave por
  `user_id` y que el reparto entre vendedores no exista en Checkout Pro se deduce de la doc, no lo dice con esas palabras
  (MP-7 y MP-14, parciales).
- **Despliegue:** aviso a Bruno → migración (compatible mientras cada negocio tenga solo la principal; interruptor
  apagado) → Edge Functions (todas las que importan `_shared/util.ts` y `_shared/preferencia.ts`, más `mp-oauth`) →
  frontend. Se prende en el bloque 8. **Irreversible** cuando un negocio conecta una secundaria y cobra con ella; antes,
  el interruptor la apaga.

### Bloque 4 · F3 Etapa 1, base · **L**

- **Objetivo:** que un turno de invitado sea un turno `app` común, con `client_id null` y `guest_id`, que avisa por email y
  se gestiona con un token, todo detrás de `guests_on = false`. Cobra en la misma cuenta que resolvería para una reserva
  con cuenta (D49, `charge_account_for` en el núcleo) y sin CAPTCHA (D51).
- **Archivos:** migración nueva; `pruebas/test_invitados.py` (nueva, con su base limpia en `pruebas.yml`);
  `pruebas/test_cobros.py`, `test_emails.py`, `test_push.py`, `test_mudanza.py`, `test_db.py`.
- **Migración:** `<ts>_reservas_invitados.sql` (F3 §5 y §8.1-8.2, con las resoluciones del IMP):
  - `app_settings.guests_on` (apagado); `provider_settings.guests_ok` si F3-5 (a);
  - tablas `booking_guests` y `guest_links` (F3 §5.2-5.3): RLS sin políticas, `revoke all`, grants solo a `service_role`;
  - `bookings.guest_id` + check `bookings_guest_app` (compatible con `bookings_staff_required` de 3a, IMP §2.2.1);
  - `client_messages.user_id` y `email_outbox.user_id` nullable, `guest_id`, checks `num_nonnulls(...) = 1` e índice
    `client_messages_once_guest`;
  - `book_slot_core` con `p_guest` (`create or replace`, misma firma, sobre la versión del 3d): inserta `guest_id`,
    `client_phone`; con `p_need_charge`, `guest_needs_deposit` antes del insert (seña obligatoria, D51). La cuenta que
    cobra la sigue resolviendo `charge_account_for`, igual que para las cuentas;
  - `guest_book(…, p_staff bigint default null)` (IMP I-11): `guests_off`, idempotencia por `request_id`, validaciones,
    `bad_pay` con `reward`, sin series, D45/D33 según X-4 y X-8, candados en orden (negocio → `email_key` → celular),
    límites de D51 (F3-4: 2 holds esperando pago y 6 intentos por día por `email_key` y por celular; por negocio, 3 más
    algunos por cada integrante activo, con el máximo que falta decidir, X-2 (b)), sin CAPTCHA ni `captcha_failed`
    (D51), núcleo con `p_staff` **sin lógica propia, tampoco de cuentas**, enlace del navegador. El hold dura 10
    minutos, como con cuenta. Solo `service_role`;
  - `guest_reservation` (sin filtrar por profesional activo, IMP E-12; suma `staff_name`), `guest_cancel` (con
    `cancel_client_core`), `guest_hold_ids`, `guest_release`, `guest_link_issue`, `guest_email_link`, `link_guest_client`,
    `admin_set_guests`, `guests_purge`;
  - redefiniciones, cada una sobre su versión vigente (después de 1, 3a y 3d): `notify_booking`, `send_scheduled_notices`,
    `refunds_expired_notice`, `payment_mp_update`, `client_messages_email`, `emails_due` (drop + create con la columna
    `guest`, sobre la versión del bloque 1), `mark_booking`, `undo_attendance`, `client_upcoming`, `block_days` (sobre la
    versión de 3a), `my_messages` (revisar `user_id` null); trigger `bookings_guest_client`. Todo lo del invitado que corre
    dentro de la transacción del pago va en `exception when others` (F3 §8.2);
  - **`link_client` no adopta fichas de invitados** (`not exists` sobre `booking_guests.provider_client_id` en el update de
    `mig/20261001000004_functions.sql:190-191`, IMP §2.2.2);
  - si F1-DA-8 (a) y X-3 (a): el `kind` de reasignación entra en la lista de emails de invitado;
  - **si F3-15 (a):** `guest_forget(p_token)` (`anon, authenticated`; token vivo, sin turnos futuros confirmados;
    anonimiza `booking_guests` y borra `bookings.client_phone` y el celular de la ficha del invitado, como
    `delete_my_account`, `mig/20261001000004_functions.sql:565-569`) y la rama de anonimización por retención en
    `guests_purge`, con el plazo decidido (F3 §8.1 y §8.5). Si F3-15 (b), las dos van al bloque 10.
- **Funcionalidades:** reservar, pagar, ver y cancelar sin cuenta (solo en la base; nadie lo llama todavía); si F3-15 (a),
  también borrar los datos con el token y la anonimización automática.
- **Dependencias:** 3a (el núcleo ya tiene `p_staff`) y 3d (el núcleo ya resuelve la cuenta, en el orden de fusión de
  §1.2); F3-1 a F3-13, **F3-15**, F3-19, X-2 (con su máximo), X-3, X-4, X-8 decididas. F3-3, F3-4, X-2 (b) y el CAPTCHA
  ya están tomados (D51).
- **Pruebas:** todas las de base (§1.6). `test_invitados.py` con los casos de F3 §15 (permisos, validaciones con 40 + 40
  letras, precio 0 sin filas, exclusión invitado contra invitado y contra cuenta, idempotencia, límites con alias de Gmail y
  en paralelo en negocios distintos, `guest_reservation` con respuesta `null` uniforme, `guest_cancel`,
  `bookings_guest_app`, `block_days`, fichas, `guests_purge`), más: invitado con integrante elegido y con «Cualquiera»;
  el límite por negocio según X-2 (3 más los de cada integrante activo, con el máximo); invitado que reserva con un
  integrante con secundaria → `charge_account_id` de esa cuenta, y con «Cualquiera» según la regla de D49 (con el
  interruptor de las secundarias prendido en la base local); `link_client` de una cuenta homónima no adopta la ficha de un invitado; `guest_reservation`
  responde con el profesional suspendido. `test_cobros.py`: pago de invitado, D16, D17, D18, D29, D43 y `slot_taken`, cada
  uno con su `refund_request` y su `client_messages` con `guest_id`; `cancel_by_provider` de un invitado; **aviso de
  invitado que falla a propósito** (el pago queda `processed`, el turno `confirmed` y no hay mensaje); dos corridas.
  `test_emails.py`: `conf`, `r24`, `cancel` con `user_id null`, sin `rev`, `guest = true`. `test_push.py`: ningún push a
  invitados. Una prueba con un turno de invitado atendido en Caja y Finanzas (F3 §17 no revisó `provider_finance`). Si
  F3-15 (a): `guest_forget` con token vivo, vencido y ajeno, con turnos futuros (no borra), y `guests_purge` anonimiza
  solo lo que pasó el plazo, sin tocar montos ni estados de `bookings`.
- **Criterios de aceptación:**
  - con `guests_on = false`, `guest_book` devuelve `guests_off` y nada cambia para las cuentas (suites actuales en verde);
  - ningún turno tiene `guest_id` y `client_id` a la vez, y ningún turno `manual` tiene `guest_id`;
  - un error provocado en el aviso del invitado no deja un pago aprobado sin turno ni devolución;
  - ninguna tabla nueva es legible por `anon` ni por `authenticated`.
- **Riesgos:** código dentro de la transacción del pago (F3 §16.3): bloques protegidos y su prueba. `user_id` nullable:
  revisar una por una las lecturas (F3 §7). Redefinir `payment_mp_update` y `emails_due` (F3 §16.2): prueba por rama.
  Sin CAPTCHA (D51), holds de 10 minutos con emails y celulares inventados: el riesgo está escrito en el bloque 8.
- **Despliegue:** aviso a Bruno; **después** de las Edge Functions del bloque 5 (§3.2, pasos 7 y 8). Con `guests_on` apagado, la
  migración no cambia nada visible. Se corrige hacia adelante; el comportamiento nuevo está apagado.

### Bloque 5 · F3 Etapa 1, Edge Functions · **M**

- **Objetivo:** el camino del invitado del lado del servidor: reserva, cobro y emails con su enlace. Sin Turnstile (D51).
- **Archivos:**
  - `supabase/functions/guest-booking/index.ts` (nuevo): `action:"book"` con `staff` (id o `null` = «Cualquiera») y
    `action:"pay"` (F3 §8.3, IMP I-11). No verifica ningún CAPTCHA (D51). Usa `openPreference` de
    `_shared/preferencia.ts` con `payer.email` del invitado y `metadata` sin datos personales: la cuenta sale de los
    turnos (`charge_account_id` o la principal, del 3d), igual que en `mp-create-preference`; la función nunca elige. Si
    falla, `guest_release`. Errores como códigos que nunca dicen si un email existe;
  - `supabase/config.toml`: `[functions.guest-booking] verify_jwt = false`, como las demás (`supabase/config.toml:1-6`);
  - `supabase/functions/email-send/index.ts` y `supabase/functions/_shared/email.ts`: token por HMAC con `GUEST_LINK_KEY`,
    `guest_email_link` antes de mandar, botón «Ver mi reserva» → `/turnos#<token>`, pie sin `/cuenta`; tolera un
    `emails_due` sin la columna `guest`;
  - `mp-create-preference` no se abre sin sesión (IMP I-13);
  - pruebas: `pruebas/funciones/funciones.ts`, `pruebas/funciones/avisos.ts`, `pruebas/e2e_server.js` (simular
    `guest-booking`). Sin Turnstile falso ni `TURNSTILE_VERIFY_URL` (D51);
  - `docs/02-puesta-en-marcha.md`: el secreto nuevo (`GUEST_LINK_KEY`).
- **Migraciones:** ninguna (usa las del bloque 4 en el repo).
- **Funcionalidades:** del lado del servidor, todo lo que el invitado hace sin sesión: reservar (`guest_book` con
  integrante o «Cualquiera»); abrir el cobro de la seña con la misma preferencia que las cuentas (monto,
  `marketplace_fee` y cuenta que cobra, todo de la base); liberar los holds si Mercado Pago falla; mandar la confirmación, el recordatorio
  y la cancelación por email con «Ver mi reserva». Nadie lo ve todavía: el frontend llega en el bloque 6 y `guests_on`
  sigue apagado.
- **Dependencias:** bloque 4 en el repo.
- **Pruebas:** `npm run test:funciones`, `npm run test:avisos`, `npm run test:webpush`, `deno check`. Casos de F3 §15:
  `book` sin ningún campo de CAPTCHA; preferencia con `payer.email` del invitado (opcional en la referencia, MP-8b, §8.1), sin
  `user_id` y sin `purpose` (con `wallet_purchase`, MP no acepta pagos de invitados, MP-8a), con el mismo `marketplace_fee` y
  `notification_url`; si MP falla, **todos** los holds liberados; el mismo `request_id` dos veces; `pay` con token propio y
  ajeno; `mp-create-preference` con sesión sin cambios; `email-send` con invitado (botón, reintento con el mismo enlace, sin
  `GUEST_LINK_KEY` la fila de invitado falla y la de cuenta sale); con integrante elegido, la preferencia es del mismo
  negocio y de la cuenta del turno (con un integrante con secundaria, la llave de esa secundaria).
- **Criterios de aceptación:** `guest-booking` no depende de ningún secreto de CAPTCHA (D51); con `guests_on` apagado
  rechaza todo (`guests_off`); el texto plano del token del email nunca pasa por la base; un reintento del email lleva el
  mismo enlace; la preferencia nunca sale con otra cuenta que la del turno.
- **Riesgos:** sin CAPTCHA ni IP (F3-4 no usa la IP), el único freno antes de la base son los límites y la seña (D51; el
  riesgo, en el bloque 8). Mitigación del orden de despliegue: §3.2.
- **Despliegue:** 1) secreto `GUEST_LINK_KEY`; 2) `email-send` (y toda función que importe
  `_shared/email.ts`); 3) `guest-booking`. **Reversible**: se puede volver a la versión anterior de `email-send` mientras
  `guests_on` esté apagado.

### Bloque 6 · F3 Etapa 1, frontend · **L**

- **Objetivo:** «Reservar sin cuenta», «Tus datos», la vuelta con «Ver mi reserva» y `/turnos#token`, en vivo y en la demo.
- **Archivos (F3 §10, con el integrante de F1):** `src/api/live/cuenta.js` (`guests_on` junto a `stamps_on`,
  `src/api/live/cuenta.js:232-234`); `src/ui/ingreso.js` y `src/views/auth/login.js` (botón `guestGo`);
  `src/actions/reserva.js` (`guestGo`, `fTurno` en modo invitado, `request_id` en `sessionStorage`);
  `src/router/direcciones.js` y `src/router/pantallas.js` (`sin-cuenta=1` junto a `con=`; `case "turnos"` que lee el
  fragmento); `src/router.js` (`noindex` en `reservaInvitado`); `src/views/cliente/checkout.js`; `src/lib/invitado.js`,
  `src/api/live/m-invitado.js` (importado desde `src/api/index.js`), `src/api/live/invitado.js`,
  `src/views/cliente/reserva-invitado.js`, `src/actions/invitado.js` (nuevos); `src/views/cliente/pago.js`;
  `src/lib/cobro-pendiente.js` (`resumePendingPay` sin `S.user`, hoy lo exige, `:67`); `src/api/live/panel.js` y
  `src/views/prestador/agenda.js` («Reservó sin cuenta», celular, sin email); `src/views/prestador/bloqueo-dias.js`
  (textos); el interruptor en la pantalla de Comisión del admin; `src/lib/errores.js` (códigos de F3 §10);
  `src/views/legal/terminos.js` y `privacidad.js` (con la marca «Borrador pendiente de revisión legal»);
  `public/robots.txt` (`Disallow: /turnos$`); `src/demo/` (reserva de invitado con token de 64 `d`).
- **Migraciones:** ninguna.
- **Funcionalidades:**
  - «Reservar sin cuenta» en la ventana de ingreso, solo con `guests_on` prendido;
  - «Tus datos» (nombre, apellido, celular, email repetido en pantalla), sin CAPTCHA (D51), y el turnero de siempre, con
    «¿Con quién?» y el precio de la cuenta que cobra (3d);
  - pago de la seña con la vuelta de Mercado Pago, también en la app instalada (`resumePendingPay` sin sesión);
  - `/turnos#<token>`: ver la reserva y cancelarla con el aviso de D07; el enlace guardado en el navegador;
  - **sin «Cambiar horario»** (F3-8 (a)): «Para cambiar el día, cancelá y reservá de nuevo», con el aviso de D07; si se
    aprueba F3-8 (b), el botón llega en el bloque 12;
  - si F3-15 (a): «Borrar mis datos» en `/turnos` (llama a `guest_forget`; PROPUESTA de este plan para que la función del
    bloque 4 tenga pantalla);
  - en el panel, «Reservó sin cuenta» con el celular y sin el email; el interruptor del admin en Comisión, como el de
    sellos (`src/views/admin/comision.js:51`);
  - lo mismo en la demo.
- **Dependencias:** 3b (el `con=` y el integrante), 3d (el precio por cuenta en el turnero) y 5; F3-8 y F3-15
  decididas.
- **Pruebas:** todas las de frontend y navegador (§1.6). Casos de F3 §15: recorrido completo con MP falso y con integrante
  elegido; el enlace del email en un contexto sin `localStorage`; token vencido; `pruebas/rutas.js` (`/turnos` sin hash,
  inválido y válido, recarga, atrás y adelante, la barra queda en `/turnos`, `tt_here` sin el token; recargar
  `/<slug>/reservar?…&sin-cuenta=1&con=` sin sesión); `pruebas/captcha.js` (la reserva sin cuenta no carga Turnstile ni
  pide `captchaToken`, D51; las llamadas a Auth siguen con H30); `pruebas/pwa.js`
  (`/turnos` fuera de la caché); `pruebas/unidad.mjs` (`src/lib/invitado.js`); `test:sin-demo` (`m-invitado.js` en el
  build, nada de la demo). Si F3-15 (a), «Borrar mis datos» en `e2e.js` (con y sin turnos futuros).
- **Criterios de aceptación:** con `guests_on` apagado nada cambia (`test:comparar`); con el interruptor prendido en el
  entorno local, un invitado reserva, paga (MP falso), ve y cancela su turno sin crear filas en `auth.users`; el token no
  queda en la barra ni en el historial.
- **Riesgos:** el fragmento y `syncUrl` (`src/router.js:33-44` reemplaza la URL sin hash): leer el token antes del primer
  `syncUrl`. Email mal escrito (F3 §16.5): el email repetido en pantalla y el enlace del navegador.
- **Despliegue:** build y subida, después de 4 y 5. **Reversible** (el build anterior no conoce `guests_on` y no muestra
  nada nuevo).

### Bloque 7 · Cobro real de prueba (también con cuentas secundarias) · **M**

- **Objetivo:** comprobar lo que no se puede comprobar desde el repo (F2 §16.1, F3 §16.9) sin tocar producción. Con el
  orden de D52 cubre también las **cuentas secundarias** del 3d, que llegan a producción apagadas y no se prenden sin
  este bloque.
- **Entorno:** proyecto de prueba aparte, con `PRUEBA_ACTIVA = si` (`.github/workflows/desplegar-prueba.yml:26-27`;
  `docs/10-despliegue-prueba.md`). Hoy está apagado y el proyecto de prueba pasó a ser producción (`CLAUDE.md`,
  «Producción»). Lo arma Bruno.
- **Casos:** un invitado paga una preferencia con `marketplace_fee`; pago tardío de invitado (D28) con `mp-reconcile`;
  devolución D08 de un invitado; el aviso del panel con una cuenta en dos negocios (R-W1, si se puede armar); reconectar la
  misma cuenta y qué pasa con la llave anterior; el formato del aviso `mp-connect` y una llamada de solo lectura para
  comprobar una llave; el separador de `external_reference` (R-X1).
  **Cuentas secundarias (obligatorio con D49):** un negocio de prueba con una principal y una secundaria de otro vendedor,
  conectada por su propio OAuth y confirmada por la principal; un cobro con cuenta y uno de invitado en un turno de la
  secundaria, con su llave y su `marketplace_fee` (el aviso llega, se confirma con `acct` = la secundaria y
  `payments.mp_account_id` lo registra); un cobro de «Cualquiera» con la principal libre que cae en la principal; la
  devolución D08 de un turno cobrado por la secundaria (sale de su cuenta; anotar el reparto proporcional y qué pasa sin
  saldo, F2-11); las guardas de D49 (no se desconecta ni se da de baja con un turno pagado a futuro); y la desvinculación
  de la secundaria desde Mercado Pago, que la guarda no puede frenar (R-T2 y, si se hace, 7b).
  Lo que dice la doc oficial de cada caso (consultada el 29/11/2026, §8.1):
  - **invitado + `marketplace_fee`:** el pago como invitado está confirmado (MP-8a), pero la combinación con
    `marketplace_fee` no figura en la doc oficial revisada
    (https://www.mercadopago.com.ar/developers/es/docs/checkout-pro-preferences/how-tos/integrate-marketplace). Sigue como
    supuesto a confirmar acá; el bloque 8 depende de él;
  - **reconectar la misma cuenta** (F2-REAUT) y **dos filas con el mismo `mp_user_id`** (F2-DOBLE): no figuran en la doc
    oficial revisada (https://www.mercadopago.com.ar/developers/es/docs/security/oauth/management y la referencia de
    `/oauth/token`). Siguen como supuestos a confirmar acá;
  - **`mp-connect`:** el formato ya está documentado (MP-5-formato: `action` `application.authorized` /
    `application.deauthorized`, `user_id`, `id` para idempotencia, la misma firma `x-signature`). Acá solo se confirma con
    un evento real, ya no se descubre;
  - **llamada de solo lectura:** `/users/me` aparece en la doc solo como ejemplo de cómo mandar el token, contra
    `api.mercadolibre.com`, y la doc no dice qué código devuelve con un token revocado (MP-16, parcial). Sigue a confirmar
    acá: la llamada y su código;
  - **separador:** la referencia no admite la coma en `external_reference` (MP-9, confirmada). Hoy la coma funciona en
    producción; lo que se prueba es que `-` también funcione;
  - **devoluciones (casos agregados por la verificación):** `mp-refunds` manda siempre `amount`
    (`mp-refunds/index.ts:28`), que para la referencia es una devolución parcial aunque sea el total (MP-12d, parcial):
    probar una devolución total con `amount`. En una devolución, MP descuenta en proporción del vendedor y de TuTiempo
    (MP-12c): anotar lo que descontó a cada parte contra lo que registra la base. Verificar que la cuenta no tenga activos
    los pagos con dos medios (cada medio tendría su `payment_id`);
  - **«dinero en cuenta»:** la guía de Split 1:1 dice que «sólo permite realizar pagos con dinero en cuenta entre cuentas
    de Mercado Pago». Es ambiguo frente a lo que se cobra hoy con Checkout Pro: anotar con qué medios se pudo pagar (también
    como invitado), sin darlo por hecho.
  - **Credenciales:** «Los pagos de prueba, creados con credenciales de prueba, no enviarán notificaciones»
    (https://www.mercadopago.com.ar/developers/es/docs/checkout-pro/payment-notifications). Todo caso que mira el aviso
    (firma, `source_news`, invitado, `mp-connect`) necesita credenciales productivas de la aplicación de prueba (cobros
    reales de monto mínimo) o «Simular» de Tus integraciones; un cobro con cuentas de prueba no prueba el webhook.
- **Archivos:** ninguno de código. El resultado queda anotado en `docs/10-despliegue-prueba.md` o
  `docs/00-estado-y-hallazgos.md`, según decida Bruno.
- **Migraciones:** ninguna nueva. En el proyecto de prueba se aplican las del repo con `supabase db push`, como hace
  `.github/workflows/desplegar-prueba.yml`; nada contra producción.
- **Funcionalidades:** ninguna nueva; es una verificación.
- **Dependencias:** bloques 1, 3d y 6 en el repo (y 4 y 5, que el 6 necesita); F3-20 y F2-8 decididas por «proyecto de
  prueba aparte»; dos vendedores de prueba para la principal y la secundaria; un proyecto de Supabase nuevo y aparte, una aplicación de Mercado Pago de prueba con sus cuentas y la variable
  `PRUEBA_ACTIVA = si` (lo arma Bruno, `docs/10-despliegue-prueba.md`).
- **Pruebas:** los casos de arriba, a mano, con pagos reales de monto mínimo. `pruebas/verificar_prueba.mjs`
  (`.github/workflows/verificar-prueba.yml`) sirve de chequeo previo del proyecto de prueba, pero llega a Mercado Pago
  **sin pagar** (`pruebas/verificar_prueba.mjs:4-6`), así que no reemplaza ningún caso. Para cada pago se anota el estado
  en `payments`, el turno confirmado o la devolución en `refunds`, y lo que muestra «Para revisar».
- **Criterios de aceptación:** cada caso tiene su resultado anotado; ninguno deja un pago sin turno ni devolución; el cobro
  de invitado con `marketplace_fee` sale aprobado o `guests_on` no se prende; los casos de la secundaria salen bien o
  las secundarias siguen apagadas; el aviso `mp-connect` real coincide con el
  formato documentado, y el código de la llamada de solo lectura y el resultado del separador quedan escritos para el 7b
  (o el 7b se descarta).
- **Riesgos:** que el proyecto de prueba toque producción por error (secretos, `SITE_URL`, cuentas): el workflow corre
  solo con `PRUEBA_ACTIVA` y el proyecto tiene que ser otro (`CLAUDE.md`, «Despliegue a prueba»). Que la prueba no pueda
  armar un caso (por ejemplo, la misma cuenta en dos negocios): se anota como «no comprobado» y su riesgo queda abierto.
  Costo de cobros reales de prueba: montos mínimos y devolución inmediata.
- **Despliegue:** solo en el proyecto de prueba.

### Bloque 7b · Tópico `mp-connect` y separador (F2 §2.1.8-9) · **S**

- **Objetivo:** detectar desautorizaciones (R-R1) y, si la prueba lo permite, el separador de `external_reference` (R-X1).
- **Archivos:** `supabase/functions/mp-webhook/index.ts` (hoy ignora lo que no es `payment`); `supabase/functions/_shared/pago.ts`
  (parser con `,` y `-`) y `_shared/preferencia.ts` (escritura con `-`), solo si R-X1 salió bien; `pruebas/funciones/funciones.ts`.
- **Migraciones:** ninguna. La cuenta revocada se marca con `mp_account_error(p_account, p_error, p_expired = true)`, que
  ya existe (vigente en `mig/20261024043027_cobros_ajustes.sql:41`), y avisa con el `mp_reconnect` del bloque 1 (R-T2).
- **Funcionalidades (F2 §2.1.9):** cuando el dueño desautoriza TuTiempo desde Mercado Pago, la cuenta pasa a no cobrar y
  el dueño recibe «Volvé a conectar Mercado Pago» enseguida, en vez de enterarse cuando falla un cobro. Reglas: solo
  desvinculaciones (las vinculaciones las registra `mp-oauth`); se ignora el aviso anterior a `connected_at`; comprobación
  de solo lectura, **nunca** una renovación forzada; solo un 401 explícito **de la llamada de solo lectura** marca la
  cuenta como revocada; un 5xx o un error de red no cambia nada. Que un token revocado dé 401 en esa llamada no figura en
  la doc oficial revisada (MP-16, parcial, §8.1): es un supuesto a confirmar en el bloque 7. La regla nunca se aplica a
  `/oauth/token`, que con un grant revocado responde 400 (§8.1). Si R-X1 salió bien en el bloque 7, el separador `-` en la
  escritura y el parser que acepta `,` y `-`.
- **Alcance de `mp-connect`** (F2-REVOC-COBERTURA, parcial, §8.1): la doc promete el aviso solo cuando el vendedor autoriza o
  desautoriza la aplicación. El cambio de contraseña, la limpieza por fraude y la de sesión también invalidan los tokens y
  la doc no dice que avisen: esas se siguen detectando cuando falla la renovación o un cobro (R-T2, bloque 1). Este bloque
  adelanta el aviso en un caso, no reemplaza a R-T2.
- **R-X1:** con MP-9 confirmada (la referencia no admite la coma en `external_reference`), cambiar el separador deja de
  ser especulativo y pasa a ser la forma de quedar dentro de lo documentado. Sigue con prioridad baja y detrás del bloque 7,
  porque hoy la coma funciona en producción.
- **Dependencias:** bloque 7 con el aviso `mp-connect` real comparado con el formato documentado (MP-5 y MP-5-formato,
  confirmadas) y con la llamada de solo lectura y su código anotados (MP-16, sin documentar); bloque 1 (avisos
  `mp_reconnect` y `mp_webhook_ok` por negocio). Si el bloque 7 no comprobó la llamada de solo lectura, la parte de
  `mp-connect` no se hace (el formato ya no es lo que la frena).
- **Pruebas:** `npm run test:funciones` con `mp_falso.ts` ampliado (F2 §15): desvinculación con 401 → `refunds_only` y
  aviso; con 5xx o error de red → nada; aviso anterior a `connected_at` → nada; nunca llama a `/oauth/token`; si R-X1, el
  parser con `,` y con `-` y una preferencia vieja con coma que se sigue conciliando. `npm run test:avisos` y `deno check`.
- **Criterios de aceptación:** una desvinculación real en el proyecto de prueba deja la cuenta sin cobrar y el aviso al
  dueño; ningún aviso `mp-connect` renueva una llave; con R-X1, los pagos de preferencias creadas antes con coma se
  siguen confirmando.
- **Riesgos:** marcar como revocada una cuenta sana por un aviso mal interpretado (el dueño deja de cobrar): solo el 401
  explícito decide. Cambiar el separador sin poder leer los cobros viejos rompe la conciliación (F2 §16, riesgo 9): el
  parser acepta los dos y se cambia solo la escritura.
- **Despliegue:** Edge Functions (`mp-webhook`; si R-X1, todas las que importan `_shared/pago.ts` y
  `_shared/preferencia.ts`); Bruno agrega el evento en «Tus integraciones» de MP (Configuración de Webhooks → tópicos
  opcionales → «Vinculación de aplicaciones», que es `mp-connect`; MP-5, §8.1). **Reversible** (volver a la versión
  anterior de la función; el parser que acepta los dos separadores se deja).

### Bloque 8 · Prender las cuentas secundarias y `guests_on` · **S**

- **Objetivo:** prender lo que salió apagado, cada cosa con sus condiciones y por separado: primero las cuentas
  secundarias (D49), cuando el bloque 7 aprobó sus casos; y abrir las reservas sin cuenta al público (D52: «prender
  F3»), solo cuando el cobro, los textos legales y el tratamiento de los datos del invitado estén resueltos.
- **Condiciones para prender las secundarias:** bloque 3d en producción; los casos de secundarias del bloque 7 aprobados;
  F2-11 y la pregunta de facturación decididas (§2.4). Si se eligió validarlas solo en el proyecto de prueba, este paso
  es el primero en que existen en producción.
- **Condiciones para prender `guests_on` (todas):**
  - bloques 4, 5 y 6 en producción;
  - bloque 7 con el cobro de invitado aprobado (F3-20). Es un supuesto a confirmar: el pago como invitado está en la doc
    (MP-8a), pero junto con `marketplace_fee` no figura en la doc oficial revisada (§8.1);
  - textos legales aprobados por el abogado (F3-17);
  - **retención y borrado de los datos del invitado resueltos (F3-15, Ley 25.326)**, aprobados por el abogado: con la
    opción (a), `guest_forget` y la anonimización ya desplegadas con los bloques 4 y 6; con la (b), el plazo aprobado y el
    procedimiento manual escrito (en `docs/11-legales.md`) para atender por email los pedidos de supresión que promete
    `src/views/legal/privacidad.js:20`; con la (c), este bloque espera al 10. Si Bruno y el cliente deciden prender igual
    sin nada de esto, tiene que quedar escrito como **riesgo legal aceptado** en `docs/01-decisiones.md` (D48+) y en
    `docs/11-legales.md`, con quién lo aceptó y hasta cuándo (F3 §19 lo pone como condición; este plan no lo recomienda);
  - D48+ de F3 registradas.
- **Archivos:** ninguno de código. `docs/01-decisiones.md` (fechas de activación) y, según F3-15, `docs/11-legales.md`.
- **Migraciones:** ninguna. El interruptor de las secundarias llega con el 3d y `admin_set_guests` con el bloque 4.
- **Funcionalidades:** el admin prende las cuentas secundarias (interruptor del 3d) y, desde Comisión → «Reservas sin
  cuenta» (`admin_set_guests(true)`), el botón «Reservar sin cuenta» para todos los negocios con `guests_ok` (F3-5).
- **Dependencias:** las condiciones de arriba.
- **Pruebas:** ninguna automatizada nueva; las de los bloques 4 a 6 ya corrieron con el interruptor prendido en local.
  Después de prender las secundarias, Bruno conecta y confirma una secundaria en un negocio interno y hace un cobro chico
  en un turno de esa secundaria. Después de prender `guests_on`, una reserva de invitado de punta a punta en un negocio
  interno (reservar, pagar, email, `/turnos#token`, cancelar). En los dos casos revisa «Para revisar».
- **Criterios de aceptación:** con las secundarias prendidas, un turno de una secundaria cobra en su cuenta y uno de la
  principal en la principal; con `guests_on = true`, un invitado reserva y paga en producción, le llega el email con
  «Ver mi reserva» y el pago queda con su turno confirmado; las reservas con cuenta no cambian; `admin_set_guests(false)`
  vuelve a esconder el botón.
- **Seguimiento:** cantidad de `guest_limit`, holds de invitado vencidos y reservas pagadas, para ajustar X-2 y F3-4.
- **Riesgos:** abuso del canal de invitados (holds que bloquean la agenda sin pagar; F3 §16, riesgos 6 y 7). **Sin
  CAPTCHA (D51), dicho con honestidad:** alguien con muchos emails y celulares inventados puede ocupar horarios 10
  minutos sin pagar; el tope por negocio limita cuántos a la vez, pero también puede trabar las reservas sin cuenta de
  ese negocio mientras dura. Freno: seña obligatoria, límites de D51 y hold corto. Si pasa, el profesional las apaga
  (`guests_ok`, F3-5) y se puede volver a evaluar el CAPTCHA. Emails mal escritos (el dueño de esa dirección puede cancelar; F3 §16, riesgo 5). Datos
  personales sin plazo si F3-15 quedó en (b) y el procedimiento manual no se cumple. Un bloque 7 que no probó algo que
  después falla con MP real: se apaga el interruptor. Secundarias: la plata en la cuenta de otra persona (F2-11).
- **Reversible:** `admin_set_guests(false)`; las reservas ya hechas siguen gestionándose con su enlace. El interruptor de
  las secundarias deja de resolver cuentas nuevas, pero lo ya cobrado en una secundaria queda en esa cuenta (sus
  devoluciones salen de ahí).

### Bloque 9 · F1 Etapa 2, empleado con cuenta (opcional) · **L**

- **Objetivo:** que un empleado vea su agenda con su cuenta, sin ampliar nunca `my_provider()`
  (`mig/20261001000002_triggers.sql:12-20`).
- **Archivos:** migración `<ts>_empleados_cuenta.sql`; `supabase/functions/staff-invite/index.ts` (nueva, con `caller()` y
  dueño por `owner_id`, como `mp-oauth`) y su entrada en `supabase/config.toml`; `src/api/live/cuenta.js` (`my_staff()` →
  **`S.staffMe`**, sin prender `S.barberAuth`); `src/partes/equipo.js` (parte nueva) con la pantalla del empleado; la ruta
  en `src/lib/rutas.js` (`RESERVED_SLUGS`) y en `reserved_slugs()` (lo verifica `pruebas/test_db.py:815`); sacar el
  manejador de demo `[data-role-view]` que sigue en producción (`src/actions/toques.js:20-28`).
- **Migración:** `my_staff()`, `staff_agenda` (columnas acotadas: sin `client_phone`, `intake`, `client_id` ni nada de
  `booking_guests`, IMP I-17), `my_staff_links()`, `staff_claim(p_code)` con código sha256 de un solo uso y vencimiento,
  `staff_mark` solo si F1-DA-11 lo permite; avisos al empleado según F1-DA-13 (`provider_notices` no tiene destinatario
  por persona, F1 §8.5).
- **Funcionalidades:** el dueño genera un código de vinculación para un integrante; el empleado, con su cuenta de cliente,
  lo canjea y ve **su** agenda (nombre del cliente, servicio y horario; sin teléfono, notas ni datos de invitados) en una
  pantalla propia; «Asistió» solo si F1-DA-11 lo permite; avisos de sus turnos según F1-DA-13; el dueño puede desvincular
  la cuenta. Nada que toque dinero, caja ni clientes.
- **Dependencias:** 3b; F1-DA-11, 12 y 13. Antes de reservar la ruta nueva, Bruno revisa que ningún slug de producción la
  use.
- **Pruebas:** base, Edge Functions, frontend y navegador. Casos: el empleado no lee `bookings` por RLS; `staff_agenda` no
  devuelve teléfono ni datos de invitado; código vencido, usado o de otro negocio; un empleado con cuenta sigue siendo
  cuenta de cliente para D33 (si F1-DA-12 (a)); `test:partes` con la parte nueva.
- **Criterios de aceptación:** ninguna política existente cambia; un empleado no puede llamar a ninguna RPC del dueño.
- **Riesgos:** dar de más (F1 §16, riesgo 10): acceso solo por RPC con columnas acotadas, `my_provider()` intacto y la
  prueba de RLS. Un código filtrado vincula a otra persona: un solo uso, vencimiento, sha256 y el dueño ve y corta la
  vinculación. El manejador de demo `[data-role-view]` que hoy llega a producción (`src/actions/toques.js:20-28`) podría
  mostrar una vista de empleado sin permiso real: se saca en este bloque (la base igual no devuelve datos). Datos del
  empleado (X-5): su cuenta y su nombre, en `/privacidad`.
- **Despliegue:** migración → `staff-invite` → frontend. Reversible en frontend y función; la migración agrega solo
  funciones y lectura.

### Bloque 10 · F3 Etapa 2 · **M**

- **Objetivo:** pasar reservas a una cuenta, reenviar el enlace, cerrar los otros enlaces y, si F3-15 (b), borrar los
  datos y la retención (F3 §8.5).
- **Archivos:** migración `<ts>_invitados_etapa2.sql`; `supabase/functions/guest-booking/index.ts` (`guest_resend`;
  con Turnstile solo si F3-16 lo decide, porque D51 lo sacó de la reserva); `src/views/cliente/mis-turnos.js` y
  `src/api/live/m-invitado.js` (`api.m.claimGuest`); pantalla de la reserva (cerrar los otros enlaces y, si F3-15 (b), borrar); `src/demo/` (paridad); legales.
- **Migración:** `booking_guests.claimed_by`/`claimed_at`; ajuste del check `bookings_guest_app`; `claim_guest_bookings`
  (F3-14), `my_guest_bookings_count`, `guest_links_rotate`, `guest_resend` (F3-16); `guest_forget` y la anonimización en
  `guests_purge` **solo si F3-15 (b)** (con (a) ya están desde el bloque 4); X-4 (b) si se decidió.
- **Funcionalidades:**
  - «Pasar a mi cuenta»: con el enlace de la reserva, la sesión y el mismo email confirmado, los turnos pasan a «Mis
    turnos» (con la reseña y `payments.client_id` según F3-14; sin sellos por lo anterior);
  - «Reenviarme el enlace» con tope por dirección y siempre la misma respuesta (CAPTCHA según F3-16);
  - «Cerrar los otros enlaces» de una reserva;
  - si F3-15 (b): «Borrar mis datos» y la anonimización automática;
  - si X-4 (b): el bloqueo de D45 también por celular o email para invitados.
- **Dependencias:** bloque 8 con uso real; F3-14 y 16 (y 15 si salió (b)); el abogado.
- **Pruebas:** `test_invitados.py` (solo con el token y el mismo email confirmado; nunca por email sin verificar;
  `payments.client_id` según F3-14), `test_emails.py`, `funciones.ts`, frontend y navegador.
- **Criterios de aceptación:**
  - ninguna reserva pasa a una cuenta por un email sin confirmar ni sin el token;
  - después de pasarla, la cuenta la ve en «Mis turnos», la cancela con la regla de siempre y una devolución posterior
    (D08, D17, D18) sigue encontrando el pago;
  - `guest_resend` responde igual exista o no la reserva, y respeta el tope por dirección;
  - un enlace cerrado con «Cerrar los otros enlaces» ya no abre la reserva;
  - si F3-15 (b), lo mismo que pide el bloque 4 para `guest_forget` y `guests_purge`.
- **Riesgos:** apropiarse de reservas ajenas (F3 §16, riesgo 5): solo con el token y email confirmado. `guest_resend` como
  oráculo de emails o vía de spam: respuesta única y tope (y el CAPTCHA, si F3-16 lo pide). Una ficha duplicada en el panel al pasar a la cuenta
  (F3 §16, riesgo 10): `provider_clients.user_id` en la ficha del invitado (F3 §8.5). Cambiar `payments.client_id` toca la
  política de lectura de pagos (`mig/20261023215124_cobros.sql:193-194`) y `payment_bookings_read` (`:196-198`), que
  lee `p.client_id`: prueba de RLS de las dos.
- **Despliegue:** migración → `guest-booking` → frontend. Pasar reservas a una cuenta y anonimizar **no se deshacen** (son
  cambios de datos a pedido de la persona).

### Bloque 11 · Pasó a 3d

Con D49 las varias cuentas que cobran dejan de ser condicionales y van antes de F3 (D52): ver el bloque 3d.

### Bloque 12 · Mover un turno, `move_booking` (F02; solo si F3-8 (b)) · **M a L**

Si F3-8 queda en (a), este bloque no se hace y «modificar la reserva» sigue fuera de alcance para todos. Todo lo de abajo
es **PROPUESTA** y sale del esbozo de F3 §2.7, que dice de sí mismo que no está diseñado en detalle ni probado.

- **Objetivo:** que una cuenta o un invitado cambie el horario de un turno confirmado conservando el mismo turno, el pago,
  la seña y la comisión (F02, `docs/00-estado-y-hallazgos.md:391-398`).
- **Archivos:** migración nueva; `src/views/cliente/turno.js` y `src/actions/cliente.js` («Cambiar horario» en
  `/turno/<id>`); `src/views/cliente/reserva-invitado.js` y `src/actions/invitado.js` (en `/turnos`, del bloque 6);
  `src/router/pantallas.js` (`?reprogramar=<id>`, hoy solo lleva al detalle, `:104-115`); `src/lib/turnero.js` (el turno
  propio fuera de los ocupados); `src/api/live/` y `src/demo/` (`api.m.moveBooking`, paridad); `src/lib/errores.js`;
  `src/views/legal/terminos.js` (la regla de cambio); pruebas `pruebas/test_cobros.py`, `test_empleados.py`,
  `test_invitados.py`, `test_emails.py`, `e2e.js`, `rutas.js`.
- **Migración:** `<ts>_mover_turno.sql`: `move_booking_core(b bookings, p_start timestamptz)` interna, sin grant; dos
  envoltorios, `move_booking(p_booking, p_start)` para cuentas (`client_id = auth.uid()`, como `cancel_by_client`,
  `mig/20261001000004_functions.sql:374`) y `guest_move(p_token, p_booking, p_start)` para el invitado (token vivo; el id
  nunca autoriza). El horario nuevo se valida con `staff_slot_starts(..., p_ignore)` de 3a, que ya trae `p_ignore`
  (F1 §8.1), con el mismo integrante, el aviso mínimo, los días hacia adelante y el feriado cerrado; **no se agrega
  parámetro a `slot_fits`** (§1.2). Choque → `exclusion_violation` → `slot_taken`. Kinds nuevos en
  `provider_notices_kind_check`, `client_messages_kind_check`, `email_outbox_kind_check` (y en `push_outbox_kind_check` si
  el push lleva tipo propio), en la misma migración, como en el bloque 1; `send_scheduled_notices` para que el turno
  movido reciba su recordatorio de 24 h (hoy deduplica por `ref = id` y exige `created_at < starts_at - 24 h`,
  `mig/20261106200000_bloques_5_6.sql:18-20`).
- **Funcionalidades:** «Cambiar horario» de un turno `confirmed` que no empezó, del mismo servicio y duración, con el
  turnero de siempre; aviso al profesional y constancia al cliente o al invitado. Un `hold` no se mueve. Con F3-8 b1, solo
  a un horario del mismo precio (`move_price_changed` si no); hasta cuánto antes y cuántas veces, según F3-8.
- **Dependencias:** 3b (integrante y su secuencia), 6 (pantalla `/turnos` del invitado) y 8; F3-8 (b) con sus
  sub-decisiones tomadas. En paralelo con el 10; no toca `confirm_payment_core` (F3 §2.7).
- **Pruebas:** todas las de base, frontend y navegador (§1.6). Casos: mover y después cancelar el profesional (D08) o
  devolver desde MP (D17) encuentra el mismo pago; mover a un horario ocupado → `slot_taken` sin cambios; a otro precio
  con b1 → `move_price_changed`; límite de cambios; invitado con token ajeno o vencido; el recordatorio de 24 h del turno
  movido; una sola sobrecarga de cada función nueva y `TODO_EN_UNO.sql` dos veces; paridad del turnero con el turno propio
  ignorado en `e2e.js`.
- **Criterios de aceptación:** `id`, `payment_id`, `deposit`, `paid_mp`, `client_fee` y `mp_fee` del turno no cambian al
  moverlo; ninguna devolución posterior queda sin encontrar su pago; un negocio que no usa la función no ve nada distinto.
- **Riesgos:** dejar sin efecto D07 (mover sin límite reemplaza a cancelar): lo decide F3-8. Diferencias de precio por happy
  hour: b1 las evita sin mover dinero; b3 tocaría el circuito de pagos y no entra en este bloque. Avisos duplicados o
  faltantes por la unicidad `(provider_id, kind, ref)` (`mig/20261023215124_cobros.sql:213`): el `ref` lleva el horario
  nuevo (F3 §2.7).
- **Despliegue:** migración → frontend. Reversible en el frontend (el anterior no muestra el botón); los turnos movidos
  quedan movidos.

---

## 5. Entregas por partes al cliente (valor temprano)

En el orden de D52:

| Entrega | Bloques | Qué recibe el cliente | Qué todavía no |
|---|---|---|---|
| **0 · Sin aviso del costo de MP** | D48 | «Para revisar» deja de llenarse con pagos cuya comisión de MP no es de ningún plazo; el costo real sigue en el Balance | — |
| **A · Cobros más seguros** | 1 | Pagos que hoy se pueden devolver por error (cuenta compartida) se confirman; el profesional se entera antes de que su conexión con MP venza y de cada cuenta que se conecta | Nada de equipos ni invitados |
| **B · Equipo** | 2, 3a, 3b | Mari carga a sus 8 empleados, cada uno con su agenda, horarios y vacaciones; dos turnos a la misma hora con personas distintas; el cliente elige el servicio, con quién o «Cualquiera» y ve la agenda de esa persona (D50) | Varias cuentas (llegan con C); empleados con cuenta; reservas sin cuenta |
| **C · Varias cuentas de MP** | 3d, y se prende en el 8 después del 7 | Cada integrante con cuenta secundaria (Pablo) cobra la seña de sus turnos en su Mercado Pago, con la regla de D49 y la confirmación de la dueña; el precio sale de la cuenta que cobra | Hasta el cobro real de prueba (bloque 7), apagado |
| **D · Reservas sin cuenta** | 4, 5, 6, 7, 8 | Reservar, pagar la seña, ver y cancelar sin crear cuenta, con email y enlace; también con equipo y con las cuentas secundarias; si F3-15 (a), borrar sus datos | Pasar a una cuenta, reenviar el enlace; **modificar la reserva** (F3-8) |
| E · Empleado con cuenta | 9 | Cada empleado ve su agenda | — |
| F · Invitados, etapa 2 | 10 | Juntar las reservas en una cuenta, recuperar el enlace y, si F3-15 (b), borrar los datos | — |
| G · Cambiar el horario | 12 | Cuentas e invitados mueven su turno conservando la seña | Solo si se aprueba F3-8 (b) |

La liquidación por integrante (3c) ya no figura como entrega: con D49 probablemente no hace falta. La entrega B no
depende de F3: el cliente puede usar equipos antes de que existan las reservas sin cuenta. Las entregas 0 y A se pueden
dar solas y van primero porque arreglan cosas que ya existen. La C llega a producción apagada y se prende solo si el
cobro real de prueba aprobó sus casos (observación de D52).

---

## 6. Estimación relativa

| Bloque | Tamaño | Por qué |
|---|---|---|
| D48 | S | Una función redefinida con diff mínimo, una actualización de datos y un texto del admin |
| 0 | S | Solo documentos |
| P0 | M | Pruebas concurrentes y reparar `test_load.py`; sin cambios de producto |
| 1 | L | Una tabla nueva y unas 10 funciones retocadas (F2 §4), 6 Edge Functions, panel, admin y demo (F2 §8.1) |
| 2 | M | Movimiento de código delicado, sin lógica nueva |
| 3a | L | Cambia la invariante central, 4 tablas, unas 20 funciones (F1 §9), más `charge_account_id` y su función (D50), que en F1 no hacen nada |
| 3b | L | Unas 25 piezas de frontend, demo y la paridad del turnero (F1 §10) |
| 3c | S | Lectura y una vista (con D49, probablemente no se hace) |
| 3d | L | La parte de más riesgo para la plata (F2 §4: «unas 15 funciones»), más la regla de D49, las guardas y el interruptor |
| 4 | L | 2 tablas, 3 tablas modificadas, unas 20 funciones nuevas o redefinidas (F3 §8) |
| 5 | M | Una Edge Function nueva y una modificada; sin Turnstile (D51) |
| 6 | L | Unas 20 piezas de frontend, rutas, legales y demo (F3 §10) |
| 7 | M | Sin código, pero con un entorno que hoy no existe y dos vendedores (principal y secundaria) |
| 7b | S | Una función y su prueba |
| 8 | S | Dos interruptores |
| 9 | L | Permisos nuevos, Edge Function nueva y una parte nueva del frontend |
| 10 | M | Funciones de la etapa 2 y sus pantallas |
| 12 | M a L | Una función interna y dos envoltorios, kinds nuevos, recordatorios y dos pantallas (F3 §2.7) |

---

## 7. Fase 4 · checklist de la auditoría final

Se corre al terminar la última entrega aprobada, sobre `developer`, con bases locales descartables. Nada contra producción.

**Suites (todas en verde, también en la corrida nocturna de las 23:30 de Argentina)**
- [ ] `npm run sql:check` (`TODO_EN_UNO.sql` idéntico a las migraciones).
- [ ] `pruebas/test_db.py`, `test_cobros.py`, `test_emails.py`, `test_push.py`, `test_mudanza.py`, `test_load.py`,
  `test_empleados.py`, `test_invitados.py`, cada una con su base limpia en el CI.
- [ ] `npm run test:funciones`, `npm run test:avisos`, `npm run test:webpush` y `deno check` de todas las funciones
  (incluidas `guest-booking` y, si existe, `staff-invite`).
- [ ] `npm run test:unidad`, `test:crawl`, `test:ancho`, `test:clicks`, `test:sin-demo`.
- [ ] `npm run test:e2e`, `test:rutas`, `test:captcha`, `test:verificar`, `test:pwa`, `test:partes`, `test:comparar` (con
  las excepciones a propósito documentadas).
- [ ] `npm run test:htaccess` y `test:litespeed` si algún bloque tocó `public/.htaccess`.
- [ ] Una sola corrida con `faketime` en el borde de las 21-24 h de Argentina y a fin de mes (`CLAUDE.md`).

**Seguridad**
- [ ] Toda tabla nueva (`provider_staff`, `service_staff`, `staff_hours`, `booking_staff_log`, `mp_account_log`,
  `booking_guests`, `guest_links` y `mp_assignments` del 3d) tiene RLS prendida y grants explícitos, también a
  `service_role` (consulta a `pg_class.relrowsecurity` y `information_schema.role_table_grants`).
- [ ] Toda función `security definer` tiene `search_path` (consulta a `pg_proc.proconfig`); las internas (`book_slot_core`,
  `cancel_client_core`, `charge_account_for`, `guest_link_issue`, `link_guest_client`, …) no las ejecuta `anon` ni
  `authenticated`.
- [ ] `my_provider()` y `owns_provider()` no cambiaron (`mig/20261001000002_triggers.sql:12-20`).
- [ ] `dist/` no contiene `service_role`, llaves ni `config.js` real; los secretos nuevos están solo en Edge Functions.
- [ ] Los tokens de invitado y los códigos de empleado se guardan solo como sha256; cualquier fallo responde `null` o un
  error genérico.
- [ ] «Anonymous sign-ins» sigue apagado (lo verifica Bruno en el dashboard; documentado en `docs/02-puesta-en-marcha.md`).
- [ ] El email del invitado no aparece en ninguna lectura del profesional, del empleado ni del admin.
- [ ] La retención del invitado (F3-15) está en el código (`guest_forget`, `guests_purge`) o, si se eligió (b), el
  procedimiento manual y el plazo están escritos en `docs/11-legales.md`.

**Consistencia de datos (consultas en una base migrada desde la versión 31 y en una limpia)**
- [ ] Un solo titular por negocio; ningún turno `app`/`manual` sin `staff_id`; ningún `staff_id` de otro negocio.
- [ ] Ningún turno con `guest_id` y `client_id` a la vez, ni `guest_id` fuera de `source='app'`.
- [ ] Ningún pago aprobado sin turno confirmado, devolución registrada o revisión (`payments`, `payment_bookings`,
  `refunds`).
- [ ] Una sola principal por negocio (`mp_accounts_one_primary`, desde el 3d); ninguna secundaria cobra sin
  `confirmed_at`; ningún turno con `charge_account_id` de otro negocio; con `secondary_accounts_on` apagado, ningún turno
  nuevo con `charge_account_id` no nulo.
- [ ] Una sola sobrecarga por nombre de función en `pg_proc` después de correr `TODO_EN_UNO.sql` dos veces.
- [ ] Montos enteros en todas las columnas de dinero nuevas o tocadas.
- [ ] Cada kind que encolan los triggers (`provider_notices_email`, `provider_notices_push` y los de los clientes) está en
  `email_outbox_kind_check` y `push_outbox_kind_check` (`pg_get_constraintdef`; incluye `mp_linked`).

**Flujos completos (en el navegador, en vivo y en la demo)**
- [ ] Negocio de una persona: reservar, pagar, cancelar, atender, caja: igual que antes (`test:comparar`).
- [ ] Negocio con equipo: «¿Con quién?», «Cualquiera», turno a mano, reasignar, vacaciones de un integrante, baja con
  turnos, oferta a un seguidor con integrante.
- [ ] Cuentas secundarias (D49): conectar y confirmar una secundaria; cada línea de la regla (con Pablo, con Andrea,
  «Cualquiera» con Andrea libre aunque atienda otro, Andrea bloqueada y Pablo libre, los dos bloqueados); el precio con el
  plazo de la cuenta que cobra; las guardas de baja y desconexión con turnos pagados a futuro; devolución desde la cuenta
  que cobró; con el interruptor apagado, todo en la principal.
- [ ] Invitado: reservar con y sin integrante, pagar, pago tardío, vuelta, email, `/turnos#token`, cancelar, devolución
  por cancelación del profesional, cuenta suspendida.
- [ ] Concurrencia (`test_load.py`): mismo integrante, integrantes distintos, «Cualquiera», invitado contra cuenta, dos
  invitados, pago tardío contra reserva nueva (IMP Caso 5).
- [ ] Profesional: avisos de MP (`mp_reconnect`, `mp_linked`), «Para revisar» del admin.

**Integraciones**
- [ ] Mercado Pago real en el proyecto de prueba (bloque 7): invitado con `marketplace_fee`, reconexión, `mp-connect`,
  devolución total con `amount`, y los casos de una cuenta secundaria (cobro con su llave, devolución, guardas). Con credenciales productivas o «Simular»: las de prueba no mandan avisos (§8.1).
- [ ] Resend (emails de invitado y `mp_linked`), Turnstile solo en Auth (la reserva sin cuenta no lo usa, D51), Web
  Push (sin push a invitados).

**Documentación**
- [ ] `docs/01-decisiones.md` con D48 a D52, las que se tomen desde D53 y los textos que cambiaron (D25, D31 y D30).
- [ ] `CLAUDE.md` con los módulos nuevos (`src/lib/equipo.js`, `src/lib/invitado.js`, `guest-booking`, `_shared/preferencia.ts`,
  `book_slot_core`, …) y las suites nuevas en «Forma de trabajo».
- [ ] `docs/00-estado-y-hallazgos.md` con los hallazgos cerrados (R-W1, R-T1, R-T2, R-T3, R-D1, R-V1, R-Q1, R-C1, antiabuso
  sin prueba, `test_load.py`, y E-19 si se arregló).
- [ ] `docs/02-puesta-en-marcha.md` con los secretos nuevos y el evento `mp-connect` (si se hizo 7b).
- [ ] `docs/11-legales.md`, `/terminos` y `/privacidad` con lo aprobado por el abogado.

---

## 8. Supuestos y lo que este plan no verificó

- **No corrí ninguna prueba** ni nada contra una base: el plan sale de los cinco documentos de `docs/analisis/` y de una
  revisión puntual de las citas (por ejemplo `comision_total.sql:44,56-61,122-125,130`, `schema.sql:189-191`,
  `cuenta_suspendida.sql:522-525`, `functions.sql:186-196`, `src/api/live/admin.js:193,229-240`,
  `mp-create-preference/index.ts:35,73`, `pruebas/test_db.py:242`, `pruebas/test_load.py:52`,
  `.github/workflows/pruebas.yml:58-64`, `TODO_EN_UNO.sql:11880-11882`, `reservas_al_profesional.sql:18-24,60-97`,
  `avisos_solos.sql:86-89,261-263`, `mp-oauth/index.ts:79`, `src/router/pantallas.js:104-115`,
  `src/views/legal/privacidad.js:20`, `pruebas/verificar_prueba.mjs:4-6`, `comision_total.sql:29-143`,
  `functions.sql:190-191`, `cargar_diferencia.sql:70-90`, `cobros.sql:193-198`, `mp-create-preference/index.ts:53-70`,
  `mp-refunds/index.ts:28`).
- **Son PROPUESTAS de este plan, no de los documentos anteriores:** separar F1 Etapa 1 en 3a y 3b; crear `book_slot_core`
  en R0 con la firma completa de IMP §2.2.4 y `p_guest`/`p_staff` obligatoriamente nulos hasta F3 y F1; el bloque 3c como
  bloque aparte; los nombres de las ramas; llevar R-R1 y R-X1 a un bloque 7b; la recomendación sobre AUD M-1; numerar
  `move_booking` como bloque 12 (F3 §2.7 lo propone como «bloque propio» sin número); «Borrar mis datos» en la pantalla
  del invitado del bloque 6 si F3-15 (a). Desde el 4/12: numerar las cuentas secundarias como 3d; hacer P0 en paralelo
  con el bloque 1; los códigos y el alcance de las guardas de D49 en el 3d; el tratamiento del aviso `mp_cost` en el
  bloque D48 (a confirmar).
- **Fuera de alcance mientras no se decida otra cosa:** **modificar la reserva**, para cuentas y para invitados (F3-8 (a),
  F02). Es parte del pedido del cliente, pero hoy no existe para nadie y el esbozo de F3 §2.7 no está diseñado en detalle.
  Si se aprueba F3-8 (b), entra como bloque 12, después del 8. Tampoco entran las series para invitados (F3-6).
- **Retención del invitado:** este plan no fija el plazo. Los 180 días son la recomendación de F3 (decisión 15) por
  analogía con las cuentas de MP desconectadas; la Ley 25.326 y el texto final los define el abogado.
- **Producción:** no se sabe si hay cuentas de MP compartidas (F2-3), cuántos negocios tienen más de una persona ni el valor
  de `app_settings` (IMP §8). El bloque 1 depende de la consulta de solo lectura que corre Bruno.
- **Mercado Pago:** las afirmaciones sobre MP de este plan se verificaron contra la doc oficial el 29/11/2026 (§8.1).
  Siguen sin respuesta en la doc, y por eso se comprueban en el bloque 7: el pago de un invitado junto con
  `marketplace_fee`, qué pasa con la llave anterior al reconectar, si dos filas con el mismo `mp_user_id` conviven, la
  llamada de solo lectura y su código de error, y que `source_news=webhooks` corte los IPN. El bloque 7 sigue siendo
  condición de los bloques 7b y 8 (prender las secundarias y `guests_on`).

### 8.1 Verificación contra la documentación oficial de Mercado Pago (consultada el 29/11/2026)

Solo las afirmaciones que usa este plan, con citas cortas. El detalle y las demás están en AUD §5.9 y en la tabla de
fuentes de F2. Todas las páginas se consultaron el 29/11/2026.

| Id | Afirmación | Veredicto | Fuente (doc de MP) | Cita corta | Dónde pesa en este plan |
|---|---|---|---|---|---|
| MP-3 | Cada renovación devuelve un `refresh_token` nuevo y el usado deja de servir | Confirmada | https://www.mercadopago.com.ar/developers/es/reference/authentication/oauth/_oauth_token/post y https://www.mercadopago.com.ar/developers/es/docs/security/oauth/renewal | «Después de que un refresh_token es usado, se vuelve inválido» | Bloque 1 (R-T1) |
| MP-3b | La introducción de OAuth dice que el `refresh_token` se puede reusar | Confirmada (la contradicción está en la doc) | https://www.mercadopago.com.ar/developers/es/docs/security/oauth/introduction | «tiene una duración de 6 meses y puede ser reutilizado» | Bloque 1: se supone un solo uso igual |
| MP-4 / MP-4-app | La renovación solo funciona si la respuesta trae `scope` con `offline_access`; «acceso offline» es un permiso de la aplicación, activado por defecto | Parcial / confirmada | https://www.mercadopago.com.ar/developers/es/docs/security/oauth/renewal y https://www.mercadopago.com.ar/developers/es/docs/checkout-pro-preferences/additional-content/your-integrations/application-details | «Por defecto, tu aplicación se crea con todos los permisos activados» | Bloque 7: revisar la casilla en la aplicación de prueba |
| F2-REVOC-COBERTURA | `mp-connect` detecta toda revocación | Parcial | https://www.mercadopago.com.ar/developers/es/docs/security/oauth/management | El cambio de contraseña puede «revocar todas tus credenciales» | Bloques 1 (R-T2 como red principal) y 7b |
| — | `/oauth/token` con un grant revocado | Documentado: 400 | https://www.mercadopago.com.ar/developers/es/reference/authentication/oauth/_oauth_token/post | «inválidos, han expirado, han sido revocados» | Bloques 1 y 7b: nunca esperar 401 de la renovación |
| MP-5 / MP-5-formato | Existe el tópico `mp-connect`, con `action` `application.authorized`/`deauthorized`, `user_id` e `id` | Confirmada | https://www.mercadopago.com.ar/developers/es/docs/checkout-api-orders/optional-notifications | «Notifica cuando una cuenta se vincula o desvincula a través de OAuth» | Bloques 7 y 7b |
| MP-16 | Llamada de solo lectura (`/users/me`) y «solo un 401 explícito» | Parcial | https://www.mercadopago.com.ar/developers/es/docs/checkout-pro-preferences/additional-content/credentials | Solo como ejemplo de header, contra `api.mercadolibre.com` | Bloques 7 y 7b: supuesto a confirmar |
| F2-REAUT | Qué pasa con la llave anterior al reconectar | No encontrada | https://www.mercadopago.com.ar/developers/es/docs/security/oauth/management | — | Bloque 7 |
| F2-DOBLE | Dos autorizaciones del mismo vendedor a la misma app conviven | No encontrada | https://www.mercadopago.com.ar/developers/es/reference/authentication/oauth/_oauth_token/post | — | Bloques 1 (R-W1) y 7 |
| MP-8a | Checkout Pro admite pagar como invitado | Confirmada | https://www.mercadopago.com.ar/developers/es/docs/checkout-pro/overview | «Opción de pagar sin cuenta de Mercado Pago, como usuario invitado» | Bloques 5 y 8 |
| MP-8b | `payer.email` es opcional en la preferencia | Confirmada | https://www.mercadopago.com.ar/developers/es/reference/online-payments/checkout-pro-preferences/preferences/create-preference/post | Solo `items` lleva REQUIRED | Bloque 5 |
| F3-MP-invitado-marketplace | Un invitado puede pagar una preferencia con `marketplace_fee` | No encontrada | https://www.mercadopago.com.ar/developers/es/docs/checkout-pro-preferences/how-tos/integrate-marketplace | — | Bloques 7 y 8: supuesto a confirmar |
| MP-9 | `external_reference`: hasta 64 caracteres, letras, números, `-` y `_` | Confirmada | https://www.mercadopago.com.ar/developers/es/reference/online-payments/checkout-pro-preferences/preferences/create-preference/post | «solo debe contener números, letras, guiones (-) y guiones bajos (_)» | Bloque 7b (R-X1) |
| MP-11 | La referencia exige `marketplace` con `marketplace_fee`; las guías lo muestran sin él | Confirmada (contradicción) | https://www.mercadopago.com.ar/developers/es/reference/online-payments/checkout-pro-preferences/preferences/create-preference/post | «solo se puede enviar si también se ha definido un marketplace válido» | Bloques 2 y 5: no tocar sin la prueba real |
| MP-7 / MP-14 | Un token por vendedor obtenido por OAuth; un solo cobrador por preferencia | Parcial (el «solo uno» es deducido) | https://www.mercadopago.com.ar/developers/es/docs/split-payments/split-1-1/integration-configuration/integrate-marketplace | «utilizando necesariamente el token de acceso para cada vendedor» | Bloque 3d |
| MP-12c / F2-MP12 | En Split 1:1 la devolución se reparte en proporción; sin saldo del vendedor, el marketplace devuelve su parte | Confirmada / parcial (F2 decía «solo del vendedor») | https://www.mercadopago.com.ar/developers/es/docs/split-payments/split-1-1/integration-configuration/integrate-marketplace | «de forma proporcional para las partes involucradas» | Bloques 7 y 3d; F2-11 (§2) |
| MP-12d | `POST /v1/payments/:id/refunds` con `X-Idempotency-Key`; con `amount` es parcial | Parcial | https://www.mercadopago.com.ar/developers/es/reference/online-payments/checkout-pro-preferences/create-refund/post | «Si el campo de suma ha sido completado, creará un reembolso parcial» | Bloque 7 |
| F2-REVOCA | La llave de un integrante deja de existir si revoca | Confirmada | https://www.mercadopago.com.ar/developers/es/docs/security/oauth/management | «desencadena la eliminación de todos los tokens» | Bloque 3d |
| F-source_news-webhooks | `source_news=webhooks` deja solo los avisos Webhooks | No encontrada (solo está `source_news=ipn`) | https://www.mercadopago.com.ar/developers/es/docs/your-integrations/notifications/ipn | — | Bloque 7; `ipn_ignored` se mantiene |
| F-auto_return | `auto_return` devuelve al sitio después de pagar | Parcial (solo aprobados con tarjeta de crédito) | https://www.mercadopago.com.ar/developers/es/reference/online-payments/checkout-pro-preferences/preferences/create-preference/post | «aprobada con tarjeta de crédito» | Bloque 6: la confirmación no depende de la vuelta (B1) |
| F-prueba-real | Un cobro con credenciales de prueba sirve para probar el aviso | Parcial: no manda avisos | https://www.mercadopago.com.ar/developers/es/docs/checkout-pro/payment-notifications | «no enviarán notificaciones» | Bloque 7 |

**Recomendaciones que cambiaron por esta verificación:** R-T2 (bloque 1) pasa a ser la red principal ante una llave
caída y 7b solo la adelanta; el 7b ya no espera el formato de `mp-connect`, solo la llamada de solo lectura; R-X1 queda
confirmado contra la doc (sigue con prioridad baja); el bloque 7 suma la devolución total con `amount`, el reparto
proporcional de las devoluciones, «dinero en cuenta» y las credenciales productivas; F2-11 suma la decisión sobre la
cuenta sin saldo. Esta verificación no cambió ninguna etapa ni el orden de los bloques; el orden cambió después, el
4/12/2026, por D52 (§3.1), y donde esta tabla decía «Bloque 11» ahora es el 3d.
- **Rendimiento** de `next_free_slot` con 8 integrantes: se mide en 3a con `test_load.py` reparado.
