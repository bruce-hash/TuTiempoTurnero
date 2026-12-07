-- F1 · Empleados (D68), parte 2c-2: vacaciones y ofertas por integrante.
--   · block_days(..., p_staff): sin integrante, como hoy (todo el local), con el día que va del primer al último horario
--     del negocio o de cualquier integrante con horario propio. Con integrante (D68 (4)): si tiene turnos confirmados en
--     esos días no bloquea nada ('staff_has_bookings', la lista en DETAIL: primero reasignar o cancelar); si no, vencen
--     sus reservas en pago y su día queda cerrado (🏖️ en su carril, sin pisar los bloqueos del local). Nunca cancela.
--   · offer_slot(..., p_staff): una oferta es siempre de un integrante (D68 (13)); sin elegir, el único activo. El hueco
--     se mira en su carril y no se repite por integrante; con más de uno, el mensaje dice con quién.
--   · my_messages: la oferta trae el integrante (para elegirlo al reservar).
--   · holiday_notices: las vacaciones de un integrante no apagan el aviso de feriado del negocio.

-- ---------- Vacaciones (como en 20261001000004_functions.sql, más el integrante) ----------
drop function if exists public.block_days(date, date, text);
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
               and (staff_id is null or staff_id = p_staff)
               and starts_at >= d::timestamp at time zone tz and starts_at < (d + 1)::timestamp at time zone tz) then continue; end if;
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
    for r in select b.id, b.client_id, b.client_name, b.service_name, b.starts_at, b.source, b.status, b.paid_mp + b.paid_wallet as paid,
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
                                       'time', to_char(r.starts_at at time zone tz, 'HH24:MI'), 'app', r.client_id is not null, 'tel', r.tel, 'paid', r.paid);
    end loop;
    delete from public.bookings where provider_id = pid and source = 'block'
       and starts_at >= d::timestamp at time zone tz and starts_at < (d + 1)::timestamp at time zone tz;
    insert into public.bookings (provider_id, client_name, service_name, source, status, starts_at, ends_at, price)
    values (pid, 'Día bloqueado', why, 'block', 'confirmed', (d + o) at time zone tz, (d + c) at time zone tz, 0);
    nb := nb + 1;
  end loop;
  return jsonb_build_object('blocked', nb, 'cancelled', lst);
end $$;
revoke all on function public.block_days(date, date, text, bigint) from public, anon;
grant execute on function public.block_days(date, date, text, bigint) to authenticated;

-- ---------- Ofertas (como en 20261107170000_mensajes_seguridad.sql, más el integrante) ----------
-- no se repite por integrante (índices nuevos; los de antes se van)
create unique index if not exists slot_offers_once_staff on public.slot_offers (provider_id, coalesce(staff_id, 0), starts_at) where target_user is null;
create unique index if not exists slot_offers_once_user_staff on public.slot_offers (provider_id, coalesce(staff_id, 0), starts_at, target_user) where target_user is not null;
drop index if exists public.slot_offers_once;
drop index if exists public.slot_offers_once_user;
drop function if exists public.offer_slot(timestamptz, timestamptz, uuid);
create or replace function public.offer_slot(p_starts timestamptz, p_ends timestamptz, p_user uuid default null, p_staff bigint default null)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare pid bigint := public.my_provider(); tz text; oid bigint; n int := 0; today int; cap int; msg text; lt timestamp; le timestamp;
        st bigint := p_staff; cnt int; who text;
