-- F1 · Empleados (D50, D68), parte 2a: el turnero por integrante y lo que lee la app.
-- Análisis: docs/analisis/funcionalidad-empleados.md §8.1 y §8.4. Con un solo integrante todo da lo mismo que hoy.
--   · staff_hours_of: las franjas de un integrante (las suyas si tiene horario propio; si no, las del negocio);
--   · staff_slot_starts / staff_slot_fits: la cuenta de slot_starts (D31, feriados D39) para el carril de un integrante:
--     choca con sus turnos y con los bloqueos de todo el local; un día de vacaciones del local o suyo no tiene horarios;
--   · slot_starts / slot_fits conservan su firma (§5.0: no se les agregan parámetros) y pasan a ser el carril del titular;
--   · next_free_slot: el primer horario libre de cualquier integrante activo que haga algún servicio activo;
--   · provider_busy suma staff_id (una app vieja ignora la columna); get_provider suma 'staff';
--   · my_bookings suma staff_id y staff_name; provider_occupancy acepta un integrante (D68 (13)).
-- Las funciones del panel (alta de integrantes, horarios, bajas, reasignar, vacaciones, ofertas) van en la parte 2b.

-- ---------- Franjas de un integrante ----------
create or replace function public.staff_hours_of(p_staff bigint, p_dow int)
returns table (opens time, closes time)
language sql stable security definer set search_path = public as $$
  select h.opens, h.closes from public.staff_hours h join public.provider_staff s on s.id = h.staff_id
   where h.staff_id = p_staff and s.own_hours and h.dow = p_dow
  union all
  select h.opens, h.closes from public.provider_hours h join public.provider_staff s on s.provider_id = h.provider_id
   where s.id = p_staff and not s.own_hours and h.dow = p_dow
  order by 1
$$;

-- ---------- El turnero de un integrante (misma cuenta que slot_starts, 20261110240000_feriados_cerrados.sql) ----------
create or replace function public.staff_slot_starts(pid bigint, p_staff bigint, p_day date, p_dur int, p_ignore bigint default null)
returns setof timestamp
language plpgsql stable security definer set search_path = public as $$
declare tz text := public.provider_tz(pid); h record; p timestamp; e timestamptz;
begin
  if pid is null or p_staff is null or p_day is null or coalesce(p_dur, 0) <= 0 then return; end if;
  if not exists (select 1 from public.provider_staff where id = p_staff and provider_id = pid) then return; end if;
  -- feriado cerrado (D39): sin horarios; los turnos que ya tenía ese día siguen en pie
  if public.holiday_closed(pid, p_day) then return; end if;
  -- día de vacaciones del local o del integrante: sin horarios (aunque el integrante tenga un horario más largo)
  if exists (select 1 from public.bookings b
              where b.provider_id = pid and b.source = 'block' and coalesce(b.service_name, '') like '🏖️%'
                and b.status in ('hold','confirmed','done') and (b.staff_id is null or b.staff_id = p_staff)
                and b.starts_at >= p_day::timestamp at time zone tz and b.starts_at < (p_day + 1)::timestamp at time zone tz) then
    return;
  end if;
  for h in select * from public.staff_hours_of(p_staff, extract(dow from p_day)::int) loop
    p := p_day + h.opens;
    while p + make_interval(mins => p_dur) <= p_day + h.closes loop
      select max(b.busy_until) into e from public.bookings b
       where b.provider_id = pid and (b.staff_id = p_staff or b.staff_id is null)
         and b.status in ('hold','confirmed','done') and b.id is distinct from p_ignore
         and b.during && tstzrange(p at time zone tz, (p + make_interval(mins => p_dur)) at time zone tz, '[)');
      if e is null then
        return next p;
        p := p + make_interval(mins => p_dur);
      else
        p := greatest(e at time zone tz, p + interval '1 minute');
      end if;
    end loop;
  end loop;
end $$;

