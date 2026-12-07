-- =====================================================================
-- TuTiempo · Bloque 3d (D49, D55, D57, D58; R-C1 en _shared/preferencia.ts): cuentas secundarias de Mercado Pago.
-- Salen APAGADAS (app_settings.secondary_accounts_on = false, D58): con el interruptor apagado nada cambia para nadie
-- (todas las señas van a la principal, como hoy) y no se puede conectar una secundaria.
-- - La principal es la cuenta de la dueña (mp_accounts.is_primary; una sola activa por negocio, mp_accounts_one_active).
--   Cada secundaria es de un integrante (mp_assignments: qué integrante tiene cada cuenta; nunca mp_accounts.staff_id),
--   la conecta él con el link que le pasa la dueña (mp-oauth con el integrante) y cobra recién cuando la dueña la confirma
--   (mp_confirm, F2-10 b). Una secundaria activa por integrante.
-- - charge_account_for (la única que decide la cuenta que cobra, D50): el turno con un integrante que tiene su secundaria
--   activa, confirmada y con llave → esa cuenta; si no, la principal (null). Quien atiende y quien cobra son la misma
--   persona (D55, D56). Integrante sin cuenta que cobre: sus señas van a la principal y la dueña recibe el aviso mp_staff
--   una vez por integrante y por mes (D57).
-- - El precio sale del plazo del negocio, igual para todas las cuentas (F2-7 queda para Bruno: ver docs/01-decisiones.md).
-- - checkout_open: una sola cuenta por cobro y la del turno. confirm_payment_core: si cobró otra cuenta, confirma igual y
--   va a revisar (account_mismatch). Las funciones que esperaban «la activa» miran solo la principal.
-- - Guardas: no se desconecta la secundaria con turnos pagados a futuro en esa cuenta (account_has_paid_bookings) ni se
--   da de baja al integrante con turnos pagados a futuro en su cuenta (staff_has_paid_bookings).
-- Idempotente; no borra datos.
-- =====================================================================

alter table public.app_settings add column if not exists secondary_accounts_on boolean not null default false;

create or replace function public.secondary_accounts_enabled() returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce((select secondary_accounts_on from public.app_settings where id), false)
$$;
create or replace function public.admin_set_secondary_accounts(p_on boolean) returns boolean
language plpgsql security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'forbidden'; end if;
  update public.app_settings set secondary_accounts_on = coalesce(p_on, false), updated_at = now() where id;
  return coalesce(p_on, false);
end $$;
revoke execute on function public.secondary_accounts_enabled(), public.admin_set_secondary_accounts(boolean) from public, anon;
grant execute on function public.secondary_accounts_enabled() to anon, authenticated;
grant execute on function public.admin_set_secondary_accounts(boolean) to authenticated;

-- ---------- Cuentas: la principal y las secundarias ----------
alter table public.mp_accounts add column if not exists is_primary boolean not null default true;
alter table public.mp_accounts add column if not exists confirmed_at timestamptz;   -- secundaria: cuándo la confirmó la dueña
alter table public.mp_accounts add column if not exists confirmed_by uuid;
-- una sola principal activa por negocio. Mismo nombre que el índice de antes (que era «una sola activa»): así, al volver a
-- correr TODO_EN_UNO.sql, el «create unique index if not exists» viejo no lo vuelve a crear con la regla de antes
drop index if exists public.mp_accounts_one_active;
create unique index mp_accounts_one_active on public.mp_accounts (provider_id) where status = 'active' and is_primary;

-- de quién es cada secundaria (la cuenta queda ligada al integrante aunque después se desconecte: historial de cobros)
create table if not exists public.mp_assignments (
  mp_account_id bigint primary key references public.mp_accounts(id) on delete cascade,
  staff_id      bigint not null,
  provider_id   bigint not null,
  created_at    timestamptz not null default now(),
  foreign key (staff_id, provider_id) references public.provider_staff(id, provider_id) on delete cascade
);
create index if not exists mp_assignments_staff on public.mp_assignments (staff_id);
alter table public.mp_assignments enable row level security;
revoke all on public.mp_assignments from public, anon, authenticated;
grant select, insert, update, delete on public.mp_assignments to service_role;

-- la cuenta y el integrante de una secundaria tienen que ser del mismo negocio, y la principal no tiene integrante
create or replace function public.mp_assignment_check() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if not exists (select 1 from public.mp_accounts a where a.id = new.mp_account_id and a.provider_id = new.provider_id and not a.is_primary) then
    raise exception 'bad_assignment';
  end if;
  return new;
end $$;
revoke all on function public.mp_assignment_check() from public, anon, authenticated;
drop trigger if exists mp_assignment_check on public.mp_assignments;
create trigger mp_assignment_check before insert or update on public.mp_assignments
  for each row execute function public.mp_assignment_check();

alter table public.mp_oauth_states add column if not exists staff_id bigint;   -- conexión de la secundaria de un integrante

alter table public.mp_account_log drop constraint if exists mp_account_log_action_check;
alter table public.mp_account_log add constraint mp_account_log_action_check
  check (action in ('connect','reconnect','change','disconnect','error','expired','save_failed',
                    'staff_connect','staff_reconnect','staff_confirm','staff_disconnect'));

-- aviso nuevo para la dueña: una secundaria conectada que falta confirmar, o un integrante cuyas señas van a su cuenta
alter table public.provider_notices drop constraint if exists provider_notices_kind_check;
alter table public.provider_notices add constraint provider_notices_kind_check
  check (kind in ('mp_refunded','mp_charged_back','mp_in_mediation','mp_reconnect','mp_cost','mp_connect','new_follower','mp_term','holiday',
                  'suspended','reactivated','holiday_bookings','new_booking','client_cancel','mp_linked','mp_staff'));

-- la secundaria activa de un integrante (puede faltar confirmarla)
create or replace function public.staff_account(p_staff bigint) returns bigint
language sql stable security definer set search_path = public as $$
  select a.id from public.mp_assignments m join public.mp_accounts a on a.id = m.mp_account_id
   where m.staff_id = p_staff and a.status = 'active' and not a.is_primary
   order by a.connected_at desc, a.id desc limit 1
$$;
-- una cuenta que puede crear cobros: activa, con llave vigente y, si es secundaria, confirmada por la dueña
create or replace function public.mp_account_can_charge(p_account bigint) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.mp_accounts a where a.id = p_account and a.status = 'active'
                 and a.access_token is not null and (a.expires_at is null or a.expires_at > now())
                 and (a.is_primary or a.confirmed_at is not null))
$$;
revoke all on function public.staff_account(bigint), public.mp_account_can_charge(bigint) from public, anon, authenticated;

