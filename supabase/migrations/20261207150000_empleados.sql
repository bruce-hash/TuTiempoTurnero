-- F1 · Empleados (D50, D55, D56, D68), parte 1 de 3: tablas, columnas, datos y la no superposición por integrante.
-- Análisis: docs/analisis/funcionalidad-empleados.md §5. Nada cambia para un negocio de una persona:
--   · cada negocio tiene un TITULAR (provider_staff.is_default), también los borrados (sus turnos pasados quedan);
--   · todos los servicios van al titular y todos los turnos de la app y a mano pasan a su carril;
--   · los bloqueos de todo el local quedan con staff_id null y siguen frenando a todos;
--   · bookings_no_overlap (un carril por negocio) pasa a bookings_no_overlap_lane (un carril por integrante más el del
--     local), en la misma transacción: el error sigue siendo exclusion_violation (book_slot y confirm_payment_core no cambian);
--   · bookings.charge_account_id (D50): la cuenta de Mercado Pago que tiene que cobrar ese turno; null = la principal.
--     La escribe solo la reserva (parte 3); todos los turnos existentes quedan en null.
-- El turnero, el panel y la reserva con integrante van en las partes 2 y 3.
-- Idempotente (TODO_EN_UNO.sql dos veces, §5.0): tablas, columnas e índices con if not exists; constraints con guarda.

-- ---------- Tablas ----------
create table if not exists public.provider_staff (
  id          bigint generated always as identity primary key,
  provider_id bigint not null references public.providers(id) on delete cascade,
  name        text   not null check (char_length(btrim(name)) between 1 and 40),
  is_default  boolean not null default false,          -- el titular (la dueña o el dueño)
  active      boolean not null default true,           -- false: «no atiendo» o dado de baja
  own_hours   boolean not null default false,          -- false: usa provider_hours
  sort        smallint not null default 0,
  user_id     uuid null references auth.users(id) on delete set null,   -- D68 (2): previsto para las cuentas de los integrantes; null en F1
  created_at  timestamptz not null default now(),
  removed_at  timestamptz null,
  unique (id, provider_id)                             -- para las claves foráneas compuestas (mismo negocio)
);
create unique index if not exists provider_staff_default on public.provider_staff (provider_id) where is_default;
create unique index if not exists provider_staff_name on public.provider_staff (provider_id, lower(btrim(name))) where active;
create unique index if not exists provider_staff_user on public.provider_staff (user_id) where user_id is not null;
create index if not exists provider_staff_provider on public.provider_staff (provider_id, active, sort);

create unique index if not exists services_id_provider on public.services (id, provider_id);
create table if not exists public.service_staff (
  service_id  bigint not null,
  staff_id    bigint not null,
  provider_id bigint not null references public.providers(id) on delete cascade,
  primary key (service_id, staff_id),
  foreign key (service_id, provider_id) references public.services(id, provider_id) on delete cascade,
  foreign key (staff_id, provider_id) references public.provider_staff(id, provider_id) on delete cascade
);
create index if not exists service_staff_staff on public.service_staff (staff_id);

-- horario propio: solo cuenta si own_hours (con own_hours, un día sin filas es un día que no trabaja)
create table if not exists public.staff_hours (
  staff_id bigint   not null references public.provider_staff(id) on delete cascade,
  dow      smallint not null check (dow between 0 and 6),
  shift    smallint not null check (shift in (1,2)),
  opens    time not null,
  closes   time not null,
  check (closes > opens),
  primary key (staff_id, dow, shift)
);

-- quién cambió el integrante de un turno
create table if not exists public.booking_staff_log (
  id         bigint generated always as identity primary key,
  booking_id bigint not null references public.bookings(id) on delete cascade,
  from_staff bigint references public.provider_staff(id),
  to_staff   bigint not null references public.provider_staff(id),
  by_user    uuid references auth.users(id) on delete set null,
  at         timestamptz not null default now()
);
create index if not exists booking_staff_log_booking on public.booking_staff_log (booking_id, at);

