-- =====================================================================
-- TuTiempo · Etapa 1 · Refuerzo de Mercado Pago (plan: bloque 1, F2 «B reforzada»)
-- - Una misma cuenta de Mercado Pago no se puede conectar en dos negocios (F2-3 a, «account_in_use»): mp_connect toma un
--   candado por mp_user_id y la rechaza si cobra en otro negocio que no está eliminado. Solo afecta conexiones nuevas
--   (Bruno corrió la consulta de solo lectura el 6/12: en producción no hay ninguna compartida).
-- - Bitácora de cada conexión, reconexión, cambio de cuenta, desconexión y caída (mp_account_log, sin llaves; solo la
--   leen las funciones del servidor). mp_connect recibe quién la conectó (p_actor; mp-oauth lo guarda en el state).
-- - Cambio de la cuenta conectada (F2-10 a, R-S1): aviso mp_linked en la campanita, por email y push.
-- - Conexión vencida o que dejó de servir (R-T2): mp_account_error deja el aviso mp_reconnect desde el primer fallo
--   («renovar-…» mientras todavía cobra, «caida-…» cuando ya no; uno por conexión), con push y email, y la cuenta caída
--   aparece en «Para revisar» del admin aunque no tenga devoluciones pendientes (admin_review, lost). Si ya volvió a
--   conectar, el push y el email de esos avisos no se mandan (mp_connection_ok).
-- - my_mp_status suma lost, error y expiring_at (para Perfil).
-- Idempotente; no borra datos. Los tipos nuevos entran en los checks de provider_notices y email_outbox en esta misma
-- migración (si faltaran, el insert cortaría mp_connect). push_outbox no cambia: mp_linked va como 'cobros'.
-- =====================================================================

-- ---------- Bitácora ----------
create table if not exists public.mp_account_log (
  id            bigint generated always as identity primary key,
  provider_id   bigint references public.providers(id) on delete set null,
  mp_account_id bigint references public.mp_accounts(id) on delete set null,
  action        text not null check (action in ('connect','reconnect','change','disconnect','error','expired','save_failed')),
  actor         uuid,
  detail        jsonb check (detail is null or (jsonb_typeof(detail) = 'object' and pg_column_size(detail) <= 2000)),
  created_at    timestamptz not null default now()
);
create index if not exists mp_account_log_provider on public.mp_account_log (provider_id, created_at desc);
alter table public.mp_account_log enable row level security;
revoke all on public.mp_account_log from public, anon, authenticated;
grant select, insert on public.mp_account_log to service_role;

alter table public.mp_oauth_states add column if not exists created_by uuid;

-- ---------- Los tipos nuevos ----------
alter table public.provider_notices drop constraint if exists provider_notices_kind_check;
alter table public.provider_notices add constraint provider_notices_kind_check
  check (kind in ('mp_refunded','mp_charged_back','mp_in_mediation','mp_reconnect','mp_cost','mp_connect','new_follower','mp_term','holiday',
                  'suspended','reactivated','holiday_bookings','new_booking','client_cancel','mp_linked'));
alter table public.email_outbox drop constraint if exists email_outbox_kind_check;
alter table public.email_outbox add constraint email_outbox_kind_check
  check (kind in ('conf','r24','r2','rev','bday','cancel','account','new_booking','client_cancel','mp_linked','mp_reconnect'));

-- la conexión del negocio anda: cobra con una cuenta activa sin error de renovación
create or replace function public.mp_connection_ok(pid bigint) returns boolean
language sql stable security definer set search_path = public as $$
  select public.provider_can_charge(pid)
     and not exists (select 1 from public.mp_accounts a where a.provider_id = pid and a.status = 'active' and a.last_error is not null)
$$;

-- ---------- Conectar ----------
-- Como en 20261023215124_cobros.sql, más: candado por cuenta de Mercado Pago, account_in_use, bitácora y aviso de cambio.
drop function if exists public.mp_connect(bigint, text, text, text, int);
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
  -- la última cuenta del negocio (la activa o, si no hay, la más reciente): para saber si es la misma u otra
  select a.mp_user_id into last_uid from public.mp_accounts a where a.provider_id = p_provider
   order by (a.status = 'active') desc, a.connected_at desc, a.id desc limit 1;
  update public.mp_accounts set status = 'refunds_only', disconnected_at = now()
   where provider_id = p_provider and status = 'active' and mp_user_id is distinct from uidtxt;
  insert into public.mp_accounts as a (provider_id, mp_user_id, status, access_token, refresh_token, expires_at, connected_at, refreshed_at)
  values (p_provider, uidtxt, 'active', p_access, p_refresh,
          case when p_expires_in > 0 then now() + make_interval(secs => p_expires_in) end, now(), now())
  on conflict (provider_id, mp_user_id) do update set status = 'active', access_token = excluded.access_token,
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