-- ---------- Qué cuenta cobra (D49, D55, D57): la misma firma que en F1 ----------
create or replace function public.charge_account_for(p_provider bigint, p_service bigint, p_pick boolean, p_staff bigint,
                                                     p_starts timestamptz, p_ends timestamptz, p_ignore bigint) returns bigint
language plpgsql stable security definer set search_path = public as $$
declare acct bigint;
begin
  if p_staff is null or not public.secondary_accounts_enabled() then return null; end if;
  -- la titular cobra en la principal
  if exists (select 1 from public.provider_staff where id = p_staff and provider_id = p_provider and is_default) then return null; end if;
  acct := public.staff_account(p_staff);
  if acct is not null and public.mp_account_can_charge(acct) then return acct; end if;
  return null;   -- D57: sin cuenta que cobre, la principal (con aviso a la dueña: bookings_staff_account_notice)
end $$;
revoke execute on function
  public.charge_account_for(bigint, bigint, boolean, bigint, timestamptz, timestamptz, bigint) from public, anon, authenticated, service_role;

-- D57: el aviso a la dueña cuando un turno de la app de un integrante (no la titular) se cobra en la principal. Uno por
-- integrante y por mes; nunca frena la reserva.
create or replace function public.bookings_staff_account_notice() returns trigger
language plpgsql security definer set search_path = public as $$
declare nm text; acct bigint;
begin
  if new.source <> 'app' or new.staff_id is null or new.charge_account_id is not null or not public.secondary_accounts_enabled() then
    return null;
  end if;
  select name into nm from public.provider_staff where id = new.staff_id and not is_default;
  if nm is null then return null; end if;
  begin
    acct := public.staff_account(new.staff_id);
    insert into public.provider_notices (provider_id, kind, ref, body)
    values (new.provider_id, 'mp_staff',
            'sin-cuenta-' || new.staff_id || '-' || to_char(now() at time zone 'America/Argentina/Buenos_Aires', 'YYYY-MM'),
            nm || ' todavía no cobra con su cuenta de Mercado Pago: sus señas se cobran en tu cuenta. '
            || case when acct is not null then 'Ya la conectó: confirmala en Perfil → Equipo.'
                    else 'Para que cobre en la suya, pasale el link para conectarla desde Perfil → Equipo.' end)
    on conflict do nothing;
  exception when others then
    raise warning 'mp_staff: %', sqlerrm;
  end;
  return null;
end $$;
revoke all on function public.bookings_staff_account_notice() from public, anon, authenticated;
drop trigger if exists bookings_staff_account_notice on public.bookings;
create trigger bookings_staff_account_notice after insert on public.bookings
  for each row execute function public.bookings_staff_account_notice();

-- ---------- «La cuenta activa» es la principal (como en 20261023215124_cobros.sql y siguientes, más is_primary) ----------
create or replace function public.mp_accounts_sync() returns trigger
language plpgsql security definer set search_path = public as $$
declare pid bigint := coalesce(new.provider_id, old.provider_id);
begin
  update public.provider_private pp set
    mp_connected = exists (select 1 from public.mp_accounts a where a.provider_id = pid and a.status = 'active' and a.is_primary),
    mp_user_id = coalesce((select a.mp_user_id from public.mp_accounts a where a.provider_id = pid and a.status = 'active' and a.is_primary), pp.mp_user_id)
  where pp.provider_id = pid;
  return null;
end $$;

create or replace function public.provider_can_charge(pid bigint) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.mp_accounts a where a.provider_id = pid and a.status = 'active' and a.is_primary
                 and a.access_token is not null and (a.expires_at is null or a.expires_at > now()))
$$;

create or replace function public.mp_connection_ok(pid bigint) returns boolean
language sql stable security definer set search_path = public as $$
  select public.provider_can_charge(pid)
     and not exists (select 1 from public.mp_accounts a where a.provider_id = pid and a.status = 'active' and a.is_primary and a.last_error is not null)
$$;

create or replace function public.mp_connect(p_provider bigint, p_mp_user_id text, p_access text, p_refresh text, p_expires_in int,
                                             p_actor uuid default null)
returns bigint
language plpgsql security definer set search_path = public as $$
declare acct bigint; uidtxt text := nullif(left(btrim(coalesce(p_mp_user_id, '')), 40), ''); last_uid text; act text;
begin
  if not exists (select 1 from public.providers where id = p_provider and status <> 'deleted') then raise exception 'not_found'; end if;
  if coalesce(p_access, '') = '' then raise exception 'bad_token'; end if;
  if uidtxt is null then raise exception 'bad_account'; end if;
  -- dos conexiones a la vez de la misma cuenta en dos negocios: una espera a la otra y la segunda ve la primera
  perform pg_advisory_xact_lock(hashtextextended('tt_mp_user:' || uidtxt, 0));
  if exists (select 1 from public.mp_accounts a join public.providers p on p.id = a.provider_id
              where a.mp_user_id = uidtxt and a.provider_id <> p_provider and a.status = 'active' and p.status <> 'deleted') then
    raise exception 'account_in_use';
  end if;
  -- 3d: la cuenta que ya es la secundaria activa de un integrante de este negocio no pasa a ser la principal
  if exists (select 1 from public.mp_accounts a where a.mp_user_id = uidtxt and a.provider_id = p_provider and a.status = 'active' and not a.is_primary) then
    raise exception 'account_in_use';
  end if;
  -- la última cuenta del negocio (la activa o, si no hay, la más reciente): para saber si es la misma u otra
  select a.mp_user_id into last_uid from public.mp_accounts a where a.provider_id = p_provider and a.is_primary
   order by (a.status = 'active') desc, a.connected_at desc, a.id desc limit 1;
  update public.mp_accounts set status = 'refunds_only', disconnected_at = now()
   where provider_id = p_provider and status = 'active' and is_primary and mp_user_id is distinct from uidtxt;
  insert into public.mp_accounts as a (provider_id, mp_user_id, status, access_token, refresh_token, expires_at, connected_at, refreshed_at)
  values (p_provider, uidtxt, 'active', p_access, p_refresh,
          case when p_expires_in > 0 then now() + make_interval(secs => p_expires_in) end, now(), now())
  on conflict (provider_id, mp_user_id) do update set status = 'active', is_primary = true, confirmed_at = null, access_token = excluded.access_token,
     refresh_token = coalesce(excluded.refresh_token, a.refresh_token), expires_at = excluded.expires_at,
     connected_at = now(), refreshed_at = now(), disconnected_at = null, purged_at = null, last_error = null
  returning id into acct;
  act := case when last_uid is null then 'connect' when last_uid = uidtxt then 'reconnect' else 'change' end;
  insert into public.mp_account_log (provider_id, mp_account_id, action, actor, detail)
  values (p_provider, acct, act, p_actor,
          jsonb_build_object('mp_user_id', uidtxt) || case when act = 'change' then jsonb_build_object('before', last_uid) else '{}'::jsonb end);
  if act = 'change' then
    -- el aviso nunca corta la conexión
    begin
      insert into public.provider_notices (provider_id, kind, ref, body)
      values (p_provider, 'mp_linked', 'cuenta-' || acct || '-' || floor(extract(epoch from now()))::bigint,
              'Se conectó otra cuenta de Mercado Pago a tu negocio: desde ahora las señas se cobran en esa cuenta. '
              || 'Si no fuiste vos, cambiá tu contraseña y escribinos a contacto@tutiempo.com.ar.')
      on conflict do nothing;
    exception when others then
      raise warning 'mp_linked: %', sqlerrm;
    end;
  end if;
  return acct;