begin
  if pid is null then raise exception 'not_provider'; end if;
  if not public.provider_is_active(pid) then raise exception 'not_active'; end if;
  if p_starts is null or p_ends is null or p_ends <= p_starts or p_ends - p_starts > interval '14 hours'
     or p_starts > now() + interval '120 days' then
    raise exception 'bad_offer';
  end if;
  if p_starts <= now() then raise exception 'offer_past'; end if;
  -- F1 (D68 (13)): una oferta es siempre de un integrante; sin elegir, el único activo
  if st is null then
    select count(*), min(id) into cnt, st from public.provider_staff where provider_id = pid and active;
    if cnt <> 1 then raise exception 'staff_required'; end if;
  end if;
  if not exists (select 1 from public.provider_staff where id = st and provider_id = pid and active) then raise exception 'bad_staff'; end if;
  -- el hueco tiene que seguir libre en su carril (ni turnos, ni reservas en pago, ni bloqueos suyos o del local)
  if exists (select 1 from public.bookings b where b.provider_id = pid and b.status in ('hold','confirmed','done')
               and (b.staff_id = st or b.staff_id is null)
               and b.during && tstzrange(p_starts, p_ends, '[)')) then
    raise exception 'offer_taken';
  end if;
  tz := coalesce(public.provider_tz(pid), 'America/Argentina/Buenos_Aires');
  -- de a una por prestador, para que los límites no se pasen con dos toques seguidos
  perform pg_advisory_xact_lock(hashtext('tt-offer'), pid::int);
  if p_user is null then
    if exists (select 1 from public.slot_offers where provider_id = pid and starts_at = p_starts and target_user is null
                 and coalesce(staff_id, 0) = st) then
      raise exception 'offer_repeated';
    end if;
  else
    if not exists (select 1 from public.follows where provider_id = pid and user_id = p_user) then
      raise exception 'not_follower';
    end if;
    if exists (select 1 from public.slot_offers where provider_id = pid and starts_at = p_starts and target_user = p_user
                 and coalesce(staff_id, 0) = st) then
      raise exception 'offer_repeated';
    end if;
  end if;
  select count(*) into today from public.slot_offers
   where provider_id = pid and (target_user is null) = (p_user is null)
     and (created_at at time zone tz)::date = (now() at time zone tz)::date;
  -- a todos: las ofertas y las novedades ("Avisar a tus seguidores") comparten el tope de 5 por día
  if p_user is null then
    today := today + public.follower_posts_today(pid, tz);
  end if;
  cap := case when p_user is null then 5 else 10 end;
  if today >= cap then raise exception 'offer_limit'; end if;

  insert into public.slot_offers (provider_id, starts_at, ends_at, target_user, staff_id) values (pid, p_starts, p_ends, p_user, st)
  returning id into oid;
  lt := p_starts at time zone tz;
  le := p_ends at time zone tz;
  msg := 'Tengo un turno libre el ' || (array['domingo','lunes','martes','miércoles','jueves','viernes','sábado'])[extract(dow from lt)::int + 1]
         || ' ' || to_char(lt, 'DD/MM') || ' de ' || to_char(lt, 'HH24:MI') || ' a ' || to_char(le, 'HH24:MI') || '. ¿Lo querés?';
  -- con más de un integrante, con quién (el nombre como lo cargó el negocio, D68 (15))
  if (select count(*) from public.provider_staff where provider_id = pid and active) > 1 then
    select nullif(btrim(name), '') into who from public.provider_staff where id = st;
    if who is not null then msg := replace(msg, '. ¿Lo querés?', ' con ' || who || '. ¿Lo querés?'); end if;
  end if;
  insert into public.client_messages (provider_id, user_id, kind, ref, body)
  select pid, f.user_id, 'offer', oid::text, msg
    from public.follows f
   where f.provider_id = pid and (p_user is null or f.user_id = p_user)
  on conflict do nothing;
  get diagnostics n = row_count;
  update public.slot_offers set recipients = n where id = oid;
  return jsonb_build_object('id', oid, 'sent', n);
end $$;
revoke all on function public.offer_slot(timestamptz, timestamptz, uuid, bigint) from public, anon;
grant execute on function public.offer_slot(timestamptz, timestamptz, uuid, bigint) to authenticated;

-- ---------- Bandeja del cliente (como en 20261104190000_seguidores.sql, más el integrante de la oferta) ----------
create or replace function public.my_messages() returns jsonb
language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(x order by x.created_at desc), '[]') from (
    select m.id, m.provider_id, p.name as provider_name, p.photo_path, p.hue, m.body, m.created_at,
           m.read_at is not null as read, m.kind, m.ref, p.slug,
           case when m.kind = 'offer' then (select jsonb_build_object('starts', so.starts_at, 'ends', so.ends_at,
                                                    'staff_id', s.id, 'staff_name', nullif(btrim(s.name), ''))
                                              from public.slot_offers so left join public.provider_staff s on s.id = so.staff_id and s.active
                                             where so.id = m.ref::bigint) end as slot
    from public.client_messages m join public.providers p on p.id = m.provider_id
    where m.user_id = auth.uid() and m.dismissed_at is null
    order by m.created_at desc limit 50) x
$$;

-- ---------- Aviso de feriado (como en 20261110240000_feriados_cerrados.sql): solo lo apaga un cierre del local ----------
create or replace function public.holiday_notices() returns int
language plpgsql security definer set search_path = public as $$
declare n int := 0;
begin
  insert into public.provider_notices (provider_id, kind, ref, body)
  select x.pid, 'holiday', x.day::text,
         'El ' || public.holiday_label(x.day) || ' es feriado y tu agenda está cerrada. ¿Vas a trabajar?'
         || case when x.n = 1 then ' Tenés 1 turno ese día: se mantiene.'
                 when x.n > 1 then ' Tenés ' || x.n || ' turnos ese día: se mantienen.' else '' end
    from (select p.id as pid, h.day, public.holiday_bookings(p.id, h.day) as n,
                 coalesce(public.provider_tz(p.id), 'America/Argentina/Buenos_Aires') as tz
            from public.holidays h
            join public.holiday_years hy on hy.year = extract(year from h.day)::int and hy.confirmed_at is not null
            join public.providers p on p.status = 'active') x
   where x.day >= (now() at time zone x.tz)::date and x.day <= (now() at time zone x.tz)::date + 7
     and exists (select 1 from public.provider_hours ph where ph.provider_id = x.pid and ph.dow = extract(dow from x.day)::int)
     and not exists (select 1 from public.provider_holidays d where d.provider_id = x.pid and d.day = x.day)
     and not exists (select 1 from public.bookings b where b.provider_id = x.pid and b.source = 'block' and b.staff_id is null and coalesce(b.service_name, '') like '🏖️%'
                       and b.starts_at >= x.day::timestamp at time zone x.tz and b.starts_at < (x.day + 1)::timestamp at time zone x.tz)
  on conflict (provider_id, kind, ref) do nothing;
  get diagnostics n = row_count;
  return n;
end $$;
