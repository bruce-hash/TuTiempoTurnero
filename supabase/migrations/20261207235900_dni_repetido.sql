-- =====================================================================
-- TuTiempo · D63 (S06): DNI repetido.
-- - Solo bloquea el DNI de un profesional aprobado (activo o suspendido): el de un alta pendiente ya no le impide
--   registrarse al dueño real. Aprobar a un profesional con el DNI de otro aprobado da dni_taken.
-- - Hasta 3 intentos por cuenta en 24 h de cargar un DNI que tiene otro profesional aprobado (dni_attempts); después,
--   dni_too_many. save_my_dni devuelve {error: 'dni_taken'} en vez de cortar (si cortara, el intento no quedaría
--   guardado); la app lo muestra igual que antes.
-- - El admin ve los DNI repetidos entre altas (admin_dni_dups): «este DNI ya está en otra alta pendiente».
-- Idempotente; no borra datos.
-- =====================================================================
create table if not exists public.dni_attempts (
  id         bigint generated always as identity primary key,
  user_id    uuid not null references auth.users(id) on delete cascade,
  created_at timestamptz not null default now()
);
create index if not exists dni_attempts_user on public.dni_attempts (user_id, created_at desc);
alter table public.dni_attempts enable row level security;
revoke all on public.dni_attempts from public, anon, authenticated;
grant select, insert, delete on public.dni_attempts to service_role;

create or replace function public.dni_attempts_today(p_uid uuid) returns int
language sql stable security definer set search_path = public as $$
  select count(*)::int from public.dni_attempts where user_id = p_uid and created_at > now() - interval '24 hours'
$$;
-- otro profesional APROBADO (activo o suspendido) ya tiene ese DNI
create or replace function public.dni_taken_by_other(p_dni text, p_pid bigint) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.provider_private pp join public.providers p on p.id = pp.provider_id
                  where pp.dni_number = p_dni and pp.provider_id <> coalesce(p_pid, 0) and p.status in ('active','suspended'))
$$;
revoke all on function public.dni_attempts_today(uuid), public.dni_taken_by_other(text, bigint) from public, anon, authenticated;

-- el número no se repite entre aprobados (los pendientes pueden tener el mismo; se resuelve al aprobar)
create or replace function public.provider_private_dni_unique() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.dni_number is not null and (tg_op = 'INSERT' or new.dni_number is distinct from old.dni_number) then
    perform pg_advisory_xact_lock(hashtext('tt-dni:' || new.dni_number));
    if public.dni_taken_by_other(new.dni_number, new.provider_id) then
      raise exception 'dni_taken' using errcode = 'unique_violation';
    end if;
  end if;
  return new;
end $$;

-- al aprobar (pasar a activo o suspendido): nadie más aprobado con ese DNI
create or replace function public.providers_dni_on_approve() returns trigger
language plpgsql security definer set search_path = public as $$
declare dn text;
begin
  if new.status in ('active','suspended') and old.status not in ('active','suspended') then
    select dni_number into dn from public.provider_private where provider_id = new.id;
    if dn is not null then
      perform pg_advisory_xact_lock(hashtext('tt-dni:' || dn));
      if public.dni_taken_by_other(dn, new.id) then raise exception 'dni_taken'; end if;
    end if;
  end if;
  return new;
end $$;
revoke all on function public.providers_dni_on_approve() from public, anon, authenticated;
drop trigger if exists providers_dni_on_approve on public.providers;
create trigger providers_dni_on_approve before update of status on public.providers
  for each row execute function public.providers_dni_on_approve();