end $$;

create or replace function public.mp_disconnect() returns jsonb
language plpgsql security definer set search_path = public as $$
declare pid bigint := public.my_provider(); n int; acct bigint;
begin
  if pid is null then raise exception 'not_provider'; end if;
  update public.mp_accounts set status = 'refunds_only', disconnected_at = now() where provider_id = pid and status = 'active' and is_primary
  returning id into acct;
  get diagnostics n = row_count;
  if n = 0 then raise exception 'mp_not_connected'; end if;
  insert into public.mp_account_log (provider_id, mp_account_id, action, actor) values (pid, acct, 'disconnect', auth.uid());
  update public.bookings set status = 'expired', hold_expires_at = now() - interval '1 second'
   where provider_id = pid and status = 'hold' and mp_preference_id is null and charge_account_id is null;
  return public.my_mp_status();
end $$;

create or replace function public.my_mp_status() returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'can_charge', public.provider_can_charge(x.pid),
    'account', (select a.mp_user_id from public.mp_accounts a where a.provider_id = x.pid and a.status = 'active' and a.is_primary),
    'expired', exists (select 1 from public.mp_accounts a where a.provider_id = x.pid and a.status = 'active' and a.is_primary and a.expires_at <= now()),
    -- la renovación falla (todavía cobra): hasta cuándo sirve la llave
    'error', exists (select 1 from public.mp_accounts a where a.provider_id = x.pid and a.status = 'active' and a.is_primary and a.last_error is not null),
    'expiring_at', (select a.expires_at from public.mp_accounts a where a.provider_id = x.pid and a.status = 'active' and a.is_primary and a.last_error is not null),
    -- la que cobraba se cayó (venció o dejó de servir) y no hay otra conectada
    'lost', not exists (select 1 from public.mp_accounts a where a.provider_id = x.pid and a.status = 'active' and a.is_primary)
            and coalesce((select a.last_error is not null from public.mp_accounts a where a.provider_id = x.pid and a.status <> 'purged' and a.is_primary
                           order by a.disconnected_at desc nulls last, a.id desc limit 1), false),
    'old_accounts', (select count(*) from public.mp_accounts a where a.provider_id = x.pid and a.status = 'refunds_only' and a.is_primary),
    'future_paid', (select count(*) from public.bookings b where b.provider_id = x.pid and b.status = 'confirmed' and b.source = 'app' and b.charge_account_id is null
                     and b.starts_at > now() and b.paid_mp > 0),
    'paying_now', (select count(*) from public.bookings b where b.provider_id = x.pid and b.status = 'hold'
                    and b.mp_preference_id is not null and b.hold_expires_at > now()),
    'refunds_pending', (select count(*) from public.refunds r where r.provider_id = x.pid and r.status in ('pending','failed')),
    -- 3d: las secundarias (la última de cada integrante que no se borró) y si están prendidas
    'secondary_on', public.secondary_accounts_enabled(),
    'staff_accounts', (select coalesce(jsonb_agg(y order by y.staff_id), '[]') from (
      select distinct on (m.staff_id) m.staff_id, s.name as staff_name, a.id, a.mp_user_id as account, a.status,
             a.confirmed_at is not null as confirmed, public.mp_account_can_charge(a.id) as can_charge,
             a.last_error is not null as error, a.expires_at,
             (select count(*) from public.bookings b where b.charge_account_id = a.id and b.status = 'confirmed'
                and b.starts_at > now() and b.paid_mp > 0) as future_paid
        from public.mp_assignments m join public.mp_accounts a on a.id = m.mp_account_id
        join public.provider_staff s on s.id = m.staff_id
       where m.provider_id = x.pid and a.status <> 'purged'
       order by m.staff_id, (a.status = 'active') desc, a.connected_at desc, a.id desc) y))
  from (select public.my_provider() as pid) x where x.pid is not null
$$;

create or replace function public.mp_account_error(p_account bigint, p_error text, p_expired boolean default false,
                                                   p_notify boolean default true) returns void
language plpgsql security definer set search_path = public as $$
declare a record; drop_now boolean; nm text;
begin
  select * into a from public.mp_accounts where id = p_account for update;
  if a.id is null then return; end if;
  drop_now := coalesce(p_expired, false) and a.status = 'active';
  update public.mp_accounts set last_error = left(p_error, 300), refreshing_until = null,
         status = case when drop_now then 'refunds_only' else status end,
         disconnected_at = case when drop_now then now() else disconnected_at end
   where id = a.id;
  if a.status <> 'active' then return; end if;
  -- nada de esto frena el registro del error
  begin
    if drop_now or a.last_error is distinct from left(p_error, 300) then
      insert into public.mp_account_log (provider_id, mp_account_id, action, detail)
      values (a.provider_id, a.id, case when drop_now then 'expired' when p_error like 'No se pudo guardar%' then 'save_failed' else 'error' end,
              jsonb_build_object('error', left(p_error, 200)));
    end if;
    -- 3d: la secundaria de un integrante (sus señas pasan a la principal mientras no la vuelva a conectar)
    if not a.is_primary then
      nm := (select s.name from public.mp_assignments m join public.provider_staff s on s.id = m.staff_id where m.mp_account_id = a.id);
    end if;
    if coalesce(p_notify, true) and not a.is_primary then
      insert into public.provider_notices (provider_id, kind, ref, body)
      values (a.provider_id, 'mp_reconnect',
              case when drop_now then 'caida-' else 'renovar-' end || a.id || '-' || floor(extract(epoch from a.connected_at))::bigint,
              case when drop_now
                   then 'Se cortó la conexión con la cuenta de Mercado Pago de ' || coalesce(nm, 'un integrante')
                        || ': mientras tanto, sus señas se cobran en tu cuenta. Que la vuelva a conectar desde el link de Perfil → Equipo.'
                   else 'No pudimos renovar la conexión con la cuenta de Mercado Pago de ' || coalesce(nm, 'un integrante')
                        || coalesce(' (vence el ' || to_char(a.expires_at at time zone public.provider_tz(a.provider_id), 'DD/MM') || ')', '')
                        || '. Que la vuelva a conectar desde el link de Perfil → Equipo para seguir cobrando en su cuenta.' end)
      on conflict do nothing;
    elsif coalesce(p_notify, true) then
      insert into public.provider_notices (provider_id, kind, ref, body)
      values (a.provider_id, 'mp_reconnect',
              case when drop_now then 'caida-' else 'renovar-' end || a.id || '-' || floor(extract(epoch from a.connected_at))::bigint,
              case when drop_now
                   then 'Se cortó la conexión con tu cuenta de Mercado Pago: no podés cobrar señas y nadie puede reservarte online. '
                        || 'Volvé a conectarla en Perfil → Cobros con Mercado Pago.'
                   else 'No pudimos renovar la conexión con tu cuenta de Mercado Pago'
                        || coalesce(' (vence el ' || to_char(a.expires_at at time zone public.provider_tz(a.provider_id), 'DD/MM') || ')', '')
                        || '. Volvé a conectarla en Perfil → Cobros con Mercado Pago para no dejar de cobrar señas.' end)
      on conflict do nothing;
    end if;
  exception when others then
    raise warning 'mp_account_error: %', sqlerrm;
  end;
