-- F1 · Empleados (D68 (15)): al borrarse el negocio se borran los nombres de su equipo.
--   · provider_teardown (como en 20261112120000_borrar_profesional.sql): además, cada integrante pasa a «Profesional» y
--     queda inactivo (el nombre no puede quedar vacío; el índice de nombres repetidos es solo de los activos);
--   · my_bookings (como en 20261207160000_empleados_turnero.sql): de un negocio borrado no devuelve staff_name.
-- Los avisos que ya le llegaron al cliente («ahora es con …») quedan como se mandaron.

create or replace function public.provider_teardown(pid bigint) returns jsonb
language plpgsql security definer set search_path = public as $$
declare r record; n int := 0;
begin
  if pid is null or not public.owns_provider(pid) then raise exception 'not_found'; end if;
  for r in select id from public.bookings where provider_id = pid and status in ('confirmed','hold') and source = 'app' and starts_at > now() loop
    perform public.cancel_by_provider(r.id); n := n + 1;
  end loop;
  update public.providers set status = 'deleted', owner_id = null, updated_at = now() where id = pid;
  delete from public.bookings where provider_id = pid and source in ('manual','block') and starts_at > now();
  delete from public.provider_clients where provider_id = pid;
  delete from public.walkins where provider_id = pid;
  delete from public.expenses where provider_id = pid;
  delete from public.cash_closings where provider_id = pid;
  delete from public.products where provider_id = pid;
  -- la llave se borra sola (purge_mp_accounts) cuando ya no hace falta para devoluciones ni consultas
  update public.mp_accounts set status = 'refunds_only', disconnected_at = now() where provider_id = pid and status = 'active';
  update public.provider_private set phone = null, dni_number = null, dni_paths = '{}', mp_user_id = null, mp_connected = false where provider_id = pid;
  -- F1 (D68 (15)): los nombres del equipo
  update public.provider_staff set name = 'Profesional', active = false, removed_at = coalesce(removed_at, now()) where provider_id = pid;
  return jsonb_build_object('status','deleted','cancelled', n);
end $$;

-- ---------- Mis turnos: sin el nombre del integrante de un negocio borrado ----------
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
           b.staff_id, case when p.status <> 'deleted' then ps.name end as staff_name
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