-- ---------- Desconectar: igual que en 20261023215124_cobros.sql, con la bitácora ----------
create or replace function public.mp_disconnect() returns jsonb
language plpgsql security definer set search_path = public as $$
declare pid bigint := public.my_provider(); n int; acct bigint;
begin
  if pid is null then raise exception 'not_provider'; end if;
  update public.mp_accounts set status = 'refunds_only', disconnected_at = now() where provider_id = pid and status = 'active'
  returning id into acct;
  get diagnostics n = row_count;
  if n = 0 then raise exception 'mp_not_connected'; end if;
  insert into public.mp_account_log (provider_id, mp_account_id, action, actor) values (pid, acct, 'disconnect', auth.uid());
  update public.bookings set status = 'expired', hold_expires_at = now() - interval '1 second'
   where provider_id = pid and status = 'hold' and mp_preference_id is null;
  return public.my_mp_status();
end $$;

-- ---------- La llave no se pudo renovar o dejó de servir (R-T2) ----------
-- Como en 20261024043027_cobros_ajustes.sql (libera la reserva de la renovación; si venció, deja de cobrar), más el aviso
-- al negocio desde el primer fallo de la cuenta que cobra y la bitácora cuando cambia el error. p_notify = false: el
-- problema no es del negocio (por ejemplo, la clave de cifrado del servidor mal cargada), sin aviso.
drop function if exists public.mp_account_error(bigint, text, boolean);
create or replace function public.mp_account_error(p_account bigint, p_error text, p_expired boolean default false,
                                                   p_notify boolean default true) returns void
language plpgsql security definer set search_path = public as $$
declare a record; drop_now boolean;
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
    if coalesce(p_notify, true) then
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

-- ---------- Lo que ve el prestador (Perfil): como en 20261023215124_cobros.sql, más lost, error y expiring_at ----------
create or replace function public.my_mp_status() returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'can_charge', public.provider_can_charge(x.pid),
    'account', (select a.mp_user_id from public.mp_accounts a where a.provider_id = x.pid and a.status = 'active'),
    'expired', exists (select 1 from public.mp_accounts a where a.provider_id = x.pid and a.status = 'active' and a.expires_at <= now()),
    -- la renovación falla (todavía cobra): hasta cuándo sirve la llave
    'error', exists (select 1 from public.mp_accounts a where a.provider_id = x.pid and a.status = 'active' and a.last_error is not null),
    'expiring_at', (select a.expires_at from public.mp_accounts a where a.provider_id = x.pid and a.status = 'active' and a.last_error is not null),
    -- la que cobraba se cayó (venció o dejó de servir) y no hay otra conectada
    'lost', not exists (select 1 from public.mp_accounts a where a.provider_id = x.pid and a.status = 'active')
            and coalesce((select a.last_error is not null from public.mp_accounts a where a.provider_id = x.pid and a.status <> 'purged'
                           order by a.disconnected_at desc nulls last, a.id desc limit 1), false),
    'old_accounts', (select count(*) from public.mp_accounts a where a.provider_id = x.pid and a.status = 'refunds_only'),
    'future_paid', (select count(*) from public.bookings b where b.provider_id = x.pid and b.status = 'confirmed' and b.source = 'app'
                     and b.starts_at > now() and b.paid_mp > 0),
    'paying_now', (select count(*) from public.bookings b where b.provider_id = x.pid and b.status = 'hold'
                    and b.mp_preference_id is not null and b.hold_expires_at > now()),
    'refunds_pending', (select count(*) from public.refunds r where r.provider_id = x.pid and r.status in ('pending','failed')))
  from (select public.my_provider() as pid) x where x.pid is not null
$$;