end $$;

create or replace function public.confirm_payment(p_booking_ids bigint[], p_payment_id text, p_amount int,
                                                  p_provider bigint default null, p_account bigint default null,
                                                  p_fee_mp int default null, p_collector text default null,
                                                  p_raw jsonb default null, p_status_detail text default null)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare prev record; pay_id bigint; pid bigint;
begin
  if coalesce(p_payment_id, '') = '' then raise exception 'bad_payment'; end if;
  -- el mismo aviso dos veces: no se hace nada (solo se guarda la consulta)
  select id, outcome into prev from public.payments where mp_payment_id = p_payment_id;
  if prev.id is not null then
    perform public.payment_log(prev.id, p_raw);
    return jsonb_build_object('status', 'already_processed', 'payment', prev.id, 'outcome', prev.outcome);
  end if;
  -- pagos confirmados antes del Bloque 1 (quedaron en bookings.mp_payment_id)
  if exists (select 1 from public.bookings where mp_payment_id = p_payment_id) then
    return jsonb_build_object('status', 'already_processed');
  end if;
  begin
    return public.confirm_payment_core(p_booking_ids, p_payment_id, p_amount, p_provider, p_account, p_fee_mp, p_collector, p_raw, p_status_detail);
  exception
    -- pasajeros: que suban. Dos avisos a la vez chocan en unique_violation y el reintento termina en already_processed.
    when deadlock_detected or serialization_failure or lock_not_available or query_canceled or unique_violation then
      raise;
    when others then
      -- nunca falla ante un pago aprobado: queda registrado para revisar, con el error
      pid := coalesce(p_provider, (select min(provider_id) from public.bookings where id = any(coalesce(p_booking_ids, '{}'))));
      insert into public.payments (mp_payment_id, provider_id, mp_account_id, collector_id, booking_ids, amount, fee_mp, outcome, review_reasons, mp_status_detail)
      values (p_payment_id, pid, coalesce(p_account, (select id from public.mp_accounts where provider_id = pid and status = 'active' and is_primary)),
              left(p_collector, 40), coalesce(p_booking_ids, '{}'), greatest(coalesce(p_amount, 0), 0), p_fee_mp, 'review',
              array['error: ' || left(sqlerrm, 200)], left(p_status_detail, 60))
      on conflict (mp_payment_id) do nothing
      returning id into pay_id;
      perform public.payment_log(pay_id, p_raw);
      return jsonb_build_object('status', 'review', 'payment', pay_id, 'error', sqlerrm);
  end;
end $$;

create or replace function public.confirm_payment_core(p_booking_ids bigint[], p_payment_id text, p_amount int,
                                                       p_provider bigint, p_account bigint, p_fee_mp int, p_collector text,
                                                       p_raw jsonb, p_status_detail text)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare ids bigint[] := array(select distinct x from unnest(coalesce(p_booking_ids, '{}')) x where x is not null);
        pid bigint; acct bigint; uid uuid; nm text; due int; fee_exp int; pay_id bigint; r record;
        left_amt int := greatest(coalesce(p_amount, 0), 0); pay int; fee_part int; mpf_part int; short boolean; why text;
        mp_pct numeric; cost_exp int; cost_mp int; mp_id text; cur_term text; got_term text; new_term text;
        reasons text[] := '{}'; ok int := 0; back int := 0; first_ok bigint;