create or replace function public.staff_slot_fits(pid bigint, p_staff bigint, local_start timestamp, dur int) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.staff_slot_starts(pid, p_staff, local_start::date, dur) s where s = local_start)
$$;

-- slot_starts y slot_fits (misma firma): el carril del titular. Con un solo integrante, lo de siempre
create or replace function public.slot_starts(pid bigint, p_day date, p_dur int, p_ignore bigint default null)
returns setof timestamp
language plpgsql stable security definer set search_path = public as $$
begin
  return query select * from public.staff_slot_starts(pid,
    (select id from public.provider_staff where provider_id = pid and is_default), p_day, p_dur, p_ignore);
end $$;

-- ---------- Primer horario libre (tarjetas del listado): de cualquier integrante activo con algún servicio ----------
create or replace function public.next_free_slot(pid bigint, dur int default null) returns timestamptz
language plpgsql stable security definer set search_path = public as $$
declare tz text := public.provider_tz(pid); st record; d int; t timestamp; now_l timestamp; dd int; day date;
        crew bigint[];
begin
  if public.client_blocked(pid, auth.uid()) then return null; end if;
  select * into st from public.provider_settings where provider_id = pid;
  if st is null or not st.online or not public.provider_can_charge(pid) then return null; end if;
  dd := coalesce(dur, (select min(duration_min) from public.services where provider_id = pid and active));
  if dd is null then return null; end if;
  crew := array(select s.id from public.provider_staff s
                 where s.provider_id = pid and s.active
                   and exists (select 1 from public.service_staff ss join public.services sv on sv.id = ss.service_id and sv.active
                                where ss.staff_id = s.id)
                 order by s.sort, s.id);
  if cardinality(crew) = 0 then return null; end if;
  now_l := (now() at time zone tz) + make_interval(mins => st.notice_min);
  for d in 0 .. st.ahead_days - 1 loop
    day := (now() at time zone tz)::date + d;
    -- por día, el mínimo entre los integrantes: corta en el primer día con algún hueco
    select min(x) into t from unnest(crew) c(sid), lateral public.staff_slot_starts(pid, c.sid, day, dd) x where x >= now_l;
    if t is not null then return t at time zone tz; end if;
  end loop;
  return null;
end $$;

-- ---------- Ocupados públicos: suma staff_id (una app vieja ignora la columna); sigue sin datos del cliente ----------
drop function if exists public.provider_busy(bigint, date, date);
create or replace function public.provider_busy(pid bigint, p_from date, p_to date)
returns table (starts_at timestamptz, ends_at timestamptz, day_block boolean, staff_id bigint)
language sql stable security definer set search_path = public as $$
  select b.starts_at, b.busy_until, (b.source = 'block' and coalesce(b.service_name, '') like '🏖️%'), b.staff_id
    from public.bookings b
   where b.provider_id = pid and b.status in ('hold','confirmed','done')
     and b.starts_at >= p_from::timestamp at time zone public.provider_tz(pid)
     and b.starts_at <  (least(p_to, p_from + 140) + 1)::timestamp at time zone public.provider_tz(pid)
   order by b.starts_at
   limit 5000
$$;
revoke all on function public.provider_busy(bigint, date, date) from public;
grant execute on function public.provider_busy(bigint, date, date) to anon, authenticated, service_role;

