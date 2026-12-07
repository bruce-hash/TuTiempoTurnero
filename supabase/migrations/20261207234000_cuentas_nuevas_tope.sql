-- =====================================================================
-- TuTiempo · D62 (S04): acaparar horarios con cuentas nuevas.
-- Un negocio no puede tener más de N reservas sin pagar abiertas a la vez (holds de la app que todavía no vencieron) hechas
-- por cuentas nuevas (creadas hace menos de M días). Con el tope lleno, la reserva de una cuenta nueva choca como un horario
-- ocupado (exclusion_violation): el núcleo de la reserva ya lo convierte en slot_taken («Ese horario se acaba de ocupar») o,
-- en una serie, saltea ese turno. Una serie cuenta como una sola reserva. N (3) y M (7 días) se cambian desde el admin
-- (app_settings; M = 0 apaga el tope). La retención sigue en 10 minutos. Las cuentas con más antigüedad no cambian.
-- Idempotente; no borra datos.
-- =====================================================================
alter table public.app_settings add column if not exists new_holds_max smallint not null default 3 check (new_holds_max between 1 and 50);
alter table public.app_settings add column if not exists new_account_days smallint not null default 7 check (new_account_days between 0 and 90);

create or replace function public.bookings_new_account_holds() returns trigger
language plpgsql security definer set search_path = public as $$
declare cfg record; n int;
begin
  if new.source <> 'app' or new.status <> 'hold' or new.client_id is null then return new; end if;
  select new_holds_max, new_account_days into cfg from public.app_settings where id;
  if cfg is null or cfg.new_account_days = 0 then return new; end if;
  -- solo las cuentas nuevas
  if not exists (select 1 from auth.users u where u.id = new.client_id
                  and u.created_at > now() - make_interval(days => cfg.new_account_days)) then
    return new;
  end if;
  -- de a una por negocio: dos cuentas nuevas reservando a la vez no pasan las dos el tope
  perform pg_advisory_xact_lock(hashtextextended('tt-new-holds-' || new.provider_id, 0));
  select count(distinct coalesce(b.series_id::text, b.id::text)) into n
    from public.bookings b join auth.users u on u.id = b.client_id
   where b.provider_id = new.provider_id and b.source = 'app' and b.status = 'hold' and b.hold_expires_at > now()
     and u.created_at > now() - make_interval(days => cfg.new_account_days)
     and (new.series_id is null or b.series_id is distinct from new.series_id);   -- la serie que se está armando, una vez
  if n >= cfg.new_holds_max then
    raise exception 'new_account_holds' using errcode = 'exclusion_violation';
  end if;
  return new;
end $$;
revoke all on function public.bookings_new_account_holds() from public, anon, authenticated;
drop trigger if exists bookings_new_account_holds on public.bookings;
create trigger bookings_new_account_holds before insert on public.bookings
  for each row execute function public.bookings_new_account_holds();

-- el admin cambia el tope y la antigüedad
create or replace function public.admin_set_new_holds(p_max int, p_days int) returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'forbidden'; end if;
  if p_max is null or p_max not between 1 and 50 or p_days is null or p_days not between 0 and 90 then raise exception 'bad_value'; end if;
  update public.app_settings set new_holds_max = p_max, new_account_days = p_days, updated_at = now() where id;
  return jsonb_build_object('max', p_max, 'days', p_days);
end $$;
revoke execute on function public.admin_set_new_holds(int, int) from public, anon, authenticated;
grant execute on function public.admin_set_new_holds(int, int) to authenticated;
