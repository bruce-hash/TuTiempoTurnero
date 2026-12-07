-- =====================================================================
-- TuTiempo · R-D1 (D69): la limpieza de llaves de cuentas viejas no borra una llave con cobros todavía abiertos.
-- La purga ya respetaba los holds en estado 'hold', pero tt-expire-holds los vence cada minuto, y mp-reconcile sigue
-- preguntando por un cobro (mp_checkouts sin cerrar) hasta 3 días: sin la llave, un pago aprobado de ese cobro no se
-- podría consultar ni registrar. Ahora tampoco se purga una cuenta con un cobro abierto hecho con ella, ni, si el cobro
-- no dice la cuenta (cobros viejos), una cuenta del mismo negocio con un cobro abierto.
-- Mismo cuerpo que 20261023215124_cobros.sql más esa condición. Idempotente; no borra datos.
-- =====================================================================
create or replace function public.purge_mp_accounts() returns int
language plpgsql security definer set search_path = public as $$
declare n int;
begin
  update public.mp_accounts a set status = 'refunds_only', disconnected_at = now()
    from public.providers p where p.id = a.provider_id and p.status = 'deleted' and a.status = 'active';
  with gone as (
    update public.mp_accounts a set status = 'purged', access_token = null, refresh_token = null, purged_at = now()
    where a.status = 'refunds_only'
      and not exists (select 1 from public.bookings b where b.provider_id = a.provider_id and b.status = 'hold'
                      and b.mp_preference_id is not null and b.hold_expires_at > now() - interval '1 hour')
      -- R-D1: un cobro que mp-reconcile todavía consulta (hasta 3 días) necesita la llave que lo cobró
      and not exists (select 1 from public.mp_checkouts c where c.closed_at is null
                      and (c.mp_account_id = a.id or (c.mp_account_id is null and c.provider_id = a.provider_id)))
      and not exists (select 1 from public.bookings b join public.payments p on p.id = b.payment_id
                      where p.mp_account_id = a.id and b.status = 'confirmed' and b.starts_at > now() and b.paid_mp > 0)
      and not exists (select 1 from public.refunds r where r.mp_account_id = a.id and r.status in ('pending','failed'))
      and not exists (select 1 from public.payments p where p.mp_account_id = a.id and p.created_at > now() - interval '180 days')
      -- turnos de antes del Bloque 1 (sin payments): los cobró la llave copiada de provider_secrets
      and not (a.legacy and exists (select 1 from public.bookings b where b.provider_id = a.provider_id and b.payment_id is null
                      and b.mp_payment_id is not null and (b.created_at > now() - interval '180 days' or b.refund_pending > 0
                           or (b.status = 'confirmed' and b.starts_at > now()))))
    returning 1)
  select count(*)::int into n from gone;
  return n;
end $$;
revoke execute on function public.purge_mp_accounts() from public, anon, authenticated;
grant execute on function public.purge_mp_accounts() to service_role;