-- ---------- Columnas ----------
alter table public.bookings add column if not exists staff_id bigint;
alter table public.bookings add column if not exists charge_account_id bigint;
alter table public.slot_offers add column if not exists staff_id bigint;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'bookings_staff_fk') then
    alter table public.bookings add constraint bookings_staff_fk
      foreign key (staff_id, provider_id) references public.provider_staff(id, provider_id);
  end if;
  if not exists (select 1 from pg_constraint where conname = 'bookings_charge_account_fk') then
    alter table public.bookings add constraint bookings_charge_account_fk
      foreign key (charge_account_id) references public.mp_accounts(id);
  end if;
  if not exists (select 1 from pg_constraint where conname = 'slot_offers_staff_fk') then
    alter table public.slot_offers add constraint slot_offers_staff_fk
      foreign key (staff_id, provider_id) references public.provider_staff(id, provider_id) on delete cascade;
  end if;
end $$;
create index if not exists bookings_staff_time on public.bookings (staff_id, starts_at) where staff_id is not null;
create index if not exists bookings_charge_account_hold on public.bookings (charge_account_id) where status = 'hold';

-- ---------- Datos existentes (en este orden, §5.3) ----------
-- 1. titular de todos los negocios, también los borrados (inactivo)
insert into public.provider_staff (provider_id, name, is_default, active)
select p.id, coalesce(nullif(left(btrim(p.name), 40), ''), 'Titular'), true, p.status <> 'deleted'
  from public.providers p
 where not exists (select 1 from public.provider_staff s where s.provider_id = p.id and s.is_default);
-- 2. todos los servicios al titular
insert into public.service_staff (service_id, staff_id, provider_id)
select sv.id, s.id, sv.provider_id
  from public.services sv join public.provider_staff s on s.provider_id = sv.provider_id and s.is_default
on conflict do nothing;
-- 3. los turnos de la app y a mano, al carril del titular (ningún trigger de bookings corre con update of staff_id:
--    no salen avisos ni cambia la caja). Los bloqueos quedan de todo el local (staff_id null).
update public.bookings b set staff_id = s.id
  from public.provider_staff s
 where s.provider_id = b.provider_id and s.is_default and b.source in ('app','manual') and b.staff_id is null;

-- ---------- Altas automáticas ----------
-- negocio nuevo → su titular (así no se redefine register_provider)
create or replace function public.providers_default_staff() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  insert into public.provider_staff (provider_id, name, is_default, active)
  values (new.id, coalesce(nullif(left(btrim(new.name), 40), ''), 'Titular'), true, true)
  on conflict do nothing;
  return null;
end $$;
revoke all on function public.providers_default_staff() from public, anon, authenticated;
drop trigger if exists providers_default_staff on public.providers;
create trigger providers_default_staff after insert on public.providers
  for each row execute function public.providers_default_staff();

-- servicio nuevo → a todos los integrantes activos (D68 (10)); con uno solo, lo de hoy
create or replace function public.services_default_staff() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  insert into public.service_staff (service_id, staff_id, provider_id)
  select new.id, s.id, new.provider_id from public.provider_staff s where s.provider_id = new.provider_id and s.active
  on conflict do nothing;
  return null;
end $$;
revoke all on function public.services_default_staff() from public, anon, authenticated;
drop trigger if exists services_default_staff on public.services;
create trigger services_default_staff after insert on public.services
  for each row execute function public.services_default_staff();

-- ---------- No superposición por integrante (§5.4), en la misma transacción ----------
alter table public.bookings drop constraint if exists bookings_no_overlap;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'bookings_no_overlap_lane') then
    -- un carril por integrante; un bloqueo del local (staff_id null) es un rango sin límites que se pisa con todos
    alter table public.bookings add constraint bookings_no_overlap_lane exclude using gist (
      provider_id with =,
      (case when staff_id is null then '(,)'::int8range else int8range(staff_id, staff_id, '[]') end) with &&,
      during with &&)
    where (status in ('hold','confirmed','done'));
  end if;
  if not exists (select 1 from pg_constraint where conname = 'bookings_staff_required') then
    alter table public.bookings add constraint bookings_staff_required check (source = 'block' or staff_id is not null);
  end if;
