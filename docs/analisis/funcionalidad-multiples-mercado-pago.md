# Funcionalidad 2 · Varias cuentas de Mercado Pago por profesional

**Fecha:** 29/11/2026 (actualizado el 4/12/2026 con las decisiones del cliente D49, D50 y D52)
**Estado:** análisis y propuesta; nada de esto está implementado. El cliente ya eligió cobrar con varias cuentas (D49):
ver [Elección del cliente](#elección-del-cliente-4122026-d49).
**Base:** rama `developer` @ 9a5e6f0. Rutas relativas a la raíz del repo; `mig/X` = `supabase/migrations/X`.
**Documentación de Mercado Pago:** lo que se dice de Mercado Pago (OAuth, renovación, Split 1:1 y 1:N, Webhooks y el
tópico `mp-connect`, `marketplace_fee`, KYC) va con la página oficial y la sección de cada afirmación en
[Fuentes de Mercado Pago](#fuentes-de-mercado-pago). Las páginas oficiales se consultaron el 29/11/2026 (copias bajadas
ese día, **fuera del repo**): cada afirmación lleva su id `MP-n` y su veredicto (confirmada, parcial, refutada o no
encontrada). Lo que la doc no contesta sigue para la prueba real de §18.8 antes de programar.

> **Nota de vocabulario.** El pedido habla de "modelos", "controladores", "servicios", "Form Requests", "policies" y
> "componentes Livewire". TuTiempo no es Laravel. En este documento las equivalencias son estas: modelos → tablas y
> relaciones de Postgres; controladores y servicios → funciones SQL `security definer` que la app llama por RPC, y Edge
> Functions de Deno; Form Requests y validaciones → `check`, triggers y `raise exception` en SQL, más validaciones en
> `src/lib` y `src/actions`; policies y middleware → RLS, `grant`, `my_provider()`, `is_admin()` y `auth.uid()`;
> componentes → `src/views`, `src/actions` y `src/ui`.

---

## Elección del cliente (4/12/2026, D49)

**Reemplaza la recomendación de este documento de «una sola cuenta por negocio + liquidación interna»** (B reforzada + C3,
§18.1 (a)). El cliente eligió cobrar con varias cuentas de Mercado Pago. El análisis anterior queda como historia: donde
el documento recomendaba una sola cuenta, lleva una nota que remite a esta sección. Las decisiones se registran en
`docs/01-decisiones.md` como D49 (esta), D50 (empleados, F1) y D52 (orden).

**Roles.** Andrea = cuenta principal (dueña del negocio). Pablo = cuenta secundaria, vinculada por Andrea. Toda otra
secundaria se trata igual que Pablo.

**Regla de a qué cuenta va la seña:**
- Turno reservado con Pablo → la seña va a la cuenta de Pablo.
- Turno con Andrea, o con «Cualquiera» y Andrea libre → va a Andrea.
- Andrea bloqueó ese horario y Pablo está libre → va a Pablo.
- Los dos bloqueados → ese horario no se ofrece (el caso del PDF del cliente no ocurre).
- Varias secundarias libres con Andrea bloqueada → la que menos turnos tenga ese día (igual que «Cualquiera»).
  **PENDIENTE DE CONFIRMAR con el cliente** (§18.4).

**Además:**
- La cuenta que cobra se fija al reservar, antes de pagar (una preferencia de Mercado Pago se crea con la llave de una sola
  cuenta).
- Cada secundaria conecta su propio Mercado Pago (OAuth) y Andrea la confirma desde su panel antes de que cobre.
- No se puede dar de baja a un empleado ni desconectar su Mercado Pago mientras tenga turnos pagados a futuro.
- El precio (seña + comisión de TuTiempo + costo de Mercado Pago del plazo) se calcula con la cuenta que va a cobrar.

**Observación (no es una decisión nueva).** Con «Cualquiera» y Andrea libre la plata va a Andrea, pero quién atiende lo
define F1-DA-4 (cómo asigna «Cualquiera»), todavía abierta. Si «Cualquiera» le da el turno a otra persona, el turno y la
plata quedan en personas distintas: el diseño tiene que permitir que la cuenta que cobra no sea la del integrante que
atiende (por eso `bookings.charge_account_id` va aparte de `bookings.staff_id`, §2.2). Recomendación: que «Cualquiera»
asigne primero a la principal cuando está libre, para que coincidan (queda para que decida el cliente).

**Qué cambia en este documento:**
- La Etapa 1 «B reforzada» (§2.1, §5.1, §8.1) **sigue y va primero** (D52): arregla riesgos que existen hoy y hace falta
  igual con varias cuentas.
- La Etapa 2 (§2.2, §5.2, §8.2) deja de ser condicional y se rediseña para D49: la cuenta sale del **integrante** y del
  horario, no del servicio (la asignación por servicio sale del diseño). Depende de F1 (`provider_staff`), que ya deja
  reservado `bookings.charge_account_id` (D50).
- Las decisiones de §18 dicen qué quedó decidido y qué sigue abierto; el orden de trabajo está en §19 (D52).

---

## Fuentes de Mercado Pago

**Cómo se armó esta tabla (verificada el 29/11/2026).** Cada afirmación se comparó con la documentación oficial de
Mercado Pago en español (`https://www.mercadopago.com.ar/developers/es/…`), consultada el 29/11/2026 sobre copias bajadas
ese día (fuera del repo) y, cuando hizo falta, en vivo. La versión anterior de esta tabla se había armado con fragmentos de
un buscador, sin abrir ninguna página: esa salvedad ya no corre. Los ids `MP-n` son los de AUD §5.9
(`docs/analisis/auditoria-estado-actual.md`); los que no están ahí llevan una letra o un nombre (`MP-7b`, `MP-15`,
`F2-…`). Veredictos: **confirmada** (la doc lo dice), **parcial** (lo dice con matices o en parte), **refutada** (la doc
dice otra cosa) y **no encontrada** (no figura en la doc oficial revisada). Las citas son cortas; no se copian páginas.

Páginas citadas (todas en `https://www.mercadopago.com.ar/developers/es/`):
- OAuth: `docs/security/oauth/introduction`, `…/creation` (Obtener Access Token), `…/renewal` (Renovar), `…/management`
  (Gestionar Access Token), `…/apis-map`; referencia `reference/authentication/oauth/_oauth_token/post` (en la tabla,
  [ref-token]; la ruta `reference/oauth/_oauth_token/post` redirige ahí).
- Split 1:1: `docs/split-payments/split-1-1/prerequisites`, `…/integration-configuration/create-configuration`,
  `…/integration-configuration/integrate-marketplace` ([S11-int]); `docs/checkout-pro-preferences/how-tos/integrate-marketplace` ([CP-mkt]).
- Split 1:N: `docs/checkout-api-orders/resources/split-payments-1-n` (`split-payments-1-n/overview` redirige ahí).
- Preferencia: referencia `reference/online-payments/checkout-pro-preferences/preferences/create-preference/post` ([ref-pref];
  la ruta vieja `reference/preferences/_checkout_preferences/post` da 404).
- Avisos: `docs/checkout-pro/payment-notifications`, `docs/checkout-api-orders/optional-notifications`,
  `docs/your-integrations/notifications/webhooks`, `docs/your-integrations/notifications/ipn`.
- Otras: `docs/checkout-pro-preferences/additional-content/your-integrations/application-details`,
  `docs/checkout-pro-preferences/additional-content/credentials`, `docs/checkout-pro-preferences/additional-settings/refunds-and-cancellations`,
  `docs/checkout-pro/overview`, `docs/collaborators`.

| Id | Afirmación que usa este documento | Veredicto (29/11/2026) | Página oficial y cita corta | Dónde se usa |
|---|---|---|---|---|
| MP-14 | Una aplicación guarda un token por vendedor, obtenido por OAuth; en la opción A, cada preferencia se crea con el token del vendedor elegido | **Parcial.** Confirmado: un token por vendedor, por OAuth; la respuesta trae `user_id` «igual al collector_id». La doc **no** dice que haya una sola llave válida por `user_id` ni qué pasa con la anterior si el vendedor vuelve a autorizar (F2-REAUT), y no habla de varios vendedores para un mismo negocio del marketplace (ni lo permite ni lo prohíbe): que un profesional tenga varias cuentas es un modelado nuestro. La portada `split-1-1/overview` que se citaba antes no lo dice | https://www.mercadopago.com.ar/developers/es/docs/split-payments/split-1-1/integration-configuration/integrate-marketplace: «utilizando necesariamente el token de acceso para cada vendedor que fue obtenido a través de OAuth»; también `…/create-configuration` | §0, §3 (A) |
| MP-7 | Una preferencia de Checkout Pro marketplace tiene **un solo cobrador** (el dueño del token con que se crea) y lleva `marketplace_fee` | **Parcial.** `marketplace_fee` y el token del vendedor: confirmados. «Un solo cobrador» es **deducido** (la preferencia se crea con el token de un vendedor y la respuesta trae un único `collector_id`); ninguna página lo dice con esas palabras | https://www.mercadopago.com.ar/developers/es/docs/checkout-pro-preferences/how-tos/integrate-marketplace: «completa el parámetro `marketplace_fee` con el monto que se cobrará por cada preferencia de pago»; igual en [S11-int] | §0, §3, §4 |
| F2-SPLIT11-UNO | Con Checkout Pro y Split 1:1 no se reparte un pago entre varias cuentas | **Confirmada** (negativa: [CP-mkt] y [S11-int], revisadas completas, solo ofrecen `marketplace_fee` y no tienen arreglo de receptores; el reparto entre vendedores existe solo en el 1:N, que va por Orders) | [CP-mkt] y [S11-int] | §0, §3, §4 |
| F2-COMISION-MP | La comisión de MP se descuenta primero de lo que recibe el vendedor y la del marketplace sale del saldo | **Confirmada** | [S11-int] (igual en [CP-mkt]): «primero se descuenta la comisión de Mercado Pago, y la comisión del marketplace se descuenta del saldo restante» | §4 |
| MP-11 | `marketplace_fee` viaja sin `marketplace`, como hoy (`mp-create-preference/index.ts:56`) | **Parcial: contradicción en la doc.** Las guías lo muestran solo (`items` + `marketplace_fee`); la referencia exige un `marketplace` válido. Es un monto fijo en moneda local, no un porcentaje; error 400 «marketplace_fee must not be greater than total amount». Hoy cobra en producción: no tocar sin prueba real | [ref-pref]: «Esta propiedad solo se puede enviar si también se ha definido un marketplace válido; de lo contrario, la solicitud fallará» | §4 |
| MP-1 | El `authorization_code` vence a los 10 minutos | **Confirmada.** No choca con el código: los 15 minutos de `mp-oauth/index.ts:50` son del `state`, que se crea antes del code | https://www.mercadopago.com.ar/developers/es/docs/security/oauth/creation: «tiene una validez de 10 minutos» | §1.1 |
| MP-2 | La llave del vendedor dura 180 días (6 meses); si no se renueva antes, hay que repetir la vinculación | **Confirmada:** 180 días por defecto, según `expires_in`. El código guarda `expires_in` y no un plazo fijo (`mp-oauth/index.ts:77`, `util.ts:337`) | https://www.mercadopago.com.ar/developers/es/reference/authentication/oauth/_oauth_token/post: «De forma predeterminada, el tiempo de caducidad es de 180 días (15552000 segundos)»; https://www.mercadopago.com.ar/developers/es/docs/split-payments/split-1-1/integration-configuration/create-configuration: «Estas credenciales tienen una validez de 6 meses. En caso de no renovarlas antes de ese período, perderán vigencia y será necesario repetir el proceso de vinculación» | §4, §16.3 |
| MP-3 | Cada renovación devuelve un refresh_token nuevo y el usado deja de servir (lo supone el código, `supabase/functions/_shared/util.ts:302-305`) | **Confirmada** por la referencia y por Renovar. Renovar sola no dice que el anterior deje de servir; eso lo dice la referencia | [ref-token]: «El refresh_token puede ser usado una vez y solo por el client_id con el que está asociado. Después de que un refresh_token es usado, se vuelve inválido»; https://www.mercadopago.com.ar/developers/es/docs/security/oauth/renewal: «también se renovará el refresh_token, por lo que deberás almacenarlo nuevamente» | §1.4, R-T1, §2.1.9 |
| MP-3b | La introducción de OAuth diría lo contrario (refresh_token de 6 meses y reutilizable) | **Confirmada: la contradicción está en la doc oficial**, pero en https://www.mercadopago.com.ar/developers/es/docs/security/oauth/introduction, no en la página `beta.…/checkout-api/…/introduction` que se citaba. Dos páginas contra una dicen «un solo uso»; el diseño supone un solo uso igual (guardar siempre el nuevo, R-T1), así que la prueba real no es lo que lo decide | introducción: «refresh_token: tiene una duración de 6 meses y puede ser reutilizado» | R-T1, §15 |
| MP-4 | La renovación necesita el scope `offline_access` | **Parcial.** Es una condición del flujo de renovación, no de que llegue el refresh_token: la renovación solo funciona si la respuesta trae `scope` con `offline_access`. La URL de autorización de la doc tampoco lleva `scope`, así que no pedirlo en `mp-oauth` no es un defecto. Hoy `mp-oauth` no guarda ni revisa `tok.scope` | https://www.mercadopago.com.ar/developers/es/docs/security/oauth/renewal: «Solo es posible utilizar este flujo si la aplicación retornar el parámetro `scope` indicando el valor `offline_access`» | §16.3, §2.1.9 (panel) |
| MP-4-app | «Acceso offline» es un permiso de la aplicación en Tus integraciones | **Confirmada:** viene activado por defecto | https://www.mercadopago.com.ar/developers/es/docs/checkout-pro-preferences/additional-content/your-integrations/application-details: «Por defecto, tu aplicación se crea con todos los permisos activados» | §2.1.9 (panel) |
| F2-PKCE | `mp-oauth` usa PKCE S256 (`code_challenge` en la URL y `code_verifier` en el canje) | **Confirmada:** el código sigue la doc (`mp-oauth/index.ts:30-40, 59`). PKCE es opcional y MP solo lo exige si está activada «Usar el flujo de código de autorización con PKCE» en Detalles de aplicación; la doc no dice si lo valida cuando no lo está. PKCE protege contra la intercepción del code, no ata el flujo al navegador (coincide con R-S1) | https://www.mercadopago.com.ar/developers/es/docs/security/oauth/creation: «Con el campo habilitado, Mercado Pago comenzará a requerir como obligatorios los campos `code_challenge` y `code_method`» | §1.1, §2.1.9 (panel) |
| MP-5 | Existe el tópico `mp-connect` («Vinculación de aplicaciones») | **Confirmada.** Se activa en Configuración de Webhooks → tópicos opcionales → «Vinculación de aplicaciones»; figura también en la tabla de tópicos de https://www.mercadopago.com.ar/developers/es/docs/your-integrations/notifications/webhooks | https://www.mercadopago.com.ar/developers/es/docs/checkout-api-orders/optional-notifications: «Notifica cuando una cuenta se vincula o desvincula a través de OAuth» | R-R1, §2.1.9 |
| MP-5-formato | El aviso trae `action` `application.authorized`/`application.deauthorized`, el vendedor en `user_id` y un `id` para idempotencia | **Confirmada.** La página trae un ejemplo completo (`POST /?data.id=…&type=mp-connect`, con `x-signature`); la firma se valida con el mismo manifest (`data.id`, `x-request-id`, `ts`) que los pagos. Falta verlo con un evento real, pero el formato ya no depende de esa prueba | ídem: «Los valores posibles son application.authorized (vinculación) y application.deauthorized (desvinculación)»; «Utilízalo para el control de idempotencia» | §2.1.9, §15 |
| F2-REVOC-COBERTURA | La revocación se detecta con `mp-connect` y una comprobación de solo lectura | **Parcial.** La doc promete Webhooks solo cuando el vendedor autoriza o desautoriza la app. El cambio de contraseña del vendedor, la limpieza por fraude y la limpieza de sesión también invalidan tokens, y la doc no dice que manden `mp-connect`. Además, `/oauth/token` responde **400** (no 401) cuando el grant fue revocado | https://www.mercadopago.com.ar/developers/es/docs/security/oauth/management: «el vendedor puede revocar todas tus credenciales, incluidos los tokens asociados y las temporary grants»; [ref-token], 400: «han expirado, han sido revocados» | §2.1.9, §14 |
| MP-6 | No hay endpoint para que el integrador revoque un token | **Confirmada** (negativa; se revisó entero el apartado OAuth: introducción, Obtener, Renovar, Gestionar, Buenas prácticas, Mapa de APIs y la referencia, que tiene un solo path, `/oauth/token`). Del lado de MP solo revoca el vendedor, o se elimina la aplicación, que borra los tokens de todos | https://www.mercadopago.com.ar/developers/es/docs/security/oauth/apis-map: una sola acción, «Crear y refrescar token» | §14 |
| MP-16 | Llamada de solo lectura para comprobar una llave (`GET /users/me`) y «solo un 401 explícito la marca como revocada» | **Parcial.** `/users/me` aparece solo como ejemplo de cómo mandar el token en el header, y contra `api.mercadolibre.com`, no `api.mercadopago.com`. La doc no la presenta como forma de comprobar una llave ni dice qué código da un token revocado: el 401 queda para la prueba real | https://www.mercadopago.com.ar/developers/es/docs/checkout-pro-preferences/additional-content/credentials: «si realizas un llamado GET al recurso `/users/me`, sería de esta manera» | §2.1.9, §13, §15 |
| F2-REAUT | Qué pasa con la llave anterior cuando el mismo vendedor vuelve a autorizar | **No encontrada:** no figura en la doc oficial revisada. Gestionar enumera las formas de invalidar tokens y volver a autorizar no está; Obtener, Renovar y la referencia tampoco lo dicen | https://www.mercadopago.com.ar/developers/es/docs/security/oauth/management | §15, §16.1 |
| F2-DOBLE | Si dos filas con el mismo `mp_user_id` (mismo vendedor en dos negocios, misma app) se invalidan entre sí al renovar | **No encontrada:** la doc solo dice que cada refresh_token es de un solo uso y está atado al `client_id`; no dice si dos autorizaciones del mismo vendedor a la misma app conviven | [ref-token]: «puede ser usado una vez y solo por el client_id con el que está asociado» | §15, §16.1 |
| MP-13 | El Split 1:N existe solo en Checkout API (Orders), con tarjeta y por acuerdo comercial | **Confirmada.** Checkout API por Orders (`POST /v1/orders`); en Argentina, tarjeta de crédito y de débito; solo para vendedores de cartera asesorada | https://www.mercadopago.com.ar/developers/es/docs/checkout-api-orders/resources/split-payments-1-n: «funcionalidad de Checkout API (vía API Orders)»; «Solo puedes integrar este producto si tu contacto comercial te compartió toda la información necesaria»; https://www.mercadopago.com.ar/developers/es/docs/split-payments/split-1-1/prerequisites: «disponible únicamente para vendedores de cartera asesorada» | §0, §3 (C1), §4 |
| F2-MP13 | (Versión anterior de este documento) «con qué checkout, qué medios de pago y qué autorización usa el 1:N no está en la doc pública» | **Refutada.** La guía pública del 1:N existe y lo dice: Orders, tarjeta de crédito y débito, consentimiento entre el vendedor primario y cada secundario con `receiver_id` (no OAuth; el secundario lo cancela o rechaza desde MP), hasta 10 secundarios por order, KYC validado (422 «compliance validation error») y acuerdo comercial. La conclusión (C1 descartada) no cambia | 1:N: «el vendedor primario debe establecer un consentimiento formal con cada vendedor secundario. Este consentimiento genera el `receiver_id`» | §0, §3 (C1) |
| F2-1N-DEVOL | En C1 las devoluciones son por participante | **Confirmada;** también hay devolución total de la order con una sola solicitud | 1:N: «reembolso parcial o total por participante sin afectar a los demás, o reembolso total de la order con una única solicitud» | §4 |
| MP-7b | Split 1:1 pide KYC 6 a la cuenta del vendedor y OAuth, y eso puede bloquear una cuenta sola | **Parcial.** El KYC 6 está escrito para quien integra (la cuenta del marketplace, TuTiempo); OAuth es un requisito aparte para «los revendedores». La página no dice que cada vendedor conectado necesite KYC 6. El bloqueo por cuenta sí está documentado, pero por MP-15 | https://www.mercadopago.com.ar/developers/es/docs/split-payments/split-1-1/prerequisites: «Para integrar, necesitas una cuenta de vendedor en Mercado Pago con un nivel de identificación KYC 6» | §16.5 |
| MP-15 | Error 400 `collector_does_not_comply_with_current_regulation` al crear la preferencia | **Parcial:** el error existe, con ese título y como 400; el texto «identity validation required» que se citaba no figura en la referencia | [ref-pref]: «La cuenta del vendedor ("collector_id") tiene requisitos pendientes de validación de identidad y cumplimiento regulatorio para este sitio» | §16.5 |
| MP-12 | En Split 1:1 la devolución sale de la cuenta del vendedor y necesita saldo; sin fondos, el marketplace no puede hacer una devolución total | **Parcial.** Necesita saldo (confirmado), pero **no sale solo del vendedor**: se resta en proporción de la cuenta del vendedor y de la del marketplace (TuTiempo devuelve su parte del `marketplace_fee`). Si el vendedor no tiene fondos, el marketplace devuelve su parte y decide si cubre el resto. La fuente que se citaba («Requisitos previos», portada 1:1) no habla de devoluciones | [S11-int]: «será dividido y restado de la cuenta del vendedor y de la cuenta del Marketplace, de forma proporcional»; «corresponde a la cuenta del Marketplace reembolsar el equivalente a su parte y decidir si devolverá el restante»; https://www.mercadopago.com.ar/developers/es/docs/checkout-pro-preferences/additional-settings/refunds-and-cancellations: «Es necesario contar con saldo suficiente en la cuenta» | §4, §16.2, §18.11 |
| F2-REVOCA | En la opción A, las devoluciones desde la cuenta de un integrante fallan si revocó la autorización | **Confirmada:** la llave deja de existir; que la devolución falle es deducción directa (`mp-refunds` solo devuelve con la llave de la cuenta que cobró). Agrega un caso: un cambio de contraseña del vendedor puede revocar todas las credenciales | https://www.mercadopago.com.ar/developers/es/docs/security/oauth/management: «revocar una autorización entre el vendedor y la aplicación desencadena la eliminación de todos los tokens» | §4, §16.2 |
| MP-12d | `mp-refunds` devuelve con `POST /v1/payments/:id/refunds` y siempre manda `amount` (`mp-refunds/index.ts:28`) | **Parcial.** Endpoint e `X-Idempotency-Key` coinciden con la doc. Con `amount` la referencia lo trata como devolución parcial aunque sea el total (la total va con el body vacío); la doc no aclara si un `amount` igual al total cuenta como total. Riesgo sin confirmar: hoy anda en producción | https://www.mercadopago.com.ar/developers/es/reference/online-payments/checkout-pro-preferences/create-refund/post: «Si el campo de suma ha sido completado, creará un reembolso parcial» | §15 (prueba real) |
| MP-10 | `notification_url` por preferencia: https y con prioridad sobre la del panel | **Confirmada.** Hasta 248 caracteres; MP no la valida (si está mal, la preferencia se crea igual) | https://www.mercadopago.com.ar/developers/es/docs/checkout-pro/payment-notifications: «Las URLs configuradas durante la creación de un pago tendrán prioridad por sobre aquellas configuradas a través de Tus integraciones»; [ref-pref]: «Es obligatorio el uso del protocolo ("https")» | §1.3, §14 |
| F-source_news | `source_news=webhooks` en la `notification_url` hace que MP mande solo el formato Webhooks (H06, `mp-create-preference/index.ts:60-62`) | **No encontrada:** no figura en la doc oficial revisada (Webhooks, `checkout-pro/payment-notifications`, IPN); solo está documentado `source_news=ipn`. Se sostiene por simetría y por lo observado en producción; `ipn_ignored` sigue como red | https://www.mercadopago.com.ar/developers/es/docs/your-integrations/notifications/ipn: «es posible agregar el parámetro source_news=ipn a la notification_url» | §1.3 |
| F-topicos | El webhook procesa solo `payment` e ignora lo demás | **Parcial.** «Pagos» es el tópico `payment`; ignorar las órdenes comerciales es correcto (la doc las pide solo con «dos medios de pago»). En Webhooks la orden comercial llega como `topic_merchant_order_wh` (`merchant_order` es el nombre de IPN); los contracargos tienen su tópico (`topic_chargebacks_wh`), sin suscribir | https://www.mercadopago.com.ar/developers/es/docs/checkout-pro/payment-notifications: «el campo `type` identifica estas notificaciones como `payment` y `topic_merchant_order_wh`» | §1.4, R-R1 |
| MP-9 | `external_reference`: hasta 64 caracteres, solo letras, números, `-` y `_` | **Confirmada:** la coma no está permitida. La versión anterior de esta tabla decía que el buscador no la encontraba (F2-MP-9: **refutada**). Lo que la doc no dice es qué hace la API con una coma: hoy la acepta en producción | [ref-pref], campo `external_reference`: «máximo de 64 caracteres y solo debe contener números, letras, guiones (-) y guiones bajos (_)» | R-X1, §2.1.8, §16.9 |
| MP-8a + F3 | Un invitado paga una preferencia con `marketplace_fee` | **No encontrada la combinación.** Pagar como invitado en Checkout Pro está confirmado (solo se corta con `purpose: "wallet_purchase"`, que TuTiempo no manda), pero ninguna página revisada ([CP-mkt], [S11-int], `mp-wallet`) habla de invitados junto con marketplace | https://www.mercadopago.com.ar/developers/es/docs/checkout-pro/overview: «Opción de pagar sin cuenta de Mercado Pago, como usuario invitado» | §19 (F3) |
| S11-dinero | Split 1:1 y los medios de pago | **Dato nuevo, ambiguo:** la guía de Split 1:1 dice que solo admite «dinero en cuenta», pero en producción se cobra con Checkout Pro y otros medios. No se da por hecho: va a la prueba real | [S11-int]: «sólo permite realizar pagos con dinero en cuenta entre cuentas de Mercado Pago. No se permiten transferencias de instituciones financieras externas» | §15 (prueba real) |
| F-prueba-real | Lo que la doc no contesta se resuelve con una prueba real (§18.8) | **Parcial:** con credenciales de prueba no llegan avisos. La parte del webhook (firma, `source_news`, `mp-connect`) necesita un cobro con credenciales productivas o «Simular» de Tus integraciones | https://www.mercadopago.com.ar/developers/es/docs/checkout-pro/payment-notifications: «Los pagos de prueba, creados con credenciales de prueba, no enviarán notificaciones» | §15, §18.8 |
| F2-LOGIN | Para que la cuenta sea del empleado, alguien tiene que ingresar en MP con sus datos al autorizar | **Confirmada** | https://www.mercadopago.com.ar/developers/es/docs/security/oauth/creation: «deberá iniciar sesión en su cuenta para realizar la autorización» | §18.6 |
| F2-COLAB | (Omisión) La herramienta Colaboradores de MP | **No encontrada** (la versión anterior de este documento no la mencionaba; se agrega en §18.6). Según la doc, sirve para manejar un equipo dentro de **una** cuenta (roles como Cajero o Encargado de cobros); no da cuentas que cobren por separado, así que no reemplaza la opción A | https://www.mercadopago.com.ar/developers/es/docs/collaborators: «la cuenta del colaborador estará siempre vinculada a la cuenta de quien realizó la invitación» | §18.6 |
**PROPUESTA (igual que AUD §5.9):** guardar en docs una copia de las páginas citadas con la fecha de consulta
(29/11/2026); hoy las copias están fuera del repo. Lo que la doc oficial no contesta va a la prueba real de §18.8: qué
pasa con la llave anterior al volver a autorizar la misma cuenta (F2-REAUT), si dos filas con el mismo `mp_user_id`
conviven al renovar (F2-DOBLE), qué código da la llamada de solo lectura con una llave revocada (MP-16), si un invitado
paga una preferencia con `marketplace_fee` (MP-8a + F3), si `amount` igual al total cuenta como devolución total (MP-12d),
el alcance de «dinero en cuenta» en Split 1:1 (S11-dinero) y que `source_news=webhooks` siga sirviendo (F-source_news). El
formato de `mp-connect` ya está documentado (MP-5-formato): la prueba solo lo confirma con un evento real.

**Qué cambió en las recomendaciones con la verificación** (detalle en cada sección):
- R-X1 (§2.1.8): la referencia no admite la coma (MP-9 confirmada); pasar a `-` deja de ser especulativo, aunque sigue
  después de una prueba real porque hoy la coma anda.
- R-R1 (§2.1.9) y §14: `mp-connect` cubre la desvinculación, no las demás invalidaciones (F2-REVOC-COBERTURA): el aviso por
  renovación fallida (R-T2) es la red principal y va antes que `mp-connect`. `/oauth/token` responde 400 con un grant
  revocado: «solo un 401 explícito» vale para la llamada de solo lectura, nunca para la renovación.
- §4, §16.2 y §18.11: en Split 1:1 la devolución se resta en proporción del vendedor y de TuTiempo (MP-12), no solo del
  vendedor; si el vendedor no tiene saldo, falta decidir qué hace TuTiempo con el resto.
- §3 (C1): el 1:N está documentado (F2-MP13 refutada); C1 sigue descartada, con más fundamento.
- La recomendación central (B reforzada ahora, A como Etapa 2 condicionada, C1 descartada, C3 para la liquidación) no
  cambió con la verificación. *(El 4/12/2026 la reemplazó la elección del cliente, D49: A por integrante después de F1;
  C1 sigue descartada y B reforzada sigue como primer bloque.)*

---

## 0. Resumen ejecutivo y recomendación

- **4/12/2026: el cliente eligió varias cuentas (D49).** La seña va a la cuenta del integrante con quien se reservó; con
  «Cualquiera», a la principal si está libre y, si no, a una secundaria libre. La cuenta se fija al reservar, antes de
  pagar, y el precio se calcula con su plazo. Orden (D52): primero la Etapa 1 de este documento, después F1, después las
  cuentas secundarias (§2.2), F3 apagado, el cobro real de prueba y recién ahí prender F3 (§19). Las recomendaciones de abajo que dicen «una sola cuenta» quedan como historia del análisis.
- **Según la doc de MP (consultada el 29/11/2026), se puede.** Una aplicación guarda un token por vendedor, cada uno
  obtenido con su OAuth (MP-14, parcial: la doc no dice que la llave sea única por `user_id`, y que un profesional tenga
  varias cuentas es un modelado nuestro que MP ni permite ni prohíbe expresamente). Una preferencia de Checkout Pro se
  crea con la llave de **un** vendedor, que es quien cobra (MP-7; «un solo cobrador» es deducido, la doc no lo dice con
  esas palabras). Con Checkout Pro y Split 1:1 **no se reparte un pago entre varias cuentas** (F2-SPLIT11-UNO). El Split
  1:N existe, pero es de Checkout API por Orders, en Argentina solo con tarjeta de crédito y débito, con consentimientos
  (`receiver_id`) y solo para vendedores de cartera asesorada por acuerdo con el equipo comercial de MP (MP-13, confirmada).
- **Guardar varias llaves no alcanza.** El sistema ya guarda más de una cuenta por profesional, pero solo como historial:
  una que cobra y las anteriores para devolver. La regla "una sola cuenta que cobra" está en el índice
  `mp_accounts_one_active` (`mig/20261023215124_cobros.sql:36`), en `mp_connect` (`:549-550`), en `activeAccount()`
  (`supabase/functions/_shared/util.ts:210-213`), en `my_mp_status` (`cobros.sql:581`), en `mp_accounts_sync` (`:61`),
  en `provider_can_charge` (`:70-74`), en `book_slot` (`mig/20261103040000_comision_total.sql:130`) y en el plazo de
  acreditación, que es uno por negocio (`mig/20261101120000_cobro_d30.sql:28-29`).
- *(Recomendación del 29/11/2026, reemplazada por D49: ya no se mantiene una sola cuenta; los nueve puntos de §2.1 siguen
  y van primero.)* **Recomendación: no implementar todavía varias cuentas que cobren a la vez (opción A).** Se mantiene **una cuenta de
  Mercado Pago por profesional (opción B)** y se **refuerza** con los nueve puntos de §2.1, que hacen falta igual. Cuatro
  son de severidad **alta**, con el mismo criterio que AUD §7.1 (A-1…A-4: impacto en las reglas no negociables, sobre todo
  «pago aprobado sin registrar»). Son caminos del código de hoy; no se puede consultar producción para saber si ya pasaron:
  - un pago legítimo puede terminar devuelto si la misma cuenta de MP está conectada en dos negocios (R-W1, AUD A-1);
  - si falla la escritura de una llave renovada, la cuenta queda inservible (R-T1, AUD A-2);
  - una cuenta que no se puede renovar se apaga sin avisarle al profesional y el negocio deja de cobrar (R-T2, AUD A-3);
  - la purga puede borrar la llave de una cuenta con un cobro todavía sin registrar (R-D1, AUD A-4, plausible).
- **El cliente necesita que cada integrante cobre en su cuenta (D49),** así que la opción A pasa a ser la **Etapa 2**, ya
  no condicional, por integrante y después de F1: la cuenta que cobra la decide la base al reservar con la regla de D49 y
  queda fija en el turno; cada cuenta tiene su plazo; nunca hay "cuenta de respaldo" silenciosa; el vínculo integrante ↔
  cuenta vive en una tabla cerrada que solo se escribe por RPC; cada secundaria la confirma el dueño en el panel antes de
  cobrar; y no se da de baja a un integrante ni se desconecta su cuenta con turnos pagados a futuro (§2.2).
- **Para "Mari con 8 empleados":** el análisis decía que alcanzaba con saber cuánto generó cada uno (informe de F1 sobre
  `bookings`, alternativa C3). *(Reemplazado por D49: el informe sigue sirviendo, pero no reemplaza el cobro por cuenta.)*

---

## 1. Problema actual (cómo funciona hoy)

### 1.1 Conexión (OAuth)
- `mp-oauth` (POST) exige sesión y busca el negocio con `providers.owner_id = user.id`
  (`supabase/functions/mp-oauth/index.ts:20-27`). **Solo el dueño pide el link de conexión.**
- Genera `state` y PKCE S256 y los guarda en `mp_oauth_states(state, provider_id, code_verifier)` (`:28-32`; tabla en
  `mig/20261001000006_mercadopago.sql:5-14`). **El state no guarda quién lo pidió ni para qué cuenta es, y no está atado
  al navegador:** quien abra la URL de autorización dentro de los 15 minutos completa la conexión. PKCE sigue la doc de MP,
  pero es opcional: MP solo lo exige si está activado en Detalles de aplicación, y protege contra la intercepción del
  `code`, no ata el flujo al navegador (F2-PKCE). Los 15 minutos son del `state`; el `code` vence a los 10 (MP-1).
- En la vuelta (GET) lee y borra el state, lo da por vencido a los 15 minutos (`:48-54`), canjea el `code` con
  `code_verifier` (`:55-60`) y toma `tok.user_id` como identificador de la cuenta (`:63`).
- H12: rechaza la cuenta de TuTiempo (`MP_OWNER_USER_ID`) y, si esa variable falta, no conecta ninguna (`:64-70`).
- Cifra las llaves con AAD = (`provider_id`, `mp_user_id`, campo) (`:75-76`; `_shared/util.ts:261-275`) y llama a
  `mp_connect` **con la clave del servidor** (`:73`), así que dentro de `mp_connect` `auth.uid()` es null. Cualquier
  error de `mp_connect` vuelve al sitio como `mp_error=error` (`:79`).
- **`mp_connect`** (`cobros.sql:541-560`) **pasa a `refunds_only` cualquier otra cuenta activa del negocio** (`:549-550`)
  y hace un upsert por `(provider_id, mp_user_id)` (`:554-556`): reconectar la misma cuenta reusa la fila y su `id`, y
  pisa `connected_at`. Conectar una segunda cuenta desactiva la primera. **No le avisa a nadie** que la cuenta que cobra
  cambió.

### 1.2 Tablas e invariantes
- **`mp_accounts`** (`cobros.sql:19-40`):
  - estados `active | refunds_only | purged` (`:23`);
  - `unique (provider_id, mp_user_id)` (`:33`): **la misma cuenta de MP puede estar en dos negocios**;
  - **`mp_accounts_one_active` unique (provider_id) where status='active'** (`:36`);
  - RLS cerrada: `revoke all … from public, anon, authenticated` y grants solo a `service_role` (`:38-40`);
  - el trigger `mp_accounts_encrypted` rechaza llaves en texto plano (`mig/20261025171952_seguridad.sql:86-101`);
  - `last_error_at` lo pone el trigger `mp_accounts_error_since` (`mig/20261025200359_cobros_revision.sql:15-29`);
  - la fila nunca se borra: al purgar quedan las llaves en null (`cobros.sql:611-612`).
- El trigger `mp_accounts_sync` copia "la" cuenta activa a `provider_private.mp_connected` y `mp_user_id`
  (`cobros.sql:55-67`). Los leen el panel (`src/api/live/panel.js:168`) y el admin (`src/api/live/admin.js:88`).
- **El rastro de qué cuenta cobró cada cosa ya existe:** `payments.mp_account_id` (`cobros.sql:81`), `refunds.mp_account_id`
  (`:127`), `mp_checkouts.mp_account_id` (`mig/20261031120000_avisos_mp.sql:55`); `refund_request` toma la cuenta **del
  pago** (`cobros.sql:270`).

### 1.3 Reserva y cobro
- `book_slot` toma el % de MP del plazo **del negocio** (`v_mpct := mp_term_pct(st.payout_term)`,
  `comision_total.sql:82`). Si hay algo que cobrar, exige `provider_can_charge(p.id)` y si no, `provider_mp_not_connected`
  (`:130`).
- El plazo lo escribe el profesional con el upsert de `provider_settings` de su perfil (`src/api/mapeo.js:81`).
- `mp-create-preference`: exige sesión y que los turnos sean del usuario, estén en hold y sigan vigentes
  (`supabase/functions/mp-create-preference/index.ts:11-22`); todos de **un** negocio (`:23-24`); **cobra con la cuenta
  activa** (`:33-41`); llama a `checkout_open(ids, acc.id)` (`:48`); `external_reference = ids.join(",")` (`:55`),
  `marketplace_fee = fee` (`:56`, sin `marketplace`, como las guías de MP; la referencia lo exige: MP-11);
  `notification_url …?provider=<pid>&account=<acc.id>&source_news=webhooks` (`:62`; `source_news=webhooks` no figura en
  la doc oficial revisada, solo `source_news=ipn`: se sostiene por lo observado en producción, F-source_news);
  `X-Idempotency-Key: pref-<ids>` (`:73`).
- `checkout_open` exige un solo negocio, como mucho 4 turnos, todos en hold, y guarda la cuenta solo si es de ese negocio:
  si no, deja `null` sin error (`avisos_mp.sql:76-90`, en especial `:88`).

### 1.4 Aviso, registro y devolución
- **`mp-webhook`** toma `provider` y `account` de la URL (`supabase/functions/mp-webhook/index.ts:30-31`). El aviso del
  panel no trae `?provider`: busca por `user_id` con `accountsByMpUser` y **se queda con `found[0].provider_id` y solo con
  las filas de ese negocio** (`:38-42`; `util.ts:227-232`). Con la firma válida llama a `mp_webhook_ok(pid)` (`:117`),
  ignora todo lo que no sea `payment` (`:121`; según la doc, correcto: las órdenes comerciales, que en Webhooks llegan como
  `topic_merchant_order_wh`, solo hacen falta con «dos medios de pago», F-topicos) y consulta `GET /v1/payments/:id` con las llaves de esas filas (`:135-142`).
- **`processPayment`** exige `collector_id === used.mp_user_id`; si no coincide (o la cuenta no tiene `mp_user_id`), va a
  revisión con `payment_review` (`wrong_collector`) (`supabase/functions/_shared/pago.ts:42-52`). Si `payment_review`
  falla, responde 500 (`:50`). Si no, llama a `confirm_payment` con `p_provider: pid` y `p_account: used.id` (`:55-61`).
- **`confirm_payment`** (vigente en `cobros_revision.sql:30-71`): si el pago ya está registrado devuelve
  `already_processed` (`:42-46`); si `confirm_payment_core` falla, lo deja en revisión y nunca falla (`:56-68`).
- **`confirm_payment_core`** (vigente en `mig/20261110175000_cuenta_suspendida.sql:403-527`):
  - `pid := coalesce(p_provider, …)` (`:414`); `acct := coalesce(p_account, la activa)` (`:415`);
  - compara la comisión de MP con el `payout_term` del negocio (`:431-440`);
  - marca `other_provider` si hay turnos de otro negocio, sin tocarlos (`:441-443`);
  - si ningún turno es de ese negocio, **pide la devolución de todo como `unknown_booking`** (`:492-496`).
- `mp-refunds` devuelve con la cuenta de `rf.mp_account_id` (`supabase/functions/mp-refunds/index.ts:19-28`), purga
  (`:42`) y renueva como mucho 20 llaves que vencen en menos de 15 días, sin orden (`:44-48`).
- `accountToken` renueva con el refresh_token, que MP cambia en cada renovación y que es de un solo uso (`util.ts:302-305`;
  MP-3, confirmada en la referencia de `/oauth/token`), con una reserva por
  cuenta (`mp_account_refresh_claim`, `:315`); no revisa el resultado de `mp_account_refreshed` (`:333-338`) y solo marca
  la cuenta como vencida si ya venció (`p_expired: msLeft(cur) <= 0`, `:349`).
- `mp-reconcile` usa la cuenta del checkout o todas las del negocio (`mp-reconcile/index.ts:59-64`) y corta en cuanto una
  cuenta responde, aunque no haya encontrado el pago (`:96`).

### 1.5 Desconexión
- **`mp_disconnect()`** no recibe parámetros (`cobros.sql:563-575`): pasa **todas** las activas a `refunds_only` y vence
  los holds sin preferencia. Los holds con preferencia siguen y, si se pagan, se confirman con la cuenta que cobró.
- `purge_mp_accounts` borra llaves sin dependencias (`cobros.sql:604-626`).
- `provider_teardown` (baja del profesional) pasa todas las activas a `refunds_only`
  (`mig/20261112120000_borrar_profesional.sql:61`, dentro de la función que empieza en `:45`).

### 1.6 Pantalla
- Perfil → «Cobros con Mercado Pago» muestra **una** cuenta («Cuenta n° …» de `S.mpSt.account`), un botón Desconectar y
  **un** selector de plazo (`src/views/prestador/perfil.js:167-191`). Los motivos de la vuelta del OAuth están en
  `MP_BACK` (`:149-156`).
- `S.mpSt` sale de `my_mp_status` y `S.mp` vale `"ok"` o `"none"` según `can_charge` (`src/api/live/panel.js:267-268`;
  `src/actions/prestador-perfil.js:205-206`). En la demo no hay `S.mpSt`: las acciones solo cambian `S.mp` detrás de
  `if (!LIVE)` (`prestador-perfil.js:172-215`).
- `mpConnect` manda `body: {}` y `mpDisconnect` no lleva parámetros (`src/api/live/m-perfil.js:185, 207-215`).
- La app calcula el costo de MP que muestra con el plazo del negocio (`mpPctOf`, `src/lib/dinero.js:27`).

### 1.7 Problemas que ya existen hoy (con una sola cuenta)

Severidad con el criterio de AUD §7 (`docs/analisis/auditoria-estado-actual.md`): primero el impacto en las reglas no
negociables (dinero, pago aprobado sin turno ni devolución, seguridad) y después la probabilidad. La columna AUD da el id
de ese documento; los que no están en AUD llevan la severidad que les da este análisis con el mismo criterio.

| Id | Qué pasa | Evidencia |
|---|---|---|
| **R-W1** (alta; AUD A-1) | La misma cuenta de MP puede estar en dos negocios. Llega un aviso del panel sin `?provider` y se atribuye a `found[0]`. El cobrador coincide, `confirm_payment_core` corre con el negocio equivocado y pide devolver todo como `unknown_booking`. El aviso correcto llega después y queda `already_processed`. Un pago legítimo se devuelve y el turno vence. | `cobros.sql:33`; `mp-webhook/index.ts:38-42`; `pago.ts:42`; `cuenta_suspendida.sql:414, 492-496`; `cobros_revision.sql:42-46` |
| **R-T1** (alta; AUD A-2) | No se revisa el resultado de `mp_account_refreshed`. MP cambia el refresh_token en cada renovación: si la escritura falla, la llave nueva se pierde y la vieja ya no sirve (MP-3, confirmada: «Después de que un refresh_token es usado, se vuelve inválido»): la cuenta queda inservible y el negocio deja de cobrar. | `util.ts:302-305, 333-338` |
| **R-T2** (alta; AUD A-3) | El profesional no se entera de que su llave no se puede renovar. Los 15 días previos el error queda solo para el admin; al vencer, la cuenta pasa a `refunds_only` sin aviso, Perfil no dice «venció» (`expired` solo mira las activas) y la cuenta sale de «Para revisar» si no tiene devoluciones pendientes. | `util.ts:349`; `mig/20261024043027_cobros_ajustes.sql:41-47`; `cobros.sql:582`; `mig/20261111120000_mp_ipn.sql:43-49` |
| **R-T3** (baja-media; no está en AUD) | La renovación toma 20 llaves por corrida, sin orden, y entran también las de solo devoluciones con refresh_token muerto (`mp_account_error` no lo borra): pueden dejar afuera a cuentas vivas. | `mp-refunds/index.ts:44-48`; `cobros_ajustes.sql:41-47` |
| **R-S1** (media; no está en AUD) | Un cambio de la cuenta que cobra no deja rastro de quién lo hizo ni le avisa al dueño. Con una sesión robada, o con el link de autorización abierto por otra persona dentro de los 15 minutos, se reemplaza la cuenta que cobra. | `mp-oauth/index.ts:32, 48-80`; `cobros.sql:549-550, 556` |
| **R-R1** (media; AUD M-5) | El tópico `mp-connect` (vinculación y desvinculación) no se procesa: el webhook ignora lo que no es `payment` y está configurado solo con el evento Pagos. Una desautorización desde MP se descubre cuando falla algo. | `mp-webhook/index.ts:121`; `docs/02-puesta-en-marcha.md:80` |
| **R-D1** (alta, plausible; AUD A-4) | La purga exige `status='hold'`, pero el cron vence los holds cada minuto; no mira los `mp_checkouts` abiertos, que se consultan hasta 3 días. Una cuenta `refunds_only` sin pagos en 180 días puede quedar sin llave con un cobro todavía sin registrar: ni el webhook ni `mp-reconcile` lo pueden consultar, y eso toca la regla «pago aprobado nunca sin turno ni devolución». | `cobros.sql:613-618` (en `:618`, solo los pagos ya registrados); `mig/20261001000005_storage_seed.sql:41`; `avisos_mp.sql:132-133`; `util.ts:219-223` (sin las purgadas) |
| **R-C1** (baja; AUD B-6) | La clave de idempotencia de la preferencia no incluye la cuenta. | `mp-create-preference/index.ts:73` |
| **R-X1** (baja, confirmada contra la doc; AUD B-5) | `external_reference` usa coma, y la referencia no admite la coma: hasta 64 caracteres, solo letras, números, `-` y `_` (MP-9, confirmada, https://www.mercadopago.com.ar/developers/es/reference/online-payments/checkout-pro-preferences/preferences/create-preference/post, consultada el 29/11/2026). Hoy anda en producción; la doc no dice qué hace la API con una coma. | `mp-create-preference/index.ts:55`; `pago.ts:45, 56` |
| **R-V1** (baja; AUD B-7) | `payment_review` (`wrong_collector`) no guarda `mp_account_id`, así que esa devolución no se puede hacer desde la app (`refundable_from_app = false`). | `cobros_ajustes.sql:77-96`; `mp_ipn.sql:30` |
| **R-Q1** (media; AUD M-9) | `mp-reconcile` deja de preguntar en cuanto una cuenta responde 200, aunque no haya encontrado el pago: un checkout sin `mp_account_id` puede no consultarse nunca con la cuenta vieja que lo cobró. | `mp-reconcile/index.ts:96` |

---

## 2. Solución recomendada (PROPUESTA)

### 2.1 Etapa 1 · «B reforzada»: una cuenta que cobra por profesional (primer bloque, D52)

*(4/12/2026: con D49 deja de ser la solución final, pero sus nueve puntos arreglan riesgos de hoy, hacen falta igual con
varias cuentas y son el primer bloque del orden de D52, §19. En la Etapa 2, «una sola cuenta que cobra» pasa a «una sola
principal».)*

Sigue habiendo una sola cuenta que cobra: el índice `mp_accounts_one_active` queda como está. Nueve puntos:

1. **R-W1 · el negocio sale de los turnos, en la base.**
   - `confirm_payment_core` (**PROPUESTA**, `create or replace` con la misma firma): después de `pid`/`acct`
     (`cuenta_suspendida.sql:414-415`), si todos los turnos de la app del pago son de **un** negocio Q ≠ `pid`, y Q tiene
     una fila no purgada de `mp_accounts` con el mismo `mp_user_id` que `acct`, entonces `pid := Q`, `acct :=` esa fila,
     y se agrega el motivo de revisión `shared_account`. El pago **se confirma normalmente** en Q (o se devuelve por los
     motivos de siempre). Nunca queda un pago aprobado sin turno y sin devolución.
   - `mp-webhook`: con un aviso del panel, prueba **todas** las filas de `accountsByMpUser` (no solo las de `found[0]`)
     hasta que una responda 200 (el bucle de `:136-142` ya lo hace, cambia qué filas recibe). Cada fila tiene su propio
     refresh_token y una puede estar muerta.
   - `mp_webhook_ok`: con un aviso del panel, se llama para cada negocio de `found` y no solo para `found[0]` (`:117`). La
     firma es de la aplicación (`MP_WEBHOOK_SECRET`, `:55`), no de un negocio, así que vale para todos.
   - Con esto no hace falta una función de ruteo aparte en la Edge Function: la decisión queda en un solo lugar, la base.
2. **Misma cuenta de MP en dos negocios: decisión abierta (§18.3).** Recomendación: `mp_connect` no deja **conectar** un
   `mp_user_id` que ya está `active` en otro negocio no borrado (`account_in_use`). Para que dos conexiones simultáneas no
   pasen las dos, `mp_connect` toma `pg_advisory_xact_lock(hashtext(uidtxt))` antes de mirar. No se usa un índice único
   parcial porque los duplicados que ya existan lo impedirían. `mp-oauth` mapea el motivo en la vuelta (hoy `:79` lo
   convierte todo en `error`) a `mp_error=cuenta_en_uso`, y `MP_BACK` (`perfil.js:149-156`) suma ese texto. Los duplicados
   que ya existan no se tocan: el admin los ve en «Para revisar».
3. **R-T1.** En `accountToken`, revisar el error de `mp_account_refreshed` y reintentar la escritura una vez. Si vuelve a
   fallar: `console.error` y `mp_account_error(..., 'No se pudo guardar la llave renovada', false)` (la llave recién
   obtenida sirve para esta llamada, pero la próxima renovación va a fallar, y así queda a la vista).
4. **R-T2 · avisar desde el primer fallo, una vez por vencimiento.**
   - `mp_account_error` pasa de `language sql` a `plpgsql` (misma firma, `create or replace` lo permite). Si la cuenta es
     la `active` y el error es de renovación, inserta `provider_notices(kind 'mp_reconnect')` con
     `ref = 'mpkey-' || id || '-' || extract(epoch from expires_at)::bigint` y `on conflict do nothing`. La referencia
     cambia con cada llave (reconectar da otro `expires_at`), así que un segundo vencimiento de la misma cuenta vuelve a
     avisar: hoy la fila se reusa (`cobros.sql:554`), `provider_notices` es `unique (provider_id, kind, ref)` (`:213`) y
     borrar un aviso solo marca `dismissed_at` (`mig/20261107120000_avisos_profesional.sql:6, 15`).
   - `body` (obligatorio, `cobros.sql:210`): antes de vencer, «No pudimos renovar la conexión con tu cuenta de Mercado
     Pago n° {mp_user_id}. Vence el {dd/mm}: volvé a conectarla desde tu perfil para seguir cobrando señas.»; ya vencida,
     «Se venció la conexión con tu cuenta de Mercado Pago n° {mp_user_id}. Hoy no podés cobrar señas: volvé a conectarla
     desde tu perfil.». La fecha, en hora de Buenos Aires.
   - El push sale solo por `provider_notices_push` (`mig/20261111140000_reservas_al_profesional.sql:65`). Su texto
     (`push_due`, vigente en `mig/20261112130000_avisos_solos.sql:264-267`) dice «Hoy no podés cobrar señas»: para el
     aviso previo (ref de una llave que no venció) hay que usar otro texto, como ya se hace con el de `mp_connect`
     (`:261-263`): «Tu conexión con Mercado Pago vence pronto. Volvé a conectarla desde tu perfil.».
   - El aviso nunca frena un cobro: el `insert` va en un bloque `begin … exception when others then null end` (lo llaman
     las Edge Functions en medio de una consulta o una devolución).
   - `my_mp_status` agrega `lost` (la última cuenta que dejó de cobrar por error, sin ninguna activa) y `expiring_at`
     (activa con error de renovación). Perfil dice «Venció la conexión» o «La conexión vence el …».
   - `admin_review.accounts` (vigente en `mp_ipn.sql:43-49`) incluye también las `refunds_only` con `last_error` de los
     últimos 30 días.
5. **R-T3.** La lista de llaves por vencer de `mp-refunds` (`:45-47`) se ordena por `expires_at`, excluye las
   `refunds_only` que ya fallaron después de vencer (`last_error_at > expires_at`) y pagina de a 20 hasta un tope por corrida.
6. **R-D1.** La purga además exige que no haya `mp_checkouts` con esa `mp_account_id` y `closed_at is null`.
7. **R-S1 · bitácora y aviso de cada conexión.**
   - Tabla nueva `mp_account_log` (§5.1): conectar, reconectar, desconectar, vencer, revocar, purgar.
   - `mp-oauth` guarda quién pidió el link (`mp_oauth_states.created_by = user.id`, en el insert de `:32`) y lo pasa a
     `mp_connect` como `p_actor`. Como eso agrega un parámetro, la migración **borra la firma vieja** (ver §5).
   - Cada alta o reemplazo de la cuenta que cobra deja un aviso nuevo para el dueño, `mp_linked`: campanita, push y email
     («Se conectó la cuenta de Mercado Pago n° … para cobrar tus señas. Si no fuiste vos, desconectala desde tu perfil y
     escribinos.»). El email es el canal que no controla quien tenga una sesión robada.
   - El aviso se inserta dentro de `mp_connect`, y los triggers `provider_notices_push` y `provider_notices_email` corren en
     la misma transacción (`after insert`, `mig/20261028160000_push.sql:160`, `cuenta_suspendida.sql:147-149`). Si el email
     o el push usan un `kind` que no admiten los checks de `email_outbox` o `push_outbox`, el insert falla, `mp_connect` se
     deshace y la conexión se corta como `mp_error=error` (`mp-oauth/index.ts:79`). Qué hay que tocar en los checks: §5.1.
   - Si además se pide confirmar en el panel o exigir una sesión reciente antes de cobrar, es decisión abierta (§18.10).
8. **Arreglos chicos:**
   - R-C1: `X-Idempotency-Key: pref-<acc.id>-<ids>`.
   - R-V1: `payment_review` busca la cuenta **por el cobrador**: la fila no purgada del mismo negocio con
     `mp_user_id = p_collector`; si no aparece, deja null. No se guarda la cuenta que consultó: en `wrong_collector` esa
     cuenta, por definición, no es la que cobró (`pago.ts:42`), y con ella el admin devolvería con una llave equivocada. No
     cambia la firma de `payment_review`.
   - R-Q1: `mp-reconcile` sigue con las otras cuentas si la primera respondió y no encontró el pago.
   - R-X1: pasar el separador a `-` **en la escritura**, con el parser aceptando `,` y `-`. Ya no es especulativo: la
     referencia no admite la coma (MP-9, confirmada), así que es la forma de quedar dentro de lo documentado. Sigue después
     de una prueba real (§18.8), porque hoy la coma anda en producción y cambiarlo toca la conciliación. *(Cambio por la
     verificación del 29/11/2026: antes figuraba como opcional y sin confirmar.)*
9. **R-R1 · tópico `mp-connect`, después de R-T2 y confirmado con un evento real.** Según la doc oficial (MP-5 y
   MP-5-formato, confirmadas: https://www.mercadopago.com.ar/developers/es/docs/checkout-api-orders/optional-notifications,
   consultada el 29/11/2026), el tópico se llama «Vinculación de aplicaciones», trae `action` `application.authorized` o
   `application.deauthorized`, el vendedor en `user_id` y un `id` para idempotencia, y se firma con `x-signature` con el
   mismo manifest que los pagos. El formato ya no depende de la prueba real (solo se confirma con un evento real), pero
   igual no se confía en el cuerpo más que para saber qué `user_id` mirar:
   - se activa solo para **desvinculaciones**; las vinculaciones se ignoran (ya las registra `mp-oauth`);
   - se ignora el aviso si es anterior a `connected_at` de la fila (una reconexión reciente gana);
   - se comprueba con una llamada **de solo lectura** con el access_token y **nunca con una renovación forzada**: cada
     renovación cambia el refresh_token (`util.ts:302-305`) y, como `mp_connect` no respeta la reserva de renovación, una
     renovación justo después de conectar puede usar un refresh_token que ya no vale. Qué llamada usar sigue sin fuente:
     `GET /users/me` aparece en la doc solo como ejemplo de cómo mandar el token, contra `api.mercadolibre.com`, y no
     como comprobación de una llave (MP-16, parcial). Se decide en la prueba real;
   - solo un 401 explícito de esa llamada de solo lectura marca la cuenta como revocada (`mp_account_error(...,
     p_expired = true)` y el aviso de R-T2); un error de red o un 5xx no cambia nada. Que un token revocado dé 401 **no
     está documentado** (MP-16): es un supuesto a confirmar en la prueba real. La regla no vale para la renovación:
     `/oauth/token` responde **400**, no 401, con un grant revocado (F2-REVOC-COBERTURA), y ese caso ya lo cubre R-T2;
   - **`mp-connect` no alcanza como detector.** La doc promete Webhooks solo cuando el vendedor autoriza o desautoriza la
     app; el cambio de contraseña del vendedor, la limpieza por fraude y la limpieza de sesión también invalidan los
     tokens y la doc no dice que manden `mp-connect` (F2-REVOC-COBERTURA,
     https://www.mercadopago.com.ar/developers/es/docs/security/oauth/management). Esas invalidaciones se detectan cuando
     falla la renovación o un cobro: el aviso de R-T2 (punto 4) es la red principal y va **antes** que este punto. *(Cambio
     por la verificación del 29/11/2026.)*
   - Lo configura Bruno en «Tus integraciones» de MP: Configuración de Webhooks → tópicos opcionales → «Vinculación de
     aplicaciones». En la misma aplicación conviene revisar dos casillas de Detalles de aplicación: «Permisos de la
     aplicación → acceso offline» activado (viene así por defecto; sin `offline_access` en el `scope` la renovación no
     funciona, MP-4 y MP-4-app) y «Usar el flujo de código de autorización con PKCE» (MP solo exige PKCE si está activada,
     F2-PKCE). Hoy `mp-oauth` no guarda ni revisa `tok.scope`; que la URL de autorización no pida `scope` no es un
     defecto, porque la de la doc tampoco lo lleva.

### 2.2 Etapa 2 · Opción A por integrante: cuentas secundarias (D49, después de F1)

*(Hasta el 4/12/2026 esta etapa era «solo si se aprueba §18.1» y asignaba cuentas por servicio o por empleado con la
prioridad empleado > servicio > principal. D49 la aprobó con otra regla: la cuenta sale del integrante elegido y, con
«Cualquiera», de quién está libre en ese horario. La asignación por servicio sale del diseño.)* Todo es **PROPUESTA**.

**Depende de F1 (D50).** Usa `provider_staff`, `bookings.staff_id`, la agenda por integrante (`staff_slot_starts`,
`staff_slot_fits`) y «Cualquiera» (`staff_candidates`) de `docs/analisis/funcionalidad-empleados.md`. F1 ya deja
reservado `bookings.charge_account_id` (null = la principal) y una sola función de la base que resuelve la cuenta al
reservar, `charge_account_for`, que en F1 devuelve siempre la principal (D50). Esta etapa **suma filas** (las cuentas
secundarias y su vínculo con el integrante) **y el cuerpo del resolvedor**, sin rehacer las tablas ni el flujo de F1.
Para eso F1 tiene que crear `charge_account_for` con la firma de abajo; si la crea con menos parámetros, acá se hace
`drop` + `create` con la regla de §5 (solo cambia la función, no las tablas de F1).

**Piezas:**
- **Principal:** la cuenta del negocio (la de la dueña, Andrea; en F1 la dueña es el titular, `provider_staff.is_default`).
  `mp_accounts.is_primary`, una sola activa por negocio.
- **Secundaria:** la cuenta de MP de **un** integrante (Pablo), un usuario de MP distinto con su propio OAuth. El vínculo
  integrante ↔ cuenta vive en una tabla aparte y cerrada, `mp_assignments` (§5.2), que escriben solo `mp_connect` y las
  RPC del dueño. No va como columna de `provider_staff` ni de `services`: el grant de `services` es de tabla entera
  (`grant insert, update, delete on public.services to authenticated`, `mig/20261001000003_security.sql:82`, y
  `select … to anon, authenticated`, `:81`), y el de `provider_staff` de F1 es de lectura para el dueño; una columna nueva
  la podría leer o escribir quien no corresponde, sin log. El AAD del cifrado no cambia.
- **Cada secundaria se conecta con el OAuth del integrante** (el que autoriza ingresa en MP con sus datos, F2-LOGIN) y
  **queda pendiente hasta que Andrea la confirma en su panel** (`mp_confirm`, con su sesión): sin confirmar no cobra
  (D49). Así, el link de autorización compartido (§18.6) no alcanza para desviar plata.

**La regla de D49, en la base.** `charge_account_for(p_provider, p_service, p_pick, p_staff, p_starts, p_ends,
p_ignore)` (PROPUESTA; interna, sin grant a anon ni authenticated) devuelve el `mp_accounts.id` que cobra:
- `p_pick` = lo que eligió el cliente (un integrante, o null = «Cualquiera»); `p_staff` = el integrante que la base dejó
  en el turno (con «Cualquiera», el candidato que entró, F1-DA-4); `p_ignore` = el turno que se está creando, para no
  contarlo.
- **(a) El cliente eligió a alguien:** si es el titular, la principal; si es un integrante con secundaria, su
  secundaria (Pablo → Pablo). Un integrante sin secundaria conectada y confirmada: §18.2 (abierta).
- **(b) «Cualquiera» y la principal libre en ese horario:** la principal, aunque el turno lo atienda otro (observación de
  D49). «Libre» = `staff_slot_fits` del titular da ese comienzo, sin contar `p_ignore` (sin turno, sin bloqueo, dentro de
  su horario y su secuencia D31). Si un turno ocupado cuenta igual que un bloqueo y si cuenta como libre un titular que
  no hace ese servicio: §18.4.
- **(c) «Cualquiera» y la principal no libre:** entre los integrantes **libres** en ese horario con una secundaria que
  puede cobrar, el que menos turnos tenga ese día (turnos vivos de ese integrante, sin contar `p_ignore`; desempate por
  `provider_staff.sort` y después `id`, PROPUESTA). Pendiente de confirmar con el cliente (§18.4). Si los únicos libres
  no tienen una secundaria que cobre: §18.2. Para que la plata y el
  turno coincidan, este orden tiene que ser el mismo que usa `staff_candidates` para elegir quién atiende (F1-DA-4).
- **(d) Nadie libre:** el horario no se ofrece; ya lo hace F1 (la unión de horarios de «Cualquiera» queda vacía) y, si se
  ocupa en ese instante, `book_slot` da `slot_taken` como hoy.

**Cuándo se decide y qué queda fijo.**
- `book_slot` (o el núcleo de reserva que comparte con la reserva del invitado, IMP I-1) llama a `charge_account_for`
  **en la misma transacción, después de fijar el integrante y antes de calcular el total y devolver el hold**: la
  preferencia se crea después, con esa cuenta (D49: «se fija al reservar, antes de pagar»).
- En esta etapa `book_slot` guarda siempre el id concreto en `bookings.charge_account_id`, también el de la principal.
  null queda solo para los turnos de antes (F1, manuales, holds abiertos al desplegar), que cobran con la principal como
  hoy. Así, si la principal se reemplaza entre la reserva y el pago, el turno no cobra en otra cuenta en silencio.
- **El precio sale de esa cuenta:** `v_mpct := mp_term_pct(coalesce(acct.payout_term, st.payout_term))` entra en
  `charge_parts` y queda en el turno (`mp_fee_pct`, `comision_total.sql:114-120`). La app solo muestra el total que
  devuelve la base (C52; lo que pasa con «Cualquiera» cuando el plazo cambia según el horario: §18.13, X-1).
- **El integrante que atiende y la cuenta que cobra son dos columnas** (`staff_id` y `charge_account_id`). Reasignar el
  turno a otra persona (`booking_reassign` de F1, que «no toca precio, seña ni pago») no mueve la plata.

**Un cobro = una cuenta.** `checkout_open` y `_shared/preferencia.ts` (la usan `mp-create-preference` y `guest-booking`,
F3 §8.3) exigen que todos los turnos tengan la misma `coalesce(charge_account_id, principal)` y que esa cuenta siga
activa y confirmada. Si dejó de poder cobrar entre la reserva y el pago, `account_unavailable` (PROPUESTA): no se abre
la preferencia con otra cuenta y el hold vence como hoy. Una serie va con el mismo integrante (F1-DA-20), pero con
«Cualquiera» la regla puede dar cuentas distintas semana a semana: §18.14 (abierta).

**Sin respaldo silencioso.** Una cuenta que no puede cobrar nunca se reemplaza sola por otra. Qué ve el cliente cuando el
integrante elegido no tiene una cuenta que cobre es §18.2. No se usa `no_slots`, que es lo único que ve un cliente
bloqueado (D45).

**Devoluciones y avisos, como ya estaba.** Las devoluciones salen siempre de la cuenta que cobró (`payments.mp_account_id`,
`refunds.mp_account_id`, `refund_request` toma la del pago, `cobros.sql:270`), aunque el turno lo atienda otro o se haya
reasignado. El webhook sigue ruteando por cobrador: `collector_id === used.mp_user_id` (`pago.ts:42`), la cuenta viaja en
`notification_url` y el aviso del panel se busca por `user_id` (R-W1, §2.1.1). `confirm_payment_core` compara la cuenta
que cobró con `charge_account_id` del turno (`account_mismatch`, §8.2).

**Los dos frenos de D49 (PROPUESTA).** «Turnos pagados a futuro» de una cuenta = turnos `confirmed` con `mp_payment_id`,
`starts_at > now()` y `charge_account_id` = esa cuenta, más los holds con un checkout abierto en esa cuenta
(`mp_checkouts.closed_at is null`), que todavía se pueden pagar. Los cuenta la función interna
`mp_account_paid_future(p_account) returns int`.
- **No se da de baja al integrante:** `staff_set_active(p_staff, false)` (F1) suma `staff_has_paid_bookings` si su
  secundaria tiene turnos pagados a futuro, **aunque los atienda otro** (F1 ya frena con `staff_has_bookings` por los
  turnos que atiende, no por la plata). Para que ningún otro camino lo saltee, el trigger `provider_staff_paid_guard`
  (`before update of active on provider_staff`) hace la misma verificación.
- **No se desconecta ni se reemplaza su Mercado Pago:** `mp_disconnect(p_account)`, `mp_connect` con `p_replace` y
  `mp_unlink_staff(p_staff)` dan `account_has_paid_bookings` (con la lista) si `mp_account_paid_future` > 0 en una
  secundaria. La principal sigue como hoy: al reemplazarla, la vieja pasa a `refunds_only` y lo ya cobrado se confirma y
  se devuelve con ella (§1.5). Va en esas
  RPC y no en un trigger de `mp_accounts.status`, porque el vencimiento y la revocación (`mp_account_error`) y la baja del
  negocio (`provider_teardown`) la tienen que poder pasar a `refunds_only` igual: lo que pasa del lado de MP no se puede
  impedir (§18.11).

**Apagadas hasta el cobro real de prueba (D52).** Con el orden de D52 las secundarias llegan a producción antes del
cobro real de prueba. PROPUESTA: un interruptor global `app_settings.secondary_accounts_on` (default `false`, como
`stamps_on`, C29); apagado, `charge_account_for` devuelve siempre la principal y `mp-oauth` no acepta `target = 'staff'`.
Se prende después del cobro real, o se prueba antes en el proyecto de prueba aparte (§18.15).

**El dueño hace todo lo del dinero:** pide el link, confirma, cambia el plazo, desconecta. Un empleado con login (F1
Etapa 2) no corta ni confirma conexiones; si puede pedir su propio link es §18.6.

---

## 3. Alternativas posibles

| Id | Descripción | Viabilidad según la doc de MP | Viabilidad según el código |
|---|---|---|---|
| **A** | Varias cuentas por profesional, asignadas por servicio o empleado (Masajes→A, Manicuría→B…). **Elegida por el cliente el 4/12/2026 (D49), por integrante y no por servicio (§2.2)** | Sí: un token por vendedor, obtenido por OAuth, y cada preferencia con el token del vendedor elegido (Split 1:1; MP-14, MP-7, https://www.mercadopago.com.ar/developers/es/docs/split-payments/split-1-1/integration-configuration/integrate-marketplace). La doc no habla de varios vendedores atados a un mismo negocio del marketplace: ni lo permite ni lo prohíbe expresamente; es un modelado nuestro. | Hay que cambiar el índice, `activeAccount`, `provider_can_charge`, `my_mp_status`, `my_setup`, `mp_connect`, `mp_disconnect`, `mp_accounts_sync`, `confirm_payment` y `confirm_payment_core`, el plazo por cuenta, `book_slot`, `get_provider`, `checkout_open`, `mp-create-preference`, `mp-oauth` y la pantalla (§8.2). |
| **B** | Una cuenta que cobra por profesional (lo de hoy) | Sí (Split 1:1). | Ya está. Hacen falta los arreglos de §2.1. |
| **C1** | Un pago repartido entre varias cuentas | Solo Split 1:N (MP-13, confirmada, https://www.mercadopago.com.ar/developers/es/docs/checkout-api-orders/resources/split-payments-1-n): es de Checkout API por Orders (`POST /v1/orders`), no de Checkout Pro; en Argentina, solo tarjeta de crédito y débito; autorización por consentimiento entre el vendedor primario y cada secundario (`receiver_id`, no OAuth); hasta 10 secundarios por order; KYC validado; solo para vendedores de cartera asesorada, por acuerdo con el equipo comercial de MP. Con Checkout Pro y Split 1:1, no (F2-SPLIT11-UNO). | Reescribir el checkout, las devoluciones por participante y la conciliación. Descartada sin acuerdo comercial con MP; además obligaría a dejar Checkout Pro por Checkout API (Orders) y a cobrar solo con tarjeta. |
| **C2** | Un "profesional" por persona (8 negocios), cada uno con su cuenta | Sí. | Rompe la vitrina única: slug, reseñas, seguidores y sellos son por negocio. `owner_id unique` (`mig/20261001000001_schema.sql:44`) obliga a 8 usuarios dueños. Con una cuenta de MP compartida dispara R-W1. Descartada. |
| **C3** | B + liquidación interna por empleado | MP no interviene. | Informe en Finanzas sobre `bookings` por empleado (F1), sin tocar cobros. **Recomendada para "cada uno sabe cuánto generó".** *(Recomendación reemplazada por D49; el informe sigue siendo útil.)* |

---

## 4. Ventajas y desventajas

| Criterio | **B reforzada (Etapa 1, primer bloque)** | **A por integrante (Etapa 2, elegida en D49)** | C1 Split 1:N | C2 un negocio por persona | C3 B + liquidación |
|---|---|---|---|---|---|
| Lo permite MP con Checkout Pro | Sí | Sí | No | Sí | Sí |
| Cambio en la base | Chico: 1 tabla nueva y unas 10 funciones retocadas | Grande: 1 tabla nueva, 3 modificadas y unas 15 funciones | Muy grande | Ninguno, pero rompe el modelo | Chico (lectura) |
| Riesgo de que la plata caiga en la cuenta equivocada | Bajo (R-W1 y R-S1 arreglados) | Medio: depende de la asignación, la confirmación y de no tener respaldo | Medio | Alto (R-W1) | Bajo |
| Devoluciones (D08) | Desde la cuenta del negocio, que necesita saldo; MP resta la devolución en proporción del vendedor y de TuTiempo, que devuelve su parte del `marketplace_fee` (MP-12, parcial) | Desde la cuenta de cada integrante (con la parte proporcional de TuTiempo): fallan si no tiene saldo, si revocó la autorización o si un cambio de contraseña le borró las credenciales (F2-REVOCA), y a los 3 días quedan `failed` (`cobros.sql:528-535`) | Por participante, o la order entera en una solicitud (F2-1N-DEVOL) | Por negocio | Igual que B |
| Control del dueño sobre la plata | Total | Parcial: la cuenta asignada es de otra persona, que puede revocar o vaciarla | Parcial | Ninguno | Total |
| Comisión de TuTiempo | `marketplace_fee` por preferencia, sin cambios: va sin `marketplace`, como las guías, aunque la referencia lo exige (MP-11); no se toca sin prueba real | Igual, cuenta por cuenta | Hay que rediseñarla | Igual | Igual |
| Llaves que hay que mantener vivas (180 días por defecto, MP-2; refresh de un solo uso, MP-3) | 1 por negocio | N por negocio | Consentimientos | N | 1 |
| Desconexión o vencimiento | Corta todo el online (como hoy) | Corta solo lo de ese integrante; la desconexión manual se frena con turnos pagados a futuro (D49) | — | — | Igual que B |
| Pantalla y pruebas | Poco | Mucho (Perfil, editor de servicios, perfil público, admin, demo) | Mucho | Poco | Poco |
| Depende de F1 | No | Sí (D49 es por integrante) | No | No | Sí |
| Mantenibilidad | Alta | Media | Baja | Baja | Alta |

*(4/12/2026.)* La tabla compara las opciones como estaban el 29/11/2026, cuando se recomendaba B + C3. El cliente eligió
A por integrante (D49) sabiendo estos costos; B reforzada no se descarta: es el primer bloque (§2.1, §19).

---

## 5. Cambios necesarios en la base de datos

Todo es **PROPUESTA**. Archivos nuevos con fecha posterior a la última migración
(`mig/20261112130000_avisos_solos.sql`), idempotentes, sin borrar datos. Después, `npm run sql:build` y `npm run sql:check`.

**Regla para las funciones que cambian de parámetros.** Agregar un parámetro con `create or replace` crea una segunda
función y deja viva la vieja: PostgREST no sabe cuál llamar (PGRST203) y una llamada sin argumentos da «function is not
unique». Por eso, en la misma migración: `drop function if exists` de la firma vieja, `create or replace` de la nueva y
otra vez sus `revoke … from public, anon, authenticated` y `grant`. Es lo que ya hace el repo con `confirm_payment`
(`cobros.sql:291`). Una prueba cuenta las firmas en `pg_proc` (§15). Volver a correr `TODO_EN_UNO.sql` sigue andando: la
migración vieja vuelve a crear la firma vieja y la nueva la vuelve a borrar.

### 5.1 Etapa 1 · `mig/<fecha>_mp_refuerzo_cuentas.sql`

- **Tabla `mp_account_log`:**
  - `id bigint generated always as identity primary key`;
  - `provider_id bigint references providers(id) on delete set null`;
  - `mp_account_id bigint references mp_accounts(id) on delete set null`;
  - `action text not null check (action in ('connect','reconnect','replace','disconnect','expiring','expired','revoked','refresh_not_saved','purged'))`
    (en la Etapa 2 se agregan `confirm`, `link_staff`, `unlink_staff`, `term`; con D49 ya no hay `assign` por servicio);
  - `actor uuid` (quién lo hizo; null si fue el servidor o el cron);
  - `detail jsonb check (detail is null or (jsonb_typeof(detail) = 'object' and octet_length(detail::text) <= 2000))`
    (mismo patrón que `mp_webhook_events.diag`, `mig/20261111000000_mp_firma.sql:13-15`);
  - `created_at timestamptz not null default now()`; índice `(provider_id, created_at desc)`.
  - `enable row level security`, `revoke all … from public, anon, authenticated`, `grant select, insert … to service_role`
    (H32). Sin políticas: el dueño y el admin la leen por función. **Nunca** guarda llaves.
  - `on delete set null` en las dos claves: la bitácora sobrevive a la fila y no choca con la cascada
    `providers → mp_accounts` (`cobros.sql:21`).
- **`mp_oauth_states`:** `add column if not exists created_by uuid`.
- **`mp_connect`:** `drop function if exists public.mp_connect(bigint, text, text, text, int)` y nueva
  `mp_connect(p_provider, p_mp_user_id, p_access, p_refresh, p_expires_in, p_actor uuid default null)`: advisory lock por
  `mp_user_id`, `account_in_use` (sujeto a §18.3), log (`connect`, `reconnect` o `replace`) y aviso `mp_linked`. Grant
  solo a `service_role`. La llamada posicional de 5 argumentos de las pruebas (`pruebas/e2e_server.js:158`,
  `pruebas/test_db.py:37`) sigue andando por el default.
- **`mp_disconnect()`:** misma firma; log con `actor = auth.uid()`.
- **`mp_account_error`:** misma firma, pasa a `plpgsql`; aviso `mp_reconnect` (R-T2) en un bloque que nunca falla, y log
  `expiring`/`expired`/`revoked`/`refresh_not_saved`.
- **`provider_notices`:** el check de `kind` (vigente en `reservas_al_profesional.sql:18-21`) suma `mp_linked`.
  `mp_reconnect` ya está.
- **Email de `mp_linked`: tres piezas, en la misma migración.** El aviso nace dentro de `mp_connect` y el trigger
  `provider_notices_email` corre en esa transacción (§2.1.7). Si falta una pieza, pasa una de dos: el email no sale
  (hoy `provider_notices_email` ignora todo kind que no sea `suspended`, `reactivated`, `new_booking` o `client_cancel`,
  `reservas_al_profesional.sql:82`) o la conexión se corta:
  - **`email_outbox_kind_check`:** la versión vigente (`reservas_al_profesional.sql:22-24`; `supabase/TODO_EN_UNO.sql:11880-11882`)
    solo admite `conf, r24, r2, rev, bday, cancel, account, new_booking, client_cancel`. Se vuelve a crear con
    `drop constraint if exists` + `add constraint` sumando `mp_linked` (mismo patrón que esas líneas; idempotente). Si se extiende
    `provider_notices_email` sin esto, su insert falla, `mp_connect` se deshace y `mp-oauth` lo devuelve como `mp_error=error`
    (`mp-oauth/index.ts:79`): **ninguna cuenta se podría conectar**.
  - **`provider_notices_email`:** suma `mp_linked` y lo encola con `kind = 'mp_linked'` (como `account`: `notice_id`,
    dueño, vence a los 3 días, `reservas_al_profesional.sql:92-94`).
  - **`emails_due`:** asunto propio («Se conectó una cuenta de Mercado Pago a tu negocio») y regla de `stale` (negocio
    borrado). No es opcional: `email_optional` (`mig/20261026033854_emails.sql:73-74`) no lo incluye, y no se suma.
  - **No se mapea a `account`.** Pasaría el check, pero `emails_due` le pondría el asunto de la reactivación («Tu cuenta de
    TuTiempo está activa de nuevo», `reservas_al_profesional.sql:141`) y la regla `stale` de `account` (`:132`) está
    pensada para la suspensión: igual habría que tocar `emails_due`, y queda más confuso.
- **Push de `mp_linked`: se queda con el tipo `cobros`.** `provider_notices_push` ya manda todo kind sin caso propio como
  `cobros` (`reservas_al_profesional.sql:64-67`), y `cobros` está en `push_outbox_kind_check` (vigente en
  `avisos_solos.sql:86-89`). El texto se elige en `push_due` mirando el kind del aviso de origen, como ya se hace para
  `mp_connect` (`avisos_solos.sql:261-263`). Así **no se toca `push_outbox_kind_check`**, que además quedó `not valid`
  (AUD B-16). Si se prefiriera un tipo de push propio (`mp_linked`), hay que sumarlo a `push_outbox_kind_check` en la
  misma migración, o el insert en `push_outbox` que hace `push_enqueue` falla dentro de `mp_connect` igual que el del email.
- **`push_due`** (vigente en `avisos_solos.sql`): texto propio para el `mp_reconnect` previo al vencimiento y, dentro de
  `cobros`, para el aviso de origen `mp_linked` (título «Se conectó una cuenta de Mercado Pago», va a `/panel/perfil`).
- **`my_mp_status`:** agrega `lost` y `expiring_at`. No devuelve llaves ni montos de otros.
- **`admin_review`** (vigente en `mp_ipn.sql`): `accounts` incluye las `refunds_only` con `last_error` de los últimos 30
  días; sección nueva `shared_accounts` con los `mp_user_id` activos en más de un negocio.
- **`purge_mp_accounts`:** agrega `and not exists (select 1 from mp_checkouts c where c.mp_account_id = a.id and c.closed_at is null)`
  y escribe el log `purged`.
- **`payment_review`:** misma firma; guarda `mp_account_id` buscado por el cobrador (R-V1).
- **`confirm_payment_core`:** misma firma; cambio de negocio por cuenta compartida (R-W1) y motivo `shared_account`.
- **Datos existentes:** nada se mueve. Los duplicados se listan para el admin y no se tocan.

### 5.2 Etapa 2 (A) · `mig/<fecha>_mp_varias_cuentas.sql`, después de F1 (D49, D52)

*(Antes decía «solo si se aprueba»; D49 la aprobó. Va después de la migración de F1, que ya crea `provider_staff` y
`bookings.charge_account_id`.)*

- **`mp_accounts`:**
  - `label text check (label is null or (char_length(label) between 1 and 40 and label !~ '[<>[:cntrl:]]'))`;
  - `payout_term text check (payout_term is null or payout_term in ('instant','d10','d18','d35'))`: null = el de
    `provider_settings.payout_term` (la principal lo sigue tomando de ahí, como hoy, así el selector actual y el upsert de
    `mapeo.js:81` no cambian);
  - `is_primary boolean not null default false`;
  - `confirmed_at timestamptz` (las secundarias cobran solo confirmadas por el dueño, D49).
  - Datos: `update mp_accounts set is_primary = true, confirmed_at = coalesce(confirmed_at, connected_at) where status = 'active'`
    (hoy hay como mucho una activa por negocio, `cobros.sql:36`).
  - Índices, en la misma migración y en este orden: `create unique index if not exists mp_accounts_one_primary on
    mp_accounts (provider_id) where status = 'active' and is_primary`; después `drop index if exists mp_accounts_one_active`.
    No hace falta un trigger de transición: la misma migración reemplaza `mp_connect`.
- **Tabla `mp_assignments`** (vínculo integrante ↔ secundaria; ya no hay asignación por servicio, D49):
  - `id bigint identity pk`, `provider_id bigint not null references providers(id) on delete cascade`,
    `staff_id bigint not null unique`, `foreign key (staff_id, provider_id) references provider_staff(id, provider_id)`
    (la misma FK compuesta que usa F1), `mp_account_id bigint not null unique references mp_accounts(id)`, `created_at`,
    `created_by uuid`. Una secundaria por integrante y una cuenta para un solo integrante.
  - trigger `mp_assignment_check`: la cuenta es del mismo negocio, no es la principal y no está purgada; el integrante no
    es el titular (el titular cobra con la principal) (`bad_account`). La confirmación no se exige acá: el vínculo nace al
    conectar, antes de que Andrea confirme; la que exige `confirmed_at` es `mp_account_can_charge`.
  - RLS habilitada, `revoke all … from public, anon, authenticated`, grants a `service_role`; sin políticas. La escriben
    `mp_connect` y `mp_unlink_staff`, y la leen `charge_account_for` y `my_mp_status`.
- **`bookings.charge_account_id`:** **ya la crea F1 (D50)**, `bigint references mp_accounts(id)`, null = la principal.
  Esta migración no le cambia la forma: desde acá `book_slot` escribe el id concreto (§2.2). La escribe solo `book_slot`
  (`security definer`): el insert de authenticated en `bookings` es por columnas (`security.sql:133-134`) y no la incluye;
  no hay grant de update. La lectura de `bookings` es de tabla entera (`security.sql:128`): el cliente vería un id interno
  opaco, nunca el `mp_user_id` ni datos de la cuenta (§18.12).
- **`mp_oauth_states`:** `target text not null default 'primary' check (target in ('primary','staff'))`, `staff_id bigint`
  (obligatorio con `staff`), `label text`, `replace_account bigint`.
- **`app_settings.secondary_accounts_on boolean not null default false`** (interruptor de D52, §2.2).
- **Índice:** `bookings (charge_account_id, starts_at) where status in ('hold','confirmed')`, para
  `mp_account_paid_future` y para `mp_disconnect` por cuenta.
- **Trigger `provider_staff_paid_guard`** (`before update of active on provider_staff`, cuando pasa a `false`):
  `staff_has_paid_bookings` si la secundaria del integrante tiene turnos pagados a futuro (§2.2).
- **Holds abiertos al desplegar:** quedan con `charge_account_id` null y cobran con la principal, que es la misma cuenta que
  los habría cobrado antes de la migración.

---

## 6. Nuevas entidades y relaciones (PROPUESTA)

- **Etapa 1:** `mp_account_log`, n:1 con `providers` y n:1 con `mp_accounts` (las dos opcionales, `set null`).
- **Etapa 2:**
  - `mp_assignments`: 1:1 con `mp_accounts` (la secundaria) y 1:1 con `provider_staff` (el integrante). Ya no tiene
    `service_id`: D49 no asigna cuentas por servicio;
  - `bookings` n:1 `mp_accounts` (por `charge_account_id`, que crea F1), aparte de `bookings` n:1 `provider_staff` (por
    `staff_id`): quien atiende y la cuenta que cobra pueden ser de personas distintas (observación de D49).
  - Cómo se resuelve la cuenta: la regla de D49 en `charge_account_for` (§2.2). *(Reemplaza la prioridad empleado >
    servicio > principal que se proponía antes, §18.4.)*

## 7. Entidades existentes que se modifican

| Tabla | Etapa 1 | Etapa 2 |
|---|---|---|
| `mp_accounts` | Sin columnas nuevas | `label`, `payout_term`, `is_primary`, `confirmed_at`; `mp_accounts_one_primary` en lugar de `mp_accounts_one_active` |
| `mp_oauth_states` | `created_by` | `target` (`primary`/`staff`), `staff_id`, `label`, `replace_account` |
| `bookings` | — | Ninguna columna nueva: `charge_account_id` la crea F1 (D50); acá `book_slot` empieza a escribir el id concreto |
| `payments` | `mp_account_id` también en revisión, por cobrador (`payment_review`) | — |
| `provider_notices` | kind `mp_linked`; `mp_reconnect` con ref por llave | Igual (texto con el nombre de la cuenta) |
| `provider_settings.payout_term` | Igual | Plazo de la principal y de las cuentas sin plazo propio |
| `provider_private.mp_connected/mp_user_id` | Igual | `mp_accounts_sync` refleja la **principal** |
| `services` | — | Sin cambios (D49 no asigna cuentas por servicio) |
| `provider_staff` (F1) | — | Sin columnas nuevas; trigger `provider_staff_paid_guard` (no se da de baja con turnos pagados a futuro en su cuenta) |
| `app_settings` | — | `secondary_accounts_on` (default `false`, D52) |

## 8. Funciones SQL (RPC) y Edge Functions (equivalente a "servicios")

### 8.1 Etapa 1 (PROPUESTA)

| Pieza | Cambio |
|---|---|
| `mp_connect` | Firma nueva con `p_actor` (borrar la vieja); advisory lock; `account_in_use`; log; aviso `mp_linked` |
| `mp_disconnect()` | Log |
| `mp_account_error` | `plpgsql`; aviso `mp_reconnect` desde el primer fallo, ref por llave; log |
| `my_mp_status` | `lost`, `expiring_at` |
| `admin_review` | Cuentas caídas de los últimos 30 días; `shared_accounts` |
| `purge_mp_accounts` | `mp_checkouts` abiertos; log |
| `payment_review` | `mp_account_id` por `collector_id` |
| `confirm_payment_core` | Cambio de negocio por cuenta compartida; `shared_account` |
| `provider_notices_email`, `emails_due`, `email_outbox_kind_check` | Email `mp_linked` con kind propio en el check (si no, `mp_connect` falla, §5.1) |
| `push_due` (y `provider_notices_push` sin cambios: `mp_linked` sale como `cobros`) | Textos de `mp_linked` y del `mp_reconnect` previo; `push_outbox_kind_check` no cambia |
| `mp-oauth` | `created_by` en el state; `p_actor`; motivo `cuenta_en_uso` en la vuelta |
| `mp-webhook` | Todas las filas de `accountsByMpUser`; `mp_webhook_ok` por cada negocio; tópico `mp-connect` (§2.1.9, después de la prueba) |
| `_shared/util.ts` `accountToken` | Revisar `mp_account_refreshed` (R-T1) |
| `_shared/pago.ts` | Parser que acepta `,` y `-` (solo si se hace R-X1) |
| `mp-create-preference` | Idempotencia con la cuenta (R-C1, hoy en `index.ts:73`); separador (opcional). Si para entonces ya se hizo el refactor de F3 (F3 §8.3, PROPUESTA), el cambio va en `_shared/preferencia.ts` |
| `mp-reconcile` | Seguir con las otras cuentas si no encontró el pago (R-Q1) |
| `mp-refunds` | Orden y filtro de las llaves por vencer (R-T3) |

### 8.2 Etapa 2 (PROPUESTA)

Todas las subconsultas `select … from mp_accounts where provider_id = pid and status = 'active'` que esperan una fila dan
error con dos activas. Se agregan `and is_primary` en todas:

- `mp_accounts_sync` (`cobros.sql:60-61`): sin el cambio, el trigger falla y `mp_connect` no conecta;
- `my_mp_status` (`cobros.sql:581-582`);
- `confirm_payment_core` (`cuenta_suspendida.sql:415`) y el manejador de errores de `confirm_payment`
  (`cobros_revision.sql:61`): fallan cuando `p_account` viene null (el `coalesce` solo evalúa la subconsulta en ese caso),
  y en el manejador eso rompería el camino que «nunca falla» y el webhook respondería 500;
- `provider_can_charge` (`cobros.sql:70-74`) y, con ella, `my_setup` (`cuenta_suspendida.sql:351`), `get_provider`,
  `next_free_slot` y los `already_connected` del admin (`mig/20261102220000_admin_mp.sql:23`,
  `mig/20261103050000_admin_avisos.sql:60`);
- `activeAccount` en `_shared/util.ts:210-213` (`maybeSingle` daría error).

| Pieza | Cambio |
|---|---|
| `charge_account_for(p_provider bigint, p_service bigint, p_pick bigint, p_staff bigint, p_starts timestamptz, p_ends timestamptz, p_ignore bigint default null) returns bigint` | **La crea F1 (D50)** devolviendo siempre la principal; acá cambia solo el cuerpo (si F1 la creó con otra firma, `drop` + `create`, §5). Interna (sin grant a anon ni authenticated). La regla de D49 (§2.2): (a) integrante elegido → su cuenta; (b) «Cualquiera» y el titular libre (`staff_slot_fits`, sin `p_ignore`) → principal; (c) si no, el integrante libre con secundaria que puede cobrar y menos turnos ese día (pendiente, §18.4). Con `secondary_accounts_on` apagado, la principal. Nunca devuelve otra cuenta «de respaldo»: si no hay una que cobre, null y `book_slot` decide según §18.2 |
| `mp_account_can_charge(p_account bigint)` | Nueva, interna; la condición de `provider_can_charge` por cuenta, más `confirmed_at is not null` |
| `book_slot` (o el núcleo de reserva, IMP I-1) | Después de fijar el integrante (con «Cualquiera», el candidato que entró) y antes de calcular el total: `acct := charge_account_for(...)`; `v_mpct := mp_term_pct(coalesce(acct.payout_term, st.payout_term))`; `provider_mp_not_connected` si no hay cuenta que cobre (§18.2); guarda el id concreto en `charge_account_id`, también el de la principal |
| `get_provider` | Por integrante (IMP I-5): `staff[].services[] = {id, can_charge, mp_pct}` con la cuenta de cada integrante, para mostrar. Con «Cualquiera» la cuenta depende del horario: §18.13 (X-1) |
| `checkout_open` | Todos los turnos con la misma cuenta (`coalesce(charge_account_id, principal)`) y que sea `p_account`; si no, `bad_checkout`. Si esa cuenta dejó de poder cobrar, `account_unavailable` (sin otra cuenta). Deja de guardar null en silencio (`avisos_mp.sql:88`). |
| `confirm_payment_core` | Compara la comisión con el plazo de `acct` y no con el del negocio (`cuenta_suspendida.sql:432`). Si `acct` no es la cuenta del turno, motivo `account_mismatch` y confirma igual (la plata está en una cuenta del mismo negocio). |
| `mp_connect` | Otra vez firma nueva (borrar la de la Etapa 1): `p_target`, `p_staff`, `p_label`, `p_replace`. Solo `primary` pasa la principal anterior a `refunds_only`; `staff` agrega la secundaria sin confirmar y crea su fila en `mp_assignments`. Reemplazar una secundaria con turnos pagados a futuro: `account_has_paid_bookings` (D49) |
| `mp_confirm(p_account bigint)` | Nueva; `my_provider()` (el dueño, con su sesión); pone `confirmed_at`; log. Desde ahí la secundaria cobra (D49) |
| `mp_disconnect(p_account bigint default null)` | Borrar la firma sin parámetros. null = todas (como hoy). Una cuenta: `refunds_only` y vence sus holds sin preferencia. No se desconecta la principal si quedan secundarias activas (`primary_required`). Con turnos pagados a futuro en esa secundaria (o en alguna secundaria, con null): `account_has_paid_bookings`, con la lista (D49) |
| `mp_unlink_staff(p_staff bigint)` | Nueva; `my_provider()`; quita el vínculo del integrante con su secundaria y la pasa a `refunds_only`; `account_has_paid_bookings` si tiene turnos pagados a futuro; log. *(Reemplaza a `mp_assign(p_service, p_account)`: ya no hay asignación por servicio.)* |
| `mp_account_paid_future(p_account bigint) returns int` | Nueva, interna: turnos `confirmed` con `mp_payment_id` y `starts_at > now()` con esa `charge_account_id`, más holds con checkout abierto en esa cuenta (§2.2) |
| `staff_set_active(p_staff, p_active)` (F1) | Desactivar suma `staff_has_paid_bookings` si su secundaria tiene turnos pagados a futuro, aunque los atienda otro; el trigger `provider_staff_paid_guard` repite la verificación (D49) |
| `mp_account_term(p_account bigint, p_term text)` | Nueva; `my_provider()`; plazo de una secundaria (`mp_accounts` está cerrada para authenticated). La principal sigue con el selector de hoy. Quién elige el plazo de una secundaria: §18.7 |
| `my_mp_status` | `accounts: [{id, mp_user_id, label, status, payout_term, is_primary, confirmed, expired, staff_id, staff_name, future_paid, paying_now}]` |
| `mp-oauth` | POST recibe `{target, staff, label, replace}` validados (`staff` tiene que ser un integrante activo del negocio, no el titular) y los guarda en el state; GET los pasa a `mp_connect`. Con `secondary_accounts_on` apagado, no acepta `target = 'staff'` |
| `_shared/preferencia.ts` (PROPUESTA de F3 §8.3; la usan `mp-create-preference` y `guest-booking`) | En lugar de `activeAccount(db, pid)` (hoy `mp-create-preference/index.ts:35`), la cuenta de los turnos (`charge_account_id` o la principal); misma en todos, activa y confirmada (si no, `account_unavailable`). No elige cuenta: usa la que fijó la base. Es el único lugar de la regla en las Edge Functions (IMP I-13) |
| `mp-refunds` | Más llaves que renovar: el paginado de R-T3 |
| `mp-webhook`, `mp-reconcile` | Sin cambios de fondo: ya trabajan por cuenta |

## 9. "Controladores" afectados

En TuTiempo no hay controladores. Cumplen ese papel las RPC y Edge Functions de §8. Las de entrada pública son:

- `mp-oauth`: POST con sesión del dueño; GET que es la vuelta de MP.
- `mp-create-preference`: con sesión del cliente y `client_id === user.id` (`mp-create-preference/index.ts:11-22`). **Sigue
  exigiendo sesión con F3**: el invitado entra por la Edge Function nueva `guest-booking` (PROPUESTA de F3 §8.3), y las dos
  abren la preferencia con el mismo `_shared/preferencia.ts` (IMP I-13).
- `mp-webhook` y `mp-reconcile`: sin sesión, por firma o por token.

`mp-refunds` es cron (`CRON_SECRET`).

---

## 10. Pantallas y acciones del frontend

### 10.1 Etapa 1
- `src/views/prestador/perfil.js:167-191`: «Venció la conexión» con `st.lost` y «La conexión vence el …» con
  `st.expiring_at`; texto `cuenta_en_uso` en `MP_BACK` (`:149-156`). El motivo llega por la redirección de `mp-oauth`, así
  que no hace falta una clave en `src/lib/errores.js`.
- Campanita (`src/ui/campanita.js`): los avisos `mp_reconnect` y `mp_linked` llevan a Perfil.
- `src/views/admin/revisar.js`: cuentas caídas, `shared_accounts` y el motivo `shared_account` en la lista de motivos
  de pago (`PAYMENT_WHY`, `src/views/admin/revisar.js:47-60`).
- Demo (`src/demo/`): sembrar `S.mpSt` (hoy no existe en la demo) con un ejemplo de cuenta por vencer y otra vencida, para
  que las vean `crawl` y `ancho`. La paridad: las acciones de `prestador-perfil.js` actualizan `S.mpSt` también en la demo.

### 10.2 Etapa 2
- **Perfil → Cobros** pasa a ser una lista: la principal y una fila por integrante con secundaria (nombre del integrante,
  «Cuenta n°», plazo con `termPicker` por cuenta, `src/views/prestador/plazo.js`, estado, «Confirmar», Desconectar por
  cuenta con sus turnos afectados). Si tiene turnos pagados a futuro, Desconectar explica por qué no se puede (D49).
- Equipo (pantalla de F1): por integrante, «Conectar su Mercado Pago» (pide el link con `target = 'staff'`) y el estado de
  su cuenta. *(Reemplaza el selector «Cobra en» por servicio del editor de servicios, que ya no va: D49 no asigna por
  servicio.)* Dar de baja a un integrante con turnos pagados a futuro en su cuenta muestra `staff_has_paid_bookings` con
  la lista.
- `src/api/live/m-perfil.js`: `mpConnect({target,staff,label,replace})`, `mpConfirm(id)`, `mpDisconnect(id)`,
  `mpUnlinkStaff(staffId)`, `mpTerm(id, term)`. En la demo, el mismo comportamiento detrás de `if (!LIVE)` con datos sembrados.
- Todo esto se ve solo con `secondary_accounts_on` prendido (D52).
- `src/main.js:229-233`: la vuelta `?mp_connected=1` lleva a Perfil → Cobros con la cuenta nueva para confirmar.
- Turnero y perfil público: `rewardOnly`/`bookable` (`src/ui/picker.js:35-36`) por (servicio, integrante); `mpPctOf`
  (`src/lib/dinero.js:27`) y `chargeFor` (`src/lib/cobro.js`) con el % de la cuenta del integrante que manda
  `get_provider`; con «Cualquiera», según X-1 (§18.13). La base sigue calculando; `refreshPrices` (C52) frena si cambió y
  la confirmación muestra el total que devolvió `book_slot`.
- Cabecera del panel (`src/views/prestador/panel.js:33`): aviso cuando la cuenta de un integrante no puede cobrar (sin
  confirmar, vencida o revocada), con el texto que salga de §18.2.
- Admin (`src/api/live/admin.js:88`, `src/views/admin/prestadores.js`): cantidad de cuentas y de cuentas con error.

## 11. Qué ve cada uno

| Quién | Etapa 1 | Etapa 2 |
|---|---|---|
| **Cliente** | Nada nuevo | Nada sobre cuentas: ve el integrante y el total, nunca a qué cuenta va la seña. Si el integrante elegido no tiene una cuenta que cobre, lo que ve depende de §18.2; nunca se le dice por qué. |
| **Profesional (dueño)** | Campanita, push y email cuando se conecta una cuenta; campanita y push cuando la conexión no se puede renovar y cuando vence; Perfil lo dice | Lista de cuentas (principal y una por integrante), confirmación de cada secundaria, plazo por cuenta, desconexión por cuenta con los turnos afectados; los frenos de D49 al desconectar y al dar de baja |
| **Empleado (F1)** | Nada | Nada de Mercado Pago, salvo lo que se decida en §18.6 |
| **Admin** | Cuentas caídas, `mp_user_id` compartidos y `shared_account` en «Para revisar» | Cuentas por profesional; `account_mismatch` en «Para revisar» |

## 12. Permisos (RLS, grants, roles)

- `mp_accounts`, `mp_oauth_states`, `mp_account_log` y `mp_assignments`: RLS habilitada, **sin políticas**,
  `revoke all … from public, anon, authenticated`, grants solo a `service_role` (como `cobros.sql:38-40`). Las llaves
  nunca llegan al navegador.
- Todas las funciones nuevas o con firma nueva: `security definer set search_path = public`,
  `revoke execute … from public, anon, authenticated` (como `cobros.sql:934-943`; los privilegios por defecto dan execute
  a anon, `pruebas/supabase_emulation.sql:17`) y después el grant explícito:
  - `my_mp_status`, `mp_disconnect`, `mp_confirm`, `mp_unlink_staff`, `mp_account_term` → authenticated, con `my_provider()` adentro;
  - `mp_connect` → solo `service_role`;
  - `charge_account_for`, `mp_account_can_charge`, `mp_account_paid_future` → ninguno (las usan otras funciones `security definer`).
- **No se amplía `my_provider()` ni `owns_provider()`** (`mig/20261001000002_triggers.sql:12-20`). Conectar, confirmar,
  desconectar y desvincular son del dueño; si F1 crea miembros, no se delegan sin una decisión explícita.
- `mp-oauth` sigue buscando por `owner_id` (`mp-oauth/index.ts:23`).
- `bookings.charge_account_id` no entra en el insert por columnas de authenticated (`security.sql:133-134`).

## 13. Validaciones

**Base:**
- `label` de 1 a 40 caracteres, sin `<>` ni caracteres de control; `payout_term` en la lista;
- vínculo integrante ↔ secundaria del mismo negocio, una por integrante, nunca la principal ni el titular (`mp_assignment_check`);
- frenos de D49: `account_has_paid_bookings` (desconectar, reemplazar, desvincular) y `staff_has_paid_bookings` (dar de baja; también el trigger `provider_staff_paid_guard`);
- `checkout_open` y la preferencia con una cuenta que dejó de cobrar: `account_unavailable`;
- una sola principal activa (índice);
- `account_in_use` (con advisory lock); `primary_required`;
- `checkout_open` con una sola cuenta;
- `mp_connect` sigue rechazando `not_found`, `bad_token` y `bad_account` (`cobros.sql:546-548`).

**Edge Functions:**
- H12 en `mp-oauth`, para la principal y para las secundarias (`:64-70`);
- `target ∈ {primary, staff}`; con `staff`, un integrante activo del negocio que no sea el titular; `replace` tiene que ser una cuenta de ese negocio;
- formato del `user_id` (`^\d{1,20}$`, `util.ts:228`);
- `collector_id === used.mp_user_id` sin excepciones (`pago.ts:42`);
- `mp-connect`: solo un 401 explícito de la llamada de solo lectura cambia el estado de una cuenta (que un token revocado
  dé 401 no está documentado, MP-16: supuesto a confirmar en la prueba real; la renovación responde 400, y eso lo maneja R-T2).

**App:** solo para la experiencia (largo del nombre, confirmar antes de desconectar). La base decide.

## 14. Seguridad

- **Llaves:** AES-256-GCM con AAD (`provider_id`, `mp_user_id`, campo) (`util.ts:261-275`). La asignación vive fuera de
  `mp_accounts`, así que no hay que volver a cifrar. `mp_accounts_encrypted` sigue rechazando texto plano.
- **Aislamiento entre negocios:** sin cambios en RLS; `my_mp_status` solo del propio negocio. Con R-W1 arreglado, un pago
  de una cuenta compartida termina en el negocio de sus turnos.
- **Que la plata no vaya a la cuenta equivocada:** la cuenta se elige en la base y queda fija en el turno; sin respaldo
  silencioso; `collector_id` contra la cuenta consultada; `account_mismatch` a revisión.
- **Cambios no autorizados (R-S1).** Hoy el link de autorización no está atado al navegador ni a la sesión: quien lo abra
  dentro de los 15 minutos y autorice **su** cuenta de MP reemplaza la cuenta que cobra (`mp-oauth/index.ts:48-80`,
  `cobros.sql:549-550`). Lo mismo con una sesión robada. **No es cierto que un link filtrado no desvíe plata.** Mitigación:
  - Etapa 1: bitácora con quién pidió el link, y aviso por email y en la campanita en cada alta o reemplazo;
  - Etapa 2: las secundarias quedan pendientes hasta que el dueño las confirma (D49);
  - lo que falta decidir (confirmar también la principal, sesión reciente): §18.10.
- **Información financiera:** `my_mp_status` no devuelve montos de otros; la bitácora no guarda llaves; los avisos push
  siguen genéricos (D27).
- **Revocación:** `mp-connect` cubre la desvinculación (con una comprobación de solo lectura, §2.1.9); las demás
  invalidaciones documentadas (cambio de contraseña del vendedor, limpieza por fraude, limpieza de sesión) no mandan ese
  aviso según la doc, y se detectan cuando falla la renovación o un cobro (R-T2) (F2-REVOC-COBERTURA, parcial,
  https://www.mercadopago.com.ar/developers/es/docs/security/oauth/management, consultada el 29/11/2026). «Desconectar»
  sigue siendo local y la llave se purga después: la doc de OAuth no documenta revocación por el integrador (MP-6,
  confirmada, https://www.mercadopago.com.ar/developers/es/docs/security/oauth/apis-map); del lado de MP solo revoca el
  vendedor, o se elimina la aplicación, que corta a todos.
- **Replay de avisos:** `?provider` y `?account` no van firmados. Con R-W1 resuelto en la base, un replay no cambia a qué
  negocio va el pago: manda el `external_reference` que devuelve la API de MP.

## 15. Pruebas automatizadas

**`pruebas/test_cobros.py`:**
- Etapa 1:
  - misma cuenta en dos negocios y aviso sin `?provider`, atribuido al negocio equivocado: el pago se confirma en el negocio
    de los turnos, con `shared_account`, y no se pide ninguna devolución; con el hold ya vencido y el horario libre,
    también se confirma;
  - `account_in_use`; dos conexiones de la misma cuenta desde dos conexiones de Postgres: una sola pasa;
  - `mp_account_error` sin vencer → aviso `mp_reconnect` una vez y `expiring_at`; al vencer → otro aviso y `lost`;
    reconectar la misma cuenta y que vuelva a vencer → aviso nuevo (otra `ref`);
  - un error dentro del aviso no frena `mp_account_error`;
  - la purga no borra con un checkout abierto;
  - `payment_review` con `wrong_collector`: `mp_account_id` solo si el cobrador es una cuenta del negocio;
  - el log en conectar (con `p_actor`), reemplazar, desconectar, vencer y purgar; aviso `mp_linked`;
  - **`mp_connect` con el aviso `mp_linked` no falla:** conecta, deja una fila en `email_outbox` con `kind = 'mp_linked'` y
    una en `push_outbox` con `kind = 'cobros'` (prueba que `email_outbox_kind_check` y `push_outbox_kind_check` los admiten:
    si falta el kind en un check, el insert del trigger deshace la conexión); y un control que lea las definiciones
    vigentes (`pg_get_constraintdef`) de los dos checks y verifique que están los kinds que encolan `provider_notices_email`
    y `provider_notices_push`;
  - **firmas:** `select count(*) from pg_proc where proname in ('mp_connect','mp_disconnect','payment_review',…)` da una por nombre;
  - la migración se puede correr dos veces (patrón de `:958-975`).
- Etapa 2:
  - dos cuentas activas, una principal: `mp_connect`, `my_mp_status`, `mp_accounts_sync`, `confirm_payment` con
    `p_account` null y su manejador de errores no fallan;
  - una secundaria sin confirmar no cobra; confirmada por el dueño, cobra (`payments.mp_account_id`, `mp_checkouts.mp_account_id`);
  - **la regla de D49**, con Andrea (titular, principal) y Pablo (secundaria): turno con Pablo → Pablo; con Andrea → Andrea;
    «Cualquiera» con Andrea libre → Andrea, **también cuando el turno lo atiende Pablo** (`staff_id` ≠ dueño de
    `charge_account_id`); Andrea con el horario bloqueado y Pablo libre → Pablo; los dos bloqueados → el horario no está
    en la unión y `book_slot` da `slot_taken`; con dos secundarias libres → la de menos turnos ese día (según lo que se
    confirme en §18.4); el turno que se está creando no cuenta (`p_ignore`);
  - la cuenta queda en `charge_account_id` antes de `checkout_open` y no cambia si después cambia la agenda o se reasigna
    el turno (`booking_reassign`);
  - el total usa el plazo de la cuenta que cobra (`mp_fee_pct` del turno) y `mp_term_mismatch` compara con ese plazo;
  - con `secondary_accounts_on` apagado, todo cobra con la principal y `mp-oauth` rechaza `target = 'staff'`;
  - checkout mezclado → `bad_checkout`; cuenta que dejó de cobrar entre la reserva y el pago → `account_unavailable`, sin
    otra cuenta; hold de antes de la migración (`charge_account_id` null) cobra con la principal;
  - **frenos de D49:** `mp_disconnect`, `mp_connect` con `p_replace` y `mp_unlink_staff` con un turno pagado a futuro (y con
    un hold con checkout abierto) → `account_has_paid_bookings`; `staff_set_active(false)` y un `update` directo de
    `provider_staff.active` con turnos pagados a futuro en su cuenta atendidos por otro → `staff_has_paid_bookings`; sin
    turnos pagados a futuro, pasan; el vencimiento (`mp_account_error`) y `provider_teardown` pasan igual;
  - desconectar B sin turnos pagados vence solo sus holds sin preferencia y deja A cobrando; `primary_required`;
  - integrante elegido sin una cuenta que cobre → lo que se decida en §18.2, nunca otra cuenta en silencio;
  - devolución de un pago de B con la llave de B después de que su cuenta pasó a `refunds_only` (por vencimiento o
    revocación);
  - `account_mismatch`; el `wrong_collector` de siempre;
  - `services` no tiene ninguna columna de cuenta y `mp_assignments` no se puede leer ni escribir con sesión.

**`pruebas/funciones/funciones.ts`** (con `mp_falso.ts` ampliado: dos `user_id`, una llave revocada que responde 401 en la
llamada de solo lectura, que es un supuesto (MP-16), y 400 en `/oauth/token`, como dice la referencia (F2-REVOC-COBERTURA),
una escritura de la renovación que falla):
- R-W1 de punta a punta, con una de las filas con llave muerta;
- `mp-connect` de desvinculación con 401 → `refunds_only` y aviso; con 5xx o error de red → nada; aviso anterior a
  `connected_at` → nada; nunca llama a `/oauth/token`;
- R-T1 (falla de escritura → `last_error`); R-T3 (orden y filtro); R-Q1; idempotencia con la cuenta;
- OAuth con `created_by` y con `cuenta_en_uso`; OAuth `staff` (Etapa 2): con un integrante de otro negocio o el titular, rechazo; con el interruptor apagado, rechazo;
- preferencia con la cuenta de `charge_account_id` (una secundaria) y `marketplace_fee`; `account_unavailable` sin otra cuenta.

**`pruebas/funciones/avisos.ts`:** push, campanita y email de `mp_linked`, y push del `mp_reconnect` previo y del vencido,
desde la acción real.

**`pruebas/test_emails.py`:** el email de `mp_linked` (cola con `kind = 'mp_linked'` aceptado por `email_outbox_kind_check`,
asunto propio en `emails_due`, reintento, `stale` con el negocio borrado, y que no lo apague el interruptor de los opcionales).

**`pruebas/test_db.py`:** anon y authenticated no ejecutan `mp_connect` ni las funciones internas; `mp_account_log` y
`mp_assignments` cerradas.

**`pruebas/test_mudanza.py`:** una base vieja migrada no cambia nada en la Etapa 1 y deja `is_primary` y `confirmed_at` en la
cuenta activa en la Etapa 2.

**`pruebas/e2e.js` y `e2e_server.js`:** el simulador de `mp-oauth` (`e2e_server.js:158`) acepta `target`; Perfil con cuenta
por vencer y vencida; «Para revisar» (`e2e.js:1464`); en la Etapa 2, lista de cuentas, conectar la de un integrante,
confirmar, desconectar una y el freno con turnos pagados (`e2e.js:1611`); reservar con un integrante, con «Cualquiera» y la
principal libre, y con la principal bloqueada.

**Frontend:** `crawl`, `ancho` y `audit_clicks` con los datos de demo nuevos; `comparar.mjs` con las diferencias a propósito;
`unidad.mjs`: `chargeFor` con el % de otra cuenta (Etapa 2).

**Prueba real contra MP (manual; es el «cobro real de prueba» de D52 y va antes de prender las secundarias, §19):**
`marketplace_fee` con dos vendedores (MP-7) y sin `marketplace` (MP-11); un evento real
de `mp-connect` para confirmar el formato ya documentado (MP-5-formato) y qué código da la llamada de solo lectura con una
llave revocada (MP-16, sin fuente); reconectar la misma cuenta y qué pasa con la llave anterior (F2-REAUT, no encontrada en
la doc); si dos filas con el mismo `mp_user_id` conviven al renovar (F2-DOBLE, no encontrada); si una coma en
`external_reference` sigue andando (MP-9: la referencia no la admite); que `source_news=webhooks` siga mandando solo el
formato Webhooks (F-source_news, no documentado); una devolución total mandando `amount` (MP-12d); y qué significa para
Checkout Pro el «dinero en cuenta» de Split 1:1 (S11-dinero). Lo del refresh_token ya no hace falta probarlo: la
contradicción de MP-3b existe, pero dos páginas oficiales contra una dicen «un solo uso» y el diseño lo supone igual
(R-T1). **Con credenciales de prueba MP no manda avisos** (F-prueba-real,
https://www.mercadopago.com.ar/developers/es/docs/checkout-pro/payment-notifications): todo lo que pasa por el webhook
(firma, `source_news`, `mp-connect`) necesita un cobro con credenciales productivas o «Simular» de Tus integraciones.
Requiere decisión de Bruno (§18.8). Las páginas están en [Fuentes de Mercado Pago](#fuentes-de-mercado-pago).

## 16. Riesgos

1. **Comportamiento de MP que la doc oficial no contesta** (verificada el 29/11/2026, ver
   [Fuentes de Mercado Pago](#fuentes-de-mercado-pago)): qué pasa con la llave anterior cuando el mismo usuario vuelve a
   autorizar (F2-REAUT) y si dos filas con el mismo `mp_user_id` se invalidan entre sí al renovar (F2-DOBLE): no figuran en
   https://www.mercadopago.com.ar/developers/es/docs/security/oauth/management ni en el resto del apartado OAuth; y qué
   llamada de solo lectura comprueba una llave y qué código da si está revocada (MP-16, parcial). El formato de
   `mp-connect` ya está documentado (MP-5-formato). Mitigación: prueba real y código defensivo. Mientras tanto, los
   `mp_user_id` compartidos se tratan como cuentas en riesgo (`shared_accounts` en el admin).
2. **La cuenta secundaria es de otra persona (Etapa 2).** El integrante puede revocar la autorización desde MP o quedarse sin
   saldo cuando quiera, y un cambio de su contraseña de MP puede borrar todas las credenciales (F2-REVOCA,
   https://www.mercadopago.com.ar/developers/es/docs/security/oauth/management). La devolución se resta en proporción de su
   cuenta y de la de TuTiempo; si él no tiene fondos, según la doc el marketplace devuelve su parte y decide si cubre el
   resto (MP-12, https://www.mercadopago.com.ar/developers/es/docs/split-payments/split-1-1/integration-configuration/integrate-marketplace). Los turnos futuros ya pagados y sus devoluciones (D08) quedan atados a esa cuenta: la purga cuida la
   llave (`cobros.sql:615-617`), pero una revocación la anula igual, y la devolución queda `failed` a los 3 días
   (`cobros.sql:528-535`) para resolver a mano. «El dueño hace todo» no le da control sobre la plata. Los frenos de D49
   (no dar de baja ni desconectar con turnos pagados a futuro) cubren lo que pasa dentro de TuTiempo, no una revocación en
   MP. Ver §18.11.
3. **Más llaves que mantener vivas:** 180 días por defecto (MP-2) y refresh de un solo uso (MP-3), N por negocio,
   renovadas por `mp-refunds`. La renovación solo funciona si la respuesta trae `scope` con `offline_access` (MP-4).
4. **La cuenta de un integrante deja de cobrar** (sin confirmar, vencida, revocada): sin respaldo, no cobra en otra cuenta
   en silencio; qué ve el cliente depende de §18.2. Hay que avisarlo bien al dueño (cabecera del panel).
5. **Validación de identidad por cuenta:** `collector_does_not_comply_with_current_regulation` (400 de «Crear
   preferencia»: la cuenta del vendedor «tiene requisitos pendientes de validación de identidad y cumplimiento
   regulatorio», MP-15,
   https://www.mercadopago.com.ar/developers/es/reference/online-payments/checkout-pro-preferences/preferences/create-preference/post)
   puede bloquear una cuenta sola; aparece al crear la preferencia. Aparte, el KYC nivel 6 de Split 1:1 es un requisito de
   la cuenta que integra (la de TuTiempo), no de cada vendedor conectado (MP-7b, parcial).
6. **Tamaño de los cambios:** `book_slot`, `confirm_payment_core` y `checkout_open` son funciones largas redefinidas muchas
   veces (`confirm_payment_core`, 8 migraciones). Cada cambio es un `create or replace` completo de la última versión.
7. **Funciones duplicadas por cambio de firma:** si una migración olvida el `drop function if exists`, quedan dos versiones
   y PostgREST no sabe cuál llamar. Mitigación: la regla de §5 y la prueba de `pg_proc`.
8. **Sin entorno de prueba remoto:** los workflows de prueba solo corren con `PRUEBA_ACTIVA` (`docs/10-despliegue-prueba.md:3-8`).
9. **`external_reference` con coma (R-X1):** la referencia no admite la coma (MP-9, confirmada), pero hoy anda en
   producción: cambiarlo sin prueba real puede romper la conciliación.
10. **La plata y el turno en personas distintas (observación de D49).** Con «Cualquiera» y la principal libre, la seña va a
    la principal aunque el turno lo atienda otro, y con varias secundarias el criterio de la plata (§18.4) puede no ser el
    de quién atiende (F1-DA-4). No rompe nada en la base (dos columnas, devolución por la cuenta que cobró), pero quedan
    diferencias entre quién atendió y quién cobró que el negocio arregla por fuera de TuTiempo (el informe de C3 las
    muestra). Mitigación: alinear F1-DA-4 con D49 (recomendación de D49).
11. **Secundarias en producción antes del cobro real de prueba (D52).** Mitigación: salen apagadas
    (`secondary_accounts_on`) o se prueban antes en el proyecto de prueba aparte (§18.15).

## 17. Impacto sobre funcionalidades existentes

- **Pagos:** Etapa 1, sin cambio de montos; R-W1 deja de devolver pagos legítimos. Etapa 2, el costo de MP depende del plazo
  de la cuenta que cobra el turno (D49), que con «Cualquiera» puede depender del horario (X-1, §18.13). Precio, seña (D06)
  y comisión (D34) no cambian.
- **Notificaciones:** `mp_reconnect` automático y `mp_linked` nuevo (campanita, push, email). Con varias cuentas, los textos
  que dicen «tu cuenta de Mercado Pago» (por ejemplo `cuenta_suspendida.sql:551-552`) tienen que nombrar la cuenta.
- **Caja y Finanzas:** sin cambio en la Etapa 1. En la Etapa 2, opcional, «cobrado por MP por cuenta» desde
  `payments.mp_account_id` (lectura).
- **Sellos:** el premio no usa MP (D22, `docs/01-decisiones.md:28`); un integrante sin cuenta que cobre podría quedar en
  «solo canje», como hoy un negocio sin MP, según §18.2.
- **Reseñas, seguidores, feriados, bloqueos de clientes:** sin impacto. `no_slots` sigue siendo solo de los bloqueos (D45).
- **Ofertas (`offer_slot`):** se reservan por `book_slot`, así que heredan la resolución de cuenta (con el integrante de la
  oferta, F1, es el caso (a) de D49).
- **Suspensión (D43):** sigue: no cobra en ninguna cuenta y el pago que llega se devuelve (`provider_suspended`,
  `cuenta_suspendida.sql:467-468`).
- **Baja del profesional:** `provider_teardown` pasa **todas** las activas a `refunds_only` (`borrar_profesional.sql:61`); sirve
  igual con varias.
- **Alta por pasos:** `my_setup.mp` (`cuenta_suspendida.sql:351`) mira la principal.
- **Empleados (F1):** `staff_set_active` y el trigger `provider_staff_paid_guard` suman el freno de D49; `booking_reassign` no
  mueve la plata.
- **Admin:** «Para revisar», la ficha del profesional y «Avisarle que conecte MP» (`already_connected` por la principal).
- **Demo:** datos y comportamiento nuevos en `src/demo/`, `S.mpSt` sembrado y paridad con `api.m.*`. Nada llega a producción
  (`test:sin-demo`).
- **Legales:** `src/views/legal/terminos.js:34` dice «conectar tu cuenta de Mercado Pago», en singular; `privacidad.js` no
  menciona que se guarda el número de cuenta de MP ni la bitácora de conexiones (quién conectó). Hay que ajustarlos en la
  Etapa 1 (bitácora) y en la Etapa 2 (varias cuentas, nombres de integrantes), y anotarlo en `docs/11-legales.md`.

## 18. Decisiones abiertas para Bruno y el cliente

Hasta el 29/11/2026 ninguna de estas reglas estaba en el SQL ni en `docs/01-decisiones.md`. **El 4/12/2026 el cliente
decidió D49** (varias cuentas, por integrante; ver [Elección del cliente](#elección-del-cliente-4122026-d49)) y el orden
de D52. Cada punto dice qué quedó decidido y qué sigue abierto; las recomendaciones viejas quedan como historia. En el plan
(`docs/analisis/plan-implementacion.md`) estos puntos son `F2-n` (F2-1 = §18.1, etc.).

1. **¿Hace falta cobrar en varias cuentas o alcanza con saber cuánto generó cada uno?** (F2-1)
   - **Decidida (D49): varias cuentas, por integrante** (la opción (c) de abajo, con la regla de D49 en lugar de una
     asignación). *(Recomendación anterior, reemplazada: (a) B + liquidación interna.)*
   - Opciones que se plantearon: (a) B + liquidación interna (C3); (b) A por servicio; (c) A por empleado (necesita F1).
   - **Sigue abierta:** la facturación (quién emite comprobante por la seña cobrada en la cuenta de un integrante: es
     fiscal, no técnico).
2. **Si la cuenta de un integrante no puede cobrar** (F2-2; no la cubre D49). Dos casos:
   - integrante **sin secundaria** conectada (nunca la conectó): D50 dice que en F1 cobra la principal (null = la
     principal). ¿Sigue así con D49 (sus turnos cobran en la principal) o se ofrece solo con su cuenta?;
   - secundaria **conectada pero sin confirmar, vencida o revocada:** (a) con esa persona no se cobra seña online
     (`provider_mp_not_connected`; en el turnero, como hoy un negocio sin MP); (b) cobra la principal.
   - Recomendación del 29/11/2026 para el segundo caso: (a), que la plata no caiga en otra persona sin decisión.
   - **Decidido (6/12, D57, pendiente de confirmar con el cliente):** en los dos casos sus señas se cobran en la
     **cuenta de la principal**, con **aviso a la principal**. El turno se puede reservar igual.
3. **¿La misma cuenta de MP en dos negocios?** (a) no, solo para conexiones nuevas; (b) sí, con R-W1 arreglado.
   **Recomendación: (a)**, y arreglar R-W1 igual por los casos que ya existan. (No cambia con D49.)
4. **A qué cuenta va la seña** (F2-4).
   - **Decidida (D49):** la regla de la sección [Elección del cliente](#elección-del-cliente-4122026-d49), implementada
     en `charge_account_for` (§2.2). *(Recomendación anterior, reemplazada: prioridad empleado > servicio > principal. Ya
     no hay asignación por servicio.)*
   - **Decidido (6/12, D55):** con varias secundarias libres y la principal bloqueada, la de **menos minutos ocupados**
     ese día; si empatan, un orden fijo (propuesta: `sort` y después `id`). Es el mismo criterio que «Cualquiera».
   - **Decidido (6/12, D55):** «Cualquiera» le da el turno al que tiene menos minutos ocupados ese día. **A confirmar:**
     con la principal libre, D49 manda la seña a la principal; si el turno le toca a otro, plata y turno no coinciden.
   - **Decidido (6/12, D56):** «Cualquiera» en un servicio que la principal no hace → entre los que lo hacen, y la seña
     va a la cuenta del que atiende.
   - **A confirmar (interpretación de este documento):** «Andrea libre» = la principal puede tomar ese horario (sin turno,
     sin bloqueo, en su horario y su secuencia D31); un turno ocupado cuenta igual que un bloqueo. Y si la titular no hace
     ese servicio, o «no atiende» (F1-DA-18): ¿cuenta como no libre (la seña va a una secundaria) o la principal cobra
     igual?
5. **Cambiar quién atiende un turno ya reservado** (F2-5). *(La pregunta vieja era «reasignar un servicio»; con D49 no
   hay asignación por servicio.)* **Decidido por D49** («la cuenta se fija al reservar»): lo pagado queda en la cuenta que
   cobró, las devoluciones salen de ahí y los holds abiertos siguen con su cuenta, aunque `booking_reassign` (F1) cambie
   el integrante. Era la opción (a) recomendada.
6. **¿El empleado conecta su cuenta?** (F2-6) Para que la cuenta sea suya, alguien tiene que ingresar en MP con sus datos en el paso
   de autorización (F2-LOGIN, confirmada: «deberá iniciar sesión en su cuenta para realizar la autorización»,
   https://www.mercadopago.com.ar/developers/es/docs/security/oauth/creation). La herramienta Colaboradores de MP
   (https://www.mercadopago.com.ar/developers/es/docs/collaborators) no resuelve esto: sirve para que el personal opere
   **la cuenta del dueño** con roles (Cajero, Encargado de cobros) sin compartir la contraseña, pero no da cuentas que
   cobren por separado, así que no reemplaza la opción A.
   - **Decidido (D49):** cada secundaria conecta su propio Mercado Pago (OAuth) y la dueña la confirma desde su panel
     antes de que cobre.
   - **Sigue abierta:** desde dónde se pide el link. (a) la dueña lo pide en su panel y el integrante autoriza en el
     dispositivo de ella o con el link compartido; (b) el integrante lo pide desde su propio login (F1 Etapa 2).
     **Recomendación: (a)** (no depende de los logins de F1 Etapa 2; la confirmación de D49 cubre el riesgo de R-S1).
7. **Plazo de acreditación por cuenta** (F2-7).
   - **Decidido en lo que importa (D49):** el costo de MP del plazo se calcula con la cuenta que va a cobrar, así que el
     plazo es por cuenta. D30 hoy lo pone por negocio (`docs/01-decisiones.md:36`): hay que actualizarlo.
   - **Sigue abierta:** quién elige el plazo de una secundaria. Recomendación: la dueña (`mp_account_term`, como todo lo
     del dinero en §2.2), aunque la plata la recibe el integrante. El efecto sobre «Cualquiera» es §18.13.
8. **Prueba real contra MP** (producción con cuentas propias o un proyecto de prueba aparte): **recomendación** reactivar un
   entorno de prueba aparte antes de la Etapa 2 y antes de activar `mp-connect`. Las páginas de
   [Fuentes de Mercado Pago](#fuentes-de-mercado-pago) ya se consultaron (29/11/2026); falta guardar las copias en docs. La
   prueba contesta lo que ninguna página dice (lista en §15). Ojo: con credenciales de prueba MP no manda avisos
   (F-prueba-real), así que un proyecto de prueba con cuentas de prueba **no prueba el webhook**: esa parte necesita un
   cobro con credenciales productivas o «Simular» de Tus integraciones. Con D52 es el «cobro real de prueba» que va
   después de las secundarias y antes de prender F3 (§19, §18.15).
9. **D03 (quién paga la comisión) sigue abierta** (`docs/01-decisiones.md:9`). No cambia con este diseño, pero conviene
   cerrarla antes de multiplicar cuentas.
10. **Controles ante un cambio de cuenta (R-S1):** (a) solo bitácora y aviso por email y campanita; (b) además, toda cuenta
    nueva, también la principal, queda pendiente hasta que el dueño la confirma en el panel; (c) además, pedir una sesión
    reciente para pedir el link (hay que ver cómo comprobarlo en `caller()` con los datos del token: no está resuelto).
    **Decidido (D49) para las secundarias:** (b), la dueña las confirma antes de que cobren. **Sigue abierto** para la
    principal; recomendación: (a) en la Etapa 1, y (b) para la principal solo si el cliente quiere más resguardo a cambio
    de un paso más al conectar.
11. **Integrante que revoca su cuenta o se va (Etapa 2):** ¿quién responde por los turnos ya pagados en esa cuenta y sus
    devoluciones? Opciones: (a) devolución a mano por el integrante, con el dueño como responsable ante el cliente; (b)
    impedir que se vaya un integrante con turnos futuros pagados en su cuenta (no se puede impedir que revoque en MP).
    - **Decidido (D49), dentro de TuTiempo:** (b): no se da de baja a un integrante ni se desconecta su MP con turnos
      pagados a futuro (`staff_has_paid_bookings`, `account_has_paid_bookings`, §2.2).
    - **Sigue abierto:** lo que no se puede impedir (revocación o cambio de contraseña en MP, cuenta sin saldo). La
      recomendación (a), escrita en los términos para profesionales, sigue en pie y era condición para aprobar la Etapa 2.
    - Falta además una decisión que la doc de MP deja en manos del marketplace y que vale también para la Etapa 1: en Split
      1:1 la devolución se resta en proporción del vendedor y de TuTiempo, y si el vendedor no tiene saldo, TuTiempo devuelve
      su parte y «decide si devolverá el restante» (MP-12,
      https://www.mercadopago.com.ar/developers/es/docs/split-payments/split-1-1/integration-configuration/integrate-marketplace).
      No está en el SQL ni en D08: no se propone una regla acá, queda abierta.
12. **`bookings.charge_account_id` visible al cliente como id opaco:** (a) aceptarlo; (b) tabla aparte cerrada.
    **Recomendación: (a)**: no expone datos de la cuenta y es más simple. Con D50 la columna la crea F1, así que esto se
    decide antes de F1.
13. **«Cualquiera» y el precio (X-1, IMP I-16).** Con D49 el precio se calcula con la cuenta que cobra, y con «Cualquiera»
    esa cuenta depende de si la principal está libre **en ese horario**: si las cuentas tienen distinto plazo, el total
    puede cambiar de un horario a otro. **Sigue abierta.** Opciones: (a) ofrecer «Cualquiera» solo si todas las cuentas
    posibles dan el mismo total (recomendación del plan); (b) la base calcula el total por horario (`get_provider` o una
    consulta del turnero) y la app lo muestra al elegir el horario; (c) la base elige y, si el total difiere del mostrado,
    `price_changed` y la app vuelve a mostrar el total antes de ir a MP (C52: el cliente nunca paga otro precio que el que
    vio); (d) plazo por negocio para todas las cuentas (va contra §18.7 y D49).
14. **Series con «Cualquiera» (nueva).** Una preferencia se crea con una sola cuenta (D49), pero con «Cualquiera» la regla
    puede dar la principal una semana y una secundaria otra. **Abierta.** Opciones: (a) la cuenta del primer turno vale
    para toda la serie (una sola preferencia); (b) cada turno con su cuenta, y la serie se paga en una preferencia por
    cuenta; (c) sin series con «Cualquiera». Recomendación: (a), por simplicidad, a confirmar con el cliente porque se
    aparta de la regla turno por turno.
15. **Secundarias apagadas hasta el cobro real de prueba (nueva, observación de D52).** Con el orden de D52 las cuentas
    secundarias llegan a producción antes del cobro real de prueba. Opciones: (a) salen apagadas
    (`app_settings.secondary_accounts_on = false`, §2.2) y se prenden después del cobro real; (b) se prueban antes en el
    proyecto de prueba aparte (con el límite de F-prueba-real: sin avisos con credenciales de prueba). **Recomendación:
    (a)**, y (b) además si Bruno reactiva el proyecto de prueba. Decide Bruno.

## 19. Dependencias con las otras dos funcionalidades

- **F1 · Empleados:**
  - **La Etapa 2 depende de F1** (D49 es por integrante): `provider_staff`, `bookings.staff_id`, `staff_slot_fits`,
    `staff_candidates` y que `book_slot` reciba el integrante elegido (o null = «Cualquiera»).
  - **F1 ya reserva lo que hace falta (D50):** `bookings.charge_account_id` (null = la principal) y `charge_account_for`,
    que en F1 devuelve siempre la principal. La Etapa 2 suma filas (`mp_accounts` secundarias, `mp_assignments`) y el
    cuerpo de `charge_account_for`, **sin rehacer F1**. Para eso F1 tiene que crear la función con la firma de §8.2
    (`p_pick`, `p_staff`, `p_starts`, `p_ends`, `p_ignore`) y llamarla después de fijar el integrante y antes de calcular
    el total; si no, la Etapa 2 la redefine con `drop` + `create` (§5) y retoca esa llamada en `book_slot`.
  - F1 suma a `staff_set_active` el freno de D49 en esta etapa (`staff_has_paid_bookings`, trigger
    `provider_staff_paid_guard`); `booking_reassign` (F1) no toca `charge_account_id`.
  - F1-DA-4 («Cualquiera») y §18.4 tienen que usar el mismo criterio para que la plata y el turno coincidan.
  - Los permisos de MP siguen siendo solo del dueño: un empleado con login no accede a `my_mp_status`, `mp_disconnect`,
    `mp_confirm`, `mp_unlink_staff`, `mp_account_term` ni `mp-oauth` (salvo lo que se decida en §18.6). No se amplía
    `my_provider()`.
  - Si F1 agrega columnas a tablas con grant de tabla entera (`services`, `bookings` para lectura), vale lo mismo que en §2.2:
    lo que no tiene que escribir ni leer el navegador va en una tabla aparte.
  - El informe de liquidación por empleado (C3) es una pieza de F1; con D49 sirve para ver las diferencias entre quién
    atendió y quién cobró (§16.10).
  - Si F1 cambia `bookings_no_overlap`, el `slot_taken` de `confirm_payment_core` (`cuenta_suspendida.sql:475-476`) tiene que
    seguir saltando.
- **F3 · Invitados:**
  - La cuenta que cobra la elige la base al reservar, con cuenta o sin ella. Ningún parámetro del navegador ni de la URL la elige.
  - `mp-create-preference` **no** se abre sin sesión (`index.ts:11-22`; F3 §8.3; IMP I-13). El invitado paga por
    `guest-booking` (PROPUESTA de F3), y las dos Edge Functions abren la preferencia con `_shared/preferencia.ts`. La regla de
    qué cuenta cobra vive ahí (y en la base): la activa en la Etapa 1, la de los turnos (`charge_account_id` o la principal)
    en la Etapa 2; la idempotencia lleva la cuenta (R-C1). Así vale igual para los dos caminos.
  - R-W1 resuelto en la base vale igual para pagos de invitados.
  - Que un invitado pueda pagar una preferencia con `marketplace_fee` es de F3 y hay que probarlo con un cobro real. Pagar
    como invitado en Checkout Pro está confirmado (MP-8a,
    https://www.mercadopago.com.ar/developers/es/docs/checkout-pro/overview), pero la combinación con `marketplace_fee` no
    figura en la doc oficial revisada
    (https://www.mercadopago.com.ar/developers/es/docs/checkout-pro-preferences/how-tos/integrate-marketplace): sigue como
    supuesto a confirmar en la prueba real, con credenciales productivas (F-prueba-real).
- **Orden (D52, decidido el 4/12/2026):**
  1. **Refuerzo de Mercado Pago:** la Etapa 1 «B reforzada» de este documento (§2.1, §5.1, §8.1). Sigue siendo el primer
     bloque: sus arreglos hacen falta igual con varias cuentas.
  2. **F1 (empleados)**, con `bookings.charge_account_id` y `charge_account_for` ya previstos (D50).
  3. **Cuentas secundarias (D49):** la Etapa 2 de este documento (§2.2, §5.2, §8.2).
  4. **F3 apagado** (reservas sin cuenta, sin CAPTCHA, D51).
  5. **Cobro real de prueba** (§18.8).
  6. **Prender F3.**

  Cada etapa de código en su rama con su PR a `developer`; antes de cualquier migración en producción se avisa a Bruno.
  *(Antes decía: la Etapa 1 primero, F1 y F3 después y la Etapa 2 al final, si se aprobaba §18.1.)*

  **Observación (D52):** con este orden las cuentas secundarias llegan a producción antes del cobro real de prueba.
  Conviene que salgan apagadas (`secondary_accounts_on`, §2.2) o probadas en el proyecto de prueba aparte hasta ese cobro
  real (§18.15). El mismo cobro real tiene que probar una preferencia con la llave de una secundaria y su `marketplace_fee`
  (MP-7) antes de prenderlas.
