-- =====================================================================
-- TuTiempo · D65 (S11): nombre de un profesional aprobado.
-- - Se rechazan los nombres de negocio que contengan «tutiempo», «mercado pago» o «soporte», sin importar mayúsculas,
--   tildes, espacios ni signos («Soporte TuTiempo», «MercadoPago», «Tu-Tiempo»). La lista vive en la base
--   (blocked_name_words) y vale al dar de alta y al cambiar el nombre (name_not_allowed). Un nombre viejo que ya la
--   tuviera no se toca mientras no cambie.
-- - Cada cambio de nombre de un profesional aprobado (activo o suspendido) queda en provider_name_changes y le llega al
--   admin en «Para revisar» (admin_name_changes).
-- Idempotente; no borra datos.
-- =====================================================================
create table if not exists public.blocked_name_words (
  word text primary key check (word ~ '^[a-z0-9]{3,40}$')   -- ya normalizada: minúsculas, sin tildes, sin espacios ni signos
);
alter table public.blocked_name_words enable row level security;
revoke all on public.blocked_name_words from public, anon, authenticated;
grant select on public.blocked_name_words to service_role;
insert into public.blocked_name_words (word) values ('tutiempo'), ('mercadopago'), ('soporte') on conflict (word) do nothing;

create or replace function public.name_key(p text) returns text
language sql immutable set search_path = public, extensions as $$
  select regexp_replace(lower(extensions.unaccent(coalesce(p, ''))), '[^a-z0-9]', '', 'g')
$$;
revoke all on function public.name_key(text) from public, anon, authenticated;

create or replace function public.name_blocked(p text) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.blocked_name_words w where position(w.word in public.name_key(p)) > 0)
$$;
revoke all on function public.name_blocked(text) from public, anon, authenticated;

create table if not exists public.provider_name_changes (
  id          bigint generated always as identity primary key,
  provider_id bigint not null references public.providers(id) on delete cascade,
  old_name    text not null check (char_length(old_name) <= 200),
  new_name    text not null check (char_length(new_name) <= 200),
  created_at  timestamptz not null default now()
);
create index if not exists provider_name_changes_at on public.provider_name_changes (created_at desc);
alter table public.provider_name_changes enable row level security;
revoke all on public.provider_name_changes from public, anon, authenticated;
grant select, insert on public.provider_name_changes to service_role;

create or replace function public.providers_name_guard() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if tg_op = 'UPDATE' and new.name is not distinct from old.name then return new; end if;
  if public.name_blocked(new.name) then raise exception 'name_not_allowed'; end if;
  if tg_op = 'UPDATE' and old.status in ('active','suspended') then
    insert into public.provider_name_changes (provider_id, old_name, new_name) values (new.id, left(old.name, 200), left(new.name, 200));
  end if;
  return new;
end $$;
revoke all on function public.providers_name_guard() from public, anon, authenticated;
drop trigger if exists providers_name_guard on public.providers;
create trigger providers_name_guard before insert or update of name on public.providers
  for each row execute function public.providers_name_guard();

-- «Para revisar»: los cambios de nombre de los últimos 30 días (el admin los da por vistos con admin_alert_mark, 'name:<id>')
create or replace function public.admin_name_changes() returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'forbidden'; end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', c.id, 'provider_id', c.provider_id, 'old_name', c.old_name, 'new_name', c.new_name,
                                                       'created_at', c.created_at, 'current_name', p.name, 'status', p.status) order by c.created_at desc)
                     from public.provider_name_changes c join public.providers p on p.id = c.provider_id
                    where c.created_at > now() - interval '30 days' and p.status <> 'deleted'), '[]'::jsonb);
end $$;
revoke execute on function public.admin_name_changes() from public, anon, authenticated;
grant execute on function public.admin_name_changes() to authenticated;
