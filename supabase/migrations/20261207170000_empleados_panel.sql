-- F1 · Empleados (D68), parte 2b: el equipo desde el panel del negocio. Análisis: funcionalidad-empleados.md §8.3.
-- Todo con my_provider() (el dueño), en una transacción y sin escribir las tablas directo:
--   · staff_save: alta o edición de un integrante y sus servicios (hasta 20 activos, nombre único entre activos);
--   · staff_hours_save: su horario propio, de una vez (o volver al del negocio);
--   · staff_set_active: «no atiendo» o baja (no con turnos futuros, no el último, no dejando un servicio sin nadie)
--     y volver a activarlo;
--   · service_staff_set: quién hace un servicio (desde el editor de servicios).
-- Ninguna cancela ni mueve turnos (D68 (10)): devuelven la lista de turnos futuros que quedaron afectados para que el
-- dueño decida (reasignar llega en la parte 2c).

-- nombre limpio: sin controles ni <>, sin espacios de más, de 1 a 40 letras
create or replace function public.staff_clean_name(p_name text) returns text
language sql immutable set search_path = public as $$
  select nullif(left(btrim(regexp_replace(coalesce(p_name, ''), '[[:cntrl:]<>]', '', 'g')), 40), '')
$$;

-- turnos futuros vivos de un integrante (opcional: solo de ciertos servicios), como lista para el panel
create or replace function public.staff_future_bookings(p_staff bigint, p_services bigint[] default null) returns jsonb
language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', b.id, 'starts_at', b.starts_at, 'service', b.service_name,
                                               'client', b.client_name, 'app', b.source = 'app') order by b.starts_at), '[]')
    from public.bookings b
   where b.staff_id = p_staff and b.source in ('app','manual') and b.starts_at > now()
     and (b.status = 'confirmed' or (b.status = 'hold' and b.hold_expires_at > now()))
     and (p_services is null or b.service_id = any(p_services))
$$;

-- ¿queda algún servicio activo del negocio sin ningún integrante activo?
create or replace function public.staff_service_orphan(pid bigint) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.services sv
                  where sv.provider_id = pid and sv.active
                    and not exists (select 1 from public.service_staff ss join public.provider_staff s on s.id = ss.staff_id and s.active
                                     where ss.service_id = sv.id))
$$;

-- ---------- Alta o edición de un integrante ----------
create or replace function public.staff_save(p_id bigint, p_name text, p_sort int default null, p_services bigint[] default null)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare pid bigint := public.my_provider(); nm text := public.staff_clean_name(p_name); s record; sid bigint;
        removed bigint[] := '{}'; svcs bigint[];
begin
  if pid is null then raise exception 'not_provider'; end if;
  if nm is null then raise exception 'bad_name'; end if;
  if p_id is null then
    if (select count(*) from public.provider_staff where provider_id = pid and active) >= 20 then raise exception 'too_many_staff'; end if;
    if exists (select 1 from public.provider_staff where provider_id = pid and active and lower(btrim(name)) = lower(nm)) then
      raise exception 'name_taken';
    end if;
    insert into public.provider_staff (provider_id, name, sort)
    values (pid, nm, coalesce(p_sort, (select coalesce(max(sort), 0) + 1 from public.provider_staff where provider_id = pid)))
    returning id into sid;
  else
    select * into s from public.provider_staff where id = p_id and provider_id = pid for update;
    if s.id is null then raise exception 'not_found'; end if;
    if s.active and exists (select 1 from public.provider_staff where provider_id = pid and active and id <> s.id
                                                            and lower(btrim(name)) = lower(nm)) then
      raise exception 'name_taken';
    end if;
    update public.provider_staff set name = nm, sort = coalesce(p_sort, sort) where id = s.id;
    sid := s.id;
  end if;
  if p_services is not null then
    svcs := array(select distinct x from unnest(p_services) x where x is not null);
    if exists (select 1 from unnest(svcs) x where not exists (select 1 from public.services sv where sv.id = x and sv.provider_id = pid)) then
      raise exception 'bad_service';
    end if;
    removed := array(select service_id from public.service_staff where staff_id = sid and service_id <> all(svcs));
    delete from public.service_staff where staff_id = sid and service_id <> all(svcs);
    insert into public.service_staff (service_id, staff_id, provider_id) select x, sid, pid from unnest(svcs) x on conflict do nothing;
    if public.staff_service_orphan(pid) then raise exception 'service_without_staff'; end if;
  end if;
  return jsonb_build_object('id', sid,
    'affected', case when cardinality(removed) > 0 then public.staff_future_bookings(sid, removed) else '[]'::jsonb end);
end $$;

