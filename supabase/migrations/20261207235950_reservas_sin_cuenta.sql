-- =====================================================================
-- TuTiempo · F3 etapa 1 (D51, D71): reservas sin cuenta (invitados). Salen APAGADAS (app_settings.guests_on = false):
-- con el interruptor apagado nada cambia para nadie y guest_book responde guests_off.
-- - Un turno de invitado es un turno de la app común (source 'app', mismo dinero, misma exclusión, mismo cobro) con
--   client_id null y guest_id → booking_guests (nombre, apellido, celular, email). client_name y client_phone llevan sus
--   datos, así la Agenda, los avisos al profesional, block_days y la Caja siguen andando.
-- - El invitado entra con un enlace (guest_links: solo el sha256 del token). El del navegador lo emite guest_book; el
--   del email, email-send (HMAC del id de la fila de email_outbox; uno por fila, guest_email_link). Vive hasta el fin
--   del último turno + 30 días (D71). Un token inválido, vencido o revocado da siempre null.
-- - Reserva (guest_book, solo service_role, desde la Edge Function guest-booking): seña obligatoria (sin precio 0, sin
--   sellos, sin series), límites con candado (por email y por celular, en todos los negocios: 2 esperando pago y 6
--   intentos en 24 h; por negocio: 3 + 1 por cada integrante activo además de la titular, máximo 8; D51, D71),
--   idempotencia por request_id. Una cuenta de negocio recibe el mismo error que el tope (guest_limit, D33).
--   Un cliente bloqueado (D45) puede reservar como invitado (D71: el negocio puede apagar sus reservas sin cuenta).
-- - Interruptor por negocio (provider_settings.guests_ok, prendido por defecto) además del global.
-- - Avisos al invitado solo por email y solo de una reserva pagada: conf, r24, reassign y cancel (con constancia cuando
--   cancela él). Sin reseña, sin push, sin campanita.
-- - Datos: se anonimizan a los 180 días del último turno (guests_purge, en daily_cleanup) o cuando él lo pide desde el
--   enlace sin turnos por delante (guest_forget). El nombre en la agenda pasa a «Cliente eliminado», como al borrar una
--   cuenta.
-- Idempotente; no borra datos.
-- =====================================================================

-- ---------- Interruptores ----------
alter table public.app_settings add column if not exists guests_on boolean not null default false;
alter table public.provider_settings add column if not exists guests_ok boolean not null default true;

create or replace function public.guests_enabled() returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce((select guests_on from public.app_settings where id), false)
$$;
create or replace function public.admin_set_guests(p_on boolean) returns boolean
language plpgsql security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'forbidden'; end if;
  update public.app_settings set guests_on = coalesce(p_on, false), updated_at = now() where id;
  return coalesce(p_on, false);
end $$;
revoke execute on function public.guests_enabled(), public.admin_set_guests(boolean) from public, anon;
grant execute on function public.guests_enabled() to anon, authenticated;
grant execute on function public.admin_set_guests(boolean) to authenticated;

-- ---------- El invitado y sus enlaces ----------
create table if not exists public.booking_guests (
  id                 bigint generated always as identity primary key,
  provider_id        bigint not null references public.providers(id) on delete cascade,
  request_id         uuid not null unique,                                     -- idempotencia: un intento de la app
  first_name         text check (char_length(first_name) between 1 and 40),
  last_name          text check (char_length(last_name) between 1 and 40),
  phone              text check (phone ~ '^[0-9]{8,15}$'),                     -- solo dígitos
  email              text check (char_length(email) <= 254 and email ~ '^[^@[:space:]<>]+@[^@[:space:]<>]+\.[^@[:space:]<>]+$'),
  email_key          text,                                                     -- para contar (alias normalizados)
  email_verified_at  timestamptz,                                              -- abrió un enlace del email
  provider_client_id bigint references public.provider_clients(id) on delete set null,
  anonymized_at      timestamptz,
  created_at         timestamptz not null default now(),
  constraint booking_guests_contact check (anonymized_at is not null
    or (first_name is not null and last_name is not null and phone is not null and email is not null))
);
create index if not exists booking_guests_email on public.booking_guests (email_key, created_at) where anonymized_at is null;
create index if not exists booking_guests_phone on public.booking_guests (phone, created_at) where anonymized_at is null;
create index if not exists booking_guests_provider on public.booking_guests (provider_id, created_at);
alter table public.booking_guests enable row level security;
revoke all on public.booking_guests from public, anon, authenticated;
grant select, insert, update on public.booking_guests to service_role;

create table if not exists public.guest_links (
  id          bigint generated always as identity primary key,
  guest_id    bigint not null references public.booking_guests(id) on delete cascade,
  token_hash  text not null unique check (token_hash ~ '^[0-9a-f]{64}$'),
  via         text not null check (via in ('browser','email')),
  outbox_id   bigint unique references public.email_outbox(id) on delete set null,   -- uno por fila de la cola
  created_at  timestamptz not null default now(),
  expires_at  timestamptz not null,
  revoked_at  timestamptz,
  constraint guest_links_via check (via = 'email' or outbox_id is null)
);
create index if not exists guest_links_guest on public.guest_links (guest_id);
alter table public.guest_links enable row level security;
revoke all on public.guest_links from public, anon, authenticated;
grant select, insert, update, delete on public.guest_links to service_role;

-- ---------- bookings, client_messages y email_outbox ----------
alter table public.bookings add column if not exists guest_id bigint references public.booking_guests(id) on delete set null;
create index if not exists bookings_guest on public.bookings (guest_id) where guest_id is not null;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'bookings_guest_app') then
    alter table public.bookings add constraint bookings_guest_app check (guest_id is null or (source = 'app' and client_id is null));
  end if;
end $$;

alter table public.client_messages alter column user_id drop not null;
alter table public.client_messages add column if not exists guest_id bigint references public.booking_guests(id) on delete cascade;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'client_messages_who') then
    alter table public.client_messages add constraint client_messages_who check (num_nonnulls(user_id, guest_id) = 1);
  end if;
end $$;
create unique index if not exists client_messages_once_guest on public.client_messages (provider_id, guest_id, kind, ref)
  where guest_id is not null and kind <> 'msg';

alter table public.email_outbox alter column user_id drop not null;
alter table public.email_outbox add column if not exists guest_id bigint references public.booking_guests(id) on delete cascade;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'email_outbox_who') then
    alter table public.email_outbox add constraint email_outbox_who check (num_nonnulls(user_id, guest_id) = 1);
  end if;
end $$;

-- ---------- Cuentas puras ----------
-- el email para contar (no para mandar): minúsculas, sin +etiqueta y, en Gmail, sin puntos
create or replace function public.guest_email_key(p_email text) returns text
language sql immutable set search_path = public as $$
  select case when split_part(e, '@', 2) in ('gmail.com','googlemail.com')
              then replace(split_part(split_part(e, '@', 1), '+', 1), '.', '') || '@gmail.com'
              else split_part(split_part(e, '@', 1), '+', 1) || '@' || split_part(e, '@', 2) end
    from (select lower(btrim(coalesce(p_email, ''))) as e) x
$$;
create or replace function public.guest_token_hash(p_token text) returns text
language sql immutable set search_path = public as $$
  select case when p_token ~ '^[0-9a-f]{64}$' then encode(sha256(convert_to(p_token, 'UTF8')), 'hex') end
$$;
-- cuánto vive un enlace: el fin del último turno + 30 días (D71); sin turnos, un día
create or replace function public.guest_link_expiry(p_guest bigint) returns timestamptz
language sql stable security definer set search_path = public as $$
  select coalesce((select max(ends_at) from public.bookings where guest_id = p_guest), now() - interval '29 days') + interval '30 days'
$$;
-- el invitado de un enlace vivo (o null, sin decir por qué)
create or replace function public.guest_of_token(p_token text) returns bigint
language sql stable security definer set search_path = public as $$
  select l.guest_id from public.guest_links l join public.booking_guests g on g.id = l.guest_id
   where l.token_hash = public.guest_token_hash(p_token) and l.revoked_at is null and l.expires_at > now() and g.anonymized_at is null
$$;
revoke all on function public.guest_email_key(text), public.guest_token_hash(text), public.guest_link_expiry(bigint),
  public.guest_of_token(text) from public, anon, authenticated;

-- emite un enlace del navegador (el token vuelve una sola vez; en la base, su hash)
create or replace function public.guest_link_issue(p_guest bigint) returns text
language plpgsql volatile security definer set search_path = public as $$
declare tok text := replace(gen_random_uuid()::text, '-', '') || replace(gen_random_uuid()::text, '-', '');
begin
  insert into public.guest_links (guest_id, token_hash, via, expires_at)
  values (p_guest, public.guest_token_hash(tok), 'browser', public.guest_link_expiry(p_guest));
  return tok;
end $$;
revoke all on function public.guest_link_issue(bigint) from public, anon, authenticated;

-- ---------- El núcleo de la reserva (la misma firma de R0): el invitado ----------
create or replace function public.book_slot_core(p_uid uuid, p_guest bigint, p_name text, p_phone text, p_need_charge boolean,
                                                 p_service bigint, p_start timestamptz, p_repeat_weeks int, p_extra int,
                                                 p_pay text, p_addons bigint[], p_intake jsonb, p_staff bigint)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  uid uuid := p_uid; s record; p record; st record; tz text; nm text := p_name;
  i int; t timestamptz; lt timestamp; disc smallint; v_price int; dep int; v_fee int; v_mp int; v_full boolean;
  v_cpct numeric := public.deposit_commission(); v_mpct numeric; parts int[];
  ids bigint[] := '{}'; deps int[] := '{}'; total int := 0; bal int; w int := 0; left_w int; pay int;
  sid uuid := case when coalesce(p_extra,0) > 0 then gen_random_uuid() end; bid bigint; skipped int := 0;
  ad_ids bigint[] := array(select distinct x from unnest(coalesce(p_addons,'{}')) x where x is not null);
  ad_price int := 0; ad_min int := 0; ad_json jsonb := '[]'; ad_n int := 0; dur int; v_intake jsonb := '{}';
  v_cash boolean := coalesce(p_pay,'mp') = 'cash'; v_reward boolean := coalesce(p_pay,'mp') = 'reward'; v_have int;
  v_staff bigint; cands bigint[]; v_cand bigint; v_acc bigint; v_ok boolean;