begin
  pid := coalesce(p_provider, (select min(provider_id) from public.bookings where id = any(ids)));
  acct := coalesce(p_account, (select id from public.mp_accounts where provider_id = pid and status = 'active' and is_primary));
  -- 3d: lo cobró una cuenta que no es la del turno (la secundaria del integrante, o la principal si es null): se confirma
  -- igual (la plata está en una cuenta del mismo negocio) y queda para revisar
  if exists (select 1 from public.bookings b where b.id = any(ids) and b.provider_id = pid and b.source = 'app'
              and (case when b.charge_account_id is not null then acct is distinct from b.charge_account_id
                        else exists (select 1 from public.mp_accounts a where a.id = acct and not a.is_primary) end)) then
    reasons := array_append(reasons, 'account_mismatch');
  end if;
  -- lo que se debía: seña + comisión + costo de Mercado Pago (D30) de los turnos de ESTE prestador que vinieron en el pago
  select sum(deposit + client_fee + mp_fee - paid_wallet), sum(client_fee), min(client_id::text)::uuid, min(client_name), max(mp_fee_pct)
    into due, fee_exp, uid, nm, mp_pct
    from public.bookings where id = any(ids) and provider_id = pid and source = 'app';
  due := coalesce(due, 0); fee_exp := coalesce(fee_exp, 0);
  -- D30: la comisión de Mercado Pago esperada (% del plazo sobre el total) y la que informa (fee_details, mercadopago_fee).
  -- Solo se compara si al cliente se le sumó un costo de Mercado Pago (% del plazo > 0).
  if coalesce(mp_pct, 0) > 0 then cost_exp := round(due * mp_pct / 100); end if;
  select round(sum((f->>'amount')::numeric))::int into cost_mp
    from jsonb_array_elements(case when jsonb_typeof(p_raw->'fee_details') = 'array' then p_raw->'fee_details' else '[]'::jsonb end) f
   where f->>'type' = 'mercadopago_fee' and (f->>'amount') ~ '^[0-9]+(\.[0-9]+)?$';
  -- 4/11 · Bloque 4 (cambia el plazo automático de D30): el plazo lo elige el profesional en Horarios. Si la comisión que
  -- informa Mercado Pago es la de OTRO plazo de la tabla del admin (con o sin IVA, $2 de margen), ya no se le cambia
  -- solo: el pago queda para revisar (mp_term_mismatch) y se le avisa cuál parece ser el plazo de su cuenta. Si no es la
  -- de ningún plazo, D48 (4/12) y D53 (6/12): no va a revisar ni se le avisa al profesional; queda el costo real en
  -- payments.mp_cost. Con todos los % en 0 no se detecta nada.
  if cost_mp is not null and due > 0 and pid is not null then
    cur_term := coalesce((select payout_term from public.provider_settings where provider_id = pid), 'instant');
    got_term := public.mp_term_match(due, cost_mp, cur_term);
    if got_term is not null and got_term <> cur_term then
      new_term := got_term;
      reasons := array_append(reasons, 'mp_term_mismatch');
    end if;                                      -- D48/D53: otro costo sin plazo que coincida, sin aviso
  end if;
  if exists (select 1 from unnest(ids) x where not exists (select 1 from public.bookings b where b.id = x and b.provider_id = pid and b.source = 'app')) then
    reasons := array_append(reasons, 'other_provider');      -- turnos de otro prestador o que no existen: no se tocan
  end if;
  -- comisión: la que informa Mercado Pago tiene que ser la calculada por la base
  if fee_exp > 0 and p_fee_mp is null then reasons := array_append(reasons, 'fee_missing');
  elsif p_fee_mp is not null and p_fee_mp <> fee_exp then reasons := array_append(reasons, 'fee_mismatch'); end if;
  short := left_amt < due;                       -- D16: llegó menos → no se confirma nada y se devuelve todo
  if left_amt > due and due > 0 then reasons := array_append(reasons, 'amount_over'); end if;   -- D16: llegó más → se confirma y la diferencia se revisa

  insert into public.payments (mp_payment_id, provider_id, mp_account_id, collector_id, client_id, booking_ids, amount, fee_expected, fee_mp,
                               mp_status_detail, mp_cost, mp_cost_expected)
  values (p_payment_id, pid, acct, left(p_collector, 40), uid, ids, left_amt, fee_exp, p_fee_mp, left(p_status_detail, 60), cost_mp, cost_exp)
  returning id into pay_id;
  perform public.payment_log(pay_id, p_raw);

  for r in select * from public.bookings where id = any(ids) and provider_id = pid and source = 'app' order by starts_at for update loop
    pay := least(left_amt, r.deposit + r.client_fee + r.mp_fee - r.paid_wallet); left_amt := left_amt - pay;
    fee_part := least(pay, r.client_fee);
    mpf_part := least(pay - fee_part, r.mp_fee);   -- D30: lo que se sumó por Mercado Pago (no es del prestador ni de TuTiempo)
    why := null;
    if short then
      why := 'amount_short';
    elsif r.status not in ('hold', 'expired') or r.payment_id is not null then
      why := 'booking_unavailable';             -- cancelado (por el prestador, un bloqueo, una baja) o ya pagado por otro pago
    elsif r.starts_at <= now() then
      why := 'booking_past';                    -- D29: el pago llegó cuando el turno ya había empezado: se devuelve
    elsif not public.provider_is_active(r.provider_id) then
      why := 'provider_suspended';              -- D43 (10/11): el profesional no está activo (suspendido): se devuelve
    else
      begin
        update public.bookings set status = 'confirmed', hold_expires_at = null, payment_id = pay_id,
               paid_mp = pay - fee_part - mpf_part, app_fee = fee_part, paid_mp_fee = mpf_part
         where id = r.id;
        ok := ok + 1; first_ok := coalesce(first_ok, r.id);
      exception when exclusion_violation then
        why := 'slot_taken';                     -- el hold venció y otro tomó el horario
      end;
    end if;
    insert into public.payment_bookings (payment_id, booking_id, amount, fee, result, reason)
    values (pay_id, r.id, pay, fee_part, case when why is null then 'confirmed' else 'refund' end, why);
    if why is not null and pay > 0 then
      if r.status in ('hold', 'expired') and r.payment_id is null then
        -- lo canceló el sistema, no el prestador: 'expired' con lo cobrado (el cliente ve que se le devuelve y por qué)
        update public.bookings set status = 'expired', hold_expires_at = null, payment_id = pay_id,
               paid_mp = pay - fee_part - mpf_part, app_fee = fee_part, paid_mp_fee = mpf_part
         where id = r.id;
      end if;
      perform public.refund_request(r.id, pay_id, pay, why);
      back := back + 1;
    end if;
  end loop;
  -- nada de este prestador en el pago: se devuelve todo lo cobrado (sin turno)
  if not exists (select 1 from public.payment_bookings where payment_id = pay_id) and left_amt > 0 then
    perform public.refund_request(null, pay_id, left_amt, 'unknown_booking');
    left_amt := 0;
  end if;

  update public.payments set
    outcome = case when cardinality(reasons) > 0 then 'review' when ok > 0 and back = 0 then 'confirmed' when ok > 0 then 'partial' else 'refund' end,
    review_reasons = reasons, updated_at = now()
   where id = pay_id;
  -- 4/11: el plazo que parece tener su cuenta NO se cambia solo: se le avisa (con los dos plazos) para que lo revise
  if new_term is not null then
    select mp_payment_id into mp_id from public.payments where id = pay_id;
    insert into public.provider_notices (provider_id, kind, ref, body)
    values (pid, 'mp_term', left('plazo-' || new_term || '-' || mp_id, 40),
            'Mercado Pago te cobró la comisión de acreditar ' || public.term_txt(new_term) || ' (' || public.money_txt(cost_mp) ||
            ') y en Horarios tenés elegido ' || public.term_txt(cur_term) || ' (pago n° ' || mp_id || '). Si tu cuenta de ' ||
            'Mercado Pago acredita ' || public.term_txt(new_term) || ', cambiá el plazo en Horarios: así tus clientes pagan lo que corresponde.')
    on conflict (provider_id, kind, ref) do nothing;
  end if;
  if ok > 0 then
    if uid is not null then perform public.link_client(pid, uid, nm); end if;
    perform public.notify_booking(first_ok, 'conf');
  end if;
  return jsonb_build_object('status', 'processed', 'payment', pay_id, 'confirmed', ok, 'refunded', back, 'review', reasons, 'extra', left_amt);
end $$;