-- ---------- Perfil público: suma 'staff' (integrantes activos, sus servicios y su horario) ----------
-- copia de 20261110190000_eliminar_bloquear.sql; un servicio sin ningún integrante activo no aparece en ningún 'staff'.
-- Con sesión del bloqueado (D45), sin horarios, como 'hours'.
create or replace function public.get_provider(pid bigint) returns jsonb
language sql stable security definer set search_path = public as $$
  select case when p.id is null then null else jsonb_build_object(
    'id', p.id, 'slug', p.slug, 'name', p.name, 'bio', p.bio, 'address', p.address, 'instagram', p.instagram,
    'hue', p.hue, 'photo_path', p.photo_path, 'rating_avg', p.rating_avg, 'rating_count', p.rating_count, 'followers', p.followers,
    'dni_verified', p.dni_verified, 'tz', c.tz, 'can_charge', public.provider_can_charge(p.id),
    'categories', (select coalesce(jsonb_agg(pc.category_id order by pc.is_primary desc, pc.category_id), '[]') from public.provider_categories pc where pc.provider_id = p.id),
    'services', (select coalesce(jsonb_agg(jsonb_build_object('id', s.id, 'name', s.name, 'duration', s.duration_min, 'price', s.price, 'category', s.category_id,
                   'repeat_days', s.repeat_days, 'prep_note', s.prep_note, 'stamp_goal', s.stamp_goal,
                   'addons', (select coalesce(jsonb_agg(jsonb_build_object('id', a.id, 'name', a.name, 'price', a.price, 'duration', a.duration_min) order by a.sort, a.id), '[]')
                              from public.service_addons a where a.service_id = s.id and a.active)) order by s.category_id, s.sort, s.price), '[]')
                 from public.services s where s.provider_id = p.id and s.active),
    'settings', (select to_jsonb(st) from public.provider_settings st where st.provider_id = p.id),
    'hours', case when x.no_slots then '[]'::jsonb else
              (select coalesce(jsonb_agg(jsonb_build_object('dow', h.dow, 'shift', h.shift, 'opens', to_char(h.opens,'HH24:MI'), 'closes', to_char(h.closes,'HH24:MI'))), '[]')
               from public.provider_hours h where h.provider_id = p.id) end,
    'staff', (select coalesce(jsonb_agg(jsonb_build_object(
                'id', s.id, 'name', s.name, 'sort', s.sort, 'own_hours', s.own_hours,
                'services', (select coalesce(jsonb_agg(ss.service_id order by ss.service_id), '[]') from public.service_staff ss
                              join public.services sv on sv.id = ss.service_id and sv.active where ss.staff_id = s.id),
                'hours', case when x.no_slots or not s.own_hours then '[]'::jsonb else
                          (select coalesce(jsonb_agg(jsonb_build_object('dow', h.dow, 'shift', h.shift, 'opens', to_char(h.opens,'HH24:MI'), 'closes', to_char(h.closes,'HH24:MI'))), '[]')
                           from public.staff_hours h where h.staff_id = s.id) end) order by s.sort, s.id), '[]')
              from public.provider_staff s where s.provider_id = p.id and s.active),
    'reviews', (select coalesce(jsonb_agg(r), '[]') from (select id, author, stars, body, reply, created_at from public.reviews where provider_id = p.id order by created_at desc limit 20) r),
    'media', (select coalesce(jsonb_agg(m), '[]') from (select id, storage_path, kind, label from public.media where provider_id = p.id order by created_at desc limit 24) m),
    'following', exists (select 1 from public.follows f where f.provider_id = p.id and f.user_id = auth.uid()),
    'my_stamps', coalesce((select jsonb_object_agg(lc.service_id::text, lc.stamps) from public.loyalty_cards lc where lc.provider_id = p.id and lc.user_id = auth.uid()), '{}'::jsonb),
    'no_slots', x.no_slots
  ) end
  from public.providers p join public.cities c on c.id = p.city_id
  cross join lateral (select public.client_blocked(p.id, auth.uid()) as no_slots) x
  where p.id = pid and (p.status = 'active' or p.owner_id = auth.uid() or public.is_admin())
$$;