begin
  -- F3 (D71): un invitado (p_guest, sin cuenta) con su celular y la seña obligatoria; una cuenta, sin nada de eso
  if (p_guest is null and (p_phone is not null or coalesce(p_need_charge, false)))
     or (p_guest is not null and (uid is not null or not coalesce(p_need_charge, false))) then
    raise exception 'not_supported';
  end if;
  if uid is null and p_guest is null then raise exception 'login_required' using errcode = '28000'; end if;
  -- el invitado: sin sellos (son de una cuenta) y sin series
  if p_guest is not null and (coalesce(p_pay,'mp') = 'reward' or coalesce(p_extra,0) > 0) then raise exception 'bad_pay'; end if;
  if coalesce(p_pay,'mp') not in ('mp','cash','reward') then raise exception 'bad_pay'; end if;
  if coalesce(p_repeat_weeks,0) not in (0,1,2,3,4,6) or coalesce(p_extra,0) not between 0 and 3
     or (coalesce(p_extra,0) > 0 and coalesce(p_repeat_weeks,0) = 0) then raise exception 'bad_repeat'; end if;
  if cardinality(ad_ids) > 10 then raise exception 'bad_addon'; end if;
  select * into s from public.services where id = p_service and active;
  if s is null then raise exception 'service_not_found'; end if;
  select * into p from public.providers where id = s.provider_id and status = 'active';
  if p is null then raise exception 'provider_not_available'; end if;
  select * into st from public.provider_settings where provider_id = p.id;
  if st is null or not st.online then raise exception 'online_booking_off'; end if;
  -- F1 (D50): con quién. Uno elegido: de este negocio, activo y que haga el servicio
  if p_staff is not null then
    select s2.id into v_staff from public.provider_staff s2 where s2.id = p_staff and s2.provider_id = p.id;
    if v_staff is null then raise exception 'bad_staff'; end if;
    if not exists (select 1 from public.provider_staff where id = v_staff and active)
       or not exists (select 1 from public.service_staff where service_id = s.id and staff_id = v_staff) then
      raise exception 'staff_unavailable';
    end if;
  end if;
  -- anti-abuso: nadie puede "acaparar" horarios con reservas sin pagar
  if (select count(*) from public.bookings where client_id = uid and status = 'hold' and hold_expires_at > now()) >= 5 then
    raise exception 'too_many_holds';
  end if;
  if (select count(*) from public.bookings where client_id = uid and source = 'app' and status in ('hold','expired') and created_at > now() - interval '24 hours') >= 20 then
    raise exception 'too_many_attempts';
  end if;
  -- adicionales: solo los de ESTE servicio; precio y minutos salen de la base
  if cardinality(ad_ids) > 0 then
    select count(*), coalesce(sum(price),0), coalesce(sum(duration_min),0),
           coalesce(jsonb_agg(jsonb_build_object('id', id, 'name', name, 'price', price, 'min', duration_min) order by sort, id), '[]')
      into ad_n, ad_price, ad_min, ad_json
      from public.service_addons where id = any(ad_ids) and service_id = s.id and active;
    if ad_n <> cardinality(ad_ids) then raise exception 'bad_addon'; end if;
  end if;
  dur := s.duration_min + ad_min;
  if dur > 480 then raise exception 'bad_addon'; end if;
  -- preguntas previas: solo texto corto, claves simples, máximo 12
  if jsonb_typeof(coalesce(p_intake,'{}')) = 'object' then
    select coalesce(jsonb_object_agg(k, v), '{}') into v_intake from (
      select key as k, left(regexp_replace(value #>> '{}', '[[:cntrl:]]', ' ', 'g'), 200) as v
      from jsonb_each(p_intake)
      where key ~ '^[a-z_]{1,20}$' and jsonb_typeof(value) in ('string','number','boolean')
      limit 12) x;
  end if;
  tz := public.provider_tz(p.id);
  -- D30: % de Mercado Pago del plazo de acreditación que eligió el prestador (0 hasta que el admin lo cargue)
  v_mpct := public.mp_term_pct(st.payout_term);
  perform public.expire_holds(p.id);
  v_full := false;   -- el que faltó perdió su seña: no se le cobra el total en las próximas reservas
  -- premio de la tarjeta de sellos: ese mismo servicio gratis, con SU tarjeta llena, sin repetir
  if v_reward then
    if coalesce(p_extra,0) > 0 or cardinality(ad_ids) > 0 then raise exception 'bad_repeat'; end if;
    if not st.stamps_on or s.stamp_goal is null then raise exception 'reward_not_available'; end if;
    select stamps into v_have from public.loyalty_cards where provider_id = p.id and user_id = uid and service_id = s.id for update;
    if coalesce(v_have,0) < s.stamp_goal then raise exception 'not_enough_stamps'; end if;
  end if;
  -- la seña se paga SIEMPRE con Mercado Pago; 'cash' = el resto en efectivo en el local (si el prestador lo acepta y el cliente no tiene faltas)
  if v_cash then
    if not st.cash_ok or v_full then raise exception 'cash_not_allowed'; end if;
  end if;

  for i in 0 .. coalesce(p_extra,0) loop
    t := p_start + make_interval(days => 7 * coalesce(p_repeat_weeks,0) * i);
    lt := t at time zone tz;
    -- F1: quiénes pueden. Uno elegido, o (D68 (11)) los demás turnos de una serie: siempre el mismo integrante.
    -- «Cualquiera» (D55, D56): staff_candidates, en orden
    cands := case when v_staff is not null then array[v_staff] else public.staff_candidates(p.id, s.id, lt, dur) end;
    if cardinality(cands) = 0 or (v_staff is not null and not public.staff_slot_fits(p.id, v_staff, lt, dur))
       or (i = 0 and (t < now() + make_interval(mins => st.notice_min)
                      or lt::date > (now() at time zone tz)::date + st.ahead_days - 1))
       -- D15: una serie puede pasar los 31 días del turnero, pero ningún turno a más de 90 días desde hoy
       or (i > 0 and lt::date > (now() at time zone tz)::date + 90) then
      if i = 0 then raise exception 'slot_not_available'; end if;
      skipped := skipped + 1; continue;
    end if;
    disc := public.happy_disc(p.id, lt);
    v_price := case when v_reward then 0 else round((s.price + ad_price) * (100 - disc) / 100.0) end;
    dep := case when v_reward then 0 when st.pay_mode = 'full' or v_full then v_price else round(v_price * st.deposit_pct / 100.0) end;
    -- D34: comisión de TuTiempo = % del PRECIO FINAL del turno (con happy hour y adicionales), cobrada al reservar junto
    -- con la seña; el costo de Mercado Pago no cambia: total = (seña + comisión) / (1 − % MP), redondeado para arriba.
    -- F3 (D51): sin cuenta, la seña es obligatoria (un servicio de precio 0 no se reserva sin cuenta)
    if coalesce(p_need_charge, false) and dep <= 0 then raise exception 'guest_needs_deposit'; end if;
    parts := public.charge_parts(dep, v_price, v_cpct, v_mpct);
    v_fee := parts[1]; v_mp := parts[2];
    -- el primero libre de la lista; si otro lo toma en ese instante, el siguiente (D55)
    v_ok := false;
    foreach v_cand in array cands loop
      v_acc := public.charge_account_for(p.id, s.id, p_staff is null, v_cand, t, t + make_interval(mins => dur), null);
      begin
        insert into public.bookings (provider_id, service_id, client_id, client_name, service_name, source, status,
                                     starts_at, ends_at, buffer_min, price, discount_pct, deposit, client_fee, mp_fee, mp_fee_pct, series_id, hold_expires_at, addons, intake, pay_method,
                                     staff_id, charge_account_id, guest_id, client_phone)
        values (p.id, s.id, uid, nm, s.name, 'app', 'hold', t, t + make_interval(mins => dur), st.buffer_min,
                v_price, disc, dep, v_fee, v_mp, case when v_mp > 0 then v_mpct else 0 end, sid, now() + interval '10 minutes', ad_json, v_intake, case when v_cash then 'cash' when v_reward then 'reward' else 'mp' end,
                v_cand, v_acc, p_guest, left(p_phone, 40))
        returning id into bid;
        v_ok := true; v_staff := v_cand;   -- D68 (11): la serie sigue con este
        exit;
      exception when exclusion_violation then
        null;
      end;
    end loop;
    if not v_ok then
      if i = 0 then raise exception 'slot_taken'; end if;
      skipped := skipped + 1; continue;
    end if;
    ids := ids || bid; deps := deps || dep; total := total + dep + v_fee + v_mp;
  end loop;

  -- Bloque 1 (H23): si hay que pagar con Mercado Pago, el prestador tiene que poder cobrar hoy
  if total - w > 0 and not public.provider_can_charge(p.id) then raise exception 'provider_mp_not_connected'; end if;
  -- sin saldo TuTiempo: se paga con Mercado Pago o en efectivo en el local
  if v_reward then perform public.stamp_add(p.id, uid, s.id, -s.stamp_goal, 'redeem', ids[1]); end if;
  if total - w = 0 then
    update public.bookings set status = 'confirmed', hold_expires_at = null where id = any(ids);
    perform public.link_client(p.id, uid, nm);
    perform public.notify_booking(ids[1], 'conf');
    return jsonb_build_object('status','confirmed','booking_ids', to_jsonb(ids), 'amount_due', 0, 'pay', case when v_cash then 'cash' when v_reward then 'reward' else 'mp' end,
                              'wallet_used', w, 'skipped', skipped, 'series_id', sid, 'price', v_price, 'duration', dur,
                              'staff_id', v_staff, 'staff_name', (select btrim(name) from public.provider_staff where id = v_staff));
  end if;
  return jsonb_build_object('status','pending_payment','booking_ids', to_jsonb(ids), 'amount_due', total - w,
                            'wallet_used', w, 'skipped', skipped, 'series_id', sid, 'price', v_price, 'duration', dur,
                            'hold_expires_at', now() + interval '10 minutes',
                            'staff_id', v_staff, 'staff_name', (select btrim(name) from public.provider_staff where id = v_staff));
end $$;

-- ---------- Avisos: el invitado por email, solo de una reserva pagada ----------
create or replace function public.notify_booking(bid bigint, k text) returns void
language plpgsql security definer set search_path = public as $$
declare b record; t record; p record; lt timestamp; body text; who text;
        dias text[] := array['domingo','lunes','martes','miércoles','jueves','viernes','sábado'];
begin
  if bid is null then return; end if;
  select * into b from public.bookings where id = bid;
  if b is null or (b.client_id is null and b.guest_id is null) or b.source <> 'app' then return; end if;
  -- F3 (D71): al invitado le llegan solo los de una reserva pagada, por email (sin reseña)
  if b.guest_id is not null and k not in ('conf','r24','cancel') then return; end if;
  if k = 'cancel' then
    if b.settle_by_provider then
      select true as enabled, '{barberia} tuvo que cancelar tu turno del {dia} a las {hora}. {barberia} se va a comunicar con vos para devolverte la seña ($' ||
             replace(to_char(b.paid_mp + b.paid_wallet, 'FM999,999,999'), ',', '.') || ') o pasarte el turno a otro día.' as body into t;
    else
      select true as enabled, '{barberia} tuvo que cancelar tu turno del {dia} a las {hora}.' ||
             case when b.paid_mp > 0 then ' Te devolvemos todo lo que pagaste ($' || replace(to_char(b.paid_mp + least(b.client_fee, b.app_fee) + b.paid_mp_fee, 'FM999,999,999'), ',', '.') || ').' else '' end ||
             case when b.guest_id is not null then ' Si querés, reservá de nuevo: {link}'
                  when public.client_blocked(b.provider_id, b.client_id) then '' else ' Reprogramalo cuando quieras desde Mis turnos: {link}' end as body into t;
    end if;
  else
    select enabled, mt.body into t from public.message_templates mt where provider_id = b.provider_id and key = k;
    if t is null or not t.enabled then return; end if;
  end if;
  select id, name, address, slug into p from public.providers where id = b.provider_id;
  lt := b.starts_at at time zone public.provider_tz(b.provider_id);
  -- F1 (D68 (6), (15)): {profesional} es el nombre de quien atiende, como lo cargó el negocio; sin integrante, el negocio
  who := coalesce((select nullif(btrim(s.name), '') from public.provider_staff s where s.id = b.staff_id), p.name);
  body := replace(replace(replace(replace(replace(replace(replace(t.body,
            '{nombre}', split_part(coalesce(b.client_name, ''), ' ', 1)), '{barberia}', p.name),
            '{dia}', dias[extract(dow from lt)::int + 1] || ' ' || extract(day from lt)::int || '/' || extract(month from lt)::int),
            '{hora}', to_char(lt, 'HH24:MI')), '{direccion}', coalesce(p.address, '')), '{link}', public.provider_link(p.id, p.slug)), '{profesional}', who);
  if k = 'rev' and exists (select 1 from public.loyalty_events where booking_id = bid and kind = 'earn') then
    body := body || ' 🎟️ Sumaste 1 sello en tu tarjeta de ' || coalesce(b.service_name, 'este servicio') || '.';
  end if;
  if b.guest_id is not null then
    -- un error en el aviso a un invitado no deshace el pago (corre dentro de su transacción)
    begin
      insert into public.client_messages (provider_id, user_id, guest_id, body, kind, ref)
      values (b.provider_id, null, b.guest_id, left(body, 600), k, bid::text) on conflict do nothing;
    exception when others then
      raise warning 'notify_booking invitado: %', sqlerrm;
    end;
    return;
  end if;
  insert into public.client_messages (provider_id, user_id, body, kind, ref)
  values (b.provider_id, b.client_id, left(body, 600), k, bid::text) on conflict do nothing;
end $$;

create or replace function public.send_scheduled_notices() returns int
language plpgsql security definer set search_path = public as $$
declare r record; n int := 0;
begin
  for r in select b.id from public.bookings b
           where b.source = 'app' and b.status = 'confirmed' and (b.client_id is not null or b.guest_id is not null)
             and b.starts_at > now() + interval '2 hours' and b.starts_at <= now() + interval '24 hours' and b.created_at < b.starts_at - interval '24 hours'
             and not exists (select 1 from public.client_messages m where m.provider_id = b.provider_id and (m.user_id = b.client_id or m.guest_id = b.guest_id) and m.kind = 'r24' and m.ref = b.id::text)
           limit 5000 loop
    perform public.notify_booking(r.id, 'r24'); n := n + 1;
  end loop;
  -- 7/11 · Bloque 5: sin el recordatorio de 2 h (r2) ni el saludo de cumpleaños (bday)
  return n;
end $$;

create or replace function public.refunds_expired_notice() returns trigger
language plpgsql security definer set search_path = public as $$
declare b record; why text;
begin
  why := case new.reason when 'slot_taken' then 'el horario ya no estaba libre cuando se acreditó tu pago'
                         when 'booking_unavailable' then 'el turno ya no estaba disponible cuando se acreditó tu pago'
                         when 'amount_short' then 'el pago no alcanzó para el turno'
                         when 'booking_past' then 'tu pago se acreditó después de la hora del turno'
                         when 'provider_suspended' then 'por ahora no está tomando reservas' end;
  if why is null or new.booking_id is null then return null; end if;
  select bk.id, bk.provider_id, bk.client_id, bk.guest_id, bk.status, p.id as pid, p.name, p.slug into b
    from public.bookings bk join public.providers p on p.id = bk.provider_id where bk.id = new.booking_id;
  if b.id is null or (b.client_id is null and b.guest_id is null) or b.status <> 'expired' then return null; end if;
  begin
  insert into public.client_messages (provider_id, user_id, guest_id, body, kind, ref)
  values (b.provider_id, b.client_id, case when b.client_id is null then b.guest_id end,
          left(case when new.reason = 'provider_suspended'
                    -- D43: el perfil no se ve mientras está suspendido: sin el link para reservar de nuevo
                    then 'No pudimos confirmar tu turno del ' || public.booking_when(b.id) || ' en ' || b.name || ': ' || why ||
                         '. Te devolvemos todo lo que pagaste (' || public.money_txt(new.amount) || '). Podés buscar otro profesional en TuTiempo.'
                    else 'No pudimos confirmar tu turno del ' || public.booking_when(b.id) || ' en ' || b.name || ': ' || why ||
                         '. Te devolvemos ' || public.money_txt(new.amount) || '. Si querés, reservá de nuevo: ' || public.provider_link(b.pid, b.slug) end, 600),
          'cancel', b.id::text)
  on conflict do nothing;
  exception when others then
    -- F3: el aviso no deshace la devolución
    if b.client_id is not null then raise; end if;
    raise warning 'refunds_expired_notice invitado: %', sqlerrm;
  end;
  return null;
end $$;

create or replace function public.payment_mp_update(p_payment_id text, p_status text, p_refunded int default 0,
                                                    p_status_detail text default null, p_raw jsonb default null,
                                                    p_provider bigint default null)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare pm record; r record; ours int; done_sum int; pend_sum int; n int := 0; reasons text[]; pay_id bigint; prov_name text; txt text;
        refd int := greatest(coalesce(p_refunded, 0), 0); nref text;
begin
  if p_status not in ('approved','refunded','cancelled','charged_back','in_mediation') then raise exception 'bad_status'; end if;
  select * into pm from public.payments where mp_payment_id = p_payment_id for update;
  if pm.id is null then
    -- aviso de un pago que no está registrado (por ejemplo, de antes del Bloque 1): queda para revisar
    if p_status = 'approved' then return jsonb_build_object('status', 'unknown_payment'); end if;
    insert into public.payments (mp_payment_id, provider_id, amount, mp_status, mp_status_detail, refunded_mp, outcome, review_reasons)
    values (p_payment_id, coalesce(p_provider, (select min(provider_id) from public.bookings where mp_payment_id = p_payment_id)),
            0, p_status, left(p_status_detail, 60), refd, 'review', array['unregistered_' || p_status])
    on conflict (mp_payment_id) do nothing returning id into pay_id;
    perform public.payment_log(pay_id, p_raw);
    return jsonb_build_object('status', 'review', 'payment', pay_id);
  end if;
  perform public.payment_log(pm.id, p_raw);
  select coalesce(sum(amount) filter (where status in ('done','resolved')), 0), coalesce(sum(amount) filter (where status in ('pending','failed')), 0)
    into done_sum, pend_sum from public.refunds where payment_id = pm.id;
  reasons := pm.review_reasons;
  select name into prov_name from public.providers where id = pm.provider_id;
  -- aviso nuevo por cada vez que pasa (un segundo reclamo del mismo pago es otro aviso)
  nref := p_payment_id || coalesce('#' || nullif((select count(*) from public.provider_notices
                                                  where provider_id = pm.provider_id and (ref = p_payment_id or ref like p_payment_id || '#%')), 0) + 1, '');

  if p_status = 'approved' then
    -- devolución parcial: tiene que coincidir con las de la app (hechas, o hechas + en curso)
    if refd > 0 and refd <> done_sum and refd <> done_sum + pend_sum and not ('partial_refund_mismatch' = any(reasons)) then
      reasons := array_append(reasons, 'partial_refund_mismatch');
    end if;
    update public.payments set mp_status = 'approved', refunded_mp = refd, mp_status_detail = left(p_status_detail, 60), review_reasons = reasons,
           outcome = case when cardinality(reasons) > cardinality(pm.review_reasons) then 'review' else outcome end,
           review_resolved_at = case when cardinality(reasons) > cardinality(pm.review_reasons) then null else review_resolved_at end,
           updated_at = now()
     where id = pm.id;
    return jsonb_build_object('status', 'ok', 'payment', pm.id);
  end if;
  if pm.mp_status = p_status then return jsonb_build_object('status', 'already_processed', 'payment', pm.id); end if;

  if p_status = 'in_mediation' then
    if not ('in_mediation' = any(reasons)) then reasons := array_append(reasons, 'in_mediation'); end if;
    insert into public.provider_notices (provider_id, kind, ref, body)
    values (pm.provider_id, 'mp_in_mediation', nref,
            'El cliente abrió un reclamo en Mercado Pago por el pago ' || p_payment_id || ' (' || public.money_txt(pm.amount) ||
            '). Respondelo desde tu cuenta de Mercado Pago. Tus turnos siguen como están.')
    on conflict do nothing;
    update public.payments set mp_status = p_status, mp_status_detail = left(p_status_detail, 60), review_reasons = reasons, outcome = 'review',
           review_resolved_at = null, review_resolved_by = null, updated_at = now()
     where id = pm.id;
    return jsonb_build_object('status', 'ok', 'payment', pm.id);
  end if;

  -- refunded / cancelled / charged_back: Mercado Pago ya le devolvió la plata al cliente.
  -- Si la app ya había pedido devolver todo, el aviso es la confirmación de esas devoluciones.
  ours := done_sum + pend_sum;
  if p_status = 'charged_back' and not ('charged_back' = any(reasons)) then reasons := array_append(reasons, 'charged_back'); end if;
  for r in select * from public.bookings where payment_id = pm.id and status = 'confirmed' and starts_at > now() order by starts_at for update loop
    update public.bookings set status = 'cancelled_refunded', hold_expires_at = null where id = r.id;
    perform public.stamp_refund(r.id);
    n := n + 1;
    if r.client_id is not null or r.guest_id is not null then
      txt := case when p_status = 'charged_back'
                  then 'Por el contracargo de tu pago en Mercado Pago, tu turno del ' || public.booking_when(r.id) || ' en ' || prov_name || ' quedó cancelado.'
                  else 'Mercado Pago te devolvió el pago, así que tu turno del ' || public.booking_when(r.id) || ' en ' || prov_name || ' quedó cancelado. Si querés, reservá de nuevo.' end;
      begin
        insert into public.client_messages (provider_id, user_id, guest_id, body, kind, ref)
        values (r.provider_id, r.client_id, case when r.client_id is null then r.guest_id end, left(txt, 600), 'cancel', r.id::text) on conflict do nothing;
      exception when others then
        -- F3: el aviso a un invitado no deshace el registro del pago
        if r.client_id is not null then raise; end if;
        raise warning 'payment_mp_update invitado: %', sqlerrm;
      end;
    end if;
  end loop;
  -- las devoluciones que la app tenía en curso: si cubrían todo el pago, son las que Mercado Pago acaba de informar (hechas);
  -- si no, ya no hacen falta (Mercado Pago devolvió el pago entero)
  for r in update public.refunds set status = case when ours >= pm.amount then 'done' else 'cancelled' end,
                  done_at = case when ours >= pm.amount then now() end,
                  last_error = case when ours >= pm.amount then null else 'Mercado Pago ya devolvió el pago (' || p_status || ')' end
            where payment_id = pm.id and status in ('pending','failed') returning booking_id, amount loop
    if r.booking_id is not null then
      update public.bookings set refund_pending = greatest(refund_pending - r.amount, 0) where id = r.booking_id;
    end if;
  end loop;
  if p_status = 'charged_back' or ours < pm.amount then
    insert into public.provider_notices (provider_id, kind, ref, body)
    values (pm.provider_id, case when p_status = 'charged_back' then 'mp_charged_back' else 'mp_refunded' end, nref,
            case when p_status = 'charged_back'
                 then 'El cliente pidió un contracargo del pago ' || p_payment_id || ' (' || public.money_txt(pm.amount) || ') a su banco.'
                 else 'El pago ' || p_payment_id || ' (' || public.money_txt(pm.amount) || ') se devolvió desde Mercado Pago.' end ||
            case when n > 0 then ' Se cancel' || case when n = 1 then 'ó 1 turno futuro' else 'aron ' || n || ' turnos futuros' end || ' de ese pago.' else '' end)
    on conflict do nothing;
  end if;
  update public.payments set mp_status = p_status, mp_status_detail = left(p_status_detail, 60), refunded_mp = greatest(refd, refunded_mp),
         review_reasons = reasons, outcome = case when cardinality(reasons) > 0 then 'review' else outcome end,
         review_resolved_at = case when p_status = 'charged_back' then null else review_resolved_at end, updated_at = now()
   where id = pm.id;
  return jsonb_build_object('status', 'ok', 'payment', pm.id, 'cancelled', n, 'ours', ours >= pm.amount);
end $$;

create or replace function public.booking_reassign(p_booking bigint, p_staff bigint) returns jsonb
language plpgsql security definer set search_path = public as $$
declare pid bigint := public.my_provider(); b record; s record; tz text; ls timestamp; le timestamp; nm text; body text; pname text;
        dias text[] := array['domingo','lunes','martes','miércoles','jueves','viernes','sábado'];
begin
  if pid is null then raise exception 'not_provider'; end if;
  select * into b from public.bookings where id = p_booking and provider_id = pid for update;
  if b.id is null or b.source not in ('app','manual') then raise exception 'not_found'; end if;
  if b.status <> 'confirmed' or b.starts_at <= now() then raise exception 'not_reassignable'; end if;
  -- el integrante de destino, trabado como en bookings_staff_guard (no se da de baja en el medio)
  select * into s from public.provider_staff where id = p_staff and provider_id = pid for share;
  if s.id is null then raise exception 'bad_staff'; end if;
  if s.id = b.staff_id then raise exception 'same_staff'; end if;
  if not s.active then raise exception 'staff_unavailable'; end if;
  if b.service_id is not null and not exists (select 1 from public.service_staff where service_id = b.service_id and staff_id = s.id) then
    raise exception 'staff_no_service';
  end if;
  -- dentro de una franja suya ese día (D68 (5)); los bloqueos y sus turnos los frena la restricción
  tz := public.provider_tz(pid); ls := b.starts_at at time zone tz; le := b.ends_at at time zone tz;
  if le::date <> ls::date or not exists (
       select 1 from public.staff_hours_of(s.id, extract(dow from ls)::int) h where ls::time >= h.opens and le::time <= h.closes) then
    raise exception 'outside_hours';
  end if;
  begin
    update public.bookings set staff_id = s.id where id = b.id;
  exception when exclusion_violation then raise exception 'slot_taken';
  end;
  insert into public.booking_staff_log (booking_id, from_staff, to_staff, by_user) values (b.id, b.staff_id, s.id, auth.uid());
  -- aviso al cliente de la app (D68 (6)), con el nombre como lo cargó el negocio (D68 (15))
  if b.source = 'app' and (b.client_id is not null or b.guest_id is not null) then
    nm := btrim(s.name);
    select name into pname from public.providers where id = pid;
    body := 'Tu turno del ' || dias[extract(dow from ls)::int + 1] || ' ' || extract(day from ls)::int || '/' || extract(month from ls)::int ||
            ' a las ' || to_char(ls, 'HH24:MI') || ' en ' || pname || ' ahora es con ' || nm || '. El horario no cambia.';
    insert into public.client_messages (provider_id, user_id, guest_id, body, kind, ref)
    values (pid, b.client_id, case when b.client_id is null then b.guest_id end, left(body, 600), 'reassign',
            b.id || '-' || s.id || '-' || floor(extract(epoch from clock_timestamp()) * 1000)::bigint)
    on conflict do nothing;
  end if;
  return jsonb_build_object('id', b.id, 'staff_id', s.id, 'notified', b.source = 'app' and (b.client_id is not null or b.guest_id is not null));
end $$;

create or replace function public.client_messages_email() returns trigger
language plpgsql security definer set search_path = public as $$
declare bid bigint; starts timestamptz;
begin
  if new.kind not in ('conf','r24','r2','rev','bday','cancel','reassign') then return null; end if;
  -- F3 (D71): el invitado, solo los de su reserva pagada (sin preferencias: no tiene cuenta)
  if new.guest_id is not null then
    if new.kind not in ('conf','r24','cancel','reassign') then return null; end if;
    select id, starts_at into bid, starts from public.bookings where id = public.message_booking_id(new.kind, new.ref);
    insert into public.email_outbox (message_id, user_id, guest_id, kind, booking_id, expires_at)
    values (new.id, null, new.guest_id, new.kind, bid,
            case when new.kind = 'r24' and starts is not null then starts else now() + interval '2 days' end)
    on conflict (message_id) do nothing;
    return null;
  end if;
  if public.email_optional(new.kind) and not coalesce((select email_notices from public.profiles where id = new.user_id), true) then
    return null;
  end if;
  select id, starts_at into bid, starts from public.bookings where id = public.message_booking_id(new.kind, new.ref);
  insert into public.email_outbox (message_id, user_id, kind, booking_id, expires_at)
  values (new.id, new.user_id, new.kind, bid,
          -- un recordatorio vale hasta que empieza el turno; el resto, dos días
          case when new.kind in ('r24','r2') and starts is not null then starts else now() + interval '2 days' end)
  on conflict (message_id) do nothing;
  return null;
end $$;

-- emails_due suma la columna guest (email-send arma con ella el enlace del invitado): cambia el tipo de retorno
drop function if exists public.emails_due(int);
create or replace function public.emails_due(p_limit int default 50)
returns table (id bigint, to_email text, subject text, body text, provider_name text, site_url text, optional boolean, for_provider boolean, guest boolean)
language plpgsql security definer set search_path = public as $$
declare r record; skip text; subj text; site text := (select s.site_url from public.app_settings s where s.id);
begin
  for r in select o.id, o.kind, o.expires_at, o.user_id, coalesce(m.body, n.body) as body, m.ref as mref, coalesce(pm.name, pn.name) as pname,
                  n.kind as nkind, n.ref as nref, n.provider_id as npid, pn.status as pstatus, (o.notice_id is not null) as to_provider,
                  coalesce(u.email, g.email) as email, case when o.guest_id is not null then g.created_at else u.email_confirmed_at end as email_confirmed_at,
                  o.guest_id, g.anonymized_at as g_gone, coalesce(pr.email_notices, true) as wants, coalesce(pr.email_bookings, true) as wants_bk,
                  b.status as bstatus, b.starts_at, b.staff_id as bstaff, b.provider_id as bpid, b.client_name,
                  b.starts_at at time zone public.provider_tz(b.provider_id) as lt
             from public.email_outbox o
             left join public.client_messages m on m.id = o.message_id
             left join public.providers pm on pm.id = m.provider_id
             left join public.provider_notices n on n.id = o.notice_id
             left join public.providers pn on pn.id = n.provider_id
             left join auth.users u on u.id = o.user_id
             left join public.booking_guests g on g.id = o.guest_id
             left join public.profiles pr on pr.id = o.user_id
             left join public.bookings b on b.id = o.booking_id
            where o.status = 'pending' and o.next_attempt_at <= now()
            order by o.next_attempt_at, o.id
            limit greatest(coalesce(p_limit, 50), 1)
            for update of o skip locked loop
    skip := case when not r.wants and public.email_optional(r.kind) then 'opt_out'
                 when r.kind in ('new_booking','client_cancel') and not r.wants_bk then 'opt_out'
                 when r.kind = 'new_booking' and (r.bstatus is distinct from 'confirmed' or r.starts_at <= now()) then 'stale'
                 when r.kind = 'client_cancel' and (r.bstatus is distinct from 'cancelled_client' or r.starts_at <= now()) then 'stale'
                 when r.email is null or r.email_confirmed_at is null then 'no_email'
                 -- F3 (D71): el invitado borró sus datos, o la reserva nunca se pagó
                 when r.guest_id is not null and (r.g_gone is not null or r.bstatus is null or r.bstatus = 'hold') then 'no_email'
                 when r.expires_at <= now() then 'stale'
                 when r.body is null or r.pname is null then 'stale'
                 when r.kind in ('r24','r2','conf','reassign') and (r.bstatus is distinct from 'confirmed' or r.starts_at <= now()) then 'stale'
                 -- F1 (D68 (6)): el turno ya cambió otra vez de integrante
                 when r.kind = 'reassign' and r.bstaff::text is distinct from split_part(r.mref, '-', 2) then 'stale'
                 when r.kind = 'account' and (r.pstatus = 'deleted' or (r.nkind = 'suspended') <> (r.pstatus = 'suspended')) then 'stale'
                 -- Etapa 1: los de Mercado Pago; «Volvé a conectar» no se manda si ya volvió a conectar
                 when r.kind in ('mp_linked','mp_reconnect') and r.pstatus = 'deleted' then 'stale'
                 when r.kind = 'mp_reconnect' and public.mp_connection_ok(r.npid) then 'stale'
            end;
    if skip is not null then
      update public.email_outbox set status = 'skipped', skip_reason = skip where email_outbox.id = r.id;
      continue;
    end if;
    subj := case r.kind
      when 'new_booking' then 'Nueva reserva: ' || public.booking_who(r.client_name) || ' · ' || public.push_when(r.starts_at, r.bpid)
      when 'client_cancel' then 'Se canceló una reserva: ' || public.booking_who(r.client_name) || ' · ' || public.push_when(r.starts_at, r.bpid)
      when 'mp_linked' then 'Se conectó otra cuenta de Mercado Pago a tu negocio'
      when 'mp_reconnect' then case when r.nref like 'renovar-%' then 'Revisá la conexión de tu cuenta de Mercado Pago'
                                    else 'Volvé a conectar tu cuenta de Mercado Pago' end
      when 'account' then case r.nkind when 'suspended' then 'Tu cuenta de TuTiempo está suspendida' else 'Tu cuenta de TuTiempo está activa de nuevo' end
      when 'conf' then 'Tu turno en ' || r.pname || ' quedó confirmado'
      when 'reassign' then 'Cambió quién te atiende en ' || r.pname
      when 'r24'  then 'Mañana tenés turno en ' || r.pname
      when 'r2'   then 'Hoy a las ' || to_char(r.lt, 'HH24:MI') || ' tenés turno en ' || r.pname
      when 'rev'  then '¿Qué tal tu turno en ' || r.pname || '?'
      when 'bday' then '¡Feliz cumpleaños de parte de ' || r.pname || '!'
      else case r.bstatus
             when 'cancelled_provider' then r.pname || ' canceló tu turno'
             when 'expired' then 'No pudimos confirmar tu turno en ' || r.pname
             else 'Tu turno en ' || r.pname || ' quedó cancelado' end
    end;
    update public.email_outbox set next_attempt_at = now() + interval '15 minutes' where email_outbox.id = r.id;
    id := r.id; to_email := r.email; subject := left(subj, 200); body := r.body; provider_name := r.pname; site_url := site;
    optional := r.guest_id is null and (public.email_optional(r.kind) or r.kind in ('new_booking','client_cancel')); for_provider := r.to_provider;
    guest := r.guest_id is not null;
    return next;
  end loop;
end $$;
revoke execute on function public.emails_due(int) from public, anon, authenticated;
grant execute on function public.emails_due(int) to service_role;

-- ---------- Clientes: la ficha del invitado (no por nombre) ----------
create or replace function public.mark_booking(p_booking bigint, p_status text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare b record; tz text; v_st int;
begin
  if p_status not in ('done','no_show') then raise exception 'bad_status'; end if;
  select * into b from public.bookings where id = p_booking for update;
  if b is null or not public.owns_provider(b.provider_id) then raise exception 'not_found'; end if;
  if b.status <> 'confirmed' or b.source = 'block' then raise exception 'bad_state'; end if;
  if b.starts_at > now() + interval '12 hours' then raise exception 'too_early'; end if;
  tz := public.provider_tz(b.provider_id);
  update public.bookings set status = p_status where id = b.id;
  if b.client_id is not null then perform public.link_client(b.provider_id, b.client_id, b.client_name); end if;
  if b.guest_id is not null then perform public.link_guest_client(b.guest_id); end if;
  update public.provider_clients c set
     visits = visits + (p_status = 'done')::int,
     no_shows = no_shows + (p_status = 'no_show')::int,
     total_spent = total_spent + case when p_status = 'done' then b.price else 0 end,
     last_visit = case when p_status = 'done' then (b.starts_at at time zone tz)::date else last_visit end
   where c.provider_id = b.provider_id
     and ((b.client_id is not null and c.user_id = b.client_id)
          or (b.guest_id is not null and c.id = (select g.provider_client_id from public.booking_guests g where g.id = b.guest_id))
          or (b.client_id is null and b.guest_id is null and lower(c.name) = lower(b.client_name)));
  -- tarjeta de sellos: cada servicio atendido de un cliente de la app suma 1 (el premio no suma)
  if p_status = 'done' and b.client_id is not null and b.source = 'app' and b.pay_method <> 'reward'
     and exists (select 1 from public.provider_settings where provider_id = b.provider_id and stamps_on)
     and exists (select 1 from public.services where id = b.service_id and provider_id = b.provider_id and stamp_goal is not null) then
    v_st := public.stamp_add(b.provider_id, b.client_id, b.service_id, 1, 'earn', b.id);
  end if;
  if p_status = 'done' then perform public.notify_booking(b.id, 'rev'); end if;
  return jsonb_build_object('status', p_status, 'to_collect', greatest(b.price - b.paid_mp - b.paid_wallet, 0), 'stamps', v_st);
end $$;

create or replace function public.undo_attendance(p_booking bigint, p_to text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare b record; tz text; st text; e record; prev date;
begin
  if p_to is null or p_to not in ('confirmed','no_show') then raise exception 'bad_status'; end if;
  select * into b from public.bookings where id = p_booking for update;
  if b.id is null or not public.owns_provider(b.provider_id) then raise exception 'not_found'; end if;
  if b.status <> 'done' or b.source = 'block' then raise exception 'bad_state'; end if;
  if public.booking_day_closed(b.provider_id, b.starts_at) then raise exception 'day_closed'; end if;
  st := public.attendance_stamp_state(b.id);
  if st = 'redeemed' then raise exception 'stamp_redeemed'; end if;
  if st = 'undo' then
    select * into e from public.loyalty_events where booking_id = b.id and kind = 'earn' order by id desc limit 1;
    perform public.stamp_add(e.provider_id, e.user_id, e.service_id, -e.delta, 'undo', b.id);
  end if;
  tz := public.provider_tz(b.provider_id);
  update public.bookings set status = p_to, rest_parts = null, rest_method = null where id = b.id;
  -- la última visita anterior de ese cliente (sin este turno)
  select max((x.starts_at at time zone tz)::date) into prev from public.bookings x
   where x.provider_id = b.provider_id and x.status = 'done' and x.id <> b.id
     and ((b.client_id is not null and x.client_id = b.client_id)
          or (b.guest_id is not null and x.guest_id in (select g2.id from public.booking_guests g2
                where g2.provider_client_id = (select g.provider_client_id from public.booking_guests g where g.id = b.guest_id)))
          or (b.client_id is null and b.guest_id is null and x.guest_id is null and lower(x.client_name) = lower(b.client_name)));
  update public.provider_clients c set
     visits = greatest(visits - 1, 0),
     no_shows = no_shows + (p_to = 'no_show')::int,
     total_spent = greatest(total_spent - b.price, 0),
     last_visit = case when last_visit = (b.starts_at at time zone tz)::date then prev else last_visit end
   where c.provider_id = b.provider_id
     and ((b.client_id is not null and c.user_id = b.client_id)
          or (b.guest_id is not null and c.id = (select g.provider_client_id from public.booking_guests g where g.id = b.guest_id))
          or (b.client_id is null and b.guest_id is null and lower(c.name) = lower(b.client_name)));
  return jsonb_build_object('status', p_to, 'stamp', st);
end $$;

create or replace function public.link_client(pid bigint, uid uuid, nm text) returns void
language plpgsql security definer set search_path = public as $$
begin
  if uid is null then return; end if;
  -- F3: la ficha de un invitado no la toma una cuenta por tener el mismo nombre
  update public.provider_clients set user_id = uid where provider_id = pid and user_id is null and lower(name) = lower(nm)
    and not exists (select 1 from public.booking_guests g where g.provider_client_id = provider_clients.id)
    and not exists (select 1 from public.provider_clients x where x.provider_id = pid and x.user_id = uid);
  if not exists (select 1 from public.provider_clients where provider_id = pid and user_id = uid) then
    insert into public.provider_clients (provider_id, user_id, name)
    values (pid, uid, coalesce(nm, 'Cliente') || case when exists (select 1 from public.provider_clients where provider_id = pid and lower(name) = lower(coalesce(nm,'Cliente'))) then ' (' || left(uid::text, 4) || ')' else '' end);
  end if;
end $$;

-- block_days: el invitado figura como de la app (le llega el aviso por email)
create or replace function public.block_days(p_from date, p_to date, p_reason text default 'Vacaciones', p_staff bigint default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare pid bigint := public.my_provider(); tz text; d date; o time; c time; r record; why text; lst jsonb := '[]'; nb int := 0; today date;
        pieces tstzmultirange; piece tstzrange;
begin
  if pid is null then raise exception 'not_provider'; end if;
  tz := public.provider_tz(pid); today := (now() at time zone tz)::date;
  if p_from is null or p_to is null or p_to < p_from then raise exception 'bad_range'; end if;
  if p_from < today then raise exception 'past_days'; end if;
  if p_to - p_from > 92 then raise exception 'range_too_long'; end if;
  if p_staff is not null then
    if not exists (select 1 from public.provider_staff where id = p_staff and provider_id = pid) then raise exception 'bad_staff'; end if;
    perform 1 from public.provider_staff where id = p_staff for update;   -- nadie le reserva en el medio
    -- D68 (4): con turnos confirmados en esos días, primero reasignarlos o cancelarlos
    select coalesce(jsonb_agg(jsonb_build_object('id', b.id, 'starts_at', b.starts_at, 'service', b.service_name,
                                                 'client', b.client_name, 'app', b.source = 'app') order by b.starts_at), '[]')
      into lst
      from public.bookings b
     where b.provider_id = pid and b.staff_id = p_staff and b.source in ('app','manual') and b.status = 'confirmed'
       and b.starts_at >= p_from::timestamp at time zone tz and b.starts_at < (p_to + 1)::timestamp at time zone tz;
    if jsonb_array_length(lst) > 0 then raise exception 'staff_has_bookings' using detail = lst::text; end if;
  end if;
  why := '🏖️ ' || left(coalesce(nullif(btrim(regexp_replace(coalesce(p_reason, ''), '[[:cntrl:]<>]', '', 'g')), ''), 'Día libre'), 40);
  for d in select g::date from generate_series(p_from, p_to, interval '1 day') g loop
    if p_staff is null then
      select min(x.opens), max(x.closes) into o, c from (
        select opens, closes from public.provider_hours where provider_id = pid and dow = extract(dow from d)::int
        union all
        select h.opens, h.closes from public.provider_staff s cross join lateral public.staff_hours_of(s.id, extract(dow from d)::int) h
         where s.provider_id = pid and s.active and s.own_hours) x;
    else
      select min(opens), max(closes) into o, c from public.staff_hours_of(p_staff, extract(dow from d)::int);
    end if;
    if o is null then continue; end if;                                   -- ese día no atiende
    -- ya cerrado ese día: por el local, o (las del integrante) por él
    if exists (select 1 from public.bookings where provider_id = pid and source = 'block' and coalesce(service_name, '') like '🏖️%'
               and staff_id is not distinct from p_staff
               and starts_at >= d::timestamp at time zone tz and starts_at < (d + 1)::timestamp at time zone tz) then continue; end if;
    if p_staff is not null and exists (
         select 1 from public.bookings where provider_id = pid and source = 'block' and coalesce(service_name, '') like '🏖️%'
            and staff_id is null and status = 'confirmed' and starts_at >= d::timestamp at time zone tz and starts_at < (d + 1)::timestamp at time zone tz) then
      -- el local ya está cerrado ese día: sus vacaciones quedan guardadas (dormidas, 'expired') y valen si el local reabre
      insert into public.bookings (provider_id, client_name, service_name, source, status, starts_at, ends_at, price, staff_id)
      values (pid, 'Día bloqueado', why, 'block', 'expired', (d + o) at time zone tz, (d + c) at time zone tz, 0, p_staff);
      nb := nb + 1;
      continue;
    end if;
    if p_staff is not null then
      -- F1 (D68 (4)): las de un integrante no cancelan nada (ya se verificó que no tiene confirmados); sus reservas en
      -- pago vencen y el bloqueo cubre su horario sin pisar los bloqueos del local ni lo que ya atendió hoy
      update public.bookings set status = 'expired', hold_expires_at = now() - interval '1 second'
       where provider_id = pid and staff_id = p_staff and status = 'hold'
         and starts_at >= d::timestamp at time zone tz and starts_at < (d + 1)::timestamp at time zone tz;
      delete from public.bookings where provider_id = pid and source = 'block' and staff_id = p_staff
         and starts_at >= d::timestamp at time zone tz and starts_at < (d + 1)::timestamp at time zone tz;
      select tstzmultirange(tstzrange((d + o) at time zone tz, (d + c) at time zone tz, '[)'))
             - coalesce(range_agg(b.during), '{}'::tstzmultirange)
        into pieces
        from public.bookings b
       where b.provider_id = pid and (b.staff_id is null or b.staff_id = p_staff) and b.status in ('hold','confirmed','done')
         and b.during && tstzrange((d + o) at time zone tz, (d + c) at time zone tz, '[)');
      for piece in select unnest(pieces) loop
        insert into public.bookings (provider_id, client_name, service_name, source, status, starts_at, ends_at, price, staff_id)
        values (pid, 'Día bloqueado', why, 'block', 'confirmed', lower(piece), upper(piece), 0, p_staff);
      end loop;
      nb := nb + 1;
      continue;
    end if;
    for r in select b.id, b.client_id, b.guest_id, b.client_name, b.service_name, b.starts_at, b.source, b.status, b.paid_mp + b.paid_wallet as paid,
                    coalesce(nullif(b.client_phone, ''), (select nullif(pc.phone, '') from public.provider_clients pc where pc.provider_id = pid and pc.user_id = b.client_id limit 1),
                             (select nullif(pf.phone, '') from public.profiles pf where pf.id = b.client_id)) as tel
             from public.bookings b
             where b.provider_id = pid and b.source in ('app','manual') and b.status in ('confirmed','hold')
               and b.starts_at >= d::timestamp at time zone tz and b.starts_at < (d + 1)::timestamp at time zone tz
             order by b.starts_at loop
      if r.status = 'hold' then
        update public.bookings set status = 'expired', hold_expires_at = now() - interval '1 second' where id = r.id;   -- no estaba pagado
        continue;
      end if;
      -- sin devolución automática: el prestador se encarga (devuelve la seña o reprograma)
      update public.bookings set status = 'cancelled_provider', refund_pending = 0, hold_expires_at = null,
             settle_by_provider = (r.source = 'app' and r.paid > 0) where id = r.id;
      perform public.stamp_refund(r.id);
      if r.source = 'app' then perform public.notify_booking(r.id, 'cancel'); end if;
      lst := lst || jsonb_build_object('id', r.id, 'name', r.client_name, 'service', r.service_name, 'day', to_char(d, 'YYYY-MM-DD'),
                                       'time', to_char(r.starts_at at time zone tz, 'HH24:MI'), 'app', r.client_id is not null or r.guest_id is not null, 'tel', r.tel, 'paid', r.paid);
    end loop;
    -- las vacaciones de un integrante no se borran: quedan dormidas ('expired', fuera de la no superposición) mientras el
    -- local esté cerrado, y bookings_block_reopen las vuelve a activar si el local reabre ese día
    update public.bookings set status = 'expired'
     where provider_id = pid and source = 'block' and staff_id is not null and status = 'confirmed'
       and coalesce(service_name, '') like '🏖️%' and starts_at >= d::timestamp at time zone tz and starts_at < (d + 1)::timestamp at time zone tz;
    delete from public.bookings where provider_id = pid and source = 'block'
       and not (staff_id is not null and coalesce(service_name, '') like '🏖️%')
       and starts_at >= d::timestamp at time zone tz and starts_at < (d + 1)::timestamp at time zone tz;
    -- H39: lo que ya se atendió ese día (o lo que siga ocupando un carril) queda; el 🏖️ del local cubre el resto, en partes
    select tstzmultirange(tstzrange((d + o) at time zone tz, (d + c) at time zone tz, '[)'))
           - coalesce(range_agg(b.during), '{}'::tstzmultirange)
      into pieces
      from public.bookings b
     where b.provider_id = pid and b.status in ('hold','confirmed','done')
       and b.during && tstzrange((d + o) at time zone tz, (d + c) at time zone tz, '[)');
    for piece in select unnest(pieces) loop
      insert into public.bookings (provider_id, client_name, service_name, source, status, starts_at, ends_at, price)
      values (pid, 'Día bloqueado', why, 'block', 'confirmed', lower(piece), upper(piece), 0);
    end loop;
    nb := nb + 1;
  end loop;
  return jsonb_build_object('blocked', nb, 'cancelled', lst);
end $$;

create or replace function public.daily_cleanup() returns jsonb
language plpgsql security definer set search_path = public as $$
declare n_states int; n_events int; n_emails int; n_push int; n_subs int; n_guests jsonb;
begin
  delete from public.mp_oauth_states where created_at < now() - interval '1 day';
  get diagnostics n_states = row_count;
  delete from public.mp_webhook_events e
   where e.created_at < now() - interval '180 days'
     and not exists (select 1 from public.payments p where p.mp_payment_id = e.mp_payment_id
                     and p.outcome = 'review' and p.review_resolved_at is null);
  get diagnostics n_events = row_count;
  delete from public.email_outbox where status in ('sent','skipped','failed') and created_at < now() - interval '90 days';
  get diagnostics n_emails = row_count;
  delete from public.push_outbox where status in ('sent','skipped','failed') and created_at < now() - interval '30 days';
  get diagnostics n_push = row_count;
  delete from public.push_subscriptions where first_failure_at < now() - interval '30 days';
  get diagnostics n_subs = row_count;
  n_guests := public.guests_purge();   -- F3 (D71)
  return jsonb_build_object('guests', n_guests, 'oauth_states', n_states, 'webhook_events', n_events, 'emails', n_emails, 'push', n_push, 'push_devices', n_subs);
end $$;

-- ---------- La reserva del invitado (solo la Edge Function guest-booking, con la clave del servidor) ----------
create or replace function public.guest_book(p_request uuid, p_service bigint, p_start timestamptz, p_pay text, p_addons bigint[],
                                             p_intake jsonb, p_first text, p_last text, p_phone text, p_email text,
                                             p_staff bigint default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare pid bigint; fn text; ln text; ph text; em text; ek text; g record; gid bigint; res jsonb; cap int; ids bigint[];
begin
  if p_request is null then raise exception 'bad_request'; end if;
  if not public.guests_enabled() then raise exception 'guests_off'; end if;
  select s.provider_id into pid from public.services s where s.id = p_service and s.active;
  if pid is null then raise exception 'service_not_found'; end if;
  if not coalesce((select guests_ok from public.provider_settings where provider_id = pid), false) then raise exception 'guests_off'; end if;
  -- los datos (la app valida lo mismo; acá manda la base)
  fn := btrim(regexp_replace(coalesce(p_first, ''), '[[:cntrl:]<>]', '', 'g'));
  ln := btrim(regexp_replace(coalesce(p_last, ''), '[[:cntrl:]<>]', '', 'g'));
  if char_length(fn) not between 1 and 40 or char_length(ln) not between 1 and 40 then raise exception 'bad_guest_name'; end if;
  ph := regexp_replace(coalesce(p_phone, ''), '[^0-9]', '', 'g');
  if ph !~ '^[0-9]{8,15}$' then raise exception 'bad_guest_phone'; end if;
  em := btrim(coalesce(p_email, ''));
  if char_length(em) > 254 or em !~ '^[^@[:space:]<>]+@[^@[:space:]<>]+\.[^@[:space:]<>]+$' then raise exception 'bad_guest_email'; end if;
  ek := public.guest_email_key(em);
  -- la seña siempre por Mercado Pago (el resto, en efectivo si el negocio lo acepta); sin sellos (son de una cuenta)
  if coalesce(p_pay, 'mp') not in ('mp','cash') then raise exception 'bad_pay'; end if;

  -- el mismo intento otra vez (la app reintenta): los mismos turnos, un enlace nuevo, sin gastar los topes
  select * into g from public.booking_guests where request_id = p_request;
  if g.id is not null then
    if g.provider_id <> pid or g.anonymized_at is not null or g.email is distinct from em or g.phone is distinct from ph
       or g.first_name is distinct from fn or g.last_name is distinct from ln then
      raise exception 'bad_request';
    end if;
    ids := array(select id from public.bookings where guest_id = g.id and status = 'hold' and hold_expires_at > now() order by starts_at);
    if cardinality(ids) = 0 then raise exception 'hold_expired'; end if;
    return jsonb_build_object('status', 'pending_payment', 'booking_ids', to_jsonb(ids),
      'amount_due', (select sum(deposit + client_fee + mp_fee) from public.bookings where id = any(ids)),
      'hold_expires_at', (select min(hold_expires_at) from public.bookings where id = any(ids)),
      'repeat', true, 'guest_token', public.guest_link_issue(g.id));
  end if;

  -- D33 (D71): el email de una cuenta de negocio, con la misma respuesta que el tope (no dice qué cuenta es)
  if exists (select 1 from auth.users u join public.providers p on p.owner_id = u.id
              where lower(u.email) = lower(em) and p.status <> 'deleted') then
    raise exception 'guest_limit';
  end if;

  -- topes (D51, D71), siempre en este orden para no trabarse entre sí
  perform pg_advisory_xact_lock(hashtextextended('tt-guest-p:' || pid, 0));
  perform pg_advisory_xact_lock(hashtextextended('tt-guest-mail:' || ek, 0));
  perform pg_advisory_xact_lock(hashtextextended('tt-guest-tel:' || ph, 0));
  if (select count(distinct g2.id) from public.booking_guests g2 join public.bookings b on b.guest_id = g2.id
       where g2.email_key = ek and b.status = 'hold' and b.hold_expires_at > now()) >= 2
     or (select count(distinct g2.id) from public.booking_guests g2 join public.bookings b on b.guest_id = g2.id
          where g2.phone = ph and b.status = 'hold' and b.hold_expires_at > now()) >= 2
     or (select count(*) from public.booking_guests where email_key = ek and created_at > now() - interval '24 hours') >= 6
     or (select count(*) from public.booking_guests where phone = ph and created_at > now() - interval '24 hours') >= 6 then
    raise exception 'guest_limit';
  end if;
  -- por negocio: 3, más 1 por cada integrante activo además de la titular, hasta 8
  cap := least(8, 3 + greatest((select count(*) from public.provider_staff where provider_id = pid and active)::int - 1, 0));
  if (select count(distinct b.guest_id) from public.bookings b
       where b.provider_id = pid and b.guest_id is not null and b.status = 'hold' and b.hold_expires_at > now()) >= cap then
    raise exception 'guest_limit';
  end if;

  insert into public.booking_guests (provider_id, request_id, first_name, last_name, phone, email, email_key)
  values (pid, p_request, fn, ln, ph, em, ek) returning id into gid;
  res := public.book_slot_core(null, gid, left(fn || ' ' || ln, 80), ph, true, p_service, p_start, 0, 0,
                               coalesce(p_pay, 'mp'), p_addons, p_intake, p_staff);
  return res || jsonb_build_object('guest_token', public.guest_link_issue(gid));
end $$;
revoke all on function public.guest_book(uuid, bigint, timestamptz, text, bigint[], jsonb, text, text, text, text, bigint) from public, anon, authenticated;
grant execute on function public.guest_book(uuid, bigint, timestamptz, text, bigint[], jsonb, text, text, text, text, bigint) to service_role;

-- ---------- Con el enlace: ver, cancelar, pagar, borrar los datos ----------
-- volatile: abrir un enlace del email marca el email como comprobado (solo la primera vez)
create or replace function public.guest_reservation(p_token text) returns jsonb
language plpgsql volatile security definer set search_path = public as $$
declare gid bigint := public.guest_of_token(p_token); g record; p record; tz text;
begin
  if gid is null then return null; end if;
  select * into g from public.booking_guests where id = gid;
  update public.booking_guests set email_verified_at = now()
   where id = gid and email_verified_at is null
     and exists (select 1 from public.guest_links where token_hash = public.guest_token_hash(p_token) and via = 'email');
  -- D43, borrado: con el negocio suspendido o borrado, el invitado igual ve y cancela su turno
  select id, name, slug, address, status into p from public.providers where id = g.provider_id;
  tz := public.provider_tz(g.provider_id);
  return jsonb_build_object(
    'first_name', g.first_name,
    'email', regexp_replace(g.email, '^(.)[^@]*(@.*)$', '\1•••\2'),
    'provider', jsonb_build_object('id', p.id, 'name', p.name, 'slug', p.slug, 'address', p.address, 'active', p.status = 'active',
      'phone', (select pp.phone from public.provider_private pp where pp.provider_id = p.id
                 and exists (select 1 from public.bookings b where b.guest_id = gid and b.status in ('confirmed','done')))),
    'bookings', coalesce((select jsonb_agg(jsonb_build_object(
        'id', b.id, 'service', b.service_name, 'staff_name', nullif(btrim(s.name), ''),
        'starts_at', b.starts_at, 'ends_at', b.ends_at,
        'day', to_char(b.starts_at at time zone tz, 'YYYY-MM-DD'), 'time', to_char(b.starts_at at time zone tz, 'HH24:MI'),
        'status', b.status, 'price', b.price, 'deposit', b.deposit, 'paid', b.paid_mp + b.paid_wallet,
        'rest', greatest(b.price - b.paid_mp - b.paid_wallet, 0), 'pay_method', b.pay_method,
        'amount_due', b.deposit + b.client_fee + b.mp_fee,
        'hold_expires_at', case when b.status = 'hold' then b.hold_expires_at end,
        'can_cancel', (b.status = 'confirmed' and b.starts_at > now()) or (b.status = 'hold' and b.hold_expires_at > now()),
        'can_pay', b.status = 'hold' and b.hold_expires_at > now() and p.status = 'active') order by b.starts_at)
      from public.bookings b left join public.provider_staff s on s.id = b.staff_id where b.guest_id = gid), '[]'::jsonb));
end $$;

create or replace function public.guest_cancel(p_token text, p_booking bigint) returns jsonb
language plpgsql security definer set search_path = public as $$
declare gid bigint := public.guest_of_token(p_token); b public.bookings; res jsonb; pname text;
begin
  if gid is null then raise exception 'not_found'; end if;
  select * into b from public.bookings where id = p_booking and guest_id = gid for update;
  if b.id is null then raise exception 'not_found'; end if;
  res := public.cancel_client_core(b);
  -- D71: la constancia por email (solo de un turno pagado: el que soltó un horario sin pagar no recibe nada)
  if res ->> 'status' = 'cancelled' then
    begin
      select name into pname from public.providers where id = b.provider_id;
      insert into public.client_messages (provider_id, user_id, guest_id, body, kind, ref)
      values (b.provider_id, null, gid,
              left('Cancelaste tu turno del ' || public.booking_when(b.id) || ' en ' || pname || '.'
                   || case when b.paid_mp + b.paid_wallet > 0 then ' La seña no se devuelve (' || public.money_txt(b.paid_mp + b.paid_wallet) || ').' else '' end, 600),
              'cancel', b.id::text)
      on conflict do nothing;
    exception when others then
      raise warning 'guest_cancel aviso: %', sqlerrm;
    end;
  end if;
  return res;
end $$;

-- «Pagar la seña» desde el enlace: los turnos que esperan el pago (nada si se acaba de abrir un cobro: 15 s)
create or replace function public.guest_hold_ids(p_token text) returns bigint[]
language plpgsql security definer set search_path = public as $$
declare gid bigint := public.guest_of_token(p_token); ids bigint[];
begin
  if gid is null then return null; end if;
  ids := array(select id from public.bookings where guest_id = gid and status = 'hold' and hold_expires_at > now() order by starts_at);
  if cardinality(ids) = 0 then return null; end if;
  if exists (select 1 from public.mp_checkouts c where c.booking_ids && ids and c.created_at > now() - interval '15 seconds') then
    return null;
  end if;
  return ids;
end $$;

-- no se pudo abrir el cobro: se sueltan todos los horarios de esa reserva
create or replace function public.guest_release(p_guest bigint) returns int
language plpgsql security definer set search_path = public as $$
declare n int;
begin
  update public.bookings set status = 'expired', hold_expires_at = now() - interval '1 second'
   where guest_id = p_guest and status = 'hold' and mp_preference_id is null;
  get diagnostics n = row_count;
  return n;
end $$;

-- email-send: el enlace de una fila de la cola (el token lo calcula la Edge Function con su secreto; acá, su hash)
create or replace function public.guest_email_link(p_outbox bigint, p_hash text) returns boolean
language plpgsql security definer set search_path = public as $$
declare gid bigint;
begin
  if p_hash !~ '^[0-9a-f]{64}$' then raise exception 'bad_hash'; end if;
  select guest_id into gid from public.email_outbox where id = p_outbox;
  if gid is null then raise exception 'not_found'; end if;
  insert into public.guest_links (guest_id, token_hash, via, outbox_id, expires_at)
  values (gid, p_hash, 'email', p_outbox, public.guest_link_expiry(gid))
  on conflict (outbox_id) do nothing;
  return exists (select 1 from public.guest_links where outbox_id = p_outbox and token_hash = p_hash);
end $$;

-- anonimizar: sin datos de contacto, «Cliente eliminado» en la agenda y los enlaces cerrados
create or replace function public.guest_anonymize(p_guest bigint) returns void
language plpgsql security definer set search_path = public as $$
begin
  update public.booking_guests set first_name = null, last_name = null, phone = null, email = null, email_key = null,
         anonymized_at = now() where id = p_guest and anonymized_at is null;
  update public.bookings set client_name = 'Cliente eliminado', client_phone = null where guest_id = p_guest;
  update public.guest_links set revoked_at = now() where guest_id = p_guest and revoked_at is null;
end $$;

-- D71: el invitado borra sus datos desde el enlace (no con turnos por delante: primero se cancelan)
create or replace function public.guest_forget(p_token text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare gid bigint := public.guest_of_token(p_token);
begin
  if gid is null then raise exception 'not_found'; end if;
  if exists (select 1 from public.bookings where guest_id = gid and starts_at > now()
              and (status = 'confirmed' or (status = 'hold' and hold_expires_at > now()))) then
    raise exception 'has_bookings';
  end if;
  perform public.guest_anonymize(gid);
  return jsonb_build_object('status', 'forgotten');
end $$;

-- D71: limpieza diaria. Enlaces vencidos hace más de 30 días; invitados a los 180 días de su último turno
create or replace function public.guests_purge() returns jsonb
language plpgsql security definer set search_path = public as $$
declare r record; n_links int; n_guests int := 0;
begin
  delete from public.guest_links where expires_at < now() - interval '30 days';
  get diagnostics n_links = row_count;
  for r in select g.id from public.booking_guests g
            where g.anonymized_at is null and g.created_at < now() - interval '180 days'
              and coalesce((select max(b.ends_at) from public.bookings b where b.guest_id = g.id), g.created_at) < now() - interval '180 days'
            limit 5000 loop
    perform public.guest_anonymize(r.id);
    n_guests := n_guests + 1;
  end loop;
  return jsonb_build_object('links', n_links, 'guests', n_guests);
end $$;

-- la ficha del invitado en Clientes del negocio, al confirmarse el turno: la misma si coinciden nombre y celular
create or replace function public.link_guest_client(p_guest bigint) returns bigint
language plpgsql security definer set search_path = public as $$
declare g record; nm text; cid bigint;
begin
  select * into g from public.booking_guests where id = p_guest;
  if g.id is null or g.anonymized_at is not null then return null; end if;
  if g.provider_client_id is not null and exists (select 1 from public.provider_clients where id = g.provider_client_id) then
    return g.provider_client_id;
  end if;
  nm := left(g.first_name || ' ' || g.last_name, 80);
  select c.id into cid from public.provider_clients c
   where c.provider_id = g.provider_id and c.user_id is null and lower(c.name) = lower(nm)
     and regexp_replace(coalesce(c.phone, ''), '[^0-9]', '', 'g') = g.phone
   limit 1;
  if cid is null then
    insert into public.provider_clients (provider_id, name, phone)
    values (g.provider_id,
            nm || case when exists (select 1 from public.provider_clients where provider_id = g.provider_id and lower(name) = lower(nm))
                       then ' (' || right(g.phone, 4) || ')' else '' end,
            g.phone)
    on conflict do nothing
    returning id into cid;
  end if;
  if cid is not null then update public.booking_guests set provider_client_id = cid where id = g.id; end if;
  return cid;
end $$;
create or replace function public.bookings_guest_client() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.guest_id is not null and new.status = 'confirmed' and old.status is distinct from 'confirmed' then
    begin
      perform public.link_guest_client(new.guest_id);
    exception when others then
      raise warning 'link_guest_client: %', sqlerrm;
    end;
  end if;
  return null;
end $$;
drop trigger if exists bookings_guest_client on public.bookings;
create trigger bookings_guest_client after update of status on public.bookings
  for each row execute function public.bookings_guest_client();

revoke all on function public.guest_reservation(text), public.guest_cancel(text, bigint), public.guest_forget(text),
  public.guest_hold_ids(text), public.guest_release(bigint), public.guest_email_link(bigint, text), public.guest_anonymize(bigint),
  public.guests_purge(), public.link_guest_client(bigint), public.bookings_guest_client() from public, anon, authenticated;
-- con el enlace, sin sesión (el token es la autorización; nunca el id del turno)
grant execute on function public.guest_reservation(text), public.guest_cancel(text, bigint), public.guest_forget(text) to anon, authenticated;
grant execute on function public.guest_hold_ids(text), public.guest_release(bigint), public.guest_email_link(bigint, text) to service_role;