-- ---------- Email: como en 20261111140000_reservas_al_profesional.sql, más mp_linked y mp_reconnect ----------
create or replace function public.provider_notices_email() returns trigger
language plpgsql security definer set search_path = public as $$
declare owner uuid; bk record;
begin
  if new.kind not in ('suspended','reactivated','new_booking','client_cancel','mp_linked','mp_reconnect') then return null; end if;
  select owner_id into owner from public.providers where id = new.provider_id;
  if owner is null then return null; end if;
  if new.kind in ('new_booking','client_cancel') then
    select b.id, b.starts_at into bk from public.bookings b where b.id = new.ref::bigint and b.provider_id = new.provider_id;
    if bk.id is null then return null; end if;
    insert into public.email_outbox (notice_id, user_id, kind, booking_id, expires_at)
    values (new.id, owner, new.kind, bk.id, least(now() + interval '3 days', bk.starts_at))
    on conflict do nothing;
  elsif new.kind in ('mp_linked','mp_reconnect') then
    insert into public.email_outbox (notice_id, user_id, kind, expires_at)
    values (new.id, owner, new.kind, now() + interval '3 days')
    on conflict do nothing;
  else
    insert into public.email_outbox (notice_id, user_id, kind, expires_at)
    values (new.id, owner, 'account', now() + interval '3 days')
    on conflict do nothing;
  end if;
  return null;
end $$;

-- asuntos y vigencia: como en 20261111140000_reservas_al_profesional.sql, más los dos de Mercado Pago
create or replace function public.emails_due(p_limit int default 50)
returns table (id bigint, to_email text, subject text, body text, provider_name text, site_url text, optional boolean, for_provider boolean)
language plpgsql security definer set search_path = public as $$
declare r record; skip text; subj text; site text := (select s.site_url from public.app_settings s where s.id);
begin
  for r in select o.id, o.kind, o.expires_at, o.user_id, coalesce(m.body, n.body) as body, coalesce(pm.name, pn.name) as pname,
                  n.kind as nkind, n.ref as nref, n.provider_id as npid, pn.status as pstatus, (o.notice_id is not null) as to_provider,
                  u.email, u.email_confirmed_at, coalesce(pr.email_notices, true) as wants, coalesce(pr.email_bookings, true) as wants_bk,
                  b.status as bstatus, b.starts_at, b.provider_id as bpid, b.client_name,
                  b.starts_at at time zone public.provider_tz(b.provider_id) as lt
             from public.email_outbox o
             left join public.client_messages m on m.id = o.message_id
             left join public.providers pm on pm.id = m.provider_id
             left join public.provider_notices n on n.id = o.notice_id
             left join public.providers pn on pn.id = n.provider_id
             join auth.users u on u.id = o.user_id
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
                 when r.expires_at <= now() then 'stale'
                 when r.body is null or r.pname is null then 'stale'
                 when r.kind in ('r24','r2','conf') and (r.bstatus is distinct from 'confirmed' or r.starts_at <= now()) then 'stale'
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
    optional := public.email_optional(r.kind) or r.kind in ('new_booking','client_cancel'); for_provider := r.to_provider;
    return next;
  end loop;
end $$;

-- ---------- Push: como en 20261112130000_avisos_solos.sql, más «renovar» y mp_linked ----------
create or replace function public.push_due(p_limit int default 100)
returns table (id bigint, endpoint text, p256dh text, auth text, title text, body text, url text, tag text, ttl int, urgency text)
language plpgsql security definer set search_path = public as $$
declare r record; skip text; hday text; t text; b text; u text; who text; svc text; pname text; lt timestamp;
        b_status text; b_start timestamptz; b_pid bigint; b_svc text; b_client text;
        o_start timestamptz; o_pid bigint; o_slug text; o_body text; a_kind text; a_status text;