create or replace function public.checkout_open(p_booking_ids bigint[], p_account bigint) returns text
language plpgsql security definer set search_path = public as $$
declare tok text := replace(gen_random_uuid()::text, '-', '') || replace(gen_random_uuid()::text, '-', '');
        pid bigint; n int;
begin
  select min(provider_id), count(*) into pid, n from public.bookings
   where id = any(coalesce(p_booking_ids, '{}')) and source = 'app' and status = 'hold';
  if n = 0 or n <> cardinality(p_booking_ids) or n > 4
     or (select count(distinct provider_id) from public.bookings where id = any(p_booking_ids)) <> 1 then
    raise exception 'bad_checkout';
  end if;
  -- 3d: una sola cuenta por cobro, y la de los turnos (la principal si charge_account_id es null). Sin cuenta (p_account
  -- null, como los cobros de antes del Paso 1), mp-reconcile pregunta a todas las del negocio
  if (select count(distinct coalesce(charge_account_id, 0)) from public.bookings where id = any(p_booking_ids)) <> 1
     or (p_account is not null
         and coalesce((select min(charge_account_id) from public.bookings where id = any(p_booking_ids)),
                      (select id from public.mp_accounts where provider_id = pid and status = 'active' and is_primary)) is distinct from p_account) then
    raise exception 'bad_checkout';
  end if;
  insert into public.mp_checkouts (token_hash, booking_ids, provider_id, mp_account_id)
  values (public.checkout_hash(tok), p_booking_ids, pid, (select id from public.mp_accounts where id = p_account and provider_id = pid));
  return tok;
end $$;

create or replace function public.refund_request(p_booking bigint, p_payment bigint, p_amount int, p_reason text) returns bigint
language plpgsql security definer set search_path = public as $$
declare b record; pay_id bigint := p_payment; mpid text; acct bigint; pid bigint; rid bigint;
begin
  if coalesce(p_amount, 0) <= 0 then return null; end if;
  if p_booking is not null then
    select * into b from public.bookings where id = p_booking;
    pay_id := coalesce(pay_id, b.payment_id);
    pid := b.provider_id;
  end if;
  if pay_id is not null then
    select mp_payment_id, mp_account_id, coalesce(pid, provider_id) into mpid, acct, pid from public.payments where id = pay_id;
  elsif b.id is not null then
    mpid := coalesce(b.mp_payment_id, (select x.mp_payment_id from public.bookings x
                                        where b.series_id is not null and x.series_id = b.series_id and x.mp_payment_id is not null
                                        order by x.starts_at limit 1));
    -- la llave de antes del Bloque 1 es la que cobró esos turnos; si no está, la activa
    acct := (select a.id from public.mp_accounts a where a.provider_id = b.provider_id and a.status <> 'purged' and a.is_primary
             order by a.legacy desc, (a.status = 'active') desc, a.connected_at desc limit 1);
  end if;
  insert into public.refunds (payment_id, booking_id, provider_id, mp_payment_id, mp_account_id, amount, reason, status, last_error)
  values (pay_id, p_booking, pid, mpid, acct, p_amount, p_reason,
          case when mpid is null then 'failed' else 'pending' end,
          case when mpid is null then 'No hay un pago de Mercado Pago ligado a este turno' end)
  returning id into rid;
  if p_booking is not null then
    update public.bookings set refund_pending = refund_pending + p_amount where id = p_booking;
  end if;
  return rid;
end $$;

create or replace function public.admin_review() returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'forbidden'; end if;
  return jsonb_build_object(
    'refunds', (select coalesce(jsonb_agg(x order by x.failed desc, x.created_at), '[]') from (
      select r.id, r.amount, r.reason, r.status, r.attempts, r.last_error, r.last_attempt_at, r.next_attempt_at, r.created_at,
             r.mp_payment_id, (r.status = 'failed') as failed, p.name as provider_name, b.client_name, b.starts_at
      from public.refunds r left join public.providers p on p.id = r.provider_id left join public.bookings b on b.id = r.booking_id
      where r.status = 'failed' or (r.status = 'pending' and r.attempts > 0)
      order by r.created_at limit 200) x),
    'payments', (select coalesce(jsonb_agg(x order by x.created_at), '[]') from (
      select pm.id, pm.mp_payment_id, pm.amount, pm.fee_expected, pm.fee_mp, pm.mp_status, pm.review_reasons, pm.created_at,
             pm.mp_cost, pm.mp_cost_expected,
             pm.collector_id, (pm.mp_account_id is not null) as refundable_from_app, public.payment_reprocessable(pm.id) as reprocessable,
             -- lo que falta devolver: lo cobrado que no respalda un turno que sigue en pie, menos lo ya devuelto o pedido
             greatest(pm.amount
                      - coalesce((select sum(pb.amount) from public.payment_bookings pb join public.bookings b on b.id = pb.booking_id
                                  where pb.payment_id = pm.id and pb.result = 'confirmed'
                                    and b.status in ('confirmed','done','no_show','cancelled_client')), 0)
                      - coalesce((select sum(r.amount) from public.refunds r where r.payment_id = pm.id and r.status <> 'cancelled'), 0), 0) as refundable,
             p.name as provider_name, (select min(b.client_name) from public.bookings b where b.payment_id = pm.id) as client_name
      from public.payments pm left join public.providers p on p.id = pm.provider_id
      where pm.outcome = 'review' and pm.review_resolved_at is null
      order by pm.created_at limit 200) x),
    -- cuentas que hoy no pueden cobrar o devolver por un error de su llave: las que cobran, y las de solo devoluciones
    -- que todavía tienen devoluciones pendientes
    'accounts', (select coalesce(jsonb_agg(x order by x.error_at), '[]') from (
      select a.id, a.mp_user_id, a.status, a.last_error, coalesce(a.last_error_at, a.connected_at) as error_at, p.name as provider_name,
             (select count(*) from public.refunds r where r.mp_account_id = a.id and r.status in ('pending','failed')) as refunds_pending,
             -- Etapa 1 · R-T2: la que cobraba se cayó y el negocio no conectó otra (hoy no puede cobrar señas)
             (a.is_primary and a.status <> 'active' and p.status = 'active' and not exists (select 1 from public.mp_accounts c where c.provider_id = a.provider_id and c.status = 'active' and c.is_primary)) as lost,
             a.expires_at
      from public.mp_accounts a join public.providers p on p.id = a.provider_id
      where a.last_error is not null and a.status <> 'purged'
        and (a.status = 'active' or exists (select 1 from public.refunds r where r.mp_account_id = a.id and r.status in ('pending','failed'))
             or (p.status = 'active' and a.is_primary
                 and not exists (select 1 from public.mp_accounts c where c.provider_id = a.provider_id and c.status = 'active' and c.is_primary)
                 and a.id = (select c.id from public.mp_accounts c where c.provider_id = a.provider_id and c.status <> 'purged' and c.is_primary
                              order by c.disconnected_at desc nulls last, c.id desc limit 1)))
      order by coalesce(a.last_error_at, a.connected_at) limit 200) x),
    -- los descartados de los últimos 30 días (el detalle de cada uno, con su diagnóstico)
    'webhook_events', (select coalesce(jsonb_agg(x order by x.last_at desc), '[]') from (
      select e.id, e.mp_payment_id, e.reason, e.detail, e.diag, e.hits, e.created_at, e.last_at, p.name as provider_name
      from public.mp_webhook_events e left join public.providers p on p.id = e.provider_id
      where e.last_at > now() - interval '30 days'
      order by e.last_at desc limit 200) x),
    -- y agrupados por motivo: cuántos avisos (hits), en cuántos registros y el último
    'webhook_groups', (select coalesce(jsonb_agg(x order by x.last_at desc), '[]') from (
      select e.reason, sum(e.hits) as hits, count(*) as rows, max(e.last_at) as last_at
      from public.mp_webhook_events e
      where e.last_at > now() - interval '30 days'
      group by e.reason) x),
    -- avisos rechazados antes de procesar (casi siempre, Mercado Pago mal configurado) y pagos sin aviso, últimos 7 días.
    -- 'active': hay un rechazo sin una firma válida después (del mismo prestador): el aviso sigue hasta que vuelvan a validar.
    'webhook_alert', (select jsonb_build_object(
        'rejected', coalesce(sum(e.hits) filter (where e.reason in ('bad_signature','stale_signature','no_signature','bad_request','config_error','ipn_ignored')), 0),
        'rejected_last', max(e.last_at) filter (where e.reason in ('bad_signature','stale_signature','no_signature','bad_request','config_error','ipn_ignored')),
        'rejected_reason', (select e2.reason from public.mp_webhook_events e2
                             where e2.last_at > now() - interval '7 days'
                               and e2.reason in ('bad_signature','stale_signature','no_signature','bad_request','config_error','ipn_ignored')
                             order by e2.last_at desc limit 1),
        'active', coalesce(bool_or(public.mp_webhook_rejected_open(e.provider_id, e.last_at))
                             filter (where e.reason in ('bad_signature','stale_signature','no_signature','bad_request','config_error','ipn_ignored')), false),
        'last_ok', (select max(s.last_ok_at) from public.mp_webhook_status s),
        'recovered', count(*) filter (where e.reason = 'recovered'),
        'recovered_last', max(e.last_at) filter (where e.reason = 'recovered'))
      from public.mp_webhook_events e where e.last_at > now() - interval '7 days'));