-- ---------- Mis turnos: con qué integrante (copia de 20261110190000_eliminar_bloquear.sql + staff_id y staff_name) ----------
create or replace function public.my_bookings() returns jsonb
language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(x order by x.starts_at desc), '[]') from (
    select b.id, b.provider_id, b.service_id, p.name as provider_name, p.address, p.hue,
           coalesce(sv.category_id, (select pc.category_id from public.provider_categories pc where pc.provider_id = p.id and pc.is_primary limit 1)) as category,
           b.service_name, b.starts_at, b.ends_at, b.status, b.price, b.discount_pct, b.deposit, b.paid_mp, b.paid_wallet,
           least(b.client_fee, b.app_fee) as client_fee, b.client_fee as fee_due, b.paid_mp_fee, b.mp_fee, b.mp_fee_pct, b.settle_by_provider, b.cashback, b.series_id, b.attendance_ok, b.addons, b.intake, c.tz, sv.repeat_days, sv.prep_note,
           exists (select 1 from public.reviews r where r.booking_id = b.id) as reviewed, b.pay_method, p.photo_path,
           exists (select 1 from public.loyalty_events le where le.booking_id = b.id and le.kind = 'earn') as stamped,
           rf.amount as refund_amount, rf.done_at as refund_done_at, rf.reason as refund_reason,
           case when rf.amount is null then null when rf.open then 'pending' else 'done' end as refund_status,
           public.client_blocked(b.provider_id, b.client_id) as no_slots,
           b.staff_id, ps.name as staff_name
    from public.bookings b join public.providers p on p.id = b.provider_id join public.cities c on c.id = p.city_id
    left join public.services sv on sv.id = b.service_id
    left join public.provider_staff ps on ps.id = b.staff_id
    left join lateral (select sum(r.amount)::int as amount, max(r.done_at) as done_at, min(r.reason) as reason,
                              bool_or(r.status in ('pending','failed')) as open
                       from public.refunds r where r.booking_id = b.id and r.status <> 'cancelled' having count(*) > 0) rf on true
    where b.client_id = auth.uid() and b.source = 'app'
    order by b.starts_at desc limit 200) x
$$;

-- ---------- Ocupación: de todo el negocio o de un integrante (D68 (13)) ----------
drop function if exists public.provider_occupancy(date, date);
create or replace function public.provider_occupancy(p_from date, p_to date, p_staff bigint default null)
returns table (day date, hour int, busy_min int)
language sql stable security definer set search_path = public as $$
  with pid as (select public.my_provider() as id), tz as (select public.provider_tz((select id from pid)) as z),
  b as (select (bk.starts_at at time zone tz.z) as s, (bk.ends_at at time zone tz.z) as e
        from public.bookings bk, tz where bk.provider_id = (select id from pid) and bk.source <> 'block'
          and bk.status in ('confirmed','done','no_show') and (p_staff is null or bk.staff_id = p_staff)
          and bk.starts_at >= p_from::timestamp at time zone tz.z and bk.starts_at < (least(p_to, p_from + 400) + 1)::timestamp at time zone tz.z),
  h as (select b.*, gs as hs from b, generate_series(date_trunc('hour', b.s), b.e - interval '1 second', interval '1 hour') gs)
  select hs::date, extract(hour from hs)::int,
         sum(extract(epoch from (least(e, hs + interval '1 hour') - greatest(s, hs))) / 60)::int
  from h group by 1, 2 order by 1, 2
$$;
revoke all on function public.provider_occupancy(date, date, bigint) from public, anon;
grant execute on function public.provider_occupancy(date, date, bigint) to authenticated;

-- ---------- Permisos de las funciones nuevas: internas (las usan otras funciones de la base) ----------
revoke all on function public.staff_hours_of(bigint, int), public.staff_slot_starts(bigint, bigint, date, int, bigint),
  public.staff_slot_fits(bigint, bigint, timestamp, int) from public, anon, authenticated;
grant execute on function public.staff_slot_starts(bigint, bigint, date, int, bigint) to service_role;
revoke execute on function public.slot_starts(bigint, date, int, bigint) from public, anon, authenticated;
grant execute on function public.slot_starts(bigint, date, int, bigint) to service_role;