begin
  for r in select o.id, o.kind, o.source, o.source_id, o.booking_id, o.expires_at, s.endpoint, s.p256dh, s.auth,
                  coalesce(pr.push_notices, true) as wants, coalesce(pr.push_bookings, true) as wants_bookings,
                  coalesce(pr.push_followers, true) as wants_followers
             from public.push_outbox o
             join public.push_subscriptions s on s.id = o.subscription_id
             left join public.profiles pr on pr.id = o.user_id
            where o.status = 'pending' and o.next_attempt_at <= now()
            order by o.next_attempt_at, o.id
            limit greatest(coalesce(p_limit, 100), 1)
            for update of o skip locked loop
    b_status := null; b_start := null; b_pid := null; b_svc := null; b_client := null;
    o_start := null; o_pid := null; o_slug := null; o_body := null; a_kind := null; a_status := null;
    if r.booking_id is not null then
      select bb.status, bb.starts_at, bb.provider_id, bb.service_name, bb.client_name into b_status, b_start, b_pid, b_svc, b_client
        from public.bookings bb where bb.id = r.booking_id;
    end if;
    if r.kind = 'offer' then
      select so.starts_at, so.provider_id, p.slug, m.body into o_start, o_pid, o_slug, o_body
        from public.client_messages m
        join public.slot_offers so on so.id = m.ref::bigint
        join public.providers p on p.id = so.provider_id
       where m.id = r.source_id and m.kind = 'offer';
    end if;
    if r.kind = 'account' then
      select n.kind, p.status into a_kind, a_status
        from public.provider_notices n join public.providers p on p.id = n.provider_id where n.id = r.source_id;
    end if;
    skip := case when (public.push_optional(r.kind) and not r.wants) or (public.push_booking_kind(r.kind) and not r.wants_bookings)
                   or (r.kind = 'new_follower' and not r.wants_followers) then 'opt_out'
                 when r.expires_at <= now() then 'stale'
                 when r.kind in ('conf','r24','r2','new_booking') and (b_status is distinct from 'confirmed' or b_start <= now()) then 'stale'
                 when r.kind = 'client_cancel' and (b_start is null or b_start <= now()) then 'stale'
                 -- 10/11 (20261110120000_avisos_seguidores.sql): dejó de seguir al profesional → lo que quedaba en la cola de ese profesional ya no le llega
                 when r.kind in ('offer','news') and not exists (
                        select 1 from public.client_messages m join public.follows f on f.provider_id = m.provider_id and f.user_id = m.user_id
                         where m.id = r.source_id) then 'unfollowed'
                 when r.kind = 'offer' and (o_start is null or o_start <= now()) then 'stale'
                 -- 10/11 · feriados (D39): el de 7 días antes, si ya eligió; el de los turnos, si ya lo abrió; los dos, si el
                 -- admin sacó el feriado
                 when r.kind = 'holiday' and exists (select 1 from public.provider_notices n where n.id = r.source_id and (
                        not exists (select 1 from public.holidays h where h.day::text = n.ref)
                        or (n.kind = 'holiday' and exists (select 1 from public.provider_holidays d where d.provider_id = n.provider_id and d.day::text = n.ref))
                        or (n.kind = 'holiday_bookings' and exists (select 1 from public.provider_holidays d where d.provider_id = n.provider_id and d.day::text = n.ref and d.open)))) then 'stale'
                 -- 10/11 · cuenta: el aviso de suspendida solo mientras lo esté; el de activa, solo si no la volvieron a suspender
                 when r.kind = 'account' and (a_kind is null or a_status = 'deleted' or (a_kind = 'suspended') <> (a_status = 'suspended')) then 'stale'
            end;
    if skip is not null then
      update public.push_outbox set status = 'skipped', skip_reason = skip where push_outbox.id = r.id;
      continue;
    end if;
    t := null; b := null; u := null;
    if r.source = 'message' then
      select p.name into pname from public.client_messages m join public.providers p on p.id = m.provider_id where m.id = r.source_id;
      lt := b_start at time zone public.provider_tz(b_pid);
      case r.kind
        when 'conf' then t := 'Turno confirmado'; b := pname || ' · ' || public.push_when(b_start, b_pid);
        when 'r24'  then t := 'Mañana tenés turno'; b := pname || ' a las ' || to_char(lt, 'HH24:MI');
        when 'r2'   then t := 'Hoy a las ' || to_char(lt, 'HH24:MI') || ' tenés turno'; b := pname || coalesce(' · ' || nullif(b_svc, ''), '');
        when 'rev'  then t := '¿Qué tal tu turno?'; b := 'Contale a ' || pname || ' cómo te fue';
        when 'bday' then t := '¡Feliz cumpleaños!'; b := 'De parte de ' || pname;
        when 'offer' then t := 'Turno libre en ' || pname; b := o_body;
        when 'news' then t := 'Novedad de ' || pname; select m.body into b from public.client_messages m where m.id = r.source_id;
        -- 12/11: el mensaje que el profesional le escribe (Clientes → Mensajes), con su texto
        when 'msg' then t := 'Mensaje de ' || pname; select m.body into b from public.client_messages m where m.id = r.source_id;
        else t := case when b_status = 'expired' then 'No pudimos confirmar tu turno' else 'Se canceló tu turno' end;
             b := pname || '. Abrí TuTiempo para ver el detalle.';
      end case;
      u := case when r.kind = 'news' then '/' || (select p.slug from public.client_messages m join public.providers p on p.id = m.provider_id where m.id = r.source_id)
                when r.kind = 'offer' then '/' || o_slug || '?dia=' || to_char(o_start at time zone public.provider_tz(o_pid), 'YYYY-MM-DD')
                when r.booking_id is not null and r.kind in ('conf','r24','r2','cancel','rev') then '/turno/' || r.booking_id
                else '/mis-turnos' end;
    elsif r.source = 'booking' then
      -- del cliente, solo el nombre de pila (sin apellido ni teléfono)
      who := left(coalesce(nullif(split_part(trim(b_client), ' ', 1), ''), 'Un cliente'), 30);
      svc := coalesce(nullif(b_svc, ''), 'Turno');
      t := case r.kind when 'new_booking' then 'Nueva reserva' else 'Se canceló una reserva' end;
      b := who || ' · ' || svc || ' · ' || public.push_when(b_start, b_pid);
      u := '/panel/agenda?dia=' || to_char(b_start at time zone public.provider_tz(b_pid), 'YYYY-MM-DD');
    else
      -- C06 (V8): un seguidor nuevo, con su nombre de pila (lo guarda el aviso; nada más). 4/11: a la pestaña Seguidores
      if r.kind = 'test' then
        -- 12/11: «Mandarme una de prueba» (Mi perfil → Notificaciones)
        t := 'Prueba de TuTiempo'; b := 'Si ves esto, las notificaciones funcionan en este dispositivo.'; u := '/';
      elsif r.kind = 'account' then
        -- 10/11 · cuenta suspendida (D43): llega siempre (aviso del servicio), a la Agenda, donde está el aviso fijo
        t := case a_kind when 'suspended' then 'Tu cuenta está suspendida' else 'Tu cuenta está activa de nuevo' end;
        b := case a_kind when 'suspended' then 'No aparecés en TuTiempo ni recibís reservas nuevas. Abrí tu panel para ver cómo resolverlo.'
                         else 'Ya aparecés en TuTiempo y podés recibir reservas nuevas.' end;
        u := '/panel/agenda';
      elsif r.kind = 'holiday' then
        -- 10/11 · feriados (D39): «El lunes 24/11 es feriado y tu agenda está cerrada. ¿Vas a trabajar?», a Horarios
        -- (Próximos feriados); «Tenés N turnos el …, que es feriado…», a la Agenda de ese día
        select n.body, case when n.kind = 'holiday_bookings' then n.ref end into b, hday from public.provider_notices n where n.id = r.source_id;
        if hday is not null then
          t := 'Turnos en un feriado'; u := '/panel/agenda?dia=' || hday;
        else
          t := 'Feriado: tu agenda está cerrada'; u := '/panel/horarios';
        end if;
      elsif r.kind = 'new_follower' then
        select n.body into b from public.provider_notices n where n.id = r.source_id;
        t := 'Nuevo seguidor'; b := left(coalesce(b, 'Alguien empezó a seguirte'), 120); u := '/panel/clientes?ver=seguidores';
      -- C41/C42 (V6): el aviso de TuTiempo para conectar Mercado Pago por primera vez ("Avisarle" en el admin)
      elsif r.kind = 'mp_reconnect' and (select n.kind from public.provider_notices n where n.id = r.source_id) = 'mp_connect' then
        t := 'Conectá Mercado Pago'; b := 'Sin Mercado Pago no podés cobrar señas ni recibir reservas online. Conectalo desde tu perfil.';
        u := '/panel/perfil';
      -- Etapa 1 · R-T2: no se pudo renovar la conexión (todavía cobra, vence pronto); si ya se arregló, no se manda
      elsif r.kind = 'mp_reconnect' and (select n.ref from public.provider_notices n where n.id = r.source_id) like 'renovar-%' then
        if public.mp_connection_ok((select n.provider_id from public.provider_notices n where n.id = r.source_id)) then
          t := null;
        else
          t := 'Revisá tu conexión con Mercado Pago'; b := 'No pudimos renovarla. Volvé a conectarla desde tu perfil para no dejar de cobrar señas.';
          u := '/panel/perfil';
        end if;
      -- Etapa 1 · R-S1: se conectó otra cuenta de Mercado Pago (mp_linked, push del tipo cobros)
      elsif r.kind = 'cobros' and (select n.kind from public.provider_notices n where n.id = r.source_id) = 'mp_linked' then
        t := 'Cambió tu cuenta de Mercado Pago'; b := 'Desde ahora las señas se cobran en la cuenta nueva. Si no fuiste vos, avisanos.';
        u := '/panel/perfil';
      elsif r.kind = 'mp_reconnect' and public.mp_connection_ok((select n.provider_id from public.provider_notices n where n.id = r.source_id)) then
        -- ya volvió a conectar: el aviso de «Volvé a conectar» no se manda
        t := null;
      else
        t := case r.kind when 'mp_reconnect' then 'Volvé a conectar Mercado Pago' else 'Novedad en tus cobros' end;
        b := case r.kind when 'mp_reconnect' then 'Hoy no podés cobrar señas. Conectalo desde tu perfil.' else 'Abrí tu panel para ver el detalle.' end;
        u := case r.kind when 'mp_reconnect' then '/panel/perfil' else '/panel/agenda' end;
      end if;
    end if;
    if t is null or b is null then
      update public.push_outbox set status = 'skipped', skip_reason = 'stale' where push_outbox.id = r.id;
      continue;
    end if;
    update public.push_outbox set next_attempt_at = now() + interval '2 minutes' where push_outbox.id = r.id;
    id := r.id; endpoint := r.endpoint; p256dh := r.p256dh; auth := r.auth; title := left(t, 80); body := left(b, 160); url := u;
    -- los avisos de un mismo turno se reemplazan entre sí en la pantalla (el recordatorio pisa a la confirmación)
    tag := case when r.booking_id is not null then 'turno-' || r.booking_id else r.kind || '-' || r.source_id end;
    -- cuánto la guarda el servicio de push si el dispositivo está apagado: hasta que vence, y nunca después del turno
    ttl := greatest(60, least(2419200, extract(epoch from (least(r.expires_at, case when r.kind in ('conf','r24','r2','new_booking') then b_start end) - now()))::int));
    urgency := case when r.kind in ('conf','cancel','r2','new_booking','client_cancel','mp_reconnect','account') then 'high' else 'normal' end;
    return next;
  end loop;