end $$;

-- Completa y valida el integrante de un turno (después de los datos, así el paso 3 no lo dispara):
--   1. un turno de la app o a mano sin integrante va al único integrante activo; con más de uno, 'staff_required'
--      (una app vieja sigue agendando en un negocio de una persona; D68 (14): con «no atiendo», nunca a la dueña);
--   2. un compromiso nuevo con un integrante inactivo da 'staff_unavailable' como exclusion_violation: la reserva lo
--      muestra como slot_taken y un pago tardío se devuelve (confirm_payment_core no cambia). «Deshacer asistió»
--      (done → confirmed) no es un compromiso nuevo y no se frena.
create or replace function public.bookings_staff_guard() returns trigger
language plpgsql security definer set search_path = public as $$
declare n int; v_active boolean;
begin
  if new.source not in ('app','manual') then return new; end if;
  if new.staff_id is null then
    select count(*), min(id) into n, new.staff_id from public.provider_staff where provider_id = new.provider_id and active;
    if n > 1 then raise exception 'staff_required'; end if;
    if n = 0 then   -- sin nadie activo (negocio borrado): el titular, y lo que sigue decide
      select id into new.staff_id from public.provider_staff where provider_id = new.provider_id and is_default;
    end if;
  end if;
  if new.status in ('hold','confirmed') and (
       tg_op = 'INSERT'
       or (old.status in ('hold','expired') and new.status = 'confirmed')
       or new.staff_id is distinct from old.staff_id) then
    select active into v_active from public.provider_staff where id = new.staff_id for share;
    if not coalesce(v_active, false) then
      raise exception 'staff_unavailable' using errcode = 'exclusion_violation';
    end if;
  end if;
  return new;
end $$;
revoke all on function public.bookings_staff_guard() from public, anon, authenticated;
drop trigger if exists bookings_staff_guard on public.bookings;
create trigger bookings_staff_guard before insert or update of status, staff_id on public.bookings
  for each row execute function public.bookings_staff_guard();

-- ---------- RLS y grants (H32): se lee el negocio propio (o el admin); se escribe solo por funciones ----------
alter table public.provider_staff enable row level security;
alter table public.service_staff enable row level security;
alter table public.staff_hours enable row level security;
alter table public.booking_staff_log enable row level security;
revoke all on public.provider_staff, public.service_staff, public.staff_hours, public.booking_staff_log from public, anon, authenticated;
grant select (id, provider_id, name, is_default, active, own_hours, sort) on public.provider_staff to authenticated;   -- user_id, no
grant select on public.service_staff, public.booking_staff_log to authenticated;
grant select on public.provider_staff, public.service_staff, public.staff_hours, public.booking_staff_log to service_role;
grant select on public.staff_hours to authenticated;
drop policy if exists provider_staff_read on public.provider_staff;
create policy provider_staff_read on public.provider_staff for select to authenticated
  using (provider_id = (select public.my_provider()) or (select public.is_admin()));
drop policy if exists service_staff_read on public.service_staff;
create policy service_staff_read on public.service_staff for select to authenticated
  using (provider_id = (select public.my_provider()) or (select public.is_admin()));
drop policy if exists staff_hours_read on public.staff_hours;
create policy staff_hours_read on public.staff_hours for select to authenticated
  using (exists (select 1 from public.provider_staff s where s.id = staff_id
                  and (s.provider_id = (select public.my_provider()) or (select public.is_admin()))));
drop policy if exists booking_staff_log_read on public.booking_staff_log;
create policy booking_staff_log_read on public.booking_staff_log for select to authenticated
  using (exists (select 1 from public.bookings b where b.id = booking_id
                  and (b.provider_id = (select public.my_provider()) or (select public.is_admin()))));
-- turno a mano con integrante (D68 (14)); charge_account_id no: la escribe solo la reserva
grant insert (staff_id) on public.bookings to authenticated;