end $$;

create or replace function public.staff_set_active(p_staff bigint, p_active boolean) returns jsonb
language plpgsql security definer set search_path = public as $$
declare pid bigint := public.my_provider(); s record; lst jsonb;
begin
  if pid is null then raise exception 'not_provider'; end if;
  select * into s from public.provider_staff where id = p_staff and provider_id = pid for update;
  if s.id is null then raise exception 'not_found'; end if;
  if not coalesce(p_active, false) and s.active then
    -- 3d: con turnos pagados a futuro en su cuenta (aunque los atienda otra persona, F2-5): una devolución sale de esa cuenta
    if exists (select 1 from public.bookings b join public.mp_assignments m on m.mp_account_id = b.charge_account_id
                where m.staff_id = s.id and b.status = 'confirmed' and b.starts_at > now() and b.paid_mp > 0) then
      raise exception 'staff_has_paid_bookings';
    end if;
    lst := public.staff_future_bookings(s.id);
    if jsonb_array_length(lst) > 0 then
      raise exception 'staff_has_bookings' using detail = lst::text;   -- D68 (8): primero reasignar o cancelar
    end if;
    if not exists (select 1 from public.provider_staff where provider_id = pid and active and id <> s.id) then
      raise exception 'last_staff';                                    -- D68 (9): alguien tiene que atender
    end if;
    update public.provider_staff set active = false where id = s.id;
    if public.staff_service_orphan(pid) then raise exception 'service_without_staff'; end if;
  elsif coalesce(p_active, false) and not s.active then
    if (select count(*) from public.provider_staff where provider_id = pid and active) >= 20 then raise exception 'too_many_staff'; end if;
    if exists (select 1 from public.provider_staff where provider_id = pid and active and lower(btrim(name)) = lower(btrim(s.name))) then
      raise exception 'name_taken';
    end if;
    update public.provider_staff set active = true where id = s.id;
  end if;
  return jsonb_build_object('id', s.id, 'active', coalesce(p_active, false));
end $$;

-- ---------- La secundaria de un integrante ----------
-- ¿Se puede pedir el link para que un integrante conecte su cuenta? null si sí; si no, el motivo (lo llama mp-oauth)
create or replace function public.mp_staff_link_check(p_provider bigint, p_staff bigint) returns text
language sql stable security definer set search_path = public as $$
  select case
    when not public.secondary_accounts_enabled() then 'secondary_off'
    when not exists (select 1 from public.provider_staff s where s.id = p_staff and s.provider_id = p_provider and s.active) then 'bad_staff'
    when exists (select 1 from public.provider_staff s where s.id = p_staff and s.is_default) then 'staff_is_owner'
    when not public.provider_can_charge(p_provider) then 'mp_not_connected'   -- primero la principal
  end
$$;
revoke all on function public.mp_staff_link_check(bigint, bigint) from public, anon, authenticated;
grant execute on function public.mp_staff_link_check(bigint, bigint) to service_role;

-- La guarda la vuelta del OAuth del integrante (mp-oauth, con la clave del servidor). Queda sin confirmar, salvo que sea
-- la misma cuenta que ya tenía confirmada (volver a conectarla no pide confirmar de nuevo).
create or replace function public.mp_connect_staff(p_provider bigint, p_staff bigint, p_mp_user_id text, p_access text, p_refresh text,
                                                   p_expires_in int, p_actor uuid default null) returns bigint