end $$;

-- ---------- «Para revisar»: como en 20261111120000_mp_ipn.sql, más las cuentas caídas sin otra conectada ----------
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
             (a.status <> 'active' and p.status = 'active' and not exists (select 1 from public.mp_accounts c where c.provider_id = a.provider_id and c.status = 'active')) as lost,
             a.expires_at
      from public.mp_accounts a join public.providers p on p.id = a.provider_id
      where a.last_error is not null and a.status <> 'purged'
        and (a.status = 'active' or exists (select 1 from public.refunds r where r.mp_account_id = a.id and r.status in ('pending','failed'))
             or (p.status = 'active'
                 and not exists (select 1 from public.mp_accounts c where c.provider_id = a.provider_id and c.status = 'active')
                 and a.id = (select c.id from public.mp_accounts c where c.provider_id = a.provider_id and c.status <> 'purged'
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

-- ---------- Permisos ----------
revoke execute on function public.mp_connect(bigint, text, text, text, int, uuid), public.mp_account_error(bigint, text, boolean, boolean),
  public.mp_connection_ok(bigint), public.mp_disconnect(), public.my_mp_status()
  from public, anon, authenticated;
grant execute on function public.mp_connect(bigint, text, text, text, int, uuid), public.mp_account_error(bigint, text, boolean, boolean)
  to service_role;
grant execute on function public.mp_disconnect(), public.my_mp_status() to authenticated;
revoke execute on function public.emails_due(int), public.push_due(int), public.provider_notices_email() from public, anon, authenticated;
grant execute on function public.emails_due(int), public.push_due(int) to service_role;
grant execute on function public.admin_review() to authenticated;