-- ---------- El dueño carga su número ----------
-- save_my_dni (la app desde D63) devuelve {ok} o {error: 'dni_taken'}: si cortara con un error, el intento no quedaría
-- guardado. set_my_dni (la app vieja, en caché) hace lo mismo sin devolver nada: con un DNI ajeno no guarda el número
-- (la app vieja lo ve sin cargar al volver a leer el estado) y el intento cuenta igual.
create or replace function public.save_my_dni(p_dni text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare uid uuid := auth.uid(); pid bigint := public.my_provider(); verified boolean;
begin
  if pid is null then raise exception 'not_provider'; end if;
  select dni_verified into verified from public.providers where id = pid;
  if verified then raise exception 'dni_locked'; end if;   -- ya verificado: lo cambia solo TuTiempo
  if coalesce(p_dni, '') !~ '^[0-9]{7,8}$' then raise exception 'bad_dni'; end if;
  if public.dni_attempts_today(uid) >= 3 then raise exception 'dni_too_many'; end if;
  perform pg_advisory_xact_lock(hashtext('tt-dni:' || p_dni));
  if public.dni_taken_by_other(p_dni, pid) then
    insert into public.dni_attempts (user_id) values (uid);
    return jsonb_build_object('error', 'dni_taken');
  end if;
  update public.provider_private set dni_number = p_dni where provider_id = pid;
  return jsonb_build_object('ok', true);
end $$;
revoke execute on function public.save_my_dni(text) from public, anon;
grant execute on function public.save_my_dni(text) to authenticated;

create or replace function public.set_my_dni(p_dni text) returns void
language plpgsql security definer set search_path = public as $$
begin
  perform public.save_my_dni(p_dni);
end $$;
revoke execute on function public.set_my_dni(text) from public, anon;
grant execute on function public.set_my_dni(text) to authenticated;

-- ---------- Alta (como en 20261101180000_turnos_duracion.sql, con el DNI de D63) ----------
create or replace function public.register_provider(p_name text, p_address text, p_categories text[], p_phone text,
                                                    p_dni text, p_instagram text default null, p_city text default 'olavarria')
returns bigint
language plpgsql security definer set search_path = public as $$
declare uid uuid := auth.uid(); pid bigint; cid smallint; base text; sl text; n int := 0; c text; d int;
begin
  if uid is null then raise exception 'login_required'; end if;
  if exists (select 1 from public.providers where owner_id = uid) then raise exception 'already_registered'; end if;
  if p_categories is null or array_length(p_categories,1) is null then raise exception 'category_required'; end if;
  if array_length(p_categories,1) > 6 then raise exception 'too_many_categories'; end if;
  if p_dni is not null and p_dni !~ '^[0-9]{7,8}$' then raise exception 'bad_dni'; end if;
  -- D63: el DNI que ya tiene un profesional aprobado no se guarda (cuenta como intento; con 3 por día, dni_too_many).
  -- El alta sigue sin DNI y lo carga después (set_my_dni): así el alta no dice qué DNI están registrados.
  if p_dni is not null then
    if public.dni_attempts_today(uid) >= 3 then raise exception 'dni_too_many'; end if;
    if public.dni_taken_by_other(p_dni, null) then
      insert into public.dni_attempts (user_id) values (uid);
      p_dni := null;
    end if;
  end if;
  select id into cid from public.cities where slug = p_city;
  if cid is null then raise exception 'bad_city'; end if;
  base := trim(both '-' from regexp_replace(lower(extensions.unaccent(p_name)), '[^a-z0-9]+', '-', 'g'));
  if char_length(base) < 3 then base := 'prestador'; end if;
  base := left(base, 50); sl := base;
  -- Bloque B: las palabras reservadas se tratan como un slug ocupado (llevan sufijo: panel → panel-1)
  while exists (select 1 from public.providers where slug = sl) or public.is_reserved_slug(sl) loop
    n := n + 1; sl := base || '-' || n;
  end loop;
  insert into public.providers (owner_id, slug, name, address, city_id, instagram, hue, status)
  values (uid, sl, left(p_name, 80), left(p_address, 160), cid, left(p_instagram, 60), (abs(hashtext(sl)) % 360), 'pending')
  returning id into pid;
  begin
    insert into public.provider_private (provider_id, phone, dni_number) values (pid, left(p_phone, 40), p_dni);
  exception when unique_violation then
    raise exception 'dni_taken';
  end;
  insert into public.provider_settings (provider_id) values (pid);
  foreach c in array p_categories loop
    insert into public.provider_categories (provider_id, category_id) values (pid, c) on conflict do nothing;
  end loop;
  for d in 1 .. 5 loop
    insert into public.provider_hours values (pid, d, 1, '09:00', '12:00'), (pid, d, 2, '15:00', '21:00');
  end loop;
  insert into public.provider_hours values (pid, 6, 1, '09:00', '13:00');
  insert into public.message_templates (provider_id, key, enabled, body) values
   (pid,'conf',true,'¡Hola {nombre}! Tu turno en {barberia} quedó para el {dia} a las {hora}. Te esperamos en {direccion}.'),
   (pid,'r24',true,'{nombre}, te recordamos tu turno mañana a las {hora} en {barberia}. Te esperamos en {direccion}.'),
   (pid,'r2',true,'¡Nos vemos a las {hora}! Si te demorás, avisá con un toque: {link}'),
   (pid,'rev',true,'¡Gracias por venir, {nombre}! ¿Nos dejás tu opinión? {link}'),
   (pid,'back',true,'{nombre}, ya te toca tu próximo turno. ¿Te reservo? Elegí tu horario: {link}'),
   (pid,'bday',false,'¡Feliz cumpleaños, {nombre}! Este mes tenés 15% off. Reservá: {link}');
  return pid;
end $$;


-- ---------- Admin: DNI repetidos entre altas no eliminadas ----------
create or replace function public.admin_dni_dups() returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'forbidden'; end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', a.provider_id, 'others', d.others))
    from public.provider_private a join public.providers pa on pa.id = a.provider_id and pa.status <> 'deleted'
    cross join lateral (select jsonb_agg(jsonb_build_object('id', p.id, 'name', p.name, 'status', p.status) order by p.id) as others
                          from public.provider_private b join public.providers p on p.id = b.provider_id
                         where b.dni_number = a.dni_number and b.provider_id <> a.provider_id and p.status <> 'deleted') d
   where a.dni_number is not null and d.others is not null), '[]'::jsonb);
end $$;
revoke execute on function public.admin_dni_dups() from public, anon, authenticated;
grant execute on function public.admin_dni_dups() to authenticated;