-- ---------- Horario propio (o el del negocio), de una vez ----------
-- p_hours: [{dow 0-6, shift 1|2, opens "HH:MI", closes "HH:MI"}]. No cancela turnos: devuelve los futuros que quedan afuera.
create or replace function public.staff_hours_save(p_staff bigint, p_own boolean, p_hours jsonb default '[]') returns jsonb
language plpgsql security definer set search_path = public as $$
declare pid bigint := public.my_provider(); s record; tz text; out jsonb;
begin
  if pid is null then raise exception 'not_provider'; end if;
  select * into s from public.provider_staff where id = p_staff and provider_id = pid for update;
  if s.id is null then raise exception 'not_found'; end if;
  if coalesce(p_own, false) then
    if jsonb_typeof(coalesce(p_hours, '[]')) <> 'array' or jsonb_array_length(coalesce(p_hours, '[]')) > 14 then raise exception 'bad_hours'; end if;
    begin
      create temp table if not exists tt_staff_hours (dow smallint, shift smallint, opens time, closes time) on commit drop;
      delete from tt_staff_hours;
      insert into tt_staff_hours
      select (x->>'dow')::smallint, (x->>'shift')::smallint, (x->>'opens')::time, (x->>'closes')::time
        from jsonb_array_elements(coalesce(p_hours, '[]')) x;
    exception when others then raise exception 'bad_hours';
    end;
    if exists (select 1 from tt_staff_hours where dow is null or dow not between 0 and 6 or shift not in (1,2)
                                                or opens is null or closes is null or closes <= opens)
       or exists (select 1 from tt_staff_hours group by dow, shift having count(*) > 1)
       or exists (select 1 from tt_staff_hours a join tt_staff_hours b on a.dow = b.dow and a.shift < b.shift
                   where a.opens < b.closes and b.opens < a.closes) then
      raise exception 'bad_hours';
    end if;
    delete from public.staff_hours where staff_id = s.id;
    insert into public.staff_hours (staff_id, dow, shift, opens, closes) select s.id, dow, shift, opens, closes from tt_staff_hours;
  end if;
  update public.provider_staff set own_hours = coalesce(p_own, false) where id = s.id;
  -- turnos futuros que quedaron fuera del horario nuevo (no se cancelan: el dueño decide)
  tz := public.provider_tz(pid);
  select coalesce(jsonb_agg(jsonb_build_object('id', b.id, 'starts_at', b.starts_at, 'service', b.service_name,
                                               'client', b.client_name, 'app', b.source = 'app') order by b.starts_at), '[]')
    into out
    from public.bookings b
   where b.staff_id = s.id and b.source in ('app','manual') and b.starts_at > now()
     and (b.status = 'confirmed' or (b.status = 'hold' and b.hold_expires_at > now()))
     and not exists (select 1 from public.staff_hours_of(s.id, extract(dow from b.starts_at at time zone tz)::int) h
                      where (b.starts_at at time zone tz)::time >= h.opens and (b.ends_at at time zone tz)::time <= h.closes
                        and (b.ends_at at time zone tz)::date = (b.starts_at at time zone tz)::date);
  return jsonb_build_object('id', s.id, 'own_hours', coalesce(p_own, false), 'affected', out);
end $$;

-- ---------- «No atiendo» / baja, y volver a activar ----------
-- El integrante se traba primero (for update): una reserva a la vez (que lo lee for share en bookings_staff_guard)
-- espera o lo ve ya inactivo; sin bloqueo mutuo.
create or replace function public.staff_set_active(p_staff bigint, p_active boolean) returns jsonb
language plpgsql security definer set search_path = public as $$
declare pid bigint := public.my_provider(); s record; lst jsonb;
begin
  if pid is null then raise exception 'not_provider'; end if;
  select * into s from public.provider_staff where id = p_staff and provider_id = pid for update;
  if s.id is null then raise exception 'not_found'; end if;
  if not coalesce(p_active, false) and s.active then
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

-- ---------- Quién hace un servicio ----------
create or replace function public.service_staff_set(p_service bigint, p_staff bigint[]) returns jsonb
language plpgsql security definer set search_path = public as $$
declare pid bigint := public.my_provider(); sv record; ids bigint[]; removed bigint[]; out jsonb := '[]'; r bigint;
begin
  if pid is null then raise exception 'not_provider'; end if;
  select * into sv from public.services where id = p_service and provider_id = pid;
  if sv.id is null then raise exception 'not_found'; end if;
  ids := array(select distinct x from unnest(coalesce(p_staff, '{}')) x where x is not null);
  if exists (select 1 from unnest(ids) x where not exists (select 1 from public.provider_staff s where s.id = x and s.provider_id = pid)) then
    raise exception 'bad_staff';
  end if;
  removed := array(select staff_id from public.service_staff where service_id = sv.id and staff_id <> all(ids));
  delete from public.service_staff where service_id = sv.id and staff_id <> all(ids);
  insert into public.service_staff (service_id, staff_id, provider_id) select sv.id, x, pid from unnest(ids) x on conflict do nothing;
  if public.staff_service_orphan(pid) then raise exception 'service_without_staff'; end if;
  foreach r in array removed loop
    out := out || public.staff_future_bookings(r, array[sv.id]);
  end loop;
  return jsonb_build_object('service', sv.id, 'affected', out);
end $$;

-- ---------- Permisos ----------
revoke all on function public.staff_future_bookings(bigint, bigint[]), public.staff_service_orphan(bigint)
  from public, anon, authenticated;
revoke all on function public.staff_save(bigint, text, int, bigint[]), public.staff_hours_save(bigint, boolean, jsonb),
  public.staff_set_active(bigint, boolean), public.service_staff_set(bigint, bigint[]) from public, anon;
grant execute on function public.staff_save(bigint, text, int, bigint[]), public.staff_hours_save(bigint, boolean, jsonb),
  public.staff_set_active(bigint, boolean), public.service_staff_set(bigint, bigint[]) to authenticated;