language plpgsql security definer set search_path = public as $$
declare acct bigint; uidtxt text := nullif(left(btrim(coalesce(p_mp_user_id, '')), 40), ''); why text; prev record; nm text; act text;
begin
  if not exists (select 1 from public.providers where id = p_provider and status <> 'deleted') then raise exception 'not_found'; end if;
  why := public.mp_staff_link_check(p_provider, p_staff);
  if why is not null then raise exception '%', why; end if;
  if coalesce(p_access, '') = '' then raise exception 'bad_token'; end if;
  if uidtxt is null then raise exception 'bad_account'; end if;
  perform pg_advisory_xact_lock(hashtextextended('tt_mp_user:' || uidtxt, 0));
  perform pg_advisory_xact_lock(hashtextextended('tt_mp_staff:' || p_staff, 0));
  -- una cuenta cobra en un solo lugar: ni en otro negocio, ni como la principal o la de otro integrante de este
  if exists (select 1 from public.mp_accounts a join public.providers p on p.id = a.provider_id
              where a.mp_user_id = uidtxt and a.status = 'active' and p.status <> 'deleted'
                and (a.provider_id <> p_provider or a.is_primary
                     or not exists (select 1 from public.mp_assignments m where m.mp_account_id = a.id and m.staff_id = p_staff))) then
    raise exception 'account_in_use';
  end if;
  select a.* into prev from public.mp_assignments m join public.mp_accounts a on a.id = m.mp_account_id
   where m.staff_id = p_staff and a.status = 'active' and not a.is_primary order by a.connected_at desc limit 1;
  -- otra cuenta del mismo integrante: la anterior queda para devoluciones y consultas
  update public.mp_accounts a set status = 'refunds_only', disconnected_at = now()
    from public.mp_assignments m
   where m.mp_account_id = a.id and m.staff_id = p_staff and a.status = 'active' and not a.is_primary and a.mp_user_id is distinct from uidtxt;
  insert into public.mp_accounts as a (provider_id, mp_user_id, status, is_primary, access_token, refresh_token, expires_at, connected_at, refreshed_at)
  values (p_provider, uidtxt, 'active', false, p_access, p_refresh,
          case when p_expires_in > 0 then now() + make_interval(secs => p_expires_in) end, now(), now())
  on conflict (provider_id, mp_user_id) do update set status = 'active', is_primary = false,
     confirmed_at = case when a.status = 'active' and not a.is_primary then a.confirmed_at end,
     confirmed_by = case when a.status = 'active' and not a.is_primary then a.confirmed_by end,
     access_token = excluded.access_token, refresh_token = coalesce(excluded.refresh_token, a.refresh_token),
     expires_at = excluded.expires_at, connected_at = now(), refreshed_at = now(), disconnected_at = null, purged_at = null, last_error = null
  returning id into acct;
  insert into public.mp_assignments (mp_account_id, staff_id, provider_id) values (acct, p_staff, p_provider)
  on conflict (mp_account_id) do update set staff_id = excluded.staff_id;
  act := case when prev.id = acct then 'staff_reconnect' else 'staff_connect' end;
  insert into public.mp_account_log (provider_id, mp_account_id, action, actor, detail)
  values (p_provider, acct, act, p_actor, jsonb_build_object('mp_user_id', uidtxt, 'staff_id', p_staff)
          || case when prev.id is not null and prev.id <> acct then jsonb_build_object('before', prev.mp_user_id) else '{}'::jsonb end);
  if (select confirmed_at from public.mp_accounts where id = acct) is null then
    select name into nm from public.provider_staff where id = p_staff;
    begin
      insert into public.provider_notices (provider_id, kind, ref, body)
      values (p_provider, 'mp_staff', 'conecto-' || acct || '-' || floor(extract(epoch from now()))::bigint,
              nm || ' conectó su cuenta de Mercado Pago. Confirmala en Perfil → Equipo para que sus señas se cobren ahí; '
              || 'hasta entonces se cobran en tu cuenta. Si no fue ' || nm || ', no la confirmes y escribinos a contacto@tutiempo.com.ar.')
      on conflict do nothing;
    exception when others then
      raise warning 'mp_staff: %', sqlerrm;
    end;
  end if;
  return acct;
end $$;
revoke all on function public.mp_connect_staff(bigint, bigint, text, text, text, int, uuid) from public, anon, authenticated;
grant execute on function public.mp_connect_staff(bigint, bigint, text, text, text, int, uuid) to service_role;

-- La dueña confirma la secundaria de un integrante (F2-10 b): recién ahí cobra
create or replace function public.mp_confirm(p_account bigint) returns jsonb
language plpgsql security definer set search_path = public as $$
declare pid bigint := public.my_provider(); a record;
begin
  if pid is null then raise exception 'not_provider'; end if;
  select * into a from public.mp_accounts where id = p_account and provider_id = pid and not is_primary for update;
  if a.id is null then raise exception 'not_found'; end if;
  if a.status <> 'active' then raise exception 'mp_not_connected'; end if;
  if not public.secondary_accounts_enabled() then raise exception 'secondary_off'; end if;
  if a.confirmed_at is null then
    update public.mp_accounts set confirmed_at = now(), confirmed_by = auth.uid() where id = a.id;
    insert into public.mp_account_log (provider_id, mp_account_id, action, actor, detail)
    values (pid, a.id, 'staff_confirm', auth.uid(),
            jsonb_build_object('staff_id', (select staff_id from public.mp_assignments where mp_account_id = a.id)));
  end if;
  return public.my_mp_status();
end $$;

-- La dueña desconecta la secundaria de un integrante (no con turnos pagados a futuro en esa cuenta)
create or replace function public.mp_staff_disconnect(p_account bigint) returns jsonb
language plpgsql security definer set search_path = public as $$
declare pid bigint := public.my_provider(); a record;
begin
  if pid is null then raise exception 'not_provider'; end if;
  select * into a from public.mp_accounts where id = p_account and provider_id = pid and not is_primary for update;
  if a.id is null then raise exception 'not_found'; end if;
  if a.status <> 'active' then raise exception 'mp_not_connected'; end if;
  if exists (select 1 from public.bookings b where b.charge_account_id = a.id and b.status = 'confirmed'
              and b.starts_at > now() and b.paid_mp > 0) then
    raise exception 'account_has_paid_bookings';
  end if;
  update public.mp_accounts set status = 'refunds_only', disconnected_at = now() where id = a.id;
  insert into public.mp_account_log (provider_id, mp_account_id, action, actor, detail)
  values (pid, a.id, 'staff_disconnect', auth.uid(),
          jsonb_build_object('staff_id', (select staff_id from public.mp_assignments where mp_account_id = a.id)));
  -- las reservas que todavía no abrieron el cobro en esa cuenta vencen (como al desconectar la principal)
  update public.bookings set status = 'expired', hold_expires_at = now() - interval '1 second'
   where charge_account_id = a.id and status = 'hold' and mp_preference_id is null;
  return public.my_mp_status();
end $$;
revoke execute on function public.mp_confirm(bigint), public.mp_staff_disconnect(bigint) from public, anon;
grant execute on function public.mp_confirm(bigint), public.mp_staff_disconnect(bigint) to authenticated;
