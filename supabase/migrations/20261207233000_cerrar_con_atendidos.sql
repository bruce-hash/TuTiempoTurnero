-- =====================================================================
-- TuTiempo · H39: cerrar todo el local un día con turnos ya atendidos (por ejemplo, cerrar hoy a la tarde) fallaba: el 🏖️
-- del local iba de la primera a la última hora y chocaba con los turnos 'done' en bookings_no_overlap_lane, y toda la
-- llamada se cancelaba. Ahora el 🏖️ del local cubre el día menos lo que sigue ocupado (lo atendido), en partes, como ya
-- hacía el de un integrante. bookings_block_reopen ya espera a que no quede ningún 🏖️ del local ese día.
-- block_days como en 20261207210000_vacaciones_dormidas.sql salvo ese insert. Idempotente; no borra datos.
-- =====================================================================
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
revoke all on function public.block_days(date, date, text, bigint) from public, anon;
grant execute on function public.block_days(date, date, text, bigint) to authenticated;
