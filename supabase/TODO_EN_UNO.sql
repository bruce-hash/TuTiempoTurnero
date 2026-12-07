-- TuTiempo · esquema completo en un solo archivo (pegar en Supabase → SQL Editor → Run)

-- ===================== 20261001000001_schema.sql =====================
-- =====================================================================
-- TuTiempo · 0001 · Esquema
-- Turnos online multirrubro. Pensado para escalar: todo lo que se lista
-- tiene índice, la disponibilidad se calcula en el servidor y las reservas
-- no pueden superponerse (restricción EXCLUDE a nivel base de datos).
-- Ejecutar en orden: 0001, 0002, 0003, 0004 (y 0005 storage).
-- =====================================================================
set search_path = public, extensions;
create extension if not exists btree_gist with schema extensions;
create extension if not exists pg_trgm   with schema extensions;
create extension if not exists unaccent  with schema extensions;

-- ---------- Catálogos ----------
create table if not exists public.cities (
  id        smallint generated always as identity primary key,
  slug      text not null unique,
  name      text not null,
  tz        text not null default 'America/Argentina/Buenos_Aires'
);

create table if not exists public.categories (
  id        text primary key check (id ~ '^[a-z]{1,12}$'),   -- b, p, m, l, u, d …
  slug      text not null unique,
  name      text not null,
  sort      smallint not null default 0,
  active    boolean not null default true
);

-- ---------- Personas ----------
create table if not exists public.profiles (
  id         uuid primary key references auth.users(id) on delete cascade,
  full_name  text check (char_length(full_name) <= 120),
  phone      text check (char_length(phone) <= 40),
  created_at timestamptz not null default now()
);

create table if not exists public.app_admins (
  user_id uuid primary key references auth.users(id) on delete cascade
);

-- ---------- Prestadores ----------
create table if not exists public.providers (
  id            bigint generated always as identity primary key,
  owner_id      uuid unique references auth.users(id) on delete set null,
  slug          text not null unique check (slug ~ '^[a-z0-9-]{3,60}$'),
  name          text not null check (char_length(name) between 2 and 80),
  bio           text check (char_length(bio) <= 600),
  address       text check (char_length(address) <= 160),
  city_id       smallint not null references public.cities(id),
  lat           double precision,
  lng           double precision,
  instagram     text check (char_length(instagram) <= 60),
  hue           smallint not null default 220 check (hue between 0 and 359),
  status        text not null default 'pending' check (status in ('pending','active','suspended','deleted')),
  dni_verified  boolean not null default false,
  rating_avg    numeric(3,2) not null default 0,
  rating_count  integer not null default 0,
  followers     integer not null default 0,
  shuffle_key   double precision not null default random(),   -- orden rotativo justo, se re-sortea cada noche
  search        tsvector,
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now()
);
create index if not exists providers_search_idx on public.providers using gin (search);
create index if not exists providers_name_trgm  on public.providers using gin (name gin_trgm_ops);
create index if not exists providers_name_knn   on public.providers using gist (name gist_trgm_ops);
create index if not exists providers_city_status on public.providers (city_id, status);

-- Datos privados del prestador: nunca se exponen al público.
create table if not exists public.provider_private (
  provider_id   bigint primary key references public.providers(id) on delete cascade,
  phone         text check (char_length(phone) <= 40),
  dni_number    text check (dni_number ~ '^[0-9]{7,8}$'),
  dni_paths     text[] not null default '{}',
  mp_user_id    text,
  mp_connected  boolean not null default false,
  monthly_goal  integer not null default 0 check (monthly_goal between 0 and 1000000000)
);
-- Tokens de Mercado Pago: solo los lee service_role (Edge Functions).
create table if not exists public.provider_secrets (
  provider_id      bigint primary key references public.providers(id) on delete cascade,
  mp_access_token  text,
  mp_refresh_token text,
  mp_expires_at    timestamptz
);

-- Rubros de cada prestador (una misma persona puede estar en varios).
-- city_id, active y shuffle_key se copian aquí (trigger) para listar por rubro con un índice.
create table if not exists public.provider_categories (
  provider_id  bigint not null references public.providers(id) on delete cascade,
  category_id  text   not null references public.categories(id),
  is_primary   boolean not null default false,
  city_id      smallint not null,
  active       boolean not null default false,
  shuffle_key  double precision not null default 0,
  primary key (provider_id, category_id)
);
create index if not exists pc_listing on public.provider_categories (category_id, city_id, shuffle_key, provider_id) where active;
create index if not exists pc_listing_all on public.provider_categories (city_id, shuffle_key, provider_id) where active and is_primary;

create table if not exists public.services (
  id           bigint generated always as identity primary key,
  provider_id  bigint not null references public.providers(id) on delete cascade,
  category_id  text not null references public.categories(id),
  name         text not null check (char_length(name) between 2 and 80),
  duration_min smallint not null check (duration_min between 5 and 480),
  price        integer not null check (price between 0 and 100000000),
  active       boolean not null default true,
  sort         smallint not null default 0,
  repeat_days  smallint not null default 0 check (repeat_days between 0 and 365),   -- retoque recomendado
  prep_note    text check (char_length(prep_note) <= 300)                          -- indicaciones antes del turno
);
-- Adicionales de cada servicio (retiro de esmaltado, zonas extra, aromaterapia…): suman precio y minutos.
create table if not exists public.service_addons (
  id           bigint generated always as identity primary key,
  service_id   bigint not null references public.services(id) on delete cascade,
  provider_id  bigint not null references public.providers(id) on delete cascade,
  name         text not null check (char_length(name) between 2 and 60),
  price        integer not null default 0 check (price between 0 and 10000000),
  duration_min smallint not null default 0 check (duration_min between 0 and 240),
  active       boolean not null default true,
  sort         smallint not null default 0
);
create index if not exists addons_service on public.service_addons (service_id) where active;
create index if not exists services_provider on public.services (provider_id) where active;
create index if not exists services_min_price on public.services (provider_id, price) where active;

-- ---------- Agenda ----------
create table if not exists public.provider_settings (
  provider_id     bigint primary key references public.providers(id) on delete cascade,
  online          boolean not null default false,
  step_min        smallint not null default 30 check (step_min in (10,15,20,30,45,60)),
  ahead_days      smallint not null default 31 check (ahead_days between 1 and 90),
  notice_min      smallint not null default 60 check (notice_min between 0 and 2880),
  pay_mode        text not null default 'deposit' check (pay_mode in ('deposit','full')),
  deposit_pct     smallint not null default 50 check (deposit_pct between 10 and 100),
  strict_no_show  boolean not null default true,
  happy_on        boolean not null default false,
  happy_pct       smallint not null default 10 check (happy_pct between 1 and 90),
  happy_days      smallint[] not null default '{1,2,3,4}',
  happy_from      time not null default '09:00',
  happy_to        time not null default '12:00',
  buffer_min      smallint not null default 0 check (buffer_min between 0 and 60)   -- descanso entre turnos (preparar camilla, limpiar)
);

-- Doble jornada: shift 1 = mañana, 2 = tarde. dow 0 = domingo.
create table if not exists public.provider_hours (
  provider_id  bigint not null references public.providers(id) on delete cascade,
  dow          smallint not null check (dow between 0 and 6),
  shift        smallint not null check (shift in (1,2)),
  opens        time not null,
  closes       time not null,
  primary key (provider_id, dow, shift),
  check (closes > opens)
);

create table if not exists public.bookings (
  id                bigint generated always as identity primary key,
  provider_id       bigint not null references public.providers(id) on delete cascade,
  service_id        bigint references public.services(id) on delete set null,
  client_id         uuid references auth.users(id) on delete set null,
  client_name       text check (char_length(client_name) <= 80),
  client_phone      text check (char_length(client_phone) <= 40),
  service_name      text check (char_length(service_name) <= 80),
  source            text not null check (source in ('app','manual','block')),
  status            text not null check (status in ('hold','confirmed','done','no_show','cancelled_client','cancelled_provider','expired')),
  starts_at         timestamptz not null,
  ends_at           timestamptz not null,
  buffer_min        smallint not null default 0 check (buffer_min between 0 and 60),
  busy_until        timestamptz not null,   -- fin + descanso del prestador (lo completa un trigger)
  -- el rango ocupado incluye el descanso del prestador después del turno
  during            tstzrange generated always as (tstzrange(starts_at, busy_until, '[)')) stored,
  addons            jsonb not null default '[]' check (jsonb_typeof(addons) = 'array' and jsonb_array_length(addons) <= 10),
  intake            jsonb not null default '{}' check (jsonb_typeof(intake) = 'object' and octet_length(intake::text) <= 2000),
  price             integer not null default 0 check (price >= 0),
  discount_pct      smallint not null default 0,
  deposit           integer not null default 0 check (deposit >= 0),
  paid_mp           integer not null default 0 check (paid_mp >= 0),
  paid_wallet       integer not null default 0 check (paid_wallet >= 0),
  cashback          integer not null default 0 check (cashback >= 0),
  refund_pending    integer not null default 0 check (refund_pending >= 0),
  series_id         uuid,
  hold_expires_at   timestamptz,
  mp_preference_id  text,
  mp_payment_id     text unique,
  attendance_ok     boolean not null default false,
  created_at        timestamptz not null default now(),
  check (ends_at > starts_at),
  -- Ningún turno puede pisarse con otro del mismo prestador (incluye bloqueos y reservas en pago).
  constraint bookings_no_overlap exclude using gist (provider_id with =, during with &&)
    where (status in ('hold','confirmed','done'))
);
create index if not exists bookings_provider_time on public.bookings (provider_id, starts_at);
create index if not exists bookings_client on public.bookings (client_id, starts_at desc) where client_id is not null;
create index if not exists bookings_holds on public.bookings (hold_expires_at) where status = 'hold';
create index if not exists bookings_series on public.bookings (series_id) where series_id is not null;

create table if not exists public.waitlist (
  user_id     uuid not null references auth.users(id) on delete cascade,
  provider_id bigint not null references public.providers(id) on delete cascade,
  day         date not null,
  created_at  timestamptz not null default now(),
  primary key (user_id, provider_id, day)
);
create index if not exists waitlist_provider_day on public.waitlist (provider_id, day);

-- ---------- Panel del prestador ----------
create table if not exists public.provider_clients (
  id           bigint generated always as identity primary key,
  provider_id  bigint not null references public.providers(id) on delete cascade,
  user_id      uuid references auth.users(id) on delete set null,
  name         text not null check (char_length(name) between 1 and 80),
  phone        text check (char_length(phone) <= 40),
  notes        text check (char_length(notes) <= 1000),
  birthday     text check (birthday ~ '^[0-1][0-9]-[0-3][0-9]$'),
  visits       integer not null default 0,
  no_shows     integer not null default 0,
  total_spent  integer not null default 0,
  last_visit   date,
  contacted_at timestamptz,
  profile      jsonb not null default '{}' check (jsonb_typeof(profile) = 'object' and octet_length(profile::text) <= 4000),   -- ficha por rubro
  created_at   timestamptz not null default now()
);
create unique index if not exists provider_clients_name on public.provider_clients (provider_id, lower(name));
create unique index if not exists provider_clients_user on public.provider_clients (provider_id, user_id) where user_id is not null;

create table if not exists public.products (
  id          bigint generated always as identity primary key,
  provider_id bigint not null references public.providers(id) on delete cascade,
  name        text not null check (char_length(name) between 2 and 80),
  price       integer not null check (price >= 0),
  stock       integer not null default 0 check (stock >= 0),
  min_stock   integer not null default 0 check (min_stock >= 0)
);
create unique index if not exists products_name on public.products (provider_id, lower(name));

create table if not exists public.walkins (
  id           bigint generated always as identity primary key,
  provider_id  bigint not null references public.providers(id) on delete cascade,
  at           timestamptz not null default now(),
  kind         text not null check (kind in ('service','product')),
  description  text not null check (char_length(description) between 1 and 80),
  amount       integer not null check (amount >= 0),
  tip          integer not null default 0 check (tip >= 0),
  method       text not null check (method in ('cash','mp')),
  client_name  text check (char_length(client_name) <= 80),
  product_id   bigint references public.products(id) on delete set null
);
create index if not exists walkins_provider_at on public.walkins (provider_id, at);

create table if not exists public.expenses (
  id          bigint generated always as identity primary key,
  provider_id bigint not null references public.providers(id) on delete cascade,
  concept     text not null check (char_length(concept) between 1 and 80),
  amount      integer not null check (amount > 0),
  category    text not null check (category in ('Alquiler','Productos','Insumos','Servicios','Otros')),
  spent_on    date not null default current_date,
  product_id  bigint references public.products(id) on delete set null,
  qty         integer check (qty > 0)
);
create index if not exists expenses_provider_date on public.expenses (provider_id, spent_on);

create table if not exists public.message_templates (
  provider_id bigint not null references public.providers(id) on delete cascade,
  key         text not null check (key in ('conf','r24','r2','rev','back','bday')),
  enabled     boolean not null default true,
  body        text not null check (char_length(body) between 1 and 600),
  primary key (provider_id, key)
);

-- ---------- Comunidad ----------
create table if not exists public.follows (
  user_id     uuid not null references auth.users(id) on delete cascade,
  provider_id bigint not null references public.providers(id) on delete cascade,
  created_at  timestamptz not null default now(),
  primary key (user_id, provider_id)
);
create index if not exists follows_provider on public.follows (provider_id);

create table if not exists public.reviews (
  id          bigint generated always as identity primary key,
  provider_id bigint not null references public.providers(id) on delete cascade,
  booking_id  bigint unique references public.bookings(id) on delete set null,
  client_id   uuid references auth.users(id) on delete set null,
  author      text not null check (char_length(author) <= 40),
  stars       smallint not null check (stars between 1 and 5),
  body        text check (char_length(body) <= 600),
  reply       text check (char_length(reply) <= 600),
  created_at  timestamptz not null default now()
);
create index if not exists reviews_provider on public.reviews (provider_id, created_at desc);

create table if not exists public.media (
  id           bigint generated always as identity primary key,
  provider_id  bigint not null references public.providers(id) on delete cascade,
  storage_path text not null,
  kind         text not null check (kind in ('image','video')),
  label        text check (char_length(label) <= 80),
  created_at   timestamptz not null default now()
);
create index if not exists media_provider on public.media (provider_id, created_at desc);

create table if not exists public.posts (
  id          bigint generated always as identity primary key,
  provider_id bigint not null references public.providers(id) on delete cascade,
  body        text not null check (char_length(body) between 1 and 400),
  created_at  timestamptz not null default now()
);
create index if not exists posts_provider on public.posts (provider_id, created_at desc);

-- ---------- Saldo TuTiempo (cashback) ----------
create table if not exists public.wallets (
  user_id  uuid primary key references auth.users(id) on delete cascade,
  balance  integer not null default 0 check (balance >= 0)   -- nunca negativo
);
create table if not exists public.wallet_movements (
  id          bigint generated always as identity primary key,
  user_id     uuid not null references auth.users(id) on delete cascade,
  kind        text not null check (kind in ('cashback','spend','refund','reversal','adjust')),
  amount      integer not null,           -- positivo suma, negativo resta
  booking_id  bigint references public.bookings(id) on delete set null,
  note        text check (char_length(note) <= 160),
  created_at  timestamptz not null default now()
);
create index if not exists wallet_mov_user on public.wallet_movements (user_id, created_at desc);

-- ---------- Versión 25: efectivo, fotos y mensajes ----------
-- Pagos: solo Mercado Pago (seña o total por la app) o efectivo en el local. No hay saldo ni cashback.
alter table public.provider_settings add column if not exists cash_ok boolean not null default true;  -- acepta "pago en efectivo en el local"
alter table public.bookings add column if not exists pay_method text not null default 'mp' check (pay_method in ('mp','cash'));
-- Fotos de perfil (bucket público "avatars", carpeta = id del usuario dueño)
alter table public.profiles  add column if not exists avatar_path text check (avatar_path ~ '^[0-9a-f-]{36}/[A-Za-z0-9._-]{1,80}$');
alter table public.providers add column if not exists photo_path  text check (photo_path  ~ '^[0-9a-f-]{36}/[A-Za-z0-9._-]{1,80}$');
-- Mensajes del prestador a sus clientes (los ven en la app, en Mis turnos)
create table if not exists public.client_messages (
  id          bigint generated always as identity primary key,
  provider_id bigint not null references public.providers(id) on delete cascade,
  user_id     uuid not null references auth.users(id) on delete cascade,
  body        text not null check (char_length(body) between 1 and 600),
  created_at  timestamptz not null default now(),
  read_at     timestamptz
);
create index if not exists client_messages_user on public.client_messages (user_id, created_at desc);
create index if not exists client_messages_provider_day on public.client_messages (provider_id, created_at);

-- ---------- Versión 26: tarjeta de sellos (por prestador y por cliente) ----------
-- Cada servicio atendido suma 1 sello. Con stamps_goal sellos (15 a 20, lo elige el prestador) el cliente
-- canjea gratis el servicio stamps_reward. Los sellos no se pasan de un prestador a otro.
alter table public.provider_settings add column if not exists stamps_on boolean not null default false;
alter table public.provider_settings add column if not exists stamps_goal smallint not null default 15 check (stamps_goal between 15 and 20);
alter table public.provider_settings add column if not exists stamps_reward bigint references public.services(id) on delete set null;
alter table public.bookings drop constraint if exists bookings_pay_method_check;
alter table public.bookings add constraint bookings_pay_method_check check (pay_method in ('mp','cash','reward'));
create table if not exists public.loyalty_cards (
  provider_id bigint not null references public.providers(id) on delete cascade,
  user_id     uuid not null references auth.users(id) on delete cascade,
  stamps      integer not null default 0 check (stamps >= 0),
  earned      integer not null default 0,
  redeemed    integer not null default 0,
  updated_at  timestamptz not null default now(),
  primary key (provider_id, user_id)
);
create index if not exists loyalty_cards_user on public.loyalty_cards (user_id);
create table if not exists public.loyalty_events (
  id          bigint generated always as identity primary key,
  provider_id bigint not null references public.providers(id) on delete cascade,
  user_id     uuid not null references auth.users(id) on delete cascade,
  kind        text not null check (kind in ('earn','manual','redeem','refund')),
  delta       integer not null,
  booking_id  bigint references public.bookings(id) on delete set null,
  created_at  timestamptz not null default now()
);
-- un turno suma, canjea o devuelve sellos UNA sola vez
create unique index if not exists loyalty_events_once on public.loyalty_events (booking_id, kind) where booking_id is not null;
create index if not exists loyalty_events_manual on public.loyalty_events (provider_id, user_id, created_at) where kind = 'manual';

-- ---------- Versión 27 ----------
-- Comisión de TuTiempo configurable desde el panel de administración (una sola fila).
create table if not exists public.app_settings (
  id             boolean primary key default true check (id),
  commission_pct numeric(4,2) not null default 10 check (commission_pct between 0 and 30),
  updated_at     timestamptz not null default now()
);
insert into public.app_settings (id) values (true) on conflict (id) do nothing;
-- Tarjeta de sellos: qué servicios suman sello (null = todos)
alter table public.provider_settings add column if not exists stamps_services bigint[] check (stamps_services is null or cardinality(stamps_services) <= 100);

-- ---------- Versión 28 ----------
-- Turnero de 31 días exactos (hoy + 30), igual para todos.
alter table public.provider_settings alter column ahead_days set default 31;
update public.provider_settings set ahead_days = 31 where ahead_days <> 31;
-- Orden del listado: primero los más activos (servicios hechos por la app en los últimos 30 días).
-- rank_key = shuffle_key - activity: a más actividad, antes aparece; entre iguales, el orden rotativo diario.
alter table public.providers add column if not exists activity integer not null default 0 check (activity >= 0);
alter table public.provider_categories add column if not exists rank_key double precision not null default 0;
drop index if exists public.pc_listing;
drop index if exists public.pc_listing_all;
create index if not exists pc_rank on public.provider_categories (category_id, city_id, rank_key, provider_id) where active;
create index if not exists pc_rank_all on public.provider_categories (city_id, rank_key, provider_id) where active and is_primary;
create index if not exists bookings_done_recent on public.bookings (provider_id, starts_at) where status = 'done' and source = 'app';
-- Comisión de TuTiempo cobrada en cada turno (la usa el panel de administración)
alter table public.bookings add column if not exists app_fee integer not null default 0 check (app_fee >= 0);

-- Tarjetas de sellos POR SERVICIO: services.stamp_goal = sellos para que ESE servicio salga gratis (null = sin tarjeta).
do $$ begin
  if not exists (select 1 from information_schema.columns where table_schema = 'public' and table_name = 'services' and column_name = 'stamp_goal') then
    alter table public.services add column stamp_goal smallint check (stamp_goal is null or stamp_goal between 15 and 20);
    -- una sola vez: la configuración anterior (una tarjeta por prestador) pasa a cada servicio que sumaba sello
    update public.services s set stamp_goal = st.stamps_goal from public.provider_settings st
     where st.provider_id = s.provider_id and st.stamps_on and (st.stamps_services is null or s.id = any(st.stamps_services));
  end if;
end $$;
alter table public.loyalty_cards  add column if not exists service_id bigint references public.services(id) on delete cascade;
alter table public.loyalty_events add column if not exists service_id bigint references public.services(id) on delete set null;
do $$ begin
  -- tarjetas anteriores: pasan al servicio que era el premio (si no había premio, no se pueden asignar y se descartan)
  update public.loyalty_cards lc set service_id = st.stamps_reward from public.provider_settings st
   where lc.service_id is null and st.provider_id = lc.provider_id and st.stamps_reward is not null;
  delete from public.loyalty_cards where service_id is null;
  if (select count(*) from information_schema.key_column_usage
      where table_schema = 'public' and table_name = 'loyalty_cards' and constraint_name = 'loyalty_cards_pkey') = 2 then
    alter table public.loyalty_cards drop constraint loyalty_cards_pkey;
    alter table public.loyalty_cards alter column service_id set not null;
    alter table public.loyalty_cards add constraint loyalty_cards_pkey primary key (provider_id, user_id, service_id);
  end if;
end $$;
create index if not exists loyalty_events_manual_svc on public.loyalty_events (provider_id, user_id, service_id, created_at) where kind = 'manual';

-- Avisos automáticos dentro de la app (reemplazan a WhatsApp: sin costo por mensaje).
alter table public.client_messages add column if not exists kind text not null default 'msg' check (kind in ('msg','conf','r24','r2','rev','bday'));
alter table public.client_messages add column if not exists ref text check (char_length(ref) <= 40);
create unique index if not exists client_messages_once on public.client_messages (provider_id, user_id, kind, ref) where kind <> 'msg';

-- ---------- Versión 29 ----------
-- Cierre de caja del prestador: por día (lo que entró, efectivo, Mercado Pago y lo que contó) y por mes (ingresos, gastos).
create table if not exists public.cash_closings (
  provider_id bigint not null references public.providers(id) on delete cascade,
  kind        text not null check (kind in ('day','month')),
  period      date not null,                       -- el día, o el 1° del mes
  income      integer not null default 0 check (income between 0 and 2000000000),
  expenses    integer not null default 0 check (expenses between 0 and 2000000000),
  cash        integer not null default 0 check (cash between 0 and 2000000000),
  mp          integer not null default 0 check (mp between 0 and 2000000000),
  counted     integer check (counted between 0 and 2000000000),
  closed_at   timestamptz not null default now(),
  primary key (provider_id, kind, period),
  check (kind = 'day' or extract(day from period) = 1)
);
-- Aviso al cliente cuando el profesional le cancela el turno (con opción de reprogramar en la app)
alter table public.client_messages drop constraint if exists client_messages_kind_check;
alter table public.client_messages add constraint client_messages_kind_check check (kind in ('msg','conf','r24','r2','rev','bday','cancel'));
-- El que falta pierde su seña y listo: ya no se le cobra el total en las próximas reservas.
alter table public.provider_settings alter column strict_no_show set default false;
update public.provider_settings set strict_no_show = false where strict_no_show;

-- ---------- Versión 30 ----------
-- La comisión de TuTiempo la paga el CLIENTE aparte, junto con la seña: el prestador recibe su seña completa.
-- client_fee = comisión que se le cobra al cliente encima de la seña (0 en turnos viejos, donde la comisión salía de la seña).
alter table public.bookings add column if not exists client_fee integer not null default 0 check (client_fee >= 0);
-- Notas privadas del administrador sobre cada prestador (solo las ven los admins, por función del servidor)
create table if not exists public.admin_notes (
  id          bigint generated always as identity primary key,
  provider_id bigint not null references public.providers(id) on delete cascade,
  author      uuid references auth.users(id) on delete set null,
  body        text not null check (char_length(body) between 1 and 1000),
  created_at  timestamptz not null default now()
);
create index if not exists admin_notes_provider on public.admin_notes (provider_id, created_at desc);
-- Gastos de TuTiempo (para el balance: comisiones − gastos = resultado)
create table if not exists public.admin_expenses (
  id         bigint generated always as identity primary key,
  day        date not null,
  concept    text not null check (char_length(concept) between 1 and 80),
  amount     integer not null check (amount between 1 and 2000000000),
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now()
);
create index if not exists admin_expenses_day on public.admin_expenses (day);
-- Cierres del balance de TuTiempo: mes a mes y año a año (foto de los números al cerrar)
create table if not exists public.admin_closings (
  kind        text not null check (kind in ('month','year')),
  period      date not null,                      -- 1° del mes, o 1° de enero
  bookings    integer not null default 0,
  charged     bigint not null default 0,          -- cobrado a los clientes por Mercado Pago (señas + comisión)
  deposits    bigint not null default 0,          -- señas que van a los prestadores
  commission  bigint not null default 0,          -- ingreso de TuTiempo
  expenses    bigint not null default 0,          -- gastos de TuTiempo
  closed_at   timestamptz not null default now(),
  closed_by   uuid references auth.users(id) on delete set null,
  primary key (kind, period),
  check (extract(day from period) = 1 and (kind = 'month' or extract(month from period) = 1))
);

-- ---------- Versión 31 ----------
-- Turnos cancelados por bloquear días: TuTiempo NO devuelve la seña; el prestador llama al cliente y se la devuelve o le da otro turno.
alter table public.bookings add column if not exists settle_by_provider boolean not null default false;

-- ===================== 20261001000002_triggers.sql =====================
-- =====================================================================
-- TuTiempo · 0002 · Funciones auxiliares y triggers
-- =====================================================================
set search_path = public, extensions;

create or replace function public.is_admin() returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.app_admins where user_id = auth.uid())
$$;

-- Id del prestador del usuario logueado (o null).
create or replace function public.my_provider() returns bigint
language sql stable security definer set search_path = public as $$
  select id from public.providers where owner_id = auth.uid() and status <> 'deleted' limit 1
$$;

create or replace function public.owns_provider(pid bigint) returns boolean
language sql stable security definer set search_path = public as $$
  select pid is not null and (pid = public.my_provider() or public.is_admin())
$$;

-- Al crearse un usuario de Auth: perfil + billetera en cero.
create or replace function public.handle_new_user() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  -- nombre y celular vienen del formulario "Crear cuenta" (o de Google); se limpian y recortan acá
  insert into public.profiles (id, full_name, phone)
  values (new.id,
          left(coalesce(nullif(btrim(regexp_replace(new.raw_user_meta_data->>'full_name', '[<>]', '', 'g')), ''),
                        new.raw_user_meta_data->>'name', split_part(new.email,'@',1)), 120),
          nullif(btrim(left(regexp_replace(coalesce(new.raw_user_meta_data->>'phone',''), '[^0-9+ ()-]', '', 'g'), 40)), ''))
  on conflict (id) do nothing;
  insert into public.wallets (user_id) values (new.id) on conflict do nothing;
  return new;
end $$;
drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created after insert on auth.users
  for each row execute function public.handle_new_user();

-- Búsqueda: nombre, dirección, bio y nombres de servicios, sin acentos.
create or replace function public.refresh_provider_search(pid bigint) returns void
language sql security definer set search_path = public, extensions as $$
  update public.providers p set search =
    setweight(to_tsvector('simple', extensions.unaccent(coalesce(p.name,''))), 'A') ||
    setweight(to_tsvector('simple', extensions.unaccent(coalesce((select string_agg(s.name,' ') from public.services s where s.provider_id = p.id and s.active),''))), 'B') ||
    setweight(to_tsvector('simple', extensions.unaccent(coalesce(p.address,'') || ' ' || coalesce(p.bio,''))), 'C')
  where p.id = pid
$$;

create or replace function public.providers_biu() returns trigger
language plpgsql as $$
begin
  new.updated_at := now();
  new.search :=
    setweight(to_tsvector('simple', extensions.unaccent(coalesce(new.name,''))), 'A') ||
    setweight(to_tsvector('simple', extensions.unaccent(coalesce(new.address,'') || ' ' || coalesce(new.bio,''))), 'C');
  return new;
end $$;
drop trigger if exists providers_biu on public.providers;
create trigger providers_biu before insert or update of name, bio, address on public.providers
  for each row execute function public.providers_biu();

create or replace function public.providers_sync_categories() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  update public.provider_categories
     set active = (new.status = 'active'), city_id = new.city_id, shuffle_key = new.shuffle_key, rank_key = new.shuffle_key - new.activity
   where provider_id = new.id;
  if tg_op = 'UPDATE' and (new.name is distinct from old.name or new.bio is distinct from old.bio or new.address is distinct from old.address) then
    perform public.refresh_provider_search(new.id);
  end if;
  return null;
end $$;
drop trigger if exists providers_sync on public.providers;
create trigger providers_sync after update of status, city_id, shuffle_key, activity, name, bio, address on public.providers
  for each row execute function public.providers_sync_categories();

create or replace function public.pc_bi() returns trigger
language plpgsql security definer set search_path = public as $$
declare p record;
begin
  select city_id, status, shuffle_key, activity into p from public.providers where id = new.provider_id;
  new.city_id := p.city_id; new.active := (p.status = 'active'); new.shuffle_key := p.shuffle_key; new.rank_key := p.shuffle_key - p.activity;
  -- el primer rubro de cada prestador es el principal (para el listado "Todos" sin duplicados)
  if not exists (select 1 from public.provider_categories where provider_id = new.provider_id and is_primary) then
    new.is_primary := true;
  elsif new.is_primary then
    new.is_primary := false;
  end if;
  return new;
end $$;
drop trigger if exists pc_bi on public.provider_categories;
create trigger pc_bi before insert on public.provider_categories
  for each row execute function public.pc_bi();

create or replace function public.services_aiud() returns trigger
language plpgsql security definer set search_path = public as $$
declare pid bigint := coalesce(new.provider_id, old.provider_id);
begin
  perform public.refresh_provider_search(pid);
  -- cada servicio pertenece a un rubro del prestador: se agrega el rubro si faltaba
  if tg_op <> 'DELETE' then
    insert into public.provider_categories (provider_id, category_id) values (new.provider_id, new.category_id)
    on conflict do nothing;
  end if;
  return null;
end $$;
drop trigger if exists services_aiud on public.services;
create trigger services_aiud after insert or update or delete on public.services
  for each row execute function public.services_aiud();

-- Billetera: el saldo es la suma de movimientos; la restricción balance >= 0 impide saldo negativo.
create or replace function public.wallet_apply() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  insert into public.wallets (user_id, balance) values (new.user_id, 0) on conflict do nothing;
  update public.wallets set balance = balance + new.amount where user_id = new.user_id;
  return null;
end $$;
drop trigger if exists wallet_apply on public.wallet_movements;
create trigger wallet_apply after insert on public.wallet_movements
  for each row execute function public.wallet_apply();

-- Puntaje y seguidores denormalizados (lectura rápida en listados).
create or replace function public.reviews_agg() returns trigger
language plpgsql security definer set search_path = public as $$
declare pid bigint := coalesce(new.provider_id, old.provider_id);
begin
  update public.providers set
    rating_count = (select count(*) from public.reviews where provider_id = pid),
    rating_avg   = coalesce((select round(avg(stars)::numeric, 2) from public.reviews where provider_id = pid), 0)
  where id = pid;
  return null;
end $$;
drop trigger if exists reviews_agg on public.reviews;
create trigger reviews_agg after insert or delete or update of stars on public.reviews
  for each row execute function public.reviews_agg();

create or replace function public.follows_agg() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if tg_op = 'INSERT' then update public.providers set followers = followers + 1 where id = new.provider_id;
  else update public.providers set followers = greatest(followers - 1, 0) where id = old.provider_id; end if;
  return null;
end $$;
drop trigger if exists follows_agg on public.follows;
create trigger follows_agg after insert or delete on public.follows
  for each row execute function public.follows_agg();

-- Adicionales: el prestador se toma del servicio (no se puede colgar un adicional de un servicio ajeno).
create or replace function public.addons_biu() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  select provider_id into new.provider_id from public.services where id = new.service_id;
  if new.provider_id is null then raise exception 'service_not_found'; end if;
  return new;
end $$;
drop trigger if exists addons_biu on public.service_addons;
create trigger addons_biu before insert or update of service_id on public.service_addons
  for each row execute function public.addons_biu();

-- Turnos agendados a mano: llevan el mismo descanso que configuró el prestador.
create or replace function public.bookings_bi() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if tg_op = 'INSERT' then
    if new.source = 'manual' then
      new.buffer_min := coalesce((select buffer_min from public.provider_settings where provider_id = new.provider_id), 0);
    elsif new.source = 'block' then
      new.buffer_min := 0;
    end if;
  end if;
  new.busy_until := new.ends_at + make_interval(mins => new.buffer_min);
  return new;
end $$;
drop trigger if exists bookings_bi on public.bookings;
create trigger bookings_bi before insert or update of starts_at, ends_at, buffer_min on public.bookings for each row execute function public.bookings_bi();

-- ---------- Versión 28: actividad (servicios hechos por la app en 30 días) ----------
-- Cada turno de la app que pasa a "Asistió" suma 1 al prestador (y resta si se corrige). Cada noche se recalcula exacto.
create or replace function public.bookings_activity() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.source <> 'app' or new.status is not distinct from old.status then return null; end if;
  if new.status = 'done' and new.starts_at >= now() - interval '30 days' then
    update public.providers set activity = activity + 1 where id = new.provider_id;
  elsif old.status = 'done' then
    update public.providers set activity = greatest(activity - 1, 0) where id = new.provider_id;
  end if;
  return null;
end $$;
drop trigger if exists bookings_activity on public.bookings;
create trigger bookings_activity after update of status on public.bookings for each row execute function public.bookings_activity();
-- completar rank_key en bases que ya tenían prestadores
update public.provider_categories pc set rank_key = p.shuffle_key - p.activity
  from public.providers p where p.id = pc.provider_id and pc.rank_key is distinct from p.shuffle_key - p.activity;

-- ===================== 20261001000003_security.sql =====================
-- =====================================================================
-- TuTiempo · 0003 · Seguridad: RLS en TODAS las tablas + permisos mínimos
-- Regla general: el navegador usa la clave pública (anon). Lo que no está
-- permitido acá, no se puede hacer aunque alguien manipule la app.
-- Las operaciones con dinero (reservar, cancelar, pagar) son funciones
-- del servidor (0004); los clientes no pueden insertar turnos directo.
-- =====================================================================
set search_path = public, extensions;

-- Arrancar de cero: nadie puede nada.
revoke all on all tables in schema public from anon, authenticated;
revoke all on all sequences in schema public from anon, authenticated;
revoke execute on all functions in schema public from public, anon, authenticated;
alter default privileges in schema public revoke all on tables from anon, authenticated;
alter default privileges in schema public revoke execute on functions from public, anon, authenticated;

do $$ declare t text; begin
  foreach t in array array['cities','categories','profiles','app_admins','providers','provider_private','provider_secrets',
    'provider_categories','services','service_addons','provider_settings','provider_hours','bookings','waitlist','provider_clients','products',
    'walkins','expenses','message_templates','follows','reviews','media','posts','wallets','wallet_movements','client_messages','loyalty_cards','loyalty_events','app_settings'] loop
    execute format('alter table public.%I enable row level security', t);
  end loop;
end $$;

-- Los helpers de las políticas sí se pueden ejecutar.
-- Patrón recomendado por Supabase: (select función()) se evalúa UNA vez por consulta, no por fila.
grant execute on function public.is_admin(), public.my_provider(), public.owns_provider(bigint) to anon, authenticated;

-- ---------- Lectura pública ----------
grant select on public.cities, public.categories to anon, authenticated;
drop policy if exists cities_read on public.cities;
create policy cities_read on public.cities for select using (true);
drop policy if exists categories_read on public.categories;
create policy categories_read on public.categories for select using (active);

-- Prestadores: solo columnas públicas, solo activos (el dueño y admin ven el suyo en cualquier estado).
grant select (id, slug, name, bio, address, city_id, lat, lng, instagram, hue, status, dni_verified,
              rating_avg, rating_count, followers, created_at, photo_path) on public.providers to anon, authenticated;
drop policy if exists providers_read on public.providers;
create policy providers_read on public.providers for select
  using (status = 'active' or owner_id = (select auth.uid()) or (select public.is_admin()));
-- Alta: queda 'pending' hasta que TuTiempo verifica el DNI.
grant insert (slug, name, bio, address, city_id, instagram, hue) on public.providers to authenticated;
drop policy if exists providers_insert on public.providers;
create policy providers_insert on public.providers for insert to authenticated
  with check (owner_id = auth.uid() and status = 'pending' and public.my_provider() is null);
-- Edición: el dueño cambia solo datos de vitrina (no estado, verificación ni puntajes).
grant update (name, bio, address, lat, lng, instagram, hue, photo_path) on public.providers to authenticated;
drop policy if exists providers_update on public.providers;
create policy providers_update on public.providers for update to authenticated
  using (owner_id = auth.uid() and status <> 'deleted') with check (owner_id = auth.uid());

-- owner_id se completa solo (el cliente no lo puede elegir).
create or replace function public.providers_set_owner() returns trigger language plpgsql as $$
begin
  if auth.uid() is not null and not public.is_admin() then new.owner_id := auth.uid(); new.status := 'pending'; new.dni_verified := false; end if;
  return new;
end $$;
drop trigger if exists providers_set_owner on public.providers;
create trigger providers_set_owner before insert on public.providers for each row execute function public.providers_set_owner();

-- El dueño lee sus datos privados y solo puede cambiar su teléfono y su meta. mp_connected, DNI y Mercado Pago los escriben el servidor.
grant select, update (phone, monthly_goal) on public.provider_private to authenticated;
drop policy if exists pp_read on public.provider_private;
create policy pp_read on public.provider_private for select to authenticated
  using ((provider_id = (select public.my_provider()) or (select public.is_admin())));
drop policy if exists pp_update on public.provider_private;
create policy pp_update on public.provider_private for update to authenticated
  using ((provider_id = (select public.my_provider()) or (select public.is_admin()))) with check ((provider_id = (select public.my_provider()) or (select public.is_admin())));
-- provider_secrets: sin políticas = solo service_role (Edge Functions).

grant select on public.provider_categories to anon, authenticated;
grant insert, delete on public.provider_categories to authenticated;
drop policy if exists pc_read on public.provider_categories;
create policy pc_read on public.provider_categories for select using (active or (provider_id = (select public.my_provider()) or (select public.is_admin())));
drop policy if exists pc_write on public.provider_categories;
create policy pc_write on public.provider_categories for insert to authenticated with check ((provider_id = (select public.my_provider()) or (select public.is_admin())));
drop policy if exists pc_delete on public.provider_categories;
create policy pc_delete on public.provider_categories for delete to authenticated using ((provider_id = (select public.my_provider()) or (select public.is_admin())));

grant select on public.services to anon, authenticated;
grant insert, update, delete on public.services to authenticated;
drop policy if exists services_read on public.services;
create policy services_read on public.services for select
  using (exists (select 1 from public.providers p where p.id = provider_id and p.status = 'active') or (provider_id = (select public.my_provider()) or (select public.is_admin())));
drop policy if exists services_write on public.services;
create policy services_write on public.services for all to authenticated
  using ((provider_id = (select public.my_provider()) or (select public.is_admin()))) with check ((provider_id = (select public.my_provider()) or (select public.is_admin())));

grant select on public.service_addons to anon, authenticated;
grant insert, update, delete on public.service_addons to authenticated;
drop policy if exists addons_read on public.service_addons;
create policy addons_read on public.service_addons for select
  using (exists (select 1 from public.providers p where p.id = provider_id and p.status = 'active') or (provider_id = (select public.my_provider()) or (select public.is_admin())));
drop policy if exists addons_write on public.service_addons;
create policy addons_write on public.service_addons for all to authenticated
  using ((provider_id = (select public.my_provider()) or (select public.is_admin()))) with check ((provider_id = (select public.my_provider()) or (select public.is_admin())));

grant select on public.provider_settings, public.provider_hours to anon, authenticated;
grant insert, update, delete on public.provider_settings, public.provider_hours to authenticated;
drop policy if exists ps_read on public.provider_settings;
create policy ps_read on public.provider_settings for select using (true);
drop policy if exists ps_write on public.provider_settings;
create policy ps_write on public.provider_settings for all to authenticated
  using ((provider_id = (select public.my_provider()) or (select public.is_admin()))) with check ((provider_id = (select public.my_provider()) or (select public.is_admin())));
drop policy if exists ph_read on public.provider_hours;
create policy ph_read on public.provider_hours for select using (true);
drop policy if exists ph_write on public.provider_hours;
create policy ph_write on public.provider_hours for all to authenticated
  using ((provider_id = (select public.my_provider()) or (select public.is_admin()))) with check ((provider_id = (select public.my_provider()) or (select public.is_admin())));

-- ---------- Personas ----------
grant select, update (full_name, phone, avatar_path) on public.profiles to authenticated;
drop policy if exists profiles_self on public.profiles;
create policy profiles_self on public.profiles for select to authenticated using (id = auth.uid());
drop policy if exists profiles_update on public.profiles;
create policy profiles_update on public.profiles for update to authenticated using (id = auth.uid()) with check (id = auth.uid());
-- app_admins: sin políticas (se gestiona desde el panel de Supabase).

grant select on public.wallets, public.wallet_movements to authenticated;
drop policy if exists wallets_self on public.wallets;
create policy wallets_self on public.wallets for select to authenticated using (user_id = auth.uid());
drop policy if exists wmov_self on public.wallet_movements;
create policy wmov_self on public.wallet_movements for select to authenticated using (user_id = auth.uid());

-- ---------- Turnos ----------
-- Cliente: ve los suyos. Prestador: ve los de su agenda. Nadie más.
grant select on public.bookings to authenticated;
drop policy if exists bookings_read on public.bookings;
create policy bookings_read on public.bookings for select to authenticated
  using (client_id = (select auth.uid()) or (provider_id = (select public.my_provider()) or (select public.is_admin())));
-- El prestador agenda a mano y bloquea horarios (sin dinero de por medio).
grant insert (provider_id, service_id, client_name, client_phone, service_name, source, status, starts_at, ends_at, price)
  on public.bookings to authenticated;
drop policy if exists bookings_manual on public.bookings;
create policy bookings_manual on public.bookings for insert to authenticated
  with check ((provider_id = (select public.my_provider()) or (select public.is_admin())) and source in ('manual','block') and status = 'confirmed'
              and paid_mp = 0 and paid_wallet = 0 and cashback = 0 and client_id is null);
-- Cambios de estado y dinero: solo por funciones (0004). Desbloquear un horario propio:
grant delete on public.bookings to authenticated;
drop policy if exists bookings_unblock on public.bookings;
create policy bookings_unblock on public.bookings for delete to authenticated
  using ((provider_id = (select public.my_provider()) or (select public.is_admin())) and source = 'block');

grant select, insert, delete on public.waitlist to authenticated;
drop policy if exists waitlist_self on public.waitlist;
create policy waitlist_self on public.waitlist for all to authenticated
  using (user_id = (select auth.uid())) with check (user_id = (select auth.uid()) and day between current_date - 1 and current_date + 120);

-- ---------- Panel del prestador (solo el dueño) ----------
do $$ declare t text; begin
  foreach t in array array['provider_clients','products','walkins','expenses','message_templates'] loop
    execute format('grant select, insert, update, delete on public.%I to authenticated', t);
    execute format('drop policy if exists %I on public.%I', t||'_owner', t);
    execute format('create policy %I on public.%I for all to authenticated using ((provider_id = (select public.my_provider()) or (select public.is_admin()))) with check ((provider_id = (select public.my_provider()) or (select public.is_admin())))', t||'_owner', t);
  end loop;
end $$;

-- ---------- Comunidad ----------
grant select on public.reviews, public.media, public.posts to anon, authenticated;
drop policy if exists reviews_read on public.reviews;
create policy reviews_read on public.reviews for select using (true);
-- Reseña: solo quien fue atendido por ese prestador, una por turno.
grant insert (provider_id, booking_id, author, stars, body) on public.reviews to authenticated;
drop policy if exists reviews_insert on public.reviews;
create policy reviews_insert on public.reviews for insert to authenticated
  with check (client_id = auth.uid() and exists (
    select 1 from public.bookings b where b.id = booking_id and b.client_id = auth.uid()
      and b.provider_id = reviews.provider_id and b.status = 'done'));
create or replace function public.reviews_set_client() returns trigger language plpgsql as $$
begin
  new.client_id := auth.uid();
  -- el nombre visible lo pone el sistema (nombre + inicial del apellido), no el usuario
  select coalesce(nullif(split_part(trim(full_name),' ',1),''),'Cliente') || coalesce(' ' || nullif(left(split_part(trim(full_name),' ',2),1),'') || '.','')
    into new.author from public.profiles where id = auth.uid();
  new.author := coalesce(new.author, 'Cliente');
  new.reply := null;
  return new;
end $$;
drop trigger if exists reviews_set_client on public.reviews;
create trigger reviews_set_client before insert on public.reviews for each row execute function public.reviews_set_client();
-- El prestador solo puede responder.
grant update (reply) on public.reviews to authenticated;
drop policy if exists reviews_reply on public.reviews;
create policy reviews_reply on public.reviews for update to authenticated
  using ((provider_id = (select public.my_provider()) or (select public.is_admin()))) with check ((provider_id = (select public.my_provider()) or (select public.is_admin())));

drop policy if exists media_read on public.media;

create policy media_read on public.media for select using (true);
grant insert, delete on public.media to authenticated;
drop policy if exists media_write on public.media;
create policy media_write on public.media for insert to authenticated with check ((provider_id = (select public.my_provider()) or (select public.is_admin()))
  and storage_path ~ ('^' || provider_id::text || '/[A-Za-z0-9._-]{1,120}$') and storage_path !~ '\.\.');
drop policy if exists media_delete on public.media;
create policy media_delete on public.media for delete to authenticated using ((provider_id = (select public.my_provider()) or (select public.is_admin())));

drop policy if exists posts_read on public.posts;

create policy posts_read on public.posts for select using (true);
grant insert on public.posts to authenticated;
drop policy if exists posts_write on public.posts;
create policy posts_write on public.posts for insert to authenticated with check ((provider_id = (select public.my_provider()) or (select public.is_admin())));

grant select, insert, delete on public.follows to authenticated;
drop policy if exists follows_self on public.follows;
create policy follows_self on public.follows for all to authenticated
  using (user_id = auth.uid()) with check (user_id = auth.uid());

-- Secuencias de identidad que usan los inserts permitidos.
grant usage on all sequences in schema public to authenticated;

-- ---------- Mensajes a clientes ----------
-- Se crean SOLO con la función send_client_messages (valida que sean clientes del prestador y limita la cantidad).
grant select on public.client_messages to authenticated;
drop policy if exists cm_read on public.client_messages;
create policy cm_read on public.client_messages for select to authenticated
  using (user_id = auth.uid() or provider_id = (select public.my_provider()));

-- ---------- Fotos: cada uno solo puede usar archivos de SU carpeta ----------
create or replace function public.avatar_owner_check() returns trigger language plpgsql as $$
begin
  if new.avatar_path is not null and split_part(new.avatar_path, '/', 1) <> new.id::text then raise exception 'bad_photo_path'; end if;
  return new;
end $$;
create or replace function public.photo_owner_check() returns trigger language plpgsql as $$
begin
  if new.photo_path is not null and split_part(new.photo_path, '/', 1) <> coalesce(new.owner_id::text, '-') then raise exception 'bad_photo_path'; end if;
  return new;
end $$;
drop trigger if exists profiles_photo_check on public.profiles;
create trigger profiles_photo_check before insert or update of avatar_path on public.profiles for each row execute function public.avatar_owner_check();
drop trigger if exists providers_photo_check on public.providers;
create trigger providers_photo_check before insert or update of photo_path on public.providers for each row execute function public.photo_owner_check();

-- ---------- Tarjeta de sellos: cada uno ve lo suyo; solo se modifica con funciones del servidor ----------
grant select on public.loyalty_cards, public.loyalty_events to authenticated;
drop policy if exists lc_read on public.loyalty_cards;
create policy lc_read on public.loyalty_cards for select to authenticated
  using (user_id = (select auth.uid()) or provider_id = (select public.my_provider()));
drop policy if exists le_read on public.loyalty_events;
create policy le_read on public.loyalty_events for select to authenticated
  using (user_id = (select auth.uid()) or provider_id = (select public.my_provider()));

-- ---------- Configuración general: todos leen la comisión; solo un admin la cambia (con admin_set_commission) ----------
grant select on public.app_settings to anon, authenticated;
drop policy if exists app_settings_read on public.app_settings;
create policy app_settings_read on public.app_settings for select using (true);

-- ---------- Cierres de caja: solo el dueño ----------
alter table public.cash_closings enable row level security;
grant select, insert, update, delete on public.cash_closings to authenticated;
drop policy if exists cash_closings_owner on public.cash_closings;
create policy cash_closings_owner on public.cash_closings for all to authenticated
  using ((provider_id = (select public.my_provider()) or (select public.is_admin())))
  with check ((provider_id = (select public.my_provider()) or (select public.is_admin())) and period between current_date - 800 and current_date + 1);

-- ---------- Panel admin: notas, gastos y cierres. Sin acceso directo desde la app (solo funciones de admin) ----------
alter table public.admin_notes enable row level security;
alter table public.admin_expenses enable row level security;
alter table public.admin_closings enable row level security;
revoke all on public.admin_notes, public.admin_expenses, public.admin_closings from anon, authenticated;

-- ===================== 20261001000004_functions.sql =====================
-- =====================================================================
-- TuTiempo · 0004 · Funciones del servidor (RPC)
-- Todo lo que mueve dinero o valida horarios se hace acá, nunca en el navegador.
-- Los precios, señas, descuentos y cashback los calcula la base: el cliente
-- solo dice "servicio + horario".
-- =====================================================================
set search_path = public, extensions;

-- Comisión de TuTiempo (por defecto 10%), la cambia un admin desde el panel.
create or replace function public.commission() returns numeric language sql stable security definer set search_path = public as $$
  select coalesce((select commission_pct / 100 from public.app_settings where id), 0.10)::numeric
$$;
-- Sin cashback: TuTiempo no acumula dinero de los clientes (queda en 0 por compatibilidad).
create or replace function public.cashback_rate() returns numeric language sql immutable as $$ select 0::numeric $$;

create or replace function public.provider_tz(pid bigint) returns text
language sql stable security definer set search_path = public as $$
  select c.tz from public.providers p join public.cities c on c.id = p.city_id where p.id = pid
$$;

-- ¿El horario local cae dentro de una jornada y respeta el intervalo?
create or replace function public.slot_fits(pid bigint, local_start timestamp, dur int) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (
    select 1 from public.provider_hours h, public.provider_settings st
    where h.provider_id = pid and st.provider_id = pid
      and h.dow = extract(dow from local_start)::int
      and local_start::time >= h.opens
      and (local_start + make_interval(mins => dur))::time <= h.closes
      and (local_start + make_interval(mins => dur))::date = local_start::date
      and (extract(epoch from (local_start::time - h.opens))::int / 60) % st.step_min = 0)
$$;

create or replace function public.happy_disc(pid bigint, local_start timestamp) returns smallint
language sql stable security definer set search_path = public as $$
  select coalesce((select st.happy_pct from public.provider_settings st
    where st.provider_id = pid and st.happy_on
      and extract(dow from local_start)::smallint = any(st.happy_days)
      and local_start::time >= st.happy_from and local_start::time < st.happy_to), 0)::smallint
$$;

-- Primer horario libre en la ventana de reserva (para las tarjetas del listado).
create or replace function public.next_free_slot(pid bigint, dur int default null) returns timestamptz
language plpgsql stable security definer set search_path = public as $$
declare tz text := public.provider_tz(pid); st record; d int; h record; t timestamp; now_l timestamp; dd int;
begin
  select * into st from public.provider_settings where provider_id = pid;
  if st is null or not st.online then return null; end if;
  dd := coalesce(dur, (select min(duration_min) from public.services where provider_id = pid and active));
  if dd is null then return null; end if;
  now_l := (now() at time zone tz) + make_interval(mins => st.notice_min);
  for d in 0 .. st.ahead_days - 1 loop
    for h in select opens, closes from public.provider_hours
             where provider_id = pid and dow = extract(dow from (now() at time zone tz)::date + d)::int order by opens loop
      t := ((now() at time zone tz)::date + d) + h.opens;
      while t + make_interval(mins => dd) <= ((now() at time zone tz)::date + d) + h.closes loop
        if t >= now_l and not exists (select 1 from public.bookings b where b.provider_id = pid
             and b.status in ('hold','confirmed','done')
             and b.during && tstzrange(t at time zone tz, (t + make_interval(mins => dd + st.buffer_min)) at time zone tz, '[)')) then
          return t at time zone tz;
        end if;
        t := t + make_interval(mins => st.step_min);
      end loop;
    end loop;
  end loop;
  return null;
end $$;

-- Listado paginado por cursor (no por offset): rinde igual con 100 o con millones de prestadores.
-- Sin búsqueda: primero los más activos (rank_key = shuffle_key - activity); entre iguales, orden rotativo diario.
-- Con búsqueda: por relevancia, máximo 200 resultados.
drop function if exists public.list_providers(text,text,text,double precision,bigint,int);
create or replace function public.list_providers(
  p_city text default 'olavarria', p_category text default null, p_q text default null,
  p_after_key double precision default null, p_after_id bigint default null, p_limit int default 12)
returns table (id bigint, slug text, name text, address text, hue smallint, photo_path text, rating_avg numeric, rating_count int,
               categories text[], min_price int, min_service text, happy_pct smallint, next_free timestamptz,
               sort_key double precision, activity int)
language plpgsql stable security definer set search_path = public, extensions as $$
declare cid smallint; lim int := least(greatest(coalesce(p_limit,12),1),48); q text := left(nullif(trim(p_q),''), 60);
        tsq tsquery := websearch_to_tsquery('simple', unaccent(coalesce(left(nullif(trim(p_q),''), 60),'')));
begin
  select c.id into cid from public.cities c where c.slug = p_city;
  if cid is null then return; end if;
  return query
  with base as (
    select pc.provider_id, pc.rank_key as k
    from public.provider_categories pc
    where q is null and pc.active and pc.city_id = cid
      and (case when p_category is null then pc.is_primary else pc.category_id = p_category end)
      and (p_after_key is null or (pc.rank_key, pc.provider_id) > (p_after_key, p_after_id))
    order by pc.rank_key, pc.provider_id
    limit lim
  ), fts as (
    -- 1) búsqueda de texto (nombre, servicios, dirección) o coincidencia parcial del nombre
    select p.id as provider_id, (1 - ts_rank(p.search, tsq))::double precision as k
    from public.providers p
    where q is not null and p.status = 'active' and p.city_id = cid
      and (p.search @@ tsq or p.name ilike '%' || q || '%')
      and (p_category is null or exists (select 1 from public.provider_categories pc2 where pc2.provider_id = p.id and pc2.category_id = p_category))
    order by k, p.id
    limit 200
  ), fuzzy as (
    -- 2) si no hubo nada: tolerancia a errores de tipeo (trigramas)
    select x.provider_id, x.k from (
      select p.id as provider_id, (1 + (p.name <-> q))::double precision as k   -- índice GiST: vecinos más parecidos
      from public.providers p
      where q is not null and not exists (select 1 from fts) and p.status = 'active' and p.city_id = cid
        and (p_category is null or exists (select 1 from public.provider_categories pc2 where pc2.provider_id = p.id and pc2.category_id = p_category))
      order by p.name <-> q
      limit 50) x
    where x.k < 1.7
  ), found as (
    select * from fts union all select * from fuzzy
  ), pick as (
    select * from base
    union all
    select f.provider_id, f.k from found f
      where (p_after_key is null or (f.k, f.provider_id) > (p_after_key, p_after_id))
  )
  select p.id, p.slug, p.name, p.address, p.hue, p.photo_path, p.rating_avg, p.rating_count,
         (select array_agg(pc.category_id order by pc.is_primary desc, pc.category_id) from public.provider_categories pc where pc.provider_id = p.id),
         ms.price, ms.name,
         (select case when st.online and st.happy_on then st.happy_pct else 0::smallint end from public.provider_settings st where st.provider_id = p.id),
         public.next_free_slot(p.id),
         pick.k, p.activity
  from (select * from pick order by k, provider_id limit lim) pick
  join public.providers p on p.id = pick.provider_id
  left join lateral (select s.price, s.name from public.services s where s.provider_id = p.id and s.active
                     and (p_category is null or s.category_id = p_category) order by s.price limit 1) ms on true
  order by pick.k, p.id;
end $$;

create or replace function public.category_counts(p_city text default 'olavarria')
returns table (category_id text, providers bigint)
language sql stable security definer set search_path = public as $$
  select pc.category_id, count(*) from public.provider_categories pc
  join public.cities c on c.id = pc.city_id and c.slug = p_city
  where pc.active group by pc.category_id
  union all
  select 'todos', count(*) from public.provider_categories pc
  join public.cities c on c.id = pc.city_id and c.slug = p_city
  where pc.active and pc.is_primary
$$;

-- Ficha completa del prestador en una sola llamada.
create or replace function public.get_provider(pid bigint) returns jsonb
language sql stable security definer set search_path = public as $$
  select case when p.id is null then null else jsonb_build_object(
    'id', p.id, 'slug', p.slug, 'name', p.name, 'bio', p.bio, 'address', p.address, 'instagram', p.instagram,
    'hue', p.hue, 'photo_path', p.photo_path, 'rating_avg', p.rating_avg, 'rating_count', p.rating_count, 'followers', p.followers,
    'dni_verified', p.dni_verified, 'tz', c.tz,
    'categories', (select coalesce(jsonb_agg(pc.category_id order by pc.is_primary desc, pc.category_id), '[]') from public.provider_categories pc where pc.provider_id = p.id),
    'services', (select coalesce(jsonb_agg(jsonb_build_object('id', s.id, 'name', s.name, 'duration', s.duration_min, 'price', s.price, 'category', s.category_id,
                   'repeat_days', s.repeat_days, 'prep_note', s.prep_note, 'stamp_goal', s.stamp_goal,
                   'addons', (select coalesce(jsonb_agg(jsonb_build_object('id', a.id, 'name', a.name, 'price', a.price, 'duration', a.duration_min) order by a.sort, a.id), '[]')
                              from public.service_addons a where a.service_id = s.id and a.active)) order by s.category_id, s.sort, s.price), '[]')
                 from public.services s where s.provider_id = p.id and s.active),
    'settings', (select to_jsonb(st) from public.provider_settings st where st.provider_id = p.id),
    'hours', (select coalesce(jsonb_agg(jsonb_build_object('dow', h.dow, 'shift', h.shift, 'opens', to_char(h.opens,'HH24:MI'), 'closes', to_char(h.closes,'HH24:MI'))), '[]')
              from public.provider_hours h where h.provider_id = p.id),
    'reviews', (select coalesce(jsonb_agg(r), '[]') from (select id, author, stars, body, reply, created_at from public.reviews where provider_id = p.id order by created_at desc limit 20) r),
    'media', (select coalesce(jsonb_agg(m), '[]') from (select id, storage_path, kind, label from public.media where provider_id = p.id order by created_at desc limit 24) m),
    'following', exists (select 1 from public.follows f where f.provider_id = p.id and f.user_id = auth.uid()),
    'my_stamps', coalesce((select jsonb_object_agg(lc.service_id::text, lc.stamps) from public.loyalty_cards lc where lc.provider_id = p.id and lc.user_id = auth.uid()), '{}'::jsonb)
  ) end
  from public.providers p join public.cities c on c.id = p.city_id
  where p.id = pid and (p.status = 'active' or p.owner_id = auth.uid() or public.is_admin())
$$;

-- Horarios ocupados (sin nombres ni datos de clientes) para pintar el turnero.
drop function if exists public.provider_busy(bigint, date, date);
create or replace function public.provider_busy(pid bigint, p_from date, p_to date)
returns table (starts_at timestamptz, ends_at timestamptz, day_block boolean)
language sql stable security definer set search_path = public as $$
  -- ends_at incluye el descanso del prestador: ese tiempo tampoco se puede reservar. day_block = día bloqueado (vacaciones)
  select b.starts_at, b.busy_until, (b.source = 'block' and coalesce(b.service_name, '') like '🏖️%') from public.bookings b
  where b.provider_id = pid and b.status in ('hold','confirmed','done')
    and b.starts_at >= p_from::timestamp at time zone public.provider_tz(pid)
    and b.starts_at <  (least(p_to, p_from + 140) + 1)::timestamp at time zone public.provider_tz(pid)
  order by b.starts_at
  limit 5000
$$;

-- Vincula (o crea) la ficha del cliente en la agenda del prestador.
create or replace function public.link_client(pid bigint, uid uuid, nm text) returns void
language plpgsql security definer set search_path = public as $$
begin
  if uid is null then return; end if;
  update public.provider_clients set user_id = uid where provider_id = pid and user_id is null and lower(name) = lower(nm)
    and not exists (select 1 from public.provider_clients x where x.provider_id = pid and x.user_id = uid);
  if not exists (select 1 from public.provider_clients where provider_id = pid and user_id = uid) then
    insert into public.provider_clients (provider_id, user_id, name)
    values (pid, uid, coalesce(nm, 'Cliente') || case when exists (select 1 from public.provider_clients where provider_id = pid and lower(name) = lower(coalesce(nm,'Cliente'))) then ' (' || left(uid::text, 4) || ')' else '' end);
  end if;
end $$;

-- ---------- RESERVAR ----------
-- Crea el turno (y los repetidos) en estado 'hold' por 10 minutos mientras se paga.
-- Si el saldo TuTiempo cubre todo, queda confirmado al instante.
drop function if exists public.book_slot(bigint,timestamptz,int,int,boolean);
drop function if exists public.book_slot(bigint,timestamptz,int,int,boolean,bigint[],jsonb);
create or replace function public.book_slot(p_service bigint, p_start timestamptz, p_repeat_weeks int default 0,
                                            p_extra int default 0, p_pay text default 'mp',
                                            p_addons bigint[] default '{}', p_intake jsonb default '{}')
returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  uid uuid := auth.uid(); s record; p record; st record; tz text; nm text;
  i int; t timestamptz; lt timestamp; disc smallint; v_price int; dep int; v_fee int; v_full boolean;
  ids bigint[] := '{}'; deps int[] := '{}'; total int := 0; bal int; w int := 0; left_w int; pay int;
  sid uuid := case when coalesce(p_extra,0) > 0 then gen_random_uuid() end; bid bigint; skipped int := 0;
  ad_ids bigint[] := array(select distinct x from unnest(coalesce(p_addons,'{}')) x where x is not null);
  ad_price int := 0; ad_min int := 0; ad_json jsonb := '[]'; ad_n int := 0; dur int; v_intake jsonb := '{}';
  v_cash boolean := coalesce(p_pay,'mp') = 'cash'; v_reward boolean := coalesce(p_pay,'mp') = 'reward'; v_have int;
begin
  if uid is null then raise exception 'login_required' using errcode = '28000'; end if;
  if coalesce(p_pay,'mp') not in ('mp','cash','reward') then raise exception 'bad_pay'; end if;
  if coalesce(p_repeat_weeks,0) not in (0,1,2,3,4,6) or coalesce(p_extra,0) not between 0 and 3
     or (coalesce(p_extra,0) > 0 and coalesce(p_repeat_weeks,0) = 0) then raise exception 'bad_repeat'; end if;
  if cardinality(ad_ids) > 10 then raise exception 'bad_addon'; end if;
  select * into s from public.services where id = p_service and active;
  if s is null then raise exception 'service_not_found'; end if;
  select * into p from public.providers where id = s.provider_id and status = 'active';
  if p is null then raise exception 'provider_not_available'; end if;
  select * into st from public.provider_settings where provider_id = p.id;
  if st is null or not st.online then raise exception 'online_booking_off'; end if;
  -- anti-abuso: nadie puede "acaparar" horarios con reservas sin pagar
  if (select count(*) from public.bookings where client_id = uid and status = 'hold' and hold_expires_at > now()) >= 5 then
    raise exception 'too_many_holds';
  end if;
  if (select count(*) from public.bookings where client_id = uid and source = 'app' and status in ('hold','expired') and created_at > now() - interval '24 hours') >= 20 then
    raise exception 'too_many_attempts';
  end if;
  -- adicionales: solo los de ESTE servicio; precio y minutos salen de la base
  if cardinality(ad_ids) > 0 then
    select count(*), coalesce(sum(price),0), coalesce(sum(duration_min),0),
           coalesce(jsonb_agg(jsonb_build_object('id', id, 'name', name, 'price', price, 'min', duration_min) order by sort, id), '[]')
      into ad_n, ad_price, ad_min, ad_json
      from public.service_addons where id = any(ad_ids) and service_id = s.id and active;
    if ad_n <> cardinality(ad_ids) then raise exception 'bad_addon'; end if;
  end if;
  dur := s.duration_min + ad_min;
  if dur > 480 then raise exception 'bad_addon'; end if;
  -- preguntas previas: solo texto corto, claves simples, máximo 12
  if jsonb_typeof(coalesce(p_intake,'{}')) = 'object' then
    select coalesce(jsonb_object_agg(k, v), '{}') into v_intake from (
      select key as k, left(regexp_replace(value #>> '{}', '[[:cntrl:]]', ' ', 'g'), 200) as v
      from jsonb_each(p_intake)
      where key ~ '^[a-z_]{1,20}$' and jsonb_typeof(value) in ('string','number','boolean')
      limit 12) x;
  end if;
  tz := public.provider_tz(p.id);
  select coalesce(nullif(full_name,''),'Cliente') into nm from public.profiles where id = uid;
  perform public.expire_holds(p.id);
  v_full := false;   -- el que faltó perdió su seña: no se le cobra el total en las próximas reservas
  -- premio de la tarjeta de sellos: ese mismo servicio gratis, con SU tarjeta llena, sin repetir
  if v_reward then
    if coalesce(p_extra,0) > 0 or cardinality(ad_ids) > 0 then raise exception 'bad_repeat'; end if;
    if not st.stamps_on or s.stamp_goal is null then raise exception 'reward_not_available'; end if;
    select stamps into v_have from public.loyalty_cards where provider_id = p.id and user_id = uid and service_id = s.id for update;
    if coalesce(v_have,0) < s.stamp_goal then raise exception 'not_enough_stamps'; end if;
  end if;
  -- la seña se paga SIEMPRE con Mercado Pago; 'cash' = el resto en efectivo en el local (si el prestador lo acepta y el cliente no tiene faltas)
  if v_cash then
    if not st.cash_ok or v_full then raise exception 'cash_not_allowed'; end if;
  end if;

  for i in 0 .. coalesce(p_extra,0) loop
    t := p_start + make_interval(days => 7 * coalesce(p_repeat_weeks,0) * i);
    lt := t at time zone tz;
    if not public.slot_fits(p.id, lt, dur)
       or (i = 0 and (t < now() + make_interval(mins => st.notice_min)
                      or lt::date > (now() at time zone tz)::date + st.ahead_days - 1)) then
      if i = 0 then raise exception 'slot_not_available'; end if;
      skipped := skipped + 1; continue;
    end if;
    disc := public.happy_disc(p.id, lt);
    v_price := case when v_reward then 0 else round((s.price + ad_price) * (100 - disc) / 100.0) end;
    dep := case when v_reward then 0 when st.pay_mode = 'full' or v_full then v_price else round(v_price * st.deposit_pct / 100.0) end;
    -- comisión de TuTiempo: % del precio, la paga el cliente APARTE de la seña (el prestador recibe la seña completa)
    v_fee := case when v_reward then 0 else round(v_price * public.commission())::int end;
    begin
      insert into public.bookings (provider_id, service_id, client_id, client_name, service_name, source, status,
                                   starts_at, ends_at, buffer_min, price, discount_pct, deposit, client_fee, series_id, hold_expires_at, addons, intake, pay_method)
      values (p.id, s.id, uid, nm, s.name, 'app', 'hold', t, t + make_interval(mins => dur), st.buffer_min,
              v_price, disc, dep, v_fee, sid, now() + interval '10 minutes', ad_json, v_intake, case when v_cash then 'cash' when v_reward then 'reward' else 'mp' end)
      returning id into bid;
    exception when exclusion_violation then
      if i = 0 then raise exception 'slot_taken'; end if;
      skipped := skipped + 1; continue;
    end;
    ids := ids || bid; deps := deps || dep; total := total + dep + v_fee;
  end loop;

  -- sin saldo TuTiempo: se paga con Mercado Pago o en efectivo en el local
  if v_reward then perform public.stamp_add(p.id, uid, s.id, -s.stamp_goal, 'redeem', ids[1]); end if;
  if total - w = 0 then
    update public.bookings set status = 'confirmed', hold_expires_at = null where id = any(ids);
    perform public.link_client(p.id, uid, nm);
    perform public.notify_booking(ids[1], 'conf');
    return jsonb_build_object('status','confirmed','booking_ids', to_jsonb(ids), 'amount_due', 0, 'pay', case when v_cash then 'cash' when v_reward then 'reward' else 'mp' end,
                              'wallet_used', w, 'skipped', skipped, 'series_id', sid, 'price', v_price, 'duration', dur);
  end if;
  return jsonb_build_object('status','pending_payment','booking_ids', to_jsonb(ids), 'amount_due', total - w,
                            'wallet_used', w, 'skipped', skipped, 'series_id', sid, 'price', v_price, 'duration', dur,
                            'hold_expires_at', now() + interval '10 minutes');
end $$;

-- Libera reservas en pago que vencieron y devuelve el saldo usado.
create or replace function public.expire_holds(pid bigint default null) returns int
language plpgsql security definer set search_path = public as $$
declare r record; n int := 0;
begin
  for r in update public.bookings set status = 'expired'
           where status = 'hold' and hold_expires_at < now() and (pid is null or provider_id = pid)
           returning id, client_id, paid_wallet loop
    n := n + 1;
    if r.paid_wallet > 0 and r.client_id is not null then
      insert into public.wallet_movements (user_id, kind, amount, booking_id, note)
      values (r.client_id, 'refund', r.paid_wallet, r.id, 'Devolución: no se completó el pago');
      update public.bookings set paid_wallet = 0 where id = r.id;
    end if;
  end loop;
  return n;
end $$;

-- Lo llama SOLO la Edge Function del webhook de Mercado Pago (service_role), después de verificar el pago.
create or replace function public.confirm_payment(p_booking_ids bigint[], p_payment_id text, p_amount int)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare due int; uid uuid; pid bigint; r record; cb int; left_amt int := p_amount; pay int; total_cb int := 0; ok int := 0; failed int := 0; nm text;
begin
  if exists (select 1 from public.bookings where mp_payment_id = p_payment_id) then
    return jsonb_build_object('status','already_processed');
  end if;
  select sum(deposit + client_fee - paid_wallet), min(client_id::text)::uuid, min(provider_id), min(client_name)
    into due, uid, pid, nm from public.bookings where id = any(p_booking_ids) and status in ('hold','expired') and source = 'app';
  if due is null then raise exception 'bookings_not_found'; end if;
  if p_amount < due then raise exception 'amount_mismatch'; end if;
  for r in select * from public.bookings where id = any(p_booking_ids) order by starts_at loop
    -- pay = lo que se cobró por este turno (seña + comisión); paid_mp = la seña (del prestador); app_fee = la comisión
    pay := least(left_amt, r.deposit + r.client_fee - r.paid_wallet); left_amt := left_amt - pay;
    cb := floor(greatest(pay - r.client_fee, 0) * public.cashback_rate());
    begin
      update public.bookings set status = 'confirmed', hold_expires_at = null, paid_mp = greatest(pay - r.client_fee, 0), cashback = cb,
             app_fee = least(pay, r.client_fee),
             mp_payment_id = case when ok + failed = 0 then p_payment_id else null end
       where id = r.id;
      ok := ok + 1; total_cb := total_cb + cb;
    exception when exclusion_violation then
      -- el hold venció y otro tomó el horario: se devuelve lo pagado
      update public.bookings set status = 'cancelled_provider', paid_mp = greatest(pay - r.client_fee, 0), app_fee = least(pay, r.client_fee), refund_pending = pay where id = r.id;
      if r.paid_wallet > 0 then
        insert into public.wallet_movements (user_id, kind, amount, booking_id, note) values (uid, 'refund', r.paid_wallet, r.id, 'Devolución: el horario ya no estaba libre');
      end if;
      failed := failed + 1;
    end;
  end loop;
  if total_cb > 0 then
    insert into public.wallet_movements (user_id, kind, amount, booking_id, note)
    values (uid, 'cashback', total_cb, p_booking_ids[1], 'Cashback 5%');
  end if;
  perform public.link_client(pid, uid, nm);
  perform public.notify_booking((select min(id) from public.bookings where id = any(p_booking_ids) and status = 'confirmed'), 'conf');
  return jsonb_build_object('status','confirmed','confirmed', ok, 'refunded', failed, 'cashback', total_cb);
end $$;

-- Cliente avisa que no va: lo pagado queda para el prestador (regla de negocio). Un hold se libera y devuelve saldo.
create or replace function public.cancel_by_client(p_booking bigint) returns jsonb
language plpgsql security definer set search_path = public as $$
declare b record; waiting int;
begin
  select * into b from public.bookings where id = p_booking and client_id = auth.uid() for update;
  if b is null then raise exception 'not_found'; end if;
  if b.status = 'hold' then
    update public.bookings set status = 'expired', hold_expires_at = now() - interval '1 second' where id = b.id;
    if b.paid_wallet > 0 then
      insert into public.wallet_movements (user_id, kind, amount, booking_id, note) values (b.client_id, 'refund', b.paid_wallet, b.id, 'Devolución: reserva sin pagar');
      update public.bookings set paid_wallet = 0 where id = b.id;
    end if;
    return jsonb_build_object('status','released');
  end if;
  if b.status <> 'confirmed' or b.starts_at <= now() then raise exception 'cannot_cancel'; end if;
  update public.bookings set status = 'cancelled_client' where id = b.id;
  perform public.stamp_refund(b.id);
  select count(*) into waiting from public.waitlist
   where provider_id = b.provider_id and day = (b.starts_at at time zone public.provider_tz(b.provider_id))::date;
  return jsonb_build_object('status','cancelled','kept_by_provider', b.paid_mp + b.paid_wallet, 'waitlist', waiting);
end $$;

-- Prestador cancela: al cliente se le devuelve todo (saldo al saldo, MP queda pendiente de reembolso).
create or replace function public.cancel_by_provider(p_booking bigint) returns jsonb
language plpgsql security definer set search_path = public as $$
declare b record; bal int; rev int; waiting int;
begin
  select * into b from public.bookings where id = p_booking for update;
  if b is null or not public.owns_provider(b.provider_id) then raise exception 'not_found'; end if;
  if b.status not in ('confirmed','hold') or b.source = 'block' then raise exception 'cannot_cancel'; end if;
  update public.bookings set status = 'cancelled_provider', refund_pending = b.paid_mp + least(b.client_fee, b.app_fee), hold_expires_at = null where id = b.id;
  perform public.stamp_refund(b.id);
  if b.status = 'confirmed' then perform public.notify_booking(b.id, 'cancel'); end if;
  if b.client_id is not null then
    if b.paid_wallet > 0 then
      insert into public.wallet_movements (user_id, kind, amount, booking_id, note) values (b.client_id, 'refund', b.paid_wallet, b.id, 'Devolución: el prestador canceló');
    end if;
    if b.cashback > 0 then
      select balance into bal from public.wallets where user_id = b.client_id for update;
      rev := least(coalesce(bal,0), b.cashback);
      if rev > 0 then
        insert into public.wallet_movements (user_id, kind, amount, booking_id, note) values (b.client_id, 'reversal', -rev, b.id, 'Se descuenta el cashback del turno cancelado');
      end if;
    end if;
  end if;
  select count(*) into waiting from public.waitlist
   where provider_id = b.provider_id and day = (b.starts_at at time zone public.provider_tz(b.provider_id))::date;
  return jsonb_build_object('status','cancelled','refund_mp', b.paid_mp + least(b.client_fee, b.app_fee), 'refund_wallet', b.paid_wallet, 'waitlist', waiting);
end $$;

-- Asistió / No vino (actualiza la ficha del cliente).
create or replace function public.mark_booking(p_booking bigint, p_status text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare b record; tz text; v_st int;
begin
  if p_status not in ('done','no_show') then raise exception 'bad_status'; end if;
  select * into b from public.bookings where id = p_booking for update;
  if b is null or not public.owns_provider(b.provider_id) then raise exception 'not_found'; end if;
  if b.status <> 'confirmed' or b.source = 'block' then raise exception 'bad_state'; end if;
  if b.starts_at > now() + interval '12 hours' then raise exception 'too_early'; end if;
  tz := public.provider_tz(b.provider_id);
  update public.bookings set status = p_status where id = b.id;
  if b.client_id is not null then perform public.link_client(b.provider_id, b.client_id, b.client_name); end if;
  update public.provider_clients c set
     visits = visits + (p_status = 'done')::int,
     no_shows = no_shows + (p_status = 'no_show')::int,
     total_spent = total_spent + case when p_status = 'done' then b.price else 0 end,
     last_visit = case when p_status = 'done' then (b.starts_at at time zone tz)::date else last_visit end
   where c.provider_id = b.provider_id
     and ((b.client_id is not null and c.user_id = b.client_id) or (b.client_id is null and lower(c.name) = lower(b.client_name)));
  -- tarjeta de sellos: cada servicio atendido de un cliente de la app suma 1 (el premio no suma)
  if p_status = 'done' and b.client_id is not null and b.source = 'app' and b.pay_method <> 'reward'
     and exists (select 1 from public.provider_settings where provider_id = b.provider_id and stamps_on)
     and exists (select 1 from public.services where id = b.service_id and provider_id = b.provider_id and stamp_goal is not null) then
    v_st := public.stamp_add(b.provider_id, b.client_id, b.service_id, 1, 'earn', b.id);
  end if;
  if p_status = 'done' then perform public.notify_booking(b.id, 'rev'); end if;
  return jsonb_build_object('status', p_status, 'to_collect', greatest(b.price - b.paid_mp - b.paid_wallet, 0), 'stamps', v_st);
end $$;

create or replace function public.confirm_attendance(p_booking bigint) returns void
language sql security definer set search_path = public as $$
  update public.bookings set attendance_ok = true where id = p_booking and client_id = auth.uid() and status = 'confirmed'
$$;

-- Teléfono del prestador: solo para quien tiene un turno pago con él.
create or replace function public.provider_contact(pid bigint) returns text
language sql stable security definer set search_path = public as $$
  select pp.phone from public.provider_private pp
  where pp.provider_id = pid and (public.owns_provider(pid) or exists (
    select 1 from public.bookings b where b.provider_id = pid and b.client_id = auth.uid() and b.status in ('confirmed','done')))
$$;

create or replace function public.my_bookings() returns jsonb
language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(x order by x.starts_at desc), '[]') from (
    select b.id, b.provider_id, b.service_id, p.name as provider_name, p.address, p.hue,
           coalesce(sv.category_id, (select pc.category_id from public.provider_categories pc where pc.provider_id = p.id and pc.is_primary limit 1)) as category,
           b.service_name, b.starts_at, b.ends_at, b.status, b.price, b.discount_pct, b.deposit, b.paid_mp, b.paid_wallet,
           least(b.client_fee, b.app_fee) as client_fee, b.client_fee as fee_due, b.settle_by_provider, b.cashback, b.series_id, b.attendance_ok, b.addons, b.intake, c.tz, sv.repeat_days, sv.prep_note,
           exists (select 1 from public.reviews r where r.booking_id = b.id) as reviewed, b.pay_method, p.photo_path,
           exists (select 1 from public.loyalty_events le where le.booking_id = b.id and le.kind = 'earn') as stamped
    from public.bookings b join public.providers p on p.id = b.provider_id join public.cities c on c.id = p.city_id
    left join public.services sv on sv.id = b.service_id
    where b.client_id = auth.uid() and b.source = 'app'
    order by b.starts_at desc limit 200) x
$$;

-- ---------- Alta de prestador (todo junto, en una transacción) ----------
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
  if p_dni !~ '^[0-9]{7,8}$' then raise exception 'bad_dni'; end if;
  select id into cid from public.cities where slug = p_city;
  if cid is null then raise exception 'bad_city'; end if;
  base := trim(both '-' from regexp_replace(lower(extensions.unaccent(p_name)), '[^a-z0-9]+', '-', 'g'));
  if char_length(base) < 3 then base := 'prestador'; end if;
  base := left(base, 50); sl := base;
  while exists (select 1 from public.providers where slug = sl) loop n := n + 1; sl := base || '-' || n; end loop;
  insert into public.providers (owner_id, slug, name, address, city_id, instagram, hue, status)
  values (uid, sl, left(p_name, 80), left(p_address, 160), cid, left(p_instagram, 60), (abs(hashtext(sl)) % 360), 'pending')
  returning id into pid;
  insert into public.provider_private (provider_id, phone, dni_number) values (pid, left(p_phone, 40), p_dni);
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
   (pid,'r24',true,'{nombre}, te recordamos tu turno mañana a las {hora} en {barberia}. ¿Venís? Confirmá acá: {link}'),
   (pid,'r2',true,'¡Nos vemos a las {hora}! Si te demorás, avisá con un toque: {link}'),
   (pid,'rev',true,'¡Gracias por venir, {nombre}! ¿Nos dejás tu opinión? {link}'),
   (pid,'back',true,'{nombre}, ya te toca tu próximo turno. ¿Te reservo? Elegí tu horario: {link}'),
   (pid,'bday',false,'¡Feliz cumpleaños, {nombre}! Este mes tenés 15% off. Reservá: {link}');
  return pid;
end $$;

-- ---------- Bajas ----------
create or replace function public.provider_teardown(pid bigint) returns jsonb
language plpgsql security definer set search_path = public as $$
declare r record; n int := 0;
begin
  if pid is null or not public.owns_provider(pid) then raise exception 'not_found'; end if;
  for r in select id from public.bookings where provider_id = pid and status in ('confirmed','hold') and source = 'app' and starts_at > now() loop
    perform public.cancel_by_provider(r.id); n := n + 1;
  end loop;
  delete from public.bookings where provider_id = pid and source in ('manual','block') and starts_at > now();
  delete from public.provider_clients where provider_id = pid;
  delete from public.walkins where provider_id = pid;
  delete from public.expenses where provider_id = pid;
  delete from public.cash_closings where provider_id = pid;
  delete from public.products where provider_id = pid;
  -- la llave de Mercado Pago se borra recién cuando se hicieron todas las devoluciones (las hace mp-refunds con esa llave)
  delete from public.provider_secrets where provider_id = pid
     and not exists (select 1 from public.bookings where provider_id = pid and refund_pending > 0);
  update public.provider_private set phone = null, dni_number = null, dni_paths = '{}', mp_user_id = null, mp_connected = false where provider_id = pid;
  update public.providers set status = 'deleted', owner_id = null, updated_at = now() where id = pid;
  return jsonb_build_object('status','deleted','cancelled', n);
end $$;

create or replace function public.delete_my_provider() returns jsonb
language plpgsql security definer set search_path = public as $$
declare pid bigint := public.my_provider();
begin
  if pid is null then raise exception 'not_found'; end if;
  return public.provider_teardown(pid);
end $$;

-- Borra la llave de Mercado Pago de los prestadores eliminados cuando ya no quedan devoluciones pendientes (mp-refunds / cron).
create or replace function public.purge_deleted_secrets() returns int
language sql security definer set search_path = public as $$
  with d as (delete from public.provider_secrets s using public.providers p
             where p.id = s.provider_id and p.status = 'deleted'
               and not exists (select 1 from public.bookings b where b.provider_id = p.id and b.refund_pending > 0) returning 1)
  select count(*)::int from d
$$;

-- El cliente borra su cuenta: sus turnos futuros se cancelan (lo pagado no se devuelve) y pierde el saldo.
create or replace function public.delete_my_account() returns jsonb
language plpgsql security definer set search_path = public, auth as $$
declare uid uuid := auth.uid(); n int;
begin
  if uid is null then raise exception 'login_required'; end if;
  if public.my_provider() is not null then raise exception 'delete_provider_first'; end if;
  update public.bookings set status = case when status = 'hold' then 'expired' else 'cancelled_client' end, client_name = 'Cliente eliminado', client_phone = null
   where client_id = uid and status in ('confirmed','hold') and starts_at > now();
  get diagnostics n = row_count;
  update public.bookings set client_name = 'Cliente eliminado', client_phone = null where client_id = uid;
  update public.provider_clients set user_id = null, phone = null where user_id = uid;
  delete from auth.users where id = uid;   -- en cascada: perfil, billetera, seguidos, lista de espera
  return jsonb_build_object('status','deleted','cancelled', n);
end $$;

-- ---------- Reportes del panel ----------
create or replace function public.provider_finance(p_from date, p_to date)
returns table (day date, app int, man int, walk int, prod int)
language sql stable security definer set search_path = public as $$
  with pid as (select public.my_provider() as id), tz as (select public.provider_tz((select id from pid)) as z),
  days as (select generate_series(p_from, least(p_to, p_from + 400), interval '1 day')::date as day)
  select d.day,
    coalesce((select sum(round(b.price * (1 - public.commission())))::int from public.bookings b, tz where b.provider_id = (select id from pid)
              and b.source = 'app' and b.status = 'done' and (b.starts_at at time zone tz.z)::date = d.day), 0),
    coalesce((select sum(b.price)::int from public.bookings b, tz where b.provider_id = (select id from pid)
              and b.source = 'manual' and b.status = 'done' and (b.starts_at at time zone tz.z)::date = d.day), 0),
    coalesce((select sum(w.amount + w.tip)::int from public.walkins w, tz where w.provider_id = (select id from pid)
              and w.kind = 'service' and (w.at at time zone tz.z)::date = d.day), 0),
    coalesce((select sum(w.amount)::int from public.walkins w, tz where w.provider_id = (select id from pid)
              and w.kind = 'product' and (w.at at time zone tz.z)::date = d.day), 0)
  from days d where (select id from pid) is not null order by d.day
$$;

create or replace function public.provider_month_totals(p_year int)
returns table (month int, income int, expenses int)
language sql stable security definer set search_path = public as $$
  with f as (select * from public.provider_finance(make_date(p_year,1,1), make_date(p_year,12,31)))
  select m, coalesce((select sum(app+man+walk+prod)::int from f where extract(month from f.day) = m), 0),
         coalesce((select sum(e.amount)::int from public.expenses e where e.provider_id = public.my_provider()
                   and extract(year from e.spent_on) = p_year and extract(month from e.spent_on) = m), 0)
  from generate_series(1,12) m
$$;

-- Minutos ocupados por día y hora (para el mapa de calor de ocupación).
create or replace function public.provider_occupancy(p_from date, p_to date)
returns table (day date, hour int, busy_min int)
language sql stable security definer set search_path = public as $$
  with pid as (select public.my_provider() as id), tz as (select public.provider_tz((select id from pid)) as z),
  b as (select (bk.starts_at at time zone tz.z) as s, (bk.ends_at at time zone tz.z) as e
        from public.bookings bk, tz where bk.provider_id = (select id from pid) and bk.source <> 'block'
          and bk.status in ('confirmed','done','no_show')
          and bk.starts_at >= p_from::timestamp at time zone tz.z and bk.starts_at < (least(p_to, p_from + 400) + 1)::timestamp at time zone tz.z),
  h as (select b.*, gs as hs from b, generate_series(date_trunc('hour', b.s), b.e - interval '1 second', interval '1 hour') gs)
  select hs::date, extract(hour from hs)::int,
         sum(extract(epoch from (least(e, hs + interval '1 hour') - greatest(s, hs))) / 60)::int
  from h group by 1, 2 order by 1, 2
$$;

-- ---------- Mantenimiento (pg_cron) ----------
create or replace function public.refresh_activity() returns int
language plpgsql security definer set search_path = public as $$
declare n int;
begin
  with c as (select provider_id, count(*)::int as k from public.bookings
             where source = 'app' and status = 'done' and starts_at >= now() - interval '30 days' group by 1)
  update public.providers p set activity = coalesce(c.k, 0)
    from public.providers p2 left join c on c.provider_id = p2.id
   where p.id = p2.id and p.activity is distinct from coalesce(c.k, 0);
  get diagnostics n = row_count;
  return n;
end $$;
create or replace function public.reshuffle_providers() returns void
language plpgsql security definer set search_path = public as $$
begin
  perform public.refresh_activity();
  update public.providers set shuffle_key = random() where status = 'active';
end $$;

-- ---------- Mensajes del prestador a sus clientes ----------
-- Solo a clientes propios que tienen cuenta en la app. {nombre} se reemplaza por el nombre de cada uno.
-- Límites: 300 destinatarios por envío y 600 mensajes por día por prestador (anti-spam).
create or replace function public.send_client_messages(p_client_ids bigint[], p_body text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare pid bigint := public.my_provider(); b text := btrim(regexp_replace(coalesce(p_body,''), '[\x01-\x09\x0b-\x1f\x7f]', ' ', 'g'));
        n int := 0; today int; ids bigint[] := array(select distinct x from unnest(coalesce(p_client_ids,'{}')) x where x is not null);
begin
  if pid is null then raise exception 'not_provider'; end if;
  if char_length(b) < 2 or char_length(b) > 500 then raise exception 'bad_message'; end if;
  if cardinality(ids) = 0 or cardinality(ids) > 300 then raise exception 'bad_recipients'; end if;
  select count(*) into today from public.client_messages where provider_id = pid and created_at > now() - interval '24 hours';
  if today + cardinality(ids) > 600 then raise exception 'too_many_messages'; end if;
  insert into public.client_messages (provider_id, user_id, body)
  select pid, c.user_id, left(replace(b, '{nombre}', split_part(c.name, ' ', 1)), 600)
  from public.provider_clients c
  where c.provider_id = pid and c.id = any(ids) and c.user_id is not null;
  get diagnostics n = row_count;
  update public.provider_clients set contacted_at = now() where provider_id = pid and id = any(ids);
  return jsonb_build_object('sent', n, 'without_app', cardinality(ids) - n);
end $$;

create or replace function public.my_messages() returns jsonb
language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(x order by x.created_at desc), '[]') from (
    select m.id, m.provider_id, p.name as provider_name, p.photo_path, p.hue, m.body, m.created_at, m.read_at is not null as read, m.kind
    from public.client_messages m join public.providers p on p.id = m.provider_id
    where m.user_id = auth.uid() order by m.created_at desc limit 50) x
$$;

create or replace function public.mark_messages_read() returns void
language sql security definer set search_path = public as $$
  update public.client_messages set read_at = now() where user_id = auth.uid() and read_at is null
$$;

-- ---------- Tarjeta de sellos (una por servicio) ----------
drop function if exists public.stamp_add(bigint,uuid,int,text,bigint);
drop function if exists public.give_stamp(bigint);
drop function if exists public.redeem_stamps(bigint);
-- Interno: mueve sellos de la tarjeta de un servicio y deja el registro (no se puede llamar desde la app).
create or replace function public.stamp_add(pid bigint, uid uuid, sid bigint, d int, k text, bid bigint) returns int
language plpgsql security definer set search_path = public as $$
declare n int;
begin
  insert into public.loyalty_events (provider_id, user_id, service_id, kind, delta, booking_id) values (pid, uid, sid, k, d, bid);
  insert into public.loyalty_cards as lc (provider_id, user_id, service_id, stamps, earned, redeemed)
  values (pid, uid, sid, greatest(d, 0), case when k in ('earn','manual') then d else 0 end, 0)
  on conflict (provider_id, user_id, service_id) do update set
    stamps   = lc.stamps + d,
    earned   = lc.earned + case when k in ('earn','manual') then d else 0 end,
    redeemed = lc.redeemed + case when k = 'redeem' then -d when k = 'refund' then -d else 0 end,
    updated_at = now()
  returning stamps into n;
  return n;
end $$;

-- Interno: si se cancela un turno pagado con el premio, vuelven los sellos a esa tarjeta (una sola vez).
create or replace function public.stamp_refund(bid bigint) returns void
language plpgsql security definer set search_path = public as $$
declare e record;
begin
  select * into e from public.loyalty_events where booking_id = bid and kind = 'redeem';
  if e is null or e.service_id is null or exists (select 1 from public.loyalty_events where booking_id = bid and kind = 'refund') then return; end if;
  perform public.stamp_add(e.provider_id, e.user_id, e.service_id, -e.delta, 'refund', bid);
end $$;

-- Los servicios de las tarjetas viejas tienen que ser del mismo prestador (compatibilidad).
create or replace function public.settings_reward_check() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.stamps_reward is not null and not exists (select 1 from public.services where id = new.stamps_reward and provider_id = new.provider_id) then
    raise exception 'bad_reward';
  end if;
  if new.stamps_services is not null and exists (select 1 from unnest(new.stamps_services) x
       where not exists (select 1 from public.services s where s.id = x and s.provider_id = new.provider_id)) then
    raise exception 'bad_reward';
  end if;
  return new;
end $$;
drop trigger if exists ps_reward_check on public.provider_settings;
create trigger ps_reward_check before insert or update of stamps_reward, stamps_services on public.provider_settings
  for each row execute function public.settings_reward_check();

-- Valida que el servicio sea del prestador y tenga tarjeta.
create or replace function public.stamp_service(pid bigint, sid bigint) returns smallint
language plpgsql stable security definer set search_path = public as $$
declare g smallint;
begin
  if not exists (select 1 from public.provider_settings where provider_id = pid and stamps_on) then raise exception 'stamps_off'; end if;
  select stamp_goal into g from public.services where id = sid and provider_id = pid and active;
  if g is null then raise exception 'no_stamp_card'; end if;
  return g;
end $$;

-- Prestador: sello a mano (cliente con la app; máximo 1 por día, por cliente y por servicio).
create or replace function public.give_stamp(p_client bigint, p_service bigint) returns jsonb
language plpgsql security definer set search_path = public as $$
declare pid bigint := public.my_provider(); c record; g smallint; n int;
begin
  if pid is null then raise exception 'not_provider'; end if;
  g := public.stamp_service(pid, p_service);
  select * into c from public.provider_clients where id = p_client and provider_id = pid;
  if c is null then raise exception 'not_found'; end if;
  if c.user_id is null then raise exception 'client_without_app'; end if;
  if exists (select 1 from public.loyalty_events where provider_id = pid and user_id = c.user_id and service_id = p_service
             and kind = 'manual' and created_at > now() - interval '20 hours') then
    raise exception 'stamp_today';
  end if;
  n := public.stamp_add(pid, c.user_id, p_service, 1, 'manual', null);
  return jsonb_build_object('stamps', n, 'goal', g);
end $$;

-- Prestador: canjea el premio en el local (descuenta los sellos de esa tarjeta llena).
create or replace function public.redeem_stamps(p_client bigint, p_service bigint) returns jsonb
language plpgsql security definer set search_path = public as $$
declare pid bigint := public.my_provider(); c record; g smallint; have int; n int;
begin
  if pid is null then raise exception 'not_provider'; end if;
  g := public.stamp_service(pid, p_service);
  select * into c from public.provider_clients where id = p_client and provider_id = pid;
  if c is null or c.user_id is null then raise exception 'not_found'; end if;
  select stamps into have from public.loyalty_cards where provider_id = pid and user_id = c.user_id and service_id = p_service for update;
  if coalesce(have,0) < g then raise exception 'not_enough_stamps'; end if;
  n := public.stamp_add(pid, c.user_id, p_service, -g, 'redeem', null);
  return jsonb_build_object('stamps', n, 'goal', g);
end $$;

-- Cliente: sus tarjetas, una por servicio, con cuántas veces se lo hizo en cada una.
create or replace function public.my_stamps() returns jsonb
language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(x order by x.updated_at desc), '[]') from (
    select lc.provider_id, lc.service_id, sv.name as service_name, sv.stamp_goal, p.name as provider_name, p.photo_path, p.hue,
           lc.stamps, lc.earned, lc.redeemed, lc.updated_at, coalesce(st.stamps_on, false) and sv.stamp_goal is not null and sv.active as stamps_on,
           sv.category_id as category,
           (select count(*) from public.bookings b where b.provider_id = lc.provider_id and b.client_id = auth.uid() and b.service_id = lc.service_id and b.status = 'done')::int as done
    from public.loyalty_cards lc
    join public.providers p on p.id = lc.provider_id and p.status = 'active'
    join public.services sv on sv.id = lc.service_id
    left join public.provider_settings st on st.provider_id = lc.provider_id
    where lc.user_id = auth.uid()
    limit 200) x
$$;

-- ---------- Avisos automáticos en la app (sin WhatsApp) ----------
-- Arma el aviso con la plantilla del prestador ({nombre}, {barberia}, {dia}, {hora}, {direccion}, {link}).
-- Cada turno recibe cada aviso una sola vez (índice client_messages_once).
create or replace function public.notify_booking(bid bigint, k text) returns void
language plpgsql security definer set search_path = public as $$
declare b record; t record; p record; lt timestamp; body text;
        dias text[] := array['domingo','lunes','martes','miércoles','jueves','viernes','sábado'];
begin
  if bid is null then return; end if;
  select * into b from public.bookings where id = bid;
  if b is null or b.client_id is null or b.source <> 'app' then return; end if;
  if k = 'cancel' then
    if b.settle_by_provider then
      select true as enabled, '{barberia} tuvo que cancelar tu turno del {dia} a las {hora}. {barberia} se va a comunicar con vos para devolverte la seña ($' ||
             replace(to_char(b.paid_mp + b.paid_wallet, 'FM999,999,999'), ',', '.') || ') o pasarte el turno a otro día.' as body into t;
    else
      select true as enabled, '{barberia} tuvo que cancelar tu turno del {dia} a las {hora}.' ||
             case when b.paid_mp > 0 then ' Te devolvemos todo lo que pagaste ($' || replace(to_char(b.paid_mp + least(b.client_fee, b.app_fee), 'FM999,999,999'), ',', '.') || ').' else '' end ||
             ' Reprogramalo cuando quieras desde Mis turnos: {link}' as body into t;
    end if;
  else
    select enabled, mt.body into t from public.message_templates mt where provider_id = b.provider_id and key = k;
    if t is null or not t.enabled then return; end if;
  end if;
  select name, address, slug into p from public.providers where id = b.provider_id;
  lt := b.starts_at at time zone public.provider_tz(b.provider_id);
  body := replace(replace(replace(replace(replace(replace(t.body,
            '{nombre}', split_part(coalesce(b.client_name, ''), ' ', 1)), '{barberia}', p.name),
            '{dia}', dias[extract(dow from lt)::int + 1] || ' ' || extract(day from lt)::int || '/' || extract(month from lt)::int),
            '{hora}', to_char(lt, 'HH24:MI')), '{direccion}', coalesce(p.address, '')), '{link}', 'tutiempo.com.ar/' || p.slug);
  if k = 'rev' and exists (select 1 from public.loyalty_events where booking_id = bid and kind = 'earn') then
    body := body || ' 🎟️ Sumaste 1 sello en tu tarjeta de ' || coalesce(b.service_name, 'este servicio') || '.';
  end if;
  insert into public.client_messages (provider_id, user_id, body, kind, ref)
  values (b.provider_id, b.client_id, left(body, 600), k, bid::text) on conflict do nothing;
end $$;

-- Recordatorios (24 h y 2 h antes) y cumpleaños. Lo corre pg_cron cada 10 minutos.
create or replace function public.send_scheduled_notices() returns int
language plpgsql security definer set search_path = public as $$
declare r record; n int := 0; tz text := 'America/Argentina/Buenos_Aires';
begin
  for r in select b.id from public.bookings b
           where b.source = 'app' and b.status = 'confirmed' and b.client_id is not null
             and b.starts_at > now() + interval '2 hours' and b.starts_at <= now() + interval '24 hours' and b.created_at < b.starts_at - interval '24 hours'
             and not exists (select 1 from public.client_messages m where m.provider_id = b.provider_id and m.user_id = b.client_id and m.kind = 'r24' and m.ref = b.id::text)
           limit 5000 loop
    perform public.notify_booking(r.id, 'r24'); n := n + 1;
  end loop;
  for r in select b.id from public.bookings b
           where b.source = 'app' and b.status = 'confirmed' and b.client_id is not null
             and b.starts_at > now() and b.starts_at <= now() + interval '2 hours' and b.created_at < b.starts_at - interval '2 hours'
             and not exists (select 1 from public.client_messages m where m.provider_id = b.provider_id and m.user_id = b.client_id and m.kind = 'r2' and m.ref = b.id::text)
           limit 5000 loop
    perform public.notify_booking(r.id, 'r2'); n := n + 1;
  end loop;
  insert into public.client_messages (provider_id, user_id, body, kind, ref)
  select c.provider_id, c.user_id,
         left(replace(replace(replace(t.body, '{nombre}', split_part(c.name, ' ', 1)), '{barberia}', p.name), '{link}', 'tutiempo.com.ar/' || p.slug), 600),
         'bday', to_char(now() at time zone tz, 'YYYY')
  from public.provider_clients c
  join public.message_templates t on t.provider_id = c.provider_id and t.key = 'bday' and t.enabled
  join public.providers p on p.id = c.provider_id and p.status = 'active'
  where c.user_id is not null and c.birthday = to_char(now() at time zone tz, 'MM-DD')
  on conflict do nothing;
  return n;
end $$;

-- ---------- Bloquear días o semanas (vacaciones) ----------
-- En una sola transacción: cancela los turnos de esos días (a los de la app les llega el aviso), deja cada día bloqueado
-- y devuelve la lista de clientes cancelados con su teléfono y la seña que pagaron. TuTiempo NO devuelve la seña:
-- el prestador llama a cada cliente y se la devuelve o le da otro turno (settle_by_provider).
create or replace function public.block_days(p_from date, p_to date, p_reason text default 'Vacaciones') returns jsonb
language plpgsql security definer set search_path = public as $$
declare pid bigint := public.my_provider(); tz text; d date; o time; c time; r record; why text; lst jsonb := '[]'; nb int := 0; today date;
begin
  if pid is null then raise exception 'not_provider'; end if;
  tz := public.provider_tz(pid); today := (now() at time zone tz)::date;
  if p_from is null or p_to is null or p_to < p_from then raise exception 'bad_range'; end if;
  if p_from < today then raise exception 'past_days'; end if;
  if p_to - p_from > 92 then raise exception 'range_too_long'; end if;
  why := '🏖️ ' || left(coalesce(nullif(btrim(regexp_replace(coalesce(p_reason, ''), '[[:cntrl:]<>]', '', 'g')), ''), 'Día libre'), 40);
  for d in select g::date from generate_series(p_from, p_to, interval '1 day') g loop
    select min(opens), max(closes) into o, c from public.provider_hours where provider_id = pid and dow = extract(dow from d)::int;
    if o is null then continue; end if;                                   -- ese día no atiende
    if exists (select 1 from public.bookings where provider_id = pid and source = 'block' and coalesce(service_name, '') like '🏖️%'
               and starts_at >= d::timestamp at time zone tz and starts_at < (d + 1)::timestamp at time zone tz) then continue; end if;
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

-- Comisión de TuTiempo de un turno pagado: la que se cobró (app_fee); en turnos muy viejos, el % sobre el precio.
create or replace function public.booking_fee(b public.bookings, rate numeric) returns int
language sql immutable as $$
  select case when b.app_fee > 0 or b.client_fee > 0 then b.app_fee else least(b.paid_mp, round(b.price * rate)::int) end
$$;

-- ---------- Panel de administración (solo admins: tabla app_admins) ----------
create or replace function public.admin_stats() returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare tz text := 'America/Argentina/Buenos_Aires';
        m0 timestamptz := date_trunc('month', now() at time zone tz) at time zone tz;      -- 1° del mes (hora Argentina)
        m1 timestamptz := (date_trunc('month', now() at time zone tz) + interval '1 month') at time zone tz;
        p0 timestamptz := (date_trunc('month', now() at time zone tz) - interval '1 month') at time zone tz;
        p1 timestamptz := now() - interval '1 month';                                       -- mismo período del mes pasado
        rate numeric := public.commission(); r jsonb;
begin
  if not public.is_admin() then raise exception 'forbidden'; end if;
  with b as (select * from public.bookings where source = 'app' and starts_at >= p0 - interval '1 day' and starts_at < m1 + interval '1 day'),
  fee as (select *, case when app_fee > 0 or client_fee > 0 then app_fee else least(paid_mp, round(price * rate)::int) end as fee from b)
  select jsonb_build_object(
    'commission_pct', (select commission_pct from public.app_settings where id),
    'providers_active', (select count(*) from public.providers where status = 'active'),
    'providers_pending', (select count(*) from public.providers where status = 'pending'),
    'providers_suspended', (select count(*) from public.providers where status = 'suspended'),
    'new_providers_month', (select count(*) from public.providers where created_at >= m0 and status <> 'deleted'),
    'clients', (select count(*) from public.profiles),
    'new_clients_month', (select count(*) from public.profiles where created_at >= m0),
    'bookings_month', (select count(*) from fee where status in ('confirmed','done','no_show') and starts_at >= m0 and starts_at < m1),
    'bookings_prev', (select count(*) from fee where status in ('confirmed','done','no_show') and starts_at >= p0 and starts_at < p1),
    'gross_month', (select coalesce(sum(price),0) from fee where status in ('confirmed','done','no_show') and starts_at >= m0 and starts_at < m1),
    'gross_prev', (select coalesce(sum(price),0) from fee where status in ('confirmed','done','no_show') and starts_at >= p0 and starts_at < p1),
    'deposits_month', (select coalesce(sum(paid_mp),0) from public.bookings where source = 'app' and paid_mp > 0 and created_at >= m0),
    'commission_month', (select coalesce(sum(public.booking_fee(x, rate)),0) from public.bookings x
                          where source = 'app' and paid_mp > 0 and (status in ('confirmed','done','no_show','cancelled_client') or (status = 'cancelled_provider' and settle_by_provider)) and created_at >= m0),
    'commission_prev', (select coalesce(sum(public.booking_fee(x, rate)),0) from public.bookings x
                          where source = 'app' and paid_mp > 0 and (status in ('confirmed','done','no_show','cancelled_client') or (status = 'cancelled_provider' and settle_by_provider)) and created_at >= p0 and created_at < p1),
    'no_show_month', (select count(*) from fee where status = 'no_show' and starts_at >= m0 and starts_at < m1),
    'cancelled_month', (select count(*) from fee where status = 'cancelled_client' and starts_at >= m0 and starts_at < m1),
    'mp_missing', (select count(*) from public.providers p join public.provider_private pp on pp.provider_id = p.id where p.status = 'active' and not pp.mp_connected),
    'stamp_cards', (select count(distinct s.provider_id) from public.services s join public.provider_settings st on st.provider_id = s.provider_id and st.stamps_on where s.stamp_goal is not null and s.active),
    'by_category', (select coalesce(jsonb_object_agg(category_id, n), '{}') from (select category_id, count(*) n from public.provider_categories where active group by 1) x),
    'by_category_month', (select coalesce(jsonb_object_agg(category_id, n), '{}') from (select s.category_id, count(*) n from fee f join public.services s on s.id = f.service_id
                           where f.status in ('confirmed','done','no_show') and f.starts_at >= m0 and f.starts_at < m1 group by 1) x),
    'by_day', (select coalesce(jsonb_agg(jsonb_build_object('day', to_char(d.day, 'YYYY-MM-DD'), 'n', coalesce(x.n,0), 'gross', coalesce(x.gross,0), 'fee', coalesce(x.fee,0)) order by d.day), '[]')
               from (select g::date as day from generate_series((now() at time zone tz)::date - 29, (now() at time zone tz)::date, interval '1 day') g) d
               left join (select (starts_at at time zone tz)::date as day, count(*) n, sum(price) gross, sum(fee) fee from fee
                          where status in ('confirmed','done','no_show') group by 1) x on x.day = d.day),
    'top', (select coalesce(jsonb_agg(t order by t.activity desc, t.id), '[]') from (
              select p.id, p.name, p.activity, p.photo_path, p.hue,
                     (select array_agg(pc.category_id order by pc.is_primary desc) from public.provider_categories pc where pc.provider_id = p.id) as cats
              from public.providers p where p.status = 'active' order by p.activity desc, p.id limit 5) t)
  ) into r;
  return r;
end $$;

create or replace function public.admin_providers(p_status text default null) returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'forbidden'; end if;
  return (select coalesce(jsonb_agg(x order by x.pending desc, x.activity desc, x.created_at desc), '[]') from (
    select p.id, p.name, p.slug, p.status, p.dni_verified, p.owner_id, p.created_at, p.rating_avg, p.rating_count, p.activity, (p.status = 'pending') as pending,
           (select array_agg(pc.category_id order by pc.is_primary desc, pc.category_id) from public.provider_categories pc where pc.provider_id = p.id) as categories,
           (select count(*) from public.bookings b where b.provider_id = p.id and b.source = 'app' and b.status in ('confirmed','done') and b.starts_at >= date_trunc('month', now())) as bookings_month,
           (select pp.mp_connected from public.provider_private pp where pp.provider_id = p.id) as mp_connected,
           (select coalesce(jsonb_agg(jsonb_build_object('id', n.id, 'body', n.body, 'at', n.created_at) order by n.created_at desc), '[]')
              from (select * from public.admin_notes an where an.provider_id = p.id order by an.created_at desc limit 30) n) as notes
    from public.providers p
    where p.status <> 'deleted' and (p_status is null or p.status = p_status)
    order by (p.status = 'pending') desc, p.activity desc, p.created_at desc limit 500) x);
end $$;

create or replace function public.admin_set_provider(pid bigint, p_status text, p_verified boolean) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'forbidden'; end if;
  if p_status not in ('pending','active','suspended') then raise exception 'bad_status'; end if;
  update public.providers set status = p_status, dni_verified = coalesce(p_verified, dni_verified), updated_at = now() where id = pid and status <> 'deleted';
end $$;

create or replace function public.admin_set_commission(p_pct numeric) returns numeric
language plpgsql security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'forbidden'; end if;
  if p_pct is null or p_pct < 0 or p_pct > 30 then raise exception 'bad_commission'; end if;
  update public.app_settings set commission_pct = round(p_pct, 2), updated_at = now() where id;
  return round(p_pct, 2);
end $$;

-- ---------- Panel admin · notas privadas y baja de prestadores ----------
create or replace function public.admin_add_note(pid bigint, p_body text) returns bigint
language plpgsql security definer set search_path = public as $$
declare txt text := left(btrim(regexp_replace(coalesce(p_body, ''), '[[:cntrl:]]', ' ', 'g')), 1000); nid bigint;
begin
  if not public.is_admin() then raise exception 'forbidden'; end if;
  if txt = '' then raise exception 'empty_note'; end if;
  if not exists (select 1 from public.providers where id = pid) then raise exception 'not_found'; end if;
  if (select count(*) from public.admin_notes where provider_id = pid) >= 500 then raise exception 'too_many_notes'; end if;
  insert into public.admin_notes (provider_id, author, body) values (pid, auth.uid(), txt) returning id into nid;
  return nid;
end $$;

create or replace function public.admin_delete_note(p_id bigint) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'forbidden'; end if;
  delete from public.admin_notes where id = p_id;
end $$;

-- El admin elimina un prestador: se cancelan sus turnos futuros (a los clientes se les devuelve todo y les llega el aviso),
-- deja de aparecer y su cuenta queda sin panel. No se puede deshacer.
create or replace function public.admin_delete_provider(pid bigint) returns jsonb
language plpgsql security definer set search_path = public as $$
declare r jsonb;
begin
  if not public.is_admin() then raise exception 'forbidden'; end if;
  if not exists (select 1 from public.providers where id = pid and status <> 'deleted') then raise exception 'not_found'; end if;
  r := public.provider_teardown(pid);
  insert into public.admin_notes (provider_id, author, body) values (pid, auth.uid(), 'Eliminado por el administrador.');
  return r;
end $$;

-- ---------- Panel admin · balance de TuTiempo (mes a mes y año a año) ----------
-- Números en vivo de un mes (hora Argentina). Cuenta lo cobrado por Mercado Pago que no se devolvió.
create or replace function public.admin_month_live(m date) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare tz text := 'America/Argentina/Buenos_Aires'; rate numeric := public.commission();
        m0 date := make_date(extract(year from m)::int, extract(month from m)::int, 1); m1 date; r jsonb;
begin
  m1 := (m0 + interval '1 month')::date;
  with b as (select x.*, public.booking_fee(x, rate) fee from public.bookings x
             where x.source = 'app' and x.paid_mp > 0 and (x.status in ('confirmed','done','no_show','cancelled_client') or (x.status = 'cancelled_provider' and x.settle_by_provider))
               and x.created_at >= (m0::timestamp at time zone tz) and x.created_at < (m1::timestamp at time zone tz))
  select jsonb_build_object(
    'bookings',   (select count(*) from b),
    'charged',    (select coalesce(sum(paid_mp + case when client_fee > 0 then fee else 0 end), 0) from b),
    'deposits',   (select coalesce(sum(paid_mp - case when client_fee > 0 then 0 else fee end), 0) from b),
    'commission', (select coalesce(sum(fee), 0) from b),
    'expenses',   (select coalesce(sum(amount), 0) from public.admin_expenses where day >= m0 and day < m1)) into r;
  return r;
end $$;

create or replace function public.admin_finance(p_year int) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare today date := (now() at time zone 'America/Argentina/Buenos_Aires')::date; y int := coalesce(p_year, extract(year from today)::int);
        ms jsonb := '[]'; m date; cj jsonb; v jsonb; ycl timestamptz;
begin
  if not public.is_admin() then raise exception 'forbidden'; end if;
  if y < 2024 or y > 2100 then raise exception 'bad_year'; end if;
  for m in select g::date from generate_series(make_date(y, 1, 1), make_date(y, 12, 1), interval '1 month') g loop
    select to_jsonb(ac) into cj from public.admin_closings ac where kind = 'month' and period = m;
    v := case when cj is not null then jsonb_build_object('bookings', cj->'bookings', 'charged', cj->'charged', 'deposits', cj->'deposits',
                                                          'commission', cj->'commission', 'expenses', cj->'expenses')
              when m > today then jsonb_build_object('bookings', 0, 'charged', 0, 'deposits', 0, 'commission', 0, 'expenses', 0)
              else public.admin_month_live(m) end;
    ms := ms || (v || jsonb_build_object('month', to_char(m, 'YYYY-MM'), 'closed_at', cj->'closed_at',
                                         'state', case when cj is not null then 'closed' when m > today then 'future'
                                                       when (m + interval '1 month')::date > today then 'open' else 'ended' end));
  end loop;
  select closed_at into ycl from public.admin_closings where kind = 'year' and period = make_date(y, 1, 1);
  return jsonb_build_object('year', y, 'months', ms, 'year_closed_at', ycl, 'can_close_year', make_date(y + 1, 1, 1) <= today,
    'expenses', (select coalesce(jsonb_agg(jsonb_build_object('id', id, 'day', to_char(day, 'YYYY-MM-DD'), 'concept', concept, 'amount', amount) order by day desc, id desc), '[]')
                 from public.admin_expenses where day >= make_date(y, 1, 1) and day < make_date(y + 1, 1, 1)),
    'years', (select coalesce(jsonb_agg(jsonb_build_object('year', extract(year from period)::int, 'commission', commission, 'expenses', expenses,
                                                           'bookings', bookings, 'closed_at', closed_at) order by period), '[]')
              from public.admin_closings where kind = 'year'));
end $$;

-- Cerrar un mes (cuando terminó) o un año (cuando terminó: cierra también sus meses abiertos).
create or replace function public.admin_close(p_kind text, p_period date) returns void
language plpgsql security definer set search_path = public as $$
declare today date := (now() at time zone 'America/Argentina/Buenos_Aires')::date; m0 date := date_trunc('month', p_period)::date; m date; v jsonb;
begin
  if not public.is_admin() then raise exception 'forbidden'; end if;
  if p_kind = 'month' then
    if (m0 + interval '1 month')::date > today then raise exception 'period_not_over'; end if;
    if exists (select 1 from public.admin_closings where kind = 'month' and period = m0) then raise exception 'already_closed'; end if;
    v := public.admin_month_live(m0);
    insert into public.admin_closings (kind, period, bookings, charged, deposits, commission, expenses, closed_by)
    values ('month', m0, (v->>'bookings')::int, (v->>'charged')::bigint, (v->>'deposits')::bigint, (v->>'commission')::bigint, (v->>'expenses')::bigint, auth.uid());
  elsif p_kind = 'year' then
    m0 := date_trunc('year', p_period)::date;
    if (m0 + interval '1 year')::date > today then raise exception 'period_not_over'; end if;
    if exists (select 1 from public.admin_closings where kind = 'year' and period = m0) then raise exception 'already_closed'; end if;
    for m in select g::date from generate_series(m0, (m0 + interval '11 months')::date, interval '1 month') g loop
      if not exists (select 1 from public.admin_closings where kind = 'month' and period = m) then
        v := public.admin_month_live(m);
        insert into public.admin_closings (kind, period, bookings, charged, deposits, commission, expenses, closed_by)
        values ('month', m, (v->>'bookings')::int, (v->>'charged')::bigint, (v->>'deposits')::bigint, (v->>'commission')::bigint, (v->>'expenses')::bigint, auth.uid());
      end if;
    end loop;
    insert into public.admin_closings (kind, period, bookings, charged, deposits, commission, expenses, closed_by)
    select 'year', m0, sum(bookings), sum(charged), sum(deposits), sum(commission), sum(expenses), auth.uid()
      from public.admin_closings where kind = 'month' and period >= m0 and period < (m0 + interval '1 year')::date;
  else raise exception 'bad_kind'; end if;
end $$;

create or replace function public.admin_reopen(p_kind text, p_period date) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'forbidden'; end if;
  if p_kind = 'month' then
    if exists (select 1 from public.admin_closings where kind = 'year' and period = date_trunc('year', p_period)::date) then raise exception 'year_closed'; end if;
    delete from public.admin_closings where kind = 'month' and period = date_trunc('month', p_period)::date;
  elsif p_kind = 'year' then
    delete from public.admin_closings where kind = 'year' and period = date_trunc('year', p_period)::date;
  else raise exception 'bad_kind'; end if;
end $$;

-- Gastos de TuTiempo (no se pueden tocar en un mes cerrado)
create or replace function public.admin_add_expense(p_day date, p_concept text, p_amount int) returns bigint
language plpgsql security definer set search_path = public as $$
declare today date := (now() at time zone 'America/Argentina/Buenos_Aires')::date; nid bigint;
        txt text := left(btrim(regexp_replace(coalesce(p_concept, ''), '[[:cntrl:]<>]', '', 'g')), 80);
begin
  if not public.is_admin() then raise exception 'forbidden'; end if;
  if p_day is null or p_day > today + 31 or p_day < make_date(2024, 1, 1) then raise exception 'bad_day'; end if;
  if txt = '' then raise exception 'empty_concept'; end if;
  if p_amount is null or p_amount < 1 or p_amount > 2000000000 then raise exception 'bad_amount'; end if;
  if exists (select 1 from public.admin_closings where kind = 'month' and period = date_trunc('month', p_day)::date) then raise exception 'month_closed'; end if;
  insert into public.admin_expenses (day, concept, amount, created_by) values (p_day, txt, p_amount, auth.uid()) returning id into nid;
  return nid;
end $$;

create or replace function public.admin_delete_expense(p_id bigint) returns void
language plpgsql security definer set search_path = public as $$
declare d date;
begin
  if not public.is_admin() then raise exception 'forbidden'; end if;
  select day into d from public.admin_expenses where id = p_id;
  if d is null then return; end if;
  if exists (select 1 from public.admin_closings where kind = 'month' and period = date_trunc('month', d)::date) then raise exception 'month_closed'; end if;
  delete from public.admin_expenses where id = p_id;
end $$;

-- ---------- Permisos de ejecución ----------
-- Cierre total: ninguna función se puede llamar desde la app salvo las de esta lista.
revoke execute on all functions in schema public from public, anon, authenticated;
grant execute on function public.is_admin(), public.my_provider(), public.owns_provider(bigint) to anon, authenticated;
grant execute on function public.commission() to anon, authenticated, service_role;
grant execute on function public.list_providers(text,text,text,double precision,bigint,int), public.category_counts(text),
  public.get_provider(bigint), public.provider_busy(bigint,date,date), public.next_free_slot(bigint,int)
  to anon, authenticated;
grant execute on function public.book_slot(bigint,timestamptz,int,int,text,bigint[],jsonb), public.cancel_by_client(bigint),
  public.cancel_by_provider(bigint), public.mark_booking(bigint,text),
  public.my_bookings(), public.send_client_messages(bigint[],text), public.my_messages(), public.mark_messages_read(),
  public.give_stamp(bigint,bigint), public.redeem_stamps(bigint,bigint), public.my_stamps(), public.block_days(date,date,text),
  public.admin_stats(), public.admin_providers(text), public.admin_set_provider(bigint,text,boolean), public.admin_set_commission(numeric),
  public.admin_add_note(bigint,text), public.admin_delete_note(bigint), public.admin_delete_provider(bigint), public.admin_finance(int),
  public.admin_close(text,date), public.admin_reopen(text,date), public.admin_add_expense(date,text,int), public.admin_delete_expense(bigint), public.register_provider(text,text,text[],text,text,text,text),
  public.delete_my_provider(), public.delete_my_account(), public.provider_finance(date,date),
  public.provider_month_totals(int), public.provider_occupancy(date,date)
  to authenticated;
-- confirm_payment, expire_holds, reshuffle_providers, link_client: solo service_role / cron.
revoke execute on function public.confirm_payment(bigint[],text,int), public.expire_holds(bigint),
  public.reshuffle_providers(), public.link_client(bigint,uuid,text), public.refresh_provider_search(bigint)
  from public, anon, authenticated;
grant execute on function public.confirm_payment(bigint[],text,int), public.expire_holds(bigint), public.reshuffle_providers(), public.purge_deleted_secrets(),
  public.refresh_activity(), public.send_scheduled_notices()
  to service_role;

-- ===================== 20261001000005_storage_seed.sql =====================
-- =====================================================================
-- TuTiempo · 0005 · Archivos (Storage), datos base y tareas programadas
-- =====================================================================
set search_path = public, extensions;

-- Fotos y videos de trabajos: lectura pública, escritura solo del dueño en su carpeta /<provider_id>/...
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('media', 'media', true, 15728640, array['image/jpeg','image/png','image/webp','video/mp4','video/quicktime'])
on conflict (id) do nothing;
-- DNI: privado. Sube el dueño en /<user_id>/..., lo ve solo un admin.
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('dni', 'dni', false, 8388608, array['image/jpeg','image/png','image/webp','application/pdf'])
on conflict (id) do nothing;

drop policy if exists media_upload on storage.objects;
create policy media_upload on storage.objects for insert to authenticated
  with check (bucket_id = 'media' and (storage.foldername(name))[1] = public.my_provider()::text);
drop policy if exists media_remove on storage.objects;
create policy media_remove on storage.objects for delete to authenticated
  using (bucket_id = 'media' and (storage.foldername(name))[1] = public.my_provider()::text);
drop policy if exists media_public on storage.objects;
create policy media_public on storage.objects for select using (bucket_id = 'media');
drop policy if exists dni_upload on storage.objects;
create policy dni_upload on storage.objects for insert to authenticated
  with check (bucket_id = 'dni' and (storage.foldername(name))[1] = auth.uid()::text);
drop policy if exists dni_admin on storage.objects;
create policy dni_admin on storage.objects for select to authenticated
  using (bucket_id = 'dni' and public.is_admin());

-- Ciudad y rubros
insert into public.cities (slug, name) values ('olavarria', 'Olavarría') on conflict (slug) do nothing;
insert into public.categories (id, slug, name, sort) values
  ('b','barberias','Barberías',1), ('p','peluquerias','Peluquerías',2), ('m','masajes','Masajes',3),
  ('l','pestanas','Pestañas',4), ('u','unas','Uñas',5), ('d','depilacion','Depilación',6)
on conflict (id) do update set name = excluded.name, sort = excluded.sort;

-- Tareas programadas (requiere activar la extensión pg_cron en Supabase → Database → Extensions).
-- Si pg_cron no está activo, este bloque no hace nada y se puede correr después.
do $$ begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    perform cron.schedule('tt-expire-holds', '* * * * *', 'select public.expire_holds(null)');
    perform cron.schedule('tt-reshuffle', '5 3 * * *', 'select public.reshuffle_providers(); select public.purge_deleted_secrets();');   -- también recalcula la actividad
    perform cron.schedule('tt-notices', '*/10 * * * *', 'select public.send_scheduled_notices()'); -- recordatorios y cumpleaños en la app
  end if;
end $$;

-- ---------- Fotos de perfil (clientes y prestadores) ----------
-- Público para mostrarlas; cada usuario solo escribe en su carpeta (su id). Solo imágenes, máximo 2 MB.
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('avatars', 'avatars', true, 2097152, array['image/jpeg','image/png','image/webp'])
on conflict (id) do update set public = true, file_size_limit = 2097152, allowed_mime_types = array['image/jpeg','image/png','image/webp'];
drop policy if exists avatars_public on storage.objects;
create policy avatars_public on storage.objects for select using (bucket_id = 'avatars');
drop policy if exists avatars_upload on storage.objects;
create policy avatars_upload on storage.objects for insert to authenticated
  with check (bucket_id = 'avatars' and (storage.foldername(name))[1] = auth.uid()::text and name ~ '^[0-9a-f-]{36}/[A-Za-z0-9._-]{1,80}$');
drop policy if exists avatars_remove on storage.objects;
create policy avatars_remove on storage.objects for delete to authenticated
  using (bucket_id = 'avatars' and (storage.foldername(name))[1] = auth.uid()::text);

-- ===================== 20261001000006_mercadopago.sql =====================
-- =====================================================================
-- TuTiempo · 0006 · Soporte para Mercado Pago (OAuth de prestadores)
-- Solo lo usan las Edge Functions con service_role. Sin políticas = nadie más lo ve.
-- =====================================================================
create table if not exists public.mp_oauth_states (
  state       text primary key,
  provider_id bigint not null references public.providers(id) on delete cascade,
  created_at  timestamptz not null default now()
);
alter table public.mp_oauth_states enable row level security;
revoke all on public.mp_oauth_states from anon, authenticated;

-- v31: PKCE (código verificador por cada intento de conexión; solo lo leen las Edge Functions)
alter table public.mp_oauth_states add column if not exists code_verifier text;

-- ===================== 20261023044614_slugs_reservados.sql =====================
-- =====================================================================
-- TuTiempo · Bloque B · Slugs reservados
-- Las direcciones de la app (/panel, /admin, /cuenta…) no pueden ser el slug de un prestador. La lista es la misma que
-- src/lib/rutas.js (RESERVED_SLUGS); pruebas/test_db.py verifica que coincidan.
-- No cambia ningún dato: los prestadores que ya tengan un slug reservado siguen igual (la app los muestra en /p/<id>).
-- =====================================================================
create or replace function public.reserved_slugs() returns text[]
language sql immutable set search_path = public as $$
  select array[
    'admin', 'api', 'assets', 'auth', 'ayuda', 'blog', 'buscar', 'contacto',
    'crear-cuenta', 'cuenta', 'demo', 'fonts', 'functions', 'ingresar', 'legal', 'login',
    'manifest', 'mis-turnos', 'nueva-contrasena', 'p', 'panel', 'prestadores', 'privacidad', 'registro',
    'reservar', 'rubro', 'sitemap', 'soporte', 'sumate', 'terminos', 'turno', 'turnos',
    'vendor', 'www'
  ]::text[]
$$;

create or replace function public.is_reserved_slug(p_slug text) returns boolean
language sql immutable set search_path = public as $$
  select lower(coalesce(p_slug, '')) = any(public.reserved_slugs())
$$;

revoke execute on function public.reserved_slugs(), public.is_reserved_slug(text) from public;
grant execute on function public.reserved_slugs(), public.is_reserved_slug(text) to anon, authenticated;

-- Alta de prestador: igual que en 0004, salvo que saltea los slugs reservados.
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
  if p_dni !~ '^[0-9]{7,8}$' then raise exception 'bad_dni'; end if;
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
  insert into public.provider_private (provider_id, phone, dni_number) values (pid, left(p_phone, 40), p_dni);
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
   (pid,'r24',true,'{nombre}, te recordamos tu turno mañana a las {hora} en {barberia}. ¿Venís? Confirmá acá: {link}'),
   (pid,'r2',true,'¡Nos vemos a las {hora}! Si te demorás, avisá con un toque: {link}'),
   (pid,'rev',true,'¡Gracias por venir, {nombre}! ¿Nos dejás tu opinión? {link}'),
   (pid,'back',true,'{nombre}, ya te toca tu próximo turno. ¿Te reservo? Elegí tu horario: {link}'),
   (pid,'bday',false,'¡Feliz cumpleaños, {nombre}! Este mes tenés 15% off. Reservá: {link}');
  return pid;
end $$;

-- El alta directa en la tabla (permitida al dueño, ver 0003) tampoco puede usar un slug reservado.
-- "not valid": no revisa las filas que ya existen (no se toca ningún dato), solo las nuevas.
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'providers_slug_not_reserved') then
    alter table public.providers add constraint providers_slug_not_reserved check (not public.is_reserved_slug(slug)) not valid;
  end if;
end $$;

do $$ declare r record; begin
  for r in select id, slug from public.providers where public.is_reserved_slug(slug) loop
    raise notice 'Prestador % tiene el slug reservado "%": la app lo muestra en /p/%', r.id, r.slug, r.id;
  end loop;
end $$;

-- ===================== 20261023185552_slugs_reservados_trigger.sql =====================
-- =====================================================================
-- TuTiempo · Bloque 1 · Slugs reservados con trigger (reemplaza el check de 20261023044614)
-- Un check "not valid" no revisa las filas viejas al crearse, pero Postgres lo vuelve a revisar en cada UPDATE de la
-- fila, aunque no cambie el slug: un prestador que ya tuviera un slug reservado no podría actualizar su puntaje,
-- seguidores ni actividad. El trigger mira el slug solo cuando se crea o se cambia.
-- No cambia ningún dato.
-- =====================================================================
create or replace function public.providers_slug_not_reserved() returns trigger
language plpgsql set search_path = public as $$
begin
  if (tg_op = 'INSERT' or new.slug is distinct from old.slug) and public.is_reserved_slug(new.slug) then
    raise exception 'reserved_slug' using errcode = 'check_violation', detail = new.slug;
  end if;
  return new;
end $$;
revoke execute on function public.providers_slug_not_reserved() from public;

drop trigger if exists providers_slug_not_reserved on public.providers;
create trigger providers_slug_not_reserved before insert or update of slug on public.providers
  for each row execute function public.providers_slug_not_reserved();

alter table public.providers drop constraint if exists providers_slug_not_reserved;

-- ===================== 20261023215124_cobros.sql =====================
-- =====================================================================
-- TuTiempo · Bloque 1 · Cobros sin plata en el limbo (H01 a H05, H23; decisiones D15 a D21)
-- - mp_accounts: una llave de Mercado Pago por prestador y cuenta. Solo la "active" crea cobros; las demás quedan
--   para devoluciones y consultas hasta que no hagan falta (después se borran solas).
-- - payments: cada pago aprobado, con la cuenta que lo cobró y lo que respondió Mercado Pago. payment_bookings: lo
--   que se cobró por cada turno. refunds: cada devolución, con sus intentos.
-- - confirm_payment nunca falla ante un pago aprobado: confirma lo que se puede y lo demás queda para devolver o
--   para revisar, siempre ligado al pago.
-- No borra datos: provider_secrets queda intacta y sin uso (D21); se copia a mp_accounts.
-- =====================================================================
set search_path = public, extensions;

-- ---------- Estado nuevo del turno: el pago se devolvió (o hubo contracargo) desde Mercado Pago (D17, D18) ----------
alter table public.bookings drop constraint if exists bookings_status_check;
alter table public.bookings add constraint bookings_status_check
  check (status in ('hold','confirmed','done','no_show','cancelled_client','cancelled_provider','cancelled_refunded','expired'));

-- ---------- Cuentas de Mercado Pago (llaves) ----------
create table if not exists public.mp_accounts (
  id              bigint generated always as identity primary key,
  provider_id     bigint not null references public.providers(id) on delete cascade,
  mp_user_id      text check (char_length(mp_user_id) between 1 and 40),   -- null: cuenta de antes del Bloque 1 sin id
  status          text not null default 'active' check (status in ('active','refunds_only','purged')),
  access_token    text,
  refresh_token   text,
  expires_at      timestamptz,
  connected_at    timestamptz not null default now(),
  disconnected_at timestamptz,
  purged_at       timestamptz,
  refreshed_at    timestamptz,
  last_error      text check (char_length(last_error) <= 300),
  legacy          boolean not null default false,   -- copiada de provider_secrets (antes del Bloque 1)
  unique (provider_id, mp_user_id)
);
-- una sola cuenta que cobra por prestador
create unique index if not exists mp_accounts_one_active on public.mp_accounts (provider_id) where status = 'active';
create index if not exists mp_accounts_expiring on public.mp_accounts (expires_at) where status <> 'purged';
alter table public.mp_accounts enable row level security;
revoke all on public.mp_accounts from public, anon, authenticated;
grant select, insert, update on public.mp_accounts to service_role;

-- Las llaves de antes del Bloque 1 (provider_secrets) se copian una sola vez; provider_secrets no se toca (D21).
insert into public.mp_accounts (provider_id, mp_user_id, status, access_token, refresh_token, expires_at, disconnected_at, legacy)
select s.provider_id, nullif(pp.mp_user_id, ''),
       case when coalesce(pp.mp_connected, false) and p.status <> 'deleted' then 'active' else 'refunds_only' end,
       s.mp_access_token, s.mp_refresh_token, s.mp_expires_at,
       case when coalesce(pp.mp_connected, false) and p.status <> 'deleted' then null else now() end, true
from public.provider_secrets s
join public.providers p on p.id = s.provider_id
left join public.provider_private pp on pp.provider_id = s.provider_id
where s.mp_access_token is not null
  and not exists (select 1 from public.mp_accounts a where a.provider_id = s.provider_id);

-- provider_private.mp_connected y mp_user_id reflejan la cuenta que cobra (los leen el panel y el admin)
create or replace function public.mp_accounts_sync() returns trigger
language plpgsql security definer set search_path = public as $$
declare pid bigint := coalesce(new.provider_id, old.provider_id);
begin
  update public.provider_private pp set
    mp_connected = exists (select 1 from public.mp_accounts a where a.provider_id = pid and a.status = 'active'),
    mp_user_id = coalesce((select a.mp_user_id from public.mp_accounts a where a.provider_id = pid and a.status = 'active'), pp.mp_user_id)
  where pp.provider_id = pid;
  return null;
end $$;
drop trigger if exists mp_accounts_sync on public.mp_accounts;
create trigger mp_accounts_sync after insert or update of status, mp_user_id or delete on public.mp_accounts
  for each row execute function public.mp_accounts_sync();

-- ¿Puede cobrar hoy? (cuenta activa con llave vigente). No expone datos de la cuenta.
create or replace function public.provider_can_charge(pid bigint) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.mp_accounts a where a.provider_id = pid and a.status = 'active'
                 and a.access_token is not null and (a.expires_at is null or a.expires_at > now()))
$$;

-- ---------- Pagos ----------
create table if not exists public.payments (
  id                 bigint generated always as identity primary key,
  mp_payment_id      text not null unique check (char_length(mp_payment_id) between 1 and 40),
  provider_id        bigint references public.providers(id) on delete restrict,
  mp_account_id      bigint references public.mp_accounts(id) on delete restrict,   -- la cuenta que cobró
  collector_id       text check (char_length(collector_id) <= 40),                  -- lo que informó Mercado Pago
  client_id          uuid references auth.users(id) on delete set null,
  booking_ids        bigint[] not null default '{}',     -- lo que vino en external_reference
  amount             integer not null check (amount >= 0),
  fee_expected       integer not null default 0 check (fee_expected >= 0),   -- comisión calculada por la base
  fee_mp             integer check (fee_mp >= 0),                            -- la que informó Mercado Pago (application_fee)
  refunded_mp        integer not null default 0 check (refunded_mp >= 0),    -- lo devuelto según Mercado Pago
  mp_status          text not null default 'approved' check (mp_status in ('approved','refunded','cancelled','charged_back','in_mediation')),
  mp_status_detail   text check (char_length(mp_status_detail) <= 60),
  outcome            text not null default 'confirmed' check (outcome in ('confirmed','partial','refund','review')),
  review_reasons     text[] not null default '{}',
  review_resolved_at timestamptz,
  review_resolved_by uuid references auth.users(id) on delete set null,
  review_note        text check (char_length(review_note) <= 500),
  mp_responses       jsonb not null default '[]' check (jsonb_typeof(mp_responses) = 'array'),   -- últimas consultas a MP, sin datos de tarjeta
  created_at         timestamptz not null default now(),
  updated_at         timestamptz not null default now()
);
create index if not exists payments_provider on public.payments (provider_id, created_at desc);
create index if not exists payments_client on public.payments (client_id, created_at desc) where client_id is not null;
create index if not exists payments_account on public.payments (mp_account_id, created_at desc);
create index if not exists payments_review on public.payments (created_at) where outcome = 'review' and review_resolved_at is null;

-- Lo que se cobró por cada turno de un pago (seña + comisión): el tope de lo que se le puede devolver.
create table if not exists public.payment_bookings (
  payment_id bigint not null references public.payments(id) on delete restrict,
  booking_id bigint not null references public.bookings(id) on delete restrict,
  amount     integer not null check (amount >= 0),
  fee        integer not null default 0 check (fee >= 0),
  result     text not null check (result in ('confirmed','refund')),
  reason     text check (char_length(reason) <= 40),
  primary key (payment_id, booking_id)
);
create index if not exists payment_bookings_booking on public.payment_bookings (booking_id);

alter table public.bookings add column if not exists payment_id bigint references public.payments(id) on delete restrict;
create index if not exists bookings_payment on public.bookings (payment_id) where payment_id is not null;

-- ---------- Devoluciones ----------
create table if not exists public.refunds (
  id               bigint generated always as identity primary key,
  payment_id       bigint references public.payments(id) on delete restrict,
  booking_id       bigint references public.bookings(id) on delete restrict,
  provider_id      bigint references public.providers(id) on delete restrict,
  mp_payment_id    text check (char_length(mp_payment_id) <= 40),   -- el de payments o, en turnos viejos, bookings.mp_payment_id
  mp_account_id    bigint references public.mp_accounts(id) on delete restrict,   -- la cuenta que cobró
  amount           integer not null check (amount > 0),
  reason           text not null check (reason in ('provider_cancelled','slot_taken','booking_unavailable','amount_short','unknown_booking')),
  status           text not null default 'pending' check (status in ('pending','done','failed','resolved','cancelled')),
  attempts         smallint not null default 0,
  first_attempt_at timestamptz,
  last_attempt_at  timestamptz,
  next_attempt_at  timestamptz not null default now(),
  last_error       text check (char_length(last_error) <= 300),
  mp_refund_id     text check (char_length(mp_refund_id) <= 40),
  done_at          timestamptz,
  resolved_at      timestamptz,
  resolved_by      uuid references auth.users(id) on delete set null,
  resolved_note    text check (char_length(resolved_note) <= 500),
  created_at       timestamptz not null default now(),
  check (payment_id is not null or booking_id is not null)
);
create index if not exists refunds_due on public.refunds (next_attempt_at) where status = 'pending';
create index if not exists refunds_payment on public.refunds (payment_id);
create index if not exists refunds_booking on public.refunds (booking_id);
create index if not exists refunds_account on public.refunds (mp_account_id) where status in ('pending','failed');

-- Nunca devolver más de lo cobrado: ni más que el pago, ni más que lo cobrado por cada turno.
-- Cuentan todas menos las anuladas ('cancelled'): una fallida se puede reintentar y una resuelta a mano ya se arregló.
create or replace function public.refunds_cap() returns trigger
language plpgsql security definer set search_path = public as $$
declare cap int; used int;
begin
  if new.status = 'cancelled' then return new; end if;
  if new.payment_id is not null then
    perform 1 from public.payments where id = new.payment_id for update;
    select amount into cap from public.payments where id = new.payment_id;
    select coalesce(sum(amount), 0) into used from public.refunds
     where payment_id = new.payment_id and status <> 'cancelled' and id is distinct from new.id;
    if used + new.amount > cap then raise exception 'refund_exceeds_payment' using errcode = 'check_violation'; end if;
    if new.booking_id is not null then
      select amount into cap from public.payment_bookings where payment_id = new.payment_id and booking_id = new.booking_id;
      select coalesce(sum(amount), 0) into used from public.refunds
       where payment_id = new.payment_id and booking_id = new.booking_id and status <> 'cancelled' and id is distinct from new.id;
      if cap is null or used + new.amount > cap then raise exception 'refund_exceeds_booking' using errcode = 'check_violation'; end if;
    end if;
  else
    -- turno de antes del Bloque 1: el tope es lo que se cobró por ese turno
    perform 1 from public.bookings where id = new.booking_id for update;
    select paid_mp + app_fee into cap from public.bookings where id = new.booking_id;
    select coalesce(sum(amount), 0) into used from public.refunds
     where booking_id = new.booking_id and payment_id is null and status <> 'cancelled' and id is distinct from new.id;
    if cap is null or used + new.amount > cap then raise exception 'refund_exceeds_booking' using errcode = 'check_violation'; end if;
  end if;
  return new;
end $$;
drop trigger if exists refunds_cap on public.refunds;
create trigger refunds_cap before insert or update of amount, status, payment_id, booking_id on public.refunds
  for each row execute function public.refunds_cap();

-- RLS: el cliente ve los suyos, el prestador los de su agenda, el admin todo. Solo escriben las funciones del servidor.
alter table public.payments enable row level security;
alter table public.payment_bookings enable row level security;
alter table public.refunds enable row level security;
revoke all on public.payments, public.payment_bookings, public.refunds from public, anon, authenticated;
grant select (id, mp_payment_id, provider_id, client_id, booking_ids, amount, fee_expected, refunded_mp, mp_status, outcome, created_at)
  on public.payments to authenticated;
grant select on public.payment_bookings to authenticated;
grant select (id, payment_id, booking_id, provider_id, amount, reason, status, done_at, created_at) on public.refunds to authenticated;
grant select, insert, update on public.payments, public.payment_bookings, public.refunds to service_role;
drop policy if exists payments_read on public.payments;
create policy payments_read on public.payments for select to authenticated
  using (client_id = (select auth.uid()) or provider_id = (select public.my_provider()) or (select public.is_admin()));
drop policy if exists payment_bookings_read on public.payment_bookings;
create policy payment_bookings_read on public.payment_bookings for select to authenticated
  using (exists (select 1 from public.payments p where p.id = payment_id
                 and (p.client_id = (select auth.uid()) or p.provider_id = (select public.my_provider()) or (select public.is_admin()))));
drop policy if exists refunds_read on public.refunds;
create policy refunds_read on public.refunds for select to authenticated
  using (provider_id = (select public.my_provider()) or (select public.is_admin())
         or exists (select 1 from public.bookings b where b.id = booking_id and b.client_id = (select auth.uid())));

-- ---------- Avisos al prestador (pagos devueltos desde Mercado Pago, contracargos, reclamos) ----------
create table if not exists public.provider_notices (
  id          bigint generated always as identity primary key,
  provider_id bigint not null references public.providers(id) on delete cascade,
  kind        text not null check (kind in ('mp_refunded','mp_charged_back','mp_in_mediation')),
  ref         text not null check (char_length(ref) <= 40),
  body        text not null check (char_length(body) between 1 and 600),
  created_at  timestamptz not null default now(),
  read_at     timestamptz,
  unique (provider_id, kind, ref)
);
alter table public.provider_notices enable row level security;
revoke all on public.provider_notices from public, anon, authenticated;
grant select on public.provider_notices to authenticated;
grant select, insert, update on public.provider_notices to service_role;
drop policy if exists provider_notices_read on public.provider_notices;
create policy provider_notices_read on public.provider_notices for select to authenticated
  using (provider_id = (select public.my_provider()) or (select public.is_admin()));

alter table public.client_messages drop constraint if exists client_messages_kind_check;
alter table public.client_messages add constraint client_messages_kind_check
  check (kind in ('msg','conf','r24','r2','rev','bday','cancel'));

-- ---------- Ayudas ----------
create or replace function public.money_txt(n int) returns text language sql immutable as $$
  select '$' || replace(to_char(coalesce(n, 0), 'FM999,999,999'), ',', '.')
$$;
-- "sábado 24/10 a las 17:30" en la hora del prestador
create or replace function public.booking_when(bid bigint) returns text
language sql stable security definer set search_path = public as $$
  select (array['domingo','lunes','martes','miércoles','jueves','viernes','sábado'])[extract(dow from lt)::int + 1] || ' ' ||
         extract(day from lt)::int || '/' || extract(month from lt)::int || ' a las ' || to_char(lt, 'HH24:MI')
  from (select b.starts_at at time zone public.provider_tz(b.provider_id) as lt from public.bookings b where b.id = bid) x
$$;
-- respuesta de Mercado Pago sin datos de tarjeta ni del documento del pagador
create or replace function public.mp_clean(p jsonb) returns jsonb language sql immutable as $$
  select case when jsonb_typeof(p) <> 'object' then null else
    (p - 'card' - 'barcode' - 'transaction_details' ||
     case when jsonb_typeof(p->'payer') = 'object' then jsonb_build_object('payer', (p->'payer') - 'identification' - 'phone' - 'first_name' - 'last_name') else '{}'::jsonb end)
  end
$$;
-- guarda la consulta en el pago (las últimas 20)
create or replace function public.payment_log(p_id bigint, p_raw jsonb) returns void
language sql security definer set search_path = public as $$
  update public.payments set
    mp_responses = (select coalesce(jsonb_agg(e order by n), '[]') from (
                      select e, n from jsonb_array_elements(mp_responses || jsonb_build_array(jsonb_build_object('at', now(), 'body', public.mp_clean(p_raw))))
                        with ordinality as t(e, n)
                      order by n desc limit 20) last20),
    updated_at = now()
  where id = p_id and p_raw is not null and jsonb_typeof(p_raw) = 'object'
$$;

-- Pide una devolución: suma al turno lo que falta devolver y crea la fila en refunds, ligada al pago y a la cuenta
-- que cobró. Turnos de antes del Bloque 1: usa bookings.mp_payment_id (el del turno o el del primero de su serie).
create or replace function public.refund_request(p_booking bigint, p_payment bigint, p_amount int, p_reason text) returns bigint
language plpgsql security definer set search_path = public as $$
declare b record; pay_id bigint := p_payment; mpid text; acct bigint; pid bigint; rid bigint;
begin
  if coalesce(p_amount, 0) <= 0 then return null; end if;
  if p_booking is not null then
    select * into b from public.bookings where id = p_booking;
    pay_id := coalesce(pay_id, b.payment_id);
    pid := b.provider_id;
  end if;
  if pay_id is not null then
    select mp_payment_id, mp_account_id, coalesce(pid, provider_id) into mpid, acct, pid from public.payments where id = pay_id;
  elsif b.id is not null then
    mpid := coalesce(b.mp_payment_id, (select x.mp_payment_id from public.bookings x
                                        where b.series_id is not null and x.series_id = b.series_id and x.mp_payment_id is not null
                                        order by x.starts_at limit 1));
    -- la llave de antes del Bloque 1 es la que cobró esos turnos; si no está, la activa
    acct := (select a.id from public.mp_accounts a where a.provider_id = b.provider_id and a.status <> 'purged'
             order by a.legacy desc, (a.status = 'active') desc, a.connected_at desc limit 1);
  end if;
  insert into public.refunds (payment_id, booking_id, provider_id, mp_payment_id, mp_account_id, amount, reason, status, last_error)
  values (pay_id, p_booking, pid, mpid, acct, p_amount, p_reason,
          case when mpid is null then 'failed' else 'pending' end,
          case when mpid is null then 'No hay un pago de Mercado Pago ligado a este turno' end)
  returning id into rid;
  if p_booking is not null then
    update public.bookings set refund_pending = refund_pending + p_amount where id = p_booking;
  end if;
  return rid;
end $$;

-- ---------- Confirmar un pago aprobado (lo llama SOLO el webhook, con service_role) ----------
drop function if exists public.confirm_payment(bigint[], text, int);
create or replace function public.confirm_payment(p_booking_ids bigint[], p_payment_id text, p_amount int,
                                                  p_provider bigint default null, p_account bigint default null,
                                                  p_fee_mp int default null, p_collector text default null,
                                                  p_raw jsonb default null, p_status_detail text default null)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare prev record; pay_id bigint; pid bigint;
begin
  if coalesce(p_payment_id, '') = '' then raise exception 'bad_payment'; end if;
  -- el mismo aviso dos veces: no se hace nada (solo se guarda la consulta)
  select id, outcome into prev from public.payments where mp_payment_id = p_payment_id;
  if prev.id is not null then
    perform public.payment_log(prev.id, p_raw);
    return jsonb_build_object('status', 'already_processed', 'payment', prev.id, 'outcome', prev.outcome);
  end if;
  -- pagos confirmados antes del Bloque 1 (quedaron en bookings.mp_payment_id)
  if exists (select 1 from public.bookings where mp_payment_id = p_payment_id) then
    return jsonb_build_object('status', 'already_processed');
  end if;
  begin
    return public.confirm_payment_core(p_booking_ids, p_payment_id, p_amount, p_provider, p_account, p_fee_mp, p_collector, p_raw, p_status_detail);
  exception when others then
    -- nunca falla ante un pago aprobado: queda registrado para revisar, con el error
    pid := coalesce(p_provider, (select min(provider_id) from public.bookings where id = any(coalesce(p_booking_ids, '{}'))));
    insert into public.payments (mp_payment_id, provider_id, mp_account_id, collector_id, booking_ids, amount, outcome, review_reasons, mp_status_detail)
    values (p_payment_id, pid, p_account, left(p_collector, 40), coalesce(p_booking_ids, '{}'), greatest(coalesce(p_amount, 0), 0), 'review',
            array['error: ' || left(sqlerrm, 200)], left(p_status_detail, 60))
    on conflict (mp_payment_id) do nothing
    returning id into pay_id;
    perform public.payment_log(pay_id, p_raw);
    return jsonb_build_object('status', 'review', 'payment', pay_id, 'error', sqlerrm);
  end;
end $$;

create or replace function public.confirm_payment_core(p_booking_ids bigint[], p_payment_id text, p_amount int,
                                                       p_provider bigint, p_account bigint, p_fee_mp int, p_collector text,
                                                       p_raw jsonb, p_status_detail text)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare ids bigint[] := array(select distinct x from unnest(coalesce(p_booking_ids, '{}')) x where x is not null);
        pid bigint; acct bigint; uid uuid; nm text; due int; fee_exp int; pay_id bigint; r record;
        left_amt int := greatest(coalesce(p_amount, 0), 0); pay int; fee_part int; short boolean; why text;
        reasons text[] := '{}'; ok int := 0; back int := 0; first_ok bigint;
begin
  pid := coalesce(p_provider, (select min(provider_id) from public.bookings where id = any(ids)));
  acct := coalesce(p_account, (select id from public.mp_accounts where provider_id = pid and status = 'active'));
  -- lo que se debía: seña + comisión de los turnos de ESTE prestador que vinieron en el pago
  select sum(deposit + client_fee - paid_wallet), sum(client_fee), min(client_id::text)::uuid, min(client_name)
    into due, fee_exp, uid, nm
    from public.bookings where id = any(ids) and provider_id = pid and source = 'app';
  due := coalesce(due, 0); fee_exp := coalesce(fee_exp, 0);
  if exists (select 1 from unnest(ids) x where not exists (select 1 from public.bookings b where b.id = x and b.provider_id = pid and b.source = 'app')) then
    reasons := array_append(reasons, 'other_provider');      -- turnos de otro prestador o que no existen: no se tocan
  end if;
  -- comisión: la que informa Mercado Pago tiene que ser la calculada por la base
  if fee_exp > 0 and p_fee_mp is null then reasons := array_append(reasons, 'fee_missing');
  elsif p_fee_mp is not null and p_fee_mp <> fee_exp then reasons := array_append(reasons, 'fee_mismatch'); end if;
  short := left_amt < due;                       -- D16: llegó menos → no se confirma nada y se devuelve todo
  if left_amt > due and due > 0 then reasons := array_append(reasons, 'amount_over'); end if;   -- D16: llegó más → se confirma y la diferencia se revisa

  insert into public.payments (mp_payment_id, provider_id, mp_account_id, collector_id, client_id, booking_ids, amount, fee_expected, fee_mp, mp_status_detail)
  values (p_payment_id, pid, acct, left(p_collector, 40), uid, ids, left_amt, fee_exp, p_fee_mp, left(p_status_detail, 60))
  returning id into pay_id;
  perform public.payment_log(pay_id, p_raw);

  for r in select * from public.bookings where id = any(ids) and provider_id = pid and source = 'app' order by starts_at for update loop
    pay := least(left_amt, r.deposit + r.client_fee - r.paid_wallet); left_amt := left_amt - pay;
    fee_part := least(pay, r.client_fee);
    why := null;
    if short then
      why := 'amount_short';
    elsif r.status not in ('hold', 'expired') or r.payment_id is not null then
      why := 'booking_unavailable';             -- cancelado (por el prestador, un bloqueo, una baja) o ya pagado por otro pago
    else
      begin
        update public.bookings set status = 'confirmed', hold_expires_at = null, payment_id = pay_id,
               paid_mp = pay - fee_part, app_fee = fee_part
         where id = r.id;
        ok := ok + 1; first_ok := coalesce(first_ok, r.id);
      exception when exclusion_violation then
        why := 'slot_taken';                     -- el hold venció y otro tomó el horario
      end;
    end if;
    insert into public.payment_bookings (payment_id, booking_id, amount, fee, result, reason)
    values (pay_id, r.id, pay, fee_part, case when why is null then 'confirmed' else 'refund' end, why);
    if why is not null and pay > 0 then
      if r.status in ('hold', 'expired') and r.payment_id is null then
        -- el turno queda como "canceló el prestador" con lo cobrado, como en la v31 (el cliente ve que se le devuelve)
        update public.bookings set status = case when why = 'slot_taken' then 'cancelled_provider' else 'expired' end,
               hold_expires_at = null, payment_id = pay_id, paid_mp = pay - fee_part, app_fee = fee_part
         where id = r.id;
      end if;
      perform public.refund_request(r.id, pay_id, pay, why);
      back := back + 1;
    end if;
  end loop;
  -- nada de este prestador en el pago: se devuelve todo lo cobrado (sin turno)
  if not exists (select 1 from public.payment_bookings where payment_id = pay_id) and left_amt > 0 then
    perform public.refund_request(null, pay_id, left_amt, 'unknown_booking');
    left_amt := 0;
  end if;

  update public.payments set
    outcome = case when cardinality(reasons) > 0 then 'review' when ok > 0 and back = 0 then 'confirmed' when ok > 0 then 'partial' else 'refund' end,
    review_reasons = reasons, updated_at = now()
   where id = pay_id;
  if ok > 0 then
    if uid is not null then perform public.link_client(pid, uid, nm); end if;
    perform public.notify_booking(first_ok, 'conf');
  end if;
  return jsonb_build_object('status', 'processed', 'payment', pay_id, 'confirmed', ok, 'refunded', back, 'review', reasons, 'extra', left_amt);
end $$;

-- ---------- Cambios de estado del pago en Mercado Pago (D17, D18) ----------
-- p_status: approved (con o sin devoluciones parciales), refunded, cancelled, charged_back, in_mediation.
create or replace function public.payment_mp_update(p_payment_id text, p_status text, p_refunded int default 0,
                                                    p_status_detail text default null, p_raw jsonb default null,
                                                    p_provider bigint default null)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare pm record; r record; ours int; done_sum int; pend_sum int; n int := 0; reasons text[]; pay_id bigint; prov_name text; txt text;
        refd int := greatest(coalesce(p_refunded, 0), 0);
begin
  if p_status not in ('approved','refunded','cancelled','charged_back','in_mediation') then raise exception 'bad_status'; end if;
  select * into pm from public.payments where mp_payment_id = p_payment_id for update;
  if pm.id is null then
    -- aviso de un pago que no está registrado (por ejemplo, de antes del Bloque 1): queda para revisar
    if p_status = 'approved' then return jsonb_build_object('status', 'unknown_payment'); end if;
    insert into public.payments (mp_payment_id, provider_id, amount, mp_status, mp_status_detail, refunded_mp, outcome, review_reasons)
    values (p_payment_id, coalesce(p_provider, (select provider_id from public.bookings where mp_payment_id = p_payment_id)),
            0, p_status, left(p_status_detail, 60), refd, 'review', array['unregistered_' || p_status])
    on conflict (mp_payment_id) do nothing returning id into pay_id;
    perform public.payment_log(pay_id, p_raw);
    return jsonb_build_object('status', 'review', 'payment', pay_id);
  end if;
  perform public.payment_log(pm.id, p_raw);
  select coalesce(sum(amount) filter (where status in ('done','resolved')), 0), coalesce(sum(amount) filter (where status in ('pending','failed')), 0)
    into done_sum, pend_sum from public.refunds where payment_id = pm.id;
  reasons := pm.review_reasons;
  select name into prov_name from public.providers where id = pm.provider_id;

  if p_status = 'approved' then
    -- devolución parcial: tiene que coincidir con las de la app (hechas, o hechas + en curso)
    if refd > 0 and refd <> done_sum and refd <> done_sum + pend_sum and not ('partial_refund_mismatch' = any(reasons)) then
      reasons := array_append(reasons, 'partial_refund_mismatch');
    end if;
    update public.payments set refunded_mp = refd, mp_status_detail = left(p_status_detail, 60), review_reasons = reasons,
           outcome = case when cardinality(reasons) > cardinality(pm.review_reasons) then 'review' else outcome end, updated_at = now()
     where id = pm.id;
    return jsonb_build_object('status', 'ok', 'payment', pm.id);
  end if;
  if pm.mp_status = p_status then return jsonb_build_object('status', 'already_processed', 'payment', pm.id); end if;

  if p_status = 'in_mediation' then
    reasons := array_append(reasons, 'in_mediation');
    insert into public.provider_notices (provider_id, kind, ref, body)
    values (pm.provider_id, 'mp_in_mediation', p_payment_id,
            'El cliente abrió un reclamo en Mercado Pago por el pago ' || p_payment_id || ' (' || public.money_txt(pm.amount) ||
            '). Respondelo desde tu cuenta de Mercado Pago. Tus turnos siguen como están.')
    on conflict do nothing;
    update public.payments set mp_status = p_status, mp_status_detail = left(p_status_detail, 60), review_reasons = reasons, outcome = 'review', updated_at = now()
     where id = pm.id;
    return jsonb_build_object('status', 'ok', 'payment', pm.id);
  end if;

  -- refunded / cancelled / charged_back: Mercado Pago ya le devolvió la plata al cliente.
  -- Si la app ya había pedido devolver todo, el aviso es la confirmación de esas devoluciones.
  ours := done_sum + pend_sum;
  if p_status = 'charged_back' then reasons := array_append(reasons, 'charged_back'); end if;
  for r in select * from public.bookings where payment_id = pm.id and status = 'confirmed' and starts_at > now() order by starts_at for update loop
    update public.bookings set status = 'cancelled_refunded', hold_expires_at = null where id = r.id;
    perform public.stamp_refund(r.id);
    n := n + 1;
    if r.client_id is not null then
      txt := case when p_status = 'charged_back'
                  then 'Por el contracargo de tu pago en Mercado Pago, tu turno del ' || public.booking_when(r.id) || ' en ' || prov_name || ' quedó cancelado.'
                  else 'Mercado Pago te devolvió el pago, así que tu turno del ' || public.booking_when(r.id) || ' en ' || prov_name || ' quedó cancelado. Si querés, reservá de nuevo.' end;
      insert into public.client_messages (provider_id, user_id, body, kind, ref)
      values (r.provider_id, r.client_id, left(txt, 600), 'cancel', r.id::text) on conflict do nothing;
    end if;
  end loop;
  -- las devoluciones que la app tenía en curso: si cubrían todo el pago, son las que Mercado Pago acaba de informar (hechas);
  -- si no, ya no hacen falta (Mercado Pago devolvió el pago entero)
  for r in update public.refunds set status = case when ours >= pm.amount then 'done' else 'cancelled' end,
                  done_at = case when ours >= pm.amount then now() end,
                  last_error = case when ours >= pm.amount then null else 'Mercado Pago ya devolvió el pago (' || p_status || ')' end
            where payment_id = pm.id and status in ('pending','failed') returning booking_id, amount loop
    if r.booking_id is not null then
      update public.bookings set refund_pending = greatest(refund_pending - r.amount, 0) where id = r.booking_id;
    end if;
  end loop;
  if p_status = 'charged_back' or ours < pm.amount then
    insert into public.provider_notices (provider_id, kind, ref, body)
    values (pm.provider_id, case when p_status = 'charged_back' then 'mp_charged_back' else 'mp_refunded' end, p_payment_id,
            case when p_status = 'charged_back'
                 then 'El cliente pidió un contracargo del pago ' || p_payment_id || ' (' || public.money_txt(pm.amount) || ') a su banco.'
                 else 'El pago ' || p_payment_id || ' (' || public.money_txt(pm.amount) || ') se devolvió desde Mercado Pago.' end ||
            case when n > 0 then ' Se cancel' || case when n = 1 then 'ó 1 turno futuro' else 'aron ' || n || ' turnos futuros' end || ' de ese pago.' else '' end)
    on conflict do nothing;
  end if;
  update public.payments set mp_status = p_status, mp_status_detail = left(p_status_detail, 60), refunded_mp = greatest(refd, refunded_mp),
         review_reasons = reasons, outcome = case when cardinality(reasons) > 0 then 'review' else outcome end, updated_at = now()
   where id = pm.id;
  return jsonb_build_object('status', 'ok', 'payment', pm.id, 'cancelled', n, 'ours', ours >= pm.amount);
end $$;

-- ---------- Ejecución de devoluciones (mp-refunds) ----------
-- Devoluciones que tocan ahora, con el id de pago y la cuenta que cobró (la llave la busca la función).
create or replace function public.refunds_due(p_limit int default 50)
returns table (id bigint, amount int, mp_payment_id text, mp_account_id bigint, provider_id bigint, attempts smallint)
language sql stable security definer set search_path = public as $$
  select r.id, r.amount, r.mp_payment_id, r.mp_account_id, r.provider_id, r.attempts from public.refunds r
  where r.status = 'pending' and r.next_attempt_at <= now()
  order by r.next_attempt_at, r.id limit least(greatest(coalesce(p_limit, 50), 1), 200)
$$;

-- Resultado de cada intento. Si falla, se reintenta con backoff (D19): 10 min, 30 min, 1 h, 3 h, 6 h, 12 h y después cada
-- 24 h; cuando el próximo intento caería después de los 3 días del primero, queda como fallida.
create or replace function public.refund_result(p_refund bigint, p_ok boolean, p_mp_refund_id text default null, p_error text default null)
returns text
language plpgsql security definer set search_path = public as $$
declare r record; nxt timestamptz; first_at timestamptz;
begin
  select * into r from public.refunds where id = p_refund for update;
  if r.id is null then raise exception 'not_found'; end if;
  if r.status <> 'pending' then return r.status; end if;
  if p_ok then
    update public.refunds set status = 'done', done_at = now(), mp_refund_id = left(p_mp_refund_id, 40), attempts = attempts + 1,
           first_attempt_at = coalesce(first_attempt_at, now()), last_attempt_at = now(), last_error = null
     where id = r.id;
    if r.booking_id is not null then
      update public.bookings set refund_pending = greatest(refund_pending - r.amount, 0) where id = r.booking_id;
    end if;
    return 'done';
  end if;
  first_at := coalesce(r.first_attempt_at, now());
  nxt := now() + case r.attempts + 1 when 1 then interval '10 minutes' when 2 then interval '30 minutes' when 3 then interval '1 hour'
                                     when 4 then interval '3 hours' when 5 then interval '6 hours' when 6 then interval '12 hours'
                                     else interval '24 hours' end;
  update public.refunds set attempts = attempts + 1, first_attempt_at = first_at, last_attempt_at = now(),
         last_error = left(coalesce(p_error, 'Error sin detalle'), 300),
         next_attempt_at = nxt, status = case when nxt > first_at + interval '3 days' then 'failed' else 'pending' end
   where id = r.id;
  return case when nxt > first_at + interval '3 days' then 'failed' else 'pending' end;
end $$;

-- ---------- Conectar y desconectar Mercado Pago ----------
-- Lo llama mp-oauth al volver de Mercado Pago. La misma cuenta actualiza su llave; otra cuenta crea una fila nueva y la
-- anterior queda para devoluciones y consultas (nunca se pisa la llave de otra cuenta).
create or replace function public.mp_connect(p_provider bigint, p_mp_user_id text, p_access text, p_refresh text, p_expires_in int)
returns bigint
language plpgsql security definer set search_path = public as $$
declare acct bigint; uidtxt text := nullif(left(btrim(coalesce(p_mp_user_id, '')), 40), '');
begin
  if not exists (select 1 from public.providers where id = p_provider and status <> 'deleted') then raise exception 'not_found'; end if;
  if coalesce(p_access, '') = '' then raise exception 'bad_token'; end if;
  if uidtxt is null then raise exception 'bad_account'; end if;
  update public.mp_accounts set status = 'refunds_only', disconnected_at = now()
   where provider_id = p_provider and status = 'active' and mp_user_id is distinct from uidtxt;
  insert into public.mp_accounts as a (provider_id, mp_user_id, status, access_token, refresh_token, expires_at, connected_at, refreshed_at)
  values (p_provider, uidtxt, 'active', p_access, p_refresh,
          case when p_expires_in > 0 then now() + make_interval(secs => p_expires_in) end, now(), now())
  on conflict (provider_id, mp_user_id) do update set status = 'active', access_token = excluded.access_token,
     refresh_token = coalesce(excluded.refresh_token, a.refresh_token), expires_at = excluded.expires_at,
     connected_at = now(), refreshed_at = now(), disconnected_at = null, purged_at = null, last_error = null
  returning id into acct;
  return acct;
end $$;

-- El prestador desconecta: deja de cobrar en el acto. Las reservas en pago que todavía no fueron a Mercado Pago se
-- liberan; las que ya tienen el cobro creado siguen hasta vencer (si se pagan, confirm_payment las procesa).
create or replace function public.mp_disconnect() returns jsonb
language plpgsql security definer set search_path = public as $$
declare pid bigint := public.my_provider(); n int;
begin
  if pid is null then raise exception 'not_provider'; end if;
  update public.mp_accounts set status = 'refunds_only', disconnected_at = now() where provider_id = pid and status = 'active';
  get diagnostics n = row_count;
  if n = 0 then raise exception 'mp_not_connected'; end if;
  update public.bookings set status = 'expired', hold_expires_at = now() - interval '1 second'
   where provider_id = pid and status = 'hold' and mp_preference_id is null;
  return public.my_mp_status();
end $$;

-- Lo que ve el prestador: si puede cobrar hoy y lo que todavía depende de cuentas anteriores.
create or replace function public.my_mp_status() returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'can_charge', public.provider_can_charge(x.pid),
    'account', (select a.mp_user_id from public.mp_accounts a where a.provider_id = x.pid and a.status = 'active'),
    'expired', exists (select 1 from public.mp_accounts a where a.provider_id = x.pid and a.status = 'active' and a.expires_at <= now()),
    'old_accounts', (select count(*) from public.mp_accounts a where a.provider_id = x.pid and a.status = 'refunds_only'),
    'future_paid', (select count(*) from public.bookings b where b.provider_id = x.pid and b.status = 'confirmed' and b.source = 'app'
                     and b.starts_at > now() and b.paid_mp > 0),
    'paying_now', (select count(*) from public.bookings b where b.provider_id = x.pid and b.status = 'hold'
                    and b.mp_preference_id is not null and b.hold_expires_at > now()),
    'refunds_pending', (select count(*) from public.refunds r where r.provider_id = x.pid and r.status in ('pending','failed')))
  from (select public.my_provider() as pid) x where x.pid is not null
$$;

-- Llave que venció y no se pudo renovar (lo llaman las funciones de Mercado Pago)
create or replace function public.mp_account_error(p_account bigint, p_error text, p_expired boolean default false) returns void
language sql security definer set search_path = public as $$
  update public.mp_accounts set last_error = left(p_error, 300),
         status = case when p_expired and status = 'active' then 'refunds_only' else status end,
         disconnected_at = case when p_expired and status = 'active' then now() else disconnected_at end
  where id = p_account
$$;

-- Borra las llaves que ya no hacen falta: cuentas desconectadas (o de prestadores eliminados) sin reservas en pago,
-- sin turnos futuros pagados con esa cuenta, sin devoluciones pendientes o fallidas y sin pagos de los últimos 180 días
-- (contracargos y reclamos). La fila queda (sin llave) para saber qué cuenta cobró cada pago.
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
-- nombre viejo (lo llama el cron de 0005): desde el Bloque 1 no toca provider_secrets (D21)
create or replace function public.purge_deleted_secrets() returns int
language sql security definer set search_path = public as $$ select public.purge_mp_accounts() $$;

-- ---------- Reservar: D15 y prestador que no puede cobrar ----------
create or replace function public.book_slot(p_service bigint, p_start timestamptz, p_repeat_weeks int default 0,
                                            p_extra int default 0, p_pay text default 'mp',
                                            p_addons bigint[] default '{}', p_intake jsonb default '{}')
returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  uid uuid := auth.uid(); s record; p record; st record; tz text; nm text;
  i int; t timestamptz; lt timestamp; disc smallint; v_price int; dep int; v_fee int; v_full boolean;
  ids bigint[] := '{}'; deps int[] := '{}'; total int := 0; bal int; w int := 0; left_w int; pay int;
  sid uuid := case when coalesce(p_extra,0) > 0 then gen_random_uuid() end; bid bigint; skipped int := 0;
  ad_ids bigint[] := array(select distinct x from unnest(coalesce(p_addons,'{}')) x where x is not null);
  ad_price int := 0; ad_min int := 0; ad_json jsonb := '[]'; ad_n int := 0; dur int; v_intake jsonb := '{}';
  v_cash boolean := coalesce(p_pay,'mp') = 'cash'; v_reward boolean := coalesce(p_pay,'mp') = 'reward'; v_have int;
begin
  if uid is null then raise exception 'login_required' using errcode = '28000'; end if;
  if coalesce(p_pay,'mp') not in ('mp','cash','reward') then raise exception 'bad_pay'; end if;
  if coalesce(p_repeat_weeks,0) not in (0,1,2,3,4,6) or coalesce(p_extra,0) not between 0 and 3
     or (coalesce(p_extra,0) > 0 and coalesce(p_repeat_weeks,0) = 0) then raise exception 'bad_repeat'; end if;
  if cardinality(ad_ids) > 10 then raise exception 'bad_addon'; end if;
  select * into s from public.services where id = p_service and active;
  if s is null then raise exception 'service_not_found'; end if;
  select * into p from public.providers where id = s.provider_id and status = 'active';
  if p is null then raise exception 'provider_not_available'; end if;
  select * into st from public.provider_settings where provider_id = p.id;
  if st is null or not st.online then raise exception 'online_booking_off'; end if;
  -- anti-abuso: nadie puede "acaparar" horarios con reservas sin pagar
  if (select count(*) from public.bookings where client_id = uid and status = 'hold' and hold_expires_at > now()) >= 5 then
    raise exception 'too_many_holds';
  end if;
  if (select count(*) from public.bookings where client_id = uid and source = 'app' and status in ('hold','expired') and created_at > now() - interval '24 hours') >= 20 then
    raise exception 'too_many_attempts';
  end if;
  -- adicionales: solo los de ESTE servicio; precio y minutos salen de la base
  if cardinality(ad_ids) > 0 then
    select count(*), coalesce(sum(price),0), coalesce(sum(duration_min),0),
           coalesce(jsonb_agg(jsonb_build_object('id', id, 'name', name, 'price', price, 'min', duration_min) order by sort, id), '[]')
      into ad_n, ad_price, ad_min, ad_json
      from public.service_addons where id = any(ad_ids) and service_id = s.id and active;
    if ad_n <> cardinality(ad_ids) then raise exception 'bad_addon'; end if;
  end if;
  dur := s.duration_min + ad_min;
  if dur > 480 then raise exception 'bad_addon'; end if;
  -- preguntas previas: solo texto corto, claves simples, máximo 12
  if jsonb_typeof(coalesce(p_intake,'{}')) = 'object' then
    select coalesce(jsonb_object_agg(k, v), '{}') into v_intake from (
      select key as k, left(regexp_replace(value #>> '{}', '[[:cntrl:]]', ' ', 'g'), 200) as v
      from jsonb_each(p_intake)
      where key ~ '^[a-z_]{1,20}$' and jsonb_typeof(value) in ('string','number','boolean')
      limit 12) x;
  end if;
  tz := public.provider_tz(p.id);
  select coalesce(nullif(full_name,''),'Cliente') into nm from public.profiles where id = uid;
  perform public.expire_holds(p.id);
  v_full := false;   -- el que faltó perdió su seña: no se le cobra el total en las próximas reservas
  -- premio de la tarjeta de sellos: ese mismo servicio gratis, con SU tarjeta llena, sin repetir
  if v_reward then
    if coalesce(p_extra,0) > 0 or cardinality(ad_ids) > 0 then raise exception 'bad_repeat'; end if;
    if not st.stamps_on or s.stamp_goal is null then raise exception 'reward_not_available'; end if;
    select stamps into v_have from public.loyalty_cards where provider_id = p.id and user_id = uid and service_id = s.id for update;
    if coalesce(v_have,0) < s.stamp_goal then raise exception 'not_enough_stamps'; end if;
  end if;
  -- la seña se paga SIEMPRE con Mercado Pago; 'cash' = el resto en efectivo en el local (si el prestador lo acepta y el cliente no tiene faltas)
  if v_cash then
    if not st.cash_ok or v_full then raise exception 'cash_not_allowed'; end if;
  end if;

  for i in 0 .. coalesce(p_extra,0) loop
    t := p_start + make_interval(days => 7 * coalesce(p_repeat_weeks,0) * i);
    lt := t at time zone tz;
    if not public.slot_fits(p.id, lt, dur)
       or (i = 0 and (t < now() + make_interval(mins => st.notice_min)
                      or lt::date > (now() at time zone tz)::date + st.ahead_days - 1))
       -- D15: una serie puede pasar los 31 días del turnero, pero ningún turno a más de 90 días desde hoy
       or (i > 0 and lt::date > (now() at time zone tz)::date + 90) then
      if i = 0 then raise exception 'slot_not_available'; end if;
      skipped := skipped + 1; continue;
    end if;
    disc := public.happy_disc(p.id, lt);
    v_price := case when v_reward then 0 else round((s.price + ad_price) * (100 - disc) / 100.0) end;
    dep := case when v_reward then 0 when st.pay_mode = 'full' or v_full then v_price else round(v_price * st.deposit_pct / 100.0) end;
    -- comisión de TuTiempo: % del precio, la paga el cliente APARTE de la seña (el prestador recibe la seña completa)
    v_fee := case when v_reward then 0 else round(v_price * public.commission())::int end;
    begin
      insert into public.bookings (provider_id, service_id, client_id, client_name, service_name, source, status,
                                   starts_at, ends_at, buffer_min, price, discount_pct, deposit, client_fee, series_id, hold_expires_at, addons, intake, pay_method)
      values (p.id, s.id, uid, nm, s.name, 'app', 'hold', t, t + make_interval(mins => dur), st.buffer_min,
              v_price, disc, dep, v_fee, sid, now() + interval '10 minutes', ad_json, v_intake, case when v_cash then 'cash' when v_reward then 'reward' else 'mp' end)
      returning id into bid;
    exception when exclusion_violation then
      if i = 0 then raise exception 'slot_taken'; end if;
      skipped := skipped + 1; continue;
    end;
    ids := ids || bid; deps := deps || dep; total := total + dep + v_fee;
  end loop;

  -- Bloque 1 (H23): si hay que pagar con Mercado Pago, el prestador tiene que poder cobrar hoy
  if total - w > 0 and not public.provider_can_charge(p.id) then raise exception 'provider_mp_not_connected'; end if;
  -- sin saldo TuTiempo: se paga con Mercado Pago o en efectivo en el local
  if v_reward then perform public.stamp_add(p.id, uid, s.id, -s.stamp_goal, 'redeem', ids[1]); end if;
  if total - w = 0 then
    update public.bookings set status = 'confirmed', hold_expires_at = null where id = any(ids);
    perform public.link_client(p.id, uid, nm);
    perform public.notify_booking(ids[1], 'conf');
    return jsonb_build_object('status','confirmed','booking_ids', to_jsonb(ids), 'amount_due', 0, 'pay', case when v_cash then 'cash' when v_reward then 'reward' else 'mp' end,
                              'wallet_used', w, 'skipped', skipped, 'series_id', sid, 'price', v_price, 'duration', dur);
  end if;
  return jsonb_build_object('status','pending_payment','booking_ids', to_jsonb(ids), 'amount_due', total - w,
                            'wallet_used', w, 'skipped', skipped, 'series_id', sid, 'price', v_price, 'duration', dur,
                            'hold_expires_at', now() + interval '10 minutes');
end $$;

-- ---------- Cancelación del prestador: la devolución queda registrada en refunds ----------
create or replace function public.cancel_by_provider(p_booking bigint) returns jsonb
language plpgsql security definer set search_path = public as $$
declare b record; bal int; rev int; waiting int; back int;
begin
  select * into b from public.bookings where id = p_booking for update;
  if b is null or not public.owns_provider(b.provider_id) then raise exception 'not_found'; end if;
  if b.status not in ('confirmed','hold') or b.source = 'block' then raise exception 'cannot_cancel'; end if;
  back := b.paid_mp + least(b.client_fee, b.app_fee);
  update public.bookings set status = 'cancelled_provider', hold_expires_at = null where id = b.id;
  perform public.refund_request(b.id, null, back, 'provider_cancelled');
  perform public.stamp_refund(b.id);
  if b.status = 'confirmed' then perform public.notify_booking(b.id, 'cancel'); end if;
  if b.client_id is not null then
    if b.paid_wallet > 0 then
      insert into public.wallet_movements (user_id, kind, amount, booking_id, note) values (b.client_id, 'refund', b.paid_wallet, b.id, 'Devolución: el prestador canceló');
    end if;
    if b.cashback > 0 then
      select balance into bal from public.wallets where user_id = b.client_id for update;
      rev := least(coalesce(bal,0), b.cashback);
      if rev > 0 then
        insert into public.wallet_movements (user_id, kind, amount, booking_id, note) values (b.client_id, 'reversal', -rev, b.id, 'Se descuenta el cashback del turno cancelado');
      end if;
    end if;
  end if;
  select count(*) into waiting from public.waitlist
   where provider_id = b.provider_id and day = (b.starts_at at time zone public.provider_tz(b.provider_id))::date;
  return jsonb_build_object('status','cancelled','refund_mp', back, 'refund_wallet', b.paid_wallet, 'waitlist', waiting);
end $$;

-- ---------- Baja del prestador: su cuenta deja de cobrar y la llave queda para las devoluciones ----------
create or replace function public.provider_teardown(pid bigint) returns jsonb
language plpgsql security definer set search_path = public as $$
declare r record; n int := 0;
begin
  if pid is null or not public.owns_provider(pid) then raise exception 'not_found'; end if;
  for r in select id from public.bookings where provider_id = pid and status in ('confirmed','hold') and source = 'app' and starts_at > now() loop
    perform public.cancel_by_provider(r.id); n := n + 1;
  end loop;
  delete from public.bookings where provider_id = pid and source in ('manual','block') and starts_at > now();
  delete from public.provider_clients where provider_id = pid;
  delete from public.walkins where provider_id = pid;
  delete from public.expenses where provider_id = pid;
  delete from public.cash_closings where provider_id = pid;
  delete from public.products where provider_id = pid;
  -- la llave se borra sola (purge_mp_accounts) cuando ya no hace falta para devoluciones ni consultas
  update public.mp_accounts set status = 'refunds_only', disconnected_at = now() where provider_id = pid and status = 'active';
  update public.provider_private set phone = null, dni_number = null, dni_paths = '{}', mp_user_id = null, mp_connected = false where provider_id = pid;
  update public.providers set status = 'deleted', owner_id = null, updated_at = now() where id = pid;
  return jsonb_build_object('status','deleted','cancelled', n);
end $$;

-- ---------- Ficha pública y listado: si el prestador no puede cobrar, no toma turnos online ----------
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
    'hours', (select coalesce(jsonb_agg(jsonb_build_object('dow', h.dow, 'shift', h.shift, 'opens', to_char(h.opens,'HH24:MI'), 'closes', to_char(h.closes,'HH24:MI'))), '[]')
              from public.provider_hours h where h.provider_id = p.id),
    'reviews', (select coalesce(jsonb_agg(r), '[]') from (select id, author, stars, body, reply, created_at from public.reviews where provider_id = p.id order by created_at desc limit 20) r),
    'media', (select coalesce(jsonb_agg(m), '[]') from (select id, storage_path, kind, label from public.media where provider_id = p.id order by created_at desc limit 24) m),
    'following', exists (select 1 from public.follows f where f.provider_id = p.id and f.user_id = auth.uid()),
    'my_stamps', coalesce((select jsonb_object_agg(lc.service_id::text, lc.stamps) from public.loyalty_cards lc where lc.provider_id = p.id and lc.user_id = auth.uid()), '{}'::jsonb)
  ) end
  from public.providers p join public.cities c on c.id = p.city_id
  where p.id = pid and (p.status = 'active' or p.owner_id = auth.uid() or public.is_admin())
$$;

-- Primer horario libre para las tarjetas del listado: sin cuenta que cobre, no hay horario para ofrecer.
create or replace function public.next_free_slot(pid bigint, dur int default null) returns timestamptz
language plpgsql stable security definer set search_path = public as $$
declare tz text := public.provider_tz(pid); st record; d int; h record; t timestamp; now_l timestamp; dd int;
begin
  select * into st from public.provider_settings where provider_id = pid;
  if st is null or not st.online or not public.provider_can_charge(pid) then return null; end if;
  dd := coalesce(dur, (select min(duration_min) from public.services where provider_id = pid and active));
  if dd is null then return null; end if;
  now_l := (now() at time zone tz) + make_interval(mins => st.notice_min);
  for d in 0 .. st.ahead_days - 1 loop
    for h in select opens, closes from public.provider_hours
             where provider_id = pid and dow = extract(dow from (now() at time zone tz)::date + d)::int order by opens loop
      t := ((now() at time zone tz)::date + d) + h.opens;
      while t + make_interval(mins => dd) <= ((now() at time zone tz)::date + d) + h.closes loop
        if t >= now_l and not exists (select 1 from public.bookings b where b.provider_id = pid
             and b.status in ('hold','confirmed','done')
             and b.during && tstzrange(t at time zone tz, (t + make_interval(mins => dd + st.buffer_min)) at time zone tz, '[)')) then
          return t at time zone tz;
        end if;
        t := t + make_interval(mins => st.step_min);
      end loop;
    end loop;
  end loop;
  return null;
end $$;

-- ---------- Mis turnos: estado de la devolución de cada turno ----------
create or replace function public.my_bookings() returns jsonb
language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(x order by x.starts_at desc), '[]') from (
    select b.id, b.provider_id, b.service_id, p.name as provider_name, p.address, p.hue,
           coalesce(sv.category_id, (select pc.category_id from public.provider_categories pc where pc.provider_id = p.id and pc.is_primary limit 1)) as category,
           b.service_name, b.starts_at, b.ends_at, b.status, b.price, b.discount_pct, b.deposit, b.paid_mp, b.paid_wallet,
           least(b.client_fee, b.app_fee) as client_fee, b.client_fee as fee_due, b.settle_by_provider, b.cashback, b.series_id, b.attendance_ok, b.addons, b.intake, c.tz, sv.repeat_days, sv.prep_note,
           exists (select 1 from public.reviews r where r.booking_id = b.id) as reviewed, b.pay_method, p.photo_path,
           exists (select 1 from public.loyalty_events le where le.booking_id = b.id and le.kind = 'earn') as stamped,
           rf.amount as refund_amount, rf.done_at as refund_done_at, rf.reason as refund_reason,
           case when rf.amount is null then null when rf.open then 'pending' else 'done' end as refund_status
    from public.bookings b join public.providers p on p.id = b.provider_id join public.cities c on c.id = p.city_id
    left join public.services sv on sv.id = b.service_id
    left join lateral (select sum(r.amount)::int as amount, max(r.done_at) as done_at, min(r.reason) as reason,
                              bool_or(r.status in ('pending','failed')) as open
                       from public.refunds r where r.booking_id = b.id and r.status <> 'cancelled' having count(*) > 0) rf on true
    where b.client_id = auth.uid() and b.source = 'app'
    order by b.starts_at desc limit 200) x
$$;

-- ---------- Avisos del prestador ----------
create or replace function public.my_provider_notices() returns jsonb
language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', n.id, 'kind', n.kind, 'body', n.body, 'at', n.created_at, 'read', n.read_at is not null)
                            order by n.created_at desc), '[]')
  from (select * from public.provider_notices where provider_id = public.my_provider() order by created_at desc limit 30) n
$$;
create or replace function public.mark_provider_notices_read() returns void
language sql security definer set search_path = public as $$
  update public.provider_notices set read_at = now() where provider_id = public.my_provider() and read_at is null
$$;

-- ---------- Panel admin · "Para revisar" (D19, D20) ----------
create or replace function public.admin_review() returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'forbidden'; end if;
  return jsonb_build_object(
    'refunds', (select coalesce(jsonb_agg(x order by x.failed desc, x.created_at), '[]') from (
      select r.id, r.amount, r.reason, r.status, r.attempts, r.last_error, r.last_attempt_at, r.next_attempt_at, r.created_at,
             r.mp_payment_id, (r.status = 'failed') as failed, p.name as provider_name, b.client_name, b.starts_at
      from public.refunds r left join public.providers p on p.id = r.provider_id left join public.bookings b on b.id = r.booking_id
      where r.status = 'failed' or (r.status = 'pending' and r.attempts > 0)
      order by r.created_at limit 200) x),
    'payments', (select coalesce(jsonb_agg(x order by x.created_at), '[]') from (
      select pm.id, pm.mp_payment_id, pm.amount, pm.fee_expected, pm.fee_mp, pm.mp_status, pm.review_reasons, pm.created_at,
             p.name as provider_name, (select min(b.client_name) from public.bookings b where b.payment_id = pm.id) as client_name
      from public.payments pm left join public.providers p on p.id = pm.provider_id
      where pm.outcome = 'review' and pm.review_resolved_at is null
      order by pm.created_at limit 200) x));
end $$;

-- "Reintentar": la devolución vuelve a la cola ya, con otros 3 días de reintentos
create or replace function public.admin_refund_retry(p_refund bigint) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'forbidden'; end if;
  update public.refunds set status = 'pending', attempts = 0, first_attempt_at = null, next_attempt_at = now()
   where id = p_refund and status in ('pending','failed') and mp_payment_id is not null;
  if not found then raise exception 'cannot_retry'; end if;
end $$;

-- "Resuelto a mano": exige una nota, registra quién y cuándo, y no dispara ninguna devolución
create or replace function public.admin_resolve(p_kind text, p_id bigint, p_note text) returns void
language plpgsql security definer set search_path = public as $$
declare txt text := left(btrim(regexp_replace(coalesce(p_note, ''), '[[:cntrl:]]', ' ', 'g')), 500); r record;
begin
  if not public.is_admin() then raise exception 'forbidden'; end if;
  if char_length(txt) < 3 then raise exception 'note_required'; end if;
  if p_kind = 'refund' then
    update public.refunds set status = 'resolved', resolved_at = now(), resolved_by = auth.uid(), resolved_note = txt
     where id = p_id and status in ('pending','failed') returning booking_id, amount into r;
    if r is null then raise exception 'not_found'; end if;
    if r.booking_id is not null then
      update public.bookings set refund_pending = greatest(refund_pending - r.amount, 0) where id = r.booking_id;
    end if;
  elsif p_kind = 'payment' then
    update public.payments set review_resolved_at = now(), review_resolved_by = auth.uid(), review_note = txt, updated_at = now()
     where id = p_id and outcome = 'review' and review_resolved_at is null;
    if not found then raise exception 'not_found'; end if;
  else
    raise exception 'bad_kind';
  end if;
end $$;

-- ---------- Permisos de ejecución ----------
revoke execute on function public.mp_accounts_sync(), public.provider_can_charge(bigint), public.refunds_cap(),
  public.money_txt(int), public.booking_when(bigint), public.mp_clean(jsonb), public.payment_log(bigint, jsonb),
  public.refund_request(bigint, bigint, int, text),
  public.confirm_payment(bigint[], text, int, bigint, bigint, int, text, jsonb, text),
  public.confirm_payment_core(bigint[], text, int, bigint, bigint, int, text, jsonb, text),
  public.payment_mp_update(text, text, int, text, jsonb, bigint), public.refunds_due(int), public.refund_result(bigint, boolean, text, text),
  public.mp_connect(bigint, text, text, text, int), public.mp_disconnect(), public.my_mp_status(), public.mp_account_error(bigint, text, boolean),
  public.purge_mp_accounts(), public.purge_deleted_secrets(), public.my_provider_notices(), public.mark_provider_notices_read(),
  public.admin_review(), public.admin_refund_retry(bigint), public.admin_resolve(text, bigint, text)
  from public, anon, authenticated;
grant execute on function public.book_slot(bigint,timestamptz,int,int,text,bigint[],jsonb), public.cancel_by_provider(bigint),
  public.get_provider(bigint), public.next_free_slot(bigint,int) to authenticated;
grant execute on function public.get_provider(bigint), public.next_free_slot(bigint,int) to anon;
grant execute on function public.my_bookings(), public.mp_disconnect(), public.my_mp_status(), public.my_provider_notices(),
  public.mark_provider_notices_read(), public.admin_review(), public.admin_refund_retry(bigint), public.admin_resolve(text, bigint, text)
  to authenticated;
-- solo las Edge Functions (service_role) y el cron
grant execute on function public.confirm_payment(bigint[], text, int, bigint, bigint, int, text, jsonb, text),
  public.payment_mp_update(text, text, int, text, jsonb, bigint), public.refunds_due(int), public.refund_result(bigint, boolean, text, text),
  public.mp_connect(bigint, text, text, text, int), public.mp_account_error(bigint, text, boolean),
  public.purge_mp_accounts(), public.purge_deleted_secrets()
  to service_role;

-- ===================== 20261024043027_cobros_ajustes.sql =====================
-- =====================================================================
-- TuTiempo · Bloque 1 · Ajustes de cobros (revisión del PR #4)
-- - Turnos que cancela el sistema (pago tardío con el horario ocupado, monto de menos) quedan 'expired' con lo cobrado
--   y su devolución, nunca como "canceló el prestador".
-- - Avisos de Mercado Pago descartados: quedan en mp_webhook_events (sin datos personales). Cobrador equivocado: además
--   el pago va a "Para revisar" sin confirmar turnos.
-- - Renovación de llaves sin carreras (refreshing_until), respuesta de MP guardada con lista de campos permitidos,
--   devolución creada por el admin, errores pasajeros que suben (MP reintenta), orden de bloqueos pago → turno.
-- No borra datos.
-- =====================================================================
set search_path = public, extensions;

-- ---------- Renovación de llaves: una sola a la vez por cuenta ----------
alter table public.mp_accounts add column if not exists refreshing_until timestamptz;

-- Reserva la renovación: solo la obtiene quien la toma (los demás siguen con la llave actual mientras no venza)
create or replace function public.mp_account_refresh_claim(p_account bigint, p_seconds int default 60) returns boolean
language plpgsql security definer set search_path = public as $$
begin
  update public.mp_accounts set refreshing_until = now() + make_interval(secs => least(greatest(coalesce(p_seconds, 60), 5), 300))
   where id = p_account and status <> 'purged' and refresh_token is not null
     and (refreshing_until is null or refreshing_until < now());
  return found;
end $$;
-- Guarda la llave renovada y libera la reserva
create or replace function public.mp_account_refreshed(p_account bigint, p_access text, p_refresh text, p_expires_in int) returns void
language plpgsql security definer set search_path = public as $$
begin
  if coalesce(p_access, '') = '' then raise exception 'bad_token'; end if;
  update public.mp_accounts set access_token = p_access, refresh_token = coalesce(nullif(p_refresh, ''), refresh_token),
         expires_at = case when p_expires_in > 0 then now() + make_interval(secs => p_expires_in) end,
         refreshed_at = now(), refreshing_until = null, last_error = null
   where id = p_account and status <> 'purged';
end $$;
-- Libera la reserva sin cambiar la llave (quien la tomó vio que otro proceso ya la había renovado)
create or replace function public.mp_account_refresh_release(p_account bigint) returns void
language sql security definer set search_path = public as $$
  update public.mp_accounts set refreshing_until = null where id = p_account
$$;
-- Llave que venció y no se pudo renovar: también libera la reserva
create or replace function public.mp_account_error(p_account bigint, p_error text, p_expired boolean default false) returns void
language sql security definer set search_path = public as $$
  update public.mp_accounts set last_error = left(p_error, 300), refreshing_until = null,
         status = case when p_expired and status = 'active' then 'refunds_only' else status end,
         disconnected_at = case when p_expired and status = 'active' then now() else disconnected_at end
  where id = p_account
$$;

-- ---------- Avisos de Mercado Pago descartados (sin datos personales) ----------
create table if not exists public.mp_webhook_events (
  id            bigint generated always as identity primary key,
  mp_payment_id text check (char_length(mp_payment_id) <= 40),
  provider_id   bigint references public.providers(id) on delete set null,
  mp_account_id bigint references public.mp_accounts(id) on delete set null,
  reason        text not null check (reason in ('unknown_provider','payment_not_found','wrong_collector','bad_currency')),
  created_at    timestamptz not null default now()
);
create index if not exists mp_webhook_events_recent on public.mp_webhook_events (created_at desc);
alter table public.mp_webhook_events enable row level security;
revoke all on public.mp_webhook_events from public, anon, authenticated;
grant select on public.mp_webhook_events to authenticated;
grant select, insert on public.mp_webhook_events to service_role;
drop policy if exists mp_webhook_events_read on public.mp_webhook_events;
create policy mp_webhook_events_read on public.mp_webhook_events for select to authenticated using ((select public.is_admin()));

create or replace function public.mp_webhook_event(p_payment_id text, p_provider bigint, p_account bigint, p_reason text) returns void
language sql security definer set search_path = public as $$
  insert into public.mp_webhook_events (mp_payment_id, provider_id, mp_account_id, reason)
  values (left(p_payment_id, 40),
          (select id from public.providers where id = p_provider),
          (select id from public.mp_accounts where id = p_account),
          p_reason)
$$;

-- Pago que no se puede tomar como bueno (por ejemplo, cobrado por otra cuenta): queda registrado en "Para revisar",
-- sin confirmar turnos ni pedir devoluciones (las decide el admin).
create or replace function public.payment_review(p_payment_id text, p_provider bigint, p_collector text, p_booking_ids bigint[],
                                                 p_amount int, p_reason text, p_raw jsonb default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare pay_id bigint;
begin
  if coalesce(p_payment_id, '') = '' then raise exception 'bad_payment'; end if;
  select id into pay_id from public.payments where mp_payment_id = p_payment_id;
  if pay_id is not null then
    perform public.payment_log(pay_id, p_raw);
    return jsonb_build_object('status', 'already_processed', 'payment', pay_id);
  end if;
  insert into public.payments (mp_payment_id, provider_id, collector_id, booking_ids, amount, outcome, review_reasons)
  values (p_payment_id, (select id from public.providers where id = p_provider), left(p_collector, 40),
          coalesce(p_booking_ids, '{}'), greatest(coalesce(p_amount, 0), 0), 'review', array[p_reason])
  on conflict (mp_payment_id) do nothing
  returning id into pay_id;
  perform public.payment_log(pay_id, p_raw);
  return jsonb_build_object('status', 'review', 'payment', pay_id);
end $$;

-- ---------- Respuesta de Mercado Pago: solo campos permitidos ----------
create or replace function public.mp_clean(p jsonb) returns jsonb language sql immutable as $$
  select case when jsonb_typeof(p) <> 'object' then null else
    (select coalesce(jsonb_object_agg(k, v), '{}'::jsonb) from jsonb_each(p) e(k, v)
      where k in ('id','status','status_detail','transaction_amount','currency_id','date_created','date_approved',
                  'date_last_updated','collector_id','external_reference','metadata','fee_details','marketplace_fee'))
    || case when jsonb_typeof(p->'refunds') = 'array' then jsonb_build_object('refunds',
         (select coalesce(jsonb_agg(jsonb_build_object('id', r->'id', 'amount', r->'amount', 'status', r->'status', 'date_created', r->'date_created')), '[]'::jsonb)
            from jsonb_array_elements(p->'refunds') r where jsonb_typeof(r) = 'object'))
       else '{}'::jsonb end
  end
$$;

-- ---------- Devoluciones creadas por el admin (salida de "Para revisar", D20) ----------
alter table public.refunds add column if not exists created_by uuid references auth.users(id) on delete set null;
alter table public.refunds add column if not exists note text check (char_length(note) <= 500);
alter table public.refunds drop constraint if exists refunds_reason_check;
-- (incluye 'booking_past', de D29 / 20261031160000_pago_tarde.sql: así esta migración se puede volver a correr sobre una
-- base que ya tiene devoluciones con ese motivo)
alter table public.refunds add constraint refunds_reason_check
  check (reason in ('provider_cancelled','slot_taken','booking_unavailable','amount_short','unknown_booking','admin','booking_past'));

-- Crea una devolución de un pago (todo o una parte, de un turno o del pago entero). La ejecuta mp-refunds con la llave
-- de la cuenta que cobró; refunds_cap impide devolver más de lo cobrado. Si el pago estaba en revisión, queda resuelto
-- con la misma nota.
create or replace function public.admin_refund_create(p_payment bigint, p_booking bigint default null, p_amount int default null,
                                                      p_note text default null) returns bigint
language plpgsql security definer set search_path = public as $$
declare pm record; txt text := left(btrim(regexp_replace(coalesce(p_note, ''), '[[:cntrl:]]', ' ', 'g')), 500); rid bigint;
begin
  if not public.is_admin() then raise exception 'forbidden'; end if;
  if char_length(txt) < 3 then raise exception 'note_required'; end if;
  if coalesce(p_amount, 0) <= 0 then raise exception 'bad_amount'; end if;
  select * into pm from public.payments where id = p_payment for update;
  if pm.id is null then raise exception 'not_found'; end if;
  if p_booking is not null and not exists (select 1 from public.payment_bookings where payment_id = pm.id and booking_id = p_booking) then
    raise exception 'not_found';
  end if;
  insert into public.refunds (payment_id, booking_id, provider_id, mp_payment_id, mp_account_id, amount, reason, status,
                              created_by, note, last_error)
  values (pm.id, p_booking, pm.provider_id, pm.mp_payment_id, pm.mp_account_id, p_amount, 'admin',
          case when pm.mp_account_id is null then 'failed' else 'pending' end, auth.uid(), txt,
          case when pm.mp_account_id is null then 'El pago no está ligado a una cuenta de Mercado Pago de TuTiempo: devolverlo a mano' end)
  returning id into rid;
  if p_booking is not null then
    update public.bookings set refund_pending = refund_pending + p_amount where id = p_booking;
  end if;
  update public.payments set review_resolved_at = now(), review_resolved_by = auth.uid(),
         review_note = left('Devolución de ' || public.money_txt(p_amount) || ': ' || txt, 500), updated_at = now()
   where id = pm.id and outcome = 'review' and review_resolved_at is null;
  return rid;
end $$;

-- ---------- confirm_payment: los errores pasajeros suben (el webhook responde 500 y Mercado Pago reintenta) ----------
create or replace function public.confirm_payment(p_booking_ids bigint[], p_payment_id text, p_amount int,
                                                  p_provider bigint default null, p_account bigint default null,
                                                  p_fee_mp int default null, p_collector text default null,
                                                  p_raw jsonb default null, p_status_detail text default null)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare prev record; pay_id bigint; pid bigint;
begin
  if coalesce(p_payment_id, '') = '' then raise exception 'bad_payment'; end if;
  -- el mismo aviso dos veces: no se hace nada (solo se guarda la consulta)
  select id, outcome into prev from public.payments where mp_payment_id = p_payment_id;
  if prev.id is not null then
    perform public.payment_log(prev.id, p_raw);
    return jsonb_build_object('status', 'already_processed', 'payment', prev.id, 'outcome', prev.outcome);
  end if;
  -- pagos confirmados antes del Bloque 1 (quedaron en bookings.mp_payment_id)
  if exists (select 1 from public.bookings where mp_payment_id = p_payment_id) then
    return jsonb_build_object('status', 'already_processed');
  end if;
  begin
    return public.confirm_payment_core(p_booking_ids, p_payment_id, p_amount, p_provider, p_account, p_fee_mp, p_collector, p_raw, p_status_detail);
  exception
    -- pasajeros: que suban. Dos avisos a la vez chocan en unique_violation y el reintento termina en already_processed.
    when deadlock_detected or serialization_failure or lock_not_available or query_canceled or unique_violation then
      raise;
    when others then
      -- nunca falla ante un pago aprobado: queda registrado para revisar, con el error
      pid := coalesce(p_provider, (select min(provider_id) from public.bookings where id = any(coalesce(p_booking_ids, '{}'))));
      insert into public.payments (mp_payment_id, provider_id, mp_account_id, collector_id, booking_ids, amount, outcome, review_reasons, mp_status_detail)
      values (p_payment_id, pid, coalesce(p_account, (select id from public.mp_accounts where provider_id = pid and status = 'active')),
              left(p_collector, 40), coalesce(p_booking_ids, '{}'), greatest(coalesce(p_amount, 0), 0), 'review',
              array['error: ' || left(sqlerrm, 200)], left(p_status_detail, 60))
      on conflict (mp_payment_id) do nothing
      returning id into pay_id;
      perform public.payment_log(pay_id, p_raw);
      return jsonb_build_object('status', 'review', 'payment', pay_id, 'error', sqlerrm);
  end;
end $$;

-- Cancelaciones del sistema: el turno queda 'expired' (con lo cobrado y su devolución), nunca 'cancelled_provider'.
create or replace function public.confirm_payment_core(p_booking_ids bigint[], p_payment_id text, p_amount int,
                                                       p_provider bigint, p_account bigint, p_fee_mp int, p_collector text,
                                                       p_raw jsonb, p_status_detail text)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare ids bigint[] := array(select distinct x from unnest(coalesce(p_booking_ids, '{}')) x where x is not null);
        pid bigint; acct bigint; uid uuid; nm text; due int; fee_exp int; pay_id bigint; r record;
        left_amt int := greatest(coalesce(p_amount, 0), 0); pay int; fee_part int; short boolean; why text;
        reasons text[] := '{}'; ok int := 0; back int := 0; first_ok bigint;
begin
  pid := coalesce(p_provider, (select min(provider_id) from public.bookings where id = any(ids)));
  acct := coalesce(p_account, (select id from public.mp_accounts where provider_id = pid and status = 'active'));
  -- lo que se debía: seña + comisión de los turnos de ESTE prestador que vinieron en el pago
  select sum(deposit + client_fee - paid_wallet), sum(client_fee), min(client_id::text)::uuid, min(client_name)
    into due, fee_exp, uid, nm
    from public.bookings where id = any(ids) and provider_id = pid and source = 'app';
  due := coalesce(due, 0); fee_exp := coalesce(fee_exp, 0);
  if exists (select 1 from unnest(ids) x where not exists (select 1 from public.bookings b where b.id = x and b.provider_id = pid and b.source = 'app')) then
    reasons := array_append(reasons, 'other_provider');      -- turnos de otro prestador o que no existen: no se tocan
  end if;
  -- comisión: la que informa Mercado Pago tiene que ser la calculada por la base
  if fee_exp > 0 and p_fee_mp is null then reasons := array_append(reasons, 'fee_missing');
  elsif p_fee_mp is not null and p_fee_mp <> fee_exp then reasons := array_append(reasons, 'fee_mismatch'); end if;
  short := left_amt < due;                       -- D16: llegó menos → no se confirma nada y se devuelve todo
  if left_amt > due and due > 0 then reasons := array_append(reasons, 'amount_over'); end if;   -- D16: llegó más → se confirma y la diferencia se revisa

  insert into public.payments (mp_payment_id, provider_id, mp_account_id, collector_id, client_id, booking_ids, amount, fee_expected, fee_mp, mp_status_detail)
  values (p_payment_id, pid, acct, left(p_collector, 40), uid, ids, left_amt, fee_exp, p_fee_mp, left(p_status_detail, 60))
  returning id into pay_id;
  perform public.payment_log(pay_id, p_raw);

  for r in select * from public.bookings where id = any(ids) and provider_id = pid and source = 'app' order by starts_at for update loop
    pay := least(left_amt, r.deposit + r.client_fee - r.paid_wallet); left_amt := left_amt - pay;
    fee_part := least(pay, r.client_fee);
    why := null;
    if short then
      why := 'amount_short';
    elsif r.status not in ('hold', 'expired') or r.payment_id is not null then
      why := 'booking_unavailable';             -- cancelado (por el prestador, un bloqueo, una baja) o ya pagado por otro pago
    else
      begin
        update public.bookings set status = 'confirmed', hold_expires_at = null, payment_id = pay_id,
               paid_mp = pay - fee_part, app_fee = fee_part
         where id = r.id;
        ok := ok + 1; first_ok := coalesce(first_ok, r.id);
      exception when exclusion_violation then
        why := 'slot_taken';                     -- el hold venció y otro tomó el horario
      end;
    end if;
    insert into public.payment_bookings (payment_id, booking_id, amount, fee, result, reason)
    values (pay_id, r.id, pay, fee_part, case when why is null then 'confirmed' else 'refund' end, why);
    if why is not null and pay > 0 then
      if r.status in ('hold', 'expired') and r.payment_id is null then
        -- lo canceló el sistema, no el prestador: 'expired' con lo cobrado (el cliente ve que se le devuelve y por qué)
        update public.bookings set status = 'expired', hold_expires_at = null, payment_id = pay_id,
               paid_mp = pay - fee_part, app_fee = fee_part
         where id = r.id;
      end if;
      perform public.refund_request(r.id, pay_id, pay, why);
      back := back + 1;
    end if;
  end loop;
  -- nada de este prestador en el pago: se devuelve todo lo cobrado (sin turno)
  if not exists (select 1 from public.payment_bookings where payment_id = pay_id) and left_amt > 0 then
    perform public.refund_request(null, pay_id, left_amt, 'unknown_booking');
    left_amt := 0;
  end if;

  update public.payments set
    outcome = case when cardinality(reasons) > 0 then 'review' when ok > 0 and back = 0 then 'confirmed' when ok > 0 then 'partial' else 'refund' end,
    review_reasons = reasons, updated_at = now()
   where id = pay_id;
  if ok > 0 then
    if uid is not null then perform public.link_client(pid, uid, nm); end if;
    perform public.notify_booking(first_ok, 'conf');
  end if;
  return jsonb_build_object('status', 'processed', 'payment', pay_id, 'confirmed', ok, 'refunded', back, 'review', reasons, 'extra', left_amt);
end $$;

-- ---------- Cambios de estado en Mercado Pago ----------
-- 'approved' vuelve a poner el pago como aprobado (por ejemplo, un reclamo resuelto a favor del prestador); los motivos
-- quedan en review_reasons como historial. Cada reclamo o contracargo nuevo genera su aviso y vuelve a "Para revisar".
create or replace function public.payment_mp_update(p_payment_id text, p_status text, p_refunded int default 0,
                                                    p_status_detail text default null, p_raw jsonb default null,
                                                    p_provider bigint default null)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare pm record; r record; ours int; done_sum int; pend_sum int; n int := 0; reasons text[]; pay_id bigint; prov_name text; txt text;
        refd int := greatest(coalesce(p_refunded, 0), 0); nref text;
begin
  if p_status not in ('approved','refunded','cancelled','charged_back','in_mediation') then raise exception 'bad_status'; end if;
  select * into pm from public.payments where mp_payment_id = p_payment_id for update;
  if pm.id is null then
    -- aviso de un pago que no está registrado (por ejemplo, de antes del Bloque 1): queda para revisar
    if p_status = 'approved' then return jsonb_build_object('status', 'unknown_payment'); end if;
    insert into public.payments (mp_payment_id, provider_id, amount, mp_status, mp_status_detail, refunded_mp, outcome, review_reasons)
    values (p_payment_id, coalesce(p_provider, (select min(provider_id) from public.bookings where mp_payment_id = p_payment_id)),
            0, p_status, left(p_status_detail, 60), refd, 'review', array['unregistered_' || p_status])
    on conflict (mp_payment_id) do nothing returning id into pay_id;
    perform public.payment_log(pay_id, p_raw);
    return jsonb_build_object('status', 'review', 'payment', pay_id);
  end if;
  perform public.payment_log(pm.id, p_raw);
  select coalesce(sum(amount) filter (where status in ('done','resolved')), 0), coalesce(sum(amount) filter (where status in ('pending','failed')), 0)
    into done_sum, pend_sum from public.refunds where payment_id = pm.id;
  reasons := pm.review_reasons;
  select name into prov_name from public.providers where id = pm.provider_id;
  -- aviso nuevo por cada vez que pasa (un segundo reclamo del mismo pago es otro aviso)
  nref := p_payment_id || coalesce('#' || nullif((select count(*) from public.provider_notices
                                                  where provider_id = pm.provider_id and (ref = p_payment_id or ref like p_payment_id || '#%')), 0) + 1, '');

  if p_status = 'approved' then
    -- devolución parcial: tiene que coincidir con las de la app (hechas, o hechas + en curso)
    if refd > 0 and refd <> done_sum and refd <> done_sum + pend_sum and not ('partial_refund_mismatch' = any(reasons)) then
      reasons := array_append(reasons, 'partial_refund_mismatch');
    end if;
    update public.payments set mp_status = 'approved', refunded_mp = refd, mp_status_detail = left(p_status_detail, 60), review_reasons = reasons,
           outcome = case when cardinality(reasons) > cardinality(pm.review_reasons) then 'review' else outcome end,
           review_resolved_at = case when cardinality(reasons) > cardinality(pm.review_reasons) then null else review_resolved_at end,
           updated_at = now()
     where id = pm.id;
    return jsonb_build_object('status', 'ok', 'payment', pm.id);
  end if;
  if pm.mp_status = p_status then return jsonb_build_object('status', 'already_processed', 'payment', pm.id); end if;

  if p_status = 'in_mediation' then
    if not ('in_mediation' = any(reasons)) then reasons := array_append(reasons, 'in_mediation'); end if;
    insert into public.provider_notices (provider_id, kind, ref, body)
    values (pm.provider_id, 'mp_in_mediation', nref,
            'El cliente abrió un reclamo en Mercado Pago por el pago ' || p_payment_id || ' (' || public.money_txt(pm.amount) ||
            '). Respondelo desde tu cuenta de Mercado Pago. Tus turnos siguen como están.')
    on conflict do nothing;
    update public.payments set mp_status = p_status, mp_status_detail = left(p_status_detail, 60), review_reasons = reasons, outcome = 'review',
           review_resolved_at = null, review_resolved_by = null, updated_at = now()
     where id = pm.id;
    return jsonb_build_object('status', 'ok', 'payment', pm.id);
  end if;

  -- refunded / cancelled / charged_back: Mercado Pago ya le devolvió la plata al cliente.
  -- Si la app ya había pedido devolver todo, el aviso es la confirmación de esas devoluciones.
  ours := done_sum + pend_sum;
  if p_status = 'charged_back' and not ('charged_back' = any(reasons)) then reasons := array_append(reasons, 'charged_back'); end if;
  for r in select * from public.bookings where payment_id = pm.id and status = 'confirmed' and starts_at > now() order by starts_at for update loop
    update public.bookings set status = 'cancelled_refunded', hold_expires_at = null where id = r.id;
    perform public.stamp_refund(r.id);
    n := n + 1;
    if r.client_id is not null then
      txt := case when p_status = 'charged_back'
                  then 'Por el contracargo de tu pago en Mercado Pago, tu turno del ' || public.booking_when(r.id) || ' en ' || prov_name || ' quedó cancelado.'
                  else 'Mercado Pago te devolvió el pago, así que tu turno del ' || public.booking_when(r.id) || ' en ' || prov_name || ' quedó cancelado. Si querés, reservá de nuevo.' end;
      insert into public.client_messages (provider_id, user_id, body, kind, ref)
      values (r.provider_id, r.client_id, left(txt, 600), 'cancel', r.id::text) on conflict do nothing;
    end if;
  end loop;
  -- las devoluciones que la app tenía en curso: si cubrían todo el pago, son las que Mercado Pago acaba de informar (hechas);
  -- si no, ya no hacen falta (Mercado Pago devolvió el pago entero)
  for r in update public.refunds set status = case when ours >= pm.amount then 'done' else 'cancelled' end,
                  done_at = case when ours >= pm.amount then now() end,
                  last_error = case when ours >= pm.amount then null else 'Mercado Pago ya devolvió el pago (' || p_status || ')' end
            where payment_id = pm.id and status in ('pending','failed') returning booking_id, amount loop
    if r.booking_id is not null then
      update public.bookings set refund_pending = greatest(refund_pending - r.amount, 0) where id = r.booking_id;
    end if;
  end loop;
  if p_status = 'charged_back' or ours < pm.amount then
    insert into public.provider_notices (provider_id, kind, ref, body)
    values (pm.provider_id, case when p_status = 'charged_back' then 'mp_charged_back' else 'mp_refunded' end, nref,
            case when p_status = 'charged_back'
                 then 'El cliente pidió un contracargo del pago ' || p_payment_id || ' (' || public.money_txt(pm.amount) || ') a su banco.'
                 else 'El pago ' || p_payment_id || ' (' || public.money_txt(pm.amount) || ') se devolvió desde Mercado Pago.' end ||
            case when n > 0 then ' Se cancel' || case when n = 1 then 'ó 1 turno futuro' else 'aron ' || n || ' turnos futuros' end || ' de ese pago.' else '' end)
    on conflict do nothing;
  end if;
  update public.payments set mp_status = p_status, mp_status_detail = left(p_status_detail, 60), refunded_mp = greatest(refd, refunded_mp),
         review_reasons = reasons, outcome = case when cardinality(reasons) > 0 then 'review' else outcome end,
         review_resolved_at = case when p_status = 'charged_back' then null else review_resolved_at end, updated_at = now()
   where id = pm.id;
  return jsonb_build_object('status', 'ok', 'payment', pm.id, 'cancelled', n, 'ours', ours >= pm.amount);
end $$;

-- ---------- Cancelación del prestador: bloquea primero el pago y después el turno ----------
-- Mismo orden que payment_mp_update (pago → turnos): así dos operaciones sobre el mismo pago no se cruzan.
create or replace function public.cancel_by_provider(p_booking bigint) returns jsonb
language plpgsql security definer set search_path = public as $$
declare b record; bal int; rev int; waiting int; back int; pay_id bigint;
begin
  select payment_id into pay_id from public.bookings where id = p_booking;
  if pay_id is not null then perform 1 from public.payments where id = pay_id for update; end if;
  select * into b from public.bookings where id = p_booking for update;
  if b is null or not public.owns_provider(b.provider_id) then raise exception 'not_found'; end if;
  if b.status not in ('confirmed','hold') or b.source = 'block' then raise exception 'cannot_cancel'; end if;
  back := b.paid_mp + least(b.client_fee, b.app_fee);
  update public.bookings set status = 'cancelled_provider', hold_expires_at = null where id = b.id;
  perform public.refund_request(b.id, null, back, 'provider_cancelled');
  perform public.stamp_refund(b.id);
  if b.status = 'confirmed' then perform public.notify_booking(b.id, 'cancel'); end if;
  if b.client_id is not null then
    if b.paid_wallet > 0 then
      insert into public.wallet_movements (user_id, kind, amount, booking_id, note) values (b.client_id, 'refund', b.paid_wallet, b.id, 'Devolución: el prestador canceló');
    end if;
    if b.cashback > 0 then
      select balance into bal from public.wallets where user_id = b.client_id for update;
      rev := least(coalesce(bal,0), b.cashback);
      if rev > 0 then
        insert into public.wallet_movements (user_id, kind, amount, booking_id, note) values (b.client_id, 'reversal', -rev, b.id, 'Se descuenta el cashback del turno cancelado');
      end if;
    end if;
  end if;
  select count(*) into waiting from public.waitlist
   where provider_id = b.provider_id and day = (b.starts_at at time zone public.provider_tz(b.provider_id))::date;
  return jsonb_build_object('status','cancelled','refund_mp', back, 'refund_wallet', b.paid_wallet, 'waitlist', waiting);
end $$;

-- ---------- El cliente ve también las devoluciones de sus pagos sin turno ----------
drop policy if exists refunds_read on public.refunds;
create policy refunds_read on public.refunds for select to authenticated
  using (provider_id = (select public.my_provider()) or (select public.is_admin())
         or exists (select 1 from public.bookings b where b.id = booking_id and b.client_id = (select auth.uid()))
         or exists (select 1 from public.payments p where p.id = payment_id and p.client_id = (select auth.uid())));

-- ---------- "Para revisar": lo que falta devolver de cada pago y los avisos descartados ----------
create or replace function public.admin_review() returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'forbidden'; end if;
  return jsonb_build_object(
    'refunds', (select coalesce(jsonb_agg(x order by x.failed desc, x.created_at), '[]') from (
      select r.id, r.amount, r.reason, r.status, r.attempts, r.last_error, r.last_attempt_at, r.next_attempt_at, r.created_at,
             r.mp_payment_id, (r.status = 'failed') as failed, p.name as provider_name, b.client_name, b.starts_at
      from public.refunds r left join public.providers p on p.id = r.provider_id left join public.bookings b on b.id = r.booking_id
      where r.status = 'failed' or (r.status = 'pending' and r.attempts > 0)
      order by r.created_at limit 200) x),
    'payments', (select coalesce(jsonb_agg(x order by x.created_at), '[]') from (
      select pm.id, pm.mp_payment_id, pm.amount, pm.fee_expected, pm.fee_mp, pm.mp_status, pm.review_reasons, pm.created_at,
             pm.collector_id, (pm.mp_account_id is not null) as refundable_from_app,
             -- lo que falta devolver: lo cobrado que no respalda un turno que sigue en pie, menos lo ya devuelto o pedido
             greatest(pm.amount
                      - coalesce((select sum(pb.amount) from public.payment_bookings pb join public.bookings b on b.id = pb.booking_id
                                  where pb.payment_id = pm.id and pb.result = 'confirmed'
                                    and b.status in ('confirmed','done','no_show','cancelled_client')), 0)
                      - coalesce((select sum(r.amount) from public.refunds r where r.payment_id = pm.id and r.status <> 'cancelled'), 0), 0) as refundable,
             p.name as provider_name, (select min(b.client_name) from public.bookings b where b.payment_id = pm.id) as client_name
      from public.payments pm left join public.providers p on p.id = pm.provider_id
      where pm.outcome = 'review' and pm.review_resolved_at is null
      order by pm.created_at limit 200) x),
    'webhook_events', (select coalesce(jsonb_agg(x order by x.created_at desc), '[]') from (
      select e.id, e.mp_payment_id, e.reason, e.created_at, p.name as provider_name
      from public.mp_webhook_events e left join public.providers p on p.id = e.provider_id
      where e.created_at > now() - interval '30 days'
      order by e.created_at desc limit 50) x));
end $$;

-- ---------- admin_stats: las señas del mes cuentan solo lo que quedó cobrado ----------
create or replace function public.admin_stats() returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare tz text := 'America/Argentina/Buenos_Aires';
        m0 timestamptz := date_trunc('month', now() at time zone tz) at time zone tz;      -- 1° del mes (hora Argentina)
        m1 timestamptz := (date_trunc('month', now() at time zone tz) + interval '1 month') at time zone tz;
        p0 timestamptz := (date_trunc('month', now() at time zone tz) - interval '1 month') at time zone tz;
        p1 timestamptz := now() - interval '1 month';                                       -- mismo período del mes pasado
        rate numeric := public.commission(); r jsonb;
begin
  if not public.is_admin() then raise exception 'forbidden'; end if;
  with b as (select * from public.bookings where source = 'app' and starts_at >= p0 - interval '1 day' and starts_at < m1 + interval '1 day'),
  fee as (select *, case when app_fee > 0 or client_fee > 0 then app_fee else least(paid_mp, round(price * rate)::int) end as fee from b)
  select jsonb_build_object(
    'commission_pct', (select commission_pct from public.app_settings where id),
    'providers_active', (select count(*) from public.providers where status = 'active'),
    'providers_pending', (select count(*) from public.providers where status = 'pending'),
    'providers_suspended', (select count(*) from public.providers where status = 'suspended'),
    'new_providers_month', (select count(*) from public.providers where created_at >= m0 and status <> 'deleted'),
    'clients', (select count(*) from public.profiles),
    'new_clients_month', (select count(*) from public.profiles where created_at >= m0),
    'bookings_month', (select count(*) from fee where status in ('confirmed','done','no_show') and starts_at >= m0 and starts_at < m1),
    'bookings_prev', (select count(*) from fee where status in ('confirmed','done','no_show') and starts_at >= p0 and starts_at < p1),
    'gross_month', (select coalesce(sum(price),0) from fee where status in ('confirmed','done','no_show') and starts_at >= m0 and starts_at < m1),
    'gross_prev', (select coalesce(sum(price),0) from fee where status in ('confirmed','done','no_show') and starts_at >= p0 and starts_at < p1),
    -- Bloque 1: solo las señas que quedaron cobradas (no las devueltas: cancelaciones del prestador, pagos tardíos, devoluciones desde MP)
    'deposits_month', (select coalesce(sum(paid_mp),0) from public.bookings where source = 'app' and paid_mp > 0 and created_at >= m0
                        and (status in ('confirmed','done','no_show','cancelled_client') or (status = 'cancelled_provider' and settle_by_provider))),
    'commission_month', (select coalesce(sum(public.booking_fee(x, rate)),0) from public.bookings x
                          where source = 'app' and paid_mp > 0 and (status in ('confirmed','done','no_show','cancelled_client') or (status = 'cancelled_provider' and settle_by_provider)) and created_at >= m0),
    'commission_prev', (select coalesce(sum(public.booking_fee(x, rate)),0) from public.bookings x
                          where source = 'app' and paid_mp > 0 and (status in ('confirmed','done','no_show','cancelled_client') or (status = 'cancelled_provider' and settle_by_provider)) and created_at >= p0 and created_at < p1),
    'no_show_month', (select count(*) from fee where status = 'no_show' and starts_at >= m0 and starts_at < m1),
    'cancelled_month', (select count(*) from fee where status = 'cancelled_client' and starts_at >= m0 and starts_at < m1),
    'mp_missing', (select count(*) from public.providers p join public.provider_private pp on pp.provider_id = p.id where p.status = 'active' and not pp.mp_connected),
    'stamp_cards', (select count(distinct s.provider_id) from public.services s join public.provider_settings st on st.provider_id = s.provider_id and st.stamps_on where s.stamp_goal is not null and s.active),
    'by_category', (select coalesce(jsonb_object_agg(category_id, n), '{}') from (select category_id, count(*) n from public.provider_categories where active group by 1) x),
    'by_category_month', (select coalesce(jsonb_object_agg(category_id, n), '{}') from (select s.category_id, count(*) n from fee f join public.services s on s.id = f.service_id
                           where f.status in ('confirmed','done','no_show') and f.starts_at >= m0 and f.starts_at < m1 group by 1) x),
    'by_day', (select coalesce(jsonb_agg(jsonb_build_object('day', to_char(d.day, 'YYYY-MM-DD'), 'n', coalesce(x.n,0), 'gross', coalesce(x.gross,0), 'fee', coalesce(x.fee,0)) order by d.day), '[]')
               from (select g::date as day from generate_series((now() at time zone tz)::date - 29, (now() at time zone tz)::date, interval '1 day') g) d
               left join (select (starts_at at time zone tz)::date as day, count(*) n, sum(price) gross, sum(fee) fee from fee
                          where status in ('confirmed','done','no_show') group by 1) x on x.day = d.day),
    'top', (select coalesce(jsonb_agg(t order by t.activity desc, t.id), '[]') from (
              select p.id, p.name, p.activity, p.photo_path, p.hue,
                     (select array_agg(pc.category_id order by pc.is_primary desc) from public.provider_categories pc where pc.provider_id = p.id) as cats
              from public.providers p where p.status = 'active' order by p.activity desc, p.id limit 5) t)
  ) into r;
  return r;
end $$;

-- ---------- Permisos de ejecución ----------
revoke execute on function public.mp_account_refresh_claim(bigint, int), public.mp_account_refreshed(bigint, text, text, int),
  public.mp_account_refresh_release(bigint),
  public.mp_account_error(bigint, text, boolean), public.mp_webhook_event(text, bigint, bigint, text),
  public.payment_review(text, bigint, text, bigint[], int, text, jsonb), public.mp_clean(jsonb),
  public.admin_refund_create(bigint, bigint, int, text),
  public.confirm_payment(bigint[], text, int, bigint, bigint, int, text, jsonb, text),
  public.confirm_payment_core(bigint[], text, int, bigint, bigint, int, text, jsonb, text),
  public.payment_mp_update(text, text, int, text, jsonb, bigint), public.admin_review()
  from public, anon, authenticated;
grant execute on function public.admin_refund_create(bigint, bigint, int, text), public.admin_review(), public.admin_stats() to authenticated;
grant execute on function public.mp_account_refresh_claim(bigint, int), public.mp_account_refreshed(bigint, text, text, int),
  public.mp_account_refresh_release(bigint),
  public.mp_account_error(bigint, text, boolean), public.mp_webhook_event(text, bigint, bigint, text),
  public.payment_review(text, bigint, text, bigint[], int, text, jsonb),
  public.confirm_payment(bigint[], text, int, bigint, bigint, int, text, jsonb, text),
  public.payment_mp_update(text, text, int, text, jsonb, bigint)
  to service_role;

-- ===================== 20261024142729_cancelar_con_pago_bloqueado.sql =====================
-- =====================================================================
-- TuTiempo · Bloque 1 · cancel_by_provider con el pago correcto bloqueado
-- Bloquea primero el pago y después el turno (mismo orden que payment_mp_update). Si entre la lectura sin bloqueo y el
-- bloqueo del turno cambió su payment_id (un hold que se pagó justo), repite con el pago correcto. Todo lo demás
-- (estado, monto a devolver, pago de la devolución) sale de la lectura bloqueada.
-- No cambia datos.
-- =====================================================================
create or replace function public.cancel_by_provider(p_booking bigint) returns jsonb
language plpgsql security definer set search_path = public as $$
declare b record; bal int; rev int; waiting int; back int; pay_id bigint; tries int := 0;
begin
  loop
    select payment_id into pay_id from public.bookings where id = p_booking;
    if pay_id is not null then perform 1 from public.payments where id = pay_id for update; end if;
    select * into b from public.bookings where id = p_booking for update;
    exit when b is null or b.payment_id is not distinct from pay_id;
    -- se pagó entre la lectura y el bloqueo: otra vuelta, ahora con ese pago (el turno sigue bloqueado)
    tries := tries + 1;
    if tries >= 3 then raise exception 'busy_retry' using errcode = 'serialization_failure'; end if;
  end loop;
  if b is null or not public.owns_provider(b.provider_id) then raise exception 'not_found'; end if;
  if b.status not in ('confirmed','hold') or b.source = 'block' then raise exception 'cannot_cancel'; end if;
  back := b.paid_mp + least(b.client_fee, b.app_fee);
  update public.bookings set status = 'cancelled_provider', hold_expires_at = null where id = b.id;
  perform public.refund_request(b.id, b.payment_id, back, 'provider_cancelled');
  perform public.stamp_refund(b.id);
  if b.status = 'confirmed' then perform public.notify_booking(b.id, 'cancel'); end if;
  if b.client_id is not null then
    if b.paid_wallet > 0 then
      insert into public.wallet_movements (user_id, kind, amount, booking_id, note) values (b.client_id, 'refund', b.paid_wallet, b.id, 'Devolución: el prestador canceló');
    end if;
    if b.cashback > 0 then
      select balance into bal from public.wallets where user_id = b.client_id for update;
      rev := least(coalesce(bal,0), b.cashback);
      if rev > 0 then
        insert into public.wallet_movements (user_id, kind, amount, booking_id, note) values (b.client_id, 'reversal', -rev, b.id, 'Se descuenta el cashback del turno cancelado');
      end if;
    end if;
  end if;
  select count(*) into waiting from public.waitlist
   where provider_id = b.provider_id and day = (b.starts_at at time zone public.provider_tz(b.provider_id))::date;
  return jsonb_build_object('status','cancelled','refund_mp', back, 'refund_wallet', b.paid_wallet, 'waitlist', waiting);
end $$;

-- ===================== 20261025171952_seguridad.sql =====================
-- =====================================================================
-- TuTiempo · Bloque 2a · Seguridad y datos (H13, H26, H29)
-- - Devoluciones automáticas: pg_cron llama a mp-refunds cada 10 minutos con pg_net. La URL del proyecto y la clave
--   del cron (CRON_SECRET) salen de Vault (vault.decrypted_secrets): no quedan escritas en el SQL ni en el repo.
-- - Limpieza diaria: intentos de conexión con Mercado Pago (mp_oauth_states) de más de 1 día y avisos descartados
--   (mp_webhook_events) de más de 180 días que no sean de un pago en revisión.
-- - mp_accounts: las llaves se guardan cifradas por las Edge Functions (formato "v<n>:<iv>:<cifrado>"); la base rechaza
--   una llave nueva en texto plano. Una cuenta activa siempre tiene mp_user_id.
-- - provider_secrets se borra (D21: sin uso desde el Bloque 1).
-- =====================================================================
set search_path = public, extensions;

-- ---------- Devoluciones automáticas (cron + Vault) ----------
-- Secretos que carga Bruno en Vault (docs/02): tt_project_url (https://<proyecto>.supabase.co) y tt_cron_secret
-- (la misma CRON_SECRET que tiene mp-refunds como secreto de la función).
create or replace function public.run_refunds() returns bigint
language plpgsql security definer set search_path = public as $$
declare url text; key text;
begin
  select decrypted_secret into url from vault.decrypted_secrets where name = 'tt_project_url';
  select decrypted_secret into key from vault.decrypted_secrets where name = 'tt_cron_secret';
  if coalesce(url, '') = '' or coalesce(key, '') = '' then
    raise warning 'run_refunds: faltan tt_project_url o tt_cron_secret en Vault (ver docs/02)';
    return null;
  end if;
  return net.http_post(
    url := rtrim(url, '/') || '/functions/v1/mp-refunds',
    headers := jsonb_build_object('Authorization', 'Bearer ' || key, 'Content-Type', 'application/json'),
    body := '{}'::jsonb,
    timeout_milliseconds := 30000);
end $$;

-- ---------- Limpieza diaria (H13, H29) ----------
create or replace function public.daily_cleanup() returns jsonb
language plpgsql security definer set search_path = public as $$
declare n_states int; n_events int;
begin
  delete from public.mp_oauth_states where created_at < now() - interval '1 day';
  get diagnostics n_states = row_count;
  delete from public.mp_webhook_events e
   where e.created_at < now() - interval '180 days'
     and not exists (select 1 from public.payments p where p.mp_payment_id = e.mp_payment_id
                     and p.outcome = 'review' and p.review_resolved_at is null);
  get diagnostics n_events = row_count;
  return jsonb_build_object('oauth_states', n_states, 'webhook_events', n_events);
end $$;

-- Tareas programadas (requiere pg_cron y pg_net activos en Supabase → Database → Extensions). Si no están, este bloque
-- no hace nada y se puede volver a correr después (cron.schedule con el mismo nombre actualiza la tarea).
do $$ begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    if exists (select 1 from pg_extension where extname = 'pg_net') then
      perform cron.schedule('tt-refunds', '*/10 * * * *', 'select public.run_refunds()');
    end if;
    perform cron.schedule('tt-cleanup', '17 3 * * *', 'select public.daily_cleanup()');
  end if;
end $$;

-- ---------- Cuentas activas siempre con mp_user_id (H26) ----------
alter table public.provider_notices drop constraint if exists provider_notices_kind_check;
-- (incluye 'mp_cost', de D30 / 20261101120000_cobro_d30.sql: así esta migración se puede volver a correr sobre una base
-- que ya tiene ese aviso)
alter table public.provider_notices add constraint provider_notices_kind_check
  check (kind in ('mp_refunded','mp_charged_back','mp_in_mediation','mp_reconnect','mp_cost')) not valid;  -- la migración más nueva la vuelve a crear validada (TODO_EN_UNO.sql se puede volver a correr)
-- las activas sin id (llaves viejas copiadas de provider_secrets) dejan de cobrar y el prestador recibe el aviso
do $$ declare r record; begin
  for r in update public.mp_accounts set status = 'refunds_only', disconnected_at = now(),
                  last_error = 'Cuenta sin id de Mercado Pago: hay que volver a conectarla'
            where status = 'active' and mp_user_id is null returning id, provider_id loop
    insert into public.provider_notices (provider_id, kind, ref, body)
    values (r.provider_id, 'mp_reconnect', 'cuenta-' || r.id,
            'Tenés que volver a conectar tu cuenta de Mercado Pago para seguir recibiendo reservas con seña (Perfil → Cobros).')
    on conflict do nothing;
  end loop;
end $$;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'mp_accounts_active_user') then
    alter table public.mp_accounts add constraint mp_accounts_active_user check (status <> 'active' or mp_user_id is not null);
  end if;
end $$;

-- ---------- Llaves cifradas (H13) ----------
-- Las cifra mp-oauth / mp-refunds (AES-256-GCM, ver supabase/functions/_shared/util.ts). La base no puede descifrarlas:
-- solo comprueba que una llave nueva no llegue en texto plano. Las viejas en texto plano se tratan como cuenta a
-- reconectar cuando una función las lee.
create or replace function public.mp_accounts_encrypted() returns trigger
language plpgsql set search_path = public as $$
begin
  if new.access_token is not null and (tg_op = 'INSERT' or new.access_token is distinct from old.access_token)
     and new.access_token !~ '^v[0-9]+:[A-Za-z0-9+/=]+:[A-Za-z0-9+/=]+$' then
    raise exception 'token_not_encrypted' using errcode = 'check_violation';
  end if;
  if new.refresh_token is not null and (tg_op = 'INSERT' or new.refresh_token is distinct from old.refresh_token)
     and new.refresh_token !~ '^v[0-9]+:[A-Za-z0-9+/=]+:[A-Za-z0-9+/=]+$' then
    raise exception 'token_not_encrypted' using errcode = 'check_violation';
  end if;
  return new;
end $$;
drop trigger if exists mp_accounts_encrypted on public.mp_accounts;
create trigger mp_accounts_encrypted before insert or update of access_token, refresh_token on public.mp_accounts
  for each row execute function public.mp_accounts_encrypted();

-- ---------- provider_secrets (D21) ----------
drop table if exists public.provider_secrets;

-- ---------- Permisos ----------
revoke execute on function public.run_refunds(), public.daily_cleanup(), public.mp_accounts_encrypted() from public, anon, authenticated;
grant execute on function public.run_refunds(), public.daily_cleanup() to service_role;

-- ===================== 20261025181645_llaves_sin_cifrar.sql =====================
-- =====================================================================
-- TuTiempo · Bloque 2a · Ninguna llave en texto plano en mp_accounts
-- Las llaves copiadas de provider_secrets en el Bloque 1 (legacy) están sin cifrar y la base no las puede cifrar (la
-- clave la tienen solo las Edge Functions). Se borran: access_token y refresh_token en null, con el motivo en
-- last_error. Si la cuenta cobraba, pasa a "solo devoluciones" y el prestador recibe el aviso para volver a conectar
-- (al reconectar la misma cuenta de Mercado Pago, la fila recupera llaves cifradas y vuelve a cobrar).
-- Idempotente: una segunda corrida no encuentra llaves sin cifrar.
-- =====================================================================
do $$ declare r record; begin
  for r in
    with plain as (
      select id, status as was from public.mp_accounts
       where (access_token is not null and access_token !~ '^v[0-9]+:[A-Za-z0-9+/=]+:[A-Za-z0-9+/=]+$')
          or (refresh_token is not null and refresh_token !~ '^v[0-9]+:[A-Za-z0-9+/=]+:[A-Za-z0-9+/=]+$')
       for update)
    update public.mp_accounts a
       set access_token = null, refresh_token = null, refreshing_until = null,
           last_error = 'Llave sin cifrar: hay que reconectar',
           status = case when a.status = 'active' then 'refunds_only' else a.status end,
           disconnected_at = case when a.status = 'active' then now() else a.disconnected_at end
      from plain where a.id = plain.id
    returning a.id, a.provider_id, plain.was
  loop
    if r.was = 'active' then
      insert into public.provider_notices (provider_id, kind, ref, body)
      values (r.provider_id, 'mp_reconnect', 'cuenta-' || r.id,
              'Tenés que volver a conectar tu cuenta de Mercado Pago para seguir recibiendo reservas con seña (Perfil → Cobros).')
      on conflict do nothing;
    end if;
  end loop;
end $$;

-- ===================== 20261025194744_dni.sql =====================
-- =====================================================================
-- TuTiempo · Bloque 2b · DNI del prestador (H10)
-- - El DNI ya no viaja en los metadatos de la cuenta (auth.users): lo guarda el dueño con set_my_dni() (o el alta,
--   register_provider, cuando ya hay sesión). Se borra el que haya quedado en raw_user_meta_data.
-- - Número: 7 u 8 dígitos, único entre prestadores no eliminados (trigger provider_private_dni_unique).
-- - Fotos: frente y dorso en el bucket privado "dni", en la carpeta del dueño (<usuario>/frente-<n>.<ext> y
--   <usuario>/dorso-<n>.<ext>). Sube solo el dueño, las ve solo el admin (URL firmada, ver m-admin.js).
-- - Activar = verificar: admin_set_provider(…, 'active') exige número y las dos fotos, marca dni_verified y guarda
--   quién y cuándo (provider_private.dni_verified_by / dni_verified_at).
-- =====================================================================
set search_path = public, extensions;

-- ---------- Quién y cuándo verificó ----------
alter table public.provider_private add column if not exists dni_verified_at timestamptz;
alter table public.provider_private add column if not exists dni_verified_by uuid references auth.users(id) on delete set null;

-- ---------- DNI único entre prestadores no eliminados ----------
-- El estado está en providers, así que no alcanza un índice único: lo controla un trigger, con un candado por número
-- para que dos altas a la vez con el mismo DNI no pasen las dos. Los eliminados no cuentan y no se les borra nada.
do $$
declare dup text;
begin
  select string_agg(format('DNI terminado en %s (prestadores %s)', right(dni_number, 3), ids), '; ') into dup
    from (select pp.dni_number, string_agg(pp.provider_id::text, ', ' order by pp.provider_id) as ids
            from public.provider_private pp join public.providers p on p.id = pp.provider_id
           where pp.dni_number is not null and p.status <> 'deleted'
           group by pp.dni_number having count(*) > 1) d;
  if dup is not null then
    raise exception 'dni_duplicado: hay prestadores con el mismo DNI (%). Resolverlo a mano antes de esta migración (docs/02).', dup;
  end if;
end $$;
create or replace function public.provider_private_dni_unique() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.dni_number is not null and (tg_op = 'INSERT' or new.dni_number is distinct from old.dni_number) then
    perform pg_advisory_xact_lock(hashtext('tt-dni:' || new.dni_number));
    if exists (select 1 from public.provider_private pp join public.providers p on p.id = pp.provider_id
                where pp.dni_number = new.dni_number and pp.provider_id <> new.provider_id and p.status <> 'deleted') then
      raise exception 'dni_taken' using errcode = 'unique_violation';
    end if;
  end if;
  return new;
end $$;
drop trigger if exists provider_private_dni_unique on public.provider_private;
create trigger provider_private_dni_unique before insert or update of dni_number on public.provider_private
  for each row execute function public.provider_private_dni_unique();

-- ---------- Fotos cargadas (frente y dorso) ----------
create or replace function public.dni_photos(p_owner uuid) returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'front', exists (select 1 from storage.objects o where o.bucket_id = 'dni' and o.name like p_owner::text || '/frente-%'),
    'back',  exists (select 1 from storage.objects o where o.bucket_id = 'dni' and o.name like p_owner::text || '/dorso-%'))
$$;

-- solo el dueño sube, en su carpeta y con el nombre de frente o dorso; solo el admin lee (ya estaba: dni_admin)
drop policy if exists dni_upload on storage.objects;
create policy dni_upload on storage.objects for insert to authenticated
  with check (bucket_id = 'dni' and name ~ ('^' || auth.uid()::text || '/(frente|dorso)-[0-9]{1,15}\.(jpg|jpeg|png|webp|pdf)$'));

-- ---------- El dueño carga su número ----------
create or replace function public.set_my_dni(p_dni text) returns void
language plpgsql security definer set search_path = public as $$
declare pid bigint := public.my_provider(); verified boolean;
begin
  if pid is null then raise exception 'not_provider'; end if;
  select dni_verified into verified from public.providers where id = pid;
  if verified then raise exception 'dni_locked'; end if;   -- ya verificado: lo cambia solo TuTiempo
  if coalesce(p_dni, '') !~ '^[0-9]{7,8}$' then raise exception 'bad_dni'; end if;
  begin
    update public.provider_private set dni_number = p_dni where provider_id = pid;
  exception when unique_violation then
    raise exception 'dni_taken';
  end;
end $$;

-- estado de la verificación para el panel del prestador (sin mostrar el número)
create or replace function public.my_dni_status() returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare pid bigint := public.my_provider(); r jsonb;
begin
  if pid is null then raise exception 'not_provider'; end if;
  select jsonb_build_object('number', pp.dni_number is not null, 'verified', p.dni_verified, 'verified_at', pp.dni_verified_at)
         || public.dni_photos(p.owner_id)
    into r
    from public.providers p join public.provider_private pp on pp.provider_id = p.id where p.id = pid;
  return r;
end $$;

-- ---------- Alta: el DNI es opcional (sin sesión todavía no se puede guardar; lo carga después con set_my_dni) ----------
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
  if p_dni is not null and exists (select 1 from public.provider_private pp join public.providers pr on pr.id = pp.provider_id
                                    where pp.dni_number = p_dni and pr.status <> 'deleted') then raise exception 'dni_taken'; end if;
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
   (pid,'r24',true,'{nombre}, te recordamos tu turno mañana a las {hora} en {barberia}. ¿Venís? Confirmá acá: {link}'),
   (pid,'r2',true,'¡Nos vemos a las {hora}! Si te demorás, avisá con un toque: {link}'),
   (pid,'rev',true,'¡Gracias por venir, {nombre}! ¿Nos dejás tu opinión? {link}'),
   (pid,'back',true,'{nombre}, ya te toca tu próximo turno. ¿Te reservo? Elegí tu horario: {link}'),
   (pid,'bday',false,'¡Feliz cumpleaños, {nombre}! Este mes tenés 15% off. Reservá: {link}');
  return pid;
end $$;

-- ---------- Activar = verificar ----------
create or replace function public.admin_set_provider(pid bigint, p_status text, p_verified boolean) returns void
language plpgsql security definer set search_path = public as $$
declare p record; ph jsonb;
begin
  if not public.is_admin() then raise exception 'forbidden'; end if;
  if p_status not in ('pending','active','suspended') then raise exception 'bad_status'; end if;
  select pr.id, pr.owner_id, pr.dni_verified, pp.dni_number into p
    from public.providers pr left join public.provider_private pp on pp.provider_id = pr.id
   where pr.id = pid and pr.status <> 'deleted' for update of pr;
  if p.id is null then return; end if;
  if p_status = 'active' then
    if p.dni_number is null then raise exception 'dni_missing'; end if;
    ph := public.dni_photos(p.owner_id);
    if not ((ph->>'front')::boolean and (ph->>'back')::boolean) then raise exception 'dni_photos_missing'; end if;
    update public.providers set status = 'active', dni_verified = true, updated_at = now() where id = pid;
    if not p.dni_verified then
      update public.provider_private set dni_verified_at = now(), dni_verified_by = auth.uid() where provider_id = pid;
    end if;
  else
    update public.providers set status = p_status, dni_verified = coalesce(p_verified, dni_verified), updated_at = now() where id = pid;
  end if;
end $$;

-- el listado del admin muestra el número, las fotos cargadas y quién verificó
create or replace function public.admin_providers(p_status text default null) returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'forbidden'; end if;
  return (select coalesce(jsonb_agg(x order by x.pending desc, x.activity desc, x.created_at desc), '[]') from (
    select p.id, p.name, p.slug, p.status, p.dni_verified, p.owner_id, p.created_at, p.rating_avg, p.rating_count, p.activity, (p.status = 'pending') as pending,
           (select array_agg(pc.category_id order by pc.is_primary desc, pc.category_id) from public.provider_categories pc where pc.provider_id = p.id) as categories,
           (select count(*) from public.bookings b where b.provider_id = p.id and b.source = 'app' and b.status in ('confirmed','done') and b.starts_at >= date_trunc('month', now())) as bookings_month,
           pp.mp_connected, pp.dni_number, pp.dni_verified_at,
           (select pr.full_name from public.profiles pr where pr.id = pp.dni_verified_by) as dni_verified_by,
           public.dni_photos(p.owner_id) as dni_photos,
           (select coalesce(jsonb_agg(jsonb_build_object('id', n.id, 'body', n.body, 'at', n.created_at) order by n.created_at desc), '[]')
              from (select * from public.admin_notes an where an.provider_id = p.id order by an.created_at desc limit 30) n) as notes
    from public.providers p left join public.provider_private pp on pp.provider_id = p.id
    where p.status <> 'deleted' and (p_status is null or p.status = p_status)
    order by (p.status = 'pending') desc, p.activity desc, p.created_at desc limit 500) x);
end $$;

-- ---------- Ningún DNI en los metadatos de la cuenta ----------
update auth.users set raw_user_meta_data = (raw_user_meta_data - 'dni') #- '{provider_reg,dni}'
 where raw_user_meta_data ? 'dni' or raw_user_meta_data #> '{provider_reg,dni}' is not null;
do $$ begin
  if to_regclass('auth.identities') is not null then
    execute $q$update auth.identities set identity_data = (identity_data - 'dni') #- '{provider_reg,dni}'
                where identity_data ? 'dni' or identity_data #> '{provider_reg,dni}' is not null$q$;
  end if;
end $$;

-- ---------- Permisos ----------
-- el dueño lee de provider_private solo lo que usa el panel: ni el DNI ni quién lo verificó viajan al navegador
-- (en 0003, "grant select, update (phone, monthly_goal)" daba select sobre toda la fila)
revoke select on public.provider_private from anon, authenticated;
grant select (provider_id, phone, monthly_goal, mp_connected, mp_user_id) on public.provider_private to authenticated;
revoke execute on function public.dni_photos(uuid), public.set_my_dni(text), public.my_dni_status(), public.provider_private_dni_unique()
  from public, anon, authenticated;
grant execute on function public.set_my_dni(text), public.my_dni_status() to authenticated;

-- ===================== 20261025200359_cobros_revision.sql =====================
-- =====================================================================
-- TuTiempo · Bloque 2b · Cobros: lo que el admin tiene que ver y poder resolver
-- - Cuentas de Mercado Pago con error (llave que no se puede descifrar, renovación fallida, llave sin cifrar): aparecen
--   en "Para revisar" con el prestador, la cuenta, el error y desde cuándo (mp_accounts.last_error_at).
-- - H27 "Reprocesar": un pago que quedó para revisar por un error inesperado (motivo "error: …") se vuelve a procesar
--   con confirm_payment_core, solo si sus turnos siguen en hold/expired sin pago; en la misma transacción se borra el
--   registro de revisión y queda quién, cuándo y por qué (payments.reprocessed).
-- - H28: cuando un pago llega tarde y se devuelve (horario ocupado, turno ya cancelado, monto de menos, sin turno), el
--   prestador recibe un aviso, uno por pago, con el total que se devuelve desde su cuenta (kind 'mp_refunded', ref 'tarde-…').
-- No borra datos (salvo el registro de revisión que reemplaza el reproceso).
-- =====================================================================
set search_path = public, extensions;

-- ---------- Desde cuándo tiene error una cuenta ----------
alter table public.mp_accounts add column if not exists last_error_at timestamptz;
update public.mp_accounts set last_error_at = coalesce(refreshed_at, connected_at) where last_error is not null and last_error_at is null;
create or replace function public.mp_accounts_error_since() returns trigger
language plpgsql set search_path = public as $$
begin
  if new.last_error is null then
    new.last_error_at := null;
  elsif tg_op = 'INSERT' or old.last_error is null then
    new.last_error_at := now();               -- el primer error; si cambia el texto, sigue la misma fecha
  end if;
  return new;
end $$;
drop trigger if exists mp_accounts_error_since on public.mp_accounts;
create trigger mp_accounts_error_since before insert or update of last_error on public.mp_accounts
  for each row execute function public.mp_accounts_error_since();

-- ---------- El error inesperado guarda también la comisión que informó Mercado Pago (para poder reprocesar) ----------
create or replace function public.confirm_payment(p_booking_ids bigint[], p_payment_id text, p_amount int,
                                                  p_provider bigint default null, p_account bigint default null,
                                                  p_fee_mp int default null, p_collector text default null,
                                                  p_raw jsonb default null, p_status_detail text default null)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare prev record; pay_id bigint; pid bigint;
begin
  if coalesce(p_payment_id, '') = '' then raise exception 'bad_payment'; end if;
  -- el mismo aviso dos veces: no se hace nada (solo se guarda la consulta)
  select id, outcome into prev from public.payments where mp_payment_id = p_payment_id;
  if prev.id is not null then
    perform public.payment_log(prev.id, p_raw);
    return jsonb_build_object('status', 'already_processed', 'payment', prev.id, 'outcome', prev.outcome);
  end if;
  -- pagos confirmados antes del Bloque 1 (quedaron en bookings.mp_payment_id)
  if exists (select 1 from public.bookings where mp_payment_id = p_payment_id) then
    return jsonb_build_object('status', 'already_processed');
  end if;
  begin
    return public.confirm_payment_core(p_booking_ids, p_payment_id, p_amount, p_provider, p_account, p_fee_mp, p_collector, p_raw, p_status_detail);
  exception
    -- pasajeros: que suban. Dos avisos a la vez chocan en unique_violation y el reintento termina en already_processed.
    when deadlock_detected or serialization_failure or lock_not_available or query_canceled or unique_violation then
      raise;
    when others then
      -- nunca falla ante un pago aprobado: queda registrado para revisar, con el error
      pid := coalesce(p_provider, (select min(provider_id) from public.bookings where id = any(coalesce(p_booking_ids, '{}'))));
      insert into public.payments (mp_payment_id, provider_id, mp_account_id, collector_id, booking_ids, amount, fee_mp, outcome, review_reasons, mp_status_detail)
      values (p_payment_id, pid, coalesce(p_account, (select id from public.mp_accounts where provider_id = pid and status = 'active')),
              left(p_collector, 40), coalesce(p_booking_ids, '{}'), greatest(coalesce(p_amount, 0), 0), p_fee_mp, 'review',
              array['error: ' || left(sqlerrm, 200)], left(p_status_detail, 60))
      on conflict (mp_payment_id) do nothing
      returning id into pay_id;
      perform public.payment_log(pay_id, p_raw);
      return jsonb_build_object('status', 'review', 'payment', pay_id, 'error', sqlerrm);
  end;
end $$;

-- ---------- H27: Reprocesar ----------
alter table public.payments add column if not exists reprocessed jsonb;   -- {at, by, note, error}: quién lo reprocesó y por qué

-- se puede reprocesar: en revisión, solo por errores inesperados, sin devoluciones ni turnos ligados todavía, y con sus
-- turnos de la app todavía en hold/expired sin pago
create or replace function public.payment_reprocessable(p_payment bigint) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (
    select 1 from public.payments pm
     where pm.id = p_payment and pm.outcome = 'review' and pm.review_resolved_at is null
       and cardinality(pm.review_reasons) > 0
       and not exists (select 1 from unnest(pm.review_reasons) r where r not like 'error: %')
       and not exists (select 1 from public.payment_bookings pb where pb.payment_id = pm.id)
       and not exists (select 1 from public.refunds rf where rf.payment_id = pm.id)
       and not exists (select 1 from public.bookings b where b.payment_id = pm.id)
       and exists (select 1 from public.bookings b where b.id = any(pm.booking_ids))
       and not exists (select 1 from public.bookings b where b.id = any(pm.booking_ids)
                         and (b.status not in ('hold','expired') or b.payment_id is not null)))
$$;

create or replace function public.admin_reprocess(p_payment bigint, p_note text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare txt text := left(btrim(regexp_replace(coalesce(p_note, ''), '[[:cntrl:]]', ' ', 'g')), 500);
        pm record; fee int; res jsonb; new_id bigint;
begin
  if not public.is_admin() then raise exception 'forbidden'; end if;
  if char_length(txt) < 3 then raise exception 'note_required'; end if;
  select * into pm from public.payments where id = p_payment for update;
  if pm.id is null then raise exception 'not_found'; end if;
  perform 1 from public.bookings where id = any(pm.booking_ids) order by id for update;
  if not public.payment_reprocessable(pm.id) then raise exception 'cannot_reprocess'; end if;
  -- la comisión que informó Mercado Pago: la guardada, o la de la última consulta registrada
  fee := coalesce(pm.fee_mp, (
    select coalesce((select (f->>'amount')::numeric from jsonb_array_elements(e->'body'->'fee_details') f where f->>'type' = 'application_fee' limit 1),
                    (e->'body'->>'marketplace_fee')::numeric)::int
      from jsonb_array_elements(pm.mp_responses) with ordinality t(e, n) order by n desc limit 1));
  -- el registro de revisión se reemplaza por el procesamiento real; si falla, la transacción entera vuelve atrás
  delete from public.payments where id = pm.id;
  res := public.confirm_payment_core(pm.booking_ids, pm.mp_payment_id, pm.amount, pm.provider_id, pm.mp_account_id, fee,
                                     pm.collector_id, null, pm.mp_status_detail);
  new_id := (res->>'payment')::bigint;
  update public.payments set mp_responses = pm.mp_responses, mp_status = pm.mp_status, refunded_mp = pm.refunded_mp,
         created_at = pm.created_at, updated_at = now(),
         reprocessed = jsonb_build_object('at', now(), 'by', auth.uid(), 'note', txt, 'error', to_jsonb(pm.review_reasons))
   where id = new_id;
  return res;
end $$;

-- ---------- H28: aviso al prestador de un pago tardío que se devuelve ----------
-- Es un aviso de pago devuelto (kind 'mp_refunded', como los de Mercado Pago) con ref 'tarde-<pago>': así no hace falta
-- ampliar la lista de tipos de provider_notices (la fija la migración del 2a, que se puede volver a correr).

create or replace function public.refunds_late_notice() returns trigger
language plpgsql security definer set search_path = public as $$
declare total int; who text; why text; mp_id text;
begin
  if new.payment_id is null or new.reason not in ('slot_taken','booking_unavailable','amount_short','unknown_booking') then
    return new;
  end if;
  select coalesce(sum(amount), 0) into total from public.refunds
   where payment_id = new.payment_id and reason in ('slot_taken','booking_unavailable','amount_short','unknown_booking') and status <> 'cancelled';
  select coalesce((select b.client_name from public.bookings b where b.id = new.booking_id),
                  (select min(b.client_name) from public.bookings b where b.id = any(pm.booking_ids))), pm.mp_payment_id
    into who, mp_id from public.payments pm where pm.id = new.payment_id;
  why := case new.reason
           when 'slot_taken' then 'llegó cuando el horario ya no estaba libre'
           when 'booking_unavailable' then 'llegó cuando el turno ya no estaba disponible (cancelado o pagado por otro pago)'
           when 'amount_short' then 'llegó con un monto menor al de la reserva'
           else 'no corresponde a ningún turno tuyo' end;
  insert into public.provider_notices (provider_id, kind, ref, body)
  values (new.provider_id, 'mp_refunded', left('tarde-' || coalesce(mp_id, new.payment_id::text), 40),
          'El pago ' || coalesce('de ' || nullif(who, ''), 'n° ' || mp_id) || ' ' || why || ': se le devuelve ' ||
          public.money_txt(total) || ' desde tu cuenta de Mercado Pago. No tenés que hacer nada.')
  on conflict (provider_id, kind, ref) do update set body = excluded.body;
  return new;
end $$;
drop trigger if exists refunds_late_notice on public.refunds;
create trigger refunds_late_notice after insert on public.refunds
  for each row execute function public.refunds_late_notice();

-- ---------- "Para revisar": también las cuentas con error y si un pago se puede reprocesar ----------
create or replace function public.admin_review() returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'forbidden'; end if;
  return jsonb_build_object(
    'refunds', (select coalesce(jsonb_agg(x order by x.failed desc, x.created_at), '[]') from (
      select r.id, r.amount, r.reason, r.status, r.attempts, r.last_error, r.last_attempt_at, r.next_attempt_at, r.created_at,
             r.mp_payment_id, (r.status = 'failed') as failed, p.name as provider_name, b.client_name, b.starts_at
      from public.refunds r left join public.providers p on p.id = r.provider_id left join public.bookings b on b.id = r.booking_id
      where r.status = 'failed' or (r.status = 'pending' and r.attempts > 0)
      order by r.created_at limit 200) x),
    'payments', (select coalesce(jsonb_agg(x order by x.created_at), '[]') from (
      select pm.id, pm.mp_payment_id, pm.amount, pm.fee_expected, pm.fee_mp, pm.mp_status, pm.review_reasons, pm.created_at,
             pm.collector_id, (pm.mp_account_id is not null) as refundable_from_app, public.payment_reprocessable(pm.id) as reprocessable,
             -- lo que falta devolver: lo cobrado que no respalda un turno que sigue en pie, menos lo ya devuelto o pedido
             greatest(pm.amount
                      - coalesce((select sum(pb.amount) from public.payment_bookings pb join public.bookings b on b.id = pb.booking_id
                                  where pb.payment_id = pm.id and pb.result = 'confirmed'
                                    and b.status in ('confirmed','done','no_show','cancelled_client')), 0)
                      - coalesce((select sum(r.amount) from public.refunds r where r.payment_id = pm.id and r.status <> 'cancelled'), 0), 0) as refundable,
             p.name as provider_name, (select min(b.client_name) from public.bookings b where b.payment_id = pm.id) as client_name
      from public.payments pm left join public.providers p on p.id = pm.provider_id
      where pm.outcome = 'review' and pm.review_resolved_at is null
      order by pm.created_at limit 200) x),
    -- cuentas que hoy no pueden cobrar o devolver por un error de su llave: las que cobran, y las de solo devoluciones
    -- que todavía tienen devoluciones pendientes
    'accounts', (select coalesce(jsonb_agg(x order by x.error_at), '[]') from (
      select a.id, a.mp_user_id, a.status, a.last_error, coalesce(a.last_error_at, a.connected_at) as error_at, p.name as provider_name,
             (select count(*) from public.refunds r where r.mp_account_id = a.id and r.status in ('pending','failed')) as refunds_pending
      from public.mp_accounts a join public.providers p on p.id = a.provider_id
      where a.last_error is not null and a.status <> 'purged'
        and (a.status = 'active' or exists (select 1 from public.refunds r where r.mp_account_id = a.id and r.status in ('pending','failed')))
      order by coalesce(a.last_error_at, a.connected_at) limit 200) x),
    'webhook_events', (select coalesce(jsonb_agg(x order by x.created_at desc), '[]') from (
      select e.id, e.mp_payment_id, e.reason, e.created_at, p.name as provider_name
      from public.mp_webhook_events e left join public.providers p on p.id = e.provider_id
      where e.created_at > now() - interval '30 days'
      order by e.created_at desc limit 50) x));
end $$;

-- ---------- Permisos ----------
revoke execute on function public.mp_accounts_error_since(), public.payment_reprocessable(bigint), public.admin_reprocess(bigint, text),
  public.refunds_late_notice() from public, anon, authenticated;
grant execute on function public.admin_reprocess(bigint, text) to authenticated;

-- ===================== 20261025201554_site_url.sql =====================
-- =====================================================================
-- TuTiempo · Bloque 2b · Links de los avisos con la dirección del sitio (H24)
-- Los avisos que arma la base (notify_booking y send_scheduled_notices, {link}) usaban 'tutiempo.com.ar/' || slug escrito
-- a mano: en el subdominio de prueba llevaban al sitio equivocado. Ahora salen de app_settings.site_url (la cambia solo
-- el admin, desde Comisión → Dirección del sitio) + '/' || slug, o /p/<id> si el slug es una palabra reservada.
-- Las funciones son las de 0004 con ese único cambio.
-- =====================================================================
set search_path = public, extensions;

alter table public.app_settings add column if not exists site_url text not null default 'https://tutiempo.com.ar';
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'app_settings_site_url_check') then
    alter table public.app_settings add constraint app_settings_site_url_check
      check (site_url ~ '^https?://[a-z0-9.-]+(:[0-9]{1,5})?$' and char_length(site_url) <= 100);
  end if;
end $$;

-- dirección pública del perfil de un prestador (la misma que arma el frontend: router/direcciones.js)
create or replace function public.provider_link(p_id bigint, p_slug text) returns text
language sql stable security definer set search_path = public as $$
  select (select site_url from public.app_settings where id)
         || case when p_slug is null or public.is_reserved_slug(p_slug) then '/p/' || p_id else '/' || p_slug end
$$;

-- el admin cambia la dirección del sitio (sin barra al final, con https://)
create or replace function public.admin_set_site_url(p_url text) returns text
language plpgsql security definer set search_path = public as $$
declare url text := lower(rtrim(btrim(coalesce(p_url, '')), '/'));
begin
  if not public.is_admin() then raise exception 'forbidden'; end if;
  if url !~ '^https?://[a-z0-9.-]+(:[0-9]{1,5})?$' or char_length(url) > 100 then raise exception 'bad_site_url'; end if;
  update public.app_settings set site_url = url, updated_at = now() where id;
  return url;
end $$;

create or replace function public.notify_booking(bid bigint, k text) returns void
language plpgsql security definer set search_path = public as $$
declare b record; t record; p record; lt timestamp; body text;
        dias text[] := array['domingo','lunes','martes','miércoles','jueves','viernes','sábado'];
begin
  if bid is null then return; end if;
  select * into b from public.bookings where id = bid;
  if b is null or b.client_id is null or b.source <> 'app' then return; end if;
  if k = 'cancel' then
    if b.settle_by_provider then
      select true as enabled, '{barberia} tuvo que cancelar tu turno del {dia} a las {hora}. {barberia} se va a comunicar con vos para devolverte la seña ($' ||
             replace(to_char(b.paid_mp + b.paid_wallet, 'FM999,999,999'), ',', '.') || ') o pasarte el turno a otro día.' as body into t;
    else
      select true as enabled, '{barberia} tuvo que cancelar tu turno del {dia} a las {hora}.' ||
             case when b.paid_mp > 0 then ' Te devolvemos todo lo que pagaste ($' || replace(to_char(b.paid_mp + least(b.client_fee, b.app_fee), 'FM999,999,999'), ',', '.') || ').' else '' end ||
             ' Reprogramalo cuando quieras desde Mis turnos: {link}' as body into t;
    end if;
  else
    select enabled, mt.body into t from public.message_templates mt where provider_id = b.provider_id and key = k;
    if t is null or not t.enabled then return; end if;
  end if;
  select id, name, address, slug into p from public.providers where id = b.provider_id;
  lt := b.starts_at at time zone public.provider_tz(b.provider_id);
  body := replace(replace(replace(replace(replace(replace(t.body,
            '{nombre}', split_part(coalesce(b.client_name, ''), ' ', 1)), '{barberia}', p.name),
            '{dia}', dias[extract(dow from lt)::int + 1] || ' ' || extract(day from lt)::int || '/' || extract(month from lt)::int),
            '{hora}', to_char(lt, 'HH24:MI')), '{direccion}', coalesce(p.address, '')), '{link}', public.provider_link(p.id, p.slug));
  if k = 'rev' and exists (select 1 from public.loyalty_events where booking_id = bid and kind = 'earn') then
    body := body || ' 🎟️ Sumaste 1 sello en tu tarjeta de ' || coalesce(b.service_name, 'este servicio') || '.';
  end if;
  insert into public.client_messages (provider_id, user_id, body, kind, ref)
  values (b.provider_id, b.client_id, left(body, 600), k, bid::text) on conflict do nothing;
end $$;

-- Recordatorios (24 h y 2 h antes) y cumpleaños. Lo corre pg_cron cada 10 minutos.
create or replace function public.send_scheduled_notices() returns int
language plpgsql security definer set search_path = public as $$
declare r record; n int := 0; tz text := 'America/Argentina/Buenos_Aires';
begin
  for r in select b.id from public.bookings b
           where b.source = 'app' and b.status = 'confirmed' and b.client_id is not null
             and b.starts_at > now() + interval '2 hours' and b.starts_at <= now() + interval '24 hours' and b.created_at < b.starts_at - interval '24 hours'
             and not exists (select 1 from public.client_messages m where m.provider_id = b.provider_id and m.user_id = b.client_id and m.kind = 'r24' and m.ref = b.id::text)
           limit 5000 loop
    perform public.notify_booking(r.id, 'r24'); n := n + 1;
  end loop;
  for r in select b.id from public.bookings b
           where b.source = 'app' and b.status = 'confirmed' and b.client_id is not null
             and b.starts_at > now() and b.starts_at <= now() + interval '2 hours' and b.created_at < b.starts_at - interval '2 hours'
             and not exists (select 1 from public.client_messages m where m.provider_id = b.provider_id and m.user_id = b.client_id and m.kind = 'r2' and m.ref = b.id::text)
           limit 5000 loop
    perform public.notify_booking(r.id, 'r2'); n := n + 1;
  end loop;
  insert into public.client_messages (provider_id, user_id, body, kind, ref)
  select c.provider_id, c.user_id,
         left(replace(replace(replace(t.body, '{nombre}', split_part(c.name, ' ', 1)), '{barberia}', p.name), '{link}', public.provider_link(p.id, p.slug)), 600),
         'bday', to_char(now() at time zone tz, 'YYYY')
  from public.provider_clients c
  join public.message_templates t on t.provider_id = c.provider_id and t.key = 'bday' and t.enabled
  join public.providers p on p.id = c.provider_id and p.status = 'active'
  where c.user_id is not null and c.birthday = to_char(now() at time zone tz, 'MM-DD')
  on conflict do nothing;
  return n;
end $$;

revoke execute on function public.provider_link(bigint, text), public.admin_set_site_url(text) from public, anon, authenticated;
grant execute on function public.admin_set_site_url(text) to authenticated;

-- ===================== 20261026021720_gastos_fecha_argentina.sql =====================
-- =====================================================================
-- TuTiempo · Bloque 2b · Fecha por defecto de un gasto en el día de Buenos Aires
-- expenses.spent_on tomaba current_date, que en la sesión de Supabase es el día en UTC: un gasto cargado sin fecha
-- después de las 21 de Argentina quedaba en el día siguiente (y el último día del mes, en el mes siguiente). La app
-- siempre manda la fecha; esto cubre lo que se cargue sin ella. No cambia datos.
-- =====================================================================
alter table public.expenses alter column spent_on set default ((now() at time zone 'America/Argentina/Buenos_Aires')::date);

-- ===================== 20261026025232_site_url_https.sql =====================
-- =====================================================================
-- TuTiempo · Bloque 2b · Dirección del sitio: solo https:// y el dominio (H24)
-- admin_set_site_url aceptaba http://, un puerto y quitaba la barra final en silencio. Ahora la dirección es https:// y
-- un dominio (etiquetas de letras, números y guiones, con un punto como mínimo), sin puerto, carpeta, parámetros ni barra
-- al final; si no, 'bad_site_url'. Es la misma regla que src/lib/sitio.js (lo verifica pruebas/unidad.mjs).
-- No cambia datos: si la dirección guardada no cumple la regla nueva, la migración sigue y avisa (docs/02).
-- =====================================================================
set search_path = public, extensions;

create or replace function public.site_url_ok(p_url text) returns boolean
language sql immutable set search_path = public as $$
  select p_url is not null and char_length(p_url) <= 100
     and p_url ~ '^https://([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}$'
$$;

-- la misma regla en la tabla: también la frena una escritura que no pase por la función
alter table public.app_settings drop constraint if exists app_settings_site_url_check;
alter table public.app_settings add constraint app_settings_site_url_check check (public.site_url_ok(site_url)) not valid;
do $$ begin
  alter table public.app_settings validate constraint app_settings_site_url_check;
exception when check_violation then
  raise warning 'site_url: la dirección guardada no es https:// y un dominio; cambiala en Comisión → Dirección del sitio (docs/02)';
end $$;

-- el admin cambia la dirección del sitio (en minúsculas; sin barra al final ni nada después del dominio)
create or replace function public.admin_set_site_url(p_url text) returns text
language plpgsql security definer set search_path = public as $$
declare url text := lower(btrim(coalesce(p_url, '')));
begin
  if not public.is_admin() then raise exception 'forbidden'; end if;
  if not public.site_url_ok(url) then raise exception 'bad_site_url'; end if;
  update public.app_settings set site_url = url, updated_at = now() where id;
  return url;
end $$;

revoke execute on function public.admin_set_site_url(text) from public, anon, authenticated;
grant execute on function public.admin_set_site_url(text) to authenticated;

-- ===================== 20261026025356_dni_retencion.sql =====================
-- =====================================================================
-- TuTiempo · Bloque 2b · Retención de las fotos del DNI (D24)
-- Las fotos (bucket privado "dni", carpeta <usuario>/) se borran:
--   - prestador verificado (con fecha de verificación): a los 30 días de verificarlo (quedan el número, la fecha y
--     quién verificó). Uno verificado antes del 2b, sin fecha, conserva las fotos: sin ellas no se podría reactivar;
--   - alta no aprobada o abandonada: a los 90 días de la última foto subida;
--   - baja del prestador: en el momento (y las de una carpeta que ya no es de ningún prestador).
-- Las borra la Edge Function dni-cleanup con la API de Storage (un DELETE en storage.objects deja el archivo huérfano):
-- pide la lista a dni_photos_due(), borra y avisa con dni_photos_deleted(). La llama pg_cron una vez por día y la baja
-- del prestador en el momento (run_dni_cleanup, con la misma URL y CRON_SECRET de Vault que run_refunds).
-- Activar pide las fotos O una verificación anterior con fecha: un verificado se reactiva (después de suspenderlo) sin
-- las fotos.
-- Si la llamada de la baja falla (red, función caída), la corrida diaria borra las fotos de las bajas que queden.
-- No cambia datos al correr: el borrado lo hace la función.
-- =====================================================================
set search_path = public, extensions;

alter table public.provider_private add column if not exists dni_photos_deleted_at timestamptz;

-- ---------- Qué fotos ya hay que borrar ----------
-- Una fila por carpeta y motivo, con las rutas (dentro del bucket) a borrar.
create or replace function public.dni_photos_due(p_limit int default 100)
returns table (folder text, reason text, paths text[])
language sql stable security definer set search_path = public as $$
  with files as (
    select split_part(o.name, '/', 1) as folder, o.name, o.created_at
      from storage.objects o where o.bucket_id = 'dni'
  ), owner_of as (
    select f.folder, max(f.created_at) as last_upload, lp.id as provider_id, lp.dni_verified, lp.dni_verified_at
      from files f
      left join lateral (
        select p.id, p.dni_verified, pp.dni_verified_at
          from public.providers p left join public.provider_private pp on pp.provider_id = p.id
         where p.owner_id::text = f.folder and p.status <> 'deleted'
         order by p.created_at desc limit 1) lp on true
     group by f.folder, lp.id, lp.dni_verified, lp.dni_verified_at
  ), due as (
    select f.folder, f.name,
           case
             -- baja: la carpeta ya no es de ningún prestador (provider_teardown deja owner_id en null)
             when w.provider_id is null then 'baja'
             -- verificado: 30 días después de verificar (sin fecha, de antes del 2b, no: necesita las fotos para reactivarse)
             when w.dni_verified and w.dni_verified_at <= now() - interval '30 days' then 'verificado'
             -- sin aprobar: 90 días desde la última foto subida
             when not w.dni_verified and w.last_upload <= now() - interval '90 days' then 'sin_aprobar'
           end as reason
      from files f join owner_of w on w.folder = f.folder
  )
  select d.folder, d.reason, array_agg(d.name order by d.name)
    from due d where d.reason is not null
   group by d.folder, d.reason
   order by d.folder, d.reason
   limit greatest(coalesce(p_limit, 100), 1)
$$;

-- ---------- La función avisa qué borró ----------
-- Devuelve cuántas de esas rutas siguen en el bucket (0 = borradas). Cuando la carpeta queda vacía, el prestador queda
-- con dni_paths vacío y la fecha del borrado.
create or replace function public.dni_photos_deleted(p_folder text, p_paths text[]) returns int
language plpgsql security definer set search_path = public as $$
declare left_n int;
begin
  select count(*) into left_n from storage.objects o where o.bucket_id = 'dni' and o.name = any(coalesce(p_paths, '{}'));
  if not exists (select 1 from storage.objects o where o.bucket_id = 'dni' and split_part(o.name, '/', 1) = p_folder) then
    update public.provider_private pp set dni_paths = '{}', dni_photos_deleted_at = now()
      from public.providers p
     where p.id = pp.provider_id and p.owner_id::text = p_folder and p.status <> 'deleted';
  end if;
  return left_n;
end $$;

-- ---------- Llamar a dni-cleanup (cron y baja) ----------
create or replace function public.run_dni_cleanup() returns bigint
language plpgsql security definer set search_path = public as $$
declare url text; key text;
begin
  select decrypted_secret into url from vault.decrypted_secrets where name = 'tt_project_url';
  select decrypted_secret into key from vault.decrypted_secrets where name = 'tt_cron_secret';
  if coalesce(url, '') = '' or coalesce(key, '') = '' then
    raise warning 'run_dni_cleanup: faltan tt_project_url o tt_cron_secret en Vault (ver docs/02)';
    return null;
  end if;
  return net.http_post(
    url := rtrim(url, '/') || '/functions/v1/dni-cleanup',
    headers := jsonb_build_object('Authorization', 'Bearer ' || key, 'Content-Type', 'application/json'),
    body := '{}'::jsonb,
    timeout_milliseconds := 30000);
end $$;

-- baja del prestador: las fotos se borran en el momento. pg_net manda el pedido después del commit, así que la función
-- ya ve al prestador dado de baja. Si algo falla acá, la baja sigue igual (la tarea diaria las borra después).
create or replace function public.provider_deleted_dni() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if exists (select 1 from pg_proc f join pg_namespace n on n.oid = f.pronamespace where n.nspname = 'net' and f.proname = 'http_post') then
    begin
      perform public.run_dni_cleanup();
    exception when others then
      raise warning 'provider_deleted_dni: no se pudo pedir el borrado de las fotos (%): queda para la tarea diaria', sqlerrm;
    end;
  end if;
  return null;
end $$;
drop trigger if exists provider_deleted_dni on public.providers;
create trigger provider_deleted_dni after update of status on public.providers
  for each row when (new.status = 'deleted' and old.status is distinct from 'deleted')
  execute function public.provider_deleted_dni();

-- tarea diaria (como tt-refunds: requiere pg_cron y pg_net; si no están, no hace nada y se puede volver a correr)
do $$ begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') and exists (select 1 from pg_extension where extname = 'pg_net') then
    perform cron.schedule('tt-dni-cleanup', '37 3 * * *', 'select public.run_dni_cleanup()');
  end if;
end $$;

-- ---------- Activar = verificar, una sola vez ----------
-- Igual que en 20261025194744_dni.sql, salvo que para activar alcanzan las fotos O una verificación anterior con fecha
-- (dni_verified y dni_verified_at): a los 30 días de verificarlo las fotos ya no están (D24), y un prestador suspendido
-- se tiene que poder reactivar.
create or replace function public.admin_set_provider(pid bigint, p_status text, p_verified boolean) returns void
language plpgsql security definer set search_path = public as $$
declare p record; ph jsonb;
begin
  if not public.is_admin() then raise exception 'forbidden'; end if;
  if p_status not in ('pending','active','suspended') then raise exception 'bad_status'; end if;
  select pr.id, pr.owner_id, pr.dni_verified, pp.dni_number, pp.dni_verified_at into p
    from public.providers pr left join public.provider_private pp on pp.provider_id = pr.id
   where pr.id = pid and pr.status <> 'deleted' for update of pr;
  if p.id is null then return; end if;
  if p_status = 'active' then
    if not (p.dni_verified and p.dni_verified_at is not null) then
      if p.dni_number is null then raise exception 'dni_missing'; end if;
      ph := public.dni_photos(p.owner_id);
      if not ((ph->>'front')::boolean and (ph->>'back')::boolean) then raise exception 'dni_photos_missing'; end if;
    end if;
    update public.providers set status = 'active', dni_verified = true, updated_at = now() where id = pid;
    -- verificar con las fotos deja quién y cuándo (también a uno verificado antes del 2b, sin fecha)
    if not (p.dni_verified and p.dni_verified_at is not null) then
      update public.provider_private set dni_verified_at = now(), dni_verified_by = auth.uid() where provider_id = pid;
    end if;
  else
    update public.providers set status = p_status, dni_verified = coalesce(p_verified, dni_verified), updated_at = now() where id = pid;
  end if;
end $$;

-- ---------- Permisos ----------
revoke execute on function public.dni_photos_due(int), public.dni_photos_deleted(text, text[]), public.run_dni_cleanup(),
  public.provider_deleted_dni() from public, anon, authenticated;
grant execute on function public.dni_photos_due(int), public.dni_photos_deleted(text, text[]), public.run_dni_cleanup() to service_role;

-- ===================== 20261026031955_dni_subida_prestador.sql =====================
-- =====================================================================
-- TuTiempo · Bloque 2b (ajuste) · Fotos del DNI: solo las sube el dueño de un prestador
-- La política dni_upload dejaba subir a cualquier usuario con sesión (en su carpeta). dni-cleanup (D24) borra en el
-- momento las fotos de una carpeta que no es de ningún prestador, así que una foto subida sin prestador se borraba
-- enseguida. Ahora para subir hay que ser dueño de un prestador no eliminado (my_provider()): toda foto que entra es de
-- un prestador, y "carpeta sin prestador" es solo una baja. En el alta, el perfil se crea antes de subir las fotos.
-- No cambia datos.
-- =====================================================================
set search_path = public, extensions;

drop policy if exists dni_upload on storage.objects;
create policy dni_upload on storage.objects for insert to authenticated
  with check (bucket_id = 'dni' and public.my_provider() is not null
              and name ~ ('^' || auth.uid()::text || '/(frente|dorso)-[0-9]{1,15}\.(jpg|jpeg|png|webp|pdf)$'));

-- ===================== 20261026033854_emails.sql =====================
-- =====================================================================
-- TuTiempo · Bloque 3 · Avisos por email (H07, D10, D14: Resend)
-- Los avisos que la app ya le deja al cliente en client_messages (confirmación, recordatorio de 24 h y de 2 h, reseña,
-- cumpleaños y cancelaciones) también salen por email, con el mismo texto (ya armado con la plantilla y respetando el
-- interruptor del prestador). Un email por aviso, y client_messages ya tiene un aviso por turno y tipo
-- (client_messages_once): una sola vez por turno y tipo.
-- - profiles.email_notices ("Recordatorios y novedades por email" en Mi perfil, por defecto encendida): apaga los
--   recordatorios de 24 h y de 2 h, la reseña y el cumpleaños. La confirmación y las cancelaciones salen siempre: son
--   avisos del servicio, no promoción (D25).
-- - email_outbox: la cola. La llena un trigger en client_messages; la Edge Function email-send (pg_cron cada 5 minutos,
--   con CRON_SECRET de Vault, como mp-refunds) pide los pendientes (emails_due), los manda con Resend y avisa el
--   resultado (email_result), con reintentos.
-- - Solo a emails confirmados. Un recordatorio no sale si el turno ya empezó o dejó de estar confirmado.
-- - Turno que el sistema no pudo confirmar (expired con devolución): ahora también deja su aviso de cancelación en la
--   app (antes solo se veía en Mis turnos), con el mismo texto.
-- - Retención: la limpieza diaria (daily_cleanup) borra de la cola lo enviado, descartado o fallido con más de 90 días.
-- No cambia datos: los avisos que ya existían no se mandan.
-- =====================================================================
set search_path = public, extensions;

-- ---------- Opción del cliente ----------
alter table public.profiles add column if not exists email_notices boolean not null default true;
grant select (email_notices), update (email_notices) on public.profiles to authenticated;   -- su fila (profiles_self/update)

-- ---------- Aviso del turno que el sistema no pudo confirmar ----------
-- confirm_payment deja el turno en 'expired' con lo cobrado y pide la devolución (refunds): el aviso sale de ahí, con
-- el motivo que muestra Mis turnos (src/lib/devoluciones.js).
create or replace function public.refunds_expired_notice() returns trigger
language plpgsql security definer set search_path = public as $$
declare b record; why text;
begin
  why := case new.reason when 'slot_taken' then 'el horario ya no estaba libre cuando se acreditó tu pago'
                         when 'booking_unavailable' then 'el turno ya no estaba disponible cuando se acreditó tu pago'
                         when 'amount_short' then 'el pago no alcanzó para el turno' end;
  if why is null or new.booking_id is null then return null; end if;
  select bk.id, bk.provider_id, bk.client_id, bk.status, p.id as pid, p.name, p.slug into b
    from public.bookings bk join public.providers p on p.id = bk.provider_id where bk.id = new.booking_id;
  if b.id is null or b.client_id is null or b.status <> 'expired' then return null; end if;
  insert into public.client_messages (provider_id, user_id, body, kind, ref)
  values (b.provider_id, b.client_id,
          left('No pudimos confirmar tu turno del ' || public.booking_when(b.id) || ' en ' || b.name || ': ' || why ||
               '. Te devolvemos ' || public.money_txt(new.amount) || '. Si querés, reservá de nuevo: ' || public.provider_link(b.pid, b.slug), 600),
          'cancel', b.id::text)
  on conflict do nothing;
  return null;
end $$;
drop trigger if exists refunds_expired_notice on public.refunds;
create trigger refunds_expired_notice after insert on public.refunds
  for each row execute function public.refunds_expired_notice();

-- ---------- La cola ----------
create table if not exists public.email_outbox (
  id                  bigint generated always as identity primary key,
  message_id          bigint not null unique references public.client_messages(id) on delete cascade,
  user_id             uuid not null references auth.users(id) on delete cascade,
  kind                text not null check (kind in ('conf','r24','r2','rev','bday','cancel')),
  booking_id          bigint references public.bookings(id) on delete set null,
  status              text not null default 'pending' check (status in ('pending','sent','failed','skipped')),
  attempts            smallint not null default 0,
  next_attempt_at     timestamptz not null default now(),
  expires_at          timestamptz not null,
  provider_message_id text check (char_length(provider_message_id) <= 100),
  last_error          text check (char_length(last_error) <= 300),
  skip_reason         text check (skip_reason in ('opt_out','no_email','stale')),
  created_at          timestamptz not null default now(),
  sent_at             timestamptz
);
create index if not exists email_outbox_due on public.email_outbox (next_attempt_at) where status = 'pending';
alter table public.email_outbox enable row level security;   -- sin políticas: solo las funciones de abajo
revoke all on public.email_outbox from anon, authenticated;

-- avisos que el cliente puede apagar en Mi perfil; la confirmación y las cancelaciones salen siempre
create or replace function public.email_optional(p_kind text) returns boolean
language sql immutable set search_path = public as $$ select p_kind in ('r24','r2','rev','bday') $$;

-- cada aviso de estos tipos entra a la cola (los opcionales, si el cliente no los apagó)
create or replace function public.client_messages_email() returns trigger
language plpgsql security definer set search_path = public as $$
declare bid bigint; starts timestamptz;
begin
  if new.kind not in ('conf','r24','r2','rev','bday','cancel') then return null; end if;
  if public.email_optional(new.kind) and not coalesce((select email_notices from public.profiles where id = new.user_id), true) then
    return null;
  end if;
  if new.kind <> 'bday' and new.ref ~ '^[0-9]{1,18}$' then
    select id, starts_at into bid, starts from public.bookings where id = new.ref::bigint;
  end if;
  insert into public.email_outbox (message_id, user_id, kind, booking_id, expires_at)
  values (new.id, new.user_id, new.kind, bid,
          -- un recordatorio vale hasta que empieza el turno; el resto, dos días
          case when new.kind in ('r24','r2') and starts is not null then starts else now() + interval '2 days' end)
  on conflict (message_id) do nothing;
  return null;
end $$;
drop trigger if exists client_messages_email on public.client_messages;
create trigger client_messages_email after insert on public.client_messages
  for each row execute function public.client_messages_email();

-- ---------- Lo que la función tiene que mandar ----------
-- Toma hasta p_limit pendientes (los reserva 15 minutos para que dos corridas no manden lo mismo) y descarta los que
-- ya no van: opcional que el cliente apagó, sin email confirmado, recordatorio de un turno que ya empezó o no está
-- confirmado, o vencidos.
-- optional: si el cliente lo puede apagar en Mi perfil (cambia el pie del email)
drop function if exists public.emails_due(int);
create or replace function public.emails_due(p_limit int default 50)
returns table (id bigint, to_email text, subject text, body text, provider_name text, site_url text, optional boolean)
language plpgsql security definer set search_path = public as $$
declare r record; skip text; subj text; site text := (select s.site_url from public.app_settings s where s.id);
begin
  for r in select o.id, o.kind, o.expires_at, o.user_id, m.body, p.name as pname, u.email, u.email_confirmed_at,
                  coalesce(pr.email_notices, true) as wants, b.status as bstatus, b.starts_at,
                  b.starts_at at time zone public.provider_tz(b.provider_id) as lt
             from public.email_outbox o
             join public.client_messages m on m.id = o.message_id
             join public.providers p on p.id = m.provider_id
             join auth.users u on u.id = o.user_id
             left join public.profiles pr on pr.id = o.user_id
             left join public.bookings b on b.id = o.booking_id
            where o.status = 'pending' and o.next_attempt_at <= now()
            order by o.next_attempt_at, o.id
            limit greatest(coalesce(p_limit, 50), 1)
            for update of o skip locked loop
    skip := case when not r.wants and public.email_optional(r.kind) then 'opt_out'
                 when r.email is null or r.email_confirmed_at is null then 'no_email'
                 when r.expires_at <= now() then 'stale'
                 when r.kind in ('r24','r2','conf') and (r.bstatus is distinct from 'confirmed' or r.starts_at <= now()) then 'stale'
            end;
    if skip is not null then
      update public.email_outbox set status = 'skipped', skip_reason = skip where email_outbox.id = r.id;
      continue;
    end if;
    subj := case r.kind
      when 'conf' then 'Tu turno en ' || r.pname || ' quedó confirmado'
      when 'r24'  then 'Mañana tenés turno en ' || r.pname
      when 'r2'   then 'Hoy a las ' || to_char(r.lt, 'HH24:MI') || ' tenés turno en ' || r.pname
      when 'rev'  then '¿Qué tal tu turno en ' || r.pname || '?'
      when 'bday' then '¡Feliz cumpleaños de parte de ' || r.pname || '!'
      else case r.bstatus
             when 'cancelled_provider' then r.pname || ' canceló tu turno'
             when 'expired' then 'No pudimos confirmar tu turno en ' || r.pname
             else 'Tu turno en ' || r.pname || ' quedó cancelado' end
    end;
    update public.email_outbox set next_attempt_at = now() + interval '15 minutes' where email_outbox.id = r.id;
    id := r.id; to_email := r.email; subject := left(subj, 200); body := r.body; provider_name := r.pname; site_url := site;
    optional := public.email_optional(r.kind);
    return next;
  end loop;
end $$;

-- ---------- Resultado de cada envío ----------
-- Si falla, se reintenta a los 5 minutos, 15 minutos, 1 hora y 3 horas; después del quinto intento (o vencido) queda
-- 'failed'. Un error que no se arregla reintentando (dirección inválida, p_permanent) queda 'failed' enseguida.
create or replace function public.email_result(p_id bigint, p_ok boolean, p_provider_message_id text default null,
                                               p_error text default null, p_permanent boolean default false) returns void
language plpgsql security definer set search_path = public as $$
declare o record; n int; wait interval;
begin
  select * into o from public.email_outbox where id = p_id for update;
  if o.id is null or o.status <> 'pending' then return; end if;
  n := o.attempts + 1;
  if p_ok then
    update public.email_outbox set status = 'sent', attempts = n, sent_at = now(), last_error = null,
           provider_message_id = left(p_provider_message_id, 100) where id = p_id;
    return;
  end if;
  wait := (array[interval '5 minutes', interval '15 minutes', interval '1 hour', interval '3 hours'])[least(n, 4)];
  if p_permanent or n >= 5 or now() + wait >= o.expires_at then
    update public.email_outbox set status = 'failed', attempts = n, last_error = left(p_error, 300) where id = p_id;
  else
    update public.email_outbox set attempts = n, last_error = left(p_error, 300), next_attempt_at = now() + wait where id = p_id;
  end if;
end $$;

-- ---------- Llamar a email-send (cron) ----------
create or replace function public.run_email_send() returns bigint
language plpgsql security definer set search_path = public as $$
declare url text; key text;
begin
  select decrypted_secret into url from vault.decrypted_secrets where name = 'tt_project_url';
  select decrypted_secret into key from vault.decrypted_secrets where name = 'tt_cron_secret';
  if coalesce(url, '') = '' or coalesce(key, '') = '' then
    raise warning 'run_email_send: faltan tt_project_url o tt_cron_secret en Vault (ver docs/02)';
    return null;
  end if;
  return net.http_post(
    url := rtrim(url, '/') || '/functions/v1/email-send',
    headers := jsonb_build_object('Authorization', 'Bearer ' || key, 'Content-Type', 'application/json'),
    body := '{}'::jsonb,
    timeout_milliseconds := 60000);
end $$;

-- cada 5 minutos (como tt-refunds: requiere pg_cron y pg_net; si no están, no hace nada y se puede volver a correr)
do $$ begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') and exists (select 1 from pg_extension where extname = 'pg_net') then
    perform cron.schedule('tt-emails', '*/5 * * * *', 'select public.run_email_send()');
  end if;
end $$;

-- ---------- Limpieza diaria ----------
-- La de 20261025171952_seguridad.sql (intentos de conexión con Mercado Pago y avisos descartados) más la cola de emails:
-- lo enviado, descartado o fallido con más de 90 días (D25). Lo pendiente no se borra.
create or replace function public.daily_cleanup() returns jsonb
language plpgsql security definer set search_path = public as $$
declare n_states int; n_events int; n_emails int;
begin
  delete from public.mp_oauth_states where created_at < now() - interval '1 day';
  get diagnostics n_states = row_count;
  delete from public.mp_webhook_events e
   where e.created_at < now() - interval '180 days'
     and not exists (select 1 from public.payments p where p.mp_payment_id = e.mp_payment_id
                     and p.outcome = 'review' and p.review_resolved_at is null);
  get diagnostics n_events = row_count;
  delete from public.email_outbox where status in ('sent','skipped','failed') and created_at < now() - interval '90 days';
  get diagnostics n_emails = row_count;
  return jsonb_build_object('oauth_states', n_states, 'webhook_events', n_events, 'emails', n_emails);
end $$;

-- ---------- Permisos ----------
revoke execute on function public.refunds_expired_notice(), public.client_messages_email(), public.emails_due(int),
  public.email_result(bigint, boolean, text, text, boolean), public.run_email_send() from public, anon, authenticated;
grant execute on function public.emails_due(int), public.email_result(bigint, boolean, text, text, boolean), public.run_email_send() to service_role;
revoke execute on function public.daily_cleanup() from public, anon, authenticated;
grant execute on function public.daily_cleanup() to service_role;

-- ===================== 20261027190000_permisos_servidor.sql =====================
-- =====================================================================
-- TuTiempo · Permisos explícitos para las Edge Functions (H32)
-- Desde el 30/05/2026 los proyectos nuevos de Supabase no dan permisos por defecto sobre las tablas nuevas de public a
-- anon, authenticated ni service_role (y desde el 30/10/2026 tampoco los existentes para las tablas que se creen). Las
-- migraciones ya daban explícitos los de anon y authenticated; los de service_role (la clave secreta de las funciones)
-- se daban solo en las tablas de cobros. En un proyecto nuevo, mp-oauth no podía leer providers y respondía
-- "not_a_provider"; mp-create-preference tampoco podía leer bookings.
-- Acá, solo lo que las funciones leen o escriben directo (lo demás lo hacen con funciones security definer):
--   - providers:        mp-oauth (el prestador del usuario) y mp-create-preference (el nombre)
--   - bookings:         mp-create-preference (las reservas a pagar y mp_preference_id)
--   - mp_oauth_states:  mp-oauth (state y PKCE del OAuth)
-- En un proyecto viejo ya los tenía: no cambia nada. No cambia datos.
-- =====================================================================
set search_path = public, extensions;

grant select on public.providers to service_role;
grant select, update on public.bookings to service_role;
grant select, insert, delete on public.mp_oauth_states to service_role;

-- ===================== 20261028120000_exigir_dni.sql =====================
-- =====================================================================
-- TuTiempo · Bloque D · "Exigir DNI para aprobar prestadores" (D26)
-- La verificación por DNI (H10, D23, D24) queda detrás de una opción del panel admin, hoy activada: si TuTiempo decide
-- no pedir más el DNI, se apaga desde Comisión → Verificación y no hace falta cambiar código.
--   - app_settings.require_dni (por defecto true: todo sigue como hasta ahora).
--   - admin_set_provider: con la opción activada, activar sigue pidiendo número y fotos (o una verificación anterior con
--     fecha) y deja quién y cuándo verificó; apagada, activa sin DNI y no marca "Identidad verificada" (dni_verified
--     queda como estaba: el perfil público solo muestra el sello a quien se verificó de verdad).
--   - admin_set_require_dni(on): solo el admin.
--   - my_provider_status(): el estado del perfil propio (pending, active, suspended) para los pasos del panel.
-- El navegador lee la opción con el permiso de lectura de app_settings que ya tenía (grant select en la tabla).
-- No cambia datos.
-- =====================================================================
set search_path = public, extensions;

alter table public.app_settings add column if not exists require_dni boolean not null default true;

create or replace function public.admin_set_require_dni(p_on boolean) returns boolean
language plpgsql security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'forbidden'; end if;
  update public.app_settings set require_dni = coalesce(p_on, true), updated_at = now() where id;
  return coalesce(p_on, true);
end $$;

-- Igual que en 20261026025356_dni_retencion.sql, salvo el DNI: solo se exige con require_dni.
create or replace function public.admin_set_provider(pid bigint, p_status text, p_verified boolean) returns void
language plpgsql security definer set search_path = public as $$
declare p record; ph jsonb; need_dni boolean := coalesce((select s.require_dni from public.app_settings s where s.id), true);
begin
  if not public.is_admin() then raise exception 'forbidden'; end if;
  if p_status not in ('pending','active','suspended') then raise exception 'bad_status'; end if;
  select pr.id, pr.owner_id, pr.dni_verified, pp.dni_number, pp.dni_verified_at into p
    from public.providers pr left join public.provider_private pp on pp.provider_id = pr.id
   where pr.id = pid and pr.status <> 'deleted' for update of pr;
  if p.id is null then return; end if;
  if p_status = 'active' and not need_dni then
    -- sin DNI exigido: se activa y el sello de identidad queda como estaba
    update public.providers set status = 'active', updated_at = now() where id = pid;
  elsif p_status = 'active' then
    if not (p.dni_verified and p.dni_verified_at is not null) then
      if p.dni_number is null then raise exception 'dni_missing'; end if;
      ph := public.dni_photos(p.owner_id);
      if not ((ph->>'front')::boolean and (ph->>'back')::boolean) then raise exception 'dni_photos_missing'; end if;
    end if;
    update public.providers set status = 'active', dni_verified = true, updated_at = now() where id = pid;
    -- verificar con las fotos deja quién y cuándo (también a uno verificado antes del 2b, sin fecha)
    if not (p.dni_verified and p.dni_verified_at is not null) then
      update public.provider_private set dni_verified_at = now(), dni_verified_by = auth.uid() where provider_id = pid;
    end if;
  else
    update public.providers set status = p_status, dni_verified = coalesce(p_verified, dni_verified), updated_at = now() where id = pid;
  end if;
end $$;

-- estado del perfil del prestador que llama (los pasos del panel: "Aprobación de TuTiempo" cuando no se exige DNI)
create or replace function public.my_provider_status() returns text
language sql stable security definer set search_path = public as $$
  select p.status from public.providers p where p.owner_id = auth.uid() and p.status <> 'deleted' limit 1
$$;

revoke execute on function public.admin_set_require_dni(boolean) from public, anon, authenticated;
grant execute on function public.admin_set_require_dni(boolean) to authenticated;
revoke execute on function public.admin_set_provider(bigint, text, boolean) from public, anon, authenticated;
grant execute on function public.admin_set_provider(bigint, text, boolean) to authenticated;
revoke execute on function public.my_provider_status() from public, anon, authenticated;
grant execute on function public.my_provider_status() to authenticated;

-- ===================== 20261028160000_push.sql =====================
-- =====================================================================
-- TuTiempo · Bloque C · Notificaciones push (D27)
-- Los avisos de la app también salen como notificación al celular o la compu de quien las activó:
--   - cliente: los mismos que por email (confirmación, recordatorios de 24 h y de 2 h, reseña, cumpleaños y
--     cancelaciones), con la misma regla: "Recordatorios y novedades por notificación" (profiles.push_notices, prendida
--     por defecto) apaga los recordatorios, la reseña y el cumpleaños; la confirmación y las cancelaciones llegan siempre;
--   - prestador: "Nueva reserva" y "Cancelación del cliente" (profiles.push_bookings, prendida por defecto) y todo lo de
--     "Avisos de cobros" (provider_notices), que llega siempre.
-- - push_subscriptions: una por dispositivo (endpoint único), solo de servicios de push conocidos (push_endpoint_ok:
--   Google, Mozilla, Apple y Microsoft). Se agrega con push_subscribe; si otra cuenta la activa en el mismo dispositivo,
--   pasa a esa cuenta. Al cerrar sesión la app la borra (push_unsubscribe).
-- - push_outbox: la cola, una fila por aviso y por dispositivo. La llenan triggers en client_messages, provider_notices y
--   bookings; no guarda el texto: push_due lo arma al mandar, con lo mínimo (sin montos, sin DNI; del cliente al
--   prestador, solo el nombre de pila).
-- - La Edge Function push-send (con CRON_SECRET) pide los pendientes (push_due) y avisa cada resultado (push_result):
--   404/410 borra la suscripción; 429 y 5xx reintentan; el resto falla. La base la llama en el momento (pg_net, al
--   encolar) y pg_cron cada minuto (tt-push) como respaldo.
-- - Limpieza diaria: la cola terminada con más de 30 días y las suscripciones que fallan sin parar hace 30 días.
-- No cambia datos.
-- =====================================================================
set search_path = public, extensions;

-- ---------- Opciones (Mi perfil) ----------
alter table public.profiles add column if not exists push_notices boolean not null default true;
alter table public.profiles add column if not exists push_bookings boolean not null default true;
grant select (push_notices, push_bookings), update (push_notices, push_bookings) on public.profiles to authenticated;   -- su fila (profiles_self/update)

-- ---------- Servicios de push conocidos ----------
-- https, sin puerto ni usuario, y el host de un servicio de push (el mismo criterio que knownEndpoint en webpush.ts)
create or replace function public.push_endpoint_ok(p text) returns boolean
language sql immutable set search_path = public as $$
  select coalesce(char_length(p) <= 1000 and p ~ ('^https://(fcm\.googleapis\.com|([a-z0-9-]+\.)*push\.services\.mozilla\.com|'
                  || '([a-z0-9-]+\.)*push\.apple\.com|([a-z0-9-]+\.)*notify\.windows\.com)/'), false)
$$;

-- ---------- Suscripciones ----------
create table if not exists public.push_subscriptions (
  id               bigint generated always as identity primary key,
  user_id          uuid not null references auth.users(id) on delete cascade,
  endpoint         text not null unique check (char_length(endpoint) <= 1000),
  p256dh           text not null check (p256dh ~ '^[A-Za-z0-9_-]{86,88}$'),   -- 65 octetos en base64url
  auth             text not null check (auth ~ '^[A-Za-z0-9_-]{22,24}$'),     -- 16 octetos
  label            text check (char_length(label) <= 60),
  created_at       timestamptz not null default now(),
  last_ok_at       timestamptz,
  failures         smallint not null default 0,
  first_failure_at timestamptz
);
create index if not exists push_subscriptions_user on public.push_subscriptions (user_id);
alter table public.push_subscriptions enable row level security;   -- sin políticas: solo las funciones de abajo
revoke all on public.push_subscriptions from public, anon, authenticated;

-- agregar (o renovar) la suscripción de este dispositivo; hasta 10 por cuenta (se borran las más viejas)
create or replace function public.push_subscribe(p_endpoint text, p_p256dh text, p_auth text, p_label text default null) returns void
language plpgsql security definer set search_path = public as $$
declare uid uuid := auth.uid();
begin
  if uid is null then raise exception 'login_required'; end if;
  if not public.push_endpoint_ok(p_endpoint) then raise exception 'bad_push_endpoint'; end if;
  if coalesce(p_p256dh, '') !~ '^[A-Za-z0-9_-]{86,88}$' or coalesce(p_auth, '') !~ '^[A-Za-z0-9_-]{22,24}$' then
    raise exception 'bad_push_keys';
  end if;
  insert into public.push_subscriptions (user_id, endpoint, p256dh, auth, label)
  values (uid, p_endpoint, p_p256dh, p_auth, left(nullif(trim(p_label), ''), 60))
  on conflict (endpoint) do update set user_id = excluded.user_id, p256dh = excluded.p256dh, auth = excluded.auth,
    label = excluded.label, failures = 0, first_failure_at = null,
    -- si el dispositivo pasa a otra cuenta, lo pendiente de la anterior no le llega (se borra abajo)
    created_at = case when push_subscriptions.user_id = excluded.user_id then push_subscriptions.created_at else now() end;
  delete from public.push_outbox o using public.push_subscriptions s
   where s.endpoint = p_endpoint and o.subscription_id = s.id and o.user_id <> uid;
  delete from public.push_subscriptions where id in (
    select id from public.push_subscriptions where user_id = uid order by created_at desc offset 10);
end $$;

-- borrar la de este dispositivo (Desactivar o cerrar sesión): solo si es de quien llama
create or replace function public.push_unsubscribe(p_endpoint text) returns void
language sql security definer set search_path = public as $$
  delete from public.push_subscriptions where endpoint = p_endpoint and user_id = auth.uid()
$$;

-- ¿este dispositivo está suscripto a esta cuenta? (Mi perfil: "Activadas")
create or replace function public.push_registered(p_endpoint text) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.push_subscriptions where endpoint = p_endpoint and user_id = auth.uid())
$$;

-- ---------- La cola ----------
create table if not exists public.push_outbox (
  id              bigint generated always as identity primary key,
  subscription_id bigint not null references public.push_subscriptions(id) on delete cascade,
  user_id         uuid not null references auth.users(id) on delete cascade,
  kind            text not null check (kind in ('conf','r24','r2','rev','bday','cancel','new_booking','client_cancel','cobros','mp_reconnect')),
  source          text not null check (source in ('message','notice','booking')),
  source_id       bigint not null,
  booking_id      bigint references public.bookings(id) on delete set null,
  status          text not null default 'pending' check (status in ('pending','sent','failed','skipped')),
  attempts        smallint not null default 0,
  next_attempt_at timestamptz not null default now(),
  expires_at      timestamptz not null,
  last_status     smallint,
  last_error      text check (char_length(last_error) <= 300),
  skip_reason     text check (skip_reason in ('opt_out','stale')),
  created_at      timestamptz not null default now(),
  sent_at         timestamptz,
  unique (source, source_id, kind, subscription_id)
);
create index if not exists push_outbox_due on public.push_outbox (next_attempt_at) where status = 'pending';
alter table public.push_outbox enable row level security;   -- sin políticas: solo las funciones de abajo
revoke all on public.push_outbox from public, anon, authenticated;

-- los que el cliente puede apagar (como en email) y los que el prestador puede apagar
create or replace function public.push_optional(p_kind text) returns boolean
language sql immutable set search_path = public as $$ select p_kind in ('r24','r2','rev','bday') $$;
create or replace function public.push_booking_kind(p_kind text) returns boolean
language sql immutable set search_path = public as $$ select p_kind in ('new_booking','client_cancel') $$;

-- una fila por dispositivo de quien recibe (si no lo apagó)
create or replace function public.push_enqueue(p_user uuid, p_kind text, p_source text, p_source_id bigint, p_booking bigint, p_expires timestamptz) returns void
language plpgsql security definer set search_path = public as $$
declare pr record;
begin
  if p_user is null or p_expires <= now() then return; end if;
  select push_notices, push_bookings into pr from public.profiles where id = p_user;
  if (public.push_optional(p_kind) and not coalesce(pr.push_notices, true))
     or (public.push_booking_kind(p_kind) and not coalesce(pr.push_bookings, true)) then
    return;
  end if;
  insert into public.push_outbox (subscription_id, user_id, kind, source, source_id, booking_id, expires_at)
  select s.id, p_user, p_kind, p_source, p_source_id, p_booking, p_expires from public.push_subscriptions s where s.user_id = p_user
  on conflict do nothing;
end $$;

-- cliente: los avisos que la app le deja en client_messages (los mismos tipos que van por email)
create or replace function public.client_messages_push() returns trigger
language plpgsql security definer set search_path = public as $$
declare bid bigint; starts timestamptz;
begin
  if new.kind not in ('conf','r24','r2','rev','bday','cancel') then return null; end if;
  if new.kind <> 'bday' and new.ref ~ '^[0-9]{1,18}$' then
    select id, starts_at into bid, starts from public.bookings where id = new.ref::bigint;
  end if;
  perform public.push_enqueue(new.user_id, new.kind, 'message', new.id, bid,
    -- un recordatorio vale hasta que empieza el turno; el resto, dos días
    case when new.kind in ('r24','r2') and starts is not null then starts else now() + interval '2 days' end);
  return null;
end $$;
drop trigger if exists client_messages_push on public.client_messages;
create trigger client_messages_push after insert on public.client_messages
  for each row execute function public.client_messages_push();

-- prestador: "Avisos de cobros" (siempre)
create or replace function public.provider_notices_push() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  perform public.push_enqueue((select owner_id from public.providers where id = new.provider_id),
    case when new.kind = 'mp_reconnect' then 'mp_reconnect' else 'cobros' end, 'notice', new.id, null, now() + interval '3 days');
  return null;
end $$;
drop trigger if exists provider_notices_push on public.provider_notices;
create trigger provider_notices_push after insert on public.provider_notices
  for each row execute function public.provider_notices_push();

-- prestador: una reserva de la app que queda confirmada (la seña acreditada o sin seña) y el cliente que cancela
create or replace function public.bookings_push() returns trigger
language plpgsql security definer set search_path = public as $$
declare owner uuid;
begin
  if new.source <> 'app' or new.starts_at <= now() then return null; end if;
  select owner_id into owner from public.providers where id = new.provider_id;
  if new.status = 'confirmed' and (tg_op = 'INSERT' or old.status = 'hold') then
    perform public.push_enqueue(owner, 'new_booking', 'booking', new.id, new.id, new.starts_at);
  elsif tg_op = 'UPDATE' and old.status = 'confirmed' and new.status = 'cancelled_client' then
    perform public.push_enqueue(owner, 'client_cancel', 'booking', new.id, new.id, new.starts_at);
  end if;
  return null;
end $$;
drop trigger if exists bookings_push on public.bookings;
create trigger bookings_push after insert or update of status on public.bookings
  for each row execute function public.bookings_push();

-- ---------- Llamar a push-send ----------
-- p_quiet: desde el trigger de la cola no avisa si faltan los secretos (en un entorno sin Vault no hace nada)
create or replace function public.run_push_send(p_quiet boolean default false) returns bigint
language plpgsql security definer set search_path = public as $$
declare url text; key text;
begin
  select decrypted_secret into url from vault.decrypted_secrets where name = 'tt_project_url';
  select decrypted_secret into key from vault.decrypted_secrets where name = 'tt_cron_secret';
  if coalesce(url, '') = '' or coalesce(key, '') = '' then
    if not p_quiet then raise warning 'run_push_send: faltan tt_project_url o tt_cron_secret en Vault (ver docs/02)'; end if;
    return null;
  end if;
  return net.http_post(
    url := rtrim(url, '/') || '/functions/v1/push-send',
    headers := jsonb_build_object('Authorization', 'Bearer ' || key, 'Content-Type', 'application/json'),
    body := '{}'::jsonb,
    timeout_milliseconds := 30000);
end $$;

-- en el momento: una llamada por sentencia que encola (pg_net la manda solo si la transacción se confirma)
create or replace function public.push_outbox_kick() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  perform public.run_push_send(true);
  return null;
exception when others then
  -- un problema para llamar a la función nunca frena el turno ni el aviso: el cron lo manda en un minuto
  return null;
end $$;
drop trigger if exists push_outbox_kick on public.push_outbox;
create trigger push_outbox_kick after insert on public.push_outbox
  for each statement execute function public.push_outbox_kick();

-- respaldo: cada minuto (requiere pg_cron y pg_net; si no están, no hace nada y se puede volver a correr)
do $$ begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') and exists (select 1 from pg_extension where extname = 'pg_net') then
    perform cron.schedule('tt-push', '* * * * *', 'select public.run_push_send()');
  end if;
end $$;

-- ---------- Lo que la función tiene que mandar ----------
-- día y hora cortos para la notificación: "jue 22/10, 17:30" (en la hora del prestador)
create or replace function public.push_when(p_start timestamptz, p_pid bigint) returns text
language sql stable security definer set search_path = public as $$
  select (array['dom','lun','mar','mié','jue','vie','sáb'])[extract(dow from lt)::int + 1] || ' ' || to_char(lt, 'DD/MM, HH24:MI')
  from (select p_start at time zone public.provider_tz(p_pid) as lt) x
$$;

-- Toma hasta p_limit pendientes (los reserva 2 minutos para que dos corridas no manden lo mismo), descarta los que ya no
-- van y arma lo que se muestra: título, texto (lo mínimo), adónde lleva al tocarla, etiqueta, TTL y urgencia.
create or replace function public.push_due(p_limit int default 100)
returns table (id bigint, endpoint text, p256dh text, auth text, title text, body text, url text, tag text, ttl int, urgency text)
language plpgsql security definer set search_path = public as $$
declare r record; skip text; t text; b text; u text; who text; svc text; pname text; lt timestamp;
        b_status text; b_start timestamptz; b_pid bigint; b_svc text; b_client text;
begin
  for r in select o.id, o.kind, o.source, o.source_id, o.booking_id, o.expires_at, s.endpoint, s.p256dh, s.auth,
                  coalesce(pr.push_notices, true) as wants, coalesce(pr.push_bookings, true) as wants_bookings
             from public.push_outbox o
             join public.push_subscriptions s on s.id = o.subscription_id
             left join public.profiles pr on pr.id = o.user_id
            where o.status = 'pending' and o.next_attempt_at <= now()
            order by o.next_attempt_at, o.id
            limit greatest(coalesce(p_limit, 100), 1)
            for update of o skip locked loop
    b_status := null; b_start := null; b_pid := null; b_svc := null; b_client := null;
    if r.booking_id is not null then
      select bb.status, bb.starts_at, bb.provider_id, bb.service_name, bb.client_name into b_status, b_start, b_pid, b_svc, b_client
        from public.bookings bb where bb.id = r.booking_id;
    end if;
    skip := case when (public.push_optional(r.kind) and not r.wants) or (public.push_booking_kind(r.kind) and not r.wants_bookings) then 'opt_out'
                 when r.expires_at <= now() then 'stale'
                 when r.kind in ('conf','r24','r2','new_booking') and (b_status is distinct from 'confirmed' or b_start <= now()) then 'stale'
                 when r.kind = 'client_cancel' and (b_start is null or b_start <= now()) then 'stale'
            end;
    if skip is not null then
      update public.push_outbox set status = 'skipped', skip_reason = skip where push_outbox.id = r.id;
      continue;
    end if;
    t := null; b := null; u := null;
    if r.source = 'message' then
      select p.name into pname from public.client_messages m join public.providers p on p.id = m.provider_id where m.id = r.source_id;
      lt := b_start at time zone public.provider_tz(b_pid);
      case r.kind
        when 'conf' then t := 'Turno confirmado'; b := pname || ' · ' || public.push_when(b_start, b_pid);
        when 'r24'  then t := 'Mañana tenés turno'; b := pname || ' a las ' || to_char(lt, 'HH24:MI');
        when 'r2'   then t := 'Hoy a las ' || to_char(lt, 'HH24:MI') || ' tenés turno'; b := pname || coalesce(' · ' || nullif(b_svc, ''), '');
        when 'rev'  then t := '¿Qué tal tu turno?'; b := 'Contale a ' || pname || ' cómo te fue';
        when 'bday' then t := '¡Feliz cumpleaños!'; b := 'De parte de ' || pname;
        else t := case when b_status = 'expired' then 'No pudimos confirmar tu turno' else 'Se canceló tu turno' end;
             b := pname || '. Abrí TuTiempo para ver el detalle.';
      end case;
      u := case when r.booking_id is not null and r.kind in ('conf','r24','r2','cancel','rev') then '/turno/' || r.booking_id else '/mis-turnos' end;
    elsif r.source = 'booking' then
      -- del cliente, solo el nombre de pila (sin apellido ni teléfono)
      who := left(coalesce(nullif(split_part(trim(b_client), ' ', 1), ''), 'Un cliente'), 30);
      svc := coalesce(nullif(b_svc, ''), 'Turno');
      t := case r.kind when 'new_booking' then 'Nueva reserva' else 'Se canceló una reserva' end;
      b := who || ' · ' || svc || ' · ' || public.push_when(b_start, b_pid);
      u := '/panel/agenda?dia=' || to_char(b_start at time zone public.provider_tz(b_pid), 'YYYY-MM-DD');
    else
      t := case r.kind when 'mp_reconnect' then 'Volvé a conectar Mercado Pago' else 'Novedad en tus cobros' end;
      b := case r.kind when 'mp_reconnect' then 'Hoy no podés cobrar señas. Conectalo desde tu perfil.' else 'Abrí tu panel para ver el detalle.' end;
      u := case r.kind when 'mp_reconnect' then '/panel/perfil' else '/panel/agenda' end;
    end if;
    if t is null or b is null then
      update public.push_outbox set status = 'skipped', skip_reason = 'stale' where push_outbox.id = r.id;
      continue;
    end if;
    update public.push_outbox set next_attempt_at = now() + interval '2 minutes' where push_outbox.id = r.id;
    id := r.id; endpoint := r.endpoint; p256dh := r.p256dh; auth := r.auth; title := left(t, 80); body := left(b, 160); url := u;
    -- los avisos de un mismo turno se reemplazan entre sí en la pantalla (el recordatorio pisa a la confirmación)
    tag := case when r.booking_id is not null then 'turno-' || r.booking_id else r.kind || '-' || r.source_id end;
    -- cuánto la guarda el servicio de push si el dispositivo está apagado: hasta que vence, y nunca después del turno
    ttl := greatest(60, least(2419200, extract(epoch from (least(r.expires_at, case when r.kind in ('conf','r24','r2','new_booking') then b_start end) - now()))::int));
    urgency := case when r.kind in ('conf','cancel','r2','new_booking','client_cancel','mp_reconnect') then 'high' else 'normal' end;
    return next;
  end loop;
end $$;

-- ---------- Resultado de cada envío ----------
-- p_status: el código HTTP del servicio de push (0 si no respondió).
--   2xx: enviado. 404/410: la suscripción venció o la sacaron: se borra (con lo pendiente de ese dispositivo).
--   429, 5xx o sin respuesta: reintento a 1, 5, 15 y 60 minutos, sin pasar del vencimiento; después del quinto, falla.
--   El resto (400, 401, 403, 413): falla enseguida (403 suele ser una clave VAPID que no coincide).
create or replace function public.push_result(p_id bigint, p_status int, p_error text default null) returns void
language plpgsql security definer set search_path = public as $$
declare o record; n int; wait interval;
begin
  select * into o from public.push_outbox where id = p_id for update;
  if o.id is null or o.status <> 'pending' then return; end if;
  n := o.attempts + 1;
  if p_status between 200 and 299 then
    update public.push_outbox set status = 'sent', attempts = n, sent_at = now(), last_status = p_status, last_error = null where id = p_id;
    update public.push_subscriptions set last_ok_at = now(), failures = 0, first_failure_at = null where id = o.subscription_id;
    return;
  end if;
  if p_status in (404, 410) then
    delete from public.push_subscriptions where id = o.subscription_id;
    return;
  end if;
  update public.push_subscriptions set failures = least(failures + 1, 30000), first_failure_at = coalesce(first_failure_at, now())
   where id = o.subscription_id;
  wait := (array[interval '1 minute', interval '5 minutes', interval '15 minutes', interval '1 hour'])[least(n, 4)];
  if (p_status = 0 or p_status = 429 or p_status >= 500) and n < 5 and now() + wait < o.expires_at then
    update public.push_outbox set attempts = n, last_status = p_status, last_error = left(p_error, 300), next_attempt_at = now() + wait where id = p_id;
  else
    update public.push_outbox set status = 'failed', attempts = n, last_status = p_status, last_error = left(p_error, 300) where id = p_id;
  end if;
end $$;

-- ---------- Estado para el admin ----------
-- cuántos dispositivos y cómo salieron las últimas 24 horas; vapid_rejected > 0 = las claves VAPID no coinciden
create or replace function public.admin_push_health() returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'forbidden'; end if;
  return jsonb_build_object(
    'devices', (select count(*) from public.push_subscriptions),
    'sent_24h', (select count(*) from public.push_outbox where status = 'sent' and sent_at > now() - interval '1 day'),
    'failed_24h', (select count(*) from public.push_outbox where status = 'failed' and created_at > now() - interval '1 day'),
    'vapid_rejected_24h', (select count(*) from public.push_outbox where last_status in (401, 403) and created_at > now() - interval '1 day'));
end $$;

-- ---------- Limpieza diaria ----------
-- La de 20261026033854_emails.sql más la cola de push terminada con más de 30 días y las suscripciones que fallan sin
-- parar hace 30 días (las que vencen de verdad las borra push_result con el 404/410).
create or replace function public.daily_cleanup() returns jsonb
language plpgsql security definer set search_path = public as $$
declare n_states int; n_events int; n_emails int; n_push int; n_subs int;
begin
  delete from public.mp_oauth_states where created_at < now() - interval '1 day';
  get diagnostics n_states = row_count;
  delete from public.mp_webhook_events e
   where e.created_at < now() - interval '180 days'
     and not exists (select 1 from public.payments p where p.mp_payment_id = e.mp_payment_id
                     and p.outcome = 'review' and p.review_resolved_at is null);
  get diagnostics n_events = row_count;
  delete from public.email_outbox where status in ('sent','skipped','failed') and created_at < now() - interval '90 days';
  get diagnostics n_emails = row_count;
  delete from public.push_outbox where status in ('sent','skipped','failed') and created_at < now() - interval '30 days';
  get diagnostics n_push = row_count;
  delete from public.push_subscriptions where first_failure_at < now() - interval '30 days';
  get diagnostics n_subs = row_count;
  return jsonb_build_object('oauth_states', n_states, 'webhook_events', n_events, 'emails', n_emails, 'push', n_push, 'push_devices', n_subs);
end $$;

-- ---------- Permisos ----------
revoke execute on function public.push_endpoint_ok(text), public.push_optional(text), public.push_booking_kind(text),
  public.push_enqueue(uuid, text, text, bigint, bigint, timestamptz), public.client_messages_push(), public.provider_notices_push(),
  public.bookings_push(), public.run_push_send(boolean), public.push_outbox_kick(), public.push_when(timestamptz, bigint),
  public.push_due(int), public.push_result(bigint, int, text), public.push_subscribe(text, text, text, text),
  public.push_unsubscribe(text), public.push_registered(text), public.admin_push_health() from public, anon, authenticated;
grant execute on function public.push_subscribe(text, text, text, text), public.push_unsubscribe(text), public.push_registered(text),
  public.admin_push_health() to authenticated;
grant execute on function public.push_due(int), public.push_result(bigint, int, text), public.run_push_send(boolean) to service_role;
revoke execute on function public.daily_cleanup() from public, anon, authenticated;
grant execute on function public.daily_cleanup() to service_role;

-- ===================== 20261031120000_avisos_mp.sql =====================
-- Paso 1 (correcciones v4): ningún pago de Mercado Pago queda sin registrar aunque el aviso no llegue o se rechace.
-- - mp_checkouts: cada cobro que se abre (mp-create-preference) con un token de regreso. La pantalla de regreso lo usa
--   para mostrar el estado del pago y del turno SIN sesión (checkout_status), y mp-reconcile lo usa para preguntarle a
--   Mercado Pago por el pago si el aviso no llegó (checkouts_due / checkout_checked, cron tt-mp-sync cada 2 minutos).
-- - mp_webhook_events: también quedan los avisos rechazados ANTES de procesar (firma inválida o vencida, sin firma, sin
--   datos, configuración incompleta) y los pagos que encontró la consulta sin aviso ('recovered'). Con el detalle (sin
--   datos personales), cuántas veces llegó (hits) y la última vez. Un aviso repetido suma hits en vez de otra fila.
-- - admin_review: el detalle de cada aviso y un resumen ('webhook_alert') para el aviso de "Para revisar".
-- - checkout_backfill: para los cobros abiertos antes de esta migración (por ejemplo, los del 30/10). No corre sola: la
--   corre Bruno a mano (docs/02), porque puede confirmar o devolver pagos reales.

-- ---------- Avisos rechazados o recuperados ----------
alter table public.mp_webhook_events add column if not exists detail text check (char_length(detail) <= 160);
alter table public.mp_webhook_events add column if not exists hits int not null default 1;
alter table public.mp_webhook_events add column if not exists last_at timestamptz not null default now();
alter table public.mp_webhook_events drop constraint if exists mp_webhook_events_reason_check;
alter table public.mp_webhook_events add constraint mp_webhook_events_reason_check check (reason in (
  'unknown_provider','payment_not_found','wrong_collector','bad_currency',            -- después de consultar el pago
  'bad_signature','stale_signature','no_signature','bad_request','config_error',     -- antes de procesar (rechazados)
  'recovered')) not valid;                                                            -- pago sin aviso, lo encontró mp-reconcile
-- not valid (11/11): la migración más nueva la vuelve a crear validada (TODO_EN_UNO.sql se puede volver a correr)
create index if not exists mp_webhook_events_dedupe on public.mp_webhook_events (reason, mp_payment_id, last_at desc);

-- un solo registro por motivo, pago y prestador en 24 h (los reintentos de Mercado Pago suman hits); a lo sumo 500
-- registros nuevos o repetidos por hora: un aviso falso en cantidad no llena la tabla
drop function if exists public.mp_webhook_event(text, bigint, bigint, text);
create or replace function public.mp_webhook_event(p_payment_id text, p_provider bigint, p_account bigint, p_reason text,
                                                   p_detail text default null) returns void
language plpgsql security definer set search_path = public as $$
declare pay text := nullif(left(regexp_replace(coalesce(p_payment_id, ''), '[^A-Za-z0-9_-]', '', 'g'), 40), '');
        prov bigint := (select id from public.providers where id = p_provider);
        acc bigint := (select id from public.mp_accounts where id = p_account);
        det text := nullif(left(btrim(regexp_replace(coalesce(p_detail, ''), '[[:cntrl:]<>]', ' ', 'g')), 160), '');
        hit bigint;
begin
  if (select count(*) from public.mp_webhook_events where last_at > now() - interval '1 hour') >= 500 then return; end if;
  update public.mp_webhook_events set hits = hits + 1, last_at = now(), detail = coalesce(det, detail)
   where id = (select id from public.mp_webhook_events
                where reason = p_reason and mp_payment_id is not distinct from pay and provider_id is not distinct from prov
                  and last_at > now() - interval '24 hours'
                order by last_at desc limit 1)
  returning id into hit;
  if hit is null then
    insert into public.mp_webhook_events (mp_payment_id, provider_id, mp_account_id, reason, detail)
    values (pay, prov, acc, p_reason, det);
  end if;
end $$;

-- ---------- Cobros abiertos: token de regreso y consulta a Mercado Pago ----------
create table if not exists public.mp_checkouts (
  id            bigint generated always as identity primary key,
  token_hash    text not null unique check (token_hash ~ '^[0-9a-f]{64}$'),   -- sha256 del token (el token viaja solo en la vuelta)
  booking_ids   bigint[] not null check (cardinality(booking_ids) between 1 and 4),   -- en el orden del external_reference
  provider_id   bigint references public.providers(id) on delete cascade,
  mp_account_id bigint references public.mp_accounts(id) on delete set null,          -- la cuenta que cobra (y con la que se consulta)
  created_at    timestamptz not null default now(),
  checks        smallint not null default 0,
  next_check_at timestamptz not null default now() + interval '2 minutes',
  last_check_at timestamptz,
  last_error    text check (char_length(last_error) <= 200),
  closed_at     timestamptz,
  closed_reason text check (closed_reason in ('paid','gave_up'))
);
create index if not exists mp_checkouts_due on public.mp_checkouts (next_check_at) where closed_at is null;
create index if not exists mp_checkouts_provider on public.mp_checkouts (provider_id) where closed_at is null;
alter table public.mp_checkouts enable row level security;
revoke all on public.mp_checkouts from public, anon, authenticated;
grant select, insert, update, delete on public.mp_checkouts to service_role;

create or replace function public.checkout_hash(p_token text) returns text
language sql immutable set search_path = public as $$
  select encode(sha256(convert_to(coalesce(p_token, ''), 'UTF8')), 'hex')
$$;

-- abre el cobro (mp-create-preference, antes de crear la preferencia) y devuelve el token de regreso
create or replace function public.checkout_open(p_booking_ids bigint[], p_account bigint) returns text
language plpgsql security definer set search_path = public as $$
declare tok text := replace(gen_random_uuid()::text, '-', '') || replace(gen_random_uuid()::text, '-', '');
        pid bigint; n int;
begin
  select min(provider_id), count(*) into pid, n from public.bookings
   where id = any(coalesce(p_booking_ids, '{}')) and source = 'app' and status = 'hold';
  if n = 0 or n <> cardinality(p_booking_ids) or n > 4
     or (select count(distinct provider_id) from public.bookings where id = any(p_booking_ids)) <> 1 then
    raise exception 'bad_checkout';
  end if;
  insert into public.mp_checkouts (token_hash, booking_ids, provider_id, mp_account_id)
  values (public.checkout_hash(tok), p_booking_ids, pid, (select id from public.mp_accounts where id = p_account and provider_id = pid));
  return tok;
end $$;

-- estado para la pantalla de regreso, sin sesión: solo el servicio, el prestador, el día y la hora (nada del cliente ni
-- montos). Estados: confirmed, partial, refunded, waiting (hold vigente), checking (venció el hold pero todavía se le
-- pregunta a Mercado Pago), not_paid. null si el token no existe.
create or replace function public.checkout_status(p_token text) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare ck record; st record; tz text; state text;
begin
  if coalesce(p_token, '') !~ '^[0-9a-f]{64}$' then return null; end if;
  select * into ck from public.mp_checkouts where token_hash = public.checkout_hash(p_token);
  if ck.id is null then return null; end if;
  select count(*) as n,
         count(*) filter (where b.status in ('confirmed','done','no_show') and b.payment_id is not null) as conf,
         count(*) filter (where b.status = 'hold' and b.hold_expires_at > now()) as holding,
         count(*) filter (where b.payment_id is not null and b.status not in ('confirmed','done','no_show')) as back,
         min(b.starts_at) as starts_at, min(b.provider_id) as pid,
         (array_agg(b.service_name order by b.starts_at))[1] as service
    into st from public.bookings b where b.id = any(ck.booking_ids);
  if st.n = 0 then return null; end if;
  state := case when st.conf = st.n then 'confirmed'
                when st.conf > 0 then 'partial'
                when st.back > 0 then 'refunded'
                when st.holding > 0 then 'waiting'
                when ck.closed_at is null then 'checking'
                else 'not_paid' end;
  tz := public.provider_tz(st.pid);
  return jsonb_build_object('state', state, 'n', st.n, 'confirmed', st.conf, 'booking', ck.booking_ids[1],
    'service', st.service, 'provider', (select name from public.providers where id = st.pid), 'provider_id', st.pid,
    'date', to_char(st.starts_at at time zone tz, 'YYYY-MM-DD'), 'time', to_char(st.starts_at at time zone tz, 'HH24:MI'));
end $$;

-- los cobros que hay que consultar (mp-reconcile). Primero cierra los ya pagados (todos sus turnos tienen pago o ya no
-- esperan uno) y los de más de 3 días; borra los cerrados de más de 30 días. Cada fila que devuelve queda reservada 2
-- minutos (dos corridas a la vez no consultan el mismo cobro). p_only: solo ese cobro (desde la pantalla de regreso).
create or replace function public.checkouts_due(p_limit int default 30, p_only bigint default null)
returns table (id bigint, booking_ids bigint[], provider_id bigint, mp_account_id bigint, external_reference text)
language plpgsql security definer set search_path = public as $$
begin
  update public.mp_checkouts c set closed_at = now(), closed_reason = 'paid'
   where c.closed_at is null
     and not exists (select 1 from public.bookings b where b.id = any(c.booking_ids) and b.payment_id is null and b.status in ('hold','expired'));
  update public.mp_checkouts c set closed_at = now(), closed_reason = 'gave_up'
   where c.closed_at is null and c.created_at < now() - interval '3 days';
  delete from public.mp_checkouts c where c.closed_at < now() - interval '30 days';
  return query
  with picked as (
    select c.id from public.mp_checkouts c
     where c.closed_at is null and c.next_check_at <= now() and (p_only is null or c.id = p_only)
     order by c.next_check_at limit least(greatest(coalesce(p_limit, 30), 1), 100)
     for update skip locked)
  update public.mp_checkouts c set next_check_at = now() + interval '2 minutes'
    from picked where c.id = picked.id
  returning c.id, c.booking_ids, c.provider_id, c.mp_account_id, array_to_string(c.booking_ids, ',');
end $$;

-- resultado de una consulta: encontró el pago (se cierra) o se vuelve a preguntar más tarde (2, 3, 5, 10, 15, 30 min
-- y después cada hora, hasta los 3 días)
create or replace function public.checkout_checked(p_id bigint, p_found boolean, p_error text default null) returns void
language sql security definer set search_path = public as $$
  update public.mp_checkouts set checks = least(checks + 1, 1000), last_check_at = now(), last_error = left(p_error, 200),
         closed_at = case when p_found then now() end, closed_reason = case when p_found then 'paid' end,
         next_check_at = now() + case least(checks, 6) when 0 then interval '2 minutes' when 1 then interval '3 minutes'
                                   when 2 then interval '5 minutes' when 3 then interval '10 minutes' when 4 then interval '15 minutes'
                                   when 5 then interval '30 minutes' else interval '1 hour' end
   where id = p_id
$$;

-- la pantalla de regreso pide consultar ya (a lo sumo cada 15 segundos por cobro): devuelve el id o null
create or replace function public.checkout_poke(p_token text) returns bigint
language sql security definer set search_path = public as $$
  update public.mp_checkouts set next_check_at = now()
   where token_hash = public.checkout_hash(p_token) and closed_at is null
     and (last_check_at is null or last_check_at < now() - interval '15 seconds')
  returning id
$$;

-- un aviso del prestador que no se pudo procesar: sus cobros abiertos se consultan en la próxima corrida (el aviso no
-- se usa para nada más: lo que vale es lo que responde la API de Mercado Pago)
create or replace function public.checkout_hint(p_provider bigint) returns void
language sql security definer set search_path = public as $$
  update public.mp_checkouts set next_check_at = least(next_check_at, now())
   where provider_id = p_provider and closed_at is null and created_at > now() - interval '3 days'
$$;

-- cobros abiertos antes de esta migración (con preferencia y sin pago): se suman a la consulta. Lo corre Bruno a mano
-- (docs/02), sabiendo que si Mercado Pago tiene el pago aprobado, el turno se confirma o se devuelve la plata.
create or replace function public.checkout_backfill(p_days int default 7) returns int
language plpgsql security definer set search_path = public as $$
declare n int;
begin
  insert into public.mp_checkouts (token_hash, booking_ids, provider_id, mp_account_id, next_check_at)
  select public.checkout_hash(gen_random_uuid()::text || gen_random_uuid()::text), g.ids, g.provider_id, null, now()
    from (select b.provider_id, b.mp_preference_id, array_agg(b.id order by b.id) as ids
            from public.bookings b
           where b.source = 'app' and b.payment_id is null and b.status in ('hold','expired') and b.mp_preference_id is not null
             and b.created_at > now() - make_interval(days => least(greatest(coalesce(p_days, 7), 1), 30))
           group by b.provider_id, b.mp_preference_id) g
   where cardinality(g.ids) <= 4
     and not exists (select 1 from public.mp_checkouts c where c.closed_at is null and c.booking_ids && g.ids);
  get diagnostics n = row_count;
  return n;
end $$;

-- ---------- Cron: consulta cada 2 minutos (mp-reconcile, con CRON_SECRET desde Vault) ----------
create or replace function public.run_mp_reconcile(p_quiet boolean default false) returns bigint
language plpgsql security definer set search_path = public as $$
declare url text; key text;
begin
  select decrypted_secret into url from vault.decrypted_secrets where name = 'tt_project_url';
  select decrypted_secret into key from vault.decrypted_secrets where name = 'tt_cron_secret';
  if coalesce(url, '') = '' or coalesce(key, '') = '' then
    if not p_quiet then raise warning 'run_mp_reconcile: faltan tt_project_url o tt_cron_secret en Vault (ver docs/02)'; end if;
    return null;
  end if;
  -- solo si hay algo que consultar (casi siempre no hay nada: no se llama a la función de balde)
  if not exists (select 1 from public.mp_checkouts where closed_at is null and next_check_at <= now()) then return null; end if;
  return net.http_post(
    url := rtrim(url, '/') || '/functions/v1/mp-reconcile',
    headers := jsonb_build_object('Authorization', 'Bearer ' || key, 'Content-Type', 'application/json'),
    body := '{}'::jsonb,
    timeout_milliseconds := 30000);
end $$;
do $$ begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') and exists (select 1 from pg_extension where extname = 'pg_net') then
    perform cron.schedule('tt-mp-sync', '*/2 * * * *', 'select public.run_mp_reconcile()');
  end if;
end $$;

-- ---------- Para revisar: el detalle de los avisos y el resumen para el aviso de arriba ----------
create or replace function public.admin_review() returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'forbidden'; end if;
  return jsonb_build_object(
    'refunds', (select coalesce(jsonb_agg(x order by x.failed desc, x.created_at), '[]') from (
      select r.id, r.amount, r.reason, r.status, r.attempts, r.last_error, r.last_attempt_at, r.next_attempt_at, r.created_at,
             r.mp_payment_id, (r.status = 'failed') as failed, p.name as provider_name, b.client_name, b.starts_at
      from public.refunds r left join public.providers p on p.id = r.provider_id left join public.bookings b on b.id = r.booking_id
      where r.status = 'failed' or (r.status = 'pending' and r.attempts > 0)
      order by r.created_at limit 200) x),
    'payments', (select coalesce(jsonb_agg(x order by x.created_at), '[]') from (
      select pm.id, pm.mp_payment_id, pm.amount, pm.fee_expected, pm.fee_mp, pm.mp_status, pm.review_reasons, pm.created_at,
             pm.collector_id, (pm.mp_account_id is not null) as refundable_from_app, public.payment_reprocessable(pm.id) as reprocessable,
             -- lo que falta devolver: lo cobrado que no respalda un turno que sigue en pie, menos lo ya devuelto o pedido
             greatest(pm.amount
                      - coalesce((select sum(pb.amount) from public.payment_bookings pb join public.bookings b on b.id = pb.booking_id
                                  where pb.payment_id = pm.id and pb.result = 'confirmed'
                                    and b.status in ('confirmed','done','no_show','cancelled_client')), 0)
                      - coalesce((select sum(r.amount) from public.refunds r where r.payment_id = pm.id and r.status <> 'cancelled'), 0), 0) as refundable,
             p.name as provider_name, (select min(b.client_name) from public.bookings b where b.payment_id = pm.id) as client_name
      from public.payments pm left join public.providers p on p.id = pm.provider_id
      where pm.outcome = 'review' and pm.review_resolved_at is null
      order by pm.created_at limit 200) x),
    -- cuentas que hoy no pueden cobrar o devolver por un error de su llave: las que cobran, y las de solo devoluciones
    -- que todavía tienen devoluciones pendientes
    'accounts', (select coalesce(jsonb_agg(x order by x.error_at), '[]') from (
      select a.id, a.mp_user_id, a.status, a.last_error, coalesce(a.last_error_at, a.connected_at) as error_at, p.name as provider_name,
             (select count(*) from public.refunds r where r.mp_account_id = a.id and r.status in ('pending','failed')) as refunds_pending
      from public.mp_accounts a join public.providers p on p.id = a.provider_id
      where a.last_error is not null and a.status <> 'purged'
        and (a.status = 'active' or exists (select 1 from public.refunds r where r.mp_account_id = a.id and r.status in ('pending','failed')))
      order by coalesce(a.last_error_at, a.connected_at) limit 200) x),
    'webhook_events', (select coalesce(jsonb_agg(x order by x.last_at desc), '[]') from (
      select e.id, e.mp_payment_id, e.reason, e.detail, e.hits, e.created_at, e.last_at, p.name as provider_name
      from public.mp_webhook_events e left join public.providers p on p.id = e.provider_id
      where e.last_at > now() - interval '30 days'
      order by e.last_at desc limit 50) x),
    -- avisos rechazados antes de procesar (casi siempre, Mercado Pago mal configurado) y pagos sin aviso, últimos 7 días
    'webhook_alert', (select jsonb_build_object(
        'rejected', coalesce(sum(e.hits) filter (where e.reason in ('bad_signature','stale_signature','no_signature','bad_request','config_error')), 0),
        'rejected_last', max(e.last_at) filter (where e.reason in ('bad_signature','stale_signature','no_signature','bad_request','config_error')),
        'rejected_reason', (select e2.reason from public.mp_webhook_events e2
                             where e2.last_at > now() - interval '7 days'
                               and e2.reason in ('bad_signature','stale_signature','no_signature','bad_request','config_error')
                             order by e2.last_at desc limit 1),
        'recovered', count(*) filter (where e.reason = 'recovered'),
        'recovered_last', max(e.last_at) filter (where e.reason = 'recovered'))
      from public.mp_webhook_events e where e.last_at > now() - interval '7 days'));
end $$;

-- ---------- Permisos ----------
revoke execute on function public.mp_webhook_event(text, bigint, bigint, text, text), public.checkout_hash(text),
  public.checkout_open(bigint[], bigint), public.checkout_status(text), public.checkouts_due(int, bigint),
  public.checkout_checked(bigint, boolean, text), public.checkout_poke(text), public.checkout_hint(bigint),
  public.checkout_backfill(int), public.run_mp_reconcile(boolean) from public, anon, authenticated;
grant execute on function public.mp_webhook_event(text, bigint, bigint, text, text), public.checkout_open(bigint[], bigint),
  public.checkouts_due(int, bigint), public.checkout_checked(bigint, boolean, text), public.checkout_poke(text),
  public.checkout_hint(bigint), public.checkout_status(text), public.run_mp_reconcile(boolean) to service_role;
-- la pantalla de regreso, con o sin sesión
grant execute on function public.checkout_status(text) to anon, authenticated;
grant execute on function public.admin_review() to authenticated;

-- ===================== 20261031160000_pago_tarde.sql =====================
-- D29: un pago que llega cuando la hora del turno ya pasó (por ejemplo, un aviso de Mercado Pago tardío o un pago que
-- recupera mp-reconcile días después) se DEVUELVE, aunque el horario esté libre. Antes, se confirmaba un turno en el pasado.
-- - refunds.reason suma 'booking_past'; confirm_payment_core lo usa antes de intentar confirmar.
-- - El cliente y el prestador reciben el aviso de siempre del pago devuelto (refunds_expired_notice, refunds_late_notice)
--   con el motivo "después de la hora del turno".

alter table public.refunds drop constraint if exists refunds_reason_check;
alter table public.refunds add constraint refunds_reason_check
  check (reason in ('provider_cancelled','slot_taken','booking_unavailable','amount_short','unknown_booking','admin','booking_past'));

create or replace function public.confirm_payment_core(p_booking_ids bigint[], p_payment_id text, p_amount int,
                                                       p_provider bigint, p_account bigint, p_fee_mp int, p_collector text,
                                                       p_raw jsonb, p_status_detail text)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare ids bigint[] := array(select distinct x from unnest(coalesce(p_booking_ids, '{}')) x where x is not null);
        pid bigint; acct bigint; uid uuid; nm text; due int; fee_exp int; pay_id bigint; r record;
        left_amt int := greatest(coalesce(p_amount, 0), 0); pay int; fee_part int; short boolean; why text;
        reasons text[] := '{}'; ok int := 0; back int := 0; first_ok bigint;
begin
  pid := coalesce(p_provider, (select min(provider_id) from public.bookings where id = any(ids)));
  acct := coalesce(p_account, (select id from public.mp_accounts where provider_id = pid and status = 'active'));
  -- lo que se debía: seña + comisión de los turnos de ESTE prestador que vinieron en el pago
  select sum(deposit + client_fee - paid_wallet), sum(client_fee), min(client_id::text)::uuid, min(client_name)
    into due, fee_exp, uid, nm
    from public.bookings where id = any(ids) and provider_id = pid and source = 'app';
  due := coalesce(due, 0); fee_exp := coalesce(fee_exp, 0);
  if exists (select 1 from unnest(ids) x where not exists (select 1 from public.bookings b where b.id = x and b.provider_id = pid and b.source = 'app')) then
    reasons := array_append(reasons, 'other_provider');      -- turnos de otro prestador o que no existen: no se tocan
  end if;
  -- comisión: la que informa Mercado Pago tiene que ser la calculada por la base
  if fee_exp > 0 and p_fee_mp is null then reasons := array_append(reasons, 'fee_missing');
  elsif p_fee_mp is not null and p_fee_mp <> fee_exp then reasons := array_append(reasons, 'fee_mismatch'); end if;
  short := left_amt < due;                       -- D16: llegó menos → no se confirma nada y se devuelve todo
  if left_amt > due and due > 0 then reasons := array_append(reasons, 'amount_over'); end if;   -- D16: llegó más → se confirma y la diferencia se revisa

  insert into public.payments (mp_payment_id, provider_id, mp_account_id, collector_id, client_id, booking_ids, amount, fee_expected, fee_mp, mp_status_detail)
  values (p_payment_id, pid, acct, left(p_collector, 40), uid, ids, left_amt, fee_exp, p_fee_mp, left(p_status_detail, 60))
  returning id into pay_id;
  perform public.payment_log(pay_id, p_raw);

  for r in select * from public.bookings where id = any(ids) and provider_id = pid and source = 'app' order by starts_at for update loop
    pay := least(left_amt, r.deposit + r.client_fee - r.paid_wallet); left_amt := left_amt - pay;
    fee_part := least(pay, r.client_fee);
    why := null;
    if short then
      why := 'amount_short';
    elsif r.status not in ('hold', 'expired') or r.payment_id is not null then
      why := 'booking_unavailable';             -- cancelado (por el prestador, un bloqueo, una baja) o ya pagado por otro pago
    elsif r.starts_at <= now() then
      why := 'booking_past';                    -- D29: el pago llegó cuando el turno ya había empezado: se devuelve
    else
      begin
        update public.bookings set status = 'confirmed', hold_expires_at = null, payment_id = pay_id,
               paid_mp = pay - fee_part, app_fee = fee_part
         where id = r.id;
        ok := ok + 1; first_ok := coalesce(first_ok, r.id);
      exception when exclusion_violation then
        why := 'slot_taken';                     -- el hold venció y otro tomó el horario
      end;
    end if;
    insert into public.payment_bookings (payment_id, booking_id, amount, fee, result, reason)
    values (pay_id, r.id, pay, fee_part, case when why is null then 'confirmed' else 'refund' end, why);
    if why is not null and pay > 0 then
      if r.status in ('hold', 'expired') and r.payment_id is null then
        -- lo canceló el sistema, no el prestador: 'expired' con lo cobrado (el cliente ve que se le devuelve y por qué)
        update public.bookings set status = 'expired', hold_expires_at = null, payment_id = pay_id,
               paid_mp = pay - fee_part, app_fee = fee_part
         where id = r.id;
      end if;
      perform public.refund_request(r.id, pay_id, pay, why);
      back := back + 1;
    end if;
  end loop;
  -- nada de este prestador en el pago: se devuelve todo lo cobrado (sin turno)
  if not exists (select 1 from public.payment_bookings where payment_id = pay_id) and left_amt > 0 then
    perform public.refund_request(null, pay_id, left_amt, 'unknown_booking');
    left_amt := 0;
  end if;

  update public.payments set
    outcome = case when cardinality(reasons) > 0 then 'review' when ok > 0 and back = 0 then 'confirmed' when ok > 0 then 'partial' else 'refund' end,
    review_reasons = reasons, updated_at = now()
   where id = pay_id;
  if ok > 0 then
    if uid is not null then perform public.link_client(pid, uid, nm); end if;
    perform public.notify_booking(first_ok, 'conf');
  end if;
  return jsonb_build_object('status', 'processed', 'payment', pay_id, 'confirmed', ok, 'refunded', back, 'review', reasons, 'extra', left_amt);
end $$;


create or replace function public.refunds_late_notice() returns trigger
language plpgsql security definer set search_path = public as $$
declare total int; who text; why text; mp_id text;
begin
  if new.payment_id is null or new.reason not in ('slot_taken','booking_unavailable','amount_short','unknown_booking','booking_past') then
    return new;
  end if;
  select coalesce(sum(amount), 0) into total from public.refunds
   where payment_id = new.payment_id and reason in ('slot_taken','booking_unavailable','amount_short','unknown_booking','booking_past') and status <> 'cancelled';
  select coalesce((select b.client_name from public.bookings b where b.id = new.booking_id),
                  (select min(b.client_name) from public.bookings b where b.id = any(pm.booking_ids))), pm.mp_payment_id
    into who, mp_id from public.payments pm where pm.id = new.payment_id;
  why := case new.reason
           when 'slot_taken' then 'llegó cuando el horario ya no estaba libre'
           when 'booking_unavailable' then 'llegó cuando el turno ya no estaba disponible (cancelado o pagado por otro pago)'
           when 'amount_short' then 'llegó con un monto menor al de la reserva'
           when 'booking_past' then 'llegó después de la hora del turno'
           else 'no corresponde a ningún turno tuyo' end;
  insert into public.provider_notices (provider_id, kind, ref, body)
  values (new.provider_id, 'mp_refunded', left('tarde-' || coalesce(mp_id, new.payment_id::text), 40),
          'El pago ' || coalesce('de ' || nullif(who, ''), 'n° ' || mp_id) || ' ' || why || ': se le devuelve ' ||
          public.money_txt(total) || ' desde tu cuenta de Mercado Pago. No tenés que hacer nada.')
  on conflict (provider_id, kind, ref) do update set body = excluded.body;
  return new;
end $$;

create or replace function public.refunds_expired_notice() returns trigger
language plpgsql security definer set search_path = public as $$
declare b record; why text;
begin
  why := case new.reason when 'slot_taken' then 'el horario ya no estaba libre cuando se acreditó tu pago'
                         when 'booking_unavailable' then 'el turno ya no estaba disponible cuando se acreditó tu pago'
                         when 'amount_short' then 'el pago no alcanzó para el turno'
                         when 'booking_past' then 'tu pago se acreditó después de la hora del turno' end;
  if why is null or new.booking_id is null then return null; end if;
  select bk.id, bk.provider_id, bk.client_id, bk.status, p.id as pid, p.name, p.slug into b
    from public.bookings bk join public.providers p on p.id = bk.provider_id where bk.id = new.booking_id;
  if b.id is null or b.client_id is null or b.status <> 'expired' then return null; end if;
  insert into public.client_messages (provider_id, user_id, body, kind, ref)
  values (b.provider_id, b.client_id,
          left('No pudimos confirmar tu turno del ' || public.booking_when(b.id) || ' en ' || b.name || ': ' || why ||
               '. Te devolvemos ' || public.money_txt(new.amount) || '. Si querés, reservá de nuevo: ' || public.provider_link(b.pid, b.slug), 600),
          'cancel', b.id::text)
  on conflict do nothing;
  return null;
end $$;

-- ===================== 20261101120000_cobro_d30.sql =====================
-- =====================================================================
-- TuTiempo · V1 · D30: comisión de TuTiempo sobre la SEÑA y costo de Mercado Pago según el plazo de acreditación
--   - Comisión de TuTiempo: % de la seña (app_settings.deposit_commission_pct, editable desde el admin, 7 por defecto).
--     La de antes (commission_pct, % del precio) queda solo para las cuentas de los turnos viejos (booking_fee).
--   - Mercado Pago: un % por plazo (al instante, 10, 18 y 35 días), editable desde el admin, todos en 0 hasta la
--     aprobación legal. El prestador elige su plazo (provider_settings.payout_term, "al instante" por defecto).
--   - Total que paga el cliente: (seña + comisión) / (1 − % MP), redondeado para arriba, en pesos enteros
--     (charge_parts, la misma cuenta que src/lib/cobro.js). El prestador recibe la seña completa y TuTiempo su comisión.
--   - Cada turno guarda lo que se sumó por Mercado Pago (mp_fee, mp_fee_pct) y, al pagarse, lo cobrado por eso
--     (paid_mp_fee): las devoluciones devuelven todo lo que pagó el cliente, como hasta ahora (devoluciones sin cambios).
--   - Después de cada pago se compara la comisión que informa Mercado Pago (fee_details, mercadopago_fee) con la
--     esperada (% del plazo sobre el total), con $2 de margen. Si no coincide, el turno igual se confirma, el pago queda
--     en "Para revisar" (mp_cost_mismatch) y el prestador recibe un aviso con los dos números.
--   - Los turnos ya reservados no cambian (mp_fee = 0). Los prestadores arrancan con "al instante".
-- No borra datos.
-- =====================================================================
set search_path = public, extensions;

-- ---------- Configuración (solo el admin la cambia, con admin_set_fees) ----------
alter table public.app_settings add column if not exists deposit_commission_pct numeric(4,2) not null default 7
  check (deposit_commission_pct between 0 and 30);
alter table public.app_settings add column if not exists mp_pct_instant numeric(4,2) not null default 0 check (mp_pct_instant between 0 and 15);
alter table public.app_settings add column if not exists mp_pct_d10 numeric(4,2) not null default 0 check (mp_pct_d10 between 0 and 15);
alter table public.app_settings add column if not exists mp_pct_d18 numeric(4,2) not null default 0 check (mp_pct_d18 between 0 and 15);
alter table public.app_settings add column if not exists mp_pct_d35 numeric(4,2) not null default 0 check (mp_pct_d35 between 0 and 15);

-- ---------- Plazo de acreditación del prestador (el mismo que eligió en su cuenta de Mercado Pago) ----------
alter table public.provider_settings add column if not exists payout_term text not null default 'instant'
  check (payout_term in ('instant','d10','d18','d35'));

-- ---------- Turnos y pagos ----------
alter table public.bookings add column if not exists mp_fee integer not null default 0 check (mp_fee >= 0);                  -- lo que se suma por MP
alter table public.bookings add column if not exists mp_fee_pct numeric(4,2) not null default 0 check (mp_fee_pct between 0 and 15);
alter table public.bookings add column if not exists paid_mp_fee integer not null default 0 check (paid_mp_fee >= 0);        -- lo cobrado por eso
alter table public.payments add column if not exists mp_cost integer check (mp_cost >= 0);                    -- mercadopago_fee informado
alter table public.payments add column if not exists mp_cost_expected integer check (mp_cost_expected >= 0);  -- % del plazo sobre el total

-- aviso al prestador si Mercado Pago le cobró otro % que el de su plazo
alter table public.provider_notices drop constraint if exists provider_notices_kind_check;
alter table public.provider_notices add constraint provider_notices_kind_check
  check (kind in ('mp_refunded','mp_charged_back','mp_in_mediation','mp_reconnect','mp_cost')) not valid;  -- la migración más nueva la vuelve a crear validada (TODO_EN_UNO.sql se puede volver a correr)

-- ---------- Cuentas ----------
-- comisión de TuTiempo en % de la seña (7 = 7%)
create or replace function public.deposit_commission() returns numeric
language sql stable security definer set search_path = public as $$
  select coalesce((select deposit_commission_pct from public.app_settings where id), 7)::numeric
$$;
-- % de Mercado Pago de un plazo (0 si no hay)
create or replace function public.mp_term_pct(p_term text) returns numeric
language sql stable security definer set search_path = public as $$
  select coalesce((select case p_term when 'd10' then mp_pct_d10 when 'd18' then mp_pct_d18 when 'd35' then mp_pct_d35 else mp_pct_instant end
                   from public.app_settings where id), 0)::numeric
$$;
-- {comisión, costo de MP, total} de una seña, con números enteros (la misma cuenta que chargeFor en src/lib/cobro.js):
--   comisión = seña × % TuTiempo, al peso más cercano; total = ⌈(seña + comisión) / (1 − % MP)⌉; costo MP = total − seña − comisión
create or replace function public.charge_parts(p_deposit int, p_cpct numeric, p_mpct numeric) returns int[]
language plpgsql immutable set search_path = public as $$
declare dep bigint := greatest(coalesce(p_deposit, 0), 0); c100 bigint := round(coalesce(p_cpct, 0) * 100);
        m100 bigint := round(coalesce(p_mpct, 0) * 100); fee bigint; total bigint; d bigint;
begin
  if dep = 0 then return array[0, 0, 0]; end if;
  if c100 < 0 or c100 > 3000 or m100 < 0 or m100 > 1500 then raise exception 'bad_pct'; end if;
  fee := (dep * c100 + 5000) / 10000;
  d := 10000 - m100;
  total := ((dep + fee) * 10000 + d - 1) / d;
  return array[fee::int, (total - dep - fee)::int, total::int];
end $$;
-- porcentaje para los textos ("7,61", "5")
create or replace function public.pct_txt(n numeric) returns text language sql immutable as $$
  select replace(rtrim(rtrim(to_char(round(coalesce(n, 0), 2), 'FM9990.00'), '0'), '.'), '.', ',')
$$;

-- el admin cambia la comisión de TuTiempo (% de la seña) y los % de Mercado Pago por plazo; vale para las reservas nuevas
create or replace function public.admin_set_fees(p_commission numeric, p_instant numeric, p_d10 numeric, p_d18 numeric, p_d35 numeric)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare r record;
begin
  if not public.is_admin() then raise exception 'forbidden'; end if;
  if p_commission is null or p_commission < 0 or p_commission > 30 then raise exception 'bad_commission'; end if;
  if p_instant is null or p_d10 is null or p_d18 is null or p_d35 is null
     or least(p_instant, p_d10, p_d18, p_d35) < 0 or greatest(p_instant, p_d10, p_d18, p_d35) > 15 then raise exception 'bad_mp_pct'; end if;
  update public.app_settings set deposit_commission_pct = round(p_commission, 2), mp_pct_instant = round(p_instant, 2),
         mp_pct_d10 = round(p_d10, 2), mp_pct_d18 = round(p_d18, 2), mp_pct_d35 = round(p_d35, 2), updated_at = now()
   where id returning * into r;
  return jsonb_build_object('commission', r.deposit_commission_pct, 'instant', r.mp_pct_instant, 'd10', r.mp_pct_d10,
                            'd18', r.mp_pct_d18, 'd35', r.mp_pct_d35);
end $$;

-- ---------- Reservar: seña, comisión de TuTiempo sobre la seña y costo de Mercado Pago del plazo ----------
create or replace function public.book_slot(p_service bigint, p_start timestamptz, p_repeat_weeks int default 0,
                                            p_extra int default 0, p_pay text default 'mp',
                                            p_addons bigint[] default '{}', p_intake jsonb default '{}')
returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  uid uuid := auth.uid(); s record; p record; st record; tz text; nm text;
  i int; t timestamptz; lt timestamp; disc smallint; v_price int; dep int; v_fee int; v_mp int; v_full boolean;
  v_cpct numeric := public.deposit_commission(); v_mpct numeric; parts int[];
  ids bigint[] := '{}'; deps int[] := '{}'; total int := 0; bal int; w int := 0; left_w int; pay int;
  sid uuid := case when coalesce(p_extra,0) > 0 then gen_random_uuid() end; bid bigint; skipped int := 0;
  ad_ids bigint[] := array(select distinct x from unnest(coalesce(p_addons,'{}')) x where x is not null);
  ad_price int := 0; ad_min int := 0; ad_json jsonb := '[]'; ad_n int := 0; dur int; v_intake jsonb := '{}';
  v_cash boolean := coalesce(p_pay,'mp') = 'cash'; v_reward boolean := coalesce(p_pay,'mp') = 'reward'; v_have int;
begin
  if uid is null then raise exception 'login_required' using errcode = '28000'; end if;
  if coalesce(p_pay,'mp') not in ('mp','cash','reward') then raise exception 'bad_pay'; end if;
  if coalesce(p_repeat_weeks,0) not in (0,1,2,3,4,6) or coalesce(p_extra,0) not between 0 and 3
     or (coalesce(p_extra,0) > 0 and coalesce(p_repeat_weeks,0) = 0) then raise exception 'bad_repeat'; end if;
  if cardinality(ad_ids) > 10 then raise exception 'bad_addon'; end if;
  select * into s from public.services where id = p_service and active;
  if s is null then raise exception 'service_not_found'; end if;
  select * into p from public.providers where id = s.provider_id and status = 'active';
  if p is null then raise exception 'provider_not_available'; end if;
  select * into st from public.provider_settings where provider_id = p.id;
  if st is null or not st.online then raise exception 'online_booking_off'; end if;
  -- anti-abuso: nadie puede "acaparar" horarios con reservas sin pagar
  if (select count(*) from public.bookings where client_id = uid and status = 'hold' and hold_expires_at > now()) >= 5 then
    raise exception 'too_many_holds';
  end if;
  if (select count(*) from public.bookings where client_id = uid and source = 'app' and status in ('hold','expired') and created_at > now() - interval '24 hours') >= 20 then
    raise exception 'too_many_attempts';
  end if;
  -- adicionales: solo los de ESTE servicio; precio y minutos salen de la base
  if cardinality(ad_ids) > 0 then
    select count(*), coalesce(sum(price),0), coalesce(sum(duration_min),0),
           coalesce(jsonb_agg(jsonb_build_object('id', id, 'name', name, 'price', price, 'min', duration_min) order by sort, id), '[]')
      into ad_n, ad_price, ad_min, ad_json
      from public.service_addons where id = any(ad_ids) and service_id = s.id and active;
    if ad_n <> cardinality(ad_ids) then raise exception 'bad_addon'; end if;
  end if;
  dur := s.duration_min + ad_min;
  if dur > 480 then raise exception 'bad_addon'; end if;
  -- preguntas previas: solo texto corto, claves simples, máximo 12
  if jsonb_typeof(coalesce(p_intake,'{}')) = 'object' then
    select coalesce(jsonb_object_agg(k, v), '{}') into v_intake from (
      select key as k, left(regexp_replace(value #>> '{}', '[[:cntrl:]]', ' ', 'g'), 200) as v
      from jsonb_each(p_intake)
      where key ~ '^[a-z_]{1,20}$' and jsonb_typeof(value) in ('string','number','boolean')
      limit 12) x;
  end if;
  tz := public.provider_tz(p.id);
  -- D30: % de Mercado Pago del plazo de acreditación que eligió el prestador (0 hasta que el admin lo cargue)
  v_mpct := public.mp_term_pct(st.payout_term);
  select coalesce(nullif(full_name,''),'Cliente') into nm from public.profiles where id = uid;
  perform public.expire_holds(p.id);
  v_full := false;   -- el que faltó perdió su seña: no se le cobra el total en las próximas reservas
  -- premio de la tarjeta de sellos: ese mismo servicio gratis, con SU tarjeta llena, sin repetir
  if v_reward then
    if coalesce(p_extra,0) > 0 or cardinality(ad_ids) > 0 then raise exception 'bad_repeat'; end if;
    if not st.stamps_on or s.stamp_goal is null then raise exception 'reward_not_available'; end if;
    select stamps into v_have from public.loyalty_cards where provider_id = p.id and user_id = uid and service_id = s.id for update;
    if coalesce(v_have,0) < s.stamp_goal then raise exception 'not_enough_stamps'; end if;
  end if;
  -- la seña se paga SIEMPRE con Mercado Pago; 'cash' = el resto en efectivo en el local (si el prestador lo acepta y el cliente no tiene faltas)
  if v_cash then
    if not st.cash_ok or v_full then raise exception 'cash_not_allowed'; end if;
  end if;

  for i in 0 .. coalesce(p_extra,0) loop
    t := p_start + make_interval(days => 7 * coalesce(p_repeat_weeks,0) * i);
    lt := t at time zone tz;
    if not public.slot_fits(p.id, lt, dur)
       or (i = 0 and (t < now() + make_interval(mins => st.notice_min)
                      or lt::date > (now() at time zone tz)::date + st.ahead_days - 1))
       -- D15: una serie puede pasar los 31 días del turnero, pero ningún turno a más de 90 días desde hoy
       or (i > 0 and lt::date > (now() at time zone tz)::date + 90) then
      if i = 0 then raise exception 'slot_not_available'; end if;
      skipped := skipped + 1; continue;
    end if;
    disc := public.happy_disc(p.id, lt);
    v_price := case when v_reward then 0 else round((s.price + ad_price) * (100 - disc) / 100.0) end;
    dep := case when v_reward then 0 when st.pay_mode = 'full' or v_full then v_price else round(v_price * st.deposit_pct / 100.0) end;
    -- D30: comisión de TuTiempo = % de la SEÑA y costo de Mercado Pago del plazo del prestador, los dos aparte de la seña:
    -- total = (seña + comisión) / (1 − % MP), redondeado para arriba. El prestador recibe la seña completa.
    parts := public.charge_parts(dep, v_cpct, v_mpct);
    v_fee := parts[1]; v_mp := parts[2];
    begin
      insert into public.bookings (provider_id, service_id, client_id, client_name, service_name, source, status,
                                   starts_at, ends_at, buffer_min, price, discount_pct, deposit, client_fee, mp_fee, mp_fee_pct, series_id, hold_expires_at, addons, intake, pay_method)
      values (p.id, s.id, uid, nm, s.name, 'app', 'hold', t, t + make_interval(mins => dur), st.buffer_min,
              v_price, disc, dep, v_fee, v_mp, case when v_mp > 0 then v_mpct else 0 end, sid, now() + interval '10 minutes', ad_json, v_intake, case when v_cash then 'cash' when v_reward then 'reward' else 'mp' end)
      returning id into bid;
    exception when exclusion_violation then
      if i = 0 then raise exception 'slot_taken'; end if;
      skipped := skipped + 1; continue;
    end;
    ids := ids || bid; deps := deps || dep; total := total + dep + v_fee + v_mp;
  end loop;

  -- Bloque 1 (H23): si hay que pagar con Mercado Pago, el prestador tiene que poder cobrar hoy
  if total - w > 0 and not public.provider_can_charge(p.id) then raise exception 'provider_mp_not_connected'; end if;
  -- sin saldo TuTiempo: se paga con Mercado Pago o en efectivo en el local
  if v_reward then perform public.stamp_add(p.id, uid, s.id, -s.stamp_goal, 'redeem', ids[1]); end if;
  if total - w = 0 then
    update public.bookings set status = 'confirmed', hold_expires_at = null where id = any(ids);
    perform public.link_client(p.id, uid, nm);
    perform public.notify_booking(ids[1], 'conf');
    return jsonb_build_object('status','confirmed','booking_ids', to_jsonb(ids), 'amount_due', 0, 'pay', case when v_cash then 'cash' when v_reward then 'reward' else 'mp' end,
                              'wallet_used', w, 'skipped', skipped, 'series_id', sid, 'price', v_price, 'duration', dur);
  end if;
  return jsonb_build_object('status','pending_payment','booking_ids', to_jsonb(ids), 'amount_due', total - w,
                            'wallet_used', w, 'skipped', skipped, 'series_id', sid, 'price', v_price, 'duration', dur,
                            'hold_expires_at', now() + interval '10 minutes');
end $$;

-- ---------- Confirmar un pago: se debe también el costo de Mercado Pago; control de la comisión que informa ----------
create or replace function public.confirm_payment_core(p_booking_ids bigint[], p_payment_id text, p_amount int,
                                                       p_provider bigint, p_account bigint, p_fee_mp int, p_collector text,
                                                       p_raw jsonb, p_status_detail text)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare ids bigint[] := array(select distinct x from unnest(coalesce(p_booking_ids, '{}')) x where x is not null);
        pid bigint; acct bigint; uid uuid; nm text; due int; fee_exp int; pay_id bigint; r record;
        left_amt int := greatest(coalesce(p_amount, 0), 0); pay int; fee_part int; mpf_part int; short boolean; why text;
        mp_pct numeric; cost_exp int; cost_mp int; mp_id text;
        reasons text[] := '{}'; ok int := 0; back int := 0; first_ok bigint;
begin
  pid := coalesce(p_provider, (select min(provider_id) from public.bookings where id = any(ids)));
  acct := coalesce(p_account, (select id from public.mp_accounts where provider_id = pid and status = 'active'));
  -- lo que se debía: seña + comisión + costo de Mercado Pago (D30) de los turnos de ESTE prestador que vinieron en el pago
  select sum(deposit + client_fee + mp_fee - paid_wallet), sum(client_fee), min(client_id::text)::uuid, min(client_name), max(mp_fee_pct)
    into due, fee_exp, uid, nm, mp_pct
    from public.bookings where id = any(ids) and provider_id = pid and source = 'app';
  due := coalesce(due, 0); fee_exp := coalesce(fee_exp, 0);
  -- D30: la comisión de Mercado Pago esperada (% del plazo sobre el total) y la que informa (fee_details, mercadopago_fee).
  -- Solo se compara si al cliente se le sumó un costo de Mercado Pago (% del plazo > 0).
  if coalesce(mp_pct, 0) > 0 then cost_exp := round(due * mp_pct / 100); end if;
  select round(sum((f->>'amount')::numeric))::int into cost_mp
    from jsonb_array_elements(case when jsonb_typeof(p_raw->'fee_details') = 'array' then p_raw->'fee_details' else '[]'::jsonb end) f
   where f->>'type' = 'mercadopago_fee' and (f->>'amount') ~ '^[0-9]+(\.[0-9]+)?$';
  if cost_exp is not null and cost_mp is not null and abs(cost_mp - cost_exp) > 2 then
    reasons := array_append(reasons, 'mp_cost_mismatch');
  end if;
  if exists (select 1 from unnest(ids) x where not exists (select 1 from public.bookings b where b.id = x and b.provider_id = pid and b.source = 'app')) then
    reasons := array_append(reasons, 'other_provider');      -- turnos de otro prestador o que no existen: no se tocan
  end if;
  -- comisión: la que informa Mercado Pago tiene que ser la calculada por la base
  if fee_exp > 0 and p_fee_mp is null then reasons := array_append(reasons, 'fee_missing');
  elsif p_fee_mp is not null and p_fee_mp <> fee_exp then reasons := array_append(reasons, 'fee_mismatch'); end if;
  short := left_amt < due;                       -- D16: llegó menos → no se confirma nada y se devuelve todo
  if left_amt > due and due > 0 then reasons := array_append(reasons, 'amount_over'); end if;   -- D16: llegó más → se confirma y la diferencia se revisa

  insert into public.payments (mp_payment_id, provider_id, mp_account_id, collector_id, client_id, booking_ids, amount, fee_expected, fee_mp,
                               mp_status_detail, mp_cost, mp_cost_expected)
  values (p_payment_id, pid, acct, left(p_collector, 40), uid, ids, left_amt, fee_exp, p_fee_mp, left(p_status_detail, 60), cost_mp, cost_exp)
  returning id into pay_id;
  perform public.payment_log(pay_id, p_raw);

  for r in select * from public.bookings where id = any(ids) and provider_id = pid and source = 'app' order by starts_at for update loop
    pay := least(left_amt, r.deposit + r.client_fee + r.mp_fee - r.paid_wallet); left_amt := left_amt - pay;
    fee_part := least(pay, r.client_fee);
    mpf_part := least(pay - fee_part, r.mp_fee);   -- D30: lo que se sumó por Mercado Pago (no es del prestador ni de TuTiempo)
    why := null;
    if short then
      why := 'amount_short';
    elsif r.status not in ('hold', 'expired') or r.payment_id is not null then
      why := 'booking_unavailable';             -- cancelado (por el prestador, un bloqueo, una baja) o ya pagado por otro pago
    elsif r.starts_at <= now() then
      why := 'booking_past';                    -- D29: el pago llegó cuando el turno ya había empezado: se devuelve
    else
      begin
        update public.bookings set status = 'confirmed', hold_expires_at = null, payment_id = pay_id,
               paid_mp = pay - fee_part - mpf_part, app_fee = fee_part, paid_mp_fee = mpf_part
         where id = r.id;
        ok := ok + 1; first_ok := coalesce(first_ok, r.id);
      exception when exclusion_violation then
        why := 'slot_taken';                     -- el hold venció y otro tomó el horario
      end;
    end if;
    insert into public.payment_bookings (payment_id, booking_id, amount, fee, result, reason)
    values (pay_id, r.id, pay, fee_part, case when why is null then 'confirmed' else 'refund' end, why);
    if why is not null and pay > 0 then
      if r.status in ('hold', 'expired') and r.payment_id is null then
        -- lo canceló el sistema, no el prestador: 'expired' con lo cobrado (el cliente ve que se le devuelve y por qué)
        update public.bookings set status = 'expired', hold_expires_at = null, payment_id = pay_id,
               paid_mp = pay - fee_part - mpf_part, app_fee = fee_part, paid_mp_fee = mpf_part
         where id = r.id;
      end if;
      perform public.refund_request(r.id, pay_id, pay, why);
      back := back + 1;
    end if;
  end loop;
  -- nada de este prestador en el pago: se devuelve todo lo cobrado (sin turno)
  if not exists (select 1 from public.payment_bookings where payment_id = pay_id) and left_amt > 0 then
    perform public.refund_request(null, pay_id, left_amt, 'unknown_booking');
    left_amt := 0;
  end if;

  update public.payments set
    outcome = case when cardinality(reasons) > 0 then 'review' when ok > 0 and back = 0 then 'confirmed' when ok > 0 then 'partial' else 'refund' end,
    review_reasons = reasons, updated_at = now()
   where id = pay_id;
  -- D30: el prestador se entera si Mercado Pago le cobró otro % que el del plazo de su perfil (con los dos números)
  if 'mp_cost_mismatch' = any(reasons) and pid is not null then
    select mp_payment_id into mp_id from public.payments where id = pay_id;
    insert into public.provider_notices (provider_id, kind, ref, body)
    values (pid, 'mp_cost', left('costo-' || mp_id, 40),
            'Mercado Pago te cobró ' || public.pct_txt(cost_mp * 100.0 / nullif(due, 0)) || '% (' || public.money_txt(cost_mp) ||
            ') en vez de ' || public.pct_txt(mp_pct) || '% (' || public.money_txt(cost_exp) || ') en el pago n° ' || mp_id ||
            ': revisá que el plazo de acreditación de tu perfil (Cobros) sea el mismo que el de tu cuenta de Mercado Pago.')
    on conflict (provider_id, kind, ref) do update set body = excluded.body;
  end if;
  if ok > 0 then
    if uid is not null then perform public.link_client(pid, uid, nm); end if;
    perform public.notify_booking(first_ok, 'conf');
  end if;
  return jsonb_build_object('status', 'processed', 'payment', pay_id, 'confirmed', ok, 'refunded', back, 'review', reasons, 'extra', left_amt);
end $$;



-- ---------- Cancela el prestador: se devuelve todo lo que pagó el cliente (también lo de Mercado Pago) ----------
create or replace function public.cancel_by_provider(p_booking bigint) returns jsonb
language plpgsql security definer set search_path = public as $$
declare b record; bal int; rev int; waiting int; back int; pay_id bigint; tries int := 0;
begin
  loop
    select payment_id into pay_id from public.bookings where id = p_booking;
    if pay_id is not null then perform 1 from public.payments where id = pay_id for update; end if;
    select * into b from public.bookings where id = p_booking for update;
    exit when b is null or b.payment_id is not distinct from pay_id;
    -- se pagó entre la lectura y el bloqueo: otra vuelta, ahora con ese pago (el turno sigue bloqueado)
    tries := tries + 1;
    if tries >= 3 then raise exception 'busy_retry' using errcode = 'serialization_failure'; end if;
  end loop;
  if b is null or not public.owns_provider(b.provider_id) then raise exception 'not_found'; end if;
  if b.status not in ('confirmed','hold') or b.source = 'block' then raise exception 'cannot_cancel'; end if;
  back := b.paid_mp + least(b.client_fee, b.app_fee) + b.paid_mp_fee;   -- D30: también lo que se sumó por Mercado Pago
  update public.bookings set status = 'cancelled_provider', hold_expires_at = null where id = b.id;
  perform public.refund_request(b.id, b.payment_id, back, 'provider_cancelled');
  perform public.stamp_refund(b.id);
  if b.status = 'confirmed' then perform public.notify_booking(b.id, 'cancel'); end if;
  if b.client_id is not null then
    if b.paid_wallet > 0 then
      insert into public.wallet_movements (user_id, kind, amount, booking_id, note) values (b.client_id, 'refund', b.paid_wallet, b.id, 'Devolución: el prestador canceló');
    end if;
    if b.cashback > 0 then
      select balance into bal from public.wallets where user_id = b.client_id for update;
      rev := least(coalesce(bal,0), b.cashback);
      if rev > 0 then
        insert into public.wallet_movements (user_id, kind, amount, booking_id, note) values (b.client_id, 'reversal', -rev, b.id, 'Se descuenta el cashback del turno cancelado');
      end if;
    end if;
  end if;
  select count(*) into waiting from public.waitlist
   where provider_id = b.provider_id and day = (b.starts_at at time zone public.provider_tz(b.provider_id))::date;
  return jsonb_build_object('status','cancelled','refund_mp', back, 'refund_wallet', b.paid_wallet, 'waitlist', waiting);
end $$;

-- ---------- Aviso al cliente: el monto que se le devuelve incluye lo de Mercado Pago ----------
create or replace function public.notify_booking(bid bigint, k text) returns void
language plpgsql security definer set search_path = public as $$
declare b record; t record; p record; lt timestamp; body text;
        dias text[] := array['domingo','lunes','martes','miércoles','jueves','viernes','sábado'];
begin
  if bid is null then return; end if;
  select * into b from public.bookings where id = bid;
  if b is null or b.client_id is null or b.source <> 'app' then return; end if;
  if k = 'cancel' then
    if b.settle_by_provider then
      select true as enabled, '{barberia} tuvo que cancelar tu turno del {dia} a las {hora}. {barberia} se va a comunicar con vos para devolverte la seña ($' ||
             replace(to_char(b.paid_mp + b.paid_wallet, 'FM999,999,999'), ',', '.') || ') o pasarte el turno a otro día.' as body into t;
    else
      select true as enabled, '{barberia} tuvo que cancelar tu turno del {dia} a las {hora}.' ||
             case when b.paid_mp > 0 then ' Te devolvemos todo lo que pagaste ($' || replace(to_char(b.paid_mp + least(b.client_fee, b.app_fee) + b.paid_mp_fee, 'FM999,999,999'), ',', '.') || ').' else '' end ||
             ' Reprogramalo cuando quieras desde Mis turnos: {link}' as body into t;
    end if;
  else
    select enabled, mt.body into t from public.message_templates mt where provider_id = b.provider_id and key = k;
    if t is null or not t.enabled then return; end if;
  end if;
  select id, name, address, slug into p from public.providers where id = b.provider_id;
  lt := b.starts_at at time zone public.provider_tz(b.provider_id);
  body := replace(replace(replace(replace(replace(replace(t.body,
            '{nombre}', split_part(coalesce(b.client_name, ''), ' ', 1)), '{barberia}', p.name),
            '{dia}', dias[extract(dow from lt)::int + 1] || ' ' || extract(day from lt)::int || '/' || extract(month from lt)::int),
            '{hora}', to_char(lt, 'HH24:MI')), '{direccion}', coalesce(p.address, '')), '{link}', public.provider_link(p.id, p.slug));
  if k = 'rev' and exists (select 1 from public.loyalty_events where booking_id = bid and kind = 'earn') then
    body := body || ' 🎟️ Sumaste 1 sello en tu tarjeta de ' || coalesce(b.service_name, 'este servicio') || '.';
  end if;
  insert into public.client_messages (provider_id, user_id, body, kind, ref)
  values (b.provider_id, b.client_id, left(body, 600), k, bid::text) on conflict do nothing;
end $$;

-- ---------- Mis turnos: lo que se sumó y se pagó por Mercado Pago ----------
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
           case when rf.amount is null then null when rf.open then 'pending' else 'done' end as refund_status
    from public.bookings b join public.providers p on p.id = b.provider_id join public.cities c on c.id = p.city_id
    left join public.services sv on sv.id = b.service_id
    left join lateral (select sum(r.amount)::int as amount, max(r.done_at) as done_at, min(r.reason) as reason,
                              bool_or(r.status in ('pending','failed')) as open
                       from public.refunds r where r.booking_id = b.id and r.status <> 'cancelled' having count(*) > 0) rf on true
    where b.client_id = auth.uid() and b.source = 'app'
    order by b.starts_at desc limit 200) x
$$;


-- ---------- Para revisar: la comisión de Mercado Pago esperada y la informada ----------
create or replace function public.admin_review() returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'forbidden'; end if;
  return jsonb_build_object(
    'refunds', (select coalesce(jsonb_agg(x order by x.failed desc, x.created_at), '[]') from (
      select r.id, r.amount, r.reason, r.status, r.attempts, r.last_error, r.last_attempt_at, r.next_attempt_at, r.created_at,
             r.mp_payment_id, (r.status = 'failed') as failed, p.name as provider_name, b.client_name, b.starts_at
      from public.refunds r left join public.providers p on p.id = r.provider_id left join public.bookings b on b.id = r.booking_id
      where r.status = 'failed' or (r.status = 'pending' and r.attempts > 0)
      order by r.created_at limit 200) x),
    'payments', (select coalesce(jsonb_agg(x order by x.created_at), '[]') from (
      select pm.id, pm.mp_payment_id, pm.amount, pm.fee_expected, pm.fee_mp, pm.mp_status, pm.review_reasons, pm.created_at,
             pm.mp_cost, pm.mp_cost_expected,
             pm.collector_id, (pm.mp_account_id is not null) as refundable_from_app, public.payment_reprocessable(pm.id) as reprocessable,
             -- lo que falta devolver: lo cobrado que no respalda un turno que sigue en pie, menos lo ya devuelto o pedido
             greatest(pm.amount
                      - coalesce((select sum(pb.amount) from public.payment_bookings pb join public.bookings b on b.id = pb.booking_id
                                  where pb.payment_id = pm.id and pb.result = 'confirmed'
                                    and b.status in ('confirmed','done','no_show','cancelled_client')), 0)
                      - coalesce((select sum(r.amount) from public.refunds r where r.payment_id = pm.id and r.status <> 'cancelled'), 0), 0) as refundable,
             p.name as provider_name, (select min(b.client_name) from public.bookings b where b.payment_id = pm.id) as client_name
      from public.payments pm left join public.providers p on p.id = pm.provider_id
      where pm.outcome = 'review' and pm.review_resolved_at is null
      order by pm.created_at limit 200) x),
    -- cuentas que hoy no pueden cobrar o devolver por un error de su llave: las que cobran, y las de solo devoluciones
    -- que todavía tienen devoluciones pendientes
    'accounts', (select coalesce(jsonb_agg(x order by x.error_at), '[]') from (
      select a.id, a.mp_user_id, a.status, a.last_error, coalesce(a.last_error_at, a.connected_at) as error_at, p.name as provider_name,
             (select count(*) from public.refunds r where r.mp_account_id = a.id and r.status in ('pending','failed')) as refunds_pending
      from public.mp_accounts a join public.providers p on p.id = a.provider_id
      where a.last_error is not null and a.status <> 'purged'
        and (a.status = 'active' or exists (select 1 from public.refunds r where r.mp_account_id = a.id and r.status in ('pending','failed')))
      order by coalesce(a.last_error_at, a.connected_at) limit 200) x),
    'webhook_events', (select coalesce(jsonb_agg(x order by x.last_at desc), '[]') from (
      select e.id, e.mp_payment_id, e.reason, e.detail, e.hits, e.created_at, e.last_at, p.name as provider_name
      from public.mp_webhook_events e left join public.providers p on p.id = e.provider_id
      where e.last_at > now() - interval '30 days'
      order by e.last_at desc limit 50) x),
    -- avisos rechazados antes de procesar (casi siempre, Mercado Pago mal configurado) y pagos sin aviso, últimos 7 días
    'webhook_alert', (select jsonb_build_object(
        'rejected', coalesce(sum(e.hits) filter (where e.reason in ('bad_signature','stale_signature','no_signature','bad_request','config_error')), 0),
        'rejected_last', max(e.last_at) filter (where e.reason in ('bad_signature','stale_signature','no_signature','bad_request','config_error')),
        'rejected_reason', (select e2.reason from public.mp_webhook_events e2
                             where e2.last_at > now() - interval '7 days'
                               and e2.reason in ('bad_signature','stale_signature','no_signature','bad_request','config_error')
                             order by e2.last_at desc limit 1),
        'recovered', count(*) filter (where e.reason = 'recovered'),
        'recovered_last', max(e.last_at) filter (where e.reason = 'recovered'))
      from public.mp_webhook_events e where e.last_at > now() - interval '7 days'));
end $$;

-- ---------- Permisos ----------
revoke execute on function public.deposit_commission(), public.mp_term_pct(text), public.charge_parts(int, numeric, numeric),
  public.pct_txt(numeric), public.admin_set_fees(numeric, numeric, numeric, numeric, numeric) from public, anon, authenticated;
grant execute on function public.deposit_commission(), public.mp_term_pct(text), public.charge_parts(int, numeric, numeric)
  to anon, authenticated, service_role;
grant execute on function public.admin_set_fees(numeric, numeric, numeric, numeric, numeric) to authenticated;

-- ===================== 20261101180000_turnos_duracion.sql =====================
-- =====================================================================
-- TuTiempo · V3 · Agenda y horarios
--   - D31 (C23): los horarios de un servicio empiezan en la apertura y se suceden cada "duración del servicio". Si un
--     turno ya tomado (o un bloqueo) corta la secuencia, vuelve a arrancar donde termina ese turno. Vale para todos los
--     prestadores (no es una opción) y se calcula contra todos los turnos del día, de cualquier servicio. El "paso" de
--     antes (step_min) deja de usarse para la reserva online. La misma cuenta que slotsFor en src/lib/turnero.js.
--   - C39: sin descanso entre turnos. Todos los prestadores pasan a 0 y los turnos que vienen lo pierden (el horario que
--     ocupaba el descanso queda libre). Los turnos pasados no cambian.
--   - C24: el recordatorio de 24 h ya no dice "¿Venís? Confirmá acá". Los que tienen el texto de fábrica pasan al nuevo;
--     los que lo editaron conservan el suyo.
-- No borra datos.
-- =====================================================================
set search_path = public, extensions;

-- ---------- D31: los comienzos posibles de un servicio de p_dur minutos en un día (hora local del prestador) ----------
-- Recorre cada franja desde la apertura: si [p, p + duración) no se pisa con nada, es un horario y sigue en p + duración;
-- si se pisa, salta al final de lo que lo pisa (el más tardío). p_ignore: un turno que no cuenta (el que se reprograma).
create or replace function public.slot_starts(pid bigint, p_day date, p_dur int, p_ignore bigint default null)
returns setof timestamp
language plpgsql stable security definer set search_path = public as $$
declare tz text := public.provider_tz(pid); h record; p timestamp; e timestamptz;
begin
  if pid is null or p_day is null or coalesce(p_dur, 0) <= 0 then return; end if;
  for h in select opens, closes from public.provider_hours
           where provider_id = pid and dow = extract(dow from p_day)::int order by opens loop
    p := p_day + h.opens;
    while p + make_interval(mins => p_dur) <= p_day + h.closes loop
      select max(b.busy_until) into e from public.bookings b
       where b.provider_id = pid and b.status in ('hold','confirmed','done') and b.id is distinct from p_ignore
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

-- un comienzo es válido si está en la secuencia del día (D31), además de entrar en el horario
create or replace function public.slot_fits(pid bigint, local_start timestamp, dur int) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.slot_starts(pid, local_start::date, dur) s where s = local_start)
$$;

-- primer horario libre en la ventana de reserva (para las tarjetas del listado), con la misma regla
create or replace function public.next_free_slot(pid bigint, dur int default null) returns timestamptz
language plpgsql stable security definer set search_path = public as $$
declare tz text := public.provider_tz(pid); st record; d int; t timestamp; now_l timestamp; dd int; day date;
begin
  select * into st from public.provider_settings where provider_id = pid;
  if st is null or not st.online or not public.provider_can_charge(pid) then return null; end if;
  dd := coalesce(dur, (select min(duration_min) from public.services where provider_id = pid and active));
  if dd is null then return null; end if;
  now_l := (now() at time zone tz) + make_interval(mins => st.notice_min);
  for d in 0 .. st.ahead_days - 1 loop
    day := (now() at time zone tz)::date + d;
    select min(s) into t from public.slot_starts(pid, day, dd) s where s >= now_l;
    if t is not null then return t at time zone tz; end if;
  end loop;
  return null;
end $$;

-- ---------- C39: sin descanso entre turnos ----------
update public.provider_settings set buffer_min = 0 where buffer_min <> 0;
update public.bookings set buffer_min = 0 where buffer_min <> 0 and starts_at > now() and status in ('hold','confirmed');
alter table public.provider_settings drop constraint if exists provider_settings_sin_descanso;
alter table public.provider_settings add constraint provider_settings_sin_descanso check (buffer_min = 0);

-- ---------- C24: recordatorio de 24 h sin "¿Venís? Confirmá acá" ----------
update public.message_templates
   set body = '{nombre}, te recordamos tu turno mañana a las {hora} en {barberia}. Te esperamos en {direccion}.'
 where key = 'r24' and body = '{nombre}, te recordamos tu turno mañana a las {hora} en {barberia}. ¿Venís? Confirmá acá: {link}';
-- el alta de prestador crea el texto nuevo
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
  if p_dni is not null and exists (select 1 from public.provider_private pp join public.providers pr on pr.id = pp.provider_id
                                    where pp.dni_number = p_dni and pr.status <> 'deleted') then raise exception 'dni_taken'; end if;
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


-- ---------- Permisos ----------
revoke execute on function public.slot_starts(bigint, date, int, bigint) from public, anon, authenticated;
grant execute on function public.slot_starts(bigint, date, int, bigint) to service_role;

-- ===================== 20261102090000_alta_por_pasos.sql =====================
-- =====================================================================
-- TuTiempo · Ingreso y registro (rediseño aprobado el 1/11) · Alta del negocio en 5 pasos
--   - provider_settings.setup_done: los pasos de "Registrá tu negocio" que el prestador ya guardó (1 Tu negocio,
--     2 Servicios, 3 Horarios, 4 Seña y cobro, 5 Verificación). Hace falta guardarlo aparte porque horarios y seña
--     tienen valores por defecto: no alcanza con mirar si hay datos. Los prestadores que ya existen quedan con los 5
--     pasos hechos (no ven nada nuevo).
--   - setup_step(n): marca un paso como guardado (solo el dueño del negocio).
--   - my_setup(): qué le falta al prestador que llama para recibir reservas: pasos sin guardar, servicios, Mercado Pago,
--     DNI (solo si "Exigir DNI" está activado, D26) y la aprobación de TuTiempo.
--   - "registrar-negocio" pasa a ser una palabra reservada (la dirección del alta; la misma lista en src/lib/rutas.js).
-- Idempotente y sin borrar datos.
-- =====================================================================

-- ---------- Pasos guardados ----------
alter table public.provider_settings add column if not exists setup_done smallint[];
-- los que ya existen (antes de esta migración): los 5 pasos hechos. En una segunda corrida ya no hay nulos.
update public.provider_settings set setup_done = '{1,2,3,4,5}' where setup_done is null;
alter table public.provider_settings alter column setup_done set default '{}';
alter table public.provider_settings alter column setup_done set not null;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'provider_settings_setup_done_ok') then
    alter table public.provider_settings add constraint provider_settings_setup_done_ok
      check (setup_done <@ '{1,2,3,4,5}'::smallint[]);
  end if;
end $$;

create or replace function public.setup_step(p_step int) returns smallint[]
language plpgsql security definer set search_path = public as $$
declare pid bigint := public.my_provider(); r smallint[];
begin
  if pid is null then raise exception 'not_provider'; end if;
  if p_step is null or p_step not between 1 and 5 then raise exception 'bad_step'; end if;
  update public.provider_settings
     set setup_done = (select array_agg(distinct x order by x) from unnest(setup_done || p_step::smallint) x)
   where provider_id = pid
  returning setup_done into r;
  return r;
end $$;

create or replace function public.my_setup() returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare pid bigint := public.my_provider(); p record; ph jsonb;
        need_dni boolean := coalesce((select s.require_dni from public.app_settings s where s.id), true);
begin
  if pid is null then return null; end if;
  -- sin fila de configuración (prestadores de antes, de la versión 31): ya estaban dados de alta, los 5 pasos hechos
  select pr.status, pr.owner_id, pr.dni_verified, pp.dni_number, coalesce(st.setup_done, '{1,2,3,4,5}') as steps,
         (select count(*) from public.services sv where sv.provider_id = pr.id and sv.active) as svcs
    into p
    from public.providers pr
    left join public.provider_private pp on pp.provider_id = pr.id
    left join public.provider_settings st on st.provider_id = pr.id
   where pr.id = pid;
  ph := public.dni_photos(p.owner_id);
  return jsonb_build_object(
    'steps', to_jsonb(p.steps),
    'services', p.svcs,
    'mp', public.provider_can_charge(pid),
    'dni_required', need_dni,
    -- ya tiene número y las dos fotos (o lo verificaron antes)
    'dni_ok', p.dni_verified or (p.dni_number is not null and (ph->>'front')::boolean and (ph->>'back')::boolean),
    'status', p.status);
end $$;

revoke execute on function public.setup_step(int), public.my_setup() from public, anon;
grant execute on function public.setup_step(int), public.my_setup() to authenticated;

-- ---------- Palabras reservadas (+ registrar-negocio) ----------
create or replace function public.reserved_slugs() returns text[]
language sql immutable set search_path = public as $$
  select array[
    'admin', 'api', 'assets', 'auth', 'ayuda', 'blog', 'buscar', 'contacto',
    'crear-cuenta', 'cuenta', 'demo', 'fonts', 'functions', 'ingresar', 'legal', 'login',
    'manifest', 'mis-turnos', 'nueva-contrasena', 'p', 'panel', 'prestadores', 'privacidad', 'registrar-negocio', 'registro',
    'reservar', 'rubro', 'sitemap', 'soporte', 'sumate', 'terminos', 'turno', 'turnos',
    'vendor', 'www'
  ]::text[]
$$;

-- ===================== 20261102120000_finanzas_v4.sql =====================
-- =====================================================================
-- TuTiempo · V4 (Finanzas y productos, la parte que no espera decisiones)
--   - C25: "Transferencia" como medio de pago de lo que se cobra en el local: en lo cargado sin turno (walkins.method)
--     y en el resto de un turno (bookings.rest_method, nuevo: cómo se cobró el resto en el local; lo carga el
--     prestador desde Caja del día con set_rest_method). bookings.pay_method no cambia: es lo que eligió el cliente al
--     reservar y lo ve él en Mis turnos.
--   - H36: Finanzas descontaba la comisión de TuTiempo del precio de los turnos de la app. Desde la versión 30 la
--     comisión la paga el cliente aparte de la seña (y desde D30 es un % de la seña): el prestador recibe el precio
--     completo. Solo los turnos de antes de la versión 30 tenían la comisión adentro de la seña (app_fee − client_fee).
--   - C33: provider_month_breakdown(año): lo mismo que provider_month_totals, separado por origen (turnos de la app,
--     agendados a mano, sin turno, productos) y por tipo de gasto (fijos y compras de productos), para el resumen del mes.
-- No mueve plata ni cambia cobros ni devoluciones. Idempotente.
-- =====================================================================

-- ---------- C25 · Transferencia ----------
alter table public.walkins drop constraint if exists walkins_method_check;
alter table public.walkins add constraint walkins_method_check check (method in ('cash','mp','transfer'));

alter table public.bookings add column if not exists rest_method text;
alter table public.bookings drop constraint if exists bookings_rest_method_check;
alter table public.bookings add constraint bookings_rest_method_check check (rest_method is null or rest_method in ('cash','mp','transfer'));

-- el prestador anota cómo cobró el resto de un turno suyo que ya pasó por la caja (asistió)
create or replace function public.set_rest_method(p_booking bigint, p_method text) returns text
language plpgsql security definer set search_path = public as $$
declare b record;
begin
  if p_method is not null and p_method not in ('cash','mp','transfer') then raise exception 'bad_method'; end if;
  select id, provider_id, status, source into b from public.bookings where id = p_booking for update;
  if b.id is null or b.provider_id is distinct from public.my_provider() then raise exception 'forbidden'; end if;
  if b.source = 'block' or b.status <> 'done' then raise exception 'not_done'; end if;
  update public.bookings set rest_method = p_method where id = p_booking;
  return p_method;
end $$;

-- ---------- H36 · Finanzas: el precio completo de los turnos de la app ----------
create or replace function public.provider_finance(p_from date, p_to date)
returns table (day date, app int, man int, walk int, prod int)
language sql stable security definer set search_path = public as $$
  with pid as (select public.my_provider() as id), tz as (select public.provider_tz((select id from pid)) as z),
  days as (select generate_series(p_from, least(p_to, p_from + 400), interval '1 day')::date as day)
  select d.day,
    -- el precio, menos la comisión que salió de la seña en los turnos de antes de la versión 30 (en los nuevos es 0)
    coalesce((select sum(b.price - greatest(coalesce(b.app_fee, 0) - coalesce(b.client_fee, 0), 0))::int from public.bookings b, tz
              where b.provider_id = (select id from pid)
              and b.source = 'app' and b.status = 'done' and (b.starts_at at time zone tz.z)::date = d.day), 0),
    coalesce((select sum(b.price)::int from public.bookings b, tz where b.provider_id = (select id from pid)
              and b.source = 'manual' and b.status = 'done' and (b.starts_at at time zone tz.z)::date = d.day), 0),
    coalesce((select sum(w.amount + w.tip)::int from public.walkins w, tz where w.provider_id = (select id from pid)
              and w.kind = 'service' and (w.at at time zone tz.z)::date = d.day), 0),
    coalesce((select sum(w.amount)::int from public.walkins w, tz where w.provider_id = (select id from pid)
              and w.kind = 'product' and (w.at at time zone tz.z)::date = d.day), 0)
  from days d where (select id from pid) is not null order by d.day
$$;

-- ---------- C33 · Resumen del mes ----------
create or replace function public.provider_month_breakdown(p_year int)
returns table (month int, app int, man int, walk int, prod int, exp_fixed int, exp_products int)
language sql stable security definer set search_path = public as $$
  with f as (select * from public.provider_finance(make_date(p_year,1,1), make_date(p_year,12,31))),
  e as (select extract(month from x.spent_on)::int as em, x.category, x.amount from public.expenses x
        where x.provider_id = public.my_provider() and extract(year from x.spent_on) = p_year)
  select m,
    coalesce((select sum(f.app)::int from f where extract(month from f.day) = m), 0),
    coalesce((select sum(f.man)::int from f where extract(month from f.day) = m), 0),
    coalesce((select sum(f.walk)::int from f where extract(month from f.day) = m), 0),
    coalesce((select sum(f.prod)::int from f where extract(month from f.day) = m), 0),
    coalesce((select sum(e.amount)::int from e where e.em = m and e.category <> 'Productos'), 0),
    coalesce((select sum(e.amount)::int from e where e.em = m and e.category = 'Productos'), 0)
  from generate_series(1,12) m
$$;

revoke execute on function public.set_rest_method(bigint, text), public.provider_month_breakdown(int), public.provider_finance(date, date)
  from public, anon;
grant execute on function public.set_rest_method(bigint, text), public.provider_month_breakdown(int), public.provider_finance(date, date)
  to authenticated;

-- ===================== 20261102150000_cuentas_separadas.sql =====================
-- =====================================================================
-- TuTiempo · D33 · Cuentas separadas (cambia lo decidido en C13/C14)
-- Una cuenta es de cliente o de negocio, nunca las dos:
--   - una cuenta de negocio (dueña de un prestador que no está eliminado) no reserva, no sigue, no deja reseñas y no se
--     anota para que le avisen si se libera un turno: error "business_account";
--   - una cuenta con historial de cliente (turnos reservados por la app, prestadores que sigue o reseñas) no puede
--     registrar un negocio: error "client_history" (el negocio va en una cuenta aparte);
--   - las cuentas admin siguen como hoy.
-- Se hace con triggers, así vale para book_slot, el alta y cualquier camino que inserte. No cambia ni borra datos: si ya
-- hay alguna cuenta que es las dos cosas, sigue igual (docs/02 trae la consulta para listarlas).
-- Idempotente.
-- =====================================================================

create or replace function public.is_business_account(p_uid uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select p_uid is not null
     and exists (select 1 from public.providers p where p.owner_id = p_uid and p.status <> 'deleted')
     and not exists (select 1 from public.app_admins a where a.user_id = p_uid)
$$;

-- historial de cliente: turnos que reservó por la app (los que no quedaron en un cobro abandonado), seguidos y reseñas
create or replace function public.has_client_history(p_uid uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select p_uid is not null and (
    exists (select 1 from public.bookings b where b.client_id = p_uid and b.source = 'app' and b.status not in ('hold','expired'))
    or exists (select 1 from public.follows f where f.user_id = p_uid)
    or exists (select 1 from public.reviews r where r.client_id = p_uid))
$$;

-- lo que hace un cliente (reservar por la app, seguir, reseñar, la lista de espera): una cuenta de negocio no puede
create or replace function public.block_business_client() returns trigger
language plpgsql security definer set search_path = public as $$
declare row_json jsonb := to_jsonb(new); uid uuid;
begin
  if tg_table_name = 'bookings' and row_json->>'source' <> 'app' then
    return new;
  end if;
  uid := coalesce(row_json->>'client_id', row_json->>'user_id')::uuid;
  if public.is_business_account(uid) then
    raise exception 'business_account';
  end if;
  return new;
end $$;

do $$ declare t text; begin
  foreach t in array array['bookings','follows','reviews','waitlist'] loop
    execute format('drop trigger if exists %I on public.%I', t || '_no_business', t);
    execute format('create trigger %I before insert on public.%I for each row execute function public.block_business_client()', t || '_no_business', t);
  end loop;
end $$;

-- el negocio va en una cuenta sin historial de cliente (o en una cuenta admin)
create or replace function public.block_client_history_provider() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.owner_id is not null and public.has_client_history(new.owner_id)
     and not exists (select 1 from public.app_admins a where a.user_id = new.owner_id) then
    raise exception 'client_history';
  end if;
  return new;
end $$;
drop trigger if exists providers_no_client_history on public.providers;
create trigger providers_no_client_history before insert on public.providers
  for each row execute function public.block_client_history_provider();

-- para la app: ¿la cuenta que llama tiene historial de cliente? (Registrá tu negocio con sesión de cliente)
create or replace function public.my_client_history() returns jsonb
language sql stable security definer set search_path = public as $$
  select case when auth.uid() is null then null else jsonb_build_object(
    'bookings', (select count(*) from public.bookings b where b.client_id = auth.uid() and b.source = 'app' and b.status not in ('hold','expired')),
    'follows', (select count(*) from public.follows f where f.user_id = auth.uid()),
    'reviews', (select count(*) from public.reviews r where r.client_id = auth.uid()),
    'any', public.has_client_history(auth.uid())) end
$$;

revoke execute on function public.is_business_account(uuid), public.has_client_history(uuid), public.block_business_client(),
  public.block_client_history_provider(), public.my_client_history() from public, anon, authenticated;
grant execute on function public.my_client_history() to authenticated;

-- ===================== 20261102180000_cargar_diferencia.sql =====================
-- =====================================================================
-- TuTiempo · V4b · C25 "Cargar diferencia"
-- El resto de un turno (precio menos la seña pagada) se cobra en el local en uno o dos medios. Por ejemplo, de un resto
-- de $5.000: $3.000 en efectivo y $2.000 por transferencia.
--   - bookings.rest_parts: las partes, como [{"method":"cash","amount":3000},{"method":"transfer","amount":2000}].
--     null = no se cargó: el resto entero va en rest_method (o en lo que eligió el cliente), como hasta ahora.
--   - set_rest_parts(turno, partes): lo carga el prestador al marcar "Asistió" o después desde Finanzas. Una o dos
--     partes, medios distintos, montos enteros mayores que 0 y la suma no puede superar el resto. rest_method queda con
--     el medio de la primera parte. set_rest_method (un solo medio, el resto entero) borra las partes.
--   - Si la suma es menor que el resto, lo que falta no se cobró: no entra en la caja ni en Finanzas (provider_finance).
-- No mueve plata ni cambia cobros ni devoluciones. Idempotente.
-- =====================================================================

alter table public.bookings add column if not exists rest_parts jsonb;

-- el resto de un turno: lo que queda por cobrar en el local después de la seña (y del saldo usado)
create or replace function public.booking_rest(p_price int, p_paid_mp int, p_paid_wallet int) returns int
language sql immutable set search_path = public as $$
  select greatest(coalesce(p_price, 0) - coalesce(p_paid_mp, 0) - coalesce(p_paid_wallet, 0), 0)
$$;

-- lo que quedó sin cobrar del resto: solo si se cargaron partes y suman menos que el resto
create or replace function public.rest_uncollected(p_price int, p_paid_mp int, p_paid_wallet int, p_parts jsonb) returns int
language sql immutable set search_path = public as $$
  select case when p_parts is null then 0 else greatest(public.booking_rest(p_price, p_paid_mp, p_paid_wallet)
    - coalesce((select sum((x->>'amount')::int) from jsonb_array_elements(p_parts) x), 0), 0) end
$$;

create or replace function public.set_rest_parts(p_booking bigint, p_parts jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare b record; part jsonb; total int := 0; methods text[] := '{}'; clean jsonb := '[]'; amt int; m text;
begin
  select id, provider_id, status, source, price, paid_mp, paid_wallet into b from public.bookings where id = p_booking for update;
  if b.id is null or b.provider_id is distinct from public.my_provider() then raise exception 'forbidden'; end if;
  if b.source = 'block' or b.status <> 'done' then raise exception 'not_done'; end if;
  if p_parts is null or jsonb_typeof(p_parts) <> 'array' or jsonb_array_length(p_parts) not between 1 and 2 then
    raise exception 'bad_parts';
  end if;
  for part in select * from jsonb_array_elements(p_parts) loop
    m := part->>'method';
    if m is null or m not in ('cash','mp','transfer') then raise exception 'bad_method'; end if;
    if m = any(methods) then raise exception 'bad_parts'; end if;
    -- montos enteros en pesos (sin decimales ni texto)
    if coalesce(jsonb_typeof(part->'amount'), '') <> 'number' or coalesce(part->>'amount', '') !~ '^[0-9]+$' then raise exception 'bad_amount'; end if;
    amt := (part->>'amount')::int;
    if amt <= 0 then raise exception 'bad_amount'; end if;
    methods := methods || m;
    total := total + amt;
    clean := clean || jsonb_build_array(jsonb_build_object('method', m, 'amount', amt));
  end loop;
  if total > public.booking_rest(b.price, b.paid_mp, b.paid_wallet) then raise exception 'over_rest'; end if;
  update public.bookings set rest_parts = clean, rest_method = methods[1] where id = p_booking;
  return clean;
end $$;

-- un solo medio para el resto entero: sin partes
create or replace function public.set_rest_method(p_booking bigint, p_method text) returns text
language plpgsql security definer set search_path = public as $$
declare b record;
begin
  if p_method is not null and p_method not in ('cash','mp','transfer') then raise exception 'bad_method'; end if;
  select id, provider_id, status, source into b from public.bookings where id = p_booking for update;
  if b.id is null or b.provider_id is distinct from public.my_provider() then raise exception 'forbidden'; end if;
  if b.source = 'block' or b.status <> 'done' then raise exception 'not_done'; end if;
  update public.bookings set rest_method = p_method, rest_parts = null where id = p_booking;
  return p_method;
end $$;

-- Finanzas: lo que quedó sin cobrar del resto no entró
create or replace function public.provider_finance(p_from date, p_to date)
returns table (day date, app int, man int, walk int, prod int)
language sql stable security definer set search_path = public as $$
  with pid as (select public.my_provider() as id), tz as (select public.provider_tz((select id from pid)) as z),
  days as (select generate_series(p_from, least(p_to, p_from + 400), interval '1 day')::date as day)
  select d.day,
    -- el precio, menos la comisión que salió de la seña en los turnos de antes de la versión 30 (en los nuevos es 0)
    -- y menos lo que no se cobró del resto (V4b)
    coalesce((select sum(b.price - greatest(coalesce(b.app_fee, 0) - coalesce(b.client_fee, 0), 0)
                         - public.rest_uncollected(b.price, b.paid_mp, b.paid_wallet, b.rest_parts))::int from public.bookings b, tz
              where b.provider_id = (select id from pid)
              and b.source = 'app' and b.status = 'done' and (b.starts_at at time zone tz.z)::date = d.day), 0),
    coalesce((select sum(b.price - public.rest_uncollected(b.price, b.paid_mp, b.paid_wallet, b.rest_parts))::int
              from public.bookings b, tz where b.provider_id = (select id from pid)
              and b.source = 'manual' and b.status = 'done' and (b.starts_at at time zone tz.z)::date = d.day), 0),
    coalesce((select sum(w.amount + w.tip)::int from public.walkins w, tz where w.provider_id = (select id from pid)
              and w.kind = 'service' and (w.at at time zone tz.z)::date = d.day), 0),
    coalesce((select sum(w.amount)::int from public.walkins w, tz where w.provider_id = (select id from pid)
              and w.kind = 'product' and (w.at at time zone tz.z)::date = d.day), 0)
  from days d where (select id from pid) is not null order by d.day
$$;

revoke execute on function public.booking_rest(int, int, int), public.rest_uncollected(int, int, int, jsonb) from public, anon, authenticated;
revoke execute on function public.set_rest_parts(bigint, jsonb), public.set_rest_method(bigint, text), public.provider_finance(date, date)
  from public, anon;
grant execute on function public.set_rest_parts(bigint, jsonb), public.set_rest_method(bigint, text), public.provider_finance(date, date)
  to authenticated;

-- ===================== 20261102200000_trabajos_resenas.sql =====================
-- =====================================================================
-- TuTiempo · V5 · Trabajos y reseñas
--   - C26: el prestador le pone nombre a cada trabajo (media.label, hasta 80 letras; vacío = sin nombre). Hasta ahora
--     solo podía subir y borrar: se abre la actualización de la columna label, solo de sus propios trabajos.
--   - C28: el pedido de reseña sale del panel (el prestador ya no lo apaga ni lo edita): es uno de los avisos automáticos
--     de D25/D27 y queda encendido para todos. Los que lo habían apagado lo vuelven a tener encendido; el texto que
--     hubieran escrito queda como estaba. El cliente sigue pudiendo dejar de recibirlo por email desde Mi perfil.
-- Idempotente y sin borrar datos.
-- =====================================================================

-- ---------- C26 · nombre de los trabajos ----------
-- espacios de más afuera y vacío = sin nombre
create or replace function public.media_clean_label() returns trigger
language plpgsql set search_path = public as $$
begin
  new.label := nullif(btrim(new.label), '');
  return new;
end $$;
drop trigger if exists media_clean_label on public.media;
create trigger media_clean_label before insert or update of label on public.media
  for each row execute function public.media_clean_label();

grant update (label) on public.media to authenticated;
drop policy if exists media_update on public.media;
create policy media_update on public.media for update to authenticated
  using ((provider_id = (select public.my_provider()) or (select public.is_admin())))
  with check ((provider_id = (select public.my_provider()) or (select public.is_admin())));

-- ---------- C28 · el pedido de reseña, siempre encendido ----------
update public.message_templates set enabled = true where key = 'rev' and not enabled;

-- y no se puede volver a apagar desde la app (el panel ya no lo muestra)
create or replace function public.keep_review_request() returns trigger
language plpgsql set search_path = public as $$
begin
  if new.key = 'rev' then
    new.enabled := true;
  end if;
  return new;
end $$;
drop trigger if exists message_templates_keep_rev on public.message_templates;
create trigger message_templates_keep_rev before insert or update on public.message_templates
  for each row execute function public.keep_review_request();

revoke execute on function public.media_clean_label(), public.keep_review_request() from public, anon, authenticated;

-- ===================== 20261102220000_admin_mp.sql =====================
-- =====================================================================
-- TuTiempo · V6 · Admin: prestadores sin Mercado Pago (C41, C42)
--   - "Avisarle": desde el panel de TuTiempo, un aviso al prestador activo que no conectó Mercado Pago, con el camino
--     para conectarlo (lo puede hacer solo él: es su cuenta). Le llega en la app (provider_notices, nuevo tipo
--     mp_connect) y por push, con el link a su Perfil, donde está Mercado Pago.
--   - admin_nudge_mp(prestador): solo admin; solo a un prestador activo que no puede cobrar; uno por día (si ya se le
--     avisó hoy, no se repite: devuelve sent = false).
--   - push_due: el texto del push de ese aviso ("Conectá Mercado Pago"; el de volver a conectar no cambia).
-- No cambia datos. Idempotente.
-- =====================================================================

alter table public.provider_notices drop constraint if exists provider_notices_kind_check;
alter table public.provider_notices add constraint provider_notices_kind_check
  check (kind in ('mp_refunded','mp_charged_back','mp_in_mediation','mp_reconnect','mp_cost','mp_connect')) not valid;  -- la migración más nueva la vuelve a crear validada (TODO_EN_UNO.sql se puede volver a correr)

create or replace function public.admin_nudge_mp(p_provider bigint) returns jsonb
language plpgsql security definer set search_path = public as $$
declare p record; today text := to_char((now() at time zone 'America/Argentina/Buenos_Aires')::date, 'YYYY-MM-DD'); n int;
begin
  if not public.is_admin() then raise exception 'forbidden'; end if;
  select id, status into p from public.providers where id = p_provider;
  if p.id is null or p.status <> 'active' then raise exception 'not_active'; end if;
  if public.provider_can_charge(p.id) then raise exception 'already_connected'; end if;
  insert into public.provider_notices (provider_id, kind, ref, body)
  values (p.id, 'mp_connect', 'aviso-' || today,
          'TuTiempo te recuerda: conectá tu cuenta de Mercado Pago para cobrar las señas y recibir reservas online. Entrá a Perfil → Mercado Pago → Conectar.')
  on conflict (provider_id, kind, ref) do nothing;
  get diagnostics n = row_count;
  return jsonb_build_object('sent', n > 0);
end $$;

create or replace function public.provider_notices_push() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  perform public.push_enqueue((select owner_id from public.providers where id = new.provider_id),
    case when new.kind in ('mp_reconnect','mp_connect') then 'mp_reconnect' else 'cobros' end, 'notice', new.id, null, now() + interval '3 days');
  return null;
end $$;

-- el push de los avisos de cobros: el de conectar va con el mismo tipo que el de volver a conectar (mp_reconnect: urgente,
-- llega siempre); push_due elige el texto según el aviso
create or replace function public.push_due(p_limit int default 100)
returns table (id bigint, endpoint text, p256dh text, auth text, title text, body text, url text, tag text, ttl int, urgency text)
language plpgsql security definer set search_path = public as $$
declare r record; skip text; t text; b text; u text; who text; svc text; pname text; lt timestamp;
        b_status text; b_start timestamptz; b_pid bigint; b_svc text; b_client text;
begin
  for r in select o.id, o.kind, o.source, o.source_id, o.booking_id, o.expires_at, s.endpoint, s.p256dh, s.auth,
                  coalesce(pr.push_notices, true) as wants, coalesce(pr.push_bookings, true) as wants_bookings
             from public.push_outbox o
             join public.push_subscriptions s on s.id = o.subscription_id
             left join public.profiles pr on pr.id = o.user_id
            where o.status = 'pending' and o.next_attempt_at <= now()
            order by o.next_attempt_at, o.id
            limit greatest(coalesce(p_limit, 100), 1)
            for update of o skip locked loop
    b_status := null; b_start := null; b_pid := null; b_svc := null; b_client := null;
    if r.booking_id is not null then
      select bb.status, bb.starts_at, bb.provider_id, bb.service_name, bb.client_name into b_status, b_start, b_pid, b_svc, b_client
        from public.bookings bb where bb.id = r.booking_id;
    end if;
    skip := case when (public.push_optional(r.kind) and not r.wants) or (public.push_booking_kind(r.kind) and not r.wants_bookings) then 'opt_out'
                 when r.expires_at <= now() then 'stale'
                 when r.kind in ('conf','r24','r2','new_booking') and (b_status is distinct from 'confirmed' or b_start <= now()) then 'stale'
                 when r.kind = 'client_cancel' and (b_start is null or b_start <= now()) then 'stale'
            end;
    if skip is not null then
      update public.push_outbox set status = 'skipped', skip_reason = skip where push_outbox.id = r.id;
      continue;
    end if;
    t := null; b := null; u := null;
    if r.source = 'message' then
      select p.name into pname from public.client_messages m join public.providers p on p.id = m.provider_id where m.id = r.source_id;
      lt := b_start at time zone public.provider_tz(b_pid);
      case r.kind
        when 'conf' then t := 'Turno confirmado'; b := pname || ' · ' || public.push_when(b_start, b_pid);
        when 'r24'  then t := 'Mañana tenés turno'; b := pname || ' a las ' || to_char(lt, 'HH24:MI');
        when 'r2'   then t := 'Hoy a las ' || to_char(lt, 'HH24:MI') || ' tenés turno'; b := pname || coalesce(' · ' || nullif(b_svc, ''), '');
        when 'rev'  then t := '¿Qué tal tu turno?'; b := 'Contale a ' || pname || ' cómo te fue';
        when 'bday' then t := '¡Feliz cumpleaños!'; b := 'De parte de ' || pname;
        else t := case when b_status = 'expired' then 'No pudimos confirmar tu turno' else 'Se canceló tu turno' end;
             b := pname || '. Abrí TuTiempo para ver el detalle.';
      end case;
      u := case when r.booking_id is not null and r.kind in ('conf','r24','r2','cancel','rev') then '/turno/' || r.booking_id else '/mis-turnos' end;
    elsif r.source = 'booking' then
      -- del cliente, solo el nombre de pila (sin apellido ni teléfono)
      who := left(coalesce(nullif(split_part(trim(b_client), ' ', 1), ''), 'Un cliente'), 30);
      svc := coalesce(nullif(b_svc, ''), 'Turno');
      t := case r.kind when 'new_booking' then 'Nueva reserva' else 'Se canceló una reserva' end;
      b := who || ' · ' || svc || ' · ' || public.push_when(b_start, b_pid);
      u := '/panel/agenda?dia=' || to_char(b_start at time zone public.provider_tz(b_pid), 'YYYY-MM-DD');
    else
      -- C41/C42 (V6): el aviso de TuTiempo para conectar Mercado Pago por primera vez ("Avisarle" en el admin)
      if r.kind = 'mp_reconnect' and (select n.kind from public.provider_notices n where n.id = r.source_id) = 'mp_connect' then
        t := 'Conectá Mercado Pago'; b := 'Sin Mercado Pago no podés cobrar señas ni recibir reservas online. Conectalo desde tu perfil.';
        u := '/panel/perfil';
      else
        t := case r.kind when 'mp_reconnect' then 'Volvé a conectar Mercado Pago' else 'Novedad en tus cobros' end;
        b := case r.kind when 'mp_reconnect' then 'Hoy no podés cobrar señas. Conectalo desde tu perfil.' else 'Abrí tu panel para ver el detalle.' end;
        u := case r.kind when 'mp_reconnect' then '/panel/perfil' else '/panel/agenda' end;
      end if;
    end if;
    if t is null or b is null then
      update public.push_outbox set status = 'skipped', skip_reason = 'stale' where push_outbox.id = r.id;
      continue;
    end if;
    update public.push_outbox set next_attempt_at = now() + interval '2 minutes' where push_outbox.id = r.id;
    id := r.id; endpoint := r.endpoint; p256dh := r.p256dh; auth := r.auth; title := left(t, 80); body := left(b, 160); url := u;
    -- los avisos de un mismo turno se reemplazan entre sí en la pantalla (el recordatorio pisa a la confirmación)
    tag := case when r.booking_id is not null then 'turno-' || r.booking_id else r.kind || '-' || r.source_id end;
    -- cuánto la guarda el servicio de push si el dispositivo está apagado: hasta que vence, y nunca después del turno
    ttl := greatest(60, least(2419200, extract(epoch from (least(r.expires_at, case when r.kind in ('conf','r24','r2','new_booking') then b_start end) - now()))::int));
    urgency := case when r.kind in ('conf','cancel','r2','new_booking','client_cancel','mp_reconnect') then 'high' else 'normal' end;
    return next;
  end loop;
end $$;


revoke execute on function public.admin_nudge_mp(bigint) from public, anon;
grant execute on function public.admin_nudge_mp(bigint) to authenticated;
revoke execute on function public.push_due(int) from public, anon, authenticated;
grant execute on function public.push_due(int) to service_role;

-- ===================== 20261102230000_finanzas_v4_resto.sql =====================
-- =====================================================================
-- TuTiempo · V4 (lo que esperaba la respuesta del cliente)
--   - C31 · Gastos fijos: cada prestador tiene sus gastos fijos (fixed_expenses), precargados alquiler, luz, gas,
--     internet y monotributo (sin monto: los completa él). Se repiten solos cada mes: fixed_expenses_sync() carga en
--     expenses el gasto de cada mes que falte (desde el mes en que se creó, salvo meses cerrados, una fila por gasto y
--     mes: expenses.fixed_id + fixed_month). Se editan "desde este mes en adelante" (fixed_expense_save): cambia el
--     monto de ese mes y de los siguientes que no estén cerrados; los meses cerrados no se tocan. fixed_expense_stop
--     deja de repetirlo desde un mes (borra solo las filas de ese mes en adelante que no estén cerradas).
--   - C36 · Productos: precio de compra (products.cost, opcional) además del de venta. La venta en el local ya entra
--     en la Caja del día (walkins kind 'product'); ahora también desde Productos ("Vendí uno"), en la app.
--   - C30 · Cerrar el día: lo pendiente lo arma la app con los turnos de hoy (sin marcar y cobros sin medio); no cambia
--     la base.
-- Idempotente y sin borrar datos.
-- =====================================================================

-- ---------- C36 · precio de compra ----------
alter table public.products add column if not exists cost integer;
alter table public.products drop constraint if exists products_cost_check;
alter table public.products add constraint products_cost_check check (cost is null or cost >= 0);

-- ---------- C31 · gastos fijos ----------
create table if not exists public.fixed_expenses (
  id          bigint generated always as identity primary key,
  provider_id bigint not null references public.providers(id) on delete cascade,
  concept     text not null check (char_length(concept) between 1 and 80),
  category    text not null check (category in ('Alquiler','Insumos','Servicios','Otros')),
  amount      integer not null default 0 check (amount >= 0),   -- 0 = todavía sin monto: no se carga
  since       date not null,                                   -- el 1° del mes desde el que se repite
  until_month date,                                            -- el 1° del último mes (null = sigue)
  created_at  timestamptz not null default now(),
  check (extract(day from since) = 1),
  check (until_month is null or (extract(day from until_month) = 1 and until_month >= since))
);
create index if not exists fixed_expenses_provider on public.fixed_expenses (provider_id);
alter table public.fixed_expenses enable row level security;
revoke all on public.fixed_expenses from public, anon, authenticated;
grant select on public.fixed_expenses to authenticated;   -- los cambios, solo por las funciones de abajo
drop policy if exists fixed_expenses_owner on public.fixed_expenses;
create policy fixed_expenses_owner on public.fixed_expenses for select to authenticated
  using (provider_id = (select public.my_provider()));

alter table public.expenses add column if not exists fixed_id bigint references public.fixed_expenses(id) on delete set null;
alter table public.expenses add column if not exists fixed_month date;
create unique index if not exists expenses_fixed_month on public.expenses (fixed_id, fixed_month) where fixed_id is not null;

-- el 1° del mes de hoy (Buenos Aires)
create or replace function public.month_start_ba() returns date
language sql stable set search_path = public as $$
  select date_trunc('month', (now() at time zone 'America/Argentina/Buenos_Aires'))::date
$$;
create or replace function public.month_closed(p_provider bigint, p_month date) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.cash_closings c where c.provider_id = p_provider and c.kind = 'month' and c.period = p_month)
$$;

-- carga los gastos fijos que falten hasta este mes (y los precargados, la primera vez). Idempotente: la app la llama al
-- abrir el panel.
create or replace function public.fixed_expenses_sync() returns int
language plpgsql security definer set search_path = public as $$
declare pid bigint := public.my_provider(); m0 date := public.month_start_ba(); f record; m date; n int := 0;
begin
  if pid is null then raise exception 'not_provider'; end if;
  if not exists (select 1 from public.fixed_expenses where provider_id = pid) then
    insert into public.fixed_expenses (provider_id, concept, category, since)
    values (pid, 'Alquiler', 'Alquiler', m0), (pid, 'Luz', 'Servicios', m0), (pid, 'Gas', 'Servicios', m0),
           (pid, 'Internet', 'Servicios', m0), (pid, 'Monotributo', 'Otros', m0);
  end if;
  for f in select * from public.fixed_expenses where provider_id = pid and amount > 0 loop
    m := f.since;
    while m <= least(m0, coalesce(f.until_month, m0)) loop
      if not public.month_closed(pid, m) then
        insert into public.expenses (provider_id, concept, amount, category, spent_on, fixed_id, fixed_month)
        values (pid, f.concept, f.amount, f.category, m, f.id, m)
        on conflict (fixed_id, fixed_month) where fixed_id is not null do nothing;
        if found then n := n + 1; end if;
      end if;
      m := (m + interval '1 month')::date;
    end loop;
  end loop;
  return n;
end $$;

-- crea un gasto fijo (p_id null) o lo cambia desde un mes en adelante: el monto, el nombre y el rubro de ese mes y los
-- siguientes que no estén cerrados. Un mes cerrado no se puede tocar (month_closed).
create or replace function public.fixed_expense_save(p_id bigint, p_concept text, p_category text, p_amount int, p_from date)
returns bigint language plpgsql security definer set search_path = public as $$
declare pid bigint := public.my_provider(); fid bigint; mfrom date := date_trunc('month', p_from)::date;
begin
  if pid is null then raise exception 'not_provider'; end if;
  if p_amount is null or p_amount < 0 then raise exception 'bad_amount'; end if;
  if p_concept is null or char_length(btrim(p_concept)) not between 1 and 80 then raise exception 'bad_concept'; end if;
  if p_category is null or p_category not in ('Alquiler','Insumos','Servicios','Otros') then raise exception 'bad_category'; end if;
  if mfrom is null or mfrom > public.month_start_ba() then raise exception 'bad_month'; end if;
  if public.month_closed(pid, mfrom) then raise exception 'month_closed'; end if;
  if p_id is null then
    insert into public.fixed_expenses (provider_id, concept, category, amount, since)
    values (pid, btrim(p_concept), p_category, p_amount, mfrom) returning id into fid;
  else
    select id into fid from public.fixed_expenses where id = p_id and provider_id = pid for update;
    if fid is null then raise exception 'forbidden'; end if;
    update public.fixed_expenses set concept = btrim(p_concept), category = p_category, amount = p_amount,
           since = least(since, mfrom), until_month = null
     where id = fid;
    -- los meses desde mfrom que no están cerrados: el monto nuevo (o afuera si queda en 0)
    delete from public.expenses e where e.fixed_id = fid and e.fixed_month >= mfrom and p_amount = 0
       and not public.month_closed(pid, e.fixed_month);
    update public.expenses e set amount = p_amount, concept = btrim(p_concept), category = p_category
     where e.fixed_id = fid and e.fixed_month >= mfrom and p_amount > 0 and not public.month_closed(pid, e.fixed_month);
  end if;
  perform public.fixed_expenses_sync();
  return fid;
end $$;

-- deja de repetirlo desde un mes (ese mes y los siguientes que no estén cerrados salen de los gastos)
create or replace function public.fixed_expense_stop(p_id bigint, p_from date) returns void
language plpgsql security definer set search_path = public as $$
declare pid bigint := public.my_provider(); f record; mfrom date := date_trunc('month', p_from)::date;
begin
  if pid is null then raise exception 'not_provider'; end if;
  select * into f from public.fixed_expenses where id = p_id and provider_id = pid for update;
  if f.id is null then raise exception 'forbidden'; end if;
  if mfrom is null or mfrom > public.month_start_ba() then raise exception 'bad_month'; end if;
  if public.month_closed(pid, mfrom) then raise exception 'month_closed'; end if;
  if mfrom <= f.since then
    update public.fixed_expenses set amount = 0, until_month = null where id = f.id;
  else
    update public.fixed_expenses set until_month = (mfrom - interval '1 month')::date where id = f.id;
  end if;
  delete from public.expenses e where e.fixed_id = f.id and e.fixed_month >= mfrom and not public.month_closed(pid, e.fixed_month);
end $$;

-- un gasto que viene de un gasto fijo se cambia desde "Gastos fijos" (no se borra suelto)
create or replace function public.expenses_fixed_guard() returns trigger
language plpgsql set search_path = public as $$
begin
  -- desde la app (authenticated) no; las funciones de arriba corren como su dueño y sí pueden
  if old.fixed_id is not null and current_user in ('authenticated', 'anon') then
    raise exception 'fixed_expense';
  end if;
  return old;
end $$;
drop trigger if exists expenses_fixed_guard on public.expenses;
create trigger expenses_fixed_guard before delete on public.expenses
  for each row execute function public.expenses_fixed_guard();

revoke execute on function public.month_start_ba(), public.month_closed(bigint, date), public.expenses_fixed_guard()
  from public, anon, authenticated;
revoke execute on function public.fixed_expenses_sync(), public.fixed_expense_save(bigint, text, text, int, date),
  public.fixed_expense_stop(bigint, date) from public, anon;
grant execute on function public.fixed_expenses_sync(), public.fixed_expense_save(bigint, text, text, int, date),
  public.fixed_expense_stop(bigint, date) to authenticated;

-- ===================== 20261103000000_sellos_global.sql =====================
-- =====================================================================
-- TuTiempo · V5 resto · C29 · Interruptor global de los sellos
--   - app_settings.stamps_on (por defecto encendido, como hasta ahora) y admin_set_stamps(on) para el panel de TuTiempo.
--   - Apagado: no se suman sellos (ni al marcar "Asistió" ni a mano) y no se canjea el premio (stamps_off); la app no
--     muestra nada de sellos. Los datos quedan: tarjetas, sellos y premios ganados siguen guardados y al volver a
--     encenderlo vuelven como estaban (los premios ya ganados se pueden canjear al reactivar, como propuso el cliente).
--     Si se cancela un turno pagado con el premio, los sellos vuelven igual (refund), aunque esté apagado.
--   - Todo pasa por stamp_add: la misma función de siempre, con el control al principio.
-- Idempotente y sin borrar datos.
-- =====================================================================

alter table public.app_settings add column if not exists stamps_on boolean not null default true;

create or replace function public.stamps_enabled() returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce((select s.stamps_on from public.app_settings s where s.id), true)
$$;

create or replace function public.stamp_add(pid bigint, uid uuid, sid bigint, d int, k text, bid bigint) returns int
language plpgsql security definer set search_path = public as $$
declare n int;
begin
  -- C29: con los sellos apagados no se suma (la visita se marca igual) y no se canjea; la devolución sí
  if not public.stamps_enabled() then
    if k = 'earn' then
      return null;
    end if;
    if k in ('manual', 'redeem') then
      raise exception 'stamps_off';
    end if;
  end if;
  insert into public.loyalty_events (provider_id, user_id, service_id, kind, delta, booking_id) values (pid, uid, sid, k, d, bid);
  insert into public.loyalty_cards as lc (provider_id, user_id, service_id, stamps, earned, redeemed)
  values (pid, uid, sid, greatest(d, 0), case when k in ('earn','manual') then d else 0 end, 0)
  on conflict (provider_id, user_id, service_id) do update set
    stamps   = lc.stamps + d,
    earned   = lc.earned + case when k in ('earn','manual') then d else 0 end,
    redeemed = lc.redeemed + case when k = 'redeem' then -d when k = 'refund' then -d else 0 end,
    updated_at = now()
  returning stamps into n;
  return n;
end $$;

create or replace function public.admin_set_stamps(p_on boolean) returns boolean
language plpgsql security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'forbidden'; end if;
  update public.app_settings set stamps_on = coalesce(p_on, true), updated_at = now() where id;
  return coalesce(p_on, true);
end $$;

revoke execute on function public.stamp_add(bigint, uuid, bigint, int, text, bigint) from public, anon, authenticated;
revoke execute on function public.stamps_enabled(), public.admin_set_stamps(boolean) from public, anon;
grant execute on function public.stamps_enabled() to anon, authenticated;
grant execute on function public.admin_set_stamps(boolean) to authenticated;

-- ===================== 20261103010000_admin_clientes.sql =====================
-- =====================================================================
-- TuTiempo · V6 resto · C44 · "Clientes" en el Resumen del panel de TuTiempo
-- El indicador "Clientes" contaba todas las cuentas (profiles), también las de negocio y las admin. Desde D33 una
-- cuenta es de cliente o de negocio: admin_client_counts() cuenta solo las de cliente (sin negocio vigente y que no
-- son admin) y las nuevas del mes (Buenos Aires). Los turnos ya tienen su indicador ("Turnos del mes").
-- Idempotente y sin borrar datos.
-- =====================================================================

create or replace function public.admin_client_counts() returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare m0 timestamptz := date_trunc('month', now() at time zone 'America/Argentina/Buenos_Aires') at time zone 'America/Argentina/Buenos_Aires';
begin
  if not public.is_admin() then raise exception 'forbidden'; end if;
  return (
    with c as (
      select pr.created_at from public.profiles pr
       where not exists (select 1 from public.providers p where p.owner_id = pr.id and p.status <> 'deleted')
         and not exists (select 1 from public.app_admins a where a.user_id = pr.id))
    select jsonb_build_object('clients', (select count(*) from c), 'new_clients_month', (select count(*) from c where created_at >= m0)));
end $$;

revoke execute on function public.admin_client_counts() from public, anon;
grant execute on function public.admin_client_counts() to authenticated;

-- ===================== 20261103020000_seguidor_nuevo.sql =====================
-- =====================================================================
-- TuTiempo · V8 · C06 · Seguidor nuevo
--   - Cuando alguien empieza a seguir a un prestador, al prestador le llega un aviso en la app ("Avisos" del panel) y
--     por push, con el nombre de pila de quien lo sigue (nada más: ni apellido, ni email, ni teléfono): "Ana empezó a
--     seguirte". Una sola vez por persona: dejar de seguir y volver a seguir no lo repite (provider_notices
--     new_follower, ref 'seg-<cuenta>').
--   - Interruptor propio del prestador: "Nuevos seguidores" (profiles.push_followers, prendido por defecto), aparte de
--     "Nuevas reservas y cancelaciones de clientes": apagarlo no silencia las reservas. Apaga el push; el aviso en la
--     app queda igual.
-- Idempotente y sin borrar datos.
-- =====================================================================

alter table public.profiles add column if not exists push_followers boolean not null default true;
grant select (push_followers), update (push_followers) on public.profiles to authenticated;   -- su fila (profiles_self/update)

alter table public.provider_notices drop constraint if exists provider_notices_kind_check;
alter table public.provider_notices add constraint provider_notices_kind_check
  check (kind in ('mp_refunded','mp_charged_back','mp_in_mediation','mp_reconnect','mp_cost','mp_connect','new_follower')) not valid;  -- la migración más nueva la vuelve a crear validada (TODO_EN_UNO.sql se puede volver a correr)
alter table public.push_outbox drop constraint if exists push_outbox_kind_check;
alter table public.push_outbox add constraint push_outbox_kind_check
  check (kind in ('conf','r24','r2','rev','bday','cancel','new_booking','client_cancel','cobros','mp_reconnect','new_follower'));

-- el aviso al prestador cuando alguien lo empieza a seguir (una vez por persona)
create or replace function public.follows_notice() returns trigger
language plpgsql security definer set search_path = public as $$
declare who text;
begin
  select left(nullif(split_part(btrim(coalesce(p.full_name, '')), ' ', 1), ''), 30) into who from public.profiles p where p.id = new.user_id;
  -- con mayúscula la primera letra ("ana" → "Ana"; el resto como lo escribió)
  who := upper(left(who, 1)) || substr(who, 2);
  insert into public.provider_notices (provider_id, kind, ref, body)
  values (new.provider_id, 'new_follower', 'seg-' || new.user_id, coalesce(who, 'Alguien') || ' empezó a seguirte.')
  on conflict (provider_id, kind, ref) do nothing;
  return null;
end $$;
drop trigger if exists follows_notice on public.follows;
create trigger follows_notice after insert on public.follows
  for each row execute function public.follows_notice();

-- encolar: también respeta "Nuevos seguidores"
create or replace function public.push_enqueue(p_user uuid, p_kind text, p_source text, p_source_id bigint, p_booking bigint, p_expires timestamptz) returns void
language plpgsql security definer set search_path = public as $$
declare pr record;
begin
  if p_user is null or p_expires <= now() then return; end if;
  select push_notices, push_bookings, push_followers into pr from public.profiles where id = p_user;
  if (public.push_optional(p_kind) and not coalesce(pr.push_notices, true))
     or (public.push_booking_kind(p_kind) and not coalesce(pr.push_bookings, true))
     or (p_kind = 'new_follower' and not coalesce(pr.push_followers, true)) then
    return;
  end if;
  insert into public.push_outbox (subscription_id, user_id, kind, source, source_id, booking_id, expires_at)
  select s.id, p_user, p_kind, p_source, p_source_id, p_booking, p_expires from public.push_subscriptions s where s.user_id = p_user
  on conflict do nothing;
end $$;

-- los avisos del prestador por push: el de seguidor nuevo con su tipo (vale un día)
create or replace function public.provider_notices_push() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  perform public.push_enqueue((select owner_id from public.providers where id = new.provider_id),
    case when new.kind in ('mp_reconnect','mp_connect') then 'mp_reconnect' when new.kind = 'new_follower' then 'new_follower' else 'cobros' end,
    'notice', new.id, null, now() + case when new.kind = 'new_follower' then interval '1 day' else interval '3 days' end);
  return null;
end $$;

create or replace function public.push_due(p_limit int default 100)
returns table (id bigint, endpoint text, p256dh text, auth text, title text, body text, url text, tag text, ttl int, urgency text)
language plpgsql security definer set search_path = public as $$
declare r record; skip text; t text; b text; u text; who text; svc text; pname text; lt timestamp;
        b_status text; b_start timestamptz; b_pid bigint; b_svc text; b_client text;
begin
  for r in select o.id, o.kind, o.source, o.source_id, o.booking_id, o.expires_at, s.endpoint, s.p256dh, s.auth,
                  coalesce(pr.push_notices, true) as wants, coalesce(pr.push_bookings, true) as wants_bookings,
                  coalesce(pr.push_followers, true) as wants_followers
             from public.push_outbox o
             join public.push_subscriptions s on s.id = o.subscription_id
             left join public.profiles pr on pr.id = o.user_id
            where o.status = 'pending' and o.next_attempt_at <= now()
            order by o.next_attempt_at, o.id
            limit greatest(coalesce(p_limit, 100), 1)
            for update of o skip locked loop
    b_status := null; b_start := null; b_pid := null; b_svc := null; b_client := null;
    if r.booking_id is not null then
      select bb.status, bb.starts_at, bb.provider_id, bb.service_name, bb.client_name into b_status, b_start, b_pid, b_svc, b_client
        from public.bookings bb where bb.id = r.booking_id;
    end if;
    skip := case when (public.push_optional(r.kind) and not r.wants) or (public.push_booking_kind(r.kind) and not r.wants_bookings)
                   or (r.kind = 'new_follower' and not r.wants_followers) then 'opt_out'
                 when r.expires_at <= now() then 'stale'
                 when r.kind in ('conf','r24','r2','new_booking') and (b_status is distinct from 'confirmed' or b_start <= now()) then 'stale'
                 when r.kind = 'client_cancel' and (b_start is null or b_start <= now()) then 'stale'
            end;
    if skip is not null then
      update public.push_outbox set status = 'skipped', skip_reason = skip where push_outbox.id = r.id;
      continue;
    end if;
    t := null; b := null; u := null;
    if r.source = 'message' then
      select p.name into pname from public.client_messages m join public.providers p on p.id = m.provider_id where m.id = r.source_id;
      lt := b_start at time zone public.provider_tz(b_pid);
      case r.kind
        when 'conf' then t := 'Turno confirmado'; b := pname || ' · ' || public.push_when(b_start, b_pid);
        when 'r24'  then t := 'Mañana tenés turno'; b := pname || ' a las ' || to_char(lt, 'HH24:MI');
        when 'r2'   then t := 'Hoy a las ' || to_char(lt, 'HH24:MI') || ' tenés turno'; b := pname || coalesce(' · ' || nullif(b_svc, ''), '');
        when 'rev'  then t := '¿Qué tal tu turno?'; b := 'Contale a ' || pname || ' cómo te fue';
        when 'bday' then t := '¡Feliz cumpleaños!'; b := 'De parte de ' || pname;
        else t := case when b_status = 'expired' then 'No pudimos confirmar tu turno' else 'Se canceló tu turno' end;
             b := pname || '. Abrí TuTiempo para ver el detalle.';
      end case;
      u := case when r.booking_id is not null and r.kind in ('conf','r24','r2','cancel','rev') then '/turno/' || r.booking_id else '/mis-turnos' end;
    elsif r.source = 'booking' then
      -- del cliente, solo el nombre de pila (sin apellido ni teléfono)
      who := left(coalesce(nullif(split_part(trim(b_client), ' ', 1), ''), 'Un cliente'), 30);
      svc := coalesce(nullif(b_svc, ''), 'Turno');
      t := case r.kind when 'new_booking' then 'Nueva reserva' else 'Se canceló una reserva' end;
      b := who || ' · ' || svc || ' · ' || public.push_when(b_start, b_pid);
      u := '/panel/agenda?dia=' || to_char(b_start at time zone public.provider_tz(b_pid), 'YYYY-MM-DD');
    else
      -- C06 (V8): un seguidor nuevo, con su nombre de pila (lo guarda el aviso; nada más)
      if r.kind = 'new_follower' then
        select n.body into b from public.provider_notices n where n.id = r.source_id;
        t := 'Nuevo seguidor'; b := left(coalesce(b, 'Alguien empezó a seguirte'), 120); u := '/panel/trabajos';
      -- C41/C42 (V6): el aviso de TuTiempo para conectar Mercado Pago por primera vez ("Avisarle" en el admin)
      elsif r.kind = 'mp_reconnect' and (select n.kind from public.provider_notices n where n.id = r.source_id) = 'mp_connect' then
        t := 'Conectá Mercado Pago'; b := 'Sin Mercado Pago no podés cobrar señas ni recibir reservas online. Conectalo desde tu perfil.';
        u := '/panel/perfil';
      else
        t := case r.kind when 'mp_reconnect' then 'Volvé a conectar Mercado Pago' else 'Novedad en tus cobros' end;
        b := case r.kind when 'mp_reconnect' then 'Hoy no podés cobrar señas. Conectalo desde tu perfil.' else 'Abrí tu panel para ver el detalle.' end;
        u := case r.kind when 'mp_reconnect' then '/panel/perfil' else '/panel/agenda' end;
      end if;
    end if;
    if t is null or b is null then
      update public.push_outbox set status = 'skipped', skip_reason = 'stale' where push_outbox.id = r.id;
      continue;
    end if;
    update public.push_outbox set next_attempt_at = now() + interval '2 minutes' where push_outbox.id = r.id;
    id := r.id; endpoint := r.endpoint; p256dh := r.p256dh; auth := r.auth; title := left(t, 80); body := left(b, 160); url := u;
    -- los avisos de un mismo turno se reemplazan entre sí en la pantalla (el recordatorio pisa a la confirmación)
    tag := case when r.booking_id is not null then 'turno-' || r.booking_id else r.kind || '-' || r.source_id end;
    -- cuánto la guarda el servicio de push si el dispositivo está apagado: hasta que vence, y nunca después del turno
    ttl := greatest(60, least(2419200, extract(epoch from (least(r.expires_at, case when r.kind in ('conf','r24','r2','new_booking') then b_start end) - now()))::int));
    urgency := case when r.kind in ('conf','cancel','r2','new_booking','client_cancel','mp_reconnect') then 'high' else 'normal' end;
    return next;
  end loop;
end $$;


revoke execute on function public.follows_notice(), public.push_enqueue(uuid, text, text, bigint, bigint, timestamptz) from public, anon, authenticated;
revoke execute on function public.push_due(int) from public, anon, authenticated;
grant execute on function public.push_due(int) to service_role;

-- ===================== 20261103030000_plazo_mp_automatico.sql =====================
-- =====================================================================
-- TuTiempo · D30 · Plazo de acreditación de Mercado Pago sin preguntarle al prestador
--   - Todos arrancan en "al instante" (el % más alto de la tabla: el prestador nunca recibe menos que la seña). El alta
--     ya no pregunta el plazo; el prestador lo puede cambiar a mano en Horarios igual que antes.
--   - Después de cada pago, mp_term_match() busca en la tabla del admin el plazo cuya comisión (sobre el total
--     cobrado, con y sin IVA, con $2 de margen) es la que informó Mercado Pago (fee_details, mercadopago_fee):
--       · es la del plazo del prestador: nada;
--       · es la de otro plazo: se le cambia el plazo al prestador y se le avisa (provider_notices 'mp_term');
--       · no es la de ninguno: el pago queda para revisar (mp_cost_mismatch) con el aviso de siempre.
--   - Con todos los % de Mercado Pago en 0 no se detecta nada (ni se compara).
-- Idempotente y sin borrar datos.
-- =====================================================================
set search_path = public, extensions;

-- tipos de aviso al prestador: 'mp_term' (plazo detectado). Las versiones anteriores de esta restricción quedan "not valid"
-- (no revisan las filas que ya hay), así volver a correr TODO_EN_UNO.sql no choca con avisos de tipos más nuevos; esta
-- es la que vale y revisa todas las filas.
alter table public.provider_notices drop constraint if exists provider_notices_kind_check;
alter table public.provider_notices add constraint provider_notices_kind_check
  check (kind in ('mp_refunded','mp_charged_back','mp_in_mediation','mp_reconnect','mp_cost','mp_connect','new_follower','mp_term')) not valid;  -- not valid (11/11): la migración más nueva la vuelve a crear validada (TODO_EN_UNO.sql se puede volver a correr)

-- el plazo de la tabla del admin cuya comisión de Mercado Pago (sobre p_total, con o sin el 21% de IVA) es p_cost, con $2
-- de margen; si el del prestador (p_current) coincide, gana ese. null si no coincide ninguno (o si todos están en 0).
create or replace function public.mp_term_match(p_total int, p_cost int, p_current text) returns text
language sql stable security definer set search_path = public as $$
  with s as (select * from public.app_settings where id),
  t (term, pct) as (
    select 'instant', mp_pct_instant from s union all select 'd10', mp_pct_d10 from s
    union all select 'd18', mp_pct_d18 from s union all select 'd35', mp_pct_d35 from s),
  c as (
    select term, pct, least(abs(p_cost - round(p_total * pct / 100)), abs(p_cost - round(p_total * pct * 1.21 / 100))) as diff
      from t where pct > 0 and p_total > 0 and p_cost is not null)
  select term from c where diff <= 2 order by (term = p_current) desc, diff, pct desc limit 1
$$;
revoke execute on function public.mp_term_match(int, int, text) from public, anon, authenticated;

-- ---------- Confirmar un pago: el control de la comisión de Mercado Pago detecta el plazo ----------
create or replace function public.confirm_payment_core(p_booking_ids bigint[], p_payment_id text, p_amount int,
                                                       p_provider bigint, p_account bigint, p_fee_mp int, p_collector text,
                                                       p_raw jsonb, p_status_detail text)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare ids bigint[] := array(select distinct x from unnest(coalesce(p_booking_ids, '{}')) x where x is not null);
        pid bigint; acct bigint; uid uuid; nm text; due int; fee_exp int; pay_id bigint; r record;
        left_amt int := greatest(coalesce(p_amount, 0), 0); pay int; fee_part int; mpf_part int; short boolean; why text;
        mp_pct numeric; cost_exp int; cost_mp int; mp_id text; cur_term text; got_term text; new_term text;
        reasons text[] := '{}'; ok int := 0; back int := 0; first_ok bigint;
begin
  pid := coalesce(p_provider, (select min(provider_id) from public.bookings where id = any(ids)));
  acct := coalesce(p_account, (select id from public.mp_accounts where provider_id = pid and status = 'active'));
  -- lo que se debía: seña + comisión + costo de Mercado Pago (D30) de los turnos de ESTE prestador que vinieron en el pago
  select sum(deposit + client_fee + mp_fee - paid_wallet), sum(client_fee), min(client_id::text)::uuid, min(client_name), max(mp_fee_pct)
    into due, fee_exp, uid, nm, mp_pct
    from public.bookings where id = any(ids) and provider_id = pid and source = 'app';
  due := coalesce(due, 0); fee_exp := coalesce(fee_exp, 0);
  -- D30: la comisión de Mercado Pago esperada (% del plazo sobre el total) y la que informa (fee_details, mercadopago_fee).
  -- Solo se compara si al cliente se le sumó un costo de Mercado Pago (% del plazo > 0).
  if coalesce(mp_pct, 0) > 0 then cost_exp := round(due * mp_pct / 100); end if;
  select round(sum((f->>'amount')::numeric))::int into cost_mp
    from jsonb_array_elements(case when jsonb_typeof(p_raw->'fee_details') = 'array' then p_raw->'fee_details' else '[]'::jsonb end) f
   where f->>'type' = 'mercadopago_fee' and (f->>'amount') ~ '^[0-9]+(\.[0-9]+)?$';
  -- D30 (plazo automático): si la comisión que informa Mercado Pago es la de OTRO plazo de la tabla del admin (con o sin
  -- IVA, $2 de margen), ese es el plazo real de la cuenta: se le cambia al prestador (después del pago) y se le avisa.
  -- Si no es la de ningún plazo, el pago queda para revisar (como antes). Con todos los % en 0 no se detecta nada.
  if cost_mp is not null and due > 0 and pid is not null then
    cur_term := coalesce((select payout_term from public.provider_settings where provider_id = pid), 'instant');
    got_term := public.mp_term_match(due, cost_mp, cur_term);
    if got_term is not null and got_term <> cur_term then
      new_term := got_term;
    elsif got_term is null and cost_exp is not null then
      reasons := array_append(reasons, 'mp_cost_mismatch');
    end if;
  end if;
  if exists (select 1 from unnest(ids) x where not exists (select 1 from public.bookings b where b.id = x and b.provider_id = pid and b.source = 'app')) then
    reasons := array_append(reasons, 'other_provider');      -- turnos de otro prestador o que no existen: no se tocan
  end if;
  -- comisión: la que informa Mercado Pago tiene que ser la calculada por la base
  if fee_exp > 0 and p_fee_mp is null then reasons := array_append(reasons, 'fee_missing');
  elsif p_fee_mp is not null and p_fee_mp <> fee_exp then reasons := array_append(reasons, 'fee_mismatch'); end if;
  short := left_amt < due;                       -- D16: llegó menos → no se confirma nada y se devuelve todo
  if left_amt > due and due > 0 then reasons := array_append(reasons, 'amount_over'); end if;   -- D16: llegó más → se confirma y la diferencia se revisa

  insert into public.payments (mp_payment_id, provider_id, mp_account_id, collector_id, client_id, booking_ids, amount, fee_expected, fee_mp,
                               mp_status_detail, mp_cost, mp_cost_expected)
  values (p_payment_id, pid, acct, left(p_collector, 40), uid, ids, left_amt, fee_exp, p_fee_mp, left(p_status_detail, 60), cost_mp, cost_exp)
  returning id into pay_id;
  perform public.payment_log(pay_id, p_raw);

  for r in select * from public.bookings where id = any(ids) and provider_id = pid and source = 'app' order by starts_at for update loop
    pay := least(left_amt, r.deposit + r.client_fee + r.mp_fee - r.paid_wallet); left_amt := left_amt - pay;
    fee_part := least(pay, r.client_fee);
    mpf_part := least(pay - fee_part, r.mp_fee);   -- D30: lo que se sumó por Mercado Pago (no es del prestador ni de TuTiempo)
    why := null;
    if short then
      why := 'amount_short';
    elsif r.status not in ('hold', 'expired') or r.payment_id is not null then
      why := 'booking_unavailable';             -- cancelado (por el prestador, un bloqueo, una baja) o ya pagado por otro pago
    elsif r.starts_at <= now() then
      why := 'booking_past';                    -- D29: el pago llegó cuando el turno ya había empezado: se devuelve
    else
      begin
        update public.bookings set status = 'confirmed', hold_expires_at = null, payment_id = pay_id,
               paid_mp = pay - fee_part - mpf_part, app_fee = fee_part, paid_mp_fee = mpf_part
         where id = r.id;
        ok := ok + 1; first_ok := coalesce(first_ok, r.id);
      exception when exclusion_violation then
        why := 'slot_taken';                     -- el hold venció y otro tomó el horario
      end;
    end if;
    insert into public.payment_bookings (payment_id, booking_id, amount, fee, result, reason)
    values (pay_id, r.id, pay, fee_part, case when why is null then 'confirmed' else 'refund' end, why);
    if why is not null and pay > 0 then
      if r.status in ('hold', 'expired') and r.payment_id is null then
        -- lo canceló el sistema, no el prestador: 'expired' con lo cobrado (el cliente ve que se le devuelve y por qué)
        update public.bookings set status = 'expired', hold_expires_at = null, payment_id = pay_id,
               paid_mp = pay - fee_part - mpf_part, app_fee = fee_part, paid_mp_fee = mpf_part
         where id = r.id;
      end if;
      perform public.refund_request(r.id, pay_id, pay, why);
      back := back + 1;
    end if;
  end loop;
  -- nada de este prestador en el pago: se devuelve todo lo cobrado (sin turno)
  if not exists (select 1 from public.payment_bookings where payment_id = pay_id) and left_amt > 0 then
    perform public.refund_request(null, pay_id, left_amt, 'unknown_booking');
    left_amt := 0;
  end if;

  update public.payments set
    outcome = case when cardinality(reasons) > 0 then 'review' when ok > 0 and back = 0 then 'confirmed' when ok > 0 then 'partial' else 'refund' end,
    review_reasons = reasons, updated_at = now()
   where id = pay_id;
  -- D30: el prestador se entera si Mercado Pago le cobró otro % que el del plazo de su perfil (con los dos números)
  if 'mp_cost_mismatch' = any(reasons) and pid is not null then
    select mp_payment_id into mp_id from public.payments where id = pay_id;
    insert into public.provider_notices (provider_id, kind, ref, body)
    values (pid, 'mp_cost', left('costo-' || mp_id, 40),
            'Mercado Pago te cobró ' || public.pct_txt(cost_mp * 100.0 / nullif(due, 0)) || '% (' || public.money_txt(cost_mp) ||
            ') en vez de ' || public.pct_txt(mp_pct) || '% (' || public.money_txt(cost_exp) || ') en el pago n° ' || mp_id ||
            ': revisá que el plazo de acreditación de tu perfil (Cobros) sea el mismo que el de tu cuenta de Mercado Pago.')
    on conflict (provider_id, kind, ref) do update set body = excluded.body;
  end if;
  -- D30: el plazo detectado queda en el perfil del prestador (los próximos cobros ya salen con ese %) y se le avisa
  if new_term is not null then
    update public.provider_settings set payout_term = new_term where provider_id = pid;
    select mp_payment_id into mp_id from public.payments where id = pay_id;
    insert into public.provider_notices (provider_id, kind, ref, body)
    values (pid, 'mp_term', left('plazo-' || new_term || '-' || mp_id, 40),
            'Detectamos que tu cuenta de Mercado Pago acredita ' ||
            case new_term when 'instant' then 'al instante' when 'd10' then 'a 10 días' when 'd18' then 'a 18 días' else 'a 35 días' end ||
            case when public.mp_term_pct(new_term) < public.mp_term_pct(cur_term)
                 then '; desde ahora tus clientes pagan menos.'
                 else '; desde ahora el costo de Mercado Pago de tus cobros es el de ese plazo.' end ||
            ' Si no es así, cambialo en Horarios (Plazo de acreditación).')
    on conflict (provider_id, kind, ref) do nothing;
  end if;
  if ok > 0 then
    if uid is not null then perform public.link_client(pid, uid, nm); end if;
    perform public.notify_booking(first_ok, 'conf');
  end if;
  return jsonb_build_object('status', 'processed', 'payment', pay_id, 'confirmed', ok, 'refunded', back, 'review', reasons, 'extra', left_amt);
end $$;

-- ===================== 20261103040000_comision_total.sql =====================
-- =====================================================================
-- TuTiempo · D34 · La comisión de TuTiempo vuelve a ser un % del PRECIO del turno (cambia D30)
--   - comisión = precio final del turno (con happy hour y adicionales) × % de TuTiempo (app_settings.deposit_commission_pct,
--     7 por defecto, editable desde el admin), al peso más cercano. Se cobra al reservar, junto con la seña.
--   - Mercado Pago no cambia: total = ⌈(seña + comisión) / (1 − % MP)⌉. El prestador recibe la seña completa.
--   - Un turno de premio (sin seña) no paga comisión. Los turnos ya reservados mantienen lo que pagaron (client_fee).
--   - charge_parts(seña, precio, %TuTiempo, %MP) es la misma cuenta que chargeFor en src/lib/cobro.js. La versión de tres
--     argumentos (comisión sobre la seña) queda para lo que ya la usaba.
-- Idempotente y sin borrar datos.
-- =====================================================================
set search_path = public, extensions;

create or replace function public.charge_parts(p_deposit int, p_price int, p_cpct numeric, p_mpct numeric) returns int[]
language plpgsql immutable set search_path = public as $$
declare dep bigint := greatest(coalesce(p_deposit, 0), 0); base bigint := greatest(coalesce(p_price, 0), 0);
        c100 bigint := round(coalesce(p_cpct, 0) * 100); m100 bigint := round(coalesce(p_mpct, 0) * 100); fee bigint; total bigint; d bigint;
begin
  if dep = 0 then return array[0, 0, 0]; end if;
  if c100 < 0 or c100 > 3000 or m100 < 0 or m100 > 1500 then raise exception 'bad_pct'; end if;
  fee := (base * c100 + 5000) / 10000;
  d := 10000 - m100;
  total := ((dep + fee) * 10000 + d - 1) / d;
  return array[fee::int, (total - dep - fee)::int, total::int];
end $$;
revoke execute on function public.charge_parts(int, int, numeric, numeric) from public;
grant execute on function public.charge_parts(int, int, numeric, numeric) to anon, authenticated;

-- ---------- Reservar: la comisión sale del precio del turno ----------
create or replace function public.book_slot(p_service bigint, p_start timestamptz, p_repeat_weeks int default 0,
                                            p_extra int default 0, p_pay text default 'mp',
                                            p_addons bigint[] default '{}', p_intake jsonb default '{}')
returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  uid uuid := auth.uid(); s record; p record; st record; tz text; nm text;
  i int; t timestamptz; lt timestamp; disc smallint; v_price int; dep int; v_fee int; v_mp int; v_full boolean;
  v_cpct numeric := public.deposit_commission(); v_mpct numeric; parts int[];
  ids bigint[] := '{}'; deps int[] := '{}'; total int := 0; bal int; w int := 0; left_w int; pay int;
  sid uuid := case when coalesce(p_extra,0) > 0 then gen_random_uuid() end; bid bigint; skipped int := 0;
  ad_ids bigint[] := array(select distinct x from unnest(coalesce(p_addons,'{}')) x where x is not null);
  ad_price int := 0; ad_min int := 0; ad_json jsonb := '[]'; ad_n int := 0; dur int; v_intake jsonb := '{}';
  v_cash boolean := coalesce(p_pay,'mp') = 'cash'; v_reward boolean := coalesce(p_pay,'mp') = 'reward'; v_have int;
begin
  if uid is null then raise exception 'login_required' using errcode = '28000'; end if;
  if coalesce(p_pay,'mp') not in ('mp','cash','reward') then raise exception 'bad_pay'; end if;
  if coalesce(p_repeat_weeks,0) not in (0,1,2,3,4,6) or coalesce(p_extra,0) not between 0 and 3
     or (coalesce(p_extra,0) > 0 and coalesce(p_repeat_weeks,0) = 0) then raise exception 'bad_repeat'; end if;
  if cardinality(ad_ids) > 10 then raise exception 'bad_addon'; end if;
  select * into s from public.services where id = p_service and active;
  if s is null then raise exception 'service_not_found'; end if;
  select * into p from public.providers where id = s.provider_id and status = 'active';
  if p is null then raise exception 'provider_not_available'; end if;
  select * into st from public.provider_settings where provider_id = p.id;
  if st is null or not st.online then raise exception 'online_booking_off'; end if;
  -- anti-abuso: nadie puede "acaparar" horarios con reservas sin pagar
  if (select count(*) from public.bookings where client_id = uid and status = 'hold' and hold_expires_at > now()) >= 5 then
    raise exception 'too_many_holds';
  end if;
  if (select count(*) from public.bookings where client_id = uid and source = 'app' and status in ('hold','expired') and created_at > now() - interval '24 hours') >= 20 then
    raise exception 'too_many_attempts';
  end if;
  -- adicionales: solo los de ESTE servicio; precio y minutos salen de la base
  if cardinality(ad_ids) > 0 then
    select count(*), coalesce(sum(price),0), coalesce(sum(duration_min),0),
           coalesce(jsonb_agg(jsonb_build_object('id', id, 'name', name, 'price', price, 'min', duration_min) order by sort, id), '[]')
      into ad_n, ad_price, ad_min, ad_json
      from public.service_addons where id = any(ad_ids) and service_id = s.id and active;
    if ad_n <> cardinality(ad_ids) then raise exception 'bad_addon'; end if;
  end if;
  dur := s.duration_min + ad_min;
  if dur > 480 then raise exception 'bad_addon'; end if;
  -- preguntas previas: solo texto corto, claves simples, máximo 12
  if jsonb_typeof(coalesce(p_intake,'{}')) = 'object' then
    select coalesce(jsonb_object_agg(k, v), '{}') into v_intake from (
      select key as k, left(regexp_replace(value #>> '{}', '[[:cntrl:]]', ' ', 'g'), 200) as v
      from jsonb_each(p_intake)
      where key ~ '^[a-z_]{1,20}$' and jsonb_typeof(value) in ('string','number','boolean')
      limit 12) x;
  end if;
  tz := public.provider_tz(p.id);
  -- D30: % de Mercado Pago del plazo de acreditación que eligió el prestador (0 hasta que el admin lo cargue)
  v_mpct := public.mp_term_pct(st.payout_term);
  select coalesce(nullif(full_name,''),'Cliente') into nm from public.profiles where id = uid;
  perform public.expire_holds(p.id);
  v_full := false;   -- el que faltó perdió su seña: no se le cobra el total en las próximas reservas
  -- premio de la tarjeta de sellos: ese mismo servicio gratis, con SU tarjeta llena, sin repetir
  if v_reward then
    if coalesce(p_extra,0) > 0 or cardinality(ad_ids) > 0 then raise exception 'bad_repeat'; end if;
    if not st.stamps_on or s.stamp_goal is null then raise exception 'reward_not_available'; end if;
    select stamps into v_have from public.loyalty_cards where provider_id = p.id and user_id = uid and service_id = s.id for update;
    if coalesce(v_have,0) < s.stamp_goal then raise exception 'not_enough_stamps'; end if;
  end if;
  -- la seña se paga SIEMPRE con Mercado Pago; 'cash' = el resto en efectivo en el local (si el prestador lo acepta y el cliente no tiene faltas)
  if v_cash then
    if not st.cash_ok or v_full then raise exception 'cash_not_allowed'; end if;
  end if;

  for i in 0 .. coalesce(p_extra,0) loop
    t := p_start + make_interval(days => 7 * coalesce(p_repeat_weeks,0) * i);
    lt := t at time zone tz;
    if not public.slot_fits(p.id, lt, dur)
       or (i = 0 and (t < now() + make_interval(mins => st.notice_min)
                      or lt::date > (now() at time zone tz)::date + st.ahead_days - 1))
       -- D15: una serie puede pasar los 31 días del turnero, pero ningún turno a más de 90 días desde hoy
       or (i > 0 and lt::date > (now() at time zone tz)::date + 90) then
      if i = 0 then raise exception 'slot_not_available'; end if;
      skipped := skipped + 1; continue;
    end if;
    disc := public.happy_disc(p.id, lt);
    v_price := case when v_reward then 0 else round((s.price + ad_price) * (100 - disc) / 100.0) end;
    dep := case when v_reward then 0 when st.pay_mode = 'full' or v_full then v_price else round(v_price * st.deposit_pct / 100.0) end;
    -- D34: comisión de TuTiempo = % del PRECIO FINAL del turno (con happy hour y adicionales), cobrada al reservar junto
    -- con la seña; el costo de Mercado Pago no cambia: total = (seña + comisión) / (1 − % MP), redondeado para arriba.
    parts := public.charge_parts(dep, v_price, v_cpct, v_mpct);
    v_fee := parts[1]; v_mp := parts[2];
    begin
      insert into public.bookings (provider_id, service_id, client_id, client_name, service_name, source, status,
                                   starts_at, ends_at, buffer_min, price, discount_pct, deposit, client_fee, mp_fee, mp_fee_pct, series_id, hold_expires_at, addons, intake, pay_method)
      values (p.id, s.id, uid, nm, s.name, 'app', 'hold', t, t + make_interval(mins => dur), st.buffer_min,
              v_price, disc, dep, v_fee, v_mp, case when v_mp > 0 then v_mpct else 0 end, sid, now() + interval '10 minutes', ad_json, v_intake, case when v_cash then 'cash' when v_reward then 'reward' else 'mp' end)
      returning id into bid;
    exception when exclusion_violation then
      if i = 0 then raise exception 'slot_taken'; end if;
      skipped := skipped + 1; continue;
    end;
    ids := ids || bid; deps := deps || dep; total := total + dep + v_fee + v_mp;
  end loop;

  -- Bloque 1 (H23): si hay que pagar con Mercado Pago, el prestador tiene que poder cobrar hoy
  if total - w > 0 and not public.provider_can_charge(p.id) then raise exception 'provider_mp_not_connected'; end if;
  -- sin saldo TuTiempo: se paga con Mercado Pago o en efectivo en el local
  if v_reward then perform public.stamp_add(p.id, uid, s.id, -s.stamp_goal, 'redeem', ids[1]); end if;
  if total - w = 0 then
    update public.bookings set status = 'confirmed', hold_expires_at = null where id = any(ids);
    perform public.link_client(p.id, uid, nm);
    perform public.notify_booking(ids[1], 'conf');
    return jsonb_build_object('status','confirmed','booking_ids', to_jsonb(ids), 'amount_due', 0, 'pay', case when v_cash then 'cash' when v_reward then 'reward' else 'mp' end,
                              'wallet_used', w, 'skipped', skipped, 'series_id', sid, 'price', v_price, 'duration', dur);
  end if;
  return jsonb_build_object('status','pending_payment','booking_ids', to_jsonb(ids), 'amount_due', total - w,
                            'wallet_used', w, 'skipped', skipped, 'series_id', sid, 'price', v_price, 'duration', dur,
                            'hold_expires_at', now() + interval '10 minutes');
end $$;

-- ===================== 20261103050000_admin_avisos.sql =====================
-- =====================================================================
-- TuTiempo · v2 (3/11) · Admin
--   - Avisos del panel de TuTiempo que se pueden borrar: los del Resumen (profesionales sin Mercado Pago, pendientes de
--     aprobar, faltas altas, el sitio sin .htaccess) y los de Para revisar que son solo informativos (avisos de Mercado
--     Pago rechazados o recuperados). Cada aviso tiene una clave que cambia si cambia lo que dice (por ejemplo, la lista
--     de profesionales sin Mercado Pago): uno borrado no vuelve, salvo que haya algo nuevo. admin_alert_marks guarda, por
--     admin, cuándo vio cada aviso y cuándo lo borró. Los pagos y devoluciones para resolver NO se borran: salen solos al
--     resolverlos.
--   - «Avisarle» con el mensaje editable: admin_nudge_mp(profesional, texto); sin texto, el de siempre.
-- Idempotente y sin borrar datos.
-- =====================================================================
set search_path = public, extensions;

create table if not exists public.admin_alert_marks (
  admin_id     uuid not null references auth.users(id) on delete cascade,
  key          text not null check (char_length(key) between 1 and 200),
  seen_at      timestamptz not null default now(),
  dismissed_at timestamptz,
  primary key (admin_id, key)
);
alter table public.admin_alert_marks enable row level security;
revoke all on public.admin_alert_marks from public, anon, authenticated;   -- solo por las funciones de abajo

-- lo que ya vio y borró este admin (las marcas de más de 120 días no se usan: un aviso tan viejo con la misma clave vuelve)
create or replace function public.admin_alert_marks_get() returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'forbidden'; end if;
  return coalesce((select jsonb_object_agg(key, jsonb_build_object('seen', seen_at, 'dismissed', dismissed_at))
                     from public.admin_alert_marks where admin_id = auth.uid() and seen_at > now() - interval '120 days'), '{}'::jsonb);
end $$;

-- marca avisos como vistos (p_dismiss false) o los borra (true). Hasta 100 claves por llamada.
create or replace function public.admin_alert_mark(p_keys text[], p_dismiss boolean) returns int
language plpgsql security definer set search_path = public as $$
declare n int;
begin
  if not public.is_admin() then raise exception 'forbidden'; end if;
  if p_keys is null or cardinality(p_keys) = 0 then return 0; end if;
  if cardinality(p_keys) > 100 then raise exception 'too_many'; end if;
  insert into public.admin_alert_marks as m (admin_id, key, seen_at, dismissed_at)
  select auth.uid(), k, now(), case when p_dismiss then now() end
    from (select distinct left(btrim(x), 200) k from unnest(p_keys) x where x is not null and btrim(x) <> '') q
  on conflict (admin_id, key) do update
    set dismissed_at = case when p_dismiss then coalesce(m.dismissed_at, now()) else m.dismissed_at end;
  get diagnostics n = row_count;
  return n;
end $$;

-- «Avisarle»: el admin puede cambiar el texto (entre 10 y 500 letras); el aviso llega al panel del profesional y por push
create or replace function public.admin_nudge_mp(p_provider bigint, p_body text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare p record; today text := to_char((now() at time zone 'America/Argentina/Buenos_Aires')::date, 'YYYY-MM-DD'); n int;
        msg text := nullif(btrim(regexp_replace(coalesce(p_body, ''), '[[:cntrl:]]', ' ', 'g')), '');
begin
  if not public.is_admin() then raise exception 'forbidden'; end if;
  if msg is not null and char_length(msg) not between 10 and 500 then raise exception 'bad_body'; end if;
  select id, status into p from public.providers where id = p_provider;
  if p.id is null or p.status <> 'active' then raise exception 'not_active'; end if;
  if public.provider_can_charge(p.id) then raise exception 'already_connected'; end if;
  insert into public.provider_notices (provider_id, kind, ref, body)
  values (p.id, 'mp_connect', 'aviso-' || today,
          coalesce(msg, 'TuTiempo te recuerda: conectá tu cuenta de Mercado Pago para cobrar las señas y recibir reservas online. Entrá a Perfil → Mercado Pago → Conectar.'))
  on conflict (provider_id, kind, ref) do nothing;
  get diagnostics n = row_count;
  return jsonb_build_object('sent', n > 0);
end $$;
create or replace function public.admin_nudge_mp(p_provider bigint) returns jsonb
language sql security definer set search_path = public as $$ select public.admin_nudge_mp(p_provider, null::text) $$;

revoke execute on function public.admin_alert_marks_get(), public.admin_alert_mark(text[], boolean),
  public.admin_nudge_mp(bigint, text), public.admin_nudge_mp(bigint) from public, anon;
grant execute on function public.admin_alert_marks_get(), public.admin_alert_mark(text[], boolean),
  public.admin_nudge_mp(bigint, text), public.admin_nudge_mp(bigint) to authenticated;

-- ===================== 20261103060000_aviso_tasas_mp.sql =====================
-- v2 · Profesional (3/11): el aviso de D30 cuando Mercado Pago cobra otro % que el del plazo ya no manda a "tu perfil
-- (Cobros)", que no tiene el plazo: ahora dice "Si tu cuenta tiene otras tasas, avisanos.". El caso ya queda en
-- "Para revisar" del admin (el pago sale con review_reasons = mp_cost_mismatch); acá solo cambia el texto.
-- Idempotente: confirm_payment_core se redefine igual que en 20261103030000 salvo el texto, y los avisos ya enviados
-- con el texto viejo se reescriben (no se borra ninguno).

create or replace function public.confirm_payment_core(p_booking_ids bigint[], p_payment_id text, p_amount int,
                                                       p_provider bigint, p_account bigint, p_fee_mp int, p_collector text,
                                                       p_raw jsonb, p_status_detail text)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare ids bigint[] := array(select distinct x from unnest(coalesce(p_booking_ids, '{}')) x where x is not null);
        pid bigint; acct bigint; uid uuid; nm text; due int; fee_exp int; pay_id bigint; r record;
        left_amt int := greatest(coalesce(p_amount, 0), 0); pay int; fee_part int; mpf_part int; short boolean; why text;
        mp_pct numeric; cost_exp int; cost_mp int; mp_id text; cur_term text; got_term text; new_term text;
        reasons text[] := '{}'; ok int := 0; back int := 0; first_ok bigint;
begin
  pid := coalesce(p_provider, (select min(provider_id) from public.bookings where id = any(ids)));
  acct := coalesce(p_account, (select id from public.mp_accounts where provider_id = pid and status = 'active'));
  -- lo que se debía: seña + comisión + costo de Mercado Pago (D30) de los turnos de ESTE prestador que vinieron en el pago
  select sum(deposit + client_fee + mp_fee - paid_wallet), sum(client_fee), min(client_id::text)::uuid, min(client_name), max(mp_fee_pct)
    into due, fee_exp, uid, nm, mp_pct
    from public.bookings where id = any(ids) and provider_id = pid and source = 'app';
  due := coalesce(due, 0); fee_exp := coalesce(fee_exp, 0);
  -- D30: la comisión de Mercado Pago esperada (% del plazo sobre el total) y la que informa (fee_details, mercadopago_fee).
  -- Solo se compara si al cliente se le sumó un costo de Mercado Pago (% del plazo > 0).
  if coalesce(mp_pct, 0) > 0 then cost_exp := round(due * mp_pct / 100); end if;
  select round(sum((f->>'amount')::numeric))::int into cost_mp
    from jsonb_array_elements(case when jsonb_typeof(p_raw->'fee_details') = 'array' then p_raw->'fee_details' else '[]'::jsonb end) f
   where f->>'type' = 'mercadopago_fee' and (f->>'amount') ~ '^[0-9]+(\.[0-9]+)?$';
  -- D30 (plazo automático): si la comisión que informa Mercado Pago es la de OTRO plazo de la tabla del admin (con o sin
  -- IVA, $2 de margen), ese es el plazo real de la cuenta: se le cambia al prestador (después del pago) y se le avisa.
  -- Si no es la de ningún plazo, el pago queda para revisar (como antes). Con todos los % en 0 no se detecta nada.
  if cost_mp is not null and due > 0 and pid is not null then
    cur_term := coalesce((select payout_term from public.provider_settings where provider_id = pid), 'instant');
    got_term := public.mp_term_match(due, cost_mp, cur_term);
    if got_term is not null and got_term <> cur_term then
      new_term := got_term;
    elsif got_term is null and cost_exp is not null then
      reasons := array_append(reasons, 'mp_cost_mismatch');
    end if;
  end if;
  if exists (select 1 from unnest(ids) x where not exists (select 1 from public.bookings b where b.id = x and b.provider_id = pid and b.source = 'app')) then
    reasons := array_append(reasons, 'other_provider');      -- turnos de otro prestador o que no existen: no se tocan
  end if;
  -- comisión: la que informa Mercado Pago tiene que ser la calculada por la base
  if fee_exp > 0 and p_fee_mp is null then reasons := array_append(reasons, 'fee_missing');
  elsif p_fee_mp is not null and p_fee_mp <> fee_exp then reasons := array_append(reasons, 'fee_mismatch'); end if;
  short := left_amt < due;                       -- D16: llegó menos → no se confirma nada y se devuelve todo
  if left_amt > due and due > 0 then reasons := array_append(reasons, 'amount_over'); end if;   -- D16: llegó más → se confirma y la diferencia se revisa

  insert into public.payments (mp_payment_id, provider_id, mp_account_id, collector_id, client_id, booking_ids, amount, fee_expected, fee_mp,
                               mp_status_detail, mp_cost, mp_cost_expected)
  values (p_payment_id, pid, acct, left(p_collector, 40), uid, ids, left_amt, fee_exp, p_fee_mp, left(p_status_detail, 60), cost_mp, cost_exp)
  returning id into pay_id;
  perform public.payment_log(pay_id, p_raw);

  for r in select * from public.bookings where id = any(ids) and provider_id = pid and source = 'app' order by starts_at for update loop
    pay := least(left_amt, r.deposit + r.client_fee + r.mp_fee - r.paid_wallet); left_amt := left_amt - pay;
    fee_part := least(pay, r.client_fee);
    mpf_part := least(pay - fee_part, r.mp_fee);   -- D30: lo que se sumó por Mercado Pago (no es del prestador ni de TuTiempo)
    why := null;
    if short then
      why := 'amount_short';
    elsif r.status not in ('hold', 'expired') or r.payment_id is not null then
      why := 'booking_unavailable';             -- cancelado (por el prestador, un bloqueo, una baja) o ya pagado por otro pago
    elsif r.starts_at <= now() then
      why := 'booking_past';                    -- D29: el pago llegó cuando el turno ya había empezado: se devuelve
    else
      begin
        update public.bookings set status = 'confirmed', hold_expires_at = null, payment_id = pay_id,
               paid_mp = pay - fee_part - mpf_part, app_fee = fee_part, paid_mp_fee = mpf_part
         where id = r.id;
        ok := ok + 1; first_ok := coalesce(first_ok, r.id);
      exception when exclusion_violation then
        why := 'slot_taken';                     -- el hold venció y otro tomó el horario
      end;
    end if;
    insert into public.payment_bookings (payment_id, booking_id, amount, fee, result, reason)
    values (pay_id, r.id, pay, fee_part, case when why is null then 'confirmed' else 'refund' end, why);
    if why is not null and pay > 0 then
      if r.status in ('hold', 'expired') and r.payment_id is null then
        -- lo canceló el sistema, no el prestador: 'expired' con lo cobrado (el cliente ve que se le devuelve y por qué)
        update public.bookings set status = 'expired', hold_expires_at = null, payment_id = pay_id,
               paid_mp = pay - fee_part - mpf_part, app_fee = fee_part, paid_mp_fee = mpf_part
         where id = r.id;
      end if;
      perform public.refund_request(r.id, pay_id, pay, why);
      back := back + 1;
    end if;
  end loop;
  -- nada de este prestador en el pago: se devuelve todo lo cobrado (sin turno)
  if not exists (select 1 from public.payment_bookings where payment_id = pay_id) and left_amt > 0 then
    perform public.refund_request(null, pay_id, left_amt, 'unknown_booking');
    left_amt := 0;
  end if;

  update public.payments set
    outcome = case when cardinality(reasons) > 0 then 'review' when ok > 0 and back = 0 then 'confirmed' when ok > 0 then 'partial' else 'refund' end,
    review_reasons = reasons, updated_at = now()
   where id = pay_id;
  -- D30: el prestador se entera si Mercado Pago le cobró otro % que el del plazo de su perfil (con los dos números)
  if 'mp_cost_mismatch' = any(reasons) and pid is not null then
    select mp_payment_id into mp_id from public.payments where id = pay_id;
    insert into public.provider_notices (provider_id, kind, ref, body)
    values (pid, 'mp_cost', left('costo-' || mp_id, 40),
            'Mercado Pago te cobró ' || public.pct_txt(cost_mp * 100.0 / nullif(due, 0)) || '% (' || public.money_txt(cost_mp) ||
            ') en vez de ' || public.pct_txt(mp_pct) || '% (' || public.money_txt(cost_exp) || ') en el pago n° ' || mp_id ||
            '. Si tu cuenta tiene otras tasas, avisanos.')
    on conflict (provider_id, kind, ref) do update set body = excluded.body;
  end if;
  -- D30: el plazo detectado queda en el perfil del prestador (los próximos cobros ya salen con ese %) y se le avisa
  if new_term is not null then
    update public.provider_settings set payout_term = new_term where provider_id = pid;
    select mp_payment_id into mp_id from public.payments where id = pay_id;
    insert into public.provider_notices (provider_id, kind, ref, body)
    values (pid, 'mp_term', left('plazo-' || new_term || '-' || mp_id, 40),
            'Detectamos que tu cuenta de Mercado Pago acredita ' ||
            case new_term when 'instant' then 'al instante' when 'd10' then 'a 10 días' when 'd18' then 'a 18 días' else 'a 35 días' end ||
            case when public.mp_term_pct(new_term) < public.mp_term_pct(cur_term)
                 then '; desde ahora tus clientes pagan menos.'
                 else '; desde ahora el costo de Mercado Pago de tus cobros es el de ese plazo.' end ||
            ' Si no es así, cambialo en Horarios (Plazo de acreditación).')
    on conflict (provider_id, kind, ref) do nothing;
  end if;
  if ok > 0 then
    if uid is not null then perform public.link_client(pid, uid, nm); end if;
    perform public.notify_booking(first_ok, 'conf');
  end if;
  return jsonb_build_object('status', 'processed', 'payment', pay_id, 'confirmed', ok, 'refunded', back, 'review', reasons, 'extra', left_amt);
end $$;

update public.provider_notices
   set body = regexp_replace(body, ': revisá que el plazo de acreditación de tu perfil \(Cobros\) sea el mismo que el de tu cuenta de Mercado Pago\.$',
                             '. Si tu cuenta tiene otras tasas, avisanos.')
 where kind = 'mp_cost' and body like '%(Cobros)%';

-- ===================== 20261103070000_avisos_cliente.sql =====================
-- v2 · Cliente (3/11): "Avisos y mensajes de tus profesionales" en Mis turnos.
-- - Cada aviso lleva la acción que corresponde a lo que dice (ver el turno, dejar la reseña, ver el perfil): my_messages
--   devuelve también ref (el turno de conf, r24, r2, rev y cancel; el año de bday).
-- - El cliente borra un aviso (✕) o todos los leídos ("Borrar los leídos"). No se eliminan: quedan con dismissed_at y
--   dejan de salir en su lista. Así el límite diario de mensajes de cada profesional (send_client_messages cuenta los
--   que mandó en 24 h) sigue igual y no se pierde ningún dato.
-- Idempotente.

alter table public.client_messages add column if not exists dismissed_at timestamptz;

create or replace function public.my_messages() returns jsonb
language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(x order by x.created_at desc), '[]') from (
    select m.id, m.provider_id, p.name as provider_name, p.photo_path, p.hue, m.body, m.created_at,
           m.read_at is not null as read, m.kind, m.ref
    from public.client_messages m join public.providers p on p.id = m.provider_id
    where m.user_id = auth.uid() and m.dismissed_at is null
    order by m.created_at desc limit 50) x
$$;

-- p_ids: los avisos a borrar (hasta 100); null = todos los leídos. Solo los del cliente que llama.
create or replace function public.dismiss_messages(p_ids bigint[] default null) returns int
language plpgsql security definer set search_path = public as $$
declare n int;
begin
  if auth.uid() is null then raise exception 'not_authenticated'; end if;
  if p_ids is not null and cardinality(p_ids) > 100 then raise exception 'too_many'; end if;
  update public.client_messages set dismissed_at = now()
   where user_id = auth.uid() and dismissed_at is null
     and (case when p_ids is null then read_at is not null else id = any(p_ids) end);
  get diagnostics n = row_count;
  return n;
end $$;
revoke execute on function public.dismiss_messages(bigint[]) from public, anon;
grant execute on function public.dismiss_messages(bigint[]) to authenticated;

-- ===================== 20261104190000_seguidores.sql =====================
-- =====================================================================
-- TuTiempo · 4/11 · Bloque 3 · Seguidores
--   - "Ofrecer" de la Agenda llegaba a nadie: guardaba un texto en posts que nadie lee. Ahora offer_slot le deja a cada
--     seguidor un aviso en la app (client_messages kind 'offer', con el día y la hora del hueco y un botón para
--     reservar) y un push, que respeta "Recordatorios y avisos" (profiles.push_notices). No va por email.
--   - A un seguidor puntual (Clientes → Seguidores → "Ofrecer turno"): el mismo aviso, solo a esa persona.
--   - Límites (respuesta del 4/11): cada hueco se ofrece una sola vez a todos (y una vez a cada seguidor puntual), y por
--     día del prestador (hora de su ciudad) hasta 5 ofertas a todos y 10 a seguidores puntuales.
--   - provider_followers: la lista de quienes siguen al prestador, para la pestaña Seguidores. De cada persona, el
--     nombre de pila y la inicial del apellido ("Ana G."), la foto, desde cuándo lo sigue y, si ya es cliente, su ficha.
--     Nada más (ni email ni teléfono).
--   - my_messages devuelve también el horario ofrecido (slot) y la dirección del perfil (slug), para "Reservar".
--   - Trabajos → "Avisar a tus seguidores" (un mensaje libre) tampoco le llegaba a nadie (lo mismo: un insert en posts).
--     Ahora notify_followers lo guarda en posts y a cada seguidor le deja el aviso (kind 'news', con "Ver perfil") y un
--     push "Novedad de <negocio>" (respeta "Recordatorios y avisos"). Comparte el límite con las ofertas a todos: hasta 5
--     por día entre las dos. posts deja de aceptar inserts directos (así no se saltea el límite).
-- Idempotente y sin borrar datos.
-- =====================================================================

-- ---------- Ofertas de horarios ----------
create table if not exists public.slot_offers (
  id          bigint generated always as identity primary key,
  provider_id bigint not null references public.providers(id) on delete cascade,
  starts_at   timestamptz not null,
  ends_at     timestamptz not null,
  target_user uuid references auth.users(id) on delete cascade,   -- null = a todos los seguidores
  recipients  integer not null default 0 check (recipients >= 0),
  created_at  timestamptz not null default now(),
  check (ends_at > starts_at)
);
create unique index if not exists slot_offers_once on public.slot_offers (provider_id, starts_at) where target_user is null;
create unique index if not exists slot_offers_once_user on public.slot_offers (provider_id, starts_at, target_user) where target_user is not null;
create index if not exists slot_offers_recent on public.slot_offers (provider_id, created_at desc);
alter table public.slot_offers enable row level security;
revoke all on public.slot_offers from public, anon, authenticated;
-- el prestador ve las suyas (la Agenda marca "✓ Ofrecido"); se escriben solo con offer_slot
grant select on public.slot_offers to authenticated;
drop policy if exists slot_offers_owner on public.slot_offers;
create policy slot_offers_owner on public.slot_offers for select to authenticated
  using (provider_id = (select public.my_provider()));

-- el aviso al seguidor
alter table public.client_messages drop constraint if exists client_messages_kind_check;
alter table public.client_messages add constraint client_messages_kind_check
  check (kind in ('msg','conf','r24','r2','rev','bday','cancel','offer','news'));
alter table public.push_outbox drop constraint if exists push_outbox_kind_check;
alter table public.push_outbox add constraint push_outbox_kind_check
  check (kind in ('conf','r24','r2','rev','bday','cancel','new_booking','client_cancel','cobros','mp_reconnect','new_follower','offer','news'));

-- el push de una oferta se apaga con "Recordatorios y avisos", como los recordatorios
create or replace function public.push_optional(p_kind text) returns boolean
language sql immutable set search_path = public as $$ select p_kind in ('r24','r2','rev','bday','offer','news') $$;

-- "Ana G.": el nombre de pila y la inicial del apellido (la última palabra), con mayúscula
create or replace function public.follower_label(p_full text) returns text
language sql immutable set search_path = public as $$
  select case when first is null then 'Alguien'
              else upper(left(first, 1)) || substr(first, 2) || coalesce(' ' || upper(left(last, 1)) || '.', '') end
  from (select left(nullif(split_part(btrim(coalesce(p_full, '')), ' ', 1), ''), 30) as first,
               nullif(regexp_replace(btrim(coalesce(p_full, '')), '^.*\s', ''), btrim(coalesce(p_full, ''))) as last) x
$$;

-- ---------- Seguidores del prestador ----------
create or replace function public.provider_followers() returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'count', (select count(*) from public.follows where provider_id = public.my_provider()),
    'items', coalesce((select jsonb_agg(jsonb_build_object('id', x.user_id, 'name', x.label, 'photo', x.avatar_path,
                                                           'since', x.created_at, 'client', x.client_id)
                                        order by x.created_at desc)
                         from (select f.user_id, f.created_at, p.avatar_path, public.follower_label(p.full_name) as label,
                                      (select c.id from public.provider_clients c
                                        where c.provider_id = f.provider_id and c.user_id = f.user_id) as client_id
                                 from public.follows f left join public.profiles p on p.id = f.user_id
                                where f.provider_id = public.my_provider()
                                order by f.created_at desc limit 500) x), '[]'))
$$;

-- las novedades de hoy (posts) de un prestador, en el día de su ciudad
create or replace function public.follower_posts_today(p_pid bigint, p_tz text) returns int
language sql stable security definer set search_path = public as $$
  select count(*)::int from public.posts
   where provider_id = p_pid and (created_at at time zone p_tz)::date = (now() at time zone p_tz)::date
$$;

-- ---------- Ofrecer un hueco ----------
-- p_user null: a todos los seguidores; si no, a ese seguidor. Devuelve {id, sent}.
create or replace function public.offer_slot(p_starts timestamptz, p_ends timestamptz, p_user uuid default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare pid bigint := public.my_provider(); tz text; oid bigint; n int := 0; today int; cap int; msg text; lt timestamp; le timestamp;
begin
  if pid is null then raise exception 'not_provider'; end if;
  if p_starts is null or p_ends is null or p_ends <= p_starts or p_ends - p_starts > interval '14 hours'
     or p_starts > now() + interval '120 days' then
    raise exception 'bad_offer';
  end if;
  if p_starts <= now() then raise exception 'offer_past'; end if;
  -- el hueco tiene que seguir libre (ni turnos, ni reservas en pago, ni bloqueos)
  if exists (select 1 from public.bookings b where b.provider_id = pid and b.status in ('hold','confirmed','done')
               and b.during && tstzrange(p_starts, p_ends, '[)')) then
    raise exception 'offer_taken';
  end if;
  tz := coalesce(public.provider_tz(pid), 'America/Argentina/Buenos_Aires');
  -- de a una por prestador, para que los límites no se pasen con dos toques seguidos
  perform pg_advisory_xact_lock(hashtext('tt-offer'), pid::int);
  if p_user is null then
    if exists (select 1 from public.slot_offers where provider_id = pid and starts_at = p_starts and target_user is null) then
      raise exception 'offer_repeated';
    end if;
  else
    if not exists (select 1 from public.follows where provider_id = pid and user_id = p_user) then
      raise exception 'not_follower';
    end if;
    if exists (select 1 from public.slot_offers where provider_id = pid and starts_at = p_starts and target_user = p_user) then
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

  insert into public.slot_offers (provider_id, starts_at, ends_at, target_user) values (pid, p_starts, p_ends, p_user)
  returning id into oid;
  lt := p_starts at time zone tz;
  le := p_ends at time zone tz;
  msg := 'Tengo un turno libre el ' || (array['domingo','lunes','martes','miércoles','jueves','viernes','sábado'])[extract(dow from lt)::int + 1]
         || ' ' || to_char(lt, 'DD/MM') || ' de ' || to_char(lt, 'HH24:MI') || ' a ' || to_char(le, 'HH24:MI') || '. ¿Lo querés?';
  insert into public.client_messages (provider_id, user_id, kind, ref, body)
  select pid, f.user_id, 'offer', oid::text, msg
    from public.follows f
   where f.provider_id = pid and (p_user is null or f.user_id = p_user)
  on conflict do nothing;
  get diagnostics n = row_count;
  update public.slot_offers set recipients = n where id = oid;
  return jsonb_build_object('id', oid, 'sent', n);
end $$;

-- ---------- Push de los avisos del cliente ----------
create or replace function public.client_messages_push() returns trigger
language plpgsql security definer set search_path = public as $$
declare bid bigint; starts timestamptz;
begin
  if new.kind not in ('conf','r24','r2','rev','bday','cancel','offer','news') then return null; end if;
  if new.kind = 'news' then
    perform public.push_enqueue(new.user_id, 'news', 'message', new.id, null, now() + interval '2 days');
    return null;
  end if;
  if new.kind = 'offer' then
    -- la oferta vale hasta que empieza el horario
    select o.starts_at into starts from public.slot_offers o where o.id = new.ref::bigint;
    if starts is null then return null; end if;
    perform public.push_enqueue(new.user_id, 'offer', 'message', new.id, null, starts);
    return null;
  end if;
  if new.kind <> 'bday' and new.ref ~ '^[0-9]{1,18}$' then
    select id, starts_at into bid, starts from public.bookings where id = new.ref::bigint;
  end if;
  perform public.push_enqueue(new.user_id, new.kind, 'message', new.id, bid,
    -- un recordatorio vale hasta que empieza el turno; el resto, dos días
    case when new.kind in ('r24','r2') and starts is not null then starts else now() + interval '2 days' end);
  return null;
end $$;
drop trigger if exists client_messages_push on public.client_messages;
create trigger client_messages_push after insert on public.client_messages
  for each row execute function public.client_messages_push();

-- lo que la función de push manda (igual que antes, más la oferta: "Turno libre en <prestador>", al perfil ese día)
create or replace function public.push_due(p_limit int default 100)
returns table (id bigint, endpoint text, p256dh text, auth text, title text, body text, url text, tag text, ttl int, urgency text)
language plpgsql security definer set search_path = public as $$
declare r record; skip text; t text; b text; u text; who text; svc text; pname text; lt timestamp;
        b_status text; b_start timestamptz; b_pid bigint; b_svc text; b_client text;
        o_start timestamptz; o_pid bigint; o_slug text; o_body text;
begin
  for r in select o.id, o.kind, o.source, o.source_id, o.booking_id, o.expires_at, s.endpoint, s.p256dh, s.auth,
                  coalesce(pr.push_notices, true) as wants, coalesce(pr.push_bookings, true) as wants_bookings,
                  coalesce(pr.push_followers, true) as wants_followers
             from public.push_outbox o
             join public.push_subscriptions s on s.id = o.subscription_id
             left join public.profiles pr on pr.id = o.user_id
            where o.status = 'pending' and o.next_attempt_at <= now()
            order by o.next_attempt_at, o.id
            limit greatest(coalesce(p_limit, 100), 1)
            for update of o skip locked loop
    b_status := null; b_start := null; b_pid := null; b_svc := null; b_client := null;
    o_start := null; o_pid := null; o_slug := null; o_body := null;
    if r.booking_id is not null then
      select bb.status, bb.starts_at, bb.provider_id, bb.service_name, bb.client_name into b_status, b_start, b_pid, b_svc, b_client
        from public.bookings bb where bb.id = r.booking_id;
    end if;
    if r.kind = 'offer' then
      select so.starts_at, so.provider_id, p.slug, m.body into o_start, o_pid, o_slug, o_body
        from public.client_messages m
        join public.slot_offers so on so.id = m.ref::bigint
        join public.providers p on p.id = so.provider_id
       where m.id = r.source_id and m.kind = 'offer';
    end if;
    skip := case when (public.push_optional(r.kind) and not r.wants) or (public.push_booking_kind(r.kind) and not r.wants_bookings)
                   or (r.kind = 'new_follower' and not r.wants_followers) then 'opt_out'
                 when r.expires_at <= now() then 'stale'
                 when r.kind in ('conf','r24','r2','new_booking') and (b_status is distinct from 'confirmed' or b_start <= now()) then 'stale'
                 when r.kind = 'client_cancel' and (b_start is null or b_start <= now()) then 'stale'
                 when r.kind = 'offer' and (o_start is null or o_start <= now()) then 'stale'
            end;
    if skip is not null then
      update public.push_outbox set status = 'skipped', skip_reason = skip where push_outbox.id = r.id;
      continue;
    end if;
    t := null; b := null; u := null;
    if r.source = 'message' then
      select p.name into pname from public.client_messages m join public.providers p on p.id = m.provider_id where m.id = r.source_id;
      lt := b_start at time zone public.provider_tz(b_pid);
      case r.kind
        when 'conf' then t := 'Turno confirmado'; b := pname || ' · ' || public.push_when(b_start, b_pid);
        when 'r24'  then t := 'Mañana tenés turno'; b := pname || ' a las ' || to_char(lt, 'HH24:MI');
        when 'r2'   then t := 'Hoy a las ' || to_char(lt, 'HH24:MI') || ' tenés turno'; b := pname || coalesce(' · ' || nullif(b_svc, ''), '');
        when 'rev'  then t := '¿Qué tal tu turno?'; b := 'Contale a ' || pname || ' cómo te fue';
        when 'bday' then t := '¡Feliz cumpleaños!'; b := 'De parte de ' || pname;
        when 'offer' then t := 'Turno libre en ' || pname; b := o_body;
        when 'news' then t := 'Novedad de ' || pname; select m.body into b from public.client_messages m where m.id = r.source_id;
        else t := case when b_status = 'expired' then 'No pudimos confirmar tu turno' else 'Se canceló tu turno' end;
             b := pname || '. Abrí TuTiempo para ver el detalle.';
      end case;
      u := case when r.kind = 'news' then '/' || (select p.slug from public.client_messages m join public.providers p on p.id = m.provider_id where m.id = r.source_id)
                when r.kind = 'offer' then '/' || o_slug || '?dia=' || to_char(o_start at time zone public.provider_tz(o_pid), 'YYYY-MM-DD')
                when r.booking_id is not null and r.kind in ('conf','r24','r2','cancel','rev') then '/turno/' || r.booking_id
                else '/mis-turnos' end;
    elsif r.source = 'booking' then
      -- del cliente, solo el nombre de pila (sin apellido ni teléfono)
      who := left(coalesce(nullif(split_part(trim(b_client), ' ', 1), ''), 'Un cliente'), 30);
      svc := coalesce(nullif(b_svc, ''), 'Turno');
      t := case r.kind when 'new_booking' then 'Nueva reserva' else 'Se canceló una reserva' end;
      b := who || ' · ' || svc || ' · ' || public.push_when(b_start, b_pid);
      u := '/panel/agenda?dia=' || to_char(b_start at time zone public.provider_tz(b_pid), 'YYYY-MM-DD');
    else
      -- C06 (V8): un seguidor nuevo, con su nombre de pila (lo guarda el aviso; nada más). 4/11: a la pestaña Seguidores
      if r.kind = 'new_follower' then
        select n.body into b from public.provider_notices n where n.id = r.source_id;
        t := 'Nuevo seguidor'; b := left(coalesce(b, 'Alguien empezó a seguirte'), 120); u := '/panel/clientes?ver=seguidores';
      -- C41/C42 (V6): el aviso de TuTiempo para conectar Mercado Pago por primera vez ("Avisarle" en el admin)
      elsif r.kind = 'mp_reconnect' and (select n.kind from public.provider_notices n where n.id = r.source_id) = 'mp_connect' then
        t := 'Conectá Mercado Pago'; b := 'Sin Mercado Pago no podés cobrar señas ni recibir reservas online. Conectalo desde tu perfil.';
        u := '/panel/perfil';
      else
        t := case r.kind when 'mp_reconnect' then 'Volvé a conectar Mercado Pago' else 'Novedad en tus cobros' end;
        b := case r.kind when 'mp_reconnect' then 'Hoy no podés cobrar señas. Conectalo desde tu perfil.' else 'Abrí tu panel para ver el detalle.' end;
        u := case r.kind when 'mp_reconnect' then '/panel/perfil' else '/panel/agenda' end;
      end if;
    end if;
    if t is null or b is null then
      update public.push_outbox set status = 'skipped', skip_reason = 'stale' where push_outbox.id = r.id;
      continue;
    end if;
    update public.push_outbox set next_attempt_at = now() + interval '2 minutes' where push_outbox.id = r.id;
    id := r.id; endpoint := r.endpoint; p256dh := r.p256dh; auth := r.auth; title := left(t, 80); body := left(b, 160); url := u;
    -- los avisos de un mismo turno se reemplazan entre sí en la pantalla (el recordatorio pisa a la confirmación)
    tag := case when r.booking_id is not null then 'turno-' || r.booking_id else r.kind || '-' || r.source_id end;
    -- cuánto la guarda el servicio de push si el dispositivo está apagado: hasta que vence, y nunca después del turno
    ttl := greatest(60, least(2419200, extract(epoch from (least(r.expires_at, case when r.kind in ('conf','r24','r2','new_booking') then b_start end) - now()))::int));
    urgency := case when r.kind in ('conf','cancel','r2','new_booking','client_cancel','mp_reconnect') then 'high' else 'normal' end;
    return next;
  end loop;
end $$;

-- ---------- Avisos del cliente: el horario de la oferta ----------
create or replace function public.my_messages() returns jsonb
language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(x order by x.created_at desc), '[]') from (
    select m.id, m.provider_id, p.name as provider_name, p.photo_path, p.hue, m.body, m.created_at,
           m.read_at is not null as read, m.kind, m.ref, p.slug,
           case when m.kind = 'offer' then (select jsonb_build_object('starts', so.starts_at, 'ends', so.ends_at)
                                              from public.slot_offers so where so.id = m.ref::bigint) end as slot
    from public.client_messages m join public.providers p on p.id = m.provider_id
    where m.user_id = auth.uid() and m.dismissed_at is null
    order by m.created_at desc limit 50) x
$$;

-- ---------- Avisar a tus seguidores (Trabajos) ----------
create or replace function public.notify_followers(p_body text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare pid bigint := public.my_provider(); tz text; b text := btrim(regexp_replace(coalesce(p_body, ''), '[\x01-\x09\x0b-\x1f\x7f]', ' ', 'g'));
        post bigint; n int := 0; today int;
begin
  if pid is null then raise exception 'not_provider'; end if;
  if char_length(b) < 2 or char_length(b) > 400 then raise exception 'bad_message'; end if;
  tz := coalesce(public.provider_tz(pid), 'America/Argentina/Buenos_Aires');
  perform pg_advisory_xact_lock(hashtext('tt-offer'), pid::int);
  select count(*) into today from public.slot_offers
   where provider_id = pid and target_user is null and (created_at at time zone tz)::date = (now() at time zone tz)::date;
  if today + public.follower_posts_today(pid, tz) >= 5 then raise exception 'offer_limit'; end if;
  insert into public.posts (provider_id, body) values (pid, b) returning id into post;
  insert into public.client_messages (provider_id, user_id, kind, ref, body)
  select pid, f.user_id, 'news', post::text, b from public.follows f where f.provider_id = pid
  on conflict do nothing;
  get diagnostics n = row_count;
  return jsonb_build_object('id', post, 'sent', n);
end $$;
-- las novedades se mandan solo con notify_followers (con el límite)
revoke insert on public.posts from authenticated;
drop policy if exists posts_write on public.posts;

revoke execute on function public.provider_followers(), public.offer_slot(timestamptz, timestamptz, uuid), public.notify_followers(text) from public, anon;
grant execute on function public.provider_followers(), public.offer_slot(timestamptz, timestamptz, uuid), public.notify_followers(text) to authenticated;
revoke execute on function public.follower_posts_today(bigint, text) from public, anon, authenticated;
revoke execute on function public.follower_label(text) from public, anon, authenticated;
revoke execute on function public.push_due(int) from public, anon, authenticated;
grant execute on function public.push_due(int) to service_role;

-- ===================== 20261106150000_profesional_4_11.sql =====================
-- 4/11 · Bloque 4 (profesional). Idempotente, sin borrar datos.
--  1. Seña FIJA del 30% para todos (D06): deja de ser opcional y sale la opción de cobrar el total. Los profesionales que
--     ya existen pasan a 30% para las reservas nuevas; los turnos ya reservados mantienen lo que pagaron. Desde la app
--     (cualquier pedido con sesión) no se puede guardar otra seña: el trigger ps_fixed_deposit la vuelve a 30%.
--  2. Plazo de acreditación de Mercado Pago (D30): lo elige el profesional en Horarios. La detección después de cada pago
--     queda de respaldo: si la comisión es la de otro plazo, no lo cambia sola; el pago va a "Para revisar"
--     (mp_term_mismatch) y el profesional recibe un aviso con los dos plazos.
--  3. Ventas sin turno de un producto con cantidad (walkins.qty). El stock lo descuenta la app, como antes.
--  4. Resumen del mes: los gastos variables (lo que no es fijo ni compra de productos) van aparte de los fijos
--     (provider_month_summary; provider_month_breakdown queda como estaba para la app de antes).

-- 1 · seña fija del 30%
alter table public.provider_settings alter column pay_mode set default 'deposit';
alter table public.provider_settings alter column deposit_pct set default 30;
update public.provider_settings set pay_mode = 'deposit', deposit_pct = 30 where pay_mode <> 'deposit' or deposit_pct <> 30;

create or replace function public.ps_fixed_deposit() returns trigger
language plpgsql set search_path = public as $$
begin
  -- con sesión (la app, también a través de funciones de la base): siempre seña del 30%. Sin sesión (migraciones,
  -- tareas del servidor y las pruebas) se respeta lo que se escribe.
  if auth.uid() is not null then
    new.pay_mode := 'deposit';
    new.deposit_pct := 30;
  end if;
  return new;
end $$;
drop trigger if exists ps_fixed_deposit on public.provider_settings;
create trigger ps_fixed_deposit before insert or update on public.provider_settings
  for each row execute function public.ps_fixed_deposit();
revoke execute on function public.ps_fixed_deposit() from public, anon, authenticated;

-- 2 · plazo elegido por el profesional; la detección solo avisa
create or replace function public.term_txt(p_term text) returns text
language sql immutable set search_path = public as $$
  select case p_term when 'd10' then 'a 10 días' when 'd18' then 'a 18 días' when 'd35' then 'a 35 días' else 'al instante' end
$$;
revoke execute on function public.term_txt(text) from public, anon, authenticated;

create or replace function public.confirm_payment_core(p_booking_ids bigint[], p_payment_id text, p_amount int,
                                                       p_provider bigint, p_account bigint, p_fee_mp int, p_collector text,
                                                       p_raw jsonb, p_status_detail text)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare ids bigint[] := array(select distinct x from unnest(coalesce(p_booking_ids, '{}')) x where x is not null);
        pid bigint; acct bigint; uid uuid; nm text; due int; fee_exp int; pay_id bigint; r record;
        left_amt int := greatest(coalesce(p_amount, 0), 0); pay int; fee_part int; mpf_part int; short boolean; why text;
        mp_pct numeric; cost_exp int; cost_mp int; mp_id text; cur_term text; got_term text; new_term text;
        reasons text[] := '{}'; ok int := 0; back int := 0; first_ok bigint;
begin
  pid := coalesce(p_provider, (select min(provider_id) from public.bookings where id = any(ids)));
  acct := coalesce(p_account, (select id from public.mp_accounts where provider_id = pid and status = 'active'));
  -- lo que se debía: seña + comisión + costo de Mercado Pago (D30) de los turnos de ESTE prestador que vinieron en el pago
  select sum(deposit + client_fee + mp_fee - paid_wallet), sum(client_fee), min(client_id::text)::uuid, min(client_name), max(mp_fee_pct)
    into due, fee_exp, uid, nm, mp_pct
    from public.bookings where id = any(ids) and provider_id = pid and source = 'app';
  due := coalesce(due, 0); fee_exp := coalesce(fee_exp, 0);
  -- D30: la comisión de Mercado Pago esperada (% del plazo sobre el total) y la que informa (fee_details, mercadopago_fee).
  -- Solo se compara si al cliente se le sumó un costo de Mercado Pago (% del plazo > 0).
  if coalesce(mp_pct, 0) > 0 then cost_exp := round(due * mp_pct / 100); end if;
  select round(sum((f->>'amount')::numeric))::int into cost_mp
    from jsonb_array_elements(case when jsonb_typeof(p_raw->'fee_details') = 'array' then p_raw->'fee_details' else '[]'::jsonb end) f
   where f->>'type' = 'mercadopago_fee' and (f->>'amount') ~ '^[0-9]+(\.[0-9]+)?$';
  -- 4/11 · Bloque 4 (cambia el plazo automático de D30): el plazo lo elige el profesional en Horarios. Si la comisión que
  -- informa Mercado Pago es la de OTRO plazo de la tabla del admin (con o sin IVA, $2 de margen), ya no se le cambia
  -- solo: el pago queda para revisar (mp_term_mismatch) y se le avisa cuál parece ser el plazo de su cuenta. Si no es la
  -- de ningún plazo, para revisar como antes (mp_cost_mismatch). Con todos los % en 0 no se detecta nada.
  if cost_mp is not null and due > 0 and pid is not null then
    cur_term := coalesce((select payout_term from public.provider_settings where provider_id = pid), 'instant');
    got_term := public.mp_term_match(due, cost_mp, cur_term);
    if got_term is not null and got_term <> cur_term then
      new_term := got_term;
      reasons := array_append(reasons, 'mp_term_mismatch');
    elsif got_term is null and cost_exp is not null then
      reasons := array_append(reasons, 'mp_cost_mismatch');
    end if;
  end if;
  if exists (select 1 from unnest(ids) x where not exists (select 1 from public.bookings b where b.id = x and b.provider_id = pid and b.source = 'app')) then
    reasons := array_append(reasons, 'other_provider');      -- turnos de otro prestador o que no existen: no se tocan
  end if;
  -- comisión: la que informa Mercado Pago tiene que ser la calculada por la base
  if fee_exp > 0 and p_fee_mp is null then reasons := array_append(reasons, 'fee_missing');
  elsif p_fee_mp is not null and p_fee_mp <> fee_exp then reasons := array_append(reasons, 'fee_mismatch'); end if;
  short := left_amt < due;                       -- D16: llegó menos → no se confirma nada y se devuelve todo
  if left_amt > due and due > 0 then reasons := array_append(reasons, 'amount_over'); end if;   -- D16: llegó más → se confirma y la diferencia se revisa

  insert into public.payments (mp_payment_id, provider_id, mp_account_id, collector_id, client_id, booking_ids, amount, fee_expected, fee_mp,
                               mp_status_detail, mp_cost, mp_cost_expected)
  values (p_payment_id, pid, acct, left(p_collector, 40), uid, ids, left_amt, fee_exp, p_fee_mp, left(p_status_detail, 60), cost_mp, cost_exp)
  returning id into pay_id;
  perform public.payment_log(pay_id, p_raw);

  for r in select * from public.bookings where id = any(ids) and provider_id = pid and source = 'app' order by starts_at for update loop
    pay := least(left_amt, r.deposit + r.client_fee + r.mp_fee - r.paid_wallet); left_amt := left_amt - pay;
    fee_part := least(pay, r.client_fee);
    mpf_part := least(pay - fee_part, r.mp_fee);   -- D30: lo que se sumó por Mercado Pago (no es del prestador ni de TuTiempo)
    why := null;
    if short then
      why := 'amount_short';
    elsif r.status not in ('hold', 'expired') or r.payment_id is not null then
      why := 'booking_unavailable';             -- cancelado (por el prestador, un bloqueo, una baja) o ya pagado por otro pago
    elsif r.starts_at <= now() then
      why := 'booking_past';                    -- D29: el pago llegó cuando el turno ya había empezado: se devuelve
    else
      begin
        update public.bookings set status = 'confirmed', hold_expires_at = null, payment_id = pay_id,
               paid_mp = pay - fee_part - mpf_part, app_fee = fee_part, paid_mp_fee = mpf_part
         where id = r.id;
        ok := ok + 1; first_ok := coalesce(first_ok, r.id);
      exception when exclusion_violation then
        why := 'slot_taken';                     -- el hold venció y otro tomó el horario
      end;
    end if;
    insert into public.payment_bookings (payment_id, booking_id, amount, fee, result, reason)
    values (pay_id, r.id, pay, fee_part, case when why is null then 'confirmed' else 'refund' end, why);
    if why is not null and pay > 0 then
      if r.status in ('hold', 'expired') and r.payment_id is null then
        -- lo canceló el sistema, no el prestador: 'expired' con lo cobrado (el cliente ve que se le devuelve y por qué)
        update public.bookings set status = 'expired', hold_expires_at = null, payment_id = pay_id,
               paid_mp = pay - fee_part - mpf_part, app_fee = fee_part, paid_mp_fee = mpf_part
         where id = r.id;
      end if;
      perform public.refund_request(r.id, pay_id, pay, why);
      back := back + 1;
    end if;
  end loop;
  -- nada de este prestador en el pago: se devuelve todo lo cobrado (sin turno)
  if not exists (select 1 from public.payment_bookings where payment_id = pay_id) and left_amt > 0 then
    perform public.refund_request(null, pay_id, left_amt, 'unknown_booking');
    left_amt := 0;
  end if;

  update public.payments set
    outcome = case when cardinality(reasons) > 0 then 'review' when ok > 0 and back = 0 then 'confirmed' when ok > 0 then 'partial' else 'refund' end,
    review_reasons = reasons, updated_at = now()
   where id = pay_id;
  -- D30: el prestador se entera si Mercado Pago le cobró otro % que el del plazo de su perfil (con los dos números)
  if 'mp_cost_mismatch' = any(reasons) and pid is not null then
    select mp_payment_id into mp_id from public.payments where id = pay_id;
    insert into public.provider_notices (provider_id, kind, ref, body)
    values (pid, 'mp_cost', left('costo-' || mp_id, 40),
            'Mercado Pago te cobró ' || public.pct_txt(cost_mp * 100.0 / nullif(due, 0)) || '% (' || public.money_txt(cost_mp) ||
            ') en vez de ' || public.pct_txt(mp_pct) || '% (' || public.money_txt(cost_exp) || ') en el pago n° ' || mp_id ||
            '. Si tu cuenta tiene otras tasas, avisanos.')
    on conflict (provider_id, kind, ref) do update set body = excluded.body;
  end if;
  -- 4/11: el plazo que parece tener su cuenta NO se cambia solo: se le avisa (con los dos plazos) para que lo revise
  if new_term is not null then
    select mp_payment_id into mp_id from public.payments where id = pay_id;
    insert into public.provider_notices (provider_id, kind, ref, body)
    values (pid, 'mp_term', left('plazo-' || new_term || '-' || mp_id, 40),
            'Mercado Pago te cobró la comisión de acreditar ' || public.term_txt(new_term) || ' (' || public.money_txt(cost_mp) ||
            ') y en Horarios tenés elegido ' || public.term_txt(cur_term) || ' (pago n° ' || mp_id || '). Si tu cuenta de ' ||
            'Mercado Pago acredita ' || public.term_txt(new_term) || ', cambiá el plazo en Horarios: así tus clientes pagan lo que corresponde.')
    on conflict (provider_id, kind, ref) do nothing;
  end if;
  if ok > 0 then
    if uid is not null then perform public.link_client(pid, uid, nm); end if;
    perform public.notify_booking(first_ok, 'conf');
  end if;
  return jsonb_build_object('status', 'processed', 'payment', pay_id, 'confirmed', ok, 'refunded', back, 'review', reasons, 'extra', left_amt);
end $$;

-- 3 · cantidad en las ventas sin turno (null: una unidad, como las ventas de antes)
alter table public.walkins add column if not exists qty integer;
alter table public.walkins drop constraint if exists walkins_qty_check;
alter table public.walkins add constraint walkins_qty_check check (qty is null or qty between 1 and 999);

-- 4 · resumen del mes con los gastos variables aparte (función nueva: la de antes no cambia lo que devuelve)
create or replace function public.provider_month_summary(p_year int)
returns table (month int, app int, man int, walk int, prod int, exp_fixed int, exp_products int, exp_variable int)
language sql stable security definer set search_path = public as $$
  with f as (select * from public.provider_finance(make_date(p_year,1,1), make_date(p_year,12,31))),
  e as (select extract(month from x.spent_on)::int as em, x.category, x.amount, x.fixed_id is not null as fixed from public.expenses x
        where x.provider_id = public.my_provider() and extract(year from x.spent_on) = p_year)
  select m,
    coalesce((select sum(f.app)::int from f where extract(month from f.day) = m), 0),
    coalesce((select sum(f.man)::int from f where extract(month from f.day) = m), 0),
    coalesce((select sum(f.walk)::int from f where extract(month from f.day) = m), 0),
    coalesce((select sum(f.prod)::int from f where extract(month from f.day) = m), 0),
    coalesce((select sum(e.amount)::int from e where e.em = m and e.category <> 'Productos' and e.fixed), 0),
    coalesce((select sum(e.amount)::int from e where e.em = m and e.category = 'Productos'), 0),
    coalesce((select sum(e.amount)::int from e where e.em = m and e.category <> 'Productos' and not e.fixed), 0)
  from generate_series(1,12) m
$$;
revoke execute on function public.provider_month_summary(int) from public, anon;
grant execute on function public.provider_month_summary(int) to authenticated;

-- ===================== 20261106180000_verificacion_prueba.sql =====================
-- Despliegue automático a prueba (docs/10): el informe que lee la verificación ("Verificar prueba" en GitHub Actions).
-- Una sola función de lectura, security definer: los montos de la reserva que hizo la verificación (con lo que tendrían
-- que dar según la seña fija y las comisiones), el estado de las tareas programadas, lo que respondieron las Edge
-- Functions llamadas por el cron y la última migración aplicada. Nadie la puede llamar desde la app: solo el usuario
-- tt_verificador, que se crea a mano en el proyecto de prueba y recibe el permiso aparte (docs/10, paso 2).
-- Idempotente; no toca datos.

create or replace function public.verificacion_prueba(p_booking bigint default null)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  out jsonb := jsonb_build_object('ahora', now());
  b record; com numeric; parts int[]; dep int; x jsonb;
begin
  -- la reserva de la verificación: lo guardado y lo esperado (seña fija sobre el precio y charge_parts)
  if p_booking is not null then
    select bk.id, bk.status, bk.source, bk.price, bk.deposit, bk.client_fee, bk.mp_fee, bk.mp_fee_pct::float as mp_pct,
           ps.deposit_pct, ps.payout_term,
           exists (select 1 from public.mp_checkouts c where bk.id = any(c.booking_ids)) as checkout
      into b
      from public.bookings bk left join public.provider_settings ps on ps.provider_id = bk.provider_id
     where bk.id = p_booking;
    if found then
      com := coalesce((select deposit_commission_pct from public.app_settings limit 1), 0);
      dep := round(b.price * b.deposit_pct / 100.0);
      parts := public.charge_parts(dep, b.price, com, b.mp_pct::numeric);
      out := out || jsonb_build_object('reserva', jsonb_build_object(
        'id', b.id, 'estado', b.status, 'origen', b.source, 'precio', b.price, 'sena_pct', b.deposit_pct, 'plazo', b.payout_term,
        'sena', b.deposit, 'comision', b.client_fee, 'costo_mp', b.mp_fee, 'mp_pct', b.mp_pct, 'cobro_abierto', b.checkout,
        'esperado', jsonb_build_object('sena', dep, 'comision', parts[1], 'costo_mp', parts[2], 'total', parts[3]),
        'comision_pct', com));
    end if;
  end if;
  -- tareas programadas (pg_cron): la última corrida de cada una
  if to_regclass('cron.job') is not null and to_regclass('cron.job_run_details') is not null then
    execute $q$
      select coalesce(jsonb_agg(jsonb_build_object('tarea', j.jobname, 'activa', j.active, 'cron', j.schedule,
               'estado', d.status, 'fin', d.end_time, 'mensaje', left(d.return_message, 200)) order by j.jobname), '[]')
        from cron.job j
        left join lateral (select status, end_time, return_message from cron.job_run_details r
                            where r.jobid = j.jobid order by r.runid desc limit 1) d on true
    $q$ into x;
    out := out || jsonb_build_object('tareas', x);
  end if;
  -- lo que respondieron las Edge Functions llamadas por las tareas (pg_net), las últimas 2 horas, por código
  if to_regclass('net._http_response') is not null then
    execute $q$
      select coalesce(jsonb_object_agg(k, n), '{}') from (
        select case when timed_out then 'sin_respuesta' when status_code is null then 'error' else status_code::text end k, count(*) n
          from net._http_response where created > now() - interval '2 hours' group by 1) t
    $q$ into x;
    out := out || jsonb_build_object('funciones', x);
  end if;
  -- la última migración aplicada con la CLI (supabase db push)
  if to_regclass('supabase_migrations.schema_migrations') is not null then
    execute 'select to_jsonb(max(version)) from supabase_migrations.schema_migrations' into x;
    out := out || jsonb_build_object('migracion', x);
  end if;
  return out;
end $$;

revoke execute on function public.verificacion_prueba(bigint) from public, anon, authenticated;

-- ===================== 20261106200000_bloques_5_6.sql =====================
-- 7/11 · Bloques 5 y 6 (docs/01: D10, D24, D25). Idempotente; no borra datos.
--
-- Bloque 5 · cliente: el recordatorio de 2 h antes del turno y el saludo de cumpleaños dejan de mandarse, para todos
-- (en la app, por email y por notificación). Queda el recordatorio del día anterior (r24). Los avisos viejos de esos
-- tipos, las plantillas de cada profesional y el cumpleaños de sus clientes quedan en la base; lo que estaba en la cola
-- sin mandar se marca como salteado.
--
-- Bloque 6 · admin: las fotos del DNI se borran en el momento en que el admin verifica al profesional (ya no a los 30
-- días). Las borra la misma Edge Function dni-cleanup, con la API de Storage. Lo demás de D24 sigue igual (alta sin
-- aprobar: 90 días después de la última foto; baja: en el momento; verificado sin fecha, de antes del 2b: las conserva).

-- ---------- Bloque 5: solo el recordatorio del día anterior ----------
create or replace function public.send_scheduled_notices() returns int
language plpgsql security definer set search_path = public as $$
declare r record; n int := 0;
begin
  for r in select b.id from public.bookings b
           where b.source = 'app' and b.status = 'confirmed' and b.client_id is not null
             and b.starts_at > now() + interval '2 hours' and b.starts_at <= now() + interval '24 hours' and b.created_at < b.starts_at - interval '24 hours'
             and not exists (select 1 from public.client_messages m where m.provider_id = b.provider_id and m.user_id = b.client_id and m.kind = 'r24' and m.ref = b.id::text)
           limit 5000 loop
    perform public.notify_booking(r.id, 'r24'); n := n + 1;
  end loop;
  -- 7/11 · Bloque 5: sin el recordatorio de 2 h (r2) ni el saludo de cumpleaños (bday)
  return n;
end $$;
revoke execute on function public.send_scheduled_notices() from public, anon, authenticated;

-- lo que quedó en la cola sin mandar
update public.email_outbox set status = 'skipped', skip_reason = 'stale'
 where status = 'pending' and kind in ('r2', 'bday');
update public.push_outbox set status = 'skipped', skip_reason = 'stale'
 where status = 'pending' and kind in ('r2', 'bday');

-- ---------- Bloque 6: las fotos del DNI se borran al verificar ----------
create or replace function public.dni_photos_due(p_limit int default 100)
returns table (folder text, reason text, paths text[])
language sql stable security definer set search_path = public as $$
  with files as (
    select split_part(o.name, '/', 1) as folder, o.name, o.created_at
      from storage.objects o where o.bucket_id = 'dni'
  ), owner_of as (
    select f.folder, max(f.created_at) as last_upload, lp.id as provider_id, lp.dni_verified, lp.dni_verified_at
      from files f
      left join lateral (
        select p.id, p.dni_verified, pp.dni_verified_at
          from public.providers p left join public.provider_private pp on pp.provider_id = p.id
         where p.owner_id::text = f.folder and p.status <> 'deleted'
         order by p.created_at desc limit 1) lp on true
     group by f.folder, lp.id, lp.dni_verified, lp.dni_verified_at
  ), due as (
    select f.folder, f.name,
           case
             -- baja: la carpeta ya no es de ningún prestador (provider_teardown deja owner_id en null)
             when w.provider_id is null then 'baja'
             -- verificado (con fecha): en el momento (7/11 · Bloque 6; antes, a los 30 días). Sin fecha, de antes del 2b,
             -- no: necesita las fotos para reactivarse
             when w.dni_verified and w.dni_verified_at is not null then 'verificado'
             -- sin aprobar: 90 días desde la última foto subida
             when not w.dni_verified and w.last_upload <= now() - interval '90 days' then 'sin_aprobar'
           end as reason
      from files f join owner_of w on w.folder = f.folder
  )
  select d.folder, d.reason, array_agg(d.name order by d.name)
    from due d where d.reason is not null
   group by d.folder, d.reason
   order by d.folder, d.reason
   limit greatest(coalesce(p_limit, 100), 1)
$$;
revoke execute on function public.dni_photos_due(int) from public, anon, authenticated;
grant execute on function public.dni_photos_due(int) to service_role;

-- al verificar (admin_set_provider deja dni_verified_at), se pide el borrado ya, igual que en la baja. pg_net manda el
-- pedido después del commit, así que dni-cleanup ve al profesional verificado. Si algo falla acá, la verificación sigue
-- igual y la tarea diaria (tt-dni-cleanup) las borra después.
create or replace function public.provider_verified_dni() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if exists (select 1 from pg_proc f join pg_namespace n on n.oid = f.pronamespace where n.nspname = 'net' and f.proname = 'http_post') then
    begin
      perform public.run_dni_cleanup();
    exception when others then
      raise warning 'provider_verified_dni: no se pudo pedir el borrado de las fotos (%): queda para la tarea diaria', sqlerrm;
    end;
  end if;
  return null;
end $$;
drop trigger if exists provider_verified_dni on public.provider_private;
create trigger provider_verified_dni after update of dni_verified_at on public.provider_private
  for each row when (new.dni_verified_at is not null and old.dni_verified_at is null)
  execute function public.provider_verified_dni();
revoke execute on function public.provider_verified_dni() from public, anon, authenticated;

-- ===================== 20261106210000_feriados.sql =====================
-- 7/11 · Punto 4: feriados (docs/09, D39). Idempotente; no borra datos.
--
-- Qué feriados: los nacionales (inamovibles y trasladables) y los días no laborables con fines turísticos (puentes).
-- No entran los provinciales ni los municipales.
-- De dónde: la Edge Function holidays-sync trae la lista oficial del año en curso y del siguiente de una fuente pública
-- (ArgentinaDatos) una vez por semana y la guarda acá. El admin la revisa y confirma una vez por año (panel → Comisión →
-- Feriados); si la fuente falla, la carga o la corrige a mano. Los profesionales ven solo los años confirmados.
-- Qué pasa: si el profesional no elige, el feriado queda abierto (como cualquier día). Siete días antes le llega un aviso
-- (en la campanita y por notificación): «El lunes 24/11 es feriado (…). ¿Abrís?», con Abro / Cierro. Cierro usa el
-- mismo bloqueo de días de Horarios (block_days): nadie reserva y los turnos de ese día se cancelan con el mismo aviso.

-- ---------- Tablas ----------
create table if not exists public.holidays (
  day        date primary key,
  name       text not null check (char_length(name) between 1 and 80),
  kind       text not null check (kind in ('inamovible','trasladable','puente')),
  source     text not null default 'api' check (source in ('api','admin')),
  updated_at timestamptz not null default now()
);
create table if not exists public.holiday_years (
  year           int primary key check (year between 2020 and 2100),
  fetched_at     timestamptz,
  fetch_error    text check (char_length(fetch_error) <= 300),
  fetched_count  int,
  -- la fuente trajo algo distinto después de confirmar el año (un traslado por decreto, por ejemplo): el admin lo revisa
  source_changed boolean not null default false,
  confirmed_at   timestamptz,
  confirmed_by   uuid references auth.users(id) on delete set null
);
create table if not exists public.provider_holidays (
  provider_id bigint not null references public.providers(id) on delete cascade,
  day         date not null,
  open        boolean not null,
  decided_at  timestamptz not null default now(),
  primary key (provider_id, day)
);
-- cerradas por defecto: se leen y se escriben solo con las funciones de abajo (provider_holidays, además, la ve su dueño)
alter table public.holidays enable row level security;
alter table public.holiday_years enable row level security;
alter table public.provider_holidays enable row level security;
revoke all on public.holidays, public.holiday_years, public.provider_holidays from public, anon, authenticated;
grant select on public.provider_holidays to authenticated;
grant select on public.holidays, public.holiday_years, public.provider_holidays to service_role;
drop policy if exists provider_holidays_read on public.provider_holidays;
create policy provider_holidays_read on public.provider_holidays for select to authenticated
  using (provider_id = (select public.my_provider()));

-- "lunes 24/11"
create or replace function public.holiday_label(p_day date) returns text
language sql immutable set search_path = public as $$
  select (array['domingo','lunes','martes','miércoles','jueves','viernes','sábado'])[extract(dow from p_day)::int + 1]
         || ' ' || to_char(p_day, 'DD/MM')
$$;

-- ---------- Lo que trae holidays-sync ----------
-- p_rows: la lista de la fuente ([{fecha, tipo, nombre}]). Solo entran los tipos de arriba y las fechas de ese año.
-- Año sin confirmar: se reemplaza lo que vino de la fuente (lo cargado a mano por el admin queda). Año confirmado: no se
-- toca nada; si la fuente cambió, queda marcado para que el admin lo revise.
create or replace function public.holidays_sync_save(p_year int, p_rows jsonb, p_error text default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare y record; n int := 0; changed boolean := false; rows jsonb;
begin
  if p_year is null or p_year < 2020 or p_year > 2100 then raise exception 'bad_year'; end if;
  insert into public.holiday_years (year) values (p_year) on conflict do nothing;
  if p_error is not null then
    update public.holiday_years set fetched_at = now(), fetch_error = left(p_error, 300) where year = p_year;
    return jsonb_build_object('year', p_year, 'error', left(p_error, 300));
  end if;
  if jsonb_typeof(p_rows) is distinct from 'array' then raise exception 'bad_rows'; end if;
  -- la lista limpia: [{day, name, kind}], una por fecha
  select coalesce(jsonb_agg(jsonb_build_object('day', d, 'name', nm, 'kind', k) order by d), '[]') into rows from (
    select distinct on (x.d) x.d, left(btrim(regexp_replace(coalesce(r->>'nombre', ''), '[[:cntrl:]<>]', '', 'g')), 80) as nm, x.k
      from jsonb_array_elements(p_rows) r
      cross join lateral (select case when (r->>'fecha') ~ '^\d{4}-\d{2}-\d{2}$' then (r->>'fecha')::date end as d,
                                 lower(btrim(coalesce(r->>'tipo', ''))) as k) x
     where x.d is not null and extract(year from x.d) = p_year and x.k in ('inamovible','trasladable','puente')
       and btrim(regexp_replace(coalesce(r->>'nombre', ''), '[[:cntrl:]<>]', '', 'g')) <> ''
     order by x.d) s;
  n := jsonb_array_length(rows);
  select * into y from public.holiday_years where year = p_year for update;
  if y.confirmed_at is null then
    if n > 0 then
      delete from public.holidays h
       where extract(year from h.day) = p_year and h.source = 'api'
         and not exists (select 1 from jsonb_to_recordset(rows) i(day date, name text, kind text) where i.day = h.day);
      insert into public.holidays (day, name, kind, source, updated_at)
      select i.day, i.name, i.kind, 'api', now() from jsonb_to_recordset(rows) i(day date, name text, kind text)
      on conflict (day) do update set name = excluded.name, kind = excluded.kind, updated_at = now()
       where holidays.source = 'api' and (holidays.name, holidays.kind) is distinct from (excluded.name, excluded.kind);
    end if;
  else
    changed := n > 0 and exists (
      (select i.day, i.name, i.kind from jsonb_to_recordset(rows) i(day date, name text, kind text)
       except select hh.day, hh.name, hh.kind from public.holidays hh where extract(year from hh.day) = p_year)
      union all
      (select hh.day, hh.name, hh.kind from public.holidays hh where extract(year from hh.day) = p_year and hh.source = 'api'
       except select i.day, i.name, i.kind from jsonb_to_recordset(rows) i(day date, name text, kind text)));
  end if;
  update public.holiday_years set fetched_at = now(), fetch_error = case when n = 0 then 'la fuente no trajo feriados de ese año' end,
         fetched_count = n, source_changed = source_changed or changed
   where year = p_year;
  return jsonb_build_object('year', p_year, 'count', n, 'confirmed', y.confirmed_at is not null, 'changed', changed);
end $$;

-- llamar a holidays-sync (cron semanal y botón del admin), con la URL y la clave del cron de Vault, como run_dni_cleanup
create or replace function public.run_holidays_sync() returns bigint
language plpgsql security definer set search_path = public as $$
declare url text; key text;
begin
  select decrypted_secret into url from vault.decrypted_secrets where name = 'tt_project_url';
  select decrypted_secret into key from vault.decrypted_secrets where name = 'tt_cron_secret';
  if coalesce(url, '') = '' or coalesce(key, '') = '' then
    raise warning 'run_holidays_sync: faltan tt_project_url o tt_cron_secret en Vault (ver docs/02)';
    return null;
  end if;
  return net.http_post(
    url := rtrim(url, '/') || '/functions/v1/holidays-sync',
    headers := jsonb_build_object('Authorization', 'Bearer ' || key, 'Content-Type', 'application/json'),
    body := '{}'::jsonb,
    timeout_milliseconds := 30000);
end $$;

-- ---------- Admin: revisar, corregir y confirmar ----------
create or replace function public.admin_holidays() returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare cy int := extract(year from (now() at time zone 'America/Argentina/Buenos_Aires'))::int;
begin
  if not public.is_admin() then raise exception 'forbidden'; end if;
  return (select coalesce(jsonb_agg(jsonb_build_object(
      'year', g.y,
      'fetched_at', hy.fetched_at, 'fetch_error', hy.fetch_error, 'fetched_count', hy.fetched_count,
      'source_changed', coalesce(hy.source_changed, false), 'confirmed_at', hy.confirmed_at,
      'days', (select coalesce(jsonb_agg(jsonb_build_object('day', h.day, 'name', h.name, 'kind', h.kind, 'source', h.source) order by h.day), '[]')
                 from public.holidays h where extract(year from h.day) = g.y)) order by g.y), '[]')
    from generate_series(cy, cy + 1) g(y) left join public.holiday_years hy on hy.year = g.y);
end $$;

create or replace function public.admin_holiday_save(p_day date, p_name text, p_kind text) returns void
language plpgsql security definer set search_path = public as $$
declare nm text := left(btrim(regexp_replace(coalesce(p_name, ''), '[[:cntrl:]<>]', '', 'g')), 80);
begin
  if not public.is_admin() then raise exception 'forbidden'; end if;
  if p_day is null or extract(year from p_day) < 2020 or extract(year from p_day) > 2100 then raise exception 'bad_day'; end if;
  if nm = '' then raise exception 'bad_name'; end if;
  if p_kind not in ('inamovible','trasladable','puente') then raise exception 'bad_kind'; end if;
  insert into public.holiday_years (year) values (extract(year from p_day)::int) on conflict do nothing;
  insert into public.holidays (day, name, kind, source, updated_at) values (p_day, nm, p_kind, 'admin', now())
  on conflict (day) do update set name = excluded.name, kind = excluded.kind, source = 'admin', updated_at = now();
end $$;

create or replace function public.admin_holiday_delete(p_day date) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'forbidden'; end if;
  delete from public.holidays where day = p_day;
end $$;

-- confirmar el año: desde ahí los profesionales lo ven (y les llegan los avisos)
create or replace function public.admin_holidays_confirm(p_year int) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'forbidden'; end if;
  if not exists (select 1 from public.holidays where extract(year from day) = p_year) then raise exception 'no_holidays'; end if;
  insert into public.holiday_years (year) values (p_year) on conflict do nothing;
  update public.holiday_years set confirmed_at = now(), confirmed_by = auth.uid(), source_changed = false where year = p_year;
end $$;

-- "Traer de nuevo" desde la fuente (la respuesta llega a los pocos segundos: el panel vuelve a pedir la lista)
create or replace function public.admin_holidays_fetch() returns boolean
language plpgsql security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'forbidden'; end if;
  return public.run_holidays_sync() is not null;
end $$;

-- ---------- El profesional ----------
-- los próximos feriados de los años confirmados (hasta un año), con lo que eligió y si ese día atiende
create or replace function public.my_holidays() returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare pid bigint := public.my_provider(); tz text; today date;
begin
  if pid is null then return '[]'; end if;
  tz := coalesce(public.provider_tz(pid), 'America/Argentina/Buenos_Aires'); today := (now() at time zone tz)::date;
  return (select coalesce(jsonb_agg(jsonb_build_object(
      'day', h.day, 'name', h.name, 'kind', h.kind, 'open', ph.open,
      'works', exists (select 1 from public.provider_hours ph2 where ph2.provider_id = pid and ph2.dow = extract(dow from h.day)::int)) order by h.day), '[]')
    from public.holidays h
    join public.holiday_years hy on hy.year = extract(year from h.day)::int and hy.confirmed_at is not null
    left join public.provider_holidays ph on ph.provider_id = pid and ph.day = h.day
   where h.day >= today and h.day <= today + 366);
end $$;

-- Abro / Cierro. Cierro bloquea ese día con block_days (y devuelve lo mismo: los turnos cancelados para llamar a cada
-- cliente); Abro, si antes lo había cerrado desde acá, lo desbloquea (los turnos que se cancelaron siguen cancelados).
create or replace function public.holiday_decide(p_day date, p_open boolean) returns jsonb
language plpgsql security definer set search_path = public as $$
declare pid bigint := public.my_provider(); tz text; h record; prev boolean; res jsonb := '{}';
begin
  if pid is null then raise exception 'not_provider'; end if;
  if p_open is null then raise exception 'bad_choice'; end if;
  tz := coalesce(public.provider_tz(pid), 'America/Argentina/Buenos_Aires');
  select hl.day, hl.name into h from public.holidays hl
    join public.holiday_years hy on hy.year = extract(year from hl.day)::int and hy.confirmed_at is not null
   where hl.day = p_day;
  if h.day is null then raise exception 'not_holiday'; end if;
  if h.day < (now() at time zone tz)::date then raise exception 'past_days'; end if;
  select open into prev from public.provider_holidays where provider_id = pid and day = p_day;
  if p_open then
    if prev is false then
      delete from public.bookings where provider_id = pid and source = 'block' and coalesce(service_name, '') like '🏖️ Feriado%'
         and starts_at >= p_day::timestamp at time zone tz and starts_at < (p_day + 1)::timestamp at time zone tz;
    end if;
  else
    res := public.block_days(p_day, p_day, 'Feriado: ' || h.name);
  end if;
  insert into public.provider_holidays (provider_id, day, open, decided_at) values (pid, p_day, p_open, now())
  on conflict (provider_id, day) do update set open = excluded.open, decided_at = now();
  update public.provider_notices set read_at = coalesce(read_at, now()) where provider_id = pid and kind = 'holiday' and ref = p_day::text;
  return res || jsonb_build_object('day', p_day, 'open', p_open);
end $$;

-- ---------- El aviso, 7 días antes ----------
alter table public.provider_notices drop constraint if exists provider_notices_kind_check;
alter table public.provider_notices add constraint provider_notices_kind_check
  check (kind in ('mp_refunded','mp_charged_back','mp_in_mediation','mp_reconnect','mp_cost','mp_connect','new_follower','mp_term','holiday')) not valid;  -- not valid (11/11): la migración más nueva la vuelve a crear validada (TODO_EN_UNO.sql se puede volver a correr)
alter table public.push_outbox drop constraint if exists push_outbox_kind_check;
alter table public.push_outbox add constraint push_outbox_kind_check
  check (kind in ('conf','r24','r2','rev','bday','cancel','new_booking','client_cancel','cobros','mp_reconnect','new_follower','offer','news','holiday'));

-- una vez por día (tt-holiday-notices): a cada profesional activo, por cada feriado de un año confirmado de acá a 7 días
-- que cae en un día que atiende, que no tiene bloqueado y sobre el que no eligió nada. Una sola vez por feriado.
create or replace function public.holiday_notices() returns int
language plpgsql security definer set search_path = public as $$
declare n int := 0;
begin
  insert into public.provider_notices (provider_id, kind, ref, body)
  select p.id, 'holiday', h.day::text,
         'El ' || public.holiday_label(h.day) || ' es feriado (' || h.name || '). ¿Abrís?'
    from public.holidays h
    join public.holiday_years hy on hy.year = extract(year from h.day)::int and hy.confirmed_at is not null
    join public.providers p on p.status = 'active'
   where h.day >= (now() at time zone coalesce(public.provider_tz(p.id), 'America/Argentina/Buenos_Aires'))::date
     and h.day <= (now() at time zone coalesce(public.provider_tz(p.id), 'America/Argentina/Buenos_Aires'))::date + 7
     and exists (select 1 from public.provider_hours ph where ph.provider_id = p.id and ph.dow = extract(dow from h.day)::int)
     and not exists (select 1 from public.provider_holidays d where d.provider_id = p.id and d.day = h.day)
     and not exists (select 1 from public.bookings b where b.provider_id = p.id and b.source = 'block' and coalesce(b.service_name, '') like '🏖️%'
                       and b.starts_at >= h.day::timestamp at time zone coalesce(public.provider_tz(p.id), 'America/Argentina/Buenos_Aires')
                       and b.starts_at < (h.day + 1)::timestamp at time zone coalesce(public.provider_tz(p.id), 'America/Argentina/Buenos_Aires'))
  on conflict (provider_id, kind, ref) do nothing;
  get diagnostics n = row_count;
  return n;
end $$;

-- el push del aviso de feriado: su propio tipo, vale hasta el día del feriado
create or replace function public.provider_notices_push() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  perform public.push_enqueue((select owner_id from public.providers where id = new.provider_id),
    case when new.kind in ('mp_reconnect','mp_connect') then 'mp_reconnect' when new.kind in ('new_follower','holiday') then new.kind else 'cobros' end,
    'notice', new.id, null,
    case when new.kind = 'new_follower' then now() + interval '1 day'
         when new.kind = 'holiday' and new.ref ~ '^\d{4}-\d{2}-\d{2}$' then least(now() + interval '8 days', (new.ref::date)::timestamp at time zone 'America/Argentina/Buenos_Aires')
         else now() + interval '3 days' end);
  return null;
end $$;

-- los avisos del panel, con la fecha del feriado (ref) y lo que eligió (para no ofrecer Abro / Cierro dos veces)
create or replace function public.my_provider_notices() returns jsonb
language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', n.id, 'kind', n.kind, 'body', n.body, 'at', n.created_at, 'read', n.read_at is not null,
                                               'ref', case when n.kind = 'holiday' then n.ref end,
                                               'open', case when n.kind = 'holiday' then (select d.open from public.provider_holidays d where d.provider_id = n.provider_id and d.day::text = n.ref) end)
                            order by n.created_at desc), '[]')
  from (select * from public.provider_notices where provider_id = public.my_provider() order by created_at desc limit 30) n
$$;

-- push_due: igual que en 20261104190000_seguidores.sql, más el aviso de feriado (holiday)
create or replace function public.push_due(p_limit int default 100)
returns table (id bigint, endpoint text, p256dh text, auth text, title text, body text, url text, tag text, ttl int, urgency text)
language plpgsql security definer set search_path = public as $$
declare r record; skip text; t text; b text; u text; who text; svc text; pname text; lt timestamp;
        b_status text; b_start timestamptz; b_pid bigint; b_svc text; b_client text;
        o_start timestamptz; o_pid bigint; o_slug text; o_body text;
begin
  for r in select o.id, o.kind, o.source, o.source_id, o.booking_id, o.expires_at, s.endpoint, s.p256dh, s.auth,
                  coalesce(pr.push_notices, true) as wants, coalesce(pr.push_bookings, true) as wants_bookings,
                  coalesce(pr.push_followers, true) as wants_followers
             from public.push_outbox o
             join public.push_subscriptions s on s.id = o.subscription_id
             left join public.profiles pr on pr.id = o.user_id
            where o.status = 'pending' and o.next_attempt_at <= now()
            order by o.next_attempt_at, o.id
            limit greatest(coalesce(p_limit, 100), 1)
            for update of o skip locked loop
    b_status := null; b_start := null; b_pid := null; b_svc := null; b_client := null;
    o_start := null; o_pid := null; o_slug := null; o_body := null;
    if r.booking_id is not null then
      select bb.status, bb.starts_at, bb.provider_id, bb.service_name, bb.client_name into b_status, b_start, b_pid, b_svc, b_client
        from public.bookings bb where bb.id = r.booking_id;
    end if;
    if r.kind = 'offer' then
      select so.starts_at, so.provider_id, p.slug, m.body into o_start, o_pid, o_slug, o_body
        from public.client_messages m
        join public.slot_offers so on so.id = m.ref::bigint
        join public.providers p on p.id = so.provider_id
       where m.id = r.source_id and m.kind = 'offer';
    end if;
    skip := case when (public.push_optional(r.kind) and not r.wants) or (public.push_booking_kind(r.kind) and not r.wants_bookings)
                   or (r.kind = 'new_follower' and not r.wants_followers) then 'opt_out'
                 when r.expires_at <= now() then 'stale'
                 when r.kind in ('conf','r24','r2','new_booking') and (b_status is distinct from 'confirmed' or b_start <= now()) then 'stale'
                 when r.kind = 'client_cancel' and (b_start is null or b_start <= now()) then 'stale'
                 when r.kind = 'offer' and (o_start is null or o_start <= now()) then 'stale'
                 -- 7/11 · feriados: ya eligió Abro o Cierro
                 when r.kind = 'holiday' and exists (select 1 from public.provider_notices n join public.provider_holidays d
                                                       on d.provider_id = n.provider_id and d.day::text = n.ref where n.id = r.source_id) then 'stale'
            end;
    if skip is not null then
      update public.push_outbox set status = 'skipped', skip_reason = skip where push_outbox.id = r.id;
      continue;
    end if;
    t := null; b := null; u := null;
    if r.source = 'message' then
      select p.name into pname from public.client_messages m join public.providers p on p.id = m.provider_id where m.id = r.source_id;
      lt := b_start at time zone public.provider_tz(b_pid);
      case r.kind
        when 'conf' then t := 'Turno confirmado'; b := pname || ' · ' || public.push_when(b_start, b_pid);
        when 'r24'  then t := 'Mañana tenés turno'; b := pname || ' a las ' || to_char(lt, 'HH24:MI');
        when 'r2'   then t := 'Hoy a las ' || to_char(lt, 'HH24:MI') || ' tenés turno'; b := pname || coalesce(' · ' || nullif(b_svc, ''), '');
        when 'rev'  then t := '¿Qué tal tu turno?'; b := 'Contale a ' || pname || ' cómo te fue';
        when 'bday' then t := '¡Feliz cumpleaños!'; b := 'De parte de ' || pname;
        when 'offer' then t := 'Turno libre en ' || pname; b := o_body;
        when 'news' then t := 'Novedad de ' || pname; select m.body into b from public.client_messages m where m.id = r.source_id;
        else t := case when b_status = 'expired' then 'No pudimos confirmar tu turno' else 'Se canceló tu turno' end;
             b := pname || '. Abrí TuTiempo para ver el detalle.';
      end case;
      u := case when r.kind = 'news' then '/' || (select p.slug from public.client_messages m join public.providers p on p.id = m.provider_id where m.id = r.source_id)
                when r.kind = 'offer' then '/' || o_slug || '?dia=' || to_char(o_start at time zone public.provider_tz(o_pid), 'YYYY-MM-DD')
                when r.booking_id is not null and r.kind in ('conf','r24','r2','cancel','rev') then '/turno/' || r.booking_id
                else '/mis-turnos' end;
    elsif r.source = 'booking' then
      -- del cliente, solo el nombre de pila (sin apellido ni teléfono)
      who := left(coalesce(nullif(split_part(trim(b_client), ' ', 1), ''), 'Un cliente'), 30);
      svc := coalesce(nullif(b_svc, ''), 'Turno');
      t := case r.kind when 'new_booking' then 'Nueva reserva' else 'Se canceló una reserva' end;
      b := who || ' · ' || svc || ' · ' || public.push_when(b_start, b_pid);
      u := '/panel/agenda?dia=' || to_char(b_start at time zone public.provider_tz(b_pid), 'YYYY-MM-DD');
    else
      -- C06 (V8): un seguidor nuevo, con su nombre de pila (lo guarda el aviso; nada más). 4/11: a la pestaña Seguidores
      if r.kind = 'holiday' then
        -- 7/11 · feriados: «El lunes 24/11 es feriado (…). ¿Abrís?», a Horarios (Próximos feriados)
        select n.body into b from public.provider_notices n where n.id = r.source_id;
        t := 'Feriado: ¿abrís?'; u := '/panel/horarios';
      elsif r.kind = 'new_follower' then
        select n.body into b from public.provider_notices n where n.id = r.source_id;
        t := 'Nuevo seguidor'; b := left(coalesce(b, 'Alguien empezó a seguirte'), 120); u := '/panel/clientes?ver=seguidores';
      -- C41/C42 (V6): el aviso de TuTiempo para conectar Mercado Pago por primera vez ("Avisarle" en el admin)
      elsif r.kind = 'mp_reconnect' and (select n.kind from public.provider_notices n where n.id = r.source_id) = 'mp_connect' then
        t := 'Conectá Mercado Pago'; b := 'Sin Mercado Pago no podés cobrar señas ni recibir reservas online. Conectalo desde tu perfil.';
        u := '/panel/perfil';
      else
        t := case r.kind when 'mp_reconnect' then 'Volvé a conectar Mercado Pago' else 'Novedad en tus cobros' end;
        b := case r.kind when 'mp_reconnect' then 'Hoy no podés cobrar señas. Conectalo desde tu perfil.' else 'Abrí tu panel para ver el detalle.' end;
        u := case r.kind when 'mp_reconnect' then '/panel/perfil' else '/panel/agenda' end;
      end if;
    end if;
    if t is null or b is null then
      update public.push_outbox set status = 'skipped', skip_reason = 'stale' where push_outbox.id = r.id;
      continue;
    end if;
    update public.push_outbox set next_attempt_at = now() + interval '2 minutes' where push_outbox.id = r.id;
    id := r.id; endpoint := r.endpoint; p256dh := r.p256dh; auth := r.auth; title := left(t, 80); body := left(b, 160); url := u;
    -- los avisos de un mismo turno se reemplazan entre sí en la pantalla (el recordatorio pisa a la confirmación)
    tag := case when r.booking_id is not null then 'turno-' || r.booking_id else r.kind || '-' || r.source_id end;
    -- cuánto la guarda el servicio de push si el dispositivo está apagado: hasta que vence, y nunca después del turno
    ttl := greatest(60, least(2419200, extract(epoch from (least(r.expires_at, case when r.kind in ('conf','r24','r2','new_booking') then b_start end) - now()))::int));
    urgency := case when r.kind in ('conf','cancel','r2','new_booking','client_cancel','mp_reconnect') then 'high' else 'normal' end;
    return next;
  end loop;
end $$;

revoke execute on function public.push_due(int) from public, anon, authenticated;
grant execute on function public.push_due(int) to service_role;

-- ---------- Tareas programadas ----------
do $$ begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    -- el aviso de los feriados de acá a 7 días: todos los días a las 9:07 de Argentina (12:07 UTC)
    perform cron.schedule('tt-holiday-notices', '7 12 * * *', 'select public.holiday_notices()');
    -- traer la lista oficial: los lunes a las 6:23 de Argentina (9:23 UTC), con pg_net
    if exists (select 1 from pg_extension where extname = 'pg_net') then
      perform cron.schedule('tt-holidays', '23 9 * * 1', 'select public.run_holidays_sync()');
    end if;
  end if;
end $$;

-- ---------- Permisos ----------
revoke execute on function public.holiday_label(date), public.holidays_sync_save(int, jsonb, text), public.run_holidays_sync(),
  public.admin_holidays(), public.admin_holiday_save(date, text, text), public.admin_holiday_delete(date), public.admin_holidays_confirm(int),
  public.admin_holidays_fetch(), public.my_holidays(), public.holiday_decide(date, boolean), public.holiday_notices(),
  public.provider_notices_push(), public.my_provider_notices() from public, anon, authenticated;
grant execute on function public.holidays_sync_save(int, jsonb, text), public.run_holidays_sync() to service_role;
grant execute on function public.admin_holidays(), public.admin_holiday_save(date, text, text), public.admin_holiday_delete(date),
  public.admin_holidays_confirm(int), public.admin_holidays_fetch(), public.my_holidays(), public.holiday_decide(date, boolean),
  public.my_provider_notices() to authenticated;

-- ===================== 20261107120000_avisos_profesional.sql =====================
-- 7/11 · Revisión del cliente (punto 2): los avisos del profesional funcionan igual que los del cliente. Al abrir la
-- campanita quedan leídos (mark_provider_notices_read, como antes), y ahora además se borran: uno con la ✕ o todos los
-- leídos con «Borrar los leídos». No se borran filas: queda dismissed_at, así un aviso que sale una sola vez (el de un
-- feriado, el de un seguidor nuevo: unique (provider_id, kind, ref)) no vuelve a aparecer. Idempotente; no borra datos.

alter table public.provider_notices add column if not exists dismissed_at timestamptz;

-- p_ids null: todos los leídos; si no, esos (hasta 100), siempre del negocio de quien llama
create or replace function public.dismiss_provider_notices(p_ids bigint[] default null) returns int
language plpgsql security definer set search_path = public as $$
declare pid bigint := public.my_provider(); n int;
begin
  if pid is null then raise exception 'not_provider'; end if;
  if p_ids is not null and cardinality(p_ids) > 100 then raise exception 'too_many'; end if;
  update public.provider_notices set dismissed_at = now(), read_at = coalesce(read_at, now())
   where provider_id = pid and dismissed_at is null
     and (case when p_ids is null then read_at is not null else id = any(p_ids) end);
  get diagnostics n = row_count;
  return n;
end $$;
revoke execute on function public.dismiss_provider_notices(bigint[]) from public, anon;
grant execute on function public.dismiss_provider_notices(bigint[]) to authenticated;

-- la lista de la campanita: sin los borrados (igual que en 20261106210000_feriados.sql, más ese filtro)
create or replace function public.my_provider_notices() returns jsonb
language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', n.id, 'kind', n.kind, 'body', n.body, 'at', n.created_at, 'read', n.read_at is not null,
                                               'ref', case when n.kind = 'holiday' then n.ref end,
                                               'open', case when n.kind = 'holiday' then (select d.open from public.provider_holidays d where d.provider_id = n.provider_id and d.day::text = n.ref) end)
                            order by n.created_at desc), '[]')
  from (select * from public.provider_notices where provider_id = public.my_provider() and dismissed_at is null
         order by created_at desc limit 30) n
$$;
revoke execute on function public.my_provider_notices() from public, anon;
grant execute on function public.my_provider_notices() to authenticated;

-- ===================== 20261107140000_feriados_google.sql =====================
-- 7/11 · Revisión del cliente (punto 6): feriados con respaldo en el calendario público de Google (D39).
-- La fuente principal sigue siendo ArgentinaDatos (trae el tipo: inamovible, trasladable o puente). Si falla, holidays-sync
-- lee el calendario de feriados de Argentina de Google (.ics), que no dice el tipo: esos feriados entran como 'nacional'
-- (y los puentes turísticos, como 'puente'). holiday_years.fetched_from dice de dónde vino cada año. Lo demás de D39
-- sigue igual: el admin confirma una vez por año. Idempotente; no borra datos.

alter table public.holidays drop constraint if exists holidays_kind_check;
alter table public.holidays add constraint holidays_kind_check check (kind in ('inamovible','trasladable','puente','nacional'));
alter table public.holiday_years add column if not exists fetched_from text;
alter table public.holiday_years drop constraint if exists holiday_years_fetched_from_check;
alter table public.holiday_years add constraint holiday_years_fetched_from_check check (fetched_from is null or fetched_from in ('argentinadatos','google'));

-- holidays_sync_save con la fuente: la de 3 argumentos se reemplaza por esta (el mismo nombre, un parámetro más)
drop function if exists public.holidays_sync_save(int, jsonb, text);
create or replace function public.holidays_sync_save(p_year int, p_rows jsonb, p_error text default null, p_source text default 'argentinadatos') returns jsonb
language plpgsql security definer set search_path = public as $$
declare y record; n int := 0; changed boolean := false; rows jsonb;
begin
  if p_year is null or p_year < 2020 or p_year > 2100 then raise exception 'bad_year'; end if;
  if p_source not in ('argentinadatos','google') then raise exception 'bad_source'; end if;
  insert into public.holiday_years (year) values (p_year) on conflict do nothing;
  if p_error is not null then
    update public.holiday_years set fetched_at = now(), fetch_error = left(p_error, 300) where year = p_year;
    return jsonb_build_object('year', p_year, 'error', left(p_error, 300));
  end if;
  if jsonb_typeof(p_rows) is distinct from 'array' then raise exception 'bad_rows'; end if;
  -- la lista limpia: [{day, name, kind}], una por fecha
  select coalesce(jsonb_agg(jsonb_build_object('day', d, 'name', nm, 'kind', k) order by d), '[]') into rows from (
    select distinct on (x.d) x.d, left(btrim(regexp_replace(coalesce(r->>'nombre', ''), '[[:cntrl:]<>]', '', 'g')), 80) as nm, x.k
      from jsonb_array_elements(p_rows) r
      cross join lateral (select case when (r->>'fecha') ~ '^\d{4}-\d{2}-\d{2}$' then (r->>'fecha')::date end as d,
                                 lower(btrim(coalesce(r->>'tipo', ''))) as k) x
     where x.d is not null and extract(year from x.d) = p_year and x.k in ('inamovible','trasladable','puente','nacional')
       and btrim(regexp_replace(coalesce(r->>'nombre', ''), '[[:cntrl:]<>]', '', 'g')) <> ''
     order by x.d) s;
  n := jsonb_array_length(rows);
  select * into y from public.holiday_years where year = p_year for update;
  if y.confirmed_at is null then
    if n > 0 then
      delete from public.holidays h
       where extract(year from h.day) = p_year and h.source = 'api'
         and not exists (select 1 from jsonb_to_recordset(rows) i(day date, name text, kind text) where i.day = h.day);
      insert into public.holidays (day, name, kind, source, updated_at)
      select i.day, i.name, i.kind, 'api', now() from jsonb_to_recordset(rows) i(day date, name text, kind text)
      on conflict (day) do update set name = excluded.name, kind = excluded.kind, updated_at = now()
       where holidays.source = 'api' and (holidays.name, holidays.kind) is distinct from (excluded.name, excluded.kind);
    end if;
  else
    changed := n > 0 and exists (
      (select i.day, i.name, i.kind from jsonb_to_recordset(rows) i(day date, name text, kind text)
       except select hh.day, hh.name, hh.kind from public.holidays hh where extract(year from hh.day) = p_year)
      union all
      (select hh.day, hh.name, hh.kind from public.holidays hh where extract(year from hh.day) = p_year and hh.source = 'api'
       except select i.day, i.name, i.kind from jsonb_to_recordset(rows) i(day date, name text, kind text)));
  end if;
  update public.holiday_years set fetched_at = now(), fetch_error = case when n = 0 then 'la fuente no trajo feriados de ese año' end,
         fetched_count = n, fetched_from = p_source, source_changed = source_changed or changed
   where year = p_year;
  return jsonb_build_object('year', p_year, 'count', n, 'confirmed', y.confirmed_at is not null, 'changed', changed, 'source', p_source);
end $$;


-- el admin ve de dónde vino cada año
create or replace function public.admin_holidays() returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare cy int := extract(year from (now() at time zone 'America/Argentina/Buenos_Aires'))::int;
begin
  if not public.is_admin() then raise exception 'forbidden'; end if;
  return (select coalesce(jsonb_agg(jsonb_build_object(
      'year', g.y,
      'fetched_at', hy.fetched_at, 'fetch_error', hy.fetch_error, 'fetched_count', hy.fetched_count, 'fetched_from', hy.fetched_from,
      'source_changed', coalesce(hy.source_changed, false), 'confirmed_at', hy.confirmed_at,
      'days', (select coalesce(jsonb_agg(jsonb_build_object('day', h.day, 'name', h.name, 'kind', h.kind, 'source', h.source) order by h.day), '[]')
                 from public.holidays h where extract(year from h.day) = g.y)) order by g.y), '[]')
    from generate_series(cy, cy + 1) g(y) left join public.holiday_years hy on hy.year = g.y);
end $$;

-- el admin también puede cargar uno como 'nacional'
create or replace function public.admin_holiday_save(p_day date, p_name text, p_kind text) returns void
language plpgsql security definer set search_path = public as $$
declare nm text := left(btrim(regexp_replace(coalesce(p_name, ''), '[[:cntrl:]<>]', '', 'g')), 80);
begin
  if not public.is_admin() then raise exception 'forbidden'; end if;
  if p_day is null or extract(year from p_day) < 2020 or extract(year from p_day) > 2100 then raise exception 'bad_day'; end if;
  if nm = '' then raise exception 'bad_name'; end if;
  if p_kind not in ('inamovible','trasladable','puente','nacional') then raise exception 'bad_kind'; end if;
  insert into public.holiday_years (year) values (extract(year from p_day)::int) on conflict do nothing;
  insert into public.holidays (day, name, kind, source, updated_at) values (p_day, nm, p_kind, 'admin', now())
  on conflict (day) do update set name = excluded.name, kind = excluded.kind, source = 'admin', updated_at = now();
end $$;


revoke execute on function public.holidays_sync_save(int, jsonb, text, text), public.admin_holidays(), public.admin_holiday_save(date, text, text)
  from public, anon, authenticated;
grant execute on function public.holidays_sync_save(int, jsonb, text, text) to service_role;
grant execute on function public.admin_holidays(), public.admin_holiday_save(date, text, text) to authenticated;

-- ===================== 20261107160000_gastos_fijos_seguridad.sql =====================
-- =====================================================================
-- TuTiempo · 8/11 · punto 7 · gastos fijos (auditoría S16 y S17)
--   - S16: un prestador cargaba gastos con el fixed_id de un gasto fijo de otro (la tabla expenses tenía insert/update
--     en todas sus columnas para la app y la FK no miraba de quién es el gasto fijo). Le ocupaba los meses al otro
--     (que dejaban de cargarse en sus Finanzas) y leía el monto cuando el otro lo editaba. Ahora:
--       · la app escribe expenses solo en sus columnas propias: fixed_id y fixed_month, solo las funciones de abajo;
--       · FK compuesta (fixed_id, provider_id) → fixed_expenses (id, provider_id): un gasto solo puede venir de un gasto
--         fijo del mismo prestador, también desde las funciones;
--       · las filas que ya apuntaban a un gasto fijo de otro dejan de estar ligadas (quedan como gasto suelto de quien
--         las cargó; no se borra nada) y el dueño recupera esos meses en la próxima sincronización;
--       · fixed_expense_save y fixed_expense_stop tocan solo las filas del mismo prestador.
--   - S17 (regla de Bruno, 8/11): los gastos fijos se editan desde el mes actual en adelante; los meses cerrados nunca
--     se tocan. fixed_expense_save y fixed_expense_stop aceptan solo el mes actual (Buenos Aires): un mes pasado o
--     futuro es bad_month. Así un gasto fijo nunca empieza antes del mes en que se crea (ya no hay "desde 1900").
-- Idempotente y sin borrar datos.
-- =====================================================================

-- ---------- S16 · columnas que escribe la app ----------
revoke insert, update on public.expenses from authenticated;
grant insert (provider_id, concept, amount, category, spent_on, product_id, qty) on public.expenses to authenticated;
grant update (concept, amount, category, spent_on, product_id, qty) on public.expenses to authenticated;

-- ---------- S16 · un gasto viene solo de un gasto fijo del mismo prestador ----------
-- las filas ya cargadas con el gasto fijo de otro prestador: dejan de estar ligadas (antes de la FK compuesta)
update public.expenses e set fixed_id = null, fixed_month = null
 where e.fixed_id is not null
   and not exists (select 1 from public.fixed_expenses f where f.id = e.fixed_id and f.provider_id = e.provider_id);

do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'fixed_expenses_id_provider'
                  and conrelid = 'public.fixed_expenses'::regclass) then
    alter table public.fixed_expenses add constraint fixed_expenses_id_provider unique (id, provider_id);
  end if;
  if not exists (select 1 from pg_constraint where conname = 'expenses_fixed_same_provider'
                  and conrelid = 'public.expenses'::regclass) then
    -- si el gasto fijo se borra, el gasto queda suelto (solo fixed_id a null: provider_id no se toca)
    alter table public.expenses add constraint expenses_fixed_same_provider
      foreign key (fixed_id, provider_id) references public.fixed_expenses (id, provider_id) on delete set null (fixed_id);
  end if;
end $$;

-- ---------- S16 + S17 · fixed_expense_save ----------
-- crea un gasto fijo (p_id null) o lo cambia desde el mes actual en adelante: el monto, el nombre y el rubro de este
-- mes y los siguientes que no estén cerrados. Un mes pasado o futuro no (bad_month) y un mes cerrado nunca.
create or replace function public.fixed_expense_save(p_id bigint, p_concept text, p_category text, p_amount int, p_from date)
returns bigint language plpgsql security definer set search_path = public as $$
declare pid bigint := public.my_provider(); fid bigint; mfrom date := date_trunc('month', p_from)::date;
begin
  if pid is null then raise exception 'not_provider'; end if;
  if p_amount is null or p_amount < 0 then raise exception 'bad_amount'; end if;
  if p_concept is null or char_length(btrim(p_concept)) not between 1 and 80 then raise exception 'bad_concept'; end if;
  if p_category is null or p_category not in ('Alquiler','Insumos','Servicios','Otros') then raise exception 'bad_category'; end if;
  -- S17: solo desde el mes actual
  if mfrom is distinct from public.month_start_ba() then raise exception 'bad_month'; end if;
  if public.month_closed(pid, mfrom) then raise exception 'month_closed'; end if;
  if p_id is null then
    insert into public.fixed_expenses (provider_id, concept, category, amount, since)
    values (pid, btrim(p_concept), p_category, p_amount, mfrom) returning id into fid;
  else
    select id into fid from public.fixed_expenses where id = p_id and provider_id = pid for update;
    if fid is null then raise exception 'forbidden'; end if;
    update public.fixed_expenses set concept = btrim(p_concept), category = p_category, amount = p_amount,
           since = least(since, mfrom), until_month = null
     where id = fid;
    -- los meses desde mfrom que no están cerrados: el monto nuevo (o afuera si queda en 0); solo los de este prestador
    delete from public.expenses e where e.fixed_id = fid and e.provider_id = pid and e.fixed_month >= mfrom and p_amount = 0
       and not public.month_closed(pid, e.fixed_month);
    update public.expenses e set amount = p_amount, concept = btrim(p_concept), category = p_category
     where e.fixed_id = fid and e.provider_id = pid and e.fixed_month >= mfrom and p_amount > 0
       and not public.month_closed(pid, e.fixed_month);
  end if;
  perform public.fixed_expenses_sync();
  return fid;
end $$;

-- ---------- S16 + S17 · fixed_expense_stop ----------
-- deja de repetirlo desde el mes actual (este mes y los siguientes que no estén cerrados salen de los gastos)
create or replace function public.fixed_expense_stop(p_id bigint, p_from date) returns void
language plpgsql security definer set search_path = public as $$
declare pid bigint := public.my_provider(); f record; mfrom date := date_trunc('month', p_from)::date;
begin
  if pid is null then raise exception 'not_provider'; end if;
  select * into f from public.fixed_expenses where id = p_id and provider_id = pid for update;
  if f.id is null then raise exception 'forbidden'; end if;
  if mfrom is distinct from public.month_start_ba() then raise exception 'bad_month'; end if;
  if public.month_closed(pid, mfrom) then raise exception 'month_closed'; end if;
  if mfrom <= f.since then
    update public.fixed_expenses set amount = 0, until_month = null where id = f.id;
  else
    update public.fixed_expenses set until_month = (mfrom - interval '1 month')::date where id = f.id;
  end if;
  delete from public.expenses e where e.fixed_id = f.id and e.provider_id = pid and e.fixed_month >= mfrom
     and not public.month_closed(pid, e.fixed_month);
end $$;

revoke execute on function public.fixed_expense_save(bigint, text, text, int, date), public.fixed_expense_stop(bigint, date)
  from public, anon;
grant execute on function public.fixed_expense_save(bigint, text, text, int, date), public.fixed_expense_stop(bigint, date)
  to authenticated;

-- ===================== 20261107170000_mensajes_seguridad.sql =====================
-- =====================================================================
-- TuTiempo · 8/11 · punto 9 · mensajes a clientes y seguidores (auditoría S19 y S01)
--   - S19 (regla de Bruno, 8/11): un profesional suspendido no puede mandar novedades ni ofertas a sus seguidores.
--     offer_slot y notify_followers piden el negocio activo (not_active); también send_client_messages (S01). Un
--     negocio pendiente todavía no se ve en la app, así que tampoco tiene seguidores ni clientes de la app a quienes
--     escribir: la misma regla lo cubre.
--   - S01: el prestador ligaba cualquier usuario a su lista de clientes (provider_clients tenía insert/update en todas
--     sus columnas, user_id incluida) y le mandaba mensajes. Ahora:
--       · la app escribe solo los datos de la ficha: insert (provider_id, name, phone, notes, birthday, profile) y
--         update (name, phone, notes, birthday, profile, contacted_at). user_id, visits, no_shows, total_spent,
--         last_visit y created_at los escriben solo las funciones (link_client al reservar, mark_booking, etc.);
--       · send_client_messages manda solo a clientes con al menos un turno con ese prestador.
--     Las fichas ya ligadas no se tocan (no se borra nada): sin un turno con ese prestador no reciben mensajes.
-- Idempotente y sin borrar datos.
-- =====================================================================

-- ¿el negocio está activo (aprobado y no suspendido)?
create or replace function public.provider_is_active(p_provider bigint) returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce((select status = 'active' from public.providers where id = p_provider), false)
$$;
revoke execute on function public.provider_is_active(bigint) from public, anon, authenticated;

-- ---------- S01 · columnas de la ficha que escribe la app ----------
revoke insert, update on public.provider_clients from authenticated;
grant insert (provider_id, name, phone, notes, birthday, profile) on public.provider_clients to authenticated;
grant update (name, phone, notes, birthday, profile, contacted_at) on public.provider_clients to authenticated;

-- ---------- S19 · ofrecer un turno libre (Agenda y Seguidores) ----------
create or replace function public.offer_slot(p_starts timestamptz, p_ends timestamptz, p_user uuid default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare pid bigint := public.my_provider(); tz text; oid bigint; n int := 0; today int; cap int; msg text; lt timestamp; le timestamp;
begin
  if pid is null then raise exception 'not_provider'; end if;
  if not public.provider_is_active(pid) then raise exception 'not_active'; end if;
  if p_starts is null or p_ends is null or p_ends <= p_starts or p_ends - p_starts > interval '14 hours'
     or p_starts > now() + interval '120 days' then
    raise exception 'bad_offer';
  end if;
  if p_starts <= now() then raise exception 'offer_past'; end if;
  -- el hueco tiene que seguir libre (ni turnos, ni reservas en pago, ni bloqueos)
  if exists (select 1 from public.bookings b where b.provider_id = pid and b.status in ('hold','confirmed','done')
               and b.during && tstzrange(p_starts, p_ends, '[)')) then
    raise exception 'offer_taken';
  end if;
  tz := coalesce(public.provider_tz(pid), 'America/Argentina/Buenos_Aires');
  -- de a una por prestador, para que los límites no se pasen con dos toques seguidos
  perform pg_advisory_xact_lock(hashtext('tt-offer'), pid::int);
  if p_user is null then
    if exists (select 1 from public.slot_offers where provider_id = pid and starts_at = p_starts and target_user is null) then
      raise exception 'offer_repeated';
    end if;
  else
    if not exists (select 1 from public.follows where provider_id = pid and user_id = p_user) then
      raise exception 'not_follower';
    end if;
    if exists (select 1 from public.slot_offers where provider_id = pid and starts_at = p_starts and target_user = p_user) then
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

  insert into public.slot_offers (provider_id, starts_at, ends_at, target_user) values (pid, p_starts, p_ends, p_user)
  returning id into oid;
  lt := p_starts at time zone tz;
  le := p_ends at time zone tz;
  msg := 'Tengo un turno libre el ' || (array['domingo','lunes','martes','miércoles','jueves','viernes','sábado'])[extract(dow from lt)::int + 1]
         || ' ' || to_char(lt, 'DD/MM') || ' de ' || to_char(lt, 'HH24:MI') || ' a ' || to_char(le, 'HH24:MI') || '. ¿Lo querés?';
  insert into public.client_messages (provider_id, user_id, kind, ref, body)
  select pid, f.user_id, 'offer', oid::text, msg
    from public.follows f
   where f.provider_id = pid and (p_user is null or f.user_id = p_user)
  on conflict do nothing;
  get diagnostics n = row_count;
  update public.slot_offers set recipients = n where id = oid;
  return jsonb_build_object('id', oid, 'sent', n);
end $$;

-- ---------- S19 · avisar a los seguidores ----------
create or replace function public.notify_followers(p_body text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare pid bigint := public.my_provider(); tz text; b text := btrim(regexp_replace(coalesce(p_body, ''), '[\x01-\x09\x0b-\x1f\x7f]', ' ', 'g'));
        post bigint; n int := 0; today int;
begin
  if pid is null then raise exception 'not_provider'; end if;
  if not public.provider_is_active(pid) then raise exception 'not_active'; end if;
  if char_length(b) < 2 or char_length(b) > 400 then raise exception 'bad_message'; end if;
  tz := coalesce(public.provider_tz(pid), 'America/Argentina/Buenos_Aires');
  perform pg_advisory_xact_lock(hashtext('tt-offer'), pid::int);
  select count(*) into today from public.slot_offers
   where provider_id = pid and target_user is null and (created_at at time zone tz)::date = (now() at time zone tz)::date;
  if today + public.follower_posts_today(pid, tz) >= 5 then raise exception 'offer_limit'; end if;
  insert into public.posts (provider_id, body) values (pid, b) returning id into post;
  insert into public.client_messages (provider_id, user_id, kind, ref, body)
  select pid, f.user_id, 'news', post::text, b from public.follows f where f.provider_id = pid
  on conflict do nothing;
  get diagnostics n = row_count;
  return jsonb_build_object('id', post, 'sent', n);
end $$;

-- ---------- S01 + S19 · mensajes a clientes ----------
create or replace function public.send_client_messages(p_client_ids bigint[], p_body text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare pid bigint := public.my_provider(); b text := btrim(regexp_replace(coalesce(p_body,''), '[\x01-\x09\x0b-\x1f\x7f]', ' ', 'g'));
        n int := 0; today int; ids bigint[] := array(select distinct x from unnest(coalesce(p_client_ids,'{}')) x where x is not null);
begin
  if pid is null then raise exception 'not_provider'; end if;
  if not public.provider_is_active(pid) then raise exception 'not_active'; end if;
  if char_length(b) < 2 or char_length(b) > 500 then raise exception 'bad_message'; end if;
  if cardinality(ids) = 0 or cardinality(ids) > 300 then raise exception 'bad_recipients'; end if;
  select count(*) into today from public.client_messages where provider_id = pid and created_at > now() - interval '24 hours';
  if today + cardinality(ids) > 600 then raise exception 'too_many_messages'; end if;
  insert into public.client_messages (provider_id, user_id, body)
  select pid, c.user_id, left(replace(b, '{nombre}', split_part(c.name, ' ', 1)), 600)
  from public.provider_clients c
  where c.provider_id = pid and c.id = any(ids) and c.user_id is not null
    -- S01: solo a quien reservó alguna vez con este prestador (la ficha la liga la base al reservar, no la app)
    and exists (select 1 from public.bookings b where b.provider_id = pid and b.client_id = c.user_id);
  get diagnostics n = row_count;
  update public.provider_clients set contacted_at = now() where provider_id = pid and id = any(ids);
  return jsonb_build_object('sent', n, 'without_app', cardinality(ids) - n);
end $$;

-- ===================== 20261110120000_avisos_seguidores.sql =====================
-- =====================================================================
-- TuTiempo · 10/11 · punto 3 · avisos de seguidores
--   - Dejar de seguir: lo que todavía estaba en la cola de push de ese profesional (turno libre ofrecido, novedades)
--     ya no sale (skip_reason 'unfollowed'). Lo que ya le llegó a la campanita queda como estaba.
--   - Suscripciones vencidas: cuando el servicio de push contesta 404/410 la suscripción se borra (y con ella su cola,
--     por la FK). Antes no quedaba rastro; ahora queda una fila en push_gone (cuenta, dispositivo, servidor de push,
--     código y qué aviso era) para poder diagnosticar "no me llegan". Sin el endpoint (es una dirección privada): solo
--     su servidor. Se guarda 90 días. Solo la lee el SQL Editor (RLS sin políticas, sin permisos para la app).
-- Idempotente y sin borrar datos.
-- =====================================================================

alter table public.push_outbox drop constraint if exists push_outbox_skip_reason_check;
alter table public.push_outbox add constraint push_outbox_skip_reason_check
  check (skip_reason in ('opt_out','stale','unfollowed'));

create table if not exists public.push_gone (
  id         bigint generated always as identity primary key,
  user_id    uuid,
  label      text,
  host       text,
  status     smallint,
  kind       text,
  gone_at    timestamptz not null default now()
);
alter table public.push_gone enable row level security;
revoke all on public.push_gone from public, anon, authenticated;
create index if not exists push_gone_user on public.push_gone (user_id, gone_at desc);

-- push_due: igual que antes, más el caso 'unfollowed'
create or replace function public.push_due(p_limit integer DEFAULT 100)
 RETURNS TABLE(id bigint, endpoint text, p256dh text, auth text, title text, body text, url text, tag text, ttl integer, urgency text)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare r record; skip text; t text; b text; u text; who text; svc text; pname text; lt timestamp;
        b_status text; b_start timestamptz; b_pid bigint; b_svc text; b_client text;
        o_start timestamptz; o_pid bigint; o_slug text; o_body text;
begin
  for r in select o.id, o.kind, o.source, o.source_id, o.booking_id, o.expires_at, s.endpoint, s.p256dh, s.auth,
                  coalesce(pr.push_notices, true) as wants, coalesce(pr.push_bookings, true) as wants_bookings,
                  coalesce(pr.push_followers, true) as wants_followers
             from public.push_outbox o
             join public.push_subscriptions s on s.id = o.subscription_id
             left join public.profiles pr on pr.id = o.user_id
            where o.status = 'pending' and o.next_attempt_at <= now()
            order by o.next_attempt_at, o.id
            limit greatest(coalesce(p_limit, 100), 1)
            for update of o skip locked loop
    b_status := null; b_start := null; b_pid := null; b_svc := null; b_client := null;
    o_start := null; o_pid := null; o_slug := null; o_body := null;
    if r.booking_id is not null then
      select bb.status, bb.starts_at, bb.provider_id, bb.service_name, bb.client_name into b_status, b_start, b_pid, b_svc, b_client
        from public.bookings bb where bb.id = r.booking_id;
    end if;
    if r.kind = 'offer' then
      select so.starts_at, so.provider_id, p.slug, m.body into o_start, o_pid, o_slug, o_body
        from public.client_messages m
        join public.slot_offers so on so.id = m.ref::bigint
        join public.providers p on p.id = so.provider_id
       where m.id = r.source_id and m.kind = 'offer';
    end if;
    skip := case when (public.push_optional(r.kind) and not r.wants) or (public.push_booking_kind(r.kind) and not r.wants_bookings)
                   or (r.kind = 'new_follower' and not r.wants_followers) then 'opt_out'
                 when r.expires_at <= now() then 'stale'
                 when r.kind in ('conf','r24','r2','new_booking') and (b_status is distinct from 'confirmed' or b_start <= now()) then 'stale'
                 when r.kind = 'client_cancel' and (b_start is null or b_start <= now()) then 'stale'
                 -- 10/11: dejó de seguir al profesional → lo que quedaba en la cola de ese profesional ya no le llega
                 when r.kind in ('offer','news') and not exists (
                        select 1 from public.client_messages m join public.follows f on f.provider_id = m.provider_id and f.user_id = m.user_id
                         where m.id = r.source_id) then 'unfollowed'
                 when r.kind = 'offer' and (o_start is null or o_start <= now()) then 'stale'
                 -- 7/11 · feriados: ya eligió Abro o Cierro
                 when r.kind = 'holiday' and exists (select 1 from public.provider_notices n join public.provider_holidays d
                                                       on d.provider_id = n.provider_id and d.day::text = n.ref where n.id = r.source_id) then 'stale'
            end;
    if skip is not null then
      update public.push_outbox set status = 'skipped', skip_reason = skip where push_outbox.id = r.id;
      continue;
    end if;
    t := null; b := null; u := null;
    if r.source = 'message' then
      select p.name into pname from public.client_messages m join public.providers p on p.id = m.provider_id where m.id = r.source_id;
      lt := b_start at time zone public.provider_tz(b_pid);
      case r.kind
        when 'conf' then t := 'Turno confirmado'; b := pname || ' · ' || public.push_when(b_start, b_pid);
        when 'r24'  then t := 'Mañana tenés turno'; b := pname || ' a las ' || to_char(lt, 'HH24:MI');
        when 'r2'   then t := 'Hoy a las ' || to_char(lt, 'HH24:MI') || ' tenés turno'; b := pname || coalesce(' · ' || nullif(b_svc, ''), '');
        when 'rev'  then t := '¿Qué tal tu turno?'; b := 'Contale a ' || pname || ' cómo te fue';
        when 'bday' then t := '¡Feliz cumpleaños!'; b := 'De parte de ' || pname;
        when 'offer' then t := 'Turno libre en ' || pname; b := o_body;
        when 'news' then t := 'Novedad de ' || pname; select m.body into b from public.client_messages m where m.id = r.source_id;
        else t := case when b_status = 'expired' then 'No pudimos confirmar tu turno' else 'Se canceló tu turno' end;
             b := pname || '. Abrí TuTiempo para ver el detalle.';
      end case;
      u := case when r.kind = 'news' then '/' || (select p.slug from public.client_messages m join public.providers p on p.id = m.provider_id where m.id = r.source_id)
                when r.kind = 'offer' then '/' || o_slug || '?dia=' || to_char(o_start at time zone public.provider_tz(o_pid), 'YYYY-MM-DD')
                when r.booking_id is not null and r.kind in ('conf','r24','r2','cancel','rev') then '/turno/' || r.booking_id
                else '/mis-turnos' end;
    elsif r.source = 'booking' then
      -- del cliente, solo el nombre de pila (sin apellido ni teléfono)
      who := left(coalesce(nullif(split_part(trim(b_client), ' ', 1), ''), 'Un cliente'), 30);
      svc := coalesce(nullif(b_svc, ''), 'Turno');
      t := case r.kind when 'new_booking' then 'Nueva reserva' else 'Se canceló una reserva' end;
      b := who || ' · ' || svc || ' · ' || public.push_when(b_start, b_pid);
      u := '/panel/agenda?dia=' || to_char(b_start at time zone public.provider_tz(b_pid), 'YYYY-MM-DD');
    else
      -- C06 (V8): un seguidor nuevo, con su nombre de pila (lo guarda el aviso; nada más). 4/11: a la pestaña Seguidores
      if r.kind = 'holiday' then
        -- 7/11 · feriados: «El lunes 24/11 es feriado (…). ¿Abrís?», a Horarios (Próximos feriados)
        select n.body into b from public.provider_notices n where n.id = r.source_id;
        t := 'Feriado: ¿abrís?'; u := '/panel/horarios';
      elsif r.kind = 'new_follower' then
        select n.body into b from public.provider_notices n where n.id = r.source_id;
        t := 'Nuevo seguidor'; b := left(coalesce(b, 'Alguien empezó a seguirte'), 120); u := '/panel/clientes?ver=seguidores';
      -- C41/C42 (V6): el aviso de TuTiempo para conectar Mercado Pago por primera vez ("Avisarle" en el admin)
      elsif r.kind = 'mp_reconnect' and (select n.kind from public.provider_notices n where n.id = r.source_id) = 'mp_connect' then
        t := 'Conectá Mercado Pago'; b := 'Sin Mercado Pago no podés cobrar señas ni recibir reservas online. Conectalo desde tu perfil.';
        u := '/panel/perfil';
      else
        t := case r.kind when 'mp_reconnect' then 'Volvé a conectar Mercado Pago' else 'Novedad en tus cobros' end;
        b := case r.kind when 'mp_reconnect' then 'Hoy no podés cobrar señas. Conectalo desde tu perfil.' else 'Abrí tu panel para ver el detalle.' end;
        u := case r.kind when 'mp_reconnect' then '/panel/perfil' else '/panel/agenda' end;
      end if;
    end if;
    if t is null or b is null then
      update public.push_outbox set status = 'skipped', skip_reason = 'stale' where push_outbox.id = r.id;
      continue;
    end if;
    update public.push_outbox set next_attempt_at = now() + interval '2 minutes' where push_outbox.id = r.id;
    id := r.id; endpoint := r.endpoint; p256dh := r.p256dh; auth := r.auth; title := left(t, 80); body := left(b, 160); url := u;
    -- los avisos de un mismo turno se reemplazan entre sí en la pantalla (el recordatorio pisa a la confirmación)
    tag := case when r.booking_id is not null then 'turno-' || r.booking_id else r.kind || '-' || r.source_id end;
    -- cuánto la guarda el servicio de push si el dispositivo está apagado: hasta que vence, y nunca después del turno
    ttl := greatest(60, least(2419200, extract(epoch from (least(r.expires_at, case when r.kind in ('conf','r24','r2','new_booking') then b_start end) - now()))::int));
    urgency := case when r.kind in ('conf','cancel','r2','new_booking','client_cancel','mp_reconnect') then 'high' else 'normal' end;
    return next;
  end loop;
end $function$;

-- 404/410: la suscripción ya no existe en el servicio de push. Queda el rastro en push_gone antes de borrarla.
create or replace function public.push_result(p_id bigint, p_status integer, p_error text default null)
returns void language plpgsql security definer set search_path = public as $$
declare o record; n int; wait interval;
begin
  select * into o from public.push_outbox where id = p_id for update;
  if o.id is null or o.status <> 'pending' then return; end if;
  n := o.attempts + 1;
  if p_status between 200 and 299 then
    update public.push_outbox set status = 'sent', attempts = n, sent_at = now(), last_status = p_status, last_error = null where id = p_id;
    update public.push_subscriptions set last_ok_at = now(), failures = 0, first_failure_at = null where id = o.subscription_id;
    return;
  end if;
  if p_status in (404, 410) then
    insert into public.push_gone (user_id, label, host, status, kind)
    select s.user_id, s.label, substring(s.endpoint from '^[a-z]+://([^/]+)'), p_status, o.kind
      from public.push_subscriptions s where s.id = o.subscription_id;
    delete from public.push_gone where gone_at < now() - interval '90 days';
    delete from public.push_subscriptions where id = o.subscription_id;
    return;
  end if;
  update public.push_subscriptions set failures = least(failures + 1, 30000), first_failure_at = coalesce(first_failure_at, now())
   where id = o.subscription_id;
  wait := (array[interval '1 minute', interval '5 minutes', interval '15 minutes', interval '1 hour'])[least(n, 4)];
  if (p_status = 0 or p_status = 429 or p_status >= 500) and n < 5 and now() + wait < o.expires_at then
    update public.push_outbox set attempts = n, last_status = p_status, last_error = left(p_error, 300), next_attempt_at = now() + wait where id = p_id;
  else
    update public.push_outbox set status = 'failed', attempts = n, last_status = p_status, last_error = left(p_error, 300) where id = p_id;
  end if;
end $$;

revoke execute on function public.push_due(int), public.push_result(bigint, integer, text) from public, anon, authenticated;
grant execute on function public.push_due(int), public.push_result(bigint, integer, text) to service_role;

-- ===================== 20261110170000_balance_gastos_admin.sql =====================
-- =====================================================================
-- TuTiempo · 10/11 · punto 12 · Balance del admin: gastos fijos y variables de TuTiempo (D44)
--   Los gastos de TuTiempo funcionan como los del profesional en Finanzas (C31, D40, S16/S17):
--   - Gastos fijos (admin_fixed_expenses): se repiten solos cada mes. admin_fixed_sync() carga en admin_expenses la
--     fila de cada mes que falte (una por gasto y mes: admin_expenses.fixed_id + fixed_month), desde el mes en que se
--     creó y nunca en un mes cerrado. Se cambian solo desde el mes actual en adelante (admin_fixed_save, como S17): ese
--     mes y los siguientes que no estén cerrados; los meses anteriores y los cerrados quedan como estaban
--     (applies_from: desde qué mes vale el monto actual; antes de cambiarlo se cargan los meses que falten con el
--     monto viejo, así nada se carga hacia atrás con el nuevo). admin_fixed_stop lo deja de repetir desde el mes actual.
--   - Precargados de ejemplo (preset): hosting, base de datos, emails y dominio, sin monto (0 = «Completá el monto»:
--     no se carga hasta que el admin pone el monto). Una sola vez: si la migración corre de nuevo no se duplican y si
--     el admin los dio de baja no vuelven.
--   - Gastos variables: los de siempre (admin_expenses sin fixed_id). Los que ya estaban cargados quedan como
--     variables (no se mueve ni se borra nada). Ahora también se editan (admin_update_expense); un gasto fijo se
--     cambia desde «Gastos fijos», no suelto (fixed_expense).
--   - Resultado del mes y del año: comisiones − gastos fijos − gastos variables. admin_month_live y admin_finance
--     devuelven fixed y variable aparte (expenses sigue siendo el total) y el cierre guarda los fijos
--     (admin_closings.expenses_fixed; los cierres viejos quedan con 0 fijos: todo lo que tenían era variable).
--   - Cerrar y reabrir el mes y el año siguen igual (antes de cerrar se cargan los fijos que falten).
--   - Solo el admin (is_admin()): la tabla nueva sin acceso directo (RLS, sin grants a anon/authenticated); todo por
--     funciones security definer con search_path.
--   - No hay estado «Pagado / Debo»: los gastos del profesional no lo tienen y no se inventa (ver D44).
-- Idempotente y sin borrar datos.
-- =====================================================================

-- ---------- gastos fijos de TuTiempo ----------
create table if not exists public.admin_fixed_expenses (
  id           bigint generated always as identity primary key,
  concept      text not null check (char_length(concept) between 1 and 80),
  amount       integer not null default 0 check (amount between 0 and 2000000000),   -- 0 = sin monto: no se carga
  since        date not null,                     -- el 1° del mes desde el que se repite
  until_month  date,                              -- el 1° del último mes (null = sigue; antes de since = dado de baja)
  applies_from date not null,                     -- el 1° del mes desde el que vale el monto actual
  preset       text unique,                       -- los precargados: una vez cada uno
  created_by   uuid references auth.users(id) on delete set null,
  created_at   timestamptz not null default now(),
  check (extract(day from since) = 1 and extract(day from applies_from) = 1 and applies_from >= since),
  check (until_month is null or (extract(day from until_month) = 1 and until_month >= (since - interval '1 month')::date))
);
alter table public.admin_fixed_expenses enable row level security;
revoke all on public.admin_fixed_expenses from public, anon, authenticated;

-- la fila de cada mes de un gasto fijo, en los gastos de TuTiempo
alter table public.admin_expenses add column if not exists fixed_id bigint references public.admin_fixed_expenses(id) on delete set null;
alter table public.admin_expenses add column if not exists fixed_month date;
create unique index if not exists admin_expenses_fixed_month on public.admin_expenses (fixed_id, fixed_month) where fixed_id is not null;

-- el cierre guarda los fijos aparte (expenses sigue siendo el total: fijos + variables)
alter table public.admin_closings add column if not exists expenses_fixed bigint not null default 0;

-- ---------- precargados (sin monto, desde el mes actual de Buenos Aires) ----------
insert into public.admin_fixed_expenses (concept, amount, since, applies_from, preset)
select v.concept, 0, public.month_start_ba(), public.month_start_ba(), v.preset
  from (values ('hosting', 'Hosting (Hostinger)'), ('database', 'Base de datos (Supabase)'),
               ('email', 'Emails (Resend)'), ('domain', 'Dominio')) as v(preset, concept)
on conflict (preset) do nothing;

-- ¿el mes del balance de TuTiempo está cerrado?
create or replace function public.admin_month_closed(p_month date) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.admin_closings where kind = 'month' and period = date_trunc('month', p_month)::date)
$$;

-- carga los gastos fijos que falten hasta este mes: desde que vale su monto actual, nunca en un mes cerrado. Idempotente.
create or replace function public.admin_fixed_sync() returns int
language plpgsql security definer set search_path = public as $$
declare m0 date := public.month_start_ba(); f record; m date; n int := 0;
begin
  for f in select * from public.admin_fixed_expenses where amount > 0 loop
    m := greatest(f.since, f.applies_from);
    while m <= least(m0, coalesce(f.until_month, m0)) loop
      if not public.admin_month_closed(m) then
        insert into public.admin_expenses (day, concept, amount, fixed_id, fixed_month, created_by)
        values (m, f.concept, f.amount, f.id, m, f.created_by)
        on conflict (fixed_id, fixed_month) where fixed_id is not null do nothing;
        if found then n := n + 1; end if;
      end if;
      m := (m + interval '1 month')::date;
    end loop;
  end loop;
  return n;
end $$;

-- crea un gasto fijo (p_id null) o lo cambia desde el mes actual en adelante (S17): el nombre y el monto de este mes
-- y de los siguientes que no estén cerrados. Un mes pasado o futuro es bad_month; un mes cerrado nunca se toca.
create or replace function public.admin_fixed_save(p_id bigint, p_concept text, p_amount int, p_from date) returns bigint
language plpgsql security definer set search_path = public as $$
declare mfrom date := date_trunc('month', p_from)::date; f record; fid bigint;
        txt text := left(btrim(regexp_replace(coalesce(p_concept, ''), '[[:cntrl:]<>]', '', 'g')), 80);
begin
  if not public.is_admin() then raise exception 'forbidden'; end if;
  if txt = '' then raise exception 'empty_concept'; end if;
  if p_amount is null or p_amount < 0 or p_amount > 2000000000 or (p_id is null and p_amount < 1) then raise exception 'bad_amount'; end if;
  if mfrom is distinct from public.month_start_ba() then raise exception 'bad_month'; end if;
  if public.admin_month_closed(mfrom) then raise exception 'month_closed'; end if;
  if p_id is null then
    insert into public.admin_fixed_expenses (concept, amount, since, applies_from, created_by)
    values (txt, p_amount, mfrom, mfrom, auth.uid()) returning id into fid;
  else
    select * into f from public.admin_fixed_expenses where id = p_id for update;
    if f.id is null or (f.until_month is not null and f.until_month < mfrom) then raise exception 'not_found'; end if;
    fid := f.id;
    -- los meses anteriores que falten, con el monto que tenían
    perform public.admin_fixed_sync();
    update public.admin_fixed_expenses set concept = txt, amount = p_amount, applies_from = greatest(since, mfrom),
           until_month = null
     where id = fid;
    delete from public.admin_expenses e where e.fixed_id = fid and e.fixed_month >= mfrom and p_amount = 0
       and not public.admin_month_closed(e.fixed_month);
    update public.admin_expenses e set amount = p_amount, concept = txt
     where e.fixed_id = fid and e.fixed_month >= mfrom and p_amount > 0 and not public.admin_month_closed(e.fixed_month);
  end if;
  perform public.admin_fixed_sync();
  return fid;
end $$;

-- deja de repetirlo desde el mes actual (este mes y los siguientes que no estén cerrados salen de los gastos)
create or replace function public.admin_fixed_stop(p_id bigint, p_from date) returns void
language plpgsql security definer set search_path = public as $$
declare mfrom date := date_trunc('month', p_from)::date; f record;
begin
  if not public.is_admin() then raise exception 'forbidden'; end if;
  if mfrom is distinct from public.month_start_ba() then raise exception 'bad_month'; end if;
  if public.admin_month_closed(mfrom) then raise exception 'month_closed'; end if;
  select * into f from public.admin_fixed_expenses where id = p_id for update;
  if f.id is null then raise exception 'not_found'; end if;
  perform public.admin_fixed_sync();
  update public.admin_fixed_expenses set until_month = (greatest(mfrom, since) - interval '1 month')::date where id = f.id;
  delete from public.admin_expenses e where e.fixed_id = f.id and e.fixed_month >= mfrom and not public.admin_month_closed(e.fixed_month);
end $$;

-- ---------- gastos variables ----------
-- cambiar un gasto variable (nombre y monto) de un mes que no esté cerrado
create or replace function public.admin_update_expense(p_id bigint, p_concept text, p_amount int) returns void
language plpgsql security definer set search_path = public as $$
declare e record; txt text := left(btrim(regexp_replace(coalesce(p_concept, ''), '[[:cntrl:]<>]', '', 'g')), 80);
begin
  if not public.is_admin() then raise exception 'forbidden'; end if;
  if txt = '' then raise exception 'empty_concept'; end if;
  if p_amount is null or p_amount < 1 or p_amount > 2000000000 then raise exception 'bad_amount'; end if;
  select * into e from public.admin_expenses where id = p_id for update;
  if e.id is null then raise exception 'not_found'; end if;
  if e.fixed_id is not null then raise exception 'fixed_expense'; end if;
  if public.admin_month_closed(e.day) then raise exception 'month_closed'; end if;
  update public.admin_expenses set concept = txt, amount = p_amount where id = e.id;
end $$;

-- borrar un gasto variable (un gasto fijo se deja de repetir desde «Gastos fijos»)
create or replace function public.admin_delete_expense(p_id bigint) returns void
language plpgsql security definer set search_path = public as $$
declare e record;
begin
  if not public.is_admin() then raise exception 'forbidden'; end if;
  select * into e from public.admin_expenses where id = p_id;
  if e.id is null then return; end if;
  if e.fixed_id is not null then raise exception 'fixed_expense'; end if;
  if public.admin_month_closed(e.day) then raise exception 'month_closed'; end if;
  delete from public.admin_expenses where id = p_id;
end $$;

-- ---------- balance: comisiones − gastos fijos − gastos variables ----------
-- Números en vivo de un mes (hora Argentina). Cuenta lo cobrado por Mercado Pago que no se devolvió.
create or replace function public.admin_month_live(m date) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare tz text := 'America/Argentina/Buenos_Aires'; rate numeric := public.commission();
        m0 date := make_date(extract(year from m)::int, extract(month from m)::int, 1); m1 date; r jsonb;
begin
  m1 := (m0 + interval '1 month')::date;
  with b as (select x.*, public.booking_fee(x, rate) fee from public.bookings x
             where x.source = 'app' and x.paid_mp > 0 and (x.status in ('confirmed','done','no_show','cancelled_client') or (x.status = 'cancelled_provider' and x.settle_by_provider))
               and x.created_at >= (m0::timestamp at time zone tz) and x.created_at < (m1::timestamp at time zone tz)),
       g as (select amount, fixed_id from public.admin_expenses where day >= m0 and day < m1)
  select jsonb_build_object(
    'bookings',   (select count(*) from b),
    'charged',    (select coalesce(sum(paid_mp + case when client_fee > 0 then fee else 0 end), 0) from b),
    'deposits',   (select coalesce(sum(paid_mp - case when client_fee > 0 then 0 else fee end), 0) from b),
    'commission', (select coalesce(sum(fee), 0) from b),
    'expenses',   (select coalesce(sum(amount), 0) from g),
    'fixed',      (select coalesce(sum(amount), 0) from g where fixed_id is not null),
    'variable',   (select coalesce(sum(amount), 0) from g where fixed_id is null)) into r;
  return r;
end $$;

-- el balance de un año. Antes carga los gastos fijos que falten (por eso ya no es stable).
create or replace function public.admin_finance(p_year int) returns jsonb
language plpgsql security definer set search_path = public as $$
declare today date := (now() at time zone 'America/Argentina/Buenos_Aires')::date; y int := coalesce(p_year, extract(year from today)::int);
        ms jsonb := '[]'; m date; cj jsonb; v jsonb; ycl timestamptz;
begin
  if not public.is_admin() then raise exception 'forbidden'; end if;
  if y < 2024 or y > 2100 then raise exception 'bad_year'; end if;
  perform public.admin_fixed_sync();
  for m in select g::date from generate_series(make_date(y, 1, 1), make_date(y, 12, 1), interval '1 month') g loop
    select to_jsonb(ac) into cj from public.admin_closings ac where kind = 'month' and period = m;
    v := case when cj is not null then jsonb_build_object('bookings', cj->'bookings', 'charged', cj->'charged', 'deposits', cj->'deposits',
                                                          'commission', cj->'commission', 'expenses', cj->'expenses',
                                                          'fixed', cj->'expenses_fixed',
                                                          'variable', (cj->>'expenses')::bigint - (cj->>'expenses_fixed')::bigint)
              when m > today then jsonb_build_object('bookings', 0, 'charged', 0, 'deposits', 0, 'commission', 0, 'expenses', 0,
                                                     'fixed', 0, 'variable', 0)
              else public.admin_month_live(m) end;
    ms := ms || (v || jsonb_build_object('month', to_char(m, 'YYYY-MM'), 'closed_at', cj->'closed_at',
                                         'state', case when cj is not null then 'closed' when m > today then 'future'
                                                       when (m + interval '1 month')::date > today then 'open' else 'ended' end));
  end loop;
  select closed_at into ycl from public.admin_closings where kind = 'year' and period = make_date(y, 1, 1);
  return jsonb_build_object('year', y, 'months', ms, 'year_closed_at', ycl, 'can_close_year', make_date(y + 1, 1, 1) <= today,
    'current_month', to_char(public.month_start_ba(), 'YYYY-MM'),
    'expenses', (select coalesce(jsonb_agg(jsonb_build_object('id', id, 'day', to_char(day, 'YYYY-MM-DD'), 'concept', concept, 'amount', amount,
                                                              'fixed_id', fixed_id) order by day desc, id desc), '[]')
                 from public.admin_expenses where day >= make_date(y, 1, 1) and day < make_date(y + 1, 1, 1)),
    -- los gastos fijos (los dados de baja desde que empezaron no se muestran en ningún mes)
    'fixed_items', (select coalesce(jsonb_agg(jsonb_build_object('id', id, 'concept', concept, 'amount', amount,
                                                                 'since', to_char(since, 'YYYY-MM'), 'until', to_char(until_month, 'YYYY-MM'),
                                                                 'preset', preset is not null) order by id), '[]')
                    from public.admin_fixed_expenses where until_month is null or until_month >= since),
    'years', (select coalesce(jsonb_agg(jsonb_build_object('year', extract(year from period)::int, 'commission', commission, 'expenses', expenses,
                                                           'fixed', expenses_fixed, 'variable', expenses - expenses_fixed,
                                                           'bookings', bookings, 'closed_at', closed_at) order by period), '[]')
              from public.admin_closings where kind = 'year'));
end $$;

-- Cerrar un mes (cuando terminó) o un año (cuando terminó: cierra también sus meses abiertos). Igual que antes, con
-- los gastos fijos aparte y cargados antes de la foto.
create or replace function public.admin_close(p_kind text, p_period date) returns void
language plpgsql security definer set search_path = public as $$
declare today date := (now() at time zone 'America/Argentina/Buenos_Aires')::date; m0 date := date_trunc('month', p_period)::date; m date; v jsonb;
begin
  if not public.is_admin() then raise exception 'forbidden'; end if;
  if p_kind = 'month' then
    if (m0 + interval '1 month')::date > today then raise exception 'period_not_over'; end if;
    if exists (select 1 from public.admin_closings where kind = 'month' and period = m0) then raise exception 'already_closed'; end if;
    perform public.admin_fixed_sync();
    v := public.admin_month_live(m0);
    insert into public.admin_closings (kind, period, bookings, charged, deposits, commission, expenses, expenses_fixed, closed_by)
    values ('month', m0, (v->>'bookings')::int, (v->>'charged')::bigint, (v->>'deposits')::bigint, (v->>'commission')::bigint,
            (v->>'expenses')::bigint, (v->>'fixed')::bigint, auth.uid());
  elsif p_kind = 'year' then
    m0 := date_trunc('year', p_period)::date;
    if (m0 + interval '1 year')::date > today then raise exception 'period_not_over'; end if;
    if exists (select 1 from public.admin_closings where kind = 'year' and period = m0) then raise exception 'already_closed'; end if;
    perform public.admin_fixed_sync();
    for m in select g::date from generate_series(m0, (m0 + interval '11 months')::date, interval '1 month') g loop
      if not exists (select 1 from public.admin_closings where kind = 'month' and period = m) then
        v := public.admin_month_live(m);
        insert into public.admin_closings (kind, period, bookings, charged, deposits, commission, expenses, expenses_fixed, closed_by)
        values ('month', m, (v->>'bookings')::int, (v->>'charged')::bigint, (v->>'deposits')::bigint, (v->>'commission')::bigint,
                (v->>'expenses')::bigint, (v->>'fixed')::bigint, auth.uid());
      end if;
    end loop;
    insert into public.admin_closings (kind, period, bookings, charged, deposits, commission, expenses, expenses_fixed, closed_by)
    select 'year', m0, sum(bookings), sum(charged), sum(deposits), sum(commission), sum(expenses), sum(expenses_fixed), auth.uid()
      from public.admin_closings where kind = 'month' and period >= m0 and period < (m0 + interval '1 year')::date;
  else raise exception 'bad_kind'; end if;
end $$;

-- ---------- permisos ----------
revoke execute on function public.admin_month_closed(date), public.admin_fixed_sync(), public.admin_month_live(date)
  from public, anon, authenticated;
revoke execute on function public.admin_fixed_save(bigint, text, int, date), public.admin_fixed_stop(bigint, date),
  public.admin_update_expense(bigint, text, int), public.admin_delete_expense(bigint), public.admin_finance(int),
  public.admin_close(text, date) from public, anon;
grant execute on function public.admin_fixed_save(bigint, text, int, date), public.admin_fixed_stop(bigint, date),
  public.admin_update_expense(bigint, text, int), public.admin_delete_expense(bigint), public.admin_finance(int),
  public.admin_close(text, date) to authenticated;

-- ===================== 20261110175000_cuenta_suspendida.sql =====================
-- =====================================================================
-- TuTiempo · 10/11 · punto 11 · aviso de cuenta suspendida (D43)
--   - Al suspender, el admin puede escribir un motivo (opcional, hasta 280 letras) que ve el profesional: queda en
--     provider_private.suspended_reason (con suspended_at), aparte de las notas privadas del admin (admin_notes, que el
--     profesional sigue sin ver). Nadie lo lee directo de la tabla (no tiene grant de select): el profesional lo recibe con
--     my_setup (solo el suyo) y el admin con admin_providers. Al reactivarlo, el motivo se borra.
--   - admin_set_provider(pid, p_status, p_verified, p_reason default null): reemplaza a la de tres parámetros (se borra
--     esa firma para que una llamada con tres no sea ambigua). Lo demás, igual que en 20261028120000_exigir_dni.sql.
--   - Al pasar a 'suspended' y al volver de 'suspended' a 'active' (por cualquier camino: trigger providers_status_notice)
--     le queda un aviso en la campanita (provider_notices 'suspended' / 'reactivated'), un push (tipo 'account') y un
--     email (email_outbox, ahora también con avisos del profesional: notice_id). Son avisos del servicio: llegan siempre,
--     sin interruptor (como la confirmación y las cancelaciones del cliente, D25). Suspender a uno ya suspendido no
--     manda nada de nuevo.
--   - No cambia lo que pasa con los turnos ya reservados ni con los cobros (ver el informe del punto 11).
-- Idempotente y sin borrar datos.
-- =====================================================================
set search_path = public, extensions;

-- ---------- El motivo (lo ve el profesional) ----------
alter table public.provider_private add column if not exists suspended_reason text;
alter table public.provider_private add column if not exists suspended_at timestamptz;
alter table public.provider_private drop constraint if exists provider_private_suspended_reason_check;
alter table public.provider_private add constraint provider_private_suspended_reason_check
  check (suspended_reason is null or char_length(suspended_reason) between 1 and 280);
-- sin grant de select para authenticated: el dueño lee solo las columnas que ya tenía (20261025194744_dni.sql)

-- ---------- Tipos nuevos de aviso ----------
-- el de cuenta suspendida lleva lo que significa, el motivo (hasta 280 letras) y el contacto: hasta 800 letras (antes 600)
alter table public.provider_notices drop constraint if exists provider_notices_body_check;
alter table public.provider_notices add constraint provider_notices_body_check check (char_length(body) between 1 and 800);
alter table public.provider_notices drop constraint if exists provider_notices_kind_check;
alter table public.provider_notices add constraint provider_notices_kind_check
  check (kind in ('mp_refunded','mp_charged_back','mp_in_mediation','mp_reconnect','mp_cost','mp_connect','new_follower','mp_term','holiday',
                  'suspended','reactivated')) not valid;  -- not valid (11/11): la migración más nueva la vuelve a crear validada (TODO_EN_UNO.sql se puede volver a correr)
alter table public.push_outbox drop constraint if exists push_outbox_kind_check;
alter table public.push_outbox add constraint push_outbox_kind_check
  check (kind in ('conf','r24','r2','rev','bday','cancel','new_booking','client_cancel','cobros','mp_reconnect','new_follower','offer','news','holiday',
                  'account'));

-- ---------- La cola de emails, también para avisos del profesional ----------
-- cada fila es de un aviso al cliente (message_id) o de un aviso al profesional (notice_id), nunca de los dos
alter table public.email_outbox alter column message_id drop not null;
alter table public.email_outbox add column if not exists notice_id bigint references public.provider_notices(id) on delete cascade;
create unique index if not exists email_outbox_notice on public.email_outbox (notice_id) where notice_id is not null;
alter table public.email_outbox drop constraint if exists email_outbox_source_check;
alter table public.email_outbox add constraint email_outbox_source_check check (num_nonnulls(message_id, notice_id) = 1);
alter table public.email_outbox drop constraint if exists email_outbox_kind_check;
alter table public.email_outbox add constraint email_outbox_kind_check check (kind in ('conf','r24','r2','rev','bday','cancel','account')) not valid;  -- not valid (11/11): la migración más nueva la vuelve a crear validada (TODO_EN_UNO.sql se puede volver a correr)

-- ---------- Suspender (con motivo) y reactivar ----------
drop function if exists public.admin_set_provider(bigint, text, boolean);
create or replace function public.admin_set_provider(pid bigint, p_status text, p_verified boolean, p_reason text default null) returns void
language plpgsql security definer set search_path = public as $$
declare p record; ph jsonb; need_dni boolean := coalesce((select s.require_dni from public.app_settings s where s.id), true);
        why text := nullif(btrim(regexp_replace(coalesce(p_reason, ''), '\s+', ' ', 'g')), '');
begin
  if not public.is_admin() then raise exception 'forbidden'; end if;
  if p_status not in ('pending','active','suspended') then raise exception 'bad_status'; end if;
  if char_length(why) > 280 then raise exception 'reason_too_long'; end if;
  select pr.id, pr.owner_id, pr.status, pr.dni_verified, pp.dni_number, pp.dni_verified_at into p
    from public.providers pr left join public.provider_private pp on pp.provider_id = pr.id
   where pr.id = pid and pr.status <> 'deleted' for update of pr;
  if p.id is null then return; end if;
  if p_status = 'active' and not need_dni then
    -- sin DNI exigido: se activa y el sello de identidad queda como estaba
    update public.providers set status = 'active', updated_at = now() where id = pid;
  elsif p_status = 'active' then
    if not (p.dni_verified and p.dni_verified_at is not null) then
      if p.dni_number is null then raise exception 'dni_missing'; end if;
      ph := public.dni_photos(p.owner_id);
      if not ((ph->>'front')::boolean and (ph->>'back')::boolean) then raise exception 'dni_photos_missing'; end if;
    end if;
    update public.providers set status = 'active', dni_verified = true, updated_at = now() where id = pid;
    -- verificar con las fotos deja quién y cuándo (también a uno verificado antes del 2b, sin fecha)
    if not (p.dni_verified and p.dni_verified_at is not null) then
      update public.provider_private set dni_verified_at = now(), dni_verified_by = auth.uid() where provider_id = pid;
    end if;
  else
    -- 10/11: el motivo, antes de cambiar el estado (el aviso lo lleva). A uno ya suspendido solo se le cambia si se
    -- escribe uno nuevo (y no se le avisa de nuevo)
    if p_status = 'suspended' and (p.status <> 'suspended' or why is not null) then
      insert into public.provider_private (provider_id, suspended_reason) values (pid, why)
      on conflict (provider_id) do update set suspended_reason = excluded.suspended_reason;
    end if;
    update public.providers set status = p_status, dni_verified = coalesce(p_verified, dni_verified), updated_at = now() where id = pid;
  end if;
end $$;

-- el aviso al profesional cuando cambia su estado (desde el admin o desde cualquier otro lado)
create or replace function public.providers_status_notice() returns trigger
language plpgsql security definer set search_path = public as $$
declare why text; v_ref text := to_char(clock_timestamp() at time zone 'UTC', 'YYYYMMDDHH24MISSUS');
begin
  if new.status = 'suspended' and old.status is distinct from 'suspended' then
    update public.provider_private set suspended_at = now() where provider_id = new.id returning suspended_reason into why;
    insert into public.provider_notices (provider_id, kind, ref, body)
    values (new.id, 'suspended', v_ref,
            left('TuTiempo suspendió tu cuenta: no aparecés en el listado, no recibís reservas nuevas y no podés mandar avisos ' ||
                 'ni ofertas a tus seguidores.' || coalesce(' Motivo: ' || why || '.', '') ||
                 -- 10/11 (Bruno): lo que pasa con los turnos ya reservados (el mismo texto que el aviso fijo del panel)
                 ' Tus turnos ya reservados siguen en pie: atendelos como siempre (o cancelalos desde la Agenda, con devolución al cliente).' ||
                 ' Para resolverlo, escribinos por WhatsApp (2284 722825) o a contacto@tutiempo.com.ar.', 800))
    on conflict (provider_id, kind, ref) do nothing;
    -- el aviso de "activa de nuevo" anterior ya no corre
    update public.provider_notices set read_at = coalesce(read_at, now()) where provider_id = new.id and kind = 'reactivated';
  elsif old.status = 'suspended' and new.status = 'active' then
    update public.provider_private set suspended_reason = null, suspended_at = null where provider_id = new.id;
    insert into public.provider_notices (provider_id, kind, ref, body)
    values (new.id, 'reactivated', v_ref,
            'Tu cuenta está activa de nuevo: ya aparecés en el listado de TuTiempo, podés recibir reservas y escribirles a tus seguidores.')
    on conflict (provider_id, kind, ref) do nothing;
    update public.provider_notices set read_at = coalesce(read_at, now()) where provider_id = new.id and kind = 'suspended';
  end if;
  return null;
end $$;
drop trigger if exists providers_status_notice on public.providers;
create trigger providers_status_notice after update of status on public.providers
  for each row execute function public.providers_status_notice();

-- los avisos del prestador por push: igual que en 20261106210000_feriados.sql, más los de la cuenta (account)
create or replace function public.provider_notices_push() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  perform public.push_enqueue((select owner_id from public.providers where id = new.provider_id),
    case when new.kind in ('mp_reconnect','mp_connect') then 'mp_reconnect' when new.kind in ('new_follower','holiday') then new.kind
         when new.kind in ('suspended','reactivated') then 'account' else 'cobros' end,
    'notice', new.id, null,
    case when new.kind = 'new_follower' then now() + interval '1 day'
         when new.kind = 'holiday' and new.ref ~ '^\d{4}-\d{2}-\d{2}$' then least(now() + interval '8 days', (new.ref::date)::timestamp at time zone 'America/Argentina/Buenos_Aires')
         else now() + interval '3 days' end);
  return null;
end $$;

-- y por email (solo los de la cuenta; vale tres días)
create or replace function public.provider_notices_email() returns trigger
language plpgsql security definer set search_path = public as $$
declare owner uuid;
begin
  if new.kind not in ('suspended','reactivated') then return null; end if;
  select owner_id into owner from public.providers where id = new.provider_id;
  if owner is null then return null; end if;
  insert into public.email_outbox (notice_id, user_id, kind, expires_at)
  values (new.id, owner, 'account', now() + interval '3 days')
  on conflict do nothing;
  return null;
end $$;
drop trigger if exists provider_notices_email on public.provider_notices;
create trigger provider_notices_email after insert on public.provider_notices
  for each row execute function public.provider_notices_email();

-- ---------- Lo que manda email-send ----------
-- Igual que en 20261026033854_emails.sql, más los avisos del profesional (notice_id): el asunto según el aviso, el nombre
-- del negocio arriba y for_provider (el botón lleva al panel, no a Mis turnos). Un aviso de cuenta que ya no corresponde
-- (lo reactivaron antes de mandarlo, o al revés) no sale.
drop function if exists public.emails_due(int);
create or replace function public.emails_due(p_limit int default 50)
returns table (id bigint, to_email text, subject text, body text, provider_name text, site_url text, optional boolean, for_provider boolean)
language plpgsql security definer set search_path = public as $$
declare r record; skip text; subj text; site text := (select s.site_url from public.app_settings s where s.id);
begin
  for r in select o.id, o.kind, o.expires_at, o.user_id, coalesce(m.body, n.body) as body, coalesce(pm.name, pn.name) as pname,
                  n.kind as nkind, pn.status as pstatus, (o.notice_id is not null) as to_provider,
                  u.email, u.email_confirmed_at, coalesce(pr.email_notices, true) as wants, b.status as bstatus, b.starts_at,
                  b.starts_at at time zone public.provider_tz(b.provider_id) as lt
             from public.email_outbox o
             left join public.client_messages m on m.id = o.message_id
             left join public.providers pm on pm.id = m.provider_id
             left join public.provider_notices n on n.id = o.notice_id
             left join public.providers pn on pn.id = n.provider_id
             join auth.users u on u.id = o.user_id
             left join public.profiles pr on pr.id = o.user_id
             left join public.bookings b on b.id = o.booking_id
            where o.status = 'pending' and o.next_attempt_at <= now()
            order by o.next_attempt_at, o.id
            limit greatest(coalesce(p_limit, 50), 1)
            for update of o skip locked loop
    skip := case when not r.wants and public.email_optional(r.kind) then 'opt_out'
                 when r.email is null or r.email_confirmed_at is null then 'no_email'
                 when r.expires_at <= now() then 'stale'
                 when r.body is null or r.pname is null then 'stale'
                 when r.kind in ('r24','r2','conf') and (r.bstatus is distinct from 'confirmed' or r.starts_at <= now()) then 'stale'
                 when r.kind = 'account' and (r.pstatus = 'deleted' or (r.nkind = 'suspended') <> (r.pstatus = 'suspended')) then 'stale'
            end;
    if skip is not null then
      update public.email_outbox set status = 'skipped', skip_reason = skip where email_outbox.id = r.id;
      continue;
    end if;
    subj := case r.kind
      when 'account' then case r.nkind when 'suspended' then 'Tu cuenta de TuTiempo está suspendida' else 'Tu cuenta de TuTiempo está activa de nuevo' end
      when 'conf' then 'Tu turno en ' || r.pname || ' quedó confirmado'
      when 'r24'  then 'Mañana tenés turno en ' || r.pname
      when 'r2'   then 'Hoy a las ' || to_char(r.lt, 'HH24:MI') || ' tenés turno en ' || r.pname
      when 'rev'  then '¿Qué tal tu turno en ' || r.pname || '?'
      when 'bday' then '¡Feliz cumpleaños de parte de ' || r.pname || '!'
      else case r.bstatus
             when 'cancelled_provider' then r.pname || ' canceló tu turno'
             when 'expired' then 'No pudimos confirmar tu turno en ' || r.pname
             else 'Tu turno en ' || r.pname || ' quedó cancelado' end
    end;
    update public.email_outbox set next_attempt_at = now() + interval '15 minutes' where email_outbox.id = r.id;
    id := r.id; to_email := r.email; subject := left(subj, 200); body := r.body; provider_name := r.pname; site_url := site;
    optional := public.email_optional(r.kind); for_provider := r.to_provider;
    return next;
  end loop;
end $$;


-- push_due: igual que en 20261110120000_avisos_seguidores.sql (feriados + 'unfollowed'), más los avisos de la cuenta (account: suspendida / activa de nuevo).
-- Un aviso de cuenta que ya no corresponde (lo reactivaron antes de mandarlo, o al revés) no sale.
create or replace function public.push_due(p_limit int default 100)
returns table (id bigint, endpoint text, p256dh text, auth text, title text, body text, url text, tag text, ttl int, urgency text)
language plpgsql security definer set search_path = public as $$
declare r record; skip text; t text; b text; u text; who text; svc text; pname text; lt timestamp;
        b_status text; b_start timestamptz; b_pid bigint; b_svc text; b_client text;
        o_start timestamptz; o_pid bigint; o_slug text; o_body text; a_kind text; a_status text;
begin
  for r in select o.id, o.kind, o.source, o.source_id, o.booking_id, o.expires_at, s.endpoint, s.p256dh, s.auth,
                  coalesce(pr.push_notices, true) as wants, coalesce(pr.push_bookings, true) as wants_bookings,
                  coalesce(pr.push_followers, true) as wants_followers
             from public.push_outbox o
             join public.push_subscriptions s on s.id = o.subscription_id
             left join public.profiles pr on pr.id = o.user_id
            where o.status = 'pending' and o.next_attempt_at <= now()
            order by o.next_attempt_at, o.id
            limit greatest(coalesce(p_limit, 100), 1)
            for update of o skip locked loop
    b_status := null; b_start := null; b_pid := null; b_svc := null; b_client := null;
    o_start := null; o_pid := null; o_slug := null; o_body := null; a_kind := null; a_status := null;
    if r.booking_id is not null then
      select bb.status, bb.starts_at, bb.provider_id, bb.service_name, bb.client_name into b_status, b_start, b_pid, b_svc, b_client
        from public.bookings bb where bb.id = r.booking_id;
    end if;
    if r.kind = 'offer' then
      select so.starts_at, so.provider_id, p.slug, m.body into o_start, o_pid, o_slug, o_body
        from public.client_messages m
        join public.slot_offers so on so.id = m.ref::bigint
        join public.providers p on p.id = so.provider_id
       where m.id = r.source_id and m.kind = 'offer';
    end if;
    if r.kind = 'account' then
      select n.kind, p.status into a_kind, a_status
        from public.provider_notices n join public.providers p on p.id = n.provider_id where n.id = r.source_id;
    end if;
    skip := case when (public.push_optional(r.kind) and not r.wants) or (public.push_booking_kind(r.kind) and not r.wants_bookings)
                   or (r.kind = 'new_follower' and not r.wants_followers) then 'opt_out'
                 when r.expires_at <= now() then 'stale'
                 when r.kind in ('conf','r24','r2','new_booking') and (b_status is distinct from 'confirmed' or b_start <= now()) then 'stale'
                 when r.kind = 'client_cancel' and (b_start is null or b_start <= now()) then 'stale'
                 -- 10/11 (20261110120000_avisos_seguidores.sql): dejó de seguir al profesional → lo que quedaba en la cola de ese profesional ya no le llega
                 when r.kind in ('offer','news') and not exists (
                        select 1 from public.client_messages m join public.follows f on f.provider_id = m.provider_id and f.user_id = m.user_id
                         where m.id = r.source_id) then 'unfollowed'
                 when r.kind = 'offer' and (o_start is null or o_start <= now()) then 'stale'
                 -- 7/11 · feriados: ya eligió Abro o Cierro
                 when r.kind = 'holiday' and exists (select 1 from public.provider_notices n join public.provider_holidays d
                                                       on d.provider_id = n.provider_id and d.day::text = n.ref where n.id = r.source_id) then 'stale'
                 -- 10/11 · cuenta: el aviso de suspendida solo mientras lo esté; el de activa, solo si no la volvieron a suspender
                 when r.kind = 'account' and (a_kind is null or a_status = 'deleted' or (a_kind = 'suspended') <> (a_status = 'suspended')) then 'stale'
            end;
    if skip is not null then
      update public.push_outbox set status = 'skipped', skip_reason = skip where push_outbox.id = r.id;
      continue;
    end if;
    t := null; b := null; u := null;
    if r.source = 'message' then
      select p.name into pname from public.client_messages m join public.providers p on p.id = m.provider_id where m.id = r.source_id;
      lt := b_start at time zone public.provider_tz(b_pid);
      case r.kind
        when 'conf' then t := 'Turno confirmado'; b := pname || ' · ' || public.push_when(b_start, b_pid);
        when 'r24'  then t := 'Mañana tenés turno'; b := pname || ' a las ' || to_char(lt, 'HH24:MI');
        when 'r2'   then t := 'Hoy a las ' || to_char(lt, 'HH24:MI') || ' tenés turno'; b := pname || coalesce(' · ' || nullif(b_svc, ''), '');
        when 'rev'  then t := '¿Qué tal tu turno?'; b := 'Contale a ' || pname || ' cómo te fue';
        when 'bday' then t := '¡Feliz cumpleaños!'; b := 'De parte de ' || pname;
        when 'offer' then t := 'Turno libre en ' || pname; b := o_body;
        when 'news' then t := 'Novedad de ' || pname; select m.body into b from public.client_messages m where m.id = r.source_id;
        else t := case when b_status = 'expired' then 'No pudimos confirmar tu turno' else 'Se canceló tu turno' end;
             b := pname || '. Abrí TuTiempo para ver el detalle.';
      end case;
      u := case when r.kind = 'news' then '/' || (select p.slug from public.client_messages m join public.providers p on p.id = m.provider_id where m.id = r.source_id)
                when r.kind = 'offer' then '/' || o_slug || '?dia=' || to_char(o_start at time zone public.provider_tz(o_pid), 'YYYY-MM-DD')
                when r.booking_id is not null and r.kind in ('conf','r24','r2','cancel','rev') then '/turno/' || r.booking_id
                else '/mis-turnos' end;
    elsif r.source = 'booking' then
      -- del cliente, solo el nombre de pila (sin apellido ni teléfono)
      who := left(coalesce(nullif(split_part(trim(b_client), ' ', 1), ''), 'Un cliente'), 30);
      svc := coalesce(nullif(b_svc, ''), 'Turno');
      t := case r.kind when 'new_booking' then 'Nueva reserva' else 'Se canceló una reserva' end;
      b := who || ' · ' || svc || ' · ' || public.push_when(b_start, b_pid);
      u := '/panel/agenda?dia=' || to_char(b_start at time zone public.provider_tz(b_pid), 'YYYY-MM-DD');
    else
      -- C06 (V8): un seguidor nuevo, con su nombre de pila (lo guarda el aviso; nada más). 4/11: a la pestaña Seguidores
      if r.kind = 'account' then
        -- 10/11 · cuenta suspendida (D43): llega siempre (aviso del servicio), a la Agenda, donde está el aviso fijo
        t := case a_kind when 'suspended' then 'Tu cuenta está suspendida' else 'Tu cuenta está activa de nuevo' end;
        b := case a_kind when 'suspended' then 'No aparecés en TuTiempo ni recibís reservas nuevas. Abrí tu panel para ver cómo resolverlo.'
                         else 'Ya aparecés en TuTiempo y podés recibir reservas nuevas.' end;
        u := '/panel/agenda';
      elsif r.kind = 'holiday' then
        -- 7/11 · feriados: «El lunes 24/11 es feriado (…). ¿Abrís?», a Horarios (Próximos feriados)
        select n.body into b from public.provider_notices n where n.id = r.source_id;
        t := 'Feriado: ¿abrís?'; u := '/panel/horarios';
      elsif r.kind = 'new_follower' then
        select n.body into b from public.provider_notices n where n.id = r.source_id;
        t := 'Nuevo seguidor'; b := left(coalesce(b, 'Alguien empezó a seguirte'), 120); u := '/panel/clientes?ver=seguidores';
      -- C41/C42 (V6): el aviso de TuTiempo para conectar Mercado Pago por primera vez ("Avisarle" en el admin)
      elsif r.kind = 'mp_reconnect' and (select n.kind from public.provider_notices n where n.id = r.source_id) = 'mp_connect' then
        t := 'Conectá Mercado Pago'; b := 'Sin Mercado Pago no podés cobrar señas ni recibir reservas online. Conectalo desde tu perfil.';
        u := '/panel/perfil';
      else
        t := case r.kind when 'mp_reconnect' then 'Volvé a conectar Mercado Pago' else 'Novedad en tus cobros' end;
        b := case r.kind when 'mp_reconnect' then 'Hoy no podés cobrar señas. Conectalo desde tu perfil.' else 'Abrí tu panel para ver el detalle.' end;
        u := case r.kind when 'mp_reconnect' then '/panel/perfil' else '/panel/agenda' end;
      end if;
    end if;
    if t is null or b is null then
      update public.push_outbox set status = 'skipped', skip_reason = 'stale' where push_outbox.id = r.id;
      continue;
    end if;
    update public.push_outbox set next_attempt_at = now() + interval '2 minutes' where push_outbox.id = r.id;
    id := r.id; endpoint := r.endpoint; p256dh := r.p256dh; auth := r.auth; title := left(t, 80); body := left(b, 160); url := u;
    -- los avisos de un mismo turno se reemplazan entre sí en la pantalla (el recordatorio pisa a la confirmación)
    tag := case when r.booking_id is not null then 'turno-' || r.booking_id else r.kind || '-' || r.source_id end;
    -- cuánto la guarda el servicio de push si el dispositivo está apagado: hasta que vence, y nunca después del turno
    ttl := greatest(60, least(2419200, extract(epoch from (least(r.expires_at, case when r.kind in ('conf','r24','r2','new_booking') then b_start end) - now()))::int));
    urgency := case when r.kind in ('conf','cancel','r2','new_booking','client_cancel','mp_reconnect','account') then 'high' else 'normal' end;
    return next;
  end loop;
end $$;

-- ---------- Lo que lee el panel del profesional ----------
-- Igual que en 20261102090000_alta_por_pasos.sql, más la suspensión: {reason, since} solo mientras está suspendido
create or replace function public.my_setup() returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare pid bigint := public.my_provider(); p record; ph jsonb;
        need_dni boolean := coalesce((select s.require_dni from public.app_settings s where s.id), true);
begin
  if pid is null then return null; end if;
  -- sin fila de configuración (prestadores de antes, de la versión 31): ya estaban dados de alta, los 5 pasos hechos
  select pr.status, pr.owner_id, pr.dni_verified, pp.dni_number, coalesce(st.setup_done, '{1,2,3,4,5}') as steps,
         (select count(*) from public.services sv where sv.provider_id = pr.id and sv.active) as svcs,
         pp.suspended_reason, pp.suspended_at
    into p
    from public.providers pr
    left join public.provider_private pp on pp.provider_id = pr.id
    left join public.provider_settings st on st.provider_id = pr.id
   where pr.id = pid;
  ph := public.dni_photos(p.owner_id);
  return jsonb_build_object(
    'steps', to_jsonb(p.steps),
    'services', p.svcs,
    'mp', public.provider_can_charge(pid),
    'dni_required', need_dni,
    -- ya tiene número y las dos fotos (o lo verificaron antes)
    'dni_ok', p.dni_verified or (p.dni_number is not null and (ph->>'front')::boolean and (ph->>'back')::boolean),
    'status', p.status,
    -- 10/11 (D43): el motivo que escribió el admin al suspenderlo (no las notas privadas)
    'suspension', case when p.status = 'suspended' then jsonb_build_object('reason', p.suspended_reason, 'since', p.suspended_at) end);
end $$;

-- ---------- El admin ve el motivo en la ficha ----------
-- Igual que en 20261025194744_dni.sql, más suspended_reason
create or replace function public.admin_providers(p_status text default null) returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'forbidden'; end if;
  return (select coalesce(jsonb_agg(x order by x.pending desc, x.activity desc, x.created_at desc), '[]') from (
    select p.id, p.name, p.slug, p.status, p.dni_verified, p.owner_id, p.created_at, p.rating_avg, p.rating_count, p.activity, (p.status = 'pending') as pending,
           (select array_agg(pc.category_id order by pc.is_primary desc, pc.category_id) from public.provider_categories pc where pc.provider_id = p.id) as categories,
           (select count(*) from public.bookings b where b.provider_id = p.id and b.source = 'app' and b.status in ('confirmed','done') and b.starts_at >= date_trunc('month', now())) as bookings_month,
           pp.mp_connected, pp.dni_number, pp.dni_verified_at,
           (select pr.full_name from public.profiles pr where pr.id = pp.dni_verified_by) as dni_verified_by,
           public.dni_photos(p.owner_id) as dni_photos,
           (select coalesce(jsonb_agg(jsonb_build_object('id', n.id, 'body', n.body, 'at', n.created_at) order by n.created_at desc), '[]')
              from (select * from public.admin_notes an where an.provider_id = p.id order by an.created_at desc limit 30) n) as notes,
           case when p.status = 'suspended' then pp.suspended_reason end as suspended_reason
    from public.providers p left join public.provider_private pp on pp.provider_id = p.id
    where p.status <> 'deleted' and (p_status is null or p.status = p_status)
    order by (p.status = 'pending') desc, p.activity desc, p.created_at desc limit 500) x);
end $$;

-- ---------- Permisos ----------
revoke execute on function public.admin_set_provider(bigint, text, boolean, text), public.providers_status_notice(),
  public.provider_notices_push(), public.provider_notices_email(), public.emails_due(int), public.push_due(int),
  public.my_setup(), public.admin_providers(text) from public, anon, authenticated;
grant execute on function public.admin_set_provider(bigint, text, boolean, text), public.my_setup(), public.admin_providers(text) to authenticated;
grant execute on function public.emails_due(int), public.push_due(int) to service_role;


-- =====================================================================
-- 10/11 · decisión de Bruno sobre D43: un pago de seña que llega con el profesional suspendido (o no activo) SE DEVUELVE
--   - refunds.reason suma 'provider_suspended'.
--   - confirm_payment_core: igual que en 20261106150000_profesional_4_11.sql, más ese caso (después de booking_past):
--     el turno queda 'expired' con lo cobrado y se pide la devolución de todo, como los otros motivos. Lo usan el webhook,
--     mp-reconcile y Reprocesar (por confirm_payment).
--   - refunds_expired_notice: el aviso al cliente (app, push y email), con texto neutro y sin el link al perfil (no se ve).
--   - refunds_late_notice: el aviso al profesional (mp_refunded) también para este motivo.
--   - mp-create-preference ya no crea el cobro de un profesional no activo (provider_not_available).
-- =====================================================================
alter table public.refunds drop constraint if exists refunds_reason_check;
alter table public.refunds add constraint refunds_reason_check
  check (reason in ('provider_cancelled','slot_taken','booking_unavailable','amount_short','unknown_booking','admin','booking_past','provider_suspended'));

create or replace function public.confirm_payment_core(p_booking_ids bigint[], p_payment_id text, p_amount int,
                                                       p_provider bigint, p_account bigint, p_fee_mp int, p_collector text,
                                                       p_raw jsonb, p_status_detail text)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare ids bigint[] := array(select distinct x from unnest(coalesce(p_booking_ids, '{}')) x where x is not null);
        pid bigint; acct bigint; uid uuid; nm text; due int; fee_exp int; pay_id bigint; r record;
        left_amt int := greatest(coalesce(p_amount, 0), 0); pay int; fee_part int; mpf_part int; short boolean; why text;
        mp_pct numeric; cost_exp int; cost_mp int; mp_id text; cur_term text; got_term text; new_term text;
        reasons text[] := '{}'; ok int := 0; back int := 0; first_ok bigint;
begin
  pid := coalesce(p_provider, (select min(provider_id) from public.bookings where id = any(ids)));
  acct := coalesce(p_account, (select id from public.mp_accounts where provider_id = pid and status = 'active'));
  -- lo que se debía: seña + comisión + costo de Mercado Pago (D30) de los turnos de ESTE prestador que vinieron en el pago
  select sum(deposit + client_fee + mp_fee - paid_wallet), sum(client_fee), min(client_id::text)::uuid, min(client_name), max(mp_fee_pct)
    into due, fee_exp, uid, nm, mp_pct
    from public.bookings where id = any(ids) and provider_id = pid and source = 'app';
  due := coalesce(due, 0); fee_exp := coalesce(fee_exp, 0);
  -- D30: la comisión de Mercado Pago esperada (% del plazo sobre el total) y la que informa (fee_details, mercadopago_fee).
  -- Solo se compara si al cliente se le sumó un costo de Mercado Pago (% del plazo > 0).
  if coalesce(mp_pct, 0) > 0 then cost_exp := round(due * mp_pct / 100); end if;
  select round(sum((f->>'amount')::numeric))::int into cost_mp
    from jsonb_array_elements(case when jsonb_typeof(p_raw->'fee_details') = 'array' then p_raw->'fee_details' else '[]'::jsonb end) f
   where f->>'type' = 'mercadopago_fee' and (f->>'amount') ~ '^[0-9]+(\.[0-9]+)?$';
  -- 4/11 · Bloque 4 (cambia el plazo automático de D30): el plazo lo elige el profesional en Horarios. Si la comisión que
  -- informa Mercado Pago es la de OTRO plazo de la tabla del admin (con o sin IVA, $2 de margen), ya no se le cambia
  -- solo: el pago queda para revisar (mp_term_mismatch) y se le avisa cuál parece ser el plazo de su cuenta. Si no es la
  -- de ningún plazo, para revisar como antes (mp_cost_mismatch). Con todos los % en 0 no se detecta nada.
  if cost_mp is not null and due > 0 and pid is not null then
    cur_term := coalesce((select payout_term from public.provider_settings where provider_id = pid), 'instant');
    got_term := public.mp_term_match(due, cost_mp, cur_term);
    if got_term is not null and got_term <> cur_term then
      new_term := got_term;
      reasons := array_append(reasons, 'mp_term_mismatch');
    elsif got_term is null and cost_exp is not null then
      reasons := array_append(reasons, 'mp_cost_mismatch');
    end if;
  end if;
  if exists (select 1 from unnest(ids) x where not exists (select 1 from public.bookings b where b.id = x and b.provider_id = pid and b.source = 'app')) then
    reasons := array_append(reasons, 'other_provider');      -- turnos de otro prestador o que no existen: no se tocan
  end if;
  -- comisión: la que informa Mercado Pago tiene que ser la calculada por la base
  if fee_exp > 0 and p_fee_mp is null then reasons := array_append(reasons, 'fee_missing');
  elsif p_fee_mp is not null and p_fee_mp <> fee_exp then reasons := array_append(reasons, 'fee_mismatch'); end if;
  short := left_amt < due;                       -- D16: llegó menos → no se confirma nada y se devuelve todo
  if left_amt > due and due > 0 then reasons := array_append(reasons, 'amount_over'); end if;   -- D16: llegó más → se confirma y la diferencia se revisa

  insert into public.payments (mp_payment_id, provider_id, mp_account_id, collector_id, client_id, booking_ids, amount, fee_expected, fee_mp,
                               mp_status_detail, mp_cost, mp_cost_expected)
  values (p_payment_id, pid, acct, left(p_collector, 40), uid, ids, left_amt, fee_exp, p_fee_mp, left(p_status_detail, 60), cost_mp, cost_exp)
  returning id into pay_id;
  perform public.payment_log(pay_id, p_raw);

  for r in select * from public.bookings where id = any(ids) and provider_id = pid and source = 'app' order by starts_at for update loop
    pay := least(left_amt, r.deposit + r.client_fee + r.mp_fee - r.paid_wallet); left_amt := left_amt - pay;
    fee_part := least(pay, r.client_fee);
    mpf_part := least(pay - fee_part, r.mp_fee);   -- D30: lo que se sumó por Mercado Pago (no es del prestador ni de TuTiempo)
    why := null;
    if short then
      why := 'amount_short';
    elsif r.status not in ('hold', 'expired') or r.payment_id is not null then
      why := 'booking_unavailable';             -- cancelado (por el prestador, un bloqueo, una baja) o ya pagado por otro pago
    elsif r.starts_at <= now() then
      why := 'booking_past';                    -- D29: el pago llegó cuando el turno ya había empezado: se devuelve
    elsif not public.provider_is_active(r.provider_id) then
      why := 'provider_suspended';              -- D43 (10/11): el profesional no está activo (suspendido): se devuelve
    else
      begin
        update public.bookings set status = 'confirmed', hold_expires_at = null, payment_id = pay_id,
               paid_mp = pay - fee_part - mpf_part, app_fee = fee_part, paid_mp_fee = mpf_part
         where id = r.id;
        ok := ok + 1; first_ok := coalesce(first_ok, r.id);
      exception when exclusion_violation then
        why := 'slot_taken';                     -- el hold venció y otro tomó el horario
      end;
    end if;
    insert into public.payment_bookings (payment_id, booking_id, amount, fee, result, reason)
    values (pay_id, r.id, pay, fee_part, case when why is null then 'confirmed' else 'refund' end, why);
    if why is not null and pay > 0 then
      if r.status in ('hold', 'expired') and r.payment_id is null then
        -- lo canceló el sistema, no el prestador: 'expired' con lo cobrado (el cliente ve que se le devuelve y por qué)
        update public.bookings set status = 'expired', hold_expires_at = null, payment_id = pay_id,
               paid_mp = pay - fee_part - mpf_part, app_fee = fee_part, paid_mp_fee = mpf_part
         where id = r.id;
      end if;
      perform public.refund_request(r.id, pay_id, pay, why);
      back := back + 1;
    end if;
  end loop;
  -- nada de este prestador en el pago: se devuelve todo lo cobrado (sin turno)
  if not exists (select 1 from public.payment_bookings where payment_id = pay_id) and left_amt > 0 then
    perform public.refund_request(null, pay_id, left_amt, 'unknown_booking');
    left_amt := 0;
  end if;

  update public.payments set
    outcome = case when cardinality(reasons) > 0 then 'review' when ok > 0 and back = 0 then 'confirmed' when ok > 0 then 'partial' else 'refund' end,
    review_reasons = reasons, updated_at = now()
   where id = pay_id;
  -- D30: el prestador se entera si Mercado Pago le cobró otro % que el del plazo de su perfil (con los dos números)
  if 'mp_cost_mismatch' = any(reasons) and pid is not null then
    select mp_payment_id into mp_id from public.payments where id = pay_id;
    insert into public.provider_notices (provider_id, kind, ref, body)
    values (pid, 'mp_cost', left('costo-' || mp_id, 40),
            'Mercado Pago te cobró ' || public.pct_txt(cost_mp * 100.0 / nullif(due, 0)) || '% (' || public.money_txt(cost_mp) ||
            ') en vez de ' || public.pct_txt(mp_pct) || '% (' || public.money_txt(cost_exp) || ') en el pago n° ' || mp_id ||
            '. Si tu cuenta tiene otras tasas, avisanos.')
    on conflict (provider_id, kind, ref) do update set body = excluded.body;
  end if;
  -- 4/11: el plazo que parece tener su cuenta NO se cambia solo: se le avisa (con los dos plazos) para que lo revise
  if new_term is not null then
    select mp_payment_id into mp_id from public.payments where id = pay_id;
    insert into public.provider_notices (provider_id, kind, ref, body)
    values (pid, 'mp_term', left('plazo-' || new_term || '-' || mp_id, 40),
            'Mercado Pago te cobró la comisión de acreditar ' || public.term_txt(new_term) || ' (' || public.money_txt(cost_mp) ||
            ') y en Horarios tenés elegido ' || public.term_txt(cur_term) || ' (pago n° ' || mp_id || '). Si tu cuenta de ' ||
            'Mercado Pago acredita ' || public.term_txt(new_term) || ', cambiá el plazo en Horarios: así tus clientes pagan lo que corresponde.')
    on conflict (provider_id, kind, ref) do nothing;
  end if;
  if ok > 0 then
    if uid is not null then perform public.link_client(pid, uid, nm); end if;
    perform public.notify_booking(first_ok, 'conf');
  end if;
  return jsonb_build_object('status', 'processed', 'payment', pay_id, 'confirmed', ok, 'refunded', back, 'review', reasons, 'extra', left_amt);
end $$;

-- igual que en 20261031160000_pago_tarde.sql, más 'provider_suspended'
create or replace function public.refunds_late_notice() returns trigger
language plpgsql security definer set search_path = public as $$
declare total int; who text; why text; mp_id text;
begin
  if new.payment_id is null or new.reason not in ('slot_taken','booking_unavailable','amount_short','unknown_booking','booking_past','provider_suspended') then
    return new;
  end if;
  select coalesce(sum(amount), 0) into total from public.refunds
   where payment_id = new.payment_id and reason in ('slot_taken','booking_unavailable','amount_short','unknown_booking','booking_past','provider_suspended') and status <> 'cancelled';
  select coalesce((select b.client_name from public.bookings b where b.id = new.booking_id),
                  (select min(b.client_name) from public.bookings b where b.id = any(pm.booking_ids))), pm.mp_payment_id
    into who, mp_id from public.payments pm where pm.id = new.payment_id;
  why := case new.reason
           when 'slot_taken' then 'llegó cuando el horario ya no estaba libre'
           when 'booking_unavailable' then 'llegó cuando el turno ya no estaba disponible (cancelado o pagado por otro pago)'
           when 'amount_short' then 'llegó con un monto menor al de la reserva'
           when 'booking_past' then 'llegó después de la hora del turno'
           when 'provider_suspended' then 'llegó con tu cuenta suspendida'
           else 'no corresponde a ningún turno tuyo' end;
  insert into public.provider_notices (provider_id, kind, ref, body)
  values (new.provider_id, 'mp_refunded', left('tarde-' || coalesce(mp_id, new.payment_id::text), 40),
          'El pago ' || coalesce('de ' || nullif(who, ''), 'n° ' || mp_id) || ' ' || why || ': se le devuelve ' ||
          public.money_txt(total) || ' desde tu cuenta de Mercado Pago. No tenés que hacer nada.')
  on conflict (provider_id, kind, ref) do update set body = excluded.body;
  return new;
end $$;

-- igual que en 20261031160000_pago_tarde.sql, más 'provider_suspended' (sin el link al perfil)
create or replace function public.refunds_expired_notice() returns trigger
language plpgsql security definer set search_path = public as $$
declare b record; why text;
begin
  why := case new.reason when 'slot_taken' then 'el horario ya no estaba libre cuando se acreditó tu pago'
                         when 'booking_unavailable' then 'el turno ya no estaba disponible cuando se acreditó tu pago'
                         when 'amount_short' then 'el pago no alcanzó para el turno'
                         when 'booking_past' then 'tu pago se acreditó después de la hora del turno'
                         when 'provider_suspended' then 'por ahora no está tomando reservas' end;
  if why is null or new.booking_id is null then return null; end if;
  select bk.id, bk.provider_id, bk.client_id, bk.status, p.id as pid, p.name, p.slug into b
    from public.bookings bk join public.providers p on p.id = bk.provider_id where bk.id = new.booking_id;
  if b.id is null or b.client_id is null or b.status <> 'expired' then return null; end if;
  insert into public.client_messages (provider_id, user_id, body, kind, ref)
  values (b.provider_id, b.client_id,
          left(case when new.reason = 'provider_suspended'
                    -- D43: el perfil no se ve mientras está suspendido: sin el link para reservar de nuevo
                    then 'No pudimos confirmar tu turno del ' || public.booking_when(b.id) || ' en ' || b.name || ': ' || why ||
                         '. Te devolvemos todo lo que pagaste (' || public.money_txt(new.amount) || '). Podés buscar otro profesional en TuTiempo.'
                    else 'No pudimos confirmar tu turno del ' || public.booking_when(b.id) || ' en ' || b.name || ': ' || why ||
                         '. Te devolvemos ' || public.money_txt(new.amount) || '. Si querés, reservá de nuevo: ' || public.provider_link(b.pid, b.slug) end, 600),
          'cancel', b.id::text)
  on conflict do nothing;
  return null;
end $$;

-- ===================== 20261110190000_eliminar_bloquear.sql =====================
-- =====================================================================
-- TuTiempo · 10/11 · punto 10 · eliminar clientes y bloquear (D45)
--   Eliminar de la lista (Clientes del panel):
--     · contacto cargado a mano (sin cuenta): se borra su ficha (nombre, celular, cumpleaños, notas). Los turnos
--       pasados quedan con el nombre escrito (Agenda, Finanzas y Estadísticas no cambian);
--     · cliente de la app: provider_clients.hidden_at. Sale de Clientes, su historial no se toca y vuelve a aparecer
--       cuando confirma un turno nuevo (trigger bookings_unhide). No lo saca de Seguidores (D45.1).
--     · con turnos futuros, la app pregunta: cancelarlos (con la devolución de siempre, D08: cancel_by_provider) o
--       dejarlos. Sin elegir, la base no deja seguir (has_upcoming).
--   Bloquear (solo a quien tiene cuenta, D45.6): client_blocks (profesional, cuenta, desde cuándo).
--     · deja de seguirlo (sin avisar nada), sale de la lista de espera y no puede volver a seguirlo (follows_blocked);
--     · no puede reservar: book_slot y la lista de espera lo rechazan con 'no_slots' (el mismo mensaje neutro que
--       ve en el perfil); get_provider le da no_slots = true y sin horarios, y next_free_slot (las tarjetas) nada;
--     · no le llegan mensajes, novedades, ofertas ni el saludo de cumpleaños de ese profesional
--       (client_messages_marketing); lo que ya estaba en la cola de push o email de esos tipos no sale. Los avisos
--       de un turno que se le dejó (confirmación, recordatorios, cancelación, reseña) sí le llegan;
--     · si el profesional le cancela un turno, el aviso no dice «Reprogramalo cuando quieras» (D45.5) y en Mis
--       turnos no aparece «Reprogramar» (my_bookings: no_slots);
--     · si asiste a un turno que se le dejó puede dejar la reseña (no se toca); los sellos quedan (D45.3).
--   Lo que ve el bloqueado nunca dice «bloqueo»: la tabla no la puede leer y las respuestas usan no_slots.
-- Idempotente y sin borrar datos.
-- =====================================================================

-- ---------- Tablas ----------
create table if not exists public.client_blocks (
  provider_id bigint not null references public.providers(id) on delete cascade,
  user_id     uuid not null references auth.users(id) on delete cascade,
  created_at  timestamptz not null default now(),
  primary key (provider_id, user_id)
);
create index if not exists client_blocks_user on public.client_blocks (user_id);
alter table public.client_blocks enable row level security;
-- el profesional lee los suyos; se escribe solo con las funciones de abajo. El bloqueado no lee nada.
revoke all on public.client_blocks from public, anon, authenticated;
grant select on public.client_blocks to authenticated;
grant select on public.client_blocks to service_role;
drop policy if exists client_blocks_owner on public.client_blocks;
create policy client_blocks_owner on public.client_blocks for select to authenticated
  using (provider_id = (select public.my_provider()) or (select public.is_admin()));

-- cliente de la app sacado de la lista (lo escriben solo las funciones: no está en los grants de columna de S01)
alter table public.provider_clients add column if not exists hidden_at timestamptz;

-- ---------- Ayuda interna ----------
create or replace function public.client_blocked(p_provider bigint, p_user uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select p_provider is not null and p_user is not null
     and exists (select 1 from public.client_blocks where provider_id = p_provider and user_id = p_user)
$$;
revoke execute on function public.client_blocked(bigint, uuid) from public, anon, authenticated;

-- ---------- Cumplimiento en la base ----------
-- seguir: no a un profesional que te bloqueó (mensaje neutro)
create or replace function public.follows_blocked() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if public.client_blocked(new.provider_id, new.user_id) then raise exception 'follow_unavailable'; end if;
  return new;
end $$;
drop trigger if exists follows_blocked on public.follows;
create trigger follows_blocked before insert on public.follows
  for each row execute function public.follows_blocked();

-- lista de espera: tampoco
create or replace function public.waitlist_blocked() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if public.client_blocked(new.provider_id, new.user_id) then raise exception 'no_slots'; end if;
  return new;
end $$;
drop trigger if exists waitlist_blocked on public.waitlist;
create trigger waitlist_blocked before insert on public.waitlist
  for each row execute function public.waitlist_blocked();

-- reservar: el turno que pide el propio cliente (book_slot corre con su sesión). Lo que registra un pago (webhook,
-- sin sesión de cliente) no se frena: un pago aprobado nunca queda sin turno ni sin devolución.
create or replace function public.bookings_blocked() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.source = 'app' and new.client_id is not null and new.client_id = auth.uid()
     and public.client_blocked(new.provider_id, new.client_id) then
    raise exception 'no_slots';
  end if;
  return new;
end $$;
drop trigger if exists bookings_blocked on public.bookings;
create trigger bookings_blocked before insert on public.bookings
  for each row execute function public.bookings_blocked();

-- vuelve a la lista (Clientes) quien confirma un turno nuevo por la app después de que lo sacaron
create or replace function public.bookings_unhide() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.source = 'app' and new.client_id is not null and new.status = 'confirmed'
     and (tg_op = 'INSERT' or old.status is distinct from 'confirmed') then
    update public.provider_clients set hidden_at = null
     where provider_id = new.provider_id and user_id = new.client_id and hidden_at is not null;
  end if;
  return null;
end $$;
drop trigger if exists bookings_unhide on public.bookings;
create trigger bookings_unhide after insert or update of status on public.bookings
  for each row execute function public.bookings_unhide();

-- mensajes del profesional (los que manda él, novedades, ofertas y cumpleaños): no le llegan al bloqueado. El saludo
-- de cumpleaños tampoco a quien sacó de su lista (sale de la lista de clientes a la que se le manda). Los avisos de
-- un turno (conf, r24, r2, rev, cancel) sí.
create or replace function public.client_messages_marketing() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.kind in ('msg','bday','offer','news') and public.client_blocked(new.provider_id, new.user_id) then return null; end if;
  if new.kind = 'bday' and exists (select 1 from public.provider_clients c where c.provider_id = new.provider_id
                                     and c.user_id = new.user_id and c.hidden_at is not null) then
    return null;
  end if;
  return new;
end $$;
drop trigger if exists client_messages_marketing on public.client_messages;
create trigger client_messages_marketing before insert on public.client_messages
  for each row execute function public.client_messages_marketing();

-- ---------- Perfil público: con sesión del bloqueado, sin horarios (no_slots); sin sesión u otra cuenta, normal ----------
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

-- primer horario libre de las tarjetas (list_providers): el bloqueado ve «Sin turnos libres esta semana»
create or replace function public.next_free_slot(pid bigint, dur int default null) returns timestamptz
language plpgsql stable security definer set search_path = public as $$
declare tz text := public.provider_tz(pid); st record; d int; t timestamp; now_l timestamp; dd int; day date;
begin
  if public.client_blocked(pid, auth.uid()) then return null; end if;
  select * into st from public.provider_settings where provider_id = pid;
  if st is null or not st.online or not public.provider_can_charge(pid) then return null; end if;
  dd := coalesce(dur, (select min(duration_min) from public.services where provider_id = pid and active));
  if dd is null then return null; end if;
  now_l := (now() at time zone tz) + make_interval(mins => st.notice_min);
  for d in 0 .. st.ahead_days - 1 loop
    day := (now() at time zone tz)::date + d;
    select min(s) into t from public.slot_starts(pid, day, dd) s where s >= now_l;
    if t is not null then return t at time zone tz; end if;
  end loop;
  return null;
end $$;

-- ---------- Aviso de cancelación: al bloqueado, sin «Reprogramalo cuando quieras» (D45.5) ----------
create or replace function public.notify_booking(bid bigint, k text) returns void
language plpgsql security definer set search_path = public as $$
declare b record; t record; p record; lt timestamp; body text;
        dias text[] := array['domingo','lunes','martes','miércoles','jueves','viernes','sábado'];
begin
  if bid is null then return; end if;
  select * into b from public.bookings where id = bid;
  if b is null or b.client_id is null or b.source <> 'app' then return; end if;
  if k = 'cancel' then
    if b.settle_by_provider then
      select true as enabled, '{barberia} tuvo que cancelar tu turno del {dia} a las {hora}. {barberia} se va a comunicar con vos para devolverte la seña ($' ||
             replace(to_char(b.paid_mp + b.paid_wallet, 'FM999,999,999'), ',', '.') || ') o pasarte el turno a otro día.' as body into t;
    else
      select true as enabled, '{barberia} tuvo que cancelar tu turno del {dia} a las {hora}.' ||
             case when b.paid_mp > 0 then ' Te devolvemos todo lo que pagaste ($' || replace(to_char(b.paid_mp + least(b.client_fee, b.app_fee) + b.paid_mp_fee, 'FM999,999,999'), ',', '.') || ').' else '' end ||
             case when public.client_blocked(b.provider_id, b.client_id) then '' else ' Reprogramalo cuando quieras desde Mis turnos: {link}' end as body into t;
    end if;
  else
    select enabled, mt.body into t from public.message_templates mt where provider_id = b.provider_id and key = k;
    if t is null or not t.enabled then return; end if;
  end if;
  select id, name, address, slug into p from public.providers where id = b.provider_id;
  lt := b.starts_at at time zone public.provider_tz(b.provider_id);
  body := replace(replace(replace(replace(replace(replace(t.body,
            '{nombre}', split_part(coalesce(b.client_name, ''), ' ', 1)), '{barberia}', p.name),
            '{dia}', dias[extract(dow from lt)::int + 1] || ' ' || extract(day from lt)::int || '/' || extract(month from lt)::int),
            '{hora}', to_char(lt, 'HH24:MI')), '{direccion}', coalesce(p.address, '')), '{link}', public.provider_link(p.id, p.slug));
  if k = 'rev' and exists (select 1 from public.loyalty_events where booking_id = bid and kind = 'earn') then
    body := body || ' 🎟️ Sumaste 1 sello en tu tarjeta de ' || coalesce(b.service_name, 'este servicio') || '.';
  end if;
  insert into public.client_messages (provider_id, user_id, body, kind, ref)
  values (b.provider_id, b.client_id, left(body, 600), k, bid::text) on conflict do nothing;
end $$;

-- ---------- Mis turnos: no_slots (sin «Reprogramar» ni «Reservar de nuevo» con ese profesional) ----------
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
           public.client_blocked(b.provider_id, b.client_id) as no_slots
    from public.bookings b join public.providers p on p.id = b.provider_id join public.cities c on c.id = p.city_id
    left join public.services sv on sv.id = b.service_id
    left join lateral (select sum(r.amount)::int as amount, max(r.done_at) as done_at, min(r.reason) as reason,
                              bool_or(r.status in ('pending','failed')) as open
                       from public.refunds r where r.booking_id = b.id and r.status <> 'cancelled' having count(*) > 0) rf on true
    where b.client_id = auth.uid() and b.source = 'app'
    order by b.starts_at desc limit 200) x
$$;

-- ---------- Panel del profesional ----------
-- los turnos que vienen de una ficha (cliente de la app: por su cuenta; contacto a mano: por el nombre escrito)
create or replace function public.client_upcoming(p_provider bigint, p_user uuid, p_name text) returns setof bigint
language sql stable security definer set search_path = public as $$
  select b.id from public.bookings b
   where b.provider_id = p_provider and b.starts_at > now() and b.status in ('confirmed','hold') and b.source <> 'block'
     and ((p_user is not null and b.client_id = p_user)
          or (p_user is null and b.client_id is null and b.source = 'manual' and lower(b.client_name) = lower(p_name)))
   order by b.starts_at
$$;
revoke execute on function public.client_upcoming(bigint, uuid, text) from public, anon, authenticated;

-- cancela esos turnos con la regla de siempre (D08: se devuelve todo lo que pagó). Devuelve {cancelled, refund}.
create or replace function public.client_cancel_upcoming(p_provider bigint, p_user uuid, p_name text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare bid bigint; r jsonb; n int := 0; back int := 0;
begin
  for bid in select * from public.client_upcoming(p_provider, p_user, p_name) loop
    r := public.cancel_by_provider(bid);
    n := n + 1;
    back := back + coalesce((r->>'refund_mp')::int, 0);
  end loop;
  return jsonb_build_object('cancelled', n, 'refund', back);
end $$;
revoke execute on function public.client_cancel_upcoming(bigint, uuid, text) from public, anon, authenticated;

-- Eliminar de la lista. p_cancel: con turnos futuros, true los cancela (con devolución) y false los deja; null no hace
-- nada y avisa (has_upcoming). Contacto a mano: se borra. Cliente de la app: sale de Clientes (hidden_at).
create or replace function public.remove_client(p_client bigint, p_cancel boolean default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare pid bigint := public.my_provider(); c record; res jsonb := jsonb_build_object('cancelled', 0, 'refund', 0);
begin
  if pid is null then raise exception 'not_provider'; end if;
  select * into c from public.provider_clients where id = p_client and provider_id = pid for update;
  if c is null then raise exception 'not_found'; end if;
  if exists (select 1 from public.client_upcoming(pid, c.user_id, c.name)) then
    if p_cancel is null then raise exception 'has_upcoming'; end if;
    if p_cancel then res := public.client_cancel_upcoming(pid, c.user_id, c.name); end if;
  end if;
  if c.user_id is null then
    delete from public.provider_clients where id = c.id;
  else
    update public.provider_clients set hidden_at = now() where id = c.id;
  end if;
  return res || jsonb_build_object('deleted', c.user_id is null);
end $$;

-- Bloquear a una cuenta que reservó o que lo sigue. Mismo p_cancel que remove_client.
create or replace function public.block_client(p_user uuid, p_cancel boolean default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare pid bigint := public.my_provider(); res jsonb := jsonb_build_object('cancelled', 0, 'refund', 0);
begin
  if pid is null then raise exception 'not_provider'; end if;
  if p_user is null or p_user = auth.uid()
     or not (exists (select 1 from public.follows where provider_id = pid and user_id = p_user)
             or exists (select 1 from public.provider_clients where provider_id = pid and user_id = p_user)
             or exists (select 1 from public.bookings where provider_id = pid and client_id = p_user)) then
    raise exception 'not_found';
  end if;
  if exists (select 1 from public.client_upcoming(pid, p_user, null)) and p_cancel is null then
    raise exception 'has_upcoming';
  end if;
  -- primero el bloqueo: el aviso de cancelación ya sale sin «Reprogramalo»
  insert into public.client_blocks (provider_id, user_id) values (pid, p_user) on conflict do nothing;
  if p_cancel then res := public.client_cancel_upcoming(pid, p_user, null); end if;
  delete from public.follows where provider_id = pid and user_id = p_user;
  delete from public.waitlist where provider_id = pid and user_id = p_user;
  -- lo que ya estaba en la cola y no salió (mensajes, novedades, ofertas, cumpleaños de este profesional)
  update public.push_outbox o set status = 'skipped', skip_reason = 'opt_out'
    from public.client_messages m
   where o.source = 'message' and o.source_id = m.id and o.status = 'pending' and o.user_id = p_user
     and m.provider_id = pid and m.kind in ('msg','bday','offer','news');
  update public.email_outbox e set status = 'skipped', skip_reason = 'opt_out'
    from public.client_messages m
   where e.message_id = m.id and e.status = 'pending' and m.provider_id = pid and m.user_id = p_user
     and m.kind in ('msg','bday','offer','news');
  return res;
end $$;

-- Desbloquear: vuelve a poder reservar y seguir (no se lo vuelve a seguir solo) y, si ya era cliente, vuelve a Clientes
create or replace function public.unblock_client(p_user uuid) returns boolean
language plpgsql security definer set search_path = public as $$
declare pid bigint := public.my_provider(); n int;
begin
  if pid is null then raise exception 'not_provider'; end if;
  delete from public.client_blocks where provider_id = pid and user_id = p_user;
  get diagnostics n = row_count;
  return n > 0;
end $$;

-- Clientes → Bloqueados: nombre como en Clientes (o «Ana G.» si nunca reservó) y desde cuándo
create or replace function public.my_blocked() returns jsonb
language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x.user_id, 'name', x.name, 'photo', x.avatar_path, 'since', x.created_at,
                                               'client', x.client_id) order by x.created_at desc), '[]')
  from (select k.user_id, k.created_at, pf.avatar_path, pc.id as client_id,
               coalesce(pc.name, public.follower_label(pf.full_name)) as name
          from public.client_blocks k
          left join public.profiles pf on pf.id = k.user_id
          left join public.provider_clients pc on pc.provider_id = k.provider_id and pc.user_id = k.user_id
         where k.provider_id = public.my_provider()
         order by k.created_at desc limit 500) x
$$;

-- ---------- Permisos ----------
revoke execute on function public.follows_blocked(), public.waitlist_blocked(), public.bookings_blocked(), public.bookings_unhide(),
  public.client_messages_marketing() from public, anon, authenticated;
revoke execute on function public.remove_client(bigint, boolean), public.block_client(uuid, boolean), public.unblock_client(uuid),
  public.my_blocked() from public, anon;
grant execute on function public.remove_client(bigint, boolean), public.block_client(uuid, boolean), public.unblock_client(uuid),
  public.my_blocked() to authenticated;
grant execute on function public.get_provider(bigint), public.next_free_slot(bigint, int) to anon, authenticated;
grant execute on function public.my_bookings() to authenticated;

-- ===================== 20261110210000_stock_compra_venta.sql =====================
-- =====================================================================
-- TuTiempo · 10/11 · punto 9 · Productos: el stock solo cambia por una compra o por una venta
--   - Antes la app escribía products.stock directo (los botones + y − de Productos, «Compré más» y «Vender producto»
--     mandaban el número nuevo desde el navegador). Ahora el stock lo lleva la base:
--       · sube solo con una compra: product_buy (suma al stock y carga el gasto de productos del mes en la misma
--         transacción, ligado al producto y con la cantidad). Con el mes actual cerrado, no entra (month_closed), como
--         los gastos fijos;
--       · baja solo con una venta: el trigger walkins_stock descuenta la cantidad al guardar una venta (walkins de tipo
--         'product' con producto) y falla con no_stock si no alcanza; borrar la venta la devuelve y cambiar el producto o
--         la cantidad ajusta la diferencia;
--       · el producto nuevo con su stock inicial: product_add (el producto y, con precio de compra, el gasto «Stock
--         inicial» en la misma transacción). El insert directo sigue permitido (con stock inicial).
--   - La app ya no puede cambiar products.stock por update: la columna sale de los permisos de la app y el trigger
--     products_stock_guard lo frena igual (stock_locked) si alguna vez vuelve a tener el permiso. Las funciones de
--     arriba corren como su dueño y sí pueden; las tareas sin sesión (cron, SQL Editor) tampoco pasan por la regla.
--   - Las ventas viejas sin producto (product_id null) no tocan el stock, como antes.
-- Idempotente y sin borrar datos.
-- =====================================================================

-- ---------- columnas que la app puede cambiar en un producto (stock no) ----------
revoke update on public.products from authenticated;
grant update (name, price, cost, min_stock) on public.products to authenticated;

-- ---------- stock: nadie lo cambia por update desde la app ----------
create or replace function public.products_stock_guard() returns trigger
language plpgsql set search_path = public as $$
begin
  -- desde la app (authenticated/anon) no; las funciones security definer corren como su dueño y sí pueden
  if new.stock is distinct from old.stock and current_user in ('authenticated', 'anon') then
    raise exception 'stock_locked';
  end if;
  return new;
end $$;
drop trigger if exists products_stock_guard on public.products;
create trigger products_stock_guard before update of stock on public.products
  for each row execute function public.products_stock_guard();

-- ---------- la venta baja el stock; borrarla lo devuelve ----------
create or replace function public.walkins_stock() returns trigger
language plpgsql security definer set search_path = public as $$
declare
  old_on boolean := tg_op <> 'INSERT' and old.kind = 'product' and old.product_id is not null;
  new_on boolean := tg_op <> 'DELETE' and new.kind = 'product' and new.product_id is not null;
  n int;
begin
  -- un cambio que no toca el producto ni la cantidad no mueve el stock
  if tg_op = 'UPDATE' and old_on = new_on and old.product_id is not distinct from new.product_id
     and coalesce(old.qty, 1) = coalesce(new.qty, 1) then
    return null;
  end if;
  -- lo vendido antes vuelve al stock (si el producto ya no existe, no hay nada que devolver)
  if old_on then
    update public.products set stock = stock + coalesce(old.qty, 1) where id = old.product_id;
  end if;
  if new_on then
    n := coalesce(new.qty, 1);
    if not exists (select 1 from public.products p where p.id = new.product_id and p.provider_id = new.provider_id) then
      raise exception 'product_not_found';
    end if;
    update public.products set stock = stock - n where id = new.product_id and stock >= n;
    if not found then raise exception 'no_stock'; end if;
  end if;
  return null;
end $$;
drop trigger if exists walkins_stock on public.walkins;
create trigger walkins_stock after insert or update of kind, product_id, qty or delete on public.walkins
  for each row execute function public.walkins_stock();

-- ---------- la compra: suma al stock y carga el gasto del mes, todo junto ----------
-- p_cost es lo que pagó por todas las unidades (entero, en pesos). Devuelve el stock nuevo y el gasto cargado.
create or replace function public.product_buy(p_product bigint, p_qty int, p_cost int)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  pid bigint := public.my_provider();
  today date := (now() at time zone 'America/Argentina/Buenos_Aires')::date;
  pr record; st int; eid bigint;
begin
  if pid is null then raise exception 'not_provider'; end if;
  if p_qty is null or p_qty < 1 then raise exception 'bad_qty'; end if;
  if p_cost is null or p_cost < 1 then raise exception 'bad_amount'; end if;
  select p.id, p.name into pr from public.products p where p.id = p_product and p.provider_id = pid for update;
  if not found then raise exception 'product_not_found'; end if;
  if public.month_closed(pid, public.month_start_ba()) then raise exception 'month_closed'; end if;
  update public.products set stock = stock + p_qty where id = pr.id returning stock into st;
  insert into public.expenses (provider_id, concept, amount, category, spent_on, product_id, qty)
  values (pid, left('Compra: ' || pr.name || ' × ' || p_qty, 80), p_cost, 'Productos', today, pr.id, p_qty)
  returning id into eid;
  return jsonb_build_object('stock', st, 'expense_id', eid, 'spent_on', today);
end $$;

-- ---------- el producto nuevo con su stock inicial (y, con precio de compra, su gasto) ----------
create or replace function public.product_add(p_name text, p_price int, p_cost int, p_stock int, p_min int)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  pid bigint := public.my_provider();
  today date := (now() at time zone 'America/Argentina/Buenos_Aires')::date;
  nm text := btrim(coalesce(p_name, ''));
  st int := coalesce(p_stock, 0);
  spent int; prid bigint; eid bigint;
begin
  if pid is null then raise exception 'not_provider'; end if;
  if st < 0 or coalesce(p_min, 0) < 0 then raise exception 'bad_qty'; end if;
  if p_price is null or p_price < 0 or (p_cost is not null and p_cost < 0) then raise exception 'bad_amount'; end if;
  spent := case when coalesce(p_cost, 0) > 0 and st > 0 then st * p_cost else 0 end;   -- stock × precio de compra
  if spent > 0 and public.month_closed(pid, public.month_start_ba()) then raise exception 'month_closed'; end if;
  insert into public.products (provider_id, name, price, cost, stock, min_stock)
  values (pid, left(nm, 80), p_price, p_cost, st, coalesce(p_min, 0))
  returning id into prid;
  if spent > 0 then
    insert into public.expenses (provider_id, concept, amount, category, spent_on, product_id, qty)
    values (pid, left('Stock inicial: ' || left(nm, 80) || ' × ' || st, 80), spent, 'Productos', today, prid, st)
    returning id into eid;
  end if;
  return jsonb_build_object('id', prid, 'expense_id', eid, 'spent_on', today);
end $$;

-- ---------- «Ajustar stock» (aprobado por el dueño, 10/11): lo que sale sin venderse ----------
-- Solo resta: un producto roto, vencido o usado en el local. No es venta (no va a la caja) ni gasto (no va a los gastos
-- del mes): queda anotado acá, con su motivo. La app lo lee; lo escribe solo product_adjust.
create table if not exists public.stock_adjustments (
  id          bigint generated always as identity primary key,
  provider_id bigint not null references public.providers(id) on delete cascade,
  product_id  bigint references public.products(id) on delete set null,
  at          timestamptz not null default now(),
  qty         integer not null check (qty > 0),
  reason      text not null check (reason in ('broken', 'expired', 'in_use'))
);
create index if not exists stock_adjustments_product on public.stock_adjustments (product_id, at desc);
create index if not exists stock_adjustments_provider on public.stock_adjustments (provider_id, at desc);
alter table public.stock_adjustments enable row level security;
revoke all on public.stock_adjustments from public, anon, authenticated;
grant select on public.stock_adjustments to authenticated;   -- escribir, solo product_adjust
grant all on public.stock_adjustments to service_role;
drop policy if exists stock_adjustments_owner on public.stock_adjustments;
create policy stock_adjustments_owner on public.stock_adjustments for select to authenticated
  using (provider_id = (select public.my_provider()) or (select public.is_admin()));

-- resta p_qty del stock (sin pasar de lo que hay) y lo anota con su motivo. Devuelve el stock nuevo y el ajuste.
create or replace function public.product_adjust(p_product bigint, p_qty int, p_reason text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare pid bigint := public.my_provider(); st int; aid bigint; at_ timestamptz;
begin
  if pid is null then raise exception 'not_provider'; end if;
  if p_reason is null or p_reason not in ('broken', 'expired', 'in_use') then raise exception 'bad_reason'; end if;
  if p_qty is null or p_qty < 1 then raise exception 'bad_qty'; end if;
  perform 1 from public.products p where p.id = p_product and p.provider_id = pid for update;
  if not found then raise exception 'product_not_found'; end if;
  update public.products set stock = stock - p_qty where id = p_product and stock >= p_qty returning stock into st;
  if not found then raise exception 'no_stock'; end if;
  insert into public.stock_adjustments (provider_id, product_id, qty, reason) values (pid, p_product, p_qty, p_reason)
  returning id, at into aid, at_;
  return jsonb_build_object('stock', st, 'id', aid, 'at', at_);
end $$;

-- al dar de baja un negocio (status 'deleted': las funciones de baja borran sus ventas, gastos y productos), sus ajustes
-- también se borran. Borrar un solo producto no: sus ajustes quedan, sin producto, como sus ventas y compras.
create or replace function public.stock_adjustments_purge() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  delete from public.stock_adjustments where provider_id = new.id;
  return null;
end $$;
drop trigger if exists stock_adjustments_purge on public.providers;
create trigger stock_adjustments_purge after update of status on public.providers
  for each row when (new.status = 'deleted' and old.status is distinct from 'deleted')
  execute function public.stock_adjustments_purge();
revoke execute on function public.stock_adjustments_purge() from public, anon, authenticated;

revoke execute on function public.products_stock_guard(), public.walkins_stock() from public, anon, authenticated;
revoke execute on function public.product_buy(bigint, int, int), public.product_add(text, int, int, int, int),
  public.product_adjust(bigint, int, text) from public, anon;
grant execute on function public.product_buy(bigint, int, int), public.product_add(text, int, int, int, int),
  public.product_adjust(bigint, int, text) to authenticated;

-- ===================== 20261110220000_caja_7_dias.sql =====================
-- =====================================================================
-- TuTiempo · 10/11 · punto 8 · corregir la Caja de los últimos 7 días
--   - Un día de los últimos 7 (y hoy) se puede volver a abrir y corregir: lo cargado sin turno y las ventas (walkins) y
--     cómo se cobró el resto de los turnos (rest_method / rest_parts). Después se cierra de nuevo.
--   - Más de 7 días atrás: solo se ve (day_too_old). Con el mes de ese día cerrado en Finanzas no se reabre ni se
--     corrige nada: primero hay que reabrir el mes (month_closed). Con la caja del día cerrada no se corrige: primero
--     «Volver a abrir la caja» (day_closed). La base lo controla también si se escribe directo (triggers).
--   - Registro: los cambios hechos sobre un día que se volvió a abrir quedan en cash_day_log (qué y cuándo), que el
--     profesional ve en la Caja de ese día. Lo escriben solo los triggers.
--   - Las tareas internas (sin sesión: cron, SQL Editor) no pasan por estas reglas.
-- Idempotente y sin borrar datos.
-- =====================================================================

create table if not exists public.cash_day_log (
  id          bigint generated always as identity primary key,
  provider_id bigint not null references public.providers(id) on delete cascade,
  day         date not null,
  at          timestamptz not null default now(),
  kind        text not null check (kind in ('reopen','close','add','edit','delete','rest')),
  detail      text not null check (char_length(detail) between 1 and 240)
);
create index if not exists cash_day_log_day on public.cash_day_log (provider_id, day, at);
alter table public.cash_day_log enable row level security;
drop policy if exists cash_day_log_owner on public.cash_day_log;
create policy cash_day_log_owner on public.cash_day_log for select to authenticated
  using (provider_id = (select public.my_provider()) or (select public.is_admin()));
revoke all on public.cash_day_log from public, anon, authenticated;
grant select on public.cash_day_log to authenticated;

-- ---------- reglas ----------
-- "open" se puede corregir; si no, por qué no: day_too_old (más de 7 días), month_closed, day_closed
create or replace function public.cash_day_state(p_provider bigint, p_day date) returns text
language sql stable security definer set search_path = public as $$
  select case
    when p_day < (now() at time zone 'America/Argentina/Buenos_Aires')::date - 7 then 'day_too_old'
    when exists (select 1 from public.cash_closings c where c.provider_id = p_provider and c.kind = 'month'
                  and c.period = date_trunc('month', p_day)::date) then 'month_closed'
    when exists (select 1 from public.cash_closings c where c.provider_id = p_provider and c.kind = 'day' and c.period = p_day) then 'day_closed'
    else 'open' end
$$;

-- el día de caja de un movimiento sin turno y de un turno (en la hora del profesional)
create or replace function public.cash_day_of(p_provider bigint, p_at timestamptz) returns date
language sql stable security definer set search_path = public as $$
  select (p_at at time zone coalesce(public.provider_tz(p_provider), 'America/Argentina/Buenos_Aires'))::date
$$;

create or replace function public.cash_money(p int) returns text language sql immutable set search_path = public as $$
  select '$' || replace(to_char(coalesce(p, 0), 'FM999,999,999,990'), ',', '.')
$$;
create or replace function public.cash_medio(p text) returns text language sql immutable set search_path = public as $$
  select case p when 'cash' then 'Efectivo' when 'transfer' then 'Transferencia' when 'mp' then 'Mercado Pago' else coalesce(p, '—') end
$$;

-- ¿ese día se volvió a abrir después de cerrarlo? (desde ahí, todo cambio queda en el registro)
create or replace function public.cash_day_reopened(p_provider bigint, p_day date) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.cash_day_log l where l.provider_id = p_provider and l.day = p_day and l.kind = 'reopen')
$$;

create or replace function public.cash_day_log_add(p_provider bigint, p_day date, p_kind text, p_detail text) returns void
language sql security definer set search_path = public as $$
  insert into public.cash_day_log (provider_id, day, kind, detail) values (p_provider, p_day, p_kind, left(p_detail, 240))
$$;

-- ---------- lo cargado sin turno y las ventas ----------
create or replace function public.walkins_cash_guard() returns trigger
language plpgsql security definer set search_path = public as $$
declare st text;
begin
  if auth.uid() is null then return case when tg_op = 'DELETE' then old else new end; end if;
  if tg_op in ('UPDATE','DELETE') then
    st := public.cash_day_state(old.provider_id, public.cash_day_of(old.provider_id, old.at));
    if st <> 'open' then raise exception '%', st; end if;
  end if;
  if tg_op in ('INSERT','UPDATE') then
    st := public.cash_day_state(new.provider_id, public.cash_day_of(new.provider_id, new.at));
    if st <> 'open' then raise exception '%', st; end if;
  end if;
  return case when tg_op = 'DELETE' then old else new end;
end $$;
drop trigger if exists walkins_cash_guard on public.walkins;
create trigger walkins_cash_guard before insert or update or delete on public.walkins
  for each row execute function public.walkins_cash_guard();

create or replace function public.walkins_cash_log() returns trigger
language plpgsql security definer set search_path = public as $$
declare d date; what text;
begin
  if tg_op = 'DELETE' then
    d := public.cash_day_of(old.provider_id, old.at);
    if public.cash_day_reopened(old.provider_id, d) then
      perform public.cash_day_log_add(old.provider_id, d, 'delete', 'Borraste ' || old.description || ' · ' || public.cash_money(old.amount + old.tip) || ' en ' || public.cash_medio(old.method));
    end if;
    return old;
  end if;
  d := public.cash_day_of(new.provider_id, new.at);
  if not public.cash_day_reopened(new.provider_id, d) then return new; end if;
  if tg_op = 'INSERT' then
    perform public.cash_day_log_add(new.provider_id, d, 'add', 'Agregaste ' || new.description || ' · ' || public.cash_money(new.amount + new.tip) || ' en ' || public.cash_medio(new.method));
  elsif (old.amount + old.tip, old.method, old.description, old.at) is distinct from (new.amount + new.tip, new.method, new.description, new.at) then
    what := 'Cambiaste ' || old.description || ': ' || public.cash_money(old.amount + old.tip) || ' en ' || public.cash_medio(old.method)
            || ' → ' || case when new.description <> old.description then new.description || ' ' else '' end
            || public.cash_money(new.amount + new.tip) || ' en ' || public.cash_medio(new.method);
    perform public.cash_day_log_add(new.provider_id, d, 'edit', what);
  end if;
  return new;
end $$;
drop trigger if exists walkins_cash_log on public.walkins;
create trigger walkins_cash_log after insert or update or delete on public.walkins
  for each row execute function public.walkins_cash_log();

-- ---------- cómo se cobró el resto de un turno ----------
create or replace function public.bookings_rest_guard() returns trigger
language plpgsql security definer set search_path = public as $$
declare st text;
begin
  if auth.uid() is null or (new.rest_method is not distinct from old.rest_method and new.rest_parts is not distinct from old.rest_parts) then
    return new;
  end if;
  st := public.cash_day_state(new.provider_id, public.cash_day_of(new.provider_id, new.starts_at));
  if st <> 'open' then raise exception '%', st; end if;
  return new;
end $$;
drop trigger if exists bookings_rest_guard on public.bookings;
create trigger bookings_rest_guard before update of rest_method, rest_parts on public.bookings
  for each row execute function public.bookings_rest_guard();

create or replace function public.bookings_rest_log() returns trigger
language plpgsql security definer set search_path = public as $$
declare d date; how text;
begin
  if new.source = 'block' or (new.rest_method is not distinct from old.rest_method and new.rest_parts is not distinct from old.rest_parts) then
    return null;
  end if;
  d := public.cash_day_of(new.provider_id, new.starts_at);
  if not public.cash_day_reopened(new.provider_id, d) then return null; end if;
  how := case
    when new.rest_parts is not null and jsonb_typeof(new.rest_parts) = 'array' and jsonb_array_length(new.rest_parts) > 0 then
      (select string_agg(public.cash_money((x->>'amount')::int) || ' en ' || public.cash_medio(x->>'method'), ' + ') from jsonb_array_elements(new.rest_parts) x)
    when new.rest_method is not null then 'todo en ' || public.cash_medio(new.rest_method)
    else 'sin anotar' end;
  perform public.cash_day_log_add(new.provider_id, d, 'rest', 'Resto de ' || coalesce(nullif(new.client_name, ''), 'un cliente') || ': ' || how);
  return null;
end $$;
drop trigger if exists bookings_rest_log on public.bookings;
create trigger bookings_rest_log after update of rest_method, rest_parts on public.bookings
  for each row execute function public.bookings_rest_log();

-- ---------- volver a abrir y cerrar de nuevo ----------
create or replace function public.cash_closings_guard() returns trigger
language plpgsql security definer set search_path = public as $$
declare st text;
begin
  if auth.uid() is null or old.kind <> 'day' then return old; end if;
  st := public.cash_day_state(old.provider_id, old.period);
  -- reabrir un día: solo de los últimos 7 y con su mes abierto (day_closed es justamente lo que se está deshaciendo)
  if st in ('day_too_old', 'month_closed') then raise exception '%', st; end if;
  return old;
end $$;
drop trigger if exists cash_closings_guard on public.cash_closings;
create trigger cash_closings_guard before delete on public.cash_closings
  for each row execute function public.cash_closings_guard();

create or replace function public.cash_closings_log() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if tg_op = 'DELETE' then
    if old.kind = 'day' then
      perform public.cash_day_log_add(old.provider_id, old.period, 'reopen', 'Volviste a abrir la caja (estaba cerrada con ' || public.cash_money(old.income) || ')');
    end if;
    return old;
  end if;
  if new.kind = 'day' and public.cash_day_reopened(new.provider_id, new.period) then
    perform public.cash_day_log_add(new.provider_id, new.period, 'close', 'Cerraste la caja de nuevo: ' || public.cash_money(new.income));
  end if;
  return new;
end $$;
drop trigger if exists cash_closings_log on public.cash_closings;
create trigger cash_closings_log after insert or update or delete on public.cash_closings
  for each row execute function public.cash_closings_log();

-- para la app: el estado de un día de la caja (open, day_closed, month_closed, day_too_old)
create or replace function public.my_cash_day(p_day date) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare pid bigint := public.my_provider();
begin
  if pid is null then raise exception 'not_provider'; end if;
  return jsonb_build_object('state', public.cash_day_state(pid, p_day),
    'log', coalesce((select jsonb_agg(jsonb_build_object('at', l.at, 'kind', l.kind, 'detail', l.detail) order by l.at, l.id)
                       from public.cash_day_log l where l.provider_id = pid and l.day = p_day), '[]'));
end $$;

revoke execute on function public.cash_day_state(bigint, date), public.cash_day_of(bigint, timestamptz), public.cash_day_reopened(bigint, date),
  public.cash_day_log_add(bigint, date, text, text), public.walkins_cash_guard(), public.walkins_cash_log(), public.bookings_rest_guard(),
  public.bookings_rest_log(), public.cash_closings_guard(), public.cash_closings_log() from public, anon, authenticated;
revoke execute on function public.my_cash_day(date) from public, anon;
grant execute on function public.my_cash_day(date) to authenticated;

-- ===================== 20261110230000_deshacer_asistio.sql =====================
-- =====================================================================
-- TuTiempo · 10/11 · punto 4 · deshacer o editar «Asistió» (decidido por Bruno el 10/11)
--   - undo_attendance(turno, 'confirmed' | 'no_show'): el turno atendido vuelve a Confirmado o pasa a No vino.
--       · se borra el resto cobrado en el local (rest_parts y rest_method: sale de la Caja del día);
--       · se resta el sello que sumó ese turno (loyalty_events 'undo'). Si el cliente ya lo usó en un canje
--         (un canje de esa tarjeta después del sello, sin devolver), NO se puede deshacer: stamp_redeemed;
--       · la ficha del cliente: una visita menos, lo que gastó menos el precio, la última visita vuelve a la anterior;
--         con No vino, una falta más (como el botón «No vino»);
--       · el ranking de actividad lo corrige solo el trigger bookings_activity (deja de ser 'done');
--       · NUNCA hay devolución de Mercado Pago (D08) y el pedido de reseña que ya salió queda (una reseña que ya existe
--         también; una nueva ya no se puede dejar porque la base pide el turno atendido).
--   - Solo con la caja de ese día abierta (y el mes sin cerrar): si no, day_closed. Lo mismo para cambiar cómo se cobró
--     el resto (set_rest_method, set_rest_parts): antes se podía con la caja cerrada y el cierre dejaba de cerrar.
--   - attendance_undo_check(turno): lo que hace falta saber antes de confirmar (sello y caja), para el aviso de la app.
-- Idempotente y sin borrar datos.
-- =====================================================================

alter table public.loyalty_events drop constraint if exists loyalty_events_kind_check;
alter table public.loyalty_events add constraint loyalty_events_kind_check
  check (kind in ('earn','manual','redeem','refund','undo'));

-- un turno puede sumar su sello, perderlo al deshacer y volver a sumarlo si se marca Asistió de nuevo: el índice que
-- dejaba un solo evento por turno y tipo queda para los canjes y sus devoluciones. Que un turno no sume dos veces lo
-- asegura mark_booking (solo pasa de Confirmado a Atendido una vez por vuelta, con el turno bloqueado).
drop index if exists public.loyalty_events_once;
create unique index if not exists loyalty_events_once_redeem on public.loyalty_events (booking_id, kind)
  where booking_id is not null and kind in ('redeem', 'refund');

-- sellos: 'undo' resta un sello ganado (también con los sellos apagados, como la devolución)
create or replace function public.stamp_add(pid bigint, uid uuid, sid bigint, d integer, k text, bid bigint)
returns integer language plpgsql security definer set search_path = public as $$
declare n int;
begin
  -- C29: con los sellos apagados no se suma (la visita se marca igual) y no se canjea; la devolución y el deshacer sí
  if not public.stamps_enabled() then
    if k = 'earn' then
      return null;
    end if;
    if k in ('manual', 'redeem') then
      raise exception 'stamps_off';
    end if;
  end if;
  insert into public.loyalty_events (provider_id, user_id, service_id, kind, delta, booking_id) values (pid, uid, sid, k, d, bid);
  insert into public.loyalty_cards as lc (provider_id, user_id, service_id, stamps, earned, redeemed)
  values (pid, uid, sid, greatest(d, 0), case when k in ('earn','manual','undo') then greatest(d, 0) else 0 end, 0)
  on conflict (provider_id, user_id, service_id) do update set
    stamps   = lc.stamps + d,
    earned   = lc.earned + case when k in ('earn','manual','undo') then d else 0 end,
    redeemed = lc.redeemed + case when k = 'redeem' then -d when k = 'refund' then -d else 0 end,
    updated_at = now()
  returning stamps into n;
  return n;
end $$;

-- ¿la caja del día de ese turno (o su mes) está cerrada?
create or replace function public.booking_day_closed(p_provider bigint, p_starts timestamptz) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (
    select 1 from public.cash_closings c
     where c.provider_id = p_provider
       and ((c.kind = 'day' and c.period = (p_starts at time zone public.provider_tz(p_provider))::date)
         or (c.kind = 'month' and c.period = date_trunc('month', p_starts at time zone public.provider_tz(p_provider))::date)))
$$;

-- el sello que sumó un turno: 'none' (no sumó o ya se restó), 'undo' (se puede restar) o 'redeemed' (ya lo canjeó)
create or replace function public.attendance_stamp_state(p_booking bigint) returns text
language plpgsql stable security definer set search_path = public as $$
declare e record; have int;
begin
  select * into e from public.loyalty_events where booking_id = p_booking and kind = 'earn' order by id desc limit 1;
  if e.id is null or exists (select 1 from public.loyalty_events u where u.booking_id = p_booking and u.kind = 'undo' and u.id > e.id) then
    return 'none';
  end if;
  select stamps into have from public.loyalty_cards
   where provider_id = e.provider_id and user_id = e.user_id and service_id = e.service_id;
  if coalesce(have, 0) < e.delta
     or exists (select 1 from public.loyalty_events r
                 where r.provider_id = e.provider_id and r.user_id = e.user_id and r.service_id = e.service_id
                   and r.kind = 'redeem' and r.id > e.id
                   and not exists (select 1 from public.loyalty_events f where f.booking_id = r.booking_id and f.kind = 'refund')) then
    return 'redeemed';
  end if;
  return 'undo';
end $$;

-- antes de confirmar: qué pasa con el sello y si la caja de ese día está cerrada
create or replace function public.attendance_undo_check(p_booking bigint) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare b record;
begin
  select id, provider_id, status, source, starts_at into b from public.bookings where id = p_booking;
  if b.id is null or not public.owns_provider(b.provider_id) then raise exception 'not_found'; end if;
  return jsonb_build_object('status', b.status,
                            'stamp', public.attendance_stamp_state(b.id),
                            'day_closed', public.booking_day_closed(b.provider_id, b.starts_at));
end $$;

create or replace function public.undo_attendance(p_booking bigint, p_to text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare b record; tz text; st text; e record; prev date;
begin
  if p_to is null or p_to not in ('confirmed','no_show') then raise exception 'bad_status'; end if;
  select * into b from public.bookings where id = p_booking for update;
  if b.id is null or not public.owns_provider(b.provider_id) then raise exception 'not_found'; end if;
  if b.status <> 'done' or b.source = 'block' then raise exception 'bad_state'; end if;
  if public.booking_day_closed(b.provider_id, b.starts_at) then raise exception 'day_closed'; end if;
  st := public.attendance_stamp_state(b.id);
  if st = 'redeemed' then raise exception 'stamp_redeemed'; end if;
  if st = 'undo' then
    select * into e from public.loyalty_events where booking_id = b.id and kind = 'earn' order by id desc limit 1;
    perform public.stamp_add(e.provider_id, e.user_id, e.service_id, -e.delta, 'undo', b.id);
  end if;
  tz := public.provider_tz(b.provider_id);
  update public.bookings set status = p_to, rest_parts = null, rest_method = null where id = b.id;
  -- la última visita anterior de ese cliente (sin este turno)
  select max((x.starts_at at time zone tz)::date) into prev from public.bookings x
   where x.provider_id = b.provider_id and x.status = 'done' and x.id <> b.id
     and ((b.client_id is not null and x.client_id = b.client_id) or (b.client_id is null and lower(x.client_name) = lower(b.client_name)));
  update public.provider_clients c set
     visits = greatest(visits - 1, 0),
     no_shows = no_shows + (p_to = 'no_show')::int,
     total_spent = greatest(total_spent - b.price, 0),
     last_visit = case when last_visit = (b.starts_at at time zone tz)::date then prev else last_visit end
   where c.provider_id = b.provider_id
     and ((b.client_id is not null and c.user_id = b.client_id) or (b.client_id is null and lower(c.name) = lower(b.client_name)));
  return jsonb_build_object('status', p_to, 'stamp', st);
end $$;

-- cambiar cómo se cobró el resto: solo con la caja de ese día abierta
create or replace function public.set_rest_method(p_booking bigint, p_method text) returns text
language plpgsql security definer set search_path = public as $$
declare b record;
begin
  if p_method is not null and p_method not in ('cash','mp','transfer') then raise exception 'bad_method'; end if;
  select id, provider_id, status, source, starts_at into b from public.bookings where id = p_booking for update;
  if b.id is null or b.provider_id is distinct from public.my_provider() then raise exception 'forbidden'; end if;
  if b.source = 'block' or b.status <> 'done' then raise exception 'not_done'; end if;
  if public.booking_day_closed(b.provider_id, b.starts_at) then raise exception 'day_closed'; end if;
  update public.bookings set rest_method = p_method, rest_parts = null where id = p_booking;
  return p_method;
end $$;

create or replace function public.set_rest_parts(p_booking bigint, p_parts jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare b record; part jsonb; total int := 0; methods text[] := '{}'; clean jsonb := '[]'; amt int; m text;
begin
  select id, provider_id, status, source, price, paid_mp, paid_wallet, starts_at into b from public.bookings where id = p_booking for update;
  if b.id is null or b.provider_id is distinct from public.my_provider() then raise exception 'forbidden'; end if;
  if b.source = 'block' or b.status <> 'done' then raise exception 'not_done'; end if;
  if public.booking_day_closed(b.provider_id, b.starts_at) then raise exception 'day_closed'; end if;
  if p_parts is null or jsonb_typeof(p_parts) <> 'array' or jsonb_array_length(p_parts) not between 1 and 2 then
    raise exception 'bad_parts';
  end if;
  for part in select * from jsonb_array_elements(p_parts) loop
    m := part->>'method';
    if m is null or m not in ('cash','mp','transfer') then raise exception 'bad_method'; end if;
    if m = any(methods) then raise exception 'bad_parts'; end if;
    -- montos enteros en pesos (sin decimales ni texto)
    if coalesce(jsonb_typeof(part->'amount'), '') <> 'number' or coalesce(part->>'amount', '') !~ '^[0-9]+$' then raise exception 'bad_amount'; end if;
    amt := (part->>'amount')::int;
    if amt <= 0 then raise exception 'bad_amount'; end if;
    methods := methods || m;
    total := total + amt;
    clean := clean || jsonb_build_array(jsonb_build_object('method', m, 'amount', amt));
  end loop;
  if total > public.booking_rest(b.price, b.paid_mp, b.paid_wallet) then raise exception 'over_rest'; end if;
  update public.bookings set rest_parts = clean, rest_method = methods[1] where id = p_booking;
  return clean;
end $$;

revoke execute on function public.booking_day_closed(bigint, timestamptz), public.attendance_stamp_state(bigint)
  from public, anon, authenticated;
revoke execute on function public.undo_attendance(bigint, text), public.attendance_undo_check(bigint),
  public.set_rest_method(bigint, text), public.set_rest_parts(bigint, jsonb) from public, anon;
grant execute on function public.undo_attendance(bigint, text), public.attendance_undo_check(bigint),
  public.set_rest_method(bigint, text), public.set_rest_parts(bigint, jsonb) to authenticated;

-- ===================== 20261110240000_feriados_cerrados.sql =====================
-- 10/11 · Punto 13: feriados cerrados por defecto (cambia D39). Idempotente; no borra datos.
--
-- Antes: si el profesional no elegía, el feriado quedaba abierto, y «Cierro» lo bloqueaba con block_days (cancelando los
-- turnos de ese día, D09). Ahora: cuando el admin confirma los feriados del año, esos días quedan CERRADOS para todos los
-- profesionales (el turnero no ofrece horarios y la base no acepta reservas). El profesional los abre cuando quiera desde
-- Horarios → Próximos feriados («Voy a trabajar este día») y los puede volver a cerrar.
--   - El cierre NO se guarda como bloqueo: se calcula (holiday_closed). Por eso nunca cancela turnos: los que ya estaban
--     reservados ese día se mantienen y al profesional le llega el aviso «Tenés N turnos el <día>, que es feriado…»
--     (holiday_bookings_notices: al confirmar el año, cuando el admin agrega un feriado y al aplicar esta migración; uno
--     por profesional y día). Si el admin corrige la lista, el cambio vale solo, para los días que todavía no pasaron.
--   - provider_holidays sigue guardando lo que eligió: open = true, abre; open = false, lo dejó cerrado (no lo bloquea);
--     sin fila, cerrado por defecto. Las elecciones de antes se respetan: «Abro» sigue abierto y «Cierro» sigue cerrado
--     (con su bloqueo de block_days, que no se toca; si ahora lo abre, ese bloqueo se saca como antes).
--   - El aviso de 7 días antes: «El <día> es feriado y tu agenda está cerrada. ¿Vas a trabajar?» (con la cantidad de turnos
--     si los tiene), con «Abrir el día» / «Dejarlo cerrado». No sale si ya eligió.
--   - Los turnos que agenda a mano el profesional (source = 'manual') no pasan por acá: los puede cargar igual.
set search_path = public, extensions;

-- ---------- ¿El feriado está cerrado para este profesional? ----------
-- feriado de un año confirmado, que todavía no pasó (hora del profesional) y que no abrió
create or replace function public.holiday_closed(pid bigint, p_day date) returns boolean
language sql stable security definer set search_path = public as $$
  select pid is not null and p_day is not null
     and p_day >= (now() at time zone coalesce(public.provider_tz(pid), 'America/Argentina/Buenos_Aires'))::date
     and exists (select 1 from public.holidays h
                   join public.holiday_years hy on hy.year = extract(year from h.day)::int and hy.confirmed_at is not null
                  where h.day = p_day)
     and not exists (select 1 from public.provider_holidays d where d.provider_id = pid and d.day = p_day and d.open)
$$;

-- los turnos de un profesional que siguen en pie un día (por la app o agendados a mano; las reservas en pago, mientras valen)
create or replace function public.holiday_bookings(pid bigint, p_day date) returns int
language sql stable security definer set search_path = public as $$
  select count(*)::int from public.bookings b
   where b.provider_id = pid and b.source in ('app','manual')
     and (b.status = 'confirmed' or (b.status = 'hold' and b.hold_expires_at > now()))
     and b.starts_at >= p_day::timestamp at time zone coalesce(public.provider_tz(pid), 'America/Argentina/Buenos_Aires')
     and b.starts_at < (p_day + 1)::timestamp at time zone coalesce(public.provider_tz(pid), 'America/Argentina/Buenos_Aires')
$$;

-- ---------- El turnero de la base: un feriado cerrado no tiene horarios ----------
-- igual que en 20261101180000_turnos_duracion.sql (D31), más el feriado cerrado. Lo usan book_slot (slot_fits) y
-- next_free_slot (las tarjetas del listado): nadie reserva por la app ese día.
create or replace function public.slot_starts(pid bigint, p_day date, p_dur int, p_ignore bigint default null)
returns setof timestamp
language plpgsql stable security definer set search_path = public as $$
declare tz text := public.provider_tz(pid); h record; p timestamp; e timestamptz;
begin
  if pid is null or p_day is null or coalesce(p_dur, 0) <= 0 then return; end if;
  -- 10/11 · feriado cerrado (D39): sin horarios; los turnos que ya tenía ese día siguen en pie
  if public.holiday_closed(pid, p_day) then return; end if;
  for h in select opens, closes from public.provider_hours
           where provider_id = pid and dow = extract(dow from p_day)::int order by opens loop
    p := p_day + h.opens;
    while p + make_interval(mins => p_dur) <= p_day + h.closes loop
      select max(b.busy_until) into e from public.bookings b
       where b.provider_id = pid and b.status in ('hold','confirmed','done') and b.id is distinct from p_ignore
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

-- ---------- Los feriados cerrados de un profesional, para el turnero de la app (perfil público) ----------
-- solo las fechas (son públicas: los feriados nacionales que no abrió), de los que se pueden ver como get_provider
create or replace function public.provider_closed_days(pid bigint, p_from date, p_to date) returns table (day date)
language sql stable security definer set search_path = public as $$
  select h.day from public.holidays h
    join public.providers p on p.id = pid and (p.status = 'active' or p.owner_id = auth.uid() or public.is_admin())
   where p_from is not null and p_to is not null
     and h.day >= p_from and h.day <= least(p_to, p_from + 140)
     and public.holiday_closed(pid, h.day)
   order by h.day
$$;

-- ---------- Ofrecer un hueco (S19) en un feriado cerrado: no (nadie lo podría reservar) ----------
create or replace function public.slot_offers_holiday() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if public.holiday_closed(new.provider_id, (new.starts_at at time zone coalesce(public.provider_tz(new.provider_id), 'America/Argentina/Buenos_Aires'))::date) then
    raise exception 'holiday_closed';
  end if;
  return new;
end $$;
drop trigger if exists slot_offers_holiday on public.slot_offers;
create trigger slot_offers_holiday before insert on public.slot_offers for each row execute function public.slot_offers_holiday();

-- ---------- El profesional ----------
-- los próximos feriados de los años confirmados (hasta un año), con lo que eligió, si quedó cerrado, si ese día atiende
-- y cuántos turnos tiene ese día
create or replace function public.my_holidays() returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare pid bigint := public.my_provider(); tz text; today date;
begin
  if pid is null then return '[]'; end if;
  tz := coalesce(public.provider_tz(pid), 'America/Argentina/Buenos_Aires'); today := (now() at time zone tz)::date;
  return (select coalesce(jsonb_agg(jsonb_build_object(
      'day', h.day, 'name', h.name, 'kind', h.kind, 'open', ph.open, 'closed', ph.open is not true,
      'works', exists (select 1 from public.provider_hours ph2 where ph2.provider_id = pid and ph2.dow = extract(dow from h.day)::int),
      'bookings', public.holiday_bookings(pid, h.day)) order by h.day), '[]')
    from public.holidays h
    join public.holiday_years hy on hy.year = extract(year from h.day)::int and hy.confirmed_at is not null
    left join public.provider_holidays ph on ph.provider_id = pid and ph.day = h.day
   where h.day >= today and h.day <= today + 366);
end $$;

-- «Voy a trabajar este día» (true) / «Cerrar el día de nuevo» o «Dejarlo cerrado» (false). Cerrar ya no usa block_days:
-- solo guarda la elección y el día vuelve a quedar cerrado, sin cancelar nada (devuelve cuántos turnos tiene ese día).
-- Abrir uno que se había cerrado con el «Cierro» de antes saca ese bloqueo (los turnos cancelados entonces siguen cancelados).
create or replace function public.holiday_decide(p_day date, p_open boolean) returns jsonb
language plpgsql security definer set search_path = public as $$
declare pid bigint := public.my_provider(); tz text; h record; prev boolean;
begin
  if pid is null then raise exception 'not_provider'; end if;
  if p_open is null then raise exception 'bad_choice'; end if;
  tz := coalesce(public.provider_tz(pid), 'America/Argentina/Buenos_Aires');
  select hl.day, hl.name into h from public.holidays hl
    join public.holiday_years hy on hy.year = extract(year from hl.day)::int and hy.confirmed_at is not null
   where hl.day = p_day;
  if h.day is null then raise exception 'not_holiday'; end if;
  if h.day < (now() at time zone tz)::date then raise exception 'past_days'; end if;
  select open into prev from public.provider_holidays where provider_id = pid and day = p_day;
  if p_open and prev is false then
    delete from public.bookings where provider_id = pid and source = 'block' and coalesce(service_name, '') like '🏖️ Feriado%'
       and starts_at >= p_day::timestamp at time zone tz and starts_at < (p_day + 1)::timestamp at time zone tz;
  end if;
  insert into public.provider_holidays (provider_id, day, open, decided_at) values (pid, p_day, p_open, now())
  on conflict (provider_id, day) do update set open = excluded.open, decided_at = now();
  update public.provider_notices set read_at = coalesce(read_at, now())
   where provider_id = pid and kind in ('holiday','holiday_bookings') and ref = p_day::text;
  return jsonb_build_object('day', p_day, 'open', p_open, 'bookings', public.holiday_bookings(pid, p_day));
end $$;

-- ---------- Los avisos ----------
alter table public.provider_notices drop constraint if exists provider_notices_kind_check;
alter table public.provider_notices add constraint provider_notices_kind_check
  check (kind in ('mp_refunded','mp_charged_back','mp_in_mediation','mp_reconnect','mp_cost','mp_connect','new_follower','mp_term','holiday',
                  'suspended','reactivated','holiday_bookings')) not valid;  -- not valid (11/11): la migración más nueva la vuelve a crear validada (TODO_EN_UNO.sql se puede volver a correr)

-- «Tenés N turnos el <día>, que es feriado. Se mantienen; …»: a cada profesional con turnos en un feriado cerrado que no
-- pasó (de un año confirmado). p_day: solo ese día; null: todos. Una sola vez por profesional y día (unique de provider_notices).
create or replace function public.holiday_bookings_notices(p_day date default null) returns int
language plpgsql security definer set search_path = public as $$
declare n int := 0;
begin
  insert into public.provider_notices (provider_id, kind, ref, body)
  select x.pid, 'holiday_bookings', x.day::text,
         case when x.n = 1
              then 'Tenés 1 turno el ' || public.holiday_label(x.day) || ', que es feriado. Se mantiene; si no vas a trabajar, avisale y cancelalo (con devolución).'
              else 'Tenés ' || x.n || ' turnos el ' || public.holiday_label(x.day) || ', que es feriado. Se mantienen; si no vas a trabajar, avisales y cancelalos (con devolución).' end
    from (select p.id as pid, h.day, public.holiday_bookings(p.id, h.day) as n
            from public.holidays h
            join public.holiday_years hy on hy.year = extract(year from h.day)::int and hy.confirmed_at is not null
            join public.providers p on p.status <> 'deleted'
           where (p_day is null or h.day = p_day)
             and h.day >= (now() at time zone 'America/Argentina/Buenos_Aires')::date - 1
             and public.holiday_closed(p.id, h.day)) x
   where x.n > 0
  on conflict (provider_id, kind, ref) do nothing;
  get diagnostics n = row_count;
  return n;
end $$;

-- una vez por día (tt-holiday-notices): a cada profesional activo, por cada feriado cerrado de acá a 7 días que cae en un
-- día que atiende, que no bloqueó y sobre el que no eligió nada. Una sola vez por feriado.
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
     and not exists (select 1 from public.bookings b where b.provider_id = x.pid and b.source = 'block' and coalesce(b.service_name, '') like '🏖️%'
                       and b.starts_at >= x.day::timestamp at time zone x.tz and b.starts_at < (x.day + 1)::timestamp at time zone x.tz)
  on conflict (provider_id, kind, ref) do nothing;
  get diagnostics n = row_count;
  return n;
end $$;

-- el push de los avisos del prestador: igual que en 20261110175000_cuenta_suspendida.sql (account), más el aviso de turnos en
-- un feriado (holiday_bookings), con el tipo de push 'holiday' y que vale hasta el día del feriado
create or replace function public.provider_notices_push() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  perform public.push_enqueue((select owner_id from public.providers where id = new.provider_id),
    case when new.kind in ('mp_reconnect','mp_connect') then 'mp_reconnect' when new.kind = 'new_follower' then new.kind
         when new.kind in ('holiday','holiday_bookings') then 'holiday'
         when new.kind in ('suspended','reactivated') then 'account' else 'cobros' end,
    'notice', new.id, null,
    case when new.kind = 'new_follower' then now() + interval '1 day'
         when new.kind in ('holiday','holiday_bookings') and new.ref ~ '^\d{4}-\d{2}-\d{2}$'
           then greatest(now() + interval '1 hour', least(now() + interval '8 days', (new.ref::date)::timestamp at time zone 'America/Argentina/Buenos_Aires'))
         else now() + interval '3 days' end);
  return null;
end $$;

-- la campanita: igual que en 20261107120000_avisos_profesional.sql, con la fecha y la elección también en el aviso de turnos
create or replace function public.my_provider_notices() returns jsonb
language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', n.id, 'kind', n.kind, 'body', n.body, 'at', n.created_at, 'read', n.read_at is not null,
                                               'ref', case when n.kind in ('holiday','holiday_bookings') then n.ref end,
                                               'open', case when n.kind in ('holiday','holiday_bookings') then (select d.open from public.provider_holidays d where d.provider_id = n.provider_id and d.day::text = n.ref) end)
                            order by n.created_at desc), '[]')
  from (select * from public.provider_notices where provider_id = public.my_provider() and dismissed_at is null
         order by created_at desc limit 30) n
$$;

-- ---------- Admin ----------
-- confirmar el año: desde ahí sus feriados quedan cerrados para todos; a quien ya tiene turnos esos días, el aviso
create or replace function public.admin_holidays_confirm(p_year int) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'forbidden'; end if;
  if not exists (select 1 from public.holidays where extract(year from day) = p_year) then raise exception 'no_holidays'; end if;
  insert into public.holiday_years (year) values (p_year) on conflict do nothing;
  update public.holiday_years set confirmed_at = now(), confirmed_by = auth.uid(), source_changed = false where year = p_year;
  perform public.holiday_bookings_notices(d.day) from public.holidays d where extract(year from d.day) = p_year;
end $$;

-- corregir o agregar (igual que en 20261107140000_feriados_google.sql): en un año confirmado, el día nuevo queda cerrado
-- (si no pasó) y a quien ya tiene turnos ese día le llega el aviso
create or replace function public.admin_holiday_save(p_day date, p_name text, p_kind text) returns void
language plpgsql security definer set search_path = public as $$
declare nm text := left(btrim(regexp_replace(coalesce(p_name, ''), '[[:cntrl:]<>]', '', 'g')), 80);
begin
  if not public.is_admin() then raise exception 'forbidden'; end if;
  if p_day is null or extract(year from p_day) < 2020 or extract(year from p_day) > 2100 then raise exception 'bad_day'; end if;
  if nm = '' then raise exception 'bad_name'; end if;
  if p_kind not in ('inamovible','trasladable','puente','nacional') then raise exception 'bad_kind'; end if;
  insert into public.holiday_years (year) values (extract(year from p_day)::int) on conflict do nothing;
  insert into public.holidays (day, name, kind, source, updated_at) values (p_day, nm, p_kind, 'admin', now())
  on conflict (day) do update set name = excluded.name, kind = excluded.kind, source = 'admin', updated_at = now();
  perform public.holiday_bookings_notices(p_day);
end $$;

-- sacar un feriado: el día vuelve a abrir (se calcula). Los avisos de ese día que todavía no pasó dejan de verse (dirían
-- que la agenda está cerrada). Lo que eligieron los profesionales queda guardado (vale si se vuelve a agregar) y un
-- bloqueo del «Cierro» de antes no se toca: es del profesional.
create or replace function public.admin_holiday_delete(p_day date) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'forbidden'; end if;
  delete from public.holidays where day = p_day;
  if p_day >= (now() at time zone 'America/Argentina/Buenos_Aires')::date then
    update public.provider_notices set dismissed_at = coalesce(dismissed_at, now()), read_at = coalesce(read_at, now())
     where kind in ('holiday','holiday_bookings') and ref = p_day::text;
  end if;
end $$;

-- push_due: igual que en 20261110175000_cuenta_suspendida.sql ('unfollowed' y 'account'), con los dos avisos de feriado (10/11)
create or replace function public.push_due(p_limit int default 100)
returns table (id bigint, endpoint text, p256dh text, auth text, title text, body text, url text, tag text, ttl int, urgency text)
language plpgsql security definer set search_path = public as $$
declare r record; skip text; hday text; t text; b text; u text; who text; svc text; pname text; lt timestamp;
        b_status text; b_start timestamptz; b_pid bigint; b_svc text; b_client text;
        o_start timestamptz; o_pid bigint; o_slug text; o_body text; a_kind text; a_status text;
begin
  for r in select o.id, o.kind, o.source, o.source_id, o.booking_id, o.expires_at, s.endpoint, s.p256dh, s.auth,
                  coalesce(pr.push_notices, true) as wants, coalesce(pr.push_bookings, true) as wants_bookings,
                  coalesce(pr.push_followers, true) as wants_followers
             from public.push_outbox o
             join public.push_subscriptions s on s.id = o.subscription_id
             left join public.profiles pr on pr.id = o.user_id
            where o.status = 'pending' and o.next_attempt_at <= now()
            order by o.next_attempt_at, o.id
            limit greatest(coalesce(p_limit, 100), 1)
            for update of o skip locked loop
    b_status := null; b_start := null; b_pid := null; b_svc := null; b_client := null;
    o_start := null; o_pid := null; o_slug := null; o_body := null; a_kind := null; a_status := null;
    if r.booking_id is not null then
      select bb.status, bb.starts_at, bb.provider_id, bb.service_name, bb.client_name into b_status, b_start, b_pid, b_svc, b_client
        from public.bookings bb where bb.id = r.booking_id;
    end if;
    if r.kind = 'offer' then
      select so.starts_at, so.provider_id, p.slug, m.body into o_start, o_pid, o_slug, o_body
        from public.client_messages m
        join public.slot_offers so on so.id = m.ref::bigint
        join public.providers p on p.id = so.provider_id
       where m.id = r.source_id and m.kind = 'offer';
    end if;
    if r.kind = 'account' then
      select n.kind, p.status into a_kind, a_status
        from public.provider_notices n join public.providers p on p.id = n.provider_id where n.id = r.source_id;
    end if;
    skip := case when (public.push_optional(r.kind) and not r.wants) or (public.push_booking_kind(r.kind) and not r.wants_bookings)
                   or (r.kind = 'new_follower' and not r.wants_followers) then 'opt_out'
                 when r.expires_at <= now() then 'stale'
                 when r.kind in ('conf','r24','r2','new_booking') and (b_status is distinct from 'confirmed' or b_start <= now()) then 'stale'
                 when r.kind = 'client_cancel' and (b_start is null or b_start <= now()) then 'stale'
                 -- 10/11 (20261110120000_avisos_seguidores.sql): dejó de seguir al profesional → lo que quedaba en la cola de ese profesional ya no le llega
                 when r.kind in ('offer','news') and not exists (
                        select 1 from public.client_messages m join public.follows f on f.provider_id = m.provider_id and f.user_id = m.user_id
                         where m.id = r.source_id) then 'unfollowed'
                 when r.kind = 'offer' and (o_start is null or o_start <= now()) then 'stale'
                 -- 10/11 · feriados (D39): el de 7 días antes, si ya eligió; el de los turnos, si ya lo abrió; los dos, si el
                 -- admin sacó el feriado
                 when r.kind = 'holiday' and exists (select 1 from public.provider_notices n where n.id = r.source_id and (
                        not exists (select 1 from public.holidays h where h.day::text = n.ref)
                        or (n.kind = 'holiday' and exists (select 1 from public.provider_holidays d where d.provider_id = n.provider_id and d.day::text = n.ref))
                        or (n.kind = 'holiday_bookings' and exists (select 1 from public.provider_holidays d where d.provider_id = n.provider_id and d.day::text = n.ref and d.open)))) then 'stale'
                 -- 10/11 · cuenta: el aviso de suspendida solo mientras lo esté; el de activa, solo si no la volvieron a suspender
                 when r.kind = 'account' and (a_kind is null or a_status = 'deleted' or (a_kind = 'suspended') <> (a_status = 'suspended')) then 'stale'
            end;
    if skip is not null then
      update public.push_outbox set status = 'skipped', skip_reason = skip where push_outbox.id = r.id;
      continue;
    end if;
    t := null; b := null; u := null;
    if r.source = 'message' then
      select p.name into pname from public.client_messages m join public.providers p on p.id = m.provider_id where m.id = r.source_id;
      lt := b_start at time zone public.provider_tz(b_pid);
      case r.kind
        when 'conf' then t := 'Turno confirmado'; b := pname || ' · ' || public.push_when(b_start, b_pid);
        when 'r24'  then t := 'Mañana tenés turno'; b := pname || ' a las ' || to_char(lt, 'HH24:MI');
        when 'r2'   then t := 'Hoy a las ' || to_char(lt, 'HH24:MI') || ' tenés turno'; b := pname || coalesce(' · ' || nullif(b_svc, ''), '');
        when 'rev'  then t := '¿Qué tal tu turno?'; b := 'Contale a ' || pname || ' cómo te fue';
        when 'bday' then t := '¡Feliz cumpleaños!'; b := 'De parte de ' || pname;
        when 'offer' then t := 'Turno libre en ' || pname; b := o_body;
        when 'news' then t := 'Novedad de ' || pname; select m.body into b from public.client_messages m where m.id = r.source_id;
        else t := case when b_status = 'expired' then 'No pudimos confirmar tu turno' else 'Se canceló tu turno' end;
             b := pname || '. Abrí TuTiempo para ver el detalle.';
      end case;
      u := case when r.kind = 'news' then '/' || (select p.slug from public.client_messages m join public.providers p on p.id = m.provider_id where m.id = r.source_id)
                when r.kind = 'offer' then '/' || o_slug || '?dia=' || to_char(o_start at time zone public.provider_tz(o_pid), 'YYYY-MM-DD')
                when r.booking_id is not null and r.kind in ('conf','r24','r2','cancel','rev') then '/turno/' || r.booking_id
                else '/mis-turnos' end;
    elsif r.source = 'booking' then
      -- del cliente, solo el nombre de pila (sin apellido ni teléfono)
      who := left(coalesce(nullif(split_part(trim(b_client), ' ', 1), ''), 'Un cliente'), 30);
      svc := coalesce(nullif(b_svc, ''), 'Turno');
      t := case r.kind when 'new_booking' then 'Nueva reserva' else 'Se canceló una reserva' end;
      b := who || ' · ' || svc || ' · ' || public.push_when(b_start, b_pid);
      u := '/panel/agenda?dia=' || to_char(b_start at time zone public.provider_tz(b_pid), 'YYYY-MM-DD');
    else
      -- C06 (V8): un seguidor nuevo, con su nombre de pila (lo guarda el aviso; nada más). 4/11: a la pestaña Seguidores
      if r.kind = 'account' then
        -- 10/11 · cuenta suspendida (D43): llega siempre (aviso del servicio), a la Agenda, donde está el aviso fijo
        t := case a_kind when 'suspended' then 'Tu cuenta está suspendida' else 'Tu cuenta está activa de nuevo' end;
        b := case a_kind when 'suspended' then 'No aparecés en TuTiempo ni recibís reservas nuevas. Abrí tu panel para ver cómo resolverlo.'
                         else 'Ya aparecés en TuTiempo y podés recibir reservas nuevas.' end;
        u := '/panel/agenda';
      elsif r.kind = 'holiday' then
        -- 10/11 · feriados (D39): «El lunes 24/11 es feriado y tu agenda está cerrada. ¿Vas a trabajar?», a Horarios
        -- (Próximos feriados); «Tenés N turnos el …, que es feriado…», a la Agenda de ese día
        select n.body, case when n.kind = 'holiday_bookings' then n.ref end into b, hday from public.provider_notices n where n.id = r.source_id;
        if hday is not null then
          t := 'Turnos en un feriado'; u := '/panel/agenda?dia=' || hday;
        else
          t := 'Feriado: tu agenda está cerrada'; u := '/panel/horarios';
        end if;
      elsif r.kind = 'new_follower' then
        select n.body into b from public.provider_notices n where n.id = r.source_id;
        t := 'Nuevo seguidor'; b := left(coalesce(b, 'Alguien empezó a seguirte'), 120); u := '/panel/clientes?ver=seguidores';
      -- C41/C42 (V6): el aviso de TuTiempo para conectar Mercado Pago por primera vez ("Avisarle" en el admin)
      elsif r.kind = 'mp_reconnect' and (select n.kind from public.provider_notices n where n.id = r.source_id) = 'mp_connect' then
        t := 'Conectá Mercado Pago'; b := 'Sin Mercado Pago no podés cobrar señas ni recibir reservas online. Conectalo desde tu perfil.';
        u := '/panel/perfil';
      else
        t := case r.kind when 'mp_reconnect' then 'Volvé a conectar Mercado Pago' else 'Novedad en tus cobros' end;
        b := case r.kind when 'mp_reconnect' then 'Hoy no podés cobrar señas. Conectalo desde tu perfil.' else 'Abrí tu panel para ver el detalle.' end;
        u := case r.kind when 'mp_reconnect' then '/panel/perfil' else '/panel/agenda' end;
      end if;
    end if;
    if t is null or b is null then
      update public.push_outbox set status = 'skipped', skip_reason = 'stale' where push_outbox.id = r.id;
      continue;
    end if;
    update public.push_outbox set next_attempt_at = now() + interval '2 minutes' where push_outbox.id = r.id;
    id := r.id; endpoint := r.endpoint; p256dh := r.p256dh; auth := r.auth; title := left(t, 80); body := left(b, 160); url := u;
    -- los avisos de un mismo turno se reemplazan entre sí en la pantalla (el recordatorio pisa a la confirmación)
    tag := case when r.booking_id is not null then 'turno-' || r.booking_id else r.kind || '-' || r.source_id end;
    -- cuánto la guarda el servicio de push si el dispositivo está apagado: hasta que vence, y nunca después del turno
    ttl := greatest(60, least(2419200, extract(epoch from (least(r.expires_at, case when r.kind in ('conf','r24','r2','new_booking') then b_start end) - now()))::int));
    urgency := case when r.kind in ('conf','cancel','r2','new_booking','client_cancel','mp_reconnect','account') then 'high' else 'normal' end;
    return next;
  end loop;
end $$;

revoke execute on function public.push_due(int) from public, anon, authenticated;
grant execute on function public.push_due(int) to service_role;

-- ---------- Permisos ----------
revoke execute on function public.holiday_closed(bigint, date), public.holiday_bookings(bigint, date), public.slot_starts(bigint, date, int, bigint),
  public.slot_offers_holiday(), public.holiday_bookings_notices(date), public.holiday_notices(), public.provider_notices_push(),
  public.provider_closed_days(bigint, date, date), public.my_holidays(), public.holiday_decide(date, boolean), public.my_provider_notices(),
  public.admin_holidays_confirm(int), public.admin_holiday_save(date, text, text), public.admin_holiday_delete(date)
  from public, anon, authenticated;
grant execute on function public.slot_starts(bigint, date, int, bigint) to service_role;
grant execute on function public.provider_closed_days(bigint, date, date) to anon, authenticated;
grant execute on function public.my_holidays(), public.holiday_decide(date, boolean), public.my_provider_notices(),
  public.admin_holidays_confirm(int), public.admin_holiday_save(date, text, text), public.admin_holiday_delete(date) to authenticated;

-- ---------- Los que ya tienen turnos en un feriado que desde hoy queda cerrado (años ya confirmados) ----------
do $$ begin perform public.holiday_bookings_notices(); end $$;

-- ===================== 20261111000000_mp_firma.sql =====================
-- 11/11 · H06: los avisos de Mercado Pago rechazados por firma.
-- - mp_webhook_events.diag: con qué se armó el texto firmado de un aviso rechazado (de dónde salió data.id, request-id,
--   ts, el texto armado, cuántos v1 trajo y sus primeros 8 caracteres, cuántas claves se probaron). Nunca la clave ni la
--   firma completa. Solo lo lee el admin (como el resto de la tabla).
-- - mp_webhook_status: la última firma válida, por prestador (0: aviso sin prestador). La escribe mp-webhook
--   (mp_webhook_ok) cada vez que una firma valida.
-- - admin_review: el aviso de "Para revisar" sigue mientras haya un rechazo posterior a la última firma válida de ese
--   prestador ('active'); se apaga solo cuando los avisos vuelven a validar. Los descartados, agrupados por motivo
--   ('webhook_groups').

-- ---------- Diagnóstico del rechazo ----------
alter table public.mp_webhook_events add column if not exists diag jsonb;
alter table public.mp_webhook_events drop constraint if exists mp_webhook_events_diag_check;
alter table public.mp_webhook_events add constraint mp_webhook_events_diag_check
  check (diag is null or (jsonb_typeof(diag) = 'object' and octet_length(diag::text) <= 2000));

drop function if exists public.mp_webhook_event(text, bigint, bigint, text, text);
create or replace function public.mp_webhook_event(p_payment_id text, p_provider bigint, p_account bigint, p_reason text,
                                                   p_detail text default null, p_diag jsonb default null) returns void
language plpgsql security definer set search_path = public as $$
declare pay text := nullif(left(regexp_replace(coalesce(p_payment_id, ''), '[^A-Za-z0-9_-]', '', 'g'), 40), '');
        prov bigint := (select id from public.providers where id = p_provider);
        acc bigint := (select id from public.mp_accounts where id = p_account);
        det text := nullif(left(btrim(regexp_replace(coalesce(p_detail, ''), '[[:cntrl:]<>]', ' ', 'g')), 160), '');
        dg jsonb := case when jsonb_typeof(p_diag) = 'object' then p_diag end;
        hit bigint;
begin
  -- un diagnóstico demasiado largo no se guarda entero: queda la marca
  if dg is not null and octet_length(dg::text) > 2000 then dg := jsonb_build_object('truncated', true); end if;
  if (select count(*) from public.mp_webhook_events where last_at > now() - interval '1 hour') >= 500 then return; end if;
  update public.mp_webhook_events set hits = hits + 1, last_at = now(), detail = coalesce(det, detail), diag = coalesce(dg, diag)
   where id = (select id from public.mp_webhook_events
                where reason = p_reason and mp_payment_id is not distinct from pay and provider_id is not distinct from prov
                  and last_at > now() - interval '24 hours'
                order by last_at desc limit 1)
  returning id into hit;
  if hit is null then
    insert into public.mp_webhook_events (mp_payment_id, provider_id, mp_account_id, reason, detail, diag)
    values (pay, prov, acc, p_reason, det, dg);
  end if;
end $$;

-- ---------- Última firma válida ----------
create table if not exists public.mp_webhook_status (
  provider_key bigint primary key,                       -- providers.id, o 0 si el aviso no dice de qué prestador es
  last_ok_at   timestamptz not null default now(),
  last_ok_via  text check (char_length(last_ok_via) <= 80),   -- con qué variante validó ('principal' si es la documentada)
  ok_hits      bigint not null default 1
);
alter table public.mp_webhook_status enable row level security;
revoke all on public.mp_webhook_status from public, anon, authenticated;
grant select on public.mp_webhook_status to authenticated;
grant select, insert, update on public.mp_webhook_status to service_role;
drop policy if exists mp_webhook_status_read on public.mp_webhook_status;
create policy mp_webhook_status_read on public.mp_webhook_status for select to authenticated using ((select public.is_admin()));

create or replace function public.mp_webhook_ok(p_provider bigint, p_via text) returns void
language sql security definer set search_path = public as $$
  insert into public.mp_webhook_status as s (provider_key, last_ok_at, last_ok_via)
  values (coalesce((select id from public.providers where id = p_provider), 0), now(),
          nullif(left(regexp_replace(coalesce(p_via, ''), '[[:cntrl:]<>]', ' ', 'g'), 80), ''))
  on conflict (provider_key) do update set last_ok_at = now(), last_ok_via = excluded.last_ok_via,
                                           ok_hits = least(s.ok_hits + 1, 1000000000)
$$;
revoke execute on function public.mp_webhook_ok(bigint, text) from public, anon, authenticated;
grant execute on function public.mp_webhook_ok(bigint, text) to service_role;
revoke execute on function public.mp_webhook_event(text, bigint, bigint, text, text, jsonb) from public, anon, authenticated;
grant execute on function public.mp_webhook_event(text, bigint, bigint, text, text, jsonb) to service_role;

-- ¿un rechazo sigue sin una firma válida después? La del mismo prestador; un rechazo sin prestador, cualquiera.
create or replace function public.mp_webhook_rejected_open(p_provider bigint, p_last timestamptz) returns boolean
language sql stable security definer set search_path = public as $$
  select p_last > coalesce(case when p_provider is null then (select max(last_ok_at) from public.mp_webhook_status)
                                else (select last_ok_at from public.mp_webhook_status where provider_key = p_provider) end,
                           '-infinity'::timestamptz)
$$;
revoke execute on function public.mp_webhook_rejected_open(bigint, timestamptz) from public, anon, authenticated;

-- ---------- Para revisar: igual que en 20261101120000_cobro_d30.sql, con el diagnóstico, los grupos y 'active' ----------
create or replace function public.admin_review() returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'forbidden'; end if;
  return jsonb_build_object(
    'refunds', (select coalesce(jsonb_agg(x order by x.failed desc, x.created_at), '[]') from (
      select r.id, r.amount, r.reason, r.status, r.attempts, r.last_error, r.last_attempt_at, r.next_attempt_at, r.created_at,
             r.mp_payment_id, (r.status = 'failed') as failed, p.name as provider_name, b.client_name, b.starts_at
      from public.refunds r left join public.providers p on p.id = r.provider_id left join public.bookings b on b.id = r.booking_id
      where r.status = 'failed' or (r.status = 'pending' and r.attempts > 0)
      order by r.created_at limit 200) x),
    'payments', (select coalesce(jsonb_agg(x order by x.created_at), '[]') from (
      select pm.id, pm.mp_payment_id, pm.amount, pm.fee_expected, pm.fee_mp, pm.mp_status, pm.review_reasons, pm.created_at,
             pm.mp_cost, pm.mp_cost_expected,
             pm.collector_id, (pm.mp_account_id is not null) as refundable_from_app, public.payment_reprocessable(pm.id) as reprocessable,
             -- lo que falta devolver: lo cobrado que no respalda un turno que sigue en pie, menos lo ya devuelto o pedido
             greatest(pm.amount
                      - coalesce((select sum(pb.amount) from public.payment_bookings pb join public.bookings b on b.id = pb.booking_id
                                  where pb.payment_id = pm.id and pb.result = 'confirmed'
                                    and b.status in ('confirmed','done','no_show','cancelled_client')), 0)
                      - coalesce((select sum(r.amount) from public.refunds r where r.payment_id = pm.id and r.status <> 'cancelled'), 0), 0) as refundable,
             p.name as provider_name, (select min(b.client_name) from public.bookings b where b.payment_id = pm.id) as client_name
      from public.payments pm left join public.providers p on p.id = pm.provider_id
      where pm.outcome = 'review' and pm.review_resolved_at is null
      order by pm.created_at limit 200) x),
    -- cuentas que hoy no pueden cobrar o devolver por un error de su llave: las que cobran, y las de solo devoluciones
    -- que todavía tienen devoluciones pendientes
    'accounts', (select coalesce(jsonb_agg(x order by x.error_at), '[]') from (
      select a.id, a.mp_user_id, a.status, a.last_error, coalesce(a.last_error_at, a.connected_at) as error_at, p.name as provider_name,
             (select count(*) from public.refunds r where r.mp_account_id = a.id and r.status in ('pending','failed')) as refunds_pending
      from public.mp_accounts a join public.providers p on p.id = a.provider_id
      where a.last_error is not null and a.status <> 'purged'
        and (a.status = 'active' or exists (select 1 from public.refunds r where r.mp_account_id = a.id and r.status in ('pending','failed')))
      order by coalesce(a.last_error_at, a.connected_at) limit 200) x),
    -- los descartados de los últimos 30 días (el detalle de cada uno, con su diagnóstico)
    'webhook_events', (select coalesce(jsonb_agg(x order by x.last_at desc), '[]') from (
      select e.id, e.mp_payment_id, e.reason, e.detail, e.diag, e.hits, e.created_at, e.last_at, p.name as provider_name
      from public.mp_webhook_events e left join public.providers p on p.id = e.provider_id
      where e.last_at > now() - interval '30 days'
      order by e.last_at desc limit 200) x),
    -- y agrupados por motivo: cuántos avisos (hits), en cuántos registros y el último
    'webhook_groups', (select coalesce(jsonb_agg(x order by x.last_at desc), '[]') from (
      select e.reason, sum(e.hits) as hits, count(*) as rows, max(e.last_at) as last_at
      from public.mp_webhook_events e
      where e.last_at > now() - interval '30 days'
      group by e.reason) x),
    -- avisos rechazados antes de procesar (casi siempre, Mercado Pago mal configurado) y pagos sin aviso, últimos 7 días.
    -- 'active': hay un rechazo sin una firma válida después (del mismo prestador): el aviso sigue hasta que vuelvan a validar.
    'webhook_alert', (select jsonb_build_object(
        'rejected', coalesce(sum(e.hits) filter (where e.reason in ('bad_signature','stale_signature','no_signature','bad_request','config_error')), 0),
        'rejected_last', max(e.last_at) filter (where e.reason in ('bad_signature','stale_signature','no_signature','bad_request','config_error')),
        'rejected_reason', (select e2.reason from public.mp_webhook_events e2
                             where e2.last_at > now() - interval '7 days'
                               and e2.reason in ('bad_signature','stale_signature','no_signature','bad_request','config_error')
                             order by e2.last_at desc limit 1),
        'active', coalesce(bool_or(public.mp_webhook_rejected_open(e.provider_id, e.last_at))
                             filter (where e.reason in ('bad_signature','stale_signature','no_signature','bad_request','config_error')), false),
        'last_ok', (select max(s.last_ok_at) from public.mp_webhook_status s),
        'recovered', count(*) filter (where e.reason = 'recovered'),
        'recovered_last', max(e.last_at) filter (where e.reason = 'recovered'))
      from public.mp_webhook_events e where e.last_at > now() - interval '7 days'));
end $$;
grant execute on function public.admin_review() to authenticated;

-- ===================== 20261111120000_mp_ipn.sql =====================
-- 11/11 · H06 (causa encontrada): los avisos rechazados por firma eran los IPN (formato viejo, ?id=…&topic=payment) que
-- Mercado Pago manda a la notification_url además de los de formato Webhooks (?data.id=…&type=payment). Los IPN no se
-- firman con la clave de Webhooks. Desde ahora las preferencias piden solo Webhooks (source_news=webhooks) y un IPN que
-- llegue igual (de un cobro abierto antes) queda como 'ipn_ignored': se responde 200 (Mercado Pago no reintenta), se
-- adelanta la consulta de los cobros del prestador y no se usa para nada más. Sigue prendiendo el aviso de "Para
-- revisar" hasta que valide un aviso con formato Webhooks del mismo prestador.

alter table public.mp_webhook_events drop constraint if exists mp_webhook_events_reason_check;
alter table public.mp_webhook_events add constraint mp_webhook_events_reason_check check (reason in (
  'unknown_provider','payment_not_found','wrong_collector','bad_currency',            -- después de consultar el pago
  'bad_signature','stale_signature','no_signature','bad_request','config_error',     -- antes de procesar (rechazados)
  'ipn_ignored',                                                                      -- aviso IPN sin firma válida (11/11)
  'recovered'));                                                                      -- pago sin aviso, lo encontró mp-reconcile

-- ---------- Para revisar: igual que en 20261111000000_mp_firma.sql, con 'ipn_ignored' entre los rechazados ----------
create or replace function public.admin_review() returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'forbidden'; end if;
  return jsonb_build_object(
    'refunds', (select coalesce(jsonb_agg(x order by x.failed desc, x.created_at), '[]') from (
      select r.id, r.amount, r.reason, r.status, r.attempts, r.last_error, r.last_attempt_at, r.next_attempt_at, r.created_at,
             r.mp_payment_id, (r.status = 'failed') as failed, p.name as provider_name, b.client_name, b.starts_at
      from public.refunds r left join public.providers p on p.id = r.provider_id left join public.bookings b on b.id = r.booking_id
      where r.status = 'failed' or (r.status = 'pending' and r.attempts > 0)
      order by r.created_at limit 200) x),
    'payments', (select coalesce(jsonb_agg(x order by x.created_at), '[]') from (
      select pm.id, pm.mp_payment_id, pm.amount, pm.fee_expected, pm.fee_mp, pm.mp_status, pm.review_reasons, pm.created_at,
             pm.mp_cost, pm.mp_cost_expected,
             pm.collector_id, (pm.mp_account_id is not null) as refundable_from_app, public.payment_reprocessable(pm.id) as reprocessable,
             -- lo que falta devolver: lo cobrado que no respalda un turno que sigue en pie, menos lo ya devuelto o pedido
             greatest(pm.amount
                      - coalesce((select sum(pb.amount) from public.payment_bookings pb join public.bookings b on b.id = pb.booking_id
                                  where pb.payment_id = pm.id and pb.result = 'confirmed'
                                    and b.status in ('confirmed','done','no_show','cancelled_client')), 0)
                      - coalesce((select sum(r.amount) from public.refunds r where r.payment_id = pm.id and r.status <> 'cancelled'), 0), 0) as refundable,
             p.name as provider_name, (select min(b.client_name) from public.bookings b where b.payment_id = pm.id) as client_name
      from public.payments pm left join public.providers p on p.id = pm.provider_id
      where pm.outcome = 'review' and pm.review_resolved_at is null
      order by pm.created_at limit 200) x),
    -- cuentas que hoy no pueden cobrar o devolver por un error de su llave: las que cobran, y las de solo devoluciones
    -- que todavía tienen devoluciones pendientes
    'accounts', (select coalesce(jsonb_agg(x order by x.error_at), '[]') from (
      select a.id, a.mp_user_id, a.status, a.last_error, coalesce(a.last_error_at, a.connected_at) as error_at, p.name as provider_name,
             (select count(*) from public.refunds r where r.mp_account_id = a.id and r.status in ('pending','failed')) as refunds_pending
      from public.mp_accounts a join public.providers p on p.id = a.provider_id
      where a.last_error is not null and a.status <> 'purged'
        and (a.status = 'active' or exists (select 1 from public.refunds r where r.mp_account_id = a.id and r.status in ('pending','failed')))
      order by coalesce(a.last_error_at, a.connected_at) limit 200) x),
    -- los descartados de los últimos 30 días (el detalle de cada uno, con su diagnóstico)
    'webhook_events', (select coalesce(jsonb_agg(x order by x.last_at desc), '[]') from (
      select e.id, e.mp_payment_id, e.reason, e.detail, e.diag, e.hits, e.created_at, e.last_at, p.name as provider_name
      from public.mp_webhook_events e left join public.providers p on p.id = e.provider_id
      where e.last_at > now() - interval '30 days'
      order by e.last_at desc limit 200) x),
    -- y agrupados por motivo: cuántos avisos (hits), en cuántos registros y el último
    'webhook_groups', (select coalesce(jsonb_agg(x order by x.last_at desc), '[]') from (
      select e.reason, sum(e.hits) as hits, count(*) as rows, max(e.last_at) as last_at
      from public.mp_webhook_events e
      where e.last_at > now() - interval '30 days'
      group by e.reason) x),
    -- avisos rechazados antes de procesar (casi siempre, Mercado Pago mal configurado) y pagos sin aviso, últimos 7 días.
    -- 'active': hay un rechazo sin una firma válida después (del mismo prestador): el aviso sigue hasta que vuelvan a validar.
    'webhook_alert', (select jsonb_build_object(
        'rejected', coalesce(sum(e.hits) filter (where e.reason in ('bad_signature','stale_signature','no_signature','bad_request','config_error','ipn_ignored')), 0),
        'rejected_last', max(e.last_at) filter (where e.reason in ('bad_signature','stale_signature','no_signature','bad_request','config_error','ipn_ignored')),
        'rejected_reason', (select e2.reason from public.mp_webhook_events e2
                             where e2.last_at > now() - interval '7 days'
                               and e2.reason in ('bad_signature','stale_signature','no_signature','bad_request','config_error','ipn_ignored')
                             order by e2.last_at desc limit 1),
        'active', coalesce(bool_or(public.mp_webhook_rejected_open(e.provider_id, e.last_at))
                             filter (where e.reason in ('bad_signature','stale_signature','no_signature','bad_request','config_error','ipn_ignored')), false),
        'last_ok', (select max(s.last_ok_at) from public.mp_webhook_status s),
        'recovered', count(*) filter (where e.reason = 'recovered'),
        'recovered_last', max(e.last_at) filter (where e.reason = 'recovered'))
      from public.mp_webhook_events e where e.last_at > now() - interval '7 days'));
end $$;
grant execute on function public.admin_review() to authenticated;

-- ===================== 20261111130000_aviso_reserva_tarde.sql =====================
-- 11/11 · avisos: una reserva de la app que se confirma con un pago que llegó después de que venció la espera de 10
-- minutos (expired → confirmed, confirm_payment_core) no le avisaba al profesional por push: bookings_push solo miraba
-- hold → confirmed. Pasa sobre todo cuando el pago lo registra la consulta automática (mp-reconcile) porque el aviso de
-- Mercado Pago no llegó o se rechazó (H06). Igual que en 20261028160000_push.sql, con 'expired' también.
create or replace function public.bookings_push() returns trigger
language plpgsql security definer set search_path = public as $$
declare owner uuid;
begin
  if new.source <> 'app' or new.starts_at <= now() then return null; end if;
  select owner_id into owner from public.providers where id = new.provider_id;
  if new.status = 'confirmed' and (tg_op = 'INSERT' or old.status in ('hold','expired')) then
    perform public.push_enqueue(owner, 'new_booking', 'booking', new.id, new.id, new.starts_at);
  elsif tg_op = 'UPDATE' and old.status = 'confirmed' and new.status = 'cancelled_client' then
    perform public.push_enqueue(owner, 'client_cancel', 'booking', new.id, new.id, new.starts_at);
  end if;
  return null;
end $$;

-- ===================== 20261111140000_reservas_al_profesional.sql =====================
-- 11/11 · D25 (decisión de Bruno): el profesional también recibe por EMAIL y en la CAMPANITA cada reserva nueva de la app y
-- cada cancelación de un cliente. Hasta ahora solo le llegaba un push (si lo tenía activado en ese dispositivo) y nada más.
-- - provider_notices 'new_booking' / 'client_cancel' (ref = id del turno): las deja el trigger bookings_provider_notice con
--   las mismas condiciones que el push (bookings_push): turno de la app, que no empezó; confirmado (también con un pago
--   tardío, expired → confirmed) o cancelado por el cliente estando confirmado.
-- - El push de esos avisos lo sigue mandando bookings_push (con su interruptor «Nuevas reservas y cancelaciones»):
--   provider_notices_push no manda otro.
-- - Email: provider_notices_email los encola (email_outbox con notice_id y booking_id) y emails_due los manda salvo que el
--   profesional apague «Emails de reservas y cancelaciones» (profiles.email_bookings, prendido por defecto). Una reserva
--   que ya no está confirmada (o ya empezó) no se manda; una cancelación de un turno que ya empezó, tampoco.
-- - my_provider_notices: el día del turno (para «Ver la Agenda» desde la campanita).

-- ---------- El interruptor ----------
alter table public.profiles add column if not exists email_bookings boolean not null default true;
grant select (email_bookings), update (email_bookings) on public.profiles to authenticated;   -- su fila (profiles_self/update)

-- ---------- Los tipos nuevos ----------
alter table public.provider_notices drop constraint if exists provider_notices_kind_check;
alter table public.provider_notices add constraint provider_notices_kind_check
  check (kind in ('mp_refunded','mp_charged_back','mp_in_mediation','mp_reconnect','mp_cost','mp_connect','new_follower','mp_term','holiday',
                  'suspended','reactivated','holiday_bookings','new_booking','client_cancel')) not valid;  -- not valid (6/12): la migración más nueva la vuelve a crear validada (TODO_EN_UNO.sql se puede volver a correr)
alter table public.email_outbox drop constraint if exists email_outbox_kind_check;
alter table public.email_outbox add constraint email_outbox_kind_check
  check (kind in ('conf','r24','r2','rev','bday','cancel','account','new_booking','client_cancel')) not valid;  -- not valid (6/12): la migración más nueva la vuelve a crear validada (TODO_EN_UNO.sql se puede volver a correr)

-- el nombre que dejó el cliente, sin < > ni caracteres de control (el profesional lo ve igual en su Agenda; sin datos de
-- contacto); vacío: "Un cliente"
create or replace function public.booking_who(p_name text) returns text
language sql immutable set search_path = public as $$
  select left(coalesce(nullif(btrim(regexp_replace(regexp_replace(coalesce(p_name, ''), '[[:cntrl:]<>]', ' ', 'g'), '\s+', ' ', 'g')), ''), 'Un cliente'), 60)
$$;

-- ---------- El aviso ----------
create or replace function public.bookings_provider_notice() returns trigger
language plpgsql security definer set search_path = public as $$
declare k text; txt text; svc text := coalesce(nullif(btrim(new.service_name), ''), 'un turno');
begin
  if new.source <> 'app' or new.starts_at <= now() then return null; end if;
  if new.status = 'confirmed' and (tg_op = 'INSERT' or old.status in ('hold','expired')) then
    k := 'new_booking';
    txt := public.booking_who(new.client_name) || ' reservó ' || svc || ' para el ' || public.push_when(new.starts_at, new.provider_id) || ' h.';
  elsif tg_op = 'UPDATE' and old.status = 'confirmed' and new.status = 'cancelled_client' then
    k := 'client_cancel';
    txt := public.booking_who(new.client_name) || ' canceló su turno de ' || svc || ' del ' || public.push_when(new.starts_at, new.provider_id)
           || ' h. Ese horario volvió a quedar libre.';
  else
    return null;
  end if;
  insert into public.provider_notices (provider_id, kind, ref, body)
  values (new.provider_id, k, new.id::text, left(txt, 600))
  on conflict (provider_id, kind, ref) do nothing;
  return null;
end $$;
drop trigger if exists bookings_provider_notice on public.bookings;
create trigger bookings_provider_notice after insert or update of status on public.bookings
  for each row execute function public.bookings_provider_notice();

-- el push de los avisos del prestador: igual que en 20261110240000_feriados_cerrados.sql; las reservas y cancelaciones ya
-- tienen su push (bookings_push), así que no se manda otro
create or replace function public.provider_notices_push() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.kind in ('new_booking','client_cancel') then return null; end if;
  perform public.push_enqueue((select owner_id from public.providers where id = new.provider_id),
    case when new.kind in ('mp_reconnect','mp_connect') then 'mp_reconnect' when new.kind = 'new_follower' then new.kind
         when new.kind in ('holiday','holiday_bookings') then 'holiday'
         when new.kind in ('suspended','reactivated') then 'account' else 'cobros' end,
    'notice', new.id, null,
    case when new.kind = 'new_follower' then now() + interval '1 day'
         when new.kind in ('holiday','holiday_bookings') and new.ref ~ '^\d{4}-\d{2}-\d{2}$'
           then greatest(now() + interval '1 hour', least(now() + interval '8 days', (new.ref::date)::timestamp at time zone 'America/Argentina/Buenos_Aires'))
         else now() + interval '3 days' end);
  return null;
end $$;

-- y por email: los de la cuenta (igual que en 20261110175000_cuenta_suspendida.sql) y las reservas y cancelaciones (valen
-- hasta que empieza el turno, a lo sumo tres días)
create or replace function public.provider_notices_email() returns trigger
language plpgsql security definer set search_path = public as $$
declare owner uuid; bk record;
begin
  if new.kind not in ('suspended','reactivated','new_booking','client_cancel') then return null; end if;
  select owner_id into owner from public.providers where id = new.provider_id;
  if owner is null then return null; end if;
  if new.kind in ('new_booking','client_cancel') then
    select b.id, b.starts_at into bk from public.bookings b where b.id = new.ref::bigint and b.provider_id = new.provider_id;
    if bk.id is null then return null; end if;
    insert into public.email_outbox (notice_id, user_id, kind, booking_id, expires_at)
    values (new.id, owner, new.kind, bk.id, least(now() + interval '3 days', bk.starts_at))
    on conflict do nothing;
  else
    insert into public.email_outbox (notice_id, user_id, kind, expires_at)
    values (new.id, owner, 'account', now() + interval '3 days')
    on conflict do nothing;
  end if;
  return null;
end $$;

-- ---------- Lo que manda email-send ----------
-- Igual que en 20261110175000_cuenta_suspendida.sql, más las reservas y cancelaciones al profesional (con su interruptor,
-- 'optional': el email dice dónde apagarlas)
create or replace function public.emails_due(p_limit int default 50)
returns table (id bigint, to_email text, subject text, body text, provider_name text, site_url text, optional boolean, for_provider boolean)
language plpgsql security definer set search_path = public as $$
declare r record; skip text; subj text; site text := (select s.site_url from public.app_settings s where s.id);
begin
  for r in select o.id, o.kind, o.expires_at, o.user_id, coalesce(m.body, n.body) as body, coalesce(pm.name, pn.name) as pname,
                  n.kind as nkind, pn.status as pstatus, (o.notice_id is not null) as to_provider,
                  u.email, u.email_confirmed_at, coalesce(pr.email_notices, true) as wants, coalesce(pr.email_bookings, true) as wants_bk,
                  b.status as bstatus, b.starts_at, b.provider_id as bpid, b.client_name,
                  b.starts_at at time zone public.provider_tz(b.provider_id) as lt
             from public.email_outbox o
             left join public.client_messages m on m.id = o.message_id
             left join public.providers pm on pm.id = m.provider_id
             left join public.provider_notices n on n.id = o.notice_id
             left join public.providers pn on pn.id = n.provider_id
             join auth.users u on u.id = o.user_id
             left join public.profiles pr on pr.id = o.user_id
             left join public.bookings b on b.id = o.booking_id
            where o.status = 'pending' and o.next_attempt_at <= now()
            order by o.next_attempt_at, o.id
            limit greatest(coalesce(p_limit, 50), 1)
            for update of o skip locked loop
    skip := case when not r.wants and public.email_optional(r.kind) then 'opt_out'
                 when r.kind in ('new_booking','client_cancel') and not r.wants_bk then 'opt_out'
                 when r.kind = 'new_booking' and (r.bstatus is distinct from 'confirmed' or r.starts_at <= now()) then 'stale'
                 when r.kind = 'client_cancel' and (r.bstatus is distinct from 'cancelled_client' or r.starts_at <= now()) then 'stale'
                 when r.email is null or r.email_confirmed_at is null then 'no_email'
                 when r.expires_at <= now() then 'stale'
                 when r.body is null or r.pname is null then 'stale'
                 when r.kind in ('r24','r2','conf') and (r.bstatus is distinct from 'confirmed' or r.starts_at <= now()) then 'stale'
                 when r.kind = 'account' and (r.pstatus = 'deleted' or (r.nkind = 'suspended') <> (r.pstatus = 'suspended')) then 'stale'
            end;
    if skip is not null then
      update public.email_outbox set status = 'skipped', skip_reason = skip where email_outbox.id = r.id;
      continue;
    end if;
    subj := case r.kind
      when 'new_booking' then 'Nueva reserva: ' || public.booking_who(r.client_name) || ' · ' || public.push_when(r.starts_at, r.bpid)
      when 'client_cancel' then 'Se canceló una reserva: ' || public.booking_who(r.client_name) || ' · ' || public.push_when(r.starts_at, r.bpid)
      when 'account' then case r.nkind when 'suspended' then 'Tu cuenta de TuTiempo está suspendida' else 'Tu cuenta de TuTiempo está activa de nuevo' end
      when 'conf' then 'Tu turno en ' || r.pname || ' quedó confirmado'
      when 'r24'  then 'Mañana tenés turno en ' || r.pname
      when 'r2'   then 'Hoy a las ' || to_char(r.lt, 'HH24:MI') || ' tenés turno en ' || r.pname
      when 'rev'  then '¿Qué tal tu turno en ' || r.pname || '?'
      when 'bday' then '¡Feliz cumpleaños de parte de ' || r.pname || '!'
      else case r.bstatus
             when 'cancelled_provider' then r.pname || ' canceló tu turno'
             when 'expired' then 'No pudimos confirmar tu turno en ' || r.pname
             else 'Tu turno en ' || r.pname || ' quedó cancelado' end
    end;
    update public.email_outbox set next_attempt_at = now() + interval '15 minutes' where email_outbox.id = r.id;
    id := r.id; to_email := r.email; subject := left(subj, 200); body := r.body; provider_name := r.pname; site_url := site;
    optional := public.email_optional(r.kind) or r.kind in ('new_booking','client_cancel'); for_provider := r.to_provider;
    return next;
  end loop;
end $$;


-- la campanita: igual que en 20261110240000_feriados_cerrados.sql, más el día del turno de las reservas y cancelaciones
-- (y su propio tope)
create or replace function public.my_provider_notices() returns jsonb
language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', n.id, 'kind', n.kind, 'body', n.body, 'at', n.created_at, 'read', n.read_at is not null,
                                               'ref', case when n.kind in ('holiday','holiday_bookings') then n.ref
                                                           when n.kind in ('new_booking','client_cancel') then
                                                             (select to_char(b.starts_at at time zone public.provider_tz(b.provider_id), 'YYYY-MM-DD')
                                                                from public.bookings b where b.id::text = n.ref and b.provider_id = n.provider_id) end,
                                               'open', case when n.kind in ('holiday','holiday_bookings') then (select d.open from public.provider_holidays d where d.provider_id = n.provider_id and d.day::text = n.ref) end)
                            order by n.created_at desc), '[]')
  -- los últimos 30 de los demás tipos y, aparte, las últimas 20 reservas y cancelaciones: en un día de mucho trabajo las
  -- reservas no tapan un aviso de cobros, de la cuenta o de un feriado
  from ((select * from public.provider_notices where provider_id = public.my_provider() and dismissed_at is null
           and kind not in ('new_booking','client_cancel') order by created_at desc limit 30)
        union all
        (select * from public.provider_notices where provider_id = public.my_provider() and dismissed_at is null
           and kind in ('new_booking','client_cancel') order by created_at desc limit 20)) n
$$;

revoke execute on function public.bookings_provider_notice(), public.booking_who(text) from public, anon, authenticated;

-- ===================== 20261112120000_borrar_profesional.sql =====================
-- =====================================================================
-- 12/11 · Borrar un profesional (admin: admin_delete_provider; el propio: delete_my_provider) fallaba con day_closed
-- (o day_too_old / month_closed) si tenía alguna caja del día cerrada: provider_teardown borra lo cargado sin turno, las
-- ventas y los cierres de caja, y los guardias de la Caja de los 7 días (D42, 20261110220000_caja_7_dias.sql) no dejan
-- tocar un día cerrado. Ahora provider_teardown marca primero al profesional como borrado y los guardias dejan pasar lo
-- de un profesional borrado (nadie más puede tocarlo: queda sin dueño). Lo demás del borrado no cambia.
-- Idempotente.
-- =====================================================================
set search_path = public, extensions;

create or replace function public.walkins_cash_guard() returns trigger
language plpgsql security definer set search_path = public as $$
declare st text; pid bigint := case when tg_op = 'DELETE' then old.provider_id else new.provider_id end;
begin
  if auth.uid() is null then return case when tg_op = 'DELETE' then old else new end; end if;
  -- 12/11: el borrado del profesional (provider_teardown) se lleva todo, también los días cerrados
  if tg_op = 'DELETE' and exists (select 1 from public.providers p where p.id = pid and p.status = 'deleted') then
    return old;
  end if;
  if tg_op in ('UPDATE','DELETE') then
    st := public.cash_day_state(old.provider_id, public.cash_day_of(old.provider_id, old.at));
    if st <> 'open' then raise exception '%', st; end if;
  end if;
  if tg_op in ('INSERT','UPDATE') then
    st := public.cash_day_state(new.provider_id, public.cash_day_of(new.provider_id, new.at));
    if st <> 'open' then raise exception '%', st; end if;
  end if;
  return case when tg_op = 'DELETE' then old else new end;
end $$;

create or replace function public.cash_closings_guard() returns trigger
language plpgsql security definer set search_path = public as $$
declare st text;
begin
  if auth.uid() is null or old.kind <> 'day' then return old; end if;
  -- 12/11: el borrado del profesional (provider_teardown) se lleva también los cierres viejos
  if exists (select 1 from public.providers p where p.id = old.provider_id and p.status = 'deleted') then return old; end if;
  st := public.cash_day_state(old.provider_id, old.period);
  -- reabrir un día: solo de los últimos 7 y con su mes abierto (day_closed es justamente lo que se está deshaciendo)
  if st in ('day_too_old', 'month_closed') then raise exception '%', st; end if;
  return old;
end $$;

-- lo mismo que antes (20261023215124_cobros.sql), con el profesional marcado como borrado antes de borrar sus datos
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
  return jsonb_build_object('status','deleted','cancelled', n);
end $$;

-- ===================== 20261112130000_avisos_solos.sql =====================
-- =====================================================================
-- 12/11 · Las notificaciones se reactivan solas al ingresar (src/lib/push.js, refreshPush)
-- Con el permiso del navegador ya concedido, al ingresar o al abrir la app el dispositivo se vuelve a ligar solo a la
-- cuenta (push_subscribe; si era de otra cuenta, pasa a esta: una suscripción por dispositivo, como ya era). Al cerrar
-- sesión la suscripción del navegador queda (sin fila en la base no le llega nada) para no pedir otro toque al volver.
-- Una suscripción que el servicio de push dio por vencida (404/410) no tiene que volver a entrar: push_result anota la
-- huella (sha256) de su dirección en push_gone, y push_subscribe la rechaza con push_gone; la app pide entonces una
-- suscripción nueva al navegador. La dirección en sí no se guarda.
-- 12/11 (Bruno): también van por push
--   · los mensajes que el profesional les escribe a sus clientes (Clientes → Mensajes, kind 'msg'): «Mensaje de
--     <profesional>» con el texto; se apagan con «Recordatorios y novedades por notificación» (push_optional) y al
--     bloqueado no le llegan (client_messages_marketing ya no los deja entrar);
--   · «Mandarme una de prueba» (Mi perfil → Notificaciones): push_test manda una a ese dispositivo y push_test_status
--     dice qué pasó (enviada, en camino o el error del servicio de push), para verificar en un celular de verdad.
-- Idempotente.
-- =====================================================================
set search_path = public, extensions;

alter table public.push_gone add column if not exists endpoint_sha text;
create index if not exists push_gone_endpoint on public.push_gone (endpoint_sha) where endpoint_sha is not null;

create or replace function public.push_endpoint_sha(p text) returns text
language sql immutable set search_path = public as $$
  select encode(sha256(convert_to(p, 'UTF8')), 'hex')
$$;
revoke execute on function public.push_endpoint_sha(text) from public, anon, authenticated;

-- lo mismo que antes (20261028160000_push.sql), y una dirección vencida no vuelve a entrar
create or replace function public.push_subscribe(p_endpoint text, p_p256dh text, p_auth text, p_label text default null) returns void
language plpgsql security definer set search_path = public as $$
declare uid uuid := auth.uid();
begin
  if uid is null then raise exception 'login_required'; end if;
  if not public.push_endpoint_ok(p_endpoint) then raise exception 'bad_push_endpoint'; end if;
  if coalesce(p_p256dh, '') !~ '^[A-Za-z0-9_-]{86,88}$' or coalesce(p_auth, '') !~ '^[A-Za-z0-9_-]{22,24}$' then
    raise exception 'bad_push_keys';
  end if;
  -- 12/11: el servicio de push ya dijo que esta dirección no existe más (404/410): el navegador tiene que pedir otra
  if exists (select 1 from public.push_gone where endpoint_sha = public.push_endpoint_sha(p_endpoint)) then
    raise exception 'push_gone';
  end if;
  insert into public.push_subscriptions (user_id, endpoint, p256dh, auth, label)
  values (uid, p_endpoint, p_p256dh, p_auth, left(nullif(trim(p_label), ''), 60))
  on conflict (endpoint) do update set user_id = excluded.user_id, p256dh = excluded.p256dh, auth = excluded.auth,
    label = excluded.label, failures = 0, first_failure_at = null,
    -- si el dispositivo pasa a otra cuenta, lo pendiente de la anterior no le llega (se borra abajo)
    created_at = case when push_subscriptions.user_id = excluded.user_id then push_subscriptions.created_at else now() end;
  delete from public.push_outbox o using public.push_subscriptions s
   where s.endpoint = p_endpoint and o.subscription_id = s.id and o.user_id <> uid;
  delete from public.push_subscriptions where id in (
    select id from public.push_subscriptions where user_id = uid order by created_at desc offset 10);
end $$;

-- lo mismo que antes (20261110120000_avisos_seguidores.sql), con la huella de la dirección vencida en push_gone
create or replace function public.push_result(p_id bigint, p_status integer, p_error text default null)
returns void language plpgsql security definer set search_path = public as $$
declare o record; n int; wait interval;
begin
  select * into o from public.push_outbox where id = p_id for update;
  if o.id is null or o.status <> 'pending' then return; end if;
  n := o.attempts + 1;
  if p_status between 200 and 299 then
    update public.push_outbox set status = 'sent', attempts = n, sent_at = now(), last_status = p_status, last_error = null where id = p_id;
    update public.push_subscriptions set last_ok_at = now(), failures = 0, first_failure_at = null where id = o.subscription_id;
    return;
  end if;
  if p_status in (404, 410) then
    insert into public.push_gone (user_id, label, host, status, kind, endpoint_sha)
    select s.user_id, s.label, substring(s.endpoint from '^[a-z]+://([^/]+)'), p_status, o.kind, public.push_endpoint_sha(s.endpoint)
      from public.push_subscriptions s where s.id = o.subscription_id;
    delete from public.push_gone where gone_at < now() - interval '90 days';
    delete from public.push_subscriptions where id = o.subscription_id;
    return;
  end if;
  update public.push_subscriptions set failures = least(failures + 1, 30000), first_failure_at = coalesce(first_failure_at, now())
   where id = o.subscription_id;
  wait := (array[interval '1 minute', interval '5 minutes', interval '15 minutes', interval '1 hour'])[least(n, 4)];
  if (p_status = 0 or p_status = 429 or p_status >= 500) and n < 5 and now() + wait < o.expires_at then
    update public.push_outbox set attempts = n, last_status = p_status, last_error = left(p_error, 300), next_attempt_at = now() + wait where id = p_id;
  else
    update public.push_outbox set status = 'failed', attempts = n, last_status = p_status, last_error = left(p_error, 300) where id = p_id;
  end if;
end $$;

-- ---------- 12/11: los mensajes del profesional y la prueba, por push ----------
alter table public.push_outbox drop constraint if exists push_outbox_kind_check;
alter table public.push_outbox add constraint push_outbox_kind_check
  check (kind in ('conf','r24','r2','rev','bday','cancel','new_booking','client_cancel','cobros','mp_reconnect','new_follower','offer','news','holiday',
                  'account','msg','test')) not valid;

-- los que el cliente apaga con «Recordatorios y novedades por notificación» (más el mensaje del profesional)
create or replace function public.push_optional(p_kind text) returns boolean
language sql immutable set search_path = public as $$ select p_kind in ('r24','r2','rev','bday','offer','news','msg') $$;

-- lo mismo que antes (20261104190000_seguidores.sql), más el mensaje del profesional ('msg', vale dos días)
create or replace function public.client_messages_push() returns trigger
language plpgsql security definer set search_path = public as $$
declare bid bigint; starts timestamptz;
begin
  if new.kind not in ('conf','r24','r2','rev','bday','cancel','offer','news','msg') then return null; end if;
  if new.kind in ('news','msg') then
    perform public.push_enqueue(new.user_id, new.kind, 'message', new.id, null, now() + interval '2 days');
    return null;
  end if;
  if new.kind = 'offer' then
    -- la oferta vale hasta que empieza el horario
    select o.starts_at into starts from public.slot_offers o where o.id = new.ref::bigint;
    if starts is null then return null; end if;
    perform public.push_enqueue(new.user_id, 'offer', 'message', new.id, null, starts);
    return null;
  end if;
  if new.kind <> 'bday' and new.ref ~ '^[0-9]{1,18}$' then
    select id, starts_at into bid, starts from public.bookings where id = new.ref::bigint;
  end if;
  perform public.push_enqueue(new.user_id, new.kind, 'message', new.id, bid,
    -- un recordatorio vale hasta que empieza el turno; el resto, dos días
    case when new.kind in ('r24','r2') and starts is not null then starts else now() + interval '2 days' end);
  return null;
end $$;

-- «Mandarme una de prueba»: una push a ESTE dispositivo (tiene que ser de quien llama), a lo sumo una cada 30 segundos.
-- Devuelve el número de la prueba para preguntar después cómo salió (push_test_status).
create or replace function public.push_test(p_endpoint text) returns bigint
language plpgsql security definer set search_path = public as $$
declare uid uuid := auth.uid(); sid bigint; oid bigint;
begin
  if uid is null then raise exception 'login_required'; end if;
  select id into sid from public.push_subscriptions where endpoint = p_endpoint and user_id = uid;
  if sid is null then raise exception 'push_not_registered'; end if;
  if exists (select 1 from public.push_outbox where subscription_id = sid and kind = 'test' and created_at > now() - interval '30 seconds') then
    raise exception 'push_test_wait';
  end if;
  insert into public.push_outbox (subscription_id, user_id, kind, source, source_id, expires_at)
  values (sid, uid, 'test', 'notice', (extract(epoch from clock_timestamp()) * 1000)::bigint, now() + interval '10 minutes')
  returning id into oid;
  return oid;
end $$;

-- cómo salió la prueba: pending (en camino), sent, failed (con el código y el error del servicio de push) o gone (el
-- servicio dijo que la suscripción ya no existe: se borró, y la app pide una nueva)
create or replace function public.push_test_status(p_id bigint) returns jsonb
language sql stable security definer set search_path = public as $$
  select coalesce(
    (select jsonb_build_object('status', o.status, 'attempts', o.attempts, 'code', o.last_status, 'error', o.last_error)
       from public.push_outbox o where o.id = p_id and o.user_id = auth.uid() and o.kind = 'test'),
    jsonb_build_object('status', 'gone'))
$$;
revoke execute on function public.push_test(text), public.push_test_status(bigint) from public, anon;
grant execute on function public.push_test(text), public.push_test_status(bigint) to authenticated;

-- push_due: igual que en 20261110240000_feriados_cerrados.sql, con el mensaje del profesional y la prueba
create or replace function public.push_due(p_limit int default 100)
returns table (id bigint, endpoint text, p256dh text, auth text, title text, body text, url text, tag text, ttl int, urgency text)
language plpgsql security definer set search_path = public as $$
declare r record; skip text; hday text; t text; b text; u text; who text; svc text; pname text; lt timestamp;
        b_status text; b_start timestamptz; b_pid bigint; b_svc text; b_client text;
        o_start timestamptz; o_pid bigint; o_slug text; o_body text; a_kind text; a_status text;
begin
  for r in select o.id, o.kind, o.source, o.source_id, o.booking_id, o.expires_at, s.endpoint, s.p256dh, s.auth,
                  coalesce(pr.push_notices, true) as wants, coalesce(pr.push_bookings, true) as wants_bookings,
                  coalesce(pr.push_followers, true) as wants_followers
             from public.push_outbox o
             join public.push_subscriptions s on s.id = o.subscription_id
             left join public.profiles pr on pr.id = o.user_id
            where o.status = 'pending' and o.next_attempt_at <= now()
            order by o.next_attempt_at, o.id
            limit greatest(coalesce(p_limit, 100), 1)
            for update of o skip locked loop
    b_status := null; b_start := null; b_pid := null; b_svc := null; b_client := null;
    o_start := null; o_pid := null; o_slug := null; o_body := null; a_kind := null; a_status := null;
    if r.booking_id is not null then
      select bb.status, bb.starts_at, bb.provider_id, bb.service_name, bb.client_name into b_status, b_start, b_pid, b_svc, b_client
        from public.bookings bb where bb.id = r.booking_id;
    end if;
    if r.kind = 'offer' then
      select so.starts_at, so.provider_id, p.slug, m.body into o_start, o_pid, o_slug, o_body
        from public.client_messages m
        join public.slot_offers so on so.id = m.ref::bigint
        join public.providers p on p.id = so.provider_id
       where m.id = r.source_id and m.kind = 'offer';
    end if;
    if r.kind = 'account' then
      select n.kind, p.status into a_kind, a_status
        from public.provider_notices n join public.providers p on p.id = n.provider_id where n.id = r.source_id;
    end if;
    skip := case when (public.push_optional(r.kind) and not r.wants) or (public.push_booking_kind(r.kind) and not r.wants_bookings)
                   or (r.kind = 'new_follower' and not r.wants_followers) then 'opt_out'
                 when r.expires_at <= now() then 'stale'
                 when r.kind in ('conf','r24','r2','new_booking') and (b_status is distinct from 'confirmed' or b_start <= now()) then 'stale'
                 when r.kind = 'client_cancel' and (b_start is null or b_start <= now()) then 'stale'
                 -- 10/11 (20261110120000_avisos_seguidores.sql): dejó de seguir al profesional → lo que quedaba en la cola de ese profesional ya no le llega
                 when r.kind in ('offer','news') and not exists (
                        select 1 from public.client_messages m join public.follows f on f.provider_id = m.provider_id and f.user_id = m.user_id
                         where m.id = r.source_id) then 'unfollowed'
                 when r.kind = 'offer' and (o_start is null or o_start <= now()) then 'stale'
                 -- 10/11 · feriados (D39): el de 7 días antes, si ya eligió; el de los turnos, si ya lo abrió; los dos, si el
                 -- admin sacó el feriado
                 when r.kind = 'holiday' and exists (select 1 from public.provider_notices n where n.id = r.source_id and (
                        not exists (select 1 from public.holidays h where h.day::text = n.ref)
                        or (n.kind = 'holiday' and exists (select 1 from public.provider_holidays d where d.provider_id = n.provider_id and d.day::text = n.ref))
                        or (n.kind = 'holiday_bookings' and exists (select 1 from public.provider_holidays d where d.provider_id = n.provider_id and d.day::text = n.ref and d.open)))) then 'stale'
                 -- 10/11 · cuenta: el aviso de suspendida solo mientras lo esté; el de activa, solo si no la volvieron a suspender
                 when r.kind = 'account' and (a_kind is null or a_status = 'deleted' or (a_kind = 'suspended') <> (a_status = 'suspended')) then 'stale'
            end;
    if skip is not null then
      update public.push_outbox set status = 'skipped', skip_reason = skip where push_outbox.id = r.id;
      continue;
    end if;
    t := null; b := null; u := null;
    if r.source = 'message' then
      select p.name into pname from public.client_messages m join public.providers p on p.id = m.provider_id where m.id = r.source_id;
      lt := b_start at time zone public.provider_tz(b_pid);
      case r.kind
        when 'conf' then t := 'Turno confirmado'; b := pname || ' · ' || public.push_when(b_start, b_pid);
        when 'r24'  then t := 'Mañana tenés turno'; b := pname || ' a las ' || to_char(lt, 'HH24:MI');
        when 'r2'   then t := 'Hoy a las ' || to_char(lt, 'HH24:MI') || ' tenés turno'; b := pname || coalesce(' · ' || nullif(b_svc, ''), '');
        when 'rev'  then t := '¿Qué tal tu turno?'; b := 'Contale a ' || pname || ' cómo te fue';
        when 'bday' then t := '¡Feliz cumpleaños!'; b := 'De parte de ' || pname;
        when 'offer' then t := 'Turno libre en ' || pname; b := o_body;
        when 'news' then t := 'Novedad de ' || pname; select m.body into b from public.client_messages m where m.id = r.source_id;
        -- 12/11: el mensaje que el profesional le escribe (Clientes → Mensajes), con su texto
        when 'msg' then t := 'Mensaje de ' || pname; select m.body into b from public.client_messages m where m.id = r.source_id;
        else t := case when b_status = 'expired' then 'No pudimos confirmar tu turno' else 'Se canceló tu turno' end;
             b := pname || '. Abrí TuTiempo para ver el detalle.';
      end case;
      u := case when r.kind = 'news' then '/' || (select p.slug from public.client_messages m join public.providers p on p.id = m.provider_id where m.id = r.source_id)
                when r.kind = 'offer' then '/' || o_slug || '?dia=' || to_char(o_start at time zone public.provider_tz(o_pid), 'YYYY-MM-DD')
                when r.booking_id is not null and r.kind in ('conf','r24','r2','cancel','rev') then '/turno/' || r.booking_id
                else '/mis-turnos' end;
    elsif r.source = 'booking' then
      -- del cliente, solo el nombre de pila (sin apellido ni teléfono)
      who := left(coalesce(nullif(split_part(trim(b_client), ' ', 1), ''), 'Un cliente'), 30);
      svc := coalesce(nullif(b_svc, ''), 'Turno');
      t := case r.kind when 'new_booking' then 'Nueva reserva' else 'Se canceló una reserva' end;
      b := who || ' · ' || svc || ' · ' || public.push_when(b_start, b_pid);
      u := '/panel/agenda?dia=' || to_char(b_start at time zone public.provider_tz(b_pid), 'YYYY-MM-DD');
    else
      -- C06 (V8): un seguidor nuevo, con su nombre de pila (lo guarda el aviso; nada más). 4/11: a la pestaña Seguidores
      if r.kind = 'test' then
        -- 12/11: «Mandarme una de prueba» (Mi perfil → Notificaciones)
        t := 'Prueba de TuTiempo'; b := 'Si ves esto, las notificaciones funcionan en este dispositivo.'; u := '/';
      elsif r.kind = 'account' then
        -- 10/11 · cuenta suspendida (D43): llega siempre (aviso del servicio), a la Agenda, donde está el aviso fijo
        t := case a_kind when 'suspended' then 'Tu cuenta está suspendida' else 'Tu cuenta está activa de nuevo' end;
        b := case a_kind when 'suspended' then 'No aparecés en TuTiempo ni recibís reservas nuevas. Abrí tu panel para ver cómo resolverlo.'
                         else 'Ya aparecés en TuTiempo y podés recibir reservas nuevas.' end;
        u := '/panel/agenda';
      elsif r.kind = 'holiday' then
        -- 10/11 · feriados (D39): «El lunes 24/11 es feriado y tu agenda está cerrada. ¿Vas a trabajar?», a Horarios
        -- (Próximos feriados); «Tenés N turnos el …, que es feriado…», a la Agenda de ese día
        select n.body, case when n.kind = 'holiday_bookings' then n.ref end into b, hday from public.provider_notices n where n.id = r.source_id;
        if hday is not null then
          t := 'Turnos en un feriado'; u := '/panel/agenda?dia=' || hday;
        else
          t := 'Feriado: tu agenda está cerrada'; u := '/panel/horarios';
        end if;
      elsif r.kind = 'new_follower' then
        select n.body into b from public.provider_notices n where n.id = r.source_id;
        t := 'Nuevo seguidor'; b := left(coalesce(b, 'Alguien empezó a seguirte'), 120); u := '/panel/clientes?ver=seguidores';
      -- C41/C42 (V6): el aviso de TuTiempo para conectar Mercado Pago por primera vez ("Avisarle" en el admin)
      elsif r.kind = 'mp_reconnect' and (select n.kind from public.provider_notices n where n.id = r.source_id) = 'mp_connect' then
        t := 'Conectá Mercado Pago'; b := 'Sin Mercado Pago no podés cobrar señas ni recibir reservas online. Conectalo desde tu perfil.';
        u := '/panel/perfil';
      else
        t := case r.kind when 'mp_reconnect' then 'Volvé a conectar Mercado Pago' else 'Novedad en tus cobros' end;
        b := case r.kind when 'mp_reconnect' then 'Hoy no podés cobrar señas. Conectalo desde tu perfil.' else 'Abrí tu panel para ver el detalle.' end;
        u := case r.kind when 'mp_reconnect' then '/panel/perfil' else '/panel/agenda' end;
      end if;
    end if;
    if t is null or b is null then
      update public.push_outbox set status = 'skipped', skip_reason = 'stale' where push_outbox.id = r.id;
      continue;
    end if;
    update public.push_outbox set next_attempt_at = now() + interval '2 minutes' where push_outbox.id = r.id;
    id := r.id; endpoint := r.endpoint; p256dh := r.p256dh; auth := r.auth; title := left(t, 80); body := left(b, 160); url := u;
    -- los avisos de un mismo turno se reemplazan entre sí en la pantalla (el recordatorio pisa a la confirmación)
    tag := case when r.booking_id is not null then 'turno-' || r.booking_id else r.kind || '-' || r.source_id end;
    -- cuánto la guarda el servicio de push si el dispositivo está apagado: hasta que vence, y nunca después del turno
    ttl := greatest(60, least(2419200, extract(epoch from (least(r.expires_at, case when r.kind in ('conf','r24','r2','new_booking') then b_start end) - now()))::int));
    urgency := case when r.kind in ('conf','cancel','r2','new_booking','client_cancel','mp_reconnect','account') then 'high' else 'normal' end;
    return next;
  end loop;
end $$;

revoke execute on function public.push_due(int) from public, anon, authenticated;
grant execute on function public.push_due(int) to service_role;

-- ===================== 20261204120000_sin_aviso_costo_mp.sql =====================
-- =====================================================================
-- 4/12 · D48: el costo de Mercado Pago que no coincide con ningún plazo ya no va a «Para revisar»
-- El cliente decidió que el aviso «la comisión de Mercado Pago no es la del plazo elegido» (mp_cost_mismatch) no se
-- muestre más en el panel de TuTiempo.
--   - confirm_payment_core: igual que en 20261110175000_cuenta_suspendida.sql, salvo que esa diferencia ya no suma el
--     motivo mp_cost_mismatch (el pago se confirma como cualquier otro). Se sigue guardando el costo real y el esperado
--     (payments.mp_cost, mp_cost_expected), que usa el Balance, y el profesional sigue recibiendo su aviso mp_cost
--     (campanita) como hasta ahora. mp_term_mismatch y los demás motivos no cambian.
--   - Los pagos que estaban para revisar SOLO por ese motivo quedan resueltos (review_note dice por qué). Los que tienen
--     además otro motivo siguen para revisar por ese otro; la app ya no muestra la línea del costo.
-- Idempotente.
-- =====================================================================
set search_path = public, extensions;

create or replace function public.confirm_payment_core(p_booking_ids bigint[], p_payment_id text, p_amount int,
                                                       p_provider bigint, p_account bigint, p_fee_mp int, p_collector text,
                                                       p_raw jsonb, p_status_detail text)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare ids bigint[] := array(select distinct x from unnest(coalesce(p_booking_ids, '{}')) x where x is not null);
        pid bigint; acct bigint; uid uuid; nm text; due int; fee_exp int; pay_id bigint; r record;
        left_amt int := greatest(coalesce(p_amount, 0), 0); pay int; fee_part int; mpf_part int; short boolean; why text;
        mp_pct numeric; cost_exp int; cost_mp int; mp_id text; cur_term text; got_term text; new_term text;
        reasons text[] := '{}'; ok int := 0; back int := 0; first_ok bigint; cost_off boolean := false;
begin
  pid := coalesce(p_provider, (select min(provider_id) from public.bookings where id = any(ids)));
  acct := coalesce(p_account, (select id from public.mp_accounts where provider_id = pid and status = 'active'));
  -- lo que se debía: seña + comisión + costo de Mercado Pago (D30) de los turnos de ESTE prestador que vinieron en el pago
  select sum(deposit + client_fee + mp_fee - paid_wallet), sum(client_fee), min(client_id::text)::uuid, min(client_name), max(mp_fee_pct)
    into due, fee_exp, uid, nm, mp_pct
    from public.bookings where id = any(ids) and provider_id = pid and source = 'app';
  due := coalesce(due, 0); fee_exp := coalesce(fee_exp, 0);
  -- D30: la comisión de Mercado Pago esperada (% del plazo sobre el total) y la que informa (fee_details, mercadopago_fee).
  -- Solo se compara si al cliente se le sumó un costo de Mercado Pago (% del plazo > 0).
  if coalesce(mp_pct, 0) > 0 then cost_exp := round(due * mp_pct / 100); end if;
  select round(sum((f->>'amount')::numeric))::int into cost_mp
    from jsonb_array_elements(case when jsonb_typeof(p_raw->'fee_details') = 'array' then p_raw->'fee_details' else '[]'::jsonb end) f
   where f->>'type' = 'mercadopago_fee' and (f->>'amount') ~ '^[0-9]+(\.[0-9]+)?$';
  -- 4/11 · Bloque 4 (cambia el plazo automático de D30): el plazo lo elige el profesional en Horarios. Si la comisión que
  -- informa Mercado Pago es la de OTRO plazo de la tabla del admin (con o sin IVA, $2 de margen), ya no se le cambia
  -- solo: el pago queda para revisar (mp_term_mismatch) y se le avisa cuál parece ser el plazo de su cuenta. Si no es la
  -- de ningún plazo, D48 (4/12): ya no va a revisar; solo se le avisa al profesional (cost_off). Con todos los % en 0
  -- no se detecta nada.
  if cost_mp is not null and due > 0 and pid is not null then
    cur_term := coalesce((select payout_term from public.provider_settings where provider_id = pid), 'instant');
    got_term := public.mp_term_match(due, cost_mp, cur_term);
    if got_term is not null and got_term <> cur_term then
      new_term := got_term;
      reasons := array_append(reasons, 'mp_term_mismatch');
    elsif got_term is null and cost_exp is not null then
      cost_off := true;                          -- D48: antes sumaba mp_cost_mismatch (para revisar)
    end if;
  end if;
  if exists (select 1 from unnest(ids) x where not exists (select 1 from public.bookings b where b.id = x and b.provider_id = pid and b.source = 'app')) then
    reasons := array_append(reasons, 'other_provider');      -- turnos de otro prestador o que no existen: no se tocan
  end if;
  -- comisión: la que informa Mercado Pago tiene que ser la calculada por la base
  if fee_exp > 0 and p_fee_mp is null then reasons := array_append(reasons, 'fee_missing');
  elsif p_fee_mp is not null and p_fee_mp <> fee_exp then reasons := array_append(reasons, 'fee_mismatch'); end if;
  short := left_amt < due;                       -- D16: llegó menos → no se confirma nada y se devuelve todo
  if left_amt > due and due > 0 then reasons := array_append(reasons, 'amount_over'); end if;   -- D16: llegó más → se confirma y la diferencia se revisa

  insert into public.payments (mp_payment_id, provider_id, mp_account_id, collector_id, client_id, booking_ids, amount, fee_expected, fee_mp,
                               mp_status_detail, mp_cost, mp_cost_expected)
  values (p_payment_id, pid, acct, left(p_collector, 40), uid, ids, left_amt, fee_exp, p_fee_mp, left(p_status_detail, 60), cost_mp, cost_exp)
  returning id into pay_id;
  perform public.payment_log(pay_id, p_raw);

  for r in select * from public.bookings where id = any(ids) and provider_id = pid and source = 'app' order by starts_at for update loop
    pay := least(left_amt, r.deposit + r.client_fee + r.mp_fee - r.paid_wallet); left_amt := left_amt - pay;
    fee_part := least(pay, r.client_fee);
    mpf_part := least(pay - fee_part, r.mp_fee);   -- D30: lo que se sumó por Mercado Pago (no es del prestador ni de TuTiempo)
    why := null;
    if short then
      why := 'amount_short';
    elsif r.status not in ('hold', 'expired') or r.payment_id is not null then
      why := 'booking_unavailable';             -- cancelado (por el prestador, un bloqueo, una baja) o ya pagado por otro pago
    elsif r.starts_at <= now() then
      why := 'booking_past';                    -- D29: el pago llegó cuando el turno ya había empezado: se devuelve
    elsif not public.provider_is_active(r.provider_id) then
      why := 'provider_suspended';              -- D43 (10/11): el profesional no está activo (suspendido): se devuelve
    else
      begin
        update public.bookings set status = 'confirmed', hold_expires_at = null, payment_id = pay_id,
               paid_mp = pay - fee_part - mpf_part, app_fee = fee_part, paid_mp_fee = mpf_part
         where id = r.id;
        ok := ok + 1; first_ok := coalesce(first_ok, r.id);
      exception when exclusion_violation then
        why := 'slot_taken';                     -- el hold venció y otro tomó el horario
      end;
    end if;
    insert into public.payment_bookings (payment_id, booking_id, amount, fee, result, reason)
    values (pay_id, r.id, pay, fee_part, case when why is null then 'confirmed' else 'refund' end, why);
    if why is not null and pay > 0 then
      if r.status in ('hold', 'expired') and r.payment_id is null then
        -- lo canceló el sistema, no el prestador: 'expired' con lo cobrado (el cliente ve que se le devuelve y por qué)
        update public.bookings set status = 'expired', hold_expires_at = null, payment_id = pay_id,
               paid_mp = pay - fee_part - mpf_part, app_fee = fee_part, paid_mp_fee = mpf_part
         where id = r.id;
      end if;
      perform public.refund_request(r.id, pay_id, pay, why);
      back := back + 1;
    end if;
  end loop;
  -- nada de este prestador en el pago: se devuelve todo lo cobrado (sin turno)
  if not exists (select 1 from public.payment_bookings where payment_id = pay_id) and left_amt > 0 then
    perform public.refund_request(null, pay_id, left_amt, 'unknown_booking');
    left_amt := 0;
  end if;

  update public.payments set
    outcome = case when cardinality(reasons) > 0 then 'review' when ok > 0 and back = 0 then 'confirmed' when ok > 0 then 'partial' else 'refund' end,
    review_reasons = reasons, updated_at = now()
   where id = pay_id;
  -- D30: el prestador se entera si Mercado Pago le cobró otro % que el del plazo de su perfil (con los dos números)
  if cost_off and pid is not null then
    select mp_payment_id into mp_id from public.payments where id = pay_id;
    insert into public.provider_notices (provider_id, kind, ref, body)
    values (pid, 'mp_cost', left('costo-' || mp_id, 40),
            'Mercado Pago te cobró ' || public.pct_txt(cost_mp * 100.0 / nullif(due, 0)) || '% (' || public.money_txt(cost_mp) ||
            ') en vez de ' || public.pct_txt(mp_pct) || '% (' || public.money_txt(cost_exp) || ') en el pago n° ' || mp_id ||
            '. Si tu cuenta tiene otras tasas, avisanos.')
    on conflict (provider_id, kind, ref) do update set body = excluded.body;
  end if;
  -- 4/11: el plazo que parece tener su cuenta NO se cambia solo: se le avisa (con los dos plazos) para que lo revise
  if new_term is not null then
    select mp_payment_id into mp_id from public.payments where id = pay_id;
    insert into public.provider_notices (provider_id, kind, ref, body)
    values (pid, 'mp_term', left('plazo-' || new_term || '-' || mp_id, 40),
            'Mercado Pago te cobró la comisión de acreditar ' || public.term_txt(new_term) || ' (' || public.money_txt(cost_mp) ||
            ') y en Horarios tenés elegido ' || public.term_txt(cur_term) || ' (pago n° ' || mp_id || '). Si tu cuenta de ' ||
            'Mercado Pago acredita ' || public.term_txt(new_term) || ', cambiá el plazo en Horarios: así tus clientes pagan lo que corresponde.')
    on conflict (provider_id, kind, ref) do nothing;
  end if;
  if ok > 0 then
    if uid is not null then perform public.link_client(pid, uid, nm); end if;
    perform public.notify_booking(first_ok, 'conf');
  end if;
  return jsonb_build_object('status', 'processed', 'payment', pay_id, 'confirmed', ok, 'refunded', back, 'review', reasons, 'extra', left_amt);
end $$;

-- los que estaban para revisar solo por el costo de Mercado Pago quedan resueltos (sin usuario: lo hizo esta migración)
update public.payments
   set review_resolved_at = now(),
       review_note = 'D48 (4/12): el costo de Mercado Pago distinto de la tabla de plazos ya no se revisa',
       updated_at = now()
 where outcome = 'review' and review_resolved_at is null and review_reasons = array['mp_cost_mismatch']::text[];

-- ===================== 20261206160000_sin_campanita_costo_mp.sql =====================
-- =====================================================================
-- 6/12 · D53: el profesional tampoco recibe el aviso de la campanita «Mercado Pago te cobró otro %» (mp_cost)
-- Sigue a D48 (20261204120000_sin_aviso_costo_mp.sql), que sacó ese caso de «Para revisar». El cliente pidió que tampoco
-- le llegue al profesional:
--   - confirm_payment_core: igual que en D48, sin el aviso mp_cost. Se sigue guardando el costo real y el esperado
--     (payments.mp_cost, mp_cost_expected), que usa el Balance. El aviso mp_term (plazo de otra tabla) no cambia.
--   - Los avisos mp_cost que ya estaban quedan como estaban (no se borran datos).
-- Idempotente.
-- =====================================================================
set search_path = public, extensions;

create or replace function public.confirm_payment_core(p_booking_ids bigint[], p_payment_id text, p_amount int,
                                                       p_provider bigint, p_account bigint, p_fee_mp int, p_collector text,
                                                       p_raw jsonb, p_status_detail text)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare ids bigint[] := array(select distinct x from unnest(coalesce(p_booking_ids, '{}')) x where x is not null);
        pid bigint; acct bigint; uid uuid; nm text; due int; fee_exp int; pay_id bigint; r record;
        left_amt int := greatest(coalesce(p_amount, 0), 0); pay int; fee_part int; mpf_part int; short boolean; why text;
        mp_pct numeric; cost_exp int; cost_mp int; mp_id text; cur_term text; got_term text; new_term text;
        reasons text[] := '{}'; ok int := 0; back int := 0; first_ok bigint;
begin
  pid := coalesce(p_provider, (select min(provider_id) from public.bookings where id = any(ids)));
  acct := coalesce(p_account, (select id from public.mp_accounts where provider_id = pid and status = 'active'));
  -- lo que se debía: seña + comisión + costo de Mercado Pago (D30) de los turnos de ESTE prestador que vinieron en el pago
  select sum(deposit + client_fee + mp_fee - paid_wallet), sum(client_fee), min(client_id::text)::uuid, min(client_name), max(mp_fee_pct)
    into due, fee_exp, uid, nm, mp_pct
    from public.bookings where id = any(ids) and provider_id = pid and source = 'app';
  due := coalesce(due, 0); fee_exp := coalesce(fee_exp, 0);
  -- D30: la comisión de Mercado Pago esperada (% del plazo sobre el total) y la que informa (fee_details, mercadopago_fee).
  -- Solo se compara si al cliente se le sumó un costo de Mercado Pago (% del plazo > 0).
  if coalesce(mp_pct, 0) > 0 then cost_exp := round(due * mp_pct / 100); end if;
  select round(sum((f->>'amount')::numeric))::int into cost_mp
    from jsonb_array_elements(case when jsonb_typeof(p_raw->'fee_details') = 'array' then p_raw->'fee_details' else '[]'::jsonb end) f
   where f->>'type' = 'mercadopago_fee' and (f->>'amount') ~ '^[0-9]+(\.[0-9]+)?$';
  -- 4/11 · Bloque 4 (cambia el plazo automático de D30): el plazo lo elige el profesional en Horarios. Si la comisión que
  -- informa Mercado Pago es la de OTRO plazo de la tabla del admin (con o sin IVA, $2 de margen), ya no se le cambia
  -- solo: el pago queda para revisar (mp_term_mismatch) y se le avisa cuál parece ser el plazo de su cuenta. Si no es la
  -- de ningún plazo, D48 (4/12) y D53 (6/12): no va a revisar ni se le avisa al profesional; queda el costo real en
  -- payments.mp_cost. Con todos los % en 0 no se detecta nada.
  if cost_mp is not null and due > 0 and pid is not null then
    cur_term := coalesce((select payout_term from public.provider_settings where provider_id = pid), 'instant');
    got_term := public.mp_term_match(due, cost_mp, cur_term);
    if got_term is not null and got_term <> cur_term then
      new_term := got_term;
      reasons := array_append(reasons, 'mp_term_mismatch');
    end if;                                      -- D48/D53: otro costo sin plazo que coincida, sin aviso
  end if;
  if exists (select 1 from unnest(ids) x where not exists (select 1 from public.bookings b where b.id = x and b.provider_id = pid and b.source = 'app')) then
    reasons := array_append(reasons, 'other_provider');      -- turnos de otro prestador o que no existen: no se tocan
  end if;
  -- comisión: la que informa Mercado Pago tiene que ser la calculada por la base
  if fee_exp > 0 and p_fee_mp is null then reasons := array_append(reasons, 'fee_missing');
  elsif p_fee_mp is not null and p_fee_mp <> fee_exp then reasons := array_append(reasons, 'fee_mismatch'); end if;
  short := left_amt < due;                       -- D16: llegó menos → no se confirma nada y se devuelve todo
  if left_amt > due and due > 0 then reasons := array_append(reasons, 'amount_over'); end if;   -- D16: llegó más → se confirma y la diferencia se revisa

  insert into public.payments (mp_payment_id, provider_id, mp_account_id, collector_id, client_id, booking_ids, amount, fee_expected, fee_mp,
                               mp_status_detail, mp_cost, mp_cost_expected)
  values (p_payment_id, pid, acct, left(p_collector, 40), uid, ids, left_amt, fee_exp, p_fee_mp, left(p_status_detail, 60), cost_mp, cost_exp)
  returning id into pay_id;
  perform public.payment_log(pay_id, p_raw);

  for r in select * from public.bookings where id = any(ids) and provider_id = pid and source = 'app' order by starts_at for update loop
    pay := least(left_amt, r.deposit + r.client_fee + r.mp_fee - r.paid_wallet); left_amt := left_amt - pay;
    fee_part := least(pay, r.client_fee);
    mpf_part := least(pay - fee_part, r.mp_fee);   -- D30: lo que se sumó por Mercado Pago (no es del prestador ni de TuTiempo)
    why := null;
    if short then
      why := 'amount_short';
    elsif r.status not in ('hold', 'expired') or r.payment_id is not null then
      why := 'booking_unavailable';             -- cancelado (por el prestador, un bloqueo, una baja) o ya pagado por otro pago
    elsif r.starts_at <= now() then
      why := 'booking_past';                    -- D29: el pago llegó cuando el turno ya había empezado: se devuelve
    elsif not public.provider_is_active(r.provider_id) then
      why := 'provider_suspended';              -- D43 (10/11): el profesional no está activo (suspendido): se devuelve
    else
      begin
        update public.bookings set status = 'confirmed', hold_expires_at = null, payment_id = pay_id,
               paid_mp = pay - fee_part - mpf_part, app_fee = fee_part, paid_mp_fee = mpf_part
         where id = r.id;
        ok := ok + 1; first_ok := coalesce(first_ok, r.id);
      exception when exclusion_violation then
        why := 'slot_taken';                     -- el hold venció y otro tomó el horario
      end;
    end if;
    insert into public.payment_bookings (payment_id, booking_id, amount, fee, result, reason)
    values (pay_id, r.id, pay, fee_part, case when why is null then 'confirmed' else 'refund' end, why);
    if why is not null and pay > 0 then
      if r.status in ('hold', 'expired') and r.payment_id is null then
        -- lo canceló el sistema, no el prestador: 'expired' con lo cobrado (el cliente ve que se le devuelve y por qué)
        update public.bookings set status = 'expired', hold_expires_at = null, payment_id = pay_id,
               paid_mp = pay - fee_part - mpf_part, app_fee = fee_part, paid_mp_fee = mpf_part
         where id = r.id;
      end if;
      perform public.refund_request(r.id, pay_id, pay, why);
      back := back + 1;
    end if;
  end loop;
  -- nada de este prestador en el pago: se devuelve todo lo cobrado (sin turno)
  if not exists (select 1 from public.payment_bookings where payment_id = pay_id) and left_amt > 0 then
    perform public.refund_request(null, pay_id, left_amt, 'unknown_booking');
    left_amt := 0;
  end if;

  update public.payments set
    outcome = case when cardinality(reasons) > 0 then 'review' when ok > 0 and back = 0 then 'confirmed' when ok > 0 then 'partial' else 'refund' end,
    review_reasons = reasons, updated_at = now()
   where id = pay_id;
  -- 4/11: el plazo que parece tener su cuenta NO se cambia solo: se le avisa (con los dos plazos) para que lo revise
  if new_term is not null then
    select mp_payment_id into mp_id from public.payments where id = pay_id;
    insert into public.provider_notices (provider_id, kind, ref, body)
    values (pid, 'mp_term', left('plazo-' || new_term || '-' || mp_id, 40),
            'Mercado Pago te cobró la comisión de acreditar ' || public.term_txt(new_term) || ' (' || public.money_txt(cost_mp) ||
            ') y en Horarios tenés elegido ' || public.term_txt(cur_term) || ' (pago n° ' || mp_id || '). Si tu cuenta de ' ||
            'Mercado Pago acredita ' || public.term_txt(new_term) || ', cambiá el plazo en Horarios: así tus clientes pagan lo que corresponde.')
    on conflict (provider_id, kind, ref) do nothing;
  end if;
  if ok > 0 then
    if uid is not null then perform public.link_client(pid, uid, nm); end if;
    perform public.notify_booking(first_ok, 'conf');
  end if;
  return jsonb_build_object('status', 'processed', 'payment', pay_id, 'confirmed', ok, 'refunded', back, 'review', reasons, 'extra', left_amt);
end $$;

-- ===================== 20261206200000_mp_refuerzo_cuentas.sql =====================
-- =====================================================================
-- TuTiempo · Etapa 1 · Refuerzo de Mercado Pago (plan: bloque 1, F2 «B reforzada»)
-- - Una misma cuenta de Mercado Pago no se puede conectar en dos negocios (F2-3 a, «account_in_use»): mp_connect toma un
--   candado por mp_user_id y la rechaza si cobra en otro negocio que no está eliminado. Solo afecta conexiones nuevas
--   (Bruno corrió la consulta de solo lectura el 6/12: en producción no hay ninguna compartida).
-- - Bitácora de cada conexión, reconexión, cambio de cuenta, desconexión y caída (mp_account_log, sin llaves; solo la
--   leen las funciones del servidor). mp_connect recibe quién la conectó (p_actor; mp-oauth lo guarda en el state).
-- - Cambio de la cuenta conectada (F2-10 a, R-S1): aviso mp_linked en la campanita, por email y push.
-- - Conexión vencida o que dejó de servir (R-T2): mp_account_error deja el aviso mp_reconnect desde el primer fallo
--   («renovar-…» mientras todavía cobra, «caida-…» cuando ya no; uno por conexión), con push y email, y la cuenta caída
--   aparece en «Para revisar» del admin aunque no tenga devoluciones pendientes (admin_review, lost). Si ya volvió a
--   conectar, el push y el email de esos avisos no se mandan (mp_connection_ok).
-- - my_mp_status suma lost, error y expiring_at (para Perfil).
-- Idempotente; no borra datos. Los tipos nuevos entran en los checks de provider_notices y email_outbox en esta misma
-- migración (si faltaran, el insert cortaría mp_connect). push_outbox no cambia: mp_linked va como 'cobros'.
-- =====================================================================

-- ---------- Bitácora ----------
create table if not exists public.mp_account_log (
  id            bigint generated always as identity primary key,
  provider_id   bigint references public.providers(id) on delete set null,
  mp_account_id bigint references public.mp_accounts(id) on delete set null,
  action        text not null check (action in ('connect','reconnect','change','disconnect','error','expired','save_failed')),
  actor         uuid,
  detail        jsonb check (detail is null or (jsonb_typeof(detail) = 'object' and pg_column_size(detail) <= 2000)),
  created_at    timestamptz not null default now()
);
create index if not exists mp_account_log_provider on public.mp_account_log (provider_id, created_at desc);
alter table public.mp_account_log enable row level security;
revoke all on public.mp_account_log from public, anon, authenticated;
grant select, insert on public.mp_account_log to service_role;

alter table public.mp_oauth_states add column if not exists created_by uuid;

-- ---------- Los tipos nuevos ----------
alter table public.provider_notices drop constraint if exists provider_notices_kind_check;
alter table public.provider_notices add constraint provider_notices_kind_check
  check (kind in ('mp_refunded','mp_charged_back','mp_in_mediation','mp_reconnect','mp_cost','mp_connect','new_follower','mp_term','holiday',
                  'suspended','reactivated','holiday_bookings','new_booking','client_cancel','mp_linked'));
alter table public.email_outbox drop constraint if exists email_outbox_kind_check;
alter table public.email_outbox add constraint email_outbox_kind_check
  check (kind in ('conf','r24','r2','rev','bday','cancel','account','new_booking','client_cancel','mp_linked','mp_reconnect'));

-- la conexión del negocio anda: cobra con una cuenta activa sin error de renovación
create or replace function public.mp_connection_ok(pid bigint) returns boolean
language sql stable security definer set search_path = public as $$
  select public.provider_can_charge(pid)
     and not exists (select 1 from public.mp_accounts a where a.provider_id = pid and a.status = 'active' and a.last_error is not null)
$$;

-- ---------- Conectar ----------
-- Como en 20261023215124_cobros.sql, más: candado por cuenta de Mercado Pago, account_in_use, bitácora y aviso de cambio.
drop function if exists public.mp_connect(bigint, text, text, text, int);
create or replace function public.mp_connect(p_provider bigint, p_mp_user_id text, p_access text, p_refresh text, p_expires_in int,
                                             p_actor uuid default null)
returns bigint
language plpgsql security definer set search_path = public as $$
declare acct bigint; uidtxt text := nullif(left(btrim(coalesce(p_mp_user_id, '')), 40), ''); last_uid text; act text;
begin
  if not exists (select 1 from public.providers where id = p_provider and status <> 'deleted') then raise exception 'not_found'; end if;
  if coalesce(p_access, '') = '' then raise exception 'bad_token'; end if;
  if uidtxt is null then raise exception 'bad_account'; end if;
  -- dos conexiones a la vez de la misma cuenta en dos negocios: una espera a la otra y la segunda ve la primera
  perform pg_advisory_xact_lock(hashtextextended('tt_mp_user:' || uidtxt, 0));
  if exists (select 1 from public.mp_accounts a join public.providers p on p.id = a.provider_id
              where a.mp_user_id = uidtxt and a.provider_id <> p_provider and a.status = 'active' and p.status <> 'deleted') then
    raise exception 'account_in_use';
  end if;
  -- la última cuenta del negocio (la activa o, si no hay, la más reciente): para saber si es la misma u otra
  select a.mp_user_id into last_uid from public.mp_accounts a where a.provider_id = p_provider
   order by (a.status = 'active') desc, a.connected_at desc, a.id desc limit 1;
  update public.mp_accounts set status = 'refunds_only', disconnected_at = now()
   where provider_id = p_provider and status = 'active' and mp_user_id is distinct from uidtxt;
  insert into public.mp_accounts as a (provider_id, mp_user_id, status, access_token, refresh_token, expires_at, connected_at, refreshed_at)
  values (p_provider, uidtxt, 'active', p_access, p_refresh,
          case when p_expires_in > 0 then now() + make_interval(secs => p_expires_in) end, now(), now())
  on conflict (provider_id, mp_user_id) do update set status = 'active', access_token = excluded.access_token,
     refresh_token = coalesce(excluded.refresh_token, a.refresh_token), expires_at = excluded.expires_at,
     connected_at = now(), refreshed_at = now(), disconnected_at = null, purged_at = null, last_error = null
  returning id into acct;
  act := case when last_uid is null then 'connect' when last_uid = uidtxt then 'reconnect' else 'change' end;
  insert into public.mp_account_log (provider_id, mp_account_id, action, actor, detail)
  values (p_provider, acct, act, p_actor,
          jsonb_build_object('mp_user_id', uidtxt) || case when act = 'change' then jsonb_build_object('before', last_uid) else '{}'::jsonb end);
  if act = 'change' then
    -- el aviso nunca corta la conexión
    begin
      insert into public.provider_notices (provider_id, kind, ref, body)
      values (p_provider, 'mp_linked', 'cuenta-' || acct || '-' || floor(extract(epoch from now()))::bigint,
              'Se conectó otra cuenta de Mercado Pago a tu negocio: desde ahora las señas se cobran en esa cuenta. '
              || 'Si no fuiste vos, cambiá tu contraseña y escribinos a contacto@tutiempo.com.ar.')
      on conflict do nothing;
    exception when others then
      raise warning 'mp_linked: %', sqlerrm;
    end;
  end if;
  return acct;
end $$;

-- ---------- Desconectar: igual que en 20261023215124_cobros.sql, con la bitácora ----------
create or replace function public.mp_disconnect() returns jsonb
language plpgsql security definer set search_path = public as $$
declare pid bigint := public.my_provider(); n int; acct bigint;
begin
  if pid is null then raise exception 'not_provider'; end if;
  update public.mp_accounts set status = 'refunds_only', disconnected_at = now() where provider_id = pid and status = 'active'
  returning id into acct;
  get diagnostics n = row_count;
  if n = 0 then raise exception 'mp_not_connected'; end if;
  insert into public.mp_account_log (provider_id, mp_account_id, action, actor) values (pid, acct, 'disconnect', auth.uid());
  update public.bookings set status = 'expired', hold_expires_at = now() - interval '1 second'
   where provider_id = pid and status = 'hold' and mp_preference_id is null;
  return public.my_mp_status();
end $$;

-- ---------- La llave no se pudo renovar o dejó de servir (R-T2) ----------
-- Como en 20261024043027_cobros_ajustes.sql (libera la reserva de la renovación; si venció, deja de cobrar), más el aviso
-- al negocio desde el primer fallo de la cuenta que cobra y la bitácora cuando cambia el error. p_notify = false: el
-- problema no es del negocio (por ejemplo, la clave de cifrado del servidor mal cargada), sin aviso.
drop function if exists public.mp_account_error(bigint, text, boolean);
create or replace function public.mp_account_error(p_account bigint, p_error text, p_expired boolean default false,
                                                   p_notify boolean default true) returns void
language plpgsql security definer set search_path = public as $$
declare a record; drop_now boolean;
begin
  select * into a from public.mp_accounts where id = p_account for update;
  if a.id is null then return; end if;
  drop_now := coalesce(p_expired, false) and a.status = 'active';
  update public.mp_accounts set last_error = left(p_error, 300), refreshing_until = null,
         status = case when drop_now then 'refunds_only' else status end,
         disconnected_at = case when drop_now then now() else disconnected_at end
   where id = a.id;
  if a.status <> 'active' then return; end if;
  -- nada de esto frena el registro del error
  begin
    if drop_now or a.last_error is distinct from left(p_error, 300) then
      insert into public.mp_account_log (provider_id, mp_account_id, action, detail)
      values (a.provider_id, a.id, case when drop_now then 'expired' when p_error like 'No se pudo guardar%' then 'save_failed' else 'error' end,
              jsonb_build_object('error', left(p_error, 200)));
    end if;
    if coalesce(p_notify, true) then
      insert into public.provider_notices (provider_id, kind, ref, body)
      values (a.provider_id, 'mp_reconnect',
              case when drop_now then 'caida-' else 'renovar-' end || a.id || '-' || floor(extract(epoch from a.connected_at))::bigint,
              case when drop_now
                   then 'Se cortó la conexión con tu cuenta de Mercado Pago: no podés cobrar señas y nadie puede reservarte online. '
                        || 'Volvé a conectarla en Perfil → Cobros con Mercado Pago.'
                   else 'No pudimos renovar la conexión con tu cuenta de Mercado Pago'
                        || coalesce(' (vence el ' || to_char(a.expires_at at time zone public.provider_tz(a.provider_id), 'DD/MM') || ')', '')
                        || '. Volvé a conectarla en Perfil → Cobros con Mercado Pago para no dejar de cobrar señas.' end)
      on conflict do nothing;
    end if;
  exception when others then
    raise warning 'mp_account_error: %', sqlerrm;
  end;
end $$;

-- ---------- Lo que ve el prestador (Perfil): como en 20261023215124_cobros.sql, más lost, error y expiring_at ----------
create or replace function public.my_mp_status() returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'can_charge', public.provider_can_charge(x.pid),
    'account', (select a.mp_user_id from public.mp_accounts a where a.provider_id = x.pid and a.status = 'active'),
    'expired', exists (select 1 from public.mp_accounts a where a.provider_id = x.pid and a.status = 'active' and a.expires_at <= now()),
    -- la renovación falla (todavía cobra): hasta cuándo sirve la llave
    'error', exists (select 1 from public.mp_accounts a where a.provider_id = x.pid and a.status = 'active' and a.last_error is not null),
    'expiring_at', (select a.expires_at from public.mp_accounts a where a.provider_id = x.pid and a.status = 'active' and a.last_error is not null),
    -- la que cobraba se cayó (venció o dejó de servir) y no hay otra conectada
    'lost', not exists (select 1 from public.mp_accounts a where a.provider_id = x.pid and a.status = 'active')
            and coalesce((select a.last_error is not null from public.mp_accounts a where a.provider_id = x.pid and a.status <> 'purged'
                           order by a.disconnected_at desc nulls last, a.id desc limit 1), false),
    'old_accounts', (select count(*) from public.mp_accounts a where a.provider_id = x.pid and a.status = 'refunds_only'),
    'future_paid', (select count(*) from public.bookings b where b.provider_id = x.pid and b.status = 'confirmed' and b.source = 'app'
                     and b.starts_at > now() and b.paid_mp > 0),
    'paying_now', (select count(*) from public.bookings b where b.provider_id = x.pid and b.status = 'hold'
                    and b.mp_preference_id is not null and b.hold_expires_at > now()),
    'refunds_pending', (select count(*) from public.refunds r where r.provider_id = x.pid and r.status in ('pending','failed')))
  from (select public.my_provider() as pid) x where x.pid is not null
$$;

-- ---------- Email: como en 20261111140000_reservas_al_profesional.sql, más mp_linked y mp_reconnect ----------
create or replace function public.provider_notices_email() returns trigger
language plpgsql security definer set search_path = public as $$
declare owner uuid; bk record;
begin
  if new.kind not in ('suspended','reactivated','new_booking','client_cancel','mp_linked','mp_reconnect') then return null; end if;
  select owner_id into owner from public.providers where id = new.provider_id;
  if owner is null then return null; end if;
  if new.kind in ('new_booking','client_cancel') then
    select b.id, b.starts_at into bk from public.bookings b where b.id = new.ref::bigint and b.provider_id = new.provider_id;
    if bk.id is null then return null; end if;
    insert into public.email_outbox (notice_id, user_id, kind, booking_id, expires_at)
    values (new.id, owner, new.kind, bk.id, least(now() + interval '3 days', bk.starts_at))
    on conflict do nothing;
  elsif new.kind in ('mp_linked','mp_reconnect') then
    insert into public.email_outbox (notice_id, user_id, kind, expires_at)
    values (new.id, owner, new.kind, now() + interval '3 days')
    on conflict do nothing;
  else
    insert into public.email_outbox (notice_id, user_id, kind, expires_at)
    values (new.id, owner, 'account', now() + interval '3 days')
    on conflict do nothing;
  end if;
  return null;
end $$;

-- asuntos y vigencia: como en 20261111140000_reservas_al_profesional.sql, más los dos de Mercado Pago
create or replace function public.emails_due(p_limit int default 50)
returns table (id bigint, to_email text, subject text, body text, provider_name text, site_url text, optional boolean, for_provider boolean)
language plpgsql security definer set search_path = public as $$
declare r record; skip text; subj text; site text := (select s.site_url from public.app_settings s where s.id);
begin
  for r in select o.id, o.kind, o.expires_at, o.user_id, coalesce(m.body, n.body) as body, coalesce(pm.name, pn.name) as pname,
                  n.kind as nkind, n.ref as nref, n.provider_id as npid, pn.status as pstatus, (o.notice_id is not null) as to_provider,
                  u.email, u.email_confirmed_at, coalesce(pr.email_notices, true) as wants, coalesce(pr.email_bookings, true) as wants_bk,
                  b.status as bstatus, b.starts_at, b.provider_id as bpid, b.client_name,
                  b.starts_at at time zone public.provider_tz(b.provider_id) as lt
             from public.email_outbox o
             left join public.client_messages m on m.id = o.message_id
             left join public.providers pm on pm.id = m.provider_id
             left join public.provider_notices n on n.id = o.notice_id
             left join public.providers pn on pn.id = n.provider_id
             join auth.users u on u.id = o.user_id
             left join public.profiles pr on pr.id = o.user_id
             left join public.bookings b on b.id = o.booking_id
            where o.status = 'pending' and o.next_attempt_at <= now()
            order by o.next_attempt_at, o.id
            limit greatest(coalesce(p_limit, 50), 1)
            for update of o skip locked loop
    skip := case when not r.wants and public.email_optional(r.kind) then 'opt_out'
                 when r.kind in ('new_booking','client_cancel') and not r.wants_bk then 'opt_out'
                 when r.kind = 'new_booking' and (r.bstatus is distinct from 'confirmed' or r.starts_at <= now()) then 'stale'
                 when r.kind = 'client_cancel' and (r.bstatus is distinct from 'cancelled_client' or r.starts_at <= now()) then 'stale'
                 when r.email is null or r.email_confirmed_at is null then 'no_email'
                 when r.expires_at <= now() then 'stale'
                 when r.body is null or r.pname is null then 'stale'
                 when r.kind in ('r24','r2','conf') and (r.bstatus is distinct from 'confirmed' or r.starts_at <= now()) then 'stale'
                 when r.kind = 'account' and (r.pstatus = 'deleted' or (r.nkind = 'suspended') <> (r.pstatus = 'suspended')) then 'stale'
                 -- Etapa 1: los de Mercado Pago; «Volvé a conectar» no se manda si ya volvió a conectar
                 when r.kind in ('mp_linked','mp_reconnect') and r.pstatus = 'deleted' then 'stale'
                 when r.kind = 'mp_reconnect' and public.mp_connection_ok(r.npid) then 'stale'
            end;
    if skip is not null then
      update public.email_outbox set status = 'skipped', skip_reason = skip where email_outbox.id = r.id;
      continue;
    end if;
    subj := case r.kind
      when 'new_booking' then 'Nueva reserva: ' || public.booking_who(r.client_name) || ' · ' || public.push_when(r.starts_at, r.bpid)
      when 'client_cancel' then 'Se canceló una reserva: ' || public.booking_who(r.client_name) || ' · ' || public.push_when(r.starts_at, r.bpid)
      when 'mp_linked' then 'Se conectó otra cuenta de Mercado Pago a tu negocio'
      when 'mp_reconnect' then case when r.nref like 'renovar-%' then 'Revisá la conexión de tu cuenta de Mercado Pago'
                                    else 'Volvé a conectar tu cuenta de Mercado Pago' end
      when 'account' then case r.nkind when 'suspended' then 'Tu cuenta de TuTiempo está suspendida' else 'Tu cuenta de TuTiempo está activa de nuevo' end
      when 'conf' then 'Tu turno en ' || r.pname || ' quedó confirmado'
      when 'r24'  then 'Mañana tenés turno en ' || r.pname
      when 'r2'   then 'Hoy a las ' || to_char(r.lt, 'HH24:MI') || ' tenés turno en ' || r.pname
      when 'rev'  then '¿Qué tal tu turno en ' || r.pname || '?'
      when 'bday' then '¡Feliz cumpleaños de parte de ' || r.pname || '!'
      else case r.bstatus
             when 'cancelled_provider' then r.pname || ' canceló tu turno'
             when 'expired' then 'No pudimos confirmar tu turno en ' || r.pname
             else 'Tu turno en ' || r.pname || ' quedó cancelado' end
    end;
    update public.email_outbox set next_attempt_at = now() + interval '15 minutes' where email_outbox.id = r.id;
    id := r.id; to_email := r.email; subject := left(subj, 200); body := r.body; provider_name := r.pname; site_url := site;
    optional := public.email_optional(r.kind) or r.kind in ('new_booking','client_cancel'); for_provider := r.to_provider;
    return next;
  end loop;
end $$;

-- ---------- Push: como en 20261112130000_avisos_solos.sql, más «renovar» y mp_linked ----------
create or replace function public.push_due(p_limit int default 100)
returns table (id bigint, endpoint text, p256dh text, auth text, title text, body text, url text, tag text, ttl int, urgency text)
language plpgsql security definer set search_path = public as $$
declare r record; skip text; hday text; t text; b text; u text; who text; svc text; pname text; lt timestamp;
        b_status text; b_start timestamptz; b_pid bigint; b_svc text; b_client text;
        o_start timestamptz; o_pid bigint; o_slug text; o_body text; a_kind text; a_status text;
begin
  for r in select o.id, o.kind, o.source, o.source_id, o.booking_id, o.expires_at, s.endpoint, s.p256dh, s.auth,
                  coalesce(pr.push_notices, true) as wants, coalesce(pr.push_bookings, true) as wants_bookings,
                  coalesce(pr.push_followers, true) as wants_followers
             from public.push_outbox o
             join public.push_subscriptions s on s.id = o.subscription_id
             left join public.profiles pr on pr.id = o.user_id
            where o.status = 'pending' and o.next_attempt_at <= now()
            order by o.next_attempt_at, o.id
            limit greatest(coalesce(p_limit, 100), 1)
            for update of o skip locked loop
    b_status := null; b_start := null; b_pid := null; b_svc := null; b_client := null;
    o_start := null; o_pid := null; o_slug := null; o_body := null; a_kind := null; a_status := null;
    if r.booking_id is not null then
      select bb.status, bb.starts_at, bb.provider_id, bb.service_name, bb.client_name into b_status, b_start, b_pid, b_svc, b_client
        from public.bookings bb where bb.id = r.booking_id;
    end if;
    if r.kind = 'offer' then
      select so.starts_at, so.provider_id, p.slug, m.body into o_start, o_pid, o_slug, o_body
        from public.client_messages m
        join public.slot_offers so on so.id = m.ref::bigint
        join public.providers p on p.id = so.provider_id
       where m.id = r.source_id and m.kind = 'offer';
    end if;
    if r.kind = 'account' then
      select n.kind, p.status into a_kind, a_status
        from public.provider_notices n join public.providers p on p.id = n.provider_id where n.id = r.source_id;
    end if;
    skip := case when (public.push_optional(r.kind) and not r.wants) or (public.push_booking_kind(r.kind) and not r.wants_bookings)
                   or (r.kind = 'new_follower' and not r.wants_followers) then 'opt_out'
                 when r.expires_at <= now() then 'stale'
                 when r.kind in ('conf','r24','r2','new_booking') and (b_status is distinct from 'confirmed' or b_start <= now()) then 'stale'
                 when r.kind = 'client_cancel' and (b_start is null or b_start <= now()) then 'stale'
                 -- 10/11 (20261110120000_avisos_seguidores.sql): dejó de seguir al profesional → lo que quedaba en la cola de ese profesional ya no le llega
                 when r.kind in ('offer','news') and not exists (
                        select 1 from public.client_messages m join public.follows f on f.provider_id = m.provider_id and f.user_id = m.user_id
                         where m.id = r.source_id) then 'unfollowed'
                 when r.kind = 'offer' and (o_start is null or o_start <= now()) then 'stale'
                 -- 10/11 · feriados (D39): el de 7 días antes, si ya eligió; el de los turnos, si ya lo abrió; los dos, si el
                 -- admin sacó el feriado
                 when r.kind = 'holiday' and exists (select 1 from public.provider_notices n where n.id = r.source_id and (
                        not exists (select 1 from public.holidays h where h.day::text = n.ref)
                        or (n.kind = 'holiday' and exists (select 1 from public.provider_holidays d where d.provider_id = n.provider_id and d.day::text = n.ref))
                        or (n.kind = 'holiday_bookings' and exists (select 1 from public.provider_holidays d where d.provider_id = n.provider_id and d.day::text = n.ref and d.open)))) then 'stale'
                 -- 10/11 · cuenta: el aviso de suspendida solo mientras lo esté; el de activa, solo si no la volvieron a suspender
                 when r.kind = 'account' and (a_kind is null or a_status = 'deleted' or (a_kind = 'suspended') <> (a_status = 'suspended')) then 'stale'
            end;
    if skip is not null then
      update public.push_outbox set status = 'skipped', skip_reason = skip where push_outbox.id = r.id;
      continue;
    end if;
    t := null; b := null; u := null;
    if r.source = 'message' then
      select p.name into pname from public.client_messages m join public.providers p on p.id = m.provider_id where m.id = r.source_id;
      lt := b_start at time zone public.provider_tz(b_pid);
      case r.kind
        when 'conf' then t := 'Turno confirmado'; b := pname || ' · ' || public.push_when(b_start, b_pid);
        when 'r24'  then t := 'Mañana tenés turno'; b := pname || ' a las ' || to_char(lt, 'HH24:MI');
        when 'r2'   then t := 'Hoy a las ' || to_char(lt, 'HH24:MI') || ' tenés turno'; b := pname || coalesce(' · ' || nullif(b_svc, ''), '');
        when 'rev'  then t := '¿Qué tal tu turno?'; b := 'Contale a ' || pname || ' cómo te fue';
        when 'bday' then t := '¡Feliz cumpleaños!'; b := 'De parte de ' || pname;
        when 'offer' then t := 'Turno libre en ' || pname; b := o_body;
        when 'news' then t := 'Novedad de ' || pname; select m.body into b from public.client_messages m where m.id = r.source_id;
        -- 12/11: el mensaje que el profesional le escribe (Clientes → Mensajes), con su texto
        when 'msg' then t := 'Mensaje de ' || pname; select m.body into b from public.client_messages m where m.id = r.source_id;
        else t := case when b_status = 'expired' then 'No pudimos confirmar tu turno' else 'Se canceló tu turno' end;
             b := pname || '. Abrí TuTiempo para ver el detalle.';
      end case;
      u := case when r.kind = 'news' then '/' || (select p.slug from public.client_messages m join public.providers p on p.id = m.provider_id where m.id = r.source_id)
                when r.kind = 'offer' then '/' || o_slug || '?dia=' || to_char(o_start at time zone public.provider_tz(o_pid), 'YYYY-MM-DD')
                when r.booking_id is not null and r.kind in ('conf','r24','r2','cancel','rev') then '/turno/' || r.booking_id
                else '/mis-turnos' end;
    elsif r.source = 'booking' then
      -- del cliente, solo el nombre de pila (sin apellido ni teléfono)
      who := left(coalesce(nullif(split_part(trim(b_client), ' ', 1), ''), 'Un cliente'), 30);
      svc := coalesce(nullif(b_svc, ''), 'Turno');
      t := case r.kind when 'new_booking' then 'Nueva reserva' else 'Se canceló una reserva' end;
      b := who || ' · ' || svc || ' · ' || public.push_when(b_start, b_pid);
      u := '/panel/agenda?dia=' || to_char(b_start at time zone public.provider_tz(b_pid), 'YYYY-MM-DD');
    else
      -- C06 (V8): un seguidor nuevo, con su nombre de pila (lo guarda el aviso; nada más). 4/11: a la pestaña Seguidores
      if r.kind = 'test' then
        -- 12/11: «Mandarme una de prueba» (Mi perfil → Notificaciones)
        t := 'Prueba de TuTiempo'; b := 'Si ves esto, las notificaciones funcionan en este dispositivo.'; u := '/';
      elsif r.kind = 'account' then
        -- 10/11 · cuenta suspendida (D43): llega siempre (aviso del servicio), a la Agenda, donde está el aviso fijo
        t := case a_kind when 'suspended' then 'Tu cuenta está suspendida' else 'Tu cuenta está activa de nuevo' end;
        b := case a_kind when 'suspended' then 'No aparecés en TuTiempo ni recibís reservas nuevas. Abrí tu panel para ver cómo resolverlo.'
                         else 'Ya aparecés en TuTiempo y podés recibir reservas nuevas.' end;
        u := '/panel/agenda';
      elsif r.kind = 'holiday' then
        -- 10/11 · feriados (D39): «El lunes 24/11 es feriado y tu agenda está cerrada. ¿Vas a trabajar?», a Horarios
        -- (Próximos feriados); «Tenés N turnos el …, que es feriado…», a la Agenda de ese día
        select n.body, case when n.kind = 'holiday_bookings' then n.ref end into b, hday from public.provider_notices n where n.id = r.source_id;
        if hday is not null then
          t := 'Turnos en un feriado'; u := '/panel/agenda?dia=' || hday;
        else
          t := 'Feriado: tu agenda está cerrada'; u := '/panel/horarios';
        end if;
      elsif r.kind = 'new_follower' then
        select n.body into b from public.provider_notices n where n.id = r.source_id;
        t := 'Nuevo seguidor'; b := left(coalesce(b, 'Alguien empezó a seguirte'), 120); u := '/panel/clientes?ver=seguidores';
      -- C41/C42 (V6): el aviso de TuTiempo para conectar Mercado Pago por primera vez ("Avisarle" en el admin)
      elsif r.kind = 'mp_reconnect' and (select n.kind from public.provider_notices n where n.id = r.source_id) = 'mp_connect' then
        t := 'Conectá Mercado Pago'; b := 'Sin Mercado Pago no podés cobrar señas ni recibir reservas online. Conectalo desde tu perfil.';
        u := '/panel/perfil';
      -- Etapa 1 · R-T2: no se pudo renovar la conexión (todavía cobra, vence pronto); si ya se arregló, no se manda
      elsif r.kind = 'mp_reconnect' and (select n.ref from public.provider_notices n where n.id = r.source_id) like 'renovar-%' then
        if public.mp_connection_ok((select n.provider_id from public.provider_notices n where n.id = r.source_id)) then
          t := null;
        else
          t := 'Revisá tu conexión con Mercado Pago'; b := 'No pudimos renovarla. Volvé a conectarla desde tu perfil para no dejar de cobrar señas.';
          u := '/panel/perfil';
        end if;
      -- Etapa 1 · R-S1: se conectó otra cuenta de Mercado Pago (mp_linked, push del tipo cobros)
      elsif r.kind = 'cobros' and (select n.kind from public.provider_notices n where n.id = r.source_id) = 'mp_linked' then
        t := 'Cambió tu cuenta de Mercado Pago'; b := 'Desde ahora las señas se cobran en la cuenta nueva. Si no fuiste vos, avisanos.';
        u := '/panel/perfil';
      elsif r.kind = 'mp_reconnect' and public.mp_connection_ok((select n.provider_id from public.provider_notices n where n.id = r.source_id)) then
        -- ya volvió a conectar: el aviso de «Volvé a conectar» no se manda
        t := null;
      else
        t := case r.kind when 'mp_reconnect' then 'Volvé a conectar Mercado Pago' else 'Novedad en tus cobros' end;
        b := case r.kind when 'mp_reconnect' then 'Hoy no podés cobrar señas. Conectalo desde tu perfil.' else 'Abrí tu panel para ver el detalle.' end;
        u := case r.kind when 'mp_reconnect' then '/panel/perfil' else '/panel/agenda' end;
      end if;
    end if;
    if t is null or b is null then
      update public.push_outbox set status = 'skipped', skip_reason = 'stale' where push_outbox.id = r.id;
      continue;
    end if;
    update public.push_outbox set next_attempt_at = now() + interval '2 minutes' where push_outbox.id = r.id;
    id := r.id; endpoint := r.endpoint; p256dh := r.p256dh; auth := r.auth; title := left(t, 80); body := left(b, 160); url := u;
    -- los avisos de un mismo turno se reemplazan entre sí en la pantalla (el recordatorio pisa a la confirmación)
    tag := case when r.booking_id is not null then 'turno-' || r.booking_id else r.kind || '-' || r.source_id end;
    -- cuánto la guarda el servicio de push si el dispositivo está apagado: hasta que vence, y nunca después del turno
    ttl := greatest(60, least(2419200, extract(epoch from (least(r.expires_at, case when r.kind in ('conf','r24','r2','new_booking') then b_start end) - now()))::int));
    urgency := case when r.kind in ('conf','cancel','r2','new_booking','client_cancel','mp_reconnect','account') then 'high' else 'normal' end;
    return next;
  end loop;
end $$;

-- ---------- «Para revisar»: como en 20261111120000_mp_ipn.sql, más las cuentas caídas sin otra conectada ----------
create or replace function public.admin_review() returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'forbidden'; end if;
  return jsonb_build_object(
    'refunds', (select coalesce(jsonb_agg(x order by x.failed desc, x.created_at), '[]') from (
      select r.id, r.amount, r.reason, r.status, r.attempts, r.last_error, r.last_attempt_at, r.next_attempt_at, r.created_at,
             r.mp_payment_id, (r.status = 'failed') as failed, p.name as provider_name, b.client_name, b.starts_at
      from public.refunds r left join public.providers p on p.id = r.provider_id left join public.bookings b on b.id = r.booking_id
      where r.status = 'failed' or (r.status = 'pending' and r.attempts > 0)
      order by r.created_at limit 200) x),
    'payments', (select coalesce(jsonb_agg(x order by x.created_at), '[]') from (
      select pm.id, pm.mp_payment_id, pm.amount, pm.fee_expected, pm.fee_mp, pm.mp_status, pm.review_reasons, pm.created_at,
             pm.mp_cost, pm.mp_cost_expected,
             pm.collector_id, (pm.mp_account_id is not null) as refundable_from_app, public.payment_reprocessable(pm.id) as reprocessable,
             -- lo que falta devolver: lo cobrado que no respalda un turno que sigue en pie, menos lo ya devuelto o pedido
             greatest(pm.amount
                      - coalesce((select sum(pb.amount) from public.payment_bookings pb join public.bookings b on b.id = pb.booking_id
                                  where pb.payment_id = pm.id and pb.result = 'confirmed'
                                    and b.status in ('confirmed','done','no_show','cancelled_client')), 0)
                      - coalesce((select sum(r.amount) from public.refunds r where r.payment_id = pm.id and r.status <> 'cancelled'), 0), 0) as refundable,
             p.name as provider_name, (select min(b.client_name) from public.bookings b where b.payment_id = pm.id) as client_name
      from public.payments pm left join public.providers p on p.id = pm.provider_id
      where pm.outcome = 'review' and pm.review_resolved_at is null
      order by pm.created_at limit 200) x),
    -- cuentas que hoy no pueden cobrar o devolver por un error de su llave: las que cobran, y las de solo devoluciones
    -- que todavía tienen devoluciones pendientes
    'accounts', (select coalesce(jsonb_agg(x order by x.error_at), '[]') from (
      select a.id, a.mp_user_id, a.status, a.last_error, coalesce(a.last_error_at, a.connected_at) as error_at, p.name as provider_name,
             (select count(*) from public.refunds r where r.mp_account_id = a.id and r.status in ('pending','failed')) as refunds_pending,
             -- Etapa 1 · R-T2: la que cobraba se cayó y el negocio no conectó otra (hoy no puede cobrar señas)
             (a.status <> 'active' and p.status = 'active' and not exists (select 1 from public.mp_accounts c where c.provider_id = a.provider_id and c.status = 'active')) as lost,
             a.expires_at
      from public.mp_accounts a join public.providers p on p.id = a.provider_id
      where a.last_error is not null and a.status <> 'purged'
        and (a.status = 'active' or exists (select 1 from public.refunds r where r.mp_account_id = a.id and r.status in ('pending','failed'))
             or (p.status = 'active'
                 and not exists (select 1 from public.mp_accounts c where c.provider_id = a.provider_id and c.status = 'active')
                 and a.id = (select c.id from public.mp_accounts c where c.provider_id = a.provider_id and c.status <> 'purged'
                              order by c.disconnected_at desc nulls last, c.id desc limit 1)))
      order by coalesce(a.last_error_at, a.connected_at) limit 200) x),
    -- los descartados de los últimos 30 días (el detalle de cada uno, con su diagnóstico)
    'webhook_events', (select coalesce(jsonb_agg(x order by x.last_at desc), '[]') from (
      select e.id, e.mp_payment_id, e.reason, e.detail, e.diag, e.hits, e.created_at, e.last_at, p.name as provider_name
      from public.mp_webhook_events e left join public.providers p on p.id = e.provider_id
      where e.last_at > now() - interval '30 days'
      order by e.last_at desc limit 200) x),
    -- y agrupados por motivo: cuántos avisos (hits), en cuántos registros y el último
    'webhook_groups', (select coalesce(jsonb_agg(x order by x.last_at desc), '[]') from (
      select e.reason, sum(e.hits) as hits, count(*) as rows, max(e.last_at) as last_at
      from public.mp_webhook_events e
      where e.last_at > now() - interval '30 days'
      group by e.reason) x),
    -- avisos rechazados antes de procesar (casi siempre, Mercado Pago mal configurado) y pagos sin aviso, últimos 7 días.
    -- 'active': hay un rechazo sin una firma válida después (del mismo prestador): el aviso sigue hasta que vuelvan a validar.
    'webhook_alert', (select jsonb_build_object(
        'rejected', coalesce(sum(e.hits) filter (where e.reason in ('bad_signature','stale_signature','no_signature','bad_request','config_error','ipn_ignored')), 0),
        'rejected_last', max(e.last_at) filter (where e.reason in ('bad_signature','stale_signature','no_signature','bad_request','config_error','ipn_ignored')),
        'rejected_reason', (select e2.reason from public.mp_webhook_events e2
                             where e2.last_at > now() - interval '7 days'
                               and e2.reason in ('bad_signature','stale_signature','no_signature','bad_request','config_error','ipn_ignored')
                             order by e2.last_at desc limit 1),
        'active', coalesce(bool_or(public.mp_webhook_rejected_open(e.provider_id, e.last_at))
                             filter (where e.reason in ('bad_signature','stale_signature','no_signature','bad_request','config_error','ipn_ignored')), false),
        'last_ok', (select max(s.last_ok_at) from public.mp_webhook_status s),
        'recovered', count(*) filter (where e.reason = 'recovered'),
        'recovered_last', max(e.last_at) filter (where e.reason = 'recovered'))
      from public.mp_webhook_events e where e.last_at > now() - interval '7 days'));
end $$;

-- ---------- Permisos ----------
revoke execute on function public.mp_connect(bigint, text, text, text, int, uuid), public.mp_account_error(bigint, text, boolean, boolean),
  public.mp_connection_ok(bigint), public.mp_disconnect(), public.my_mp_status()
  from public, anon, authenticated;
grant execute on function public.mp_connect(bigint, text, text, text, int, uuid), public.mp_account_error(bigint, text, boolean, boolean)
  to service_role;
grant execute on function public.mp_disconnect(), public.my_mp_status() to authenticated;
revoke execute on function public.emails_due(int), public.push_due(int), public.provider_notices_email() from public, anon, authenticated;
grant execute on function public.emails_due(int), public.push_due(int) to service_role;
grant execute on function public.admin_review() to authenticated;

-- ===================== 20261207120000_nucleo_reserva.sql =====================
-- F1 · R0 (plan de implementación, Bloque 2): un solo núcleo de reserva y uno de cancelación del cliente, SIN cambio
-- de comportamiento. Integrantes (F1), cuentas secundarias (F2) e invitados (F3) completan estos núcleos con
-- `create or replace` de la MISMA firma, sin volver a partir book_slot (análisis de impacto, §2.2.4 e I-1).
--   · book_slot_core: el cuerpo de book_slot de 20261103040000_comision_total.sql, movido. Cambia solo de dónde salen el
--     cliente (p_uid en lugar de auth.uid()) y su nombre (p_name: lo lee el envoltorio de profiles, como antes).
--     p_guest, p_phone, p_need_charge y p_staff tienen que venir nulos (o false) hasta F3 y F1: si no, 'not_supported'.
--     Sin grant para nadie: solo lo llaman funciones de la base.
--   · book_slot: la misma firma de 7 parámetros y los mismos grants, como envoltorio (login_required, nombre, núcleo).
--   · cancel_client_core(b): lo que hace cancel_by_client con el turno ya leído y trabado; cancel_by_client, envoltorio.

create or replace function public.book_slot_core(p_uid uuid, p_guest bigint, p_name text, p_phone text, p_need_charge boolean,
                                                 p_service bigint, p_start timestamptz, p_repeat_weeks int, p_extra int,
                                                 p_pay text, p_addons bigint[], p_intake jsonb, p_staff bigint)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  uid uuid := p_uid; s record; p record; st record; tz text; nm text := p_name;
  i int; t timestamptz; lt timestamp; disc smallint; v_price int; dep int; v_fee int; v_mp int; v_full boolean;
  v_cpct numeric := public.deposit_commission(); v_mpct numeric; parts int[];
  ids bigint[] := '{}'; deps int[] := '{}'; total int := 0; bal int; w int := 0; left_w int; pay int;
  sid uuid := case when coalesce(p_extra,0) > 0 then gen_random_uuid() end; bid bigint; skipped int := 0;
  ad_ids bigint[] := array(select distinct x from unnest(coalesce(p_addons,'{}')) x where x is not null);
  ad_price int := 0; ad_min int := 0; ad_json jsonb := '[]'; ad_n int := 0; dur int; v_intake jsonb := '{}';
  v_cash boolean := coalesce(p_pay,'mp') = 'cash'; v_reward boolean := coalesce(p_pay,'mp') = 'reward'; v_have int;
begin
  -- R0: invitados (F3) e integrantes (F1) completan el núcleo con esta misma firma; hasta entonces, nulos
  if p_guest is not null or p_phone is not null or coalesce(p_need_charge, false) or p_staff is not null then
    raise exception 'not_supported';
  end if;
  if uid is null then raise exception 'login_required' using errcode = '28000'; end if;
  if coalesce(p_pay,'mp') not in ('mp','cash','reward') then raise exception 'bad_pay'; end if;
  if coalesce(p_repeat_weeks,0) not in (0,1,2,3,4,6) or coalesce(p_extra,0) not between 0 and 3
     or (coalesce(p_extra,0) > 0 and coalesce(p_repeat_weeks,0) = 0) then raise exception 'bad_repeat'; end if;
  if cardinality(ad_ids) > 10 then raise exception 'bad_addon'; end if;
  select * into s from public.services where id = p_service and active;
  if s is null then raise exception 'service_not_found'; end if;
  select * into p from public.providers where id = s.provider_id and status = 'active';
  if p is null then raise exception 'provider_not_available'; end if;
  select * into st from public.provider_settings where provider_id = p.id;
  if st is null or not st.online then raise exception 'online_booking_off'; end if;
  -- anti-abuso: nadie puede "acaparar" horarios con reservas sin pagar
  if (select count(*) from public.bookings where client_id = uid and status = 'hold' and hold_expires_at > now()) >= 5 then
    raise exception 'too_many_holds';
  end if;
  if (select count(*) from public.bookings where client_id = uid and source = 'app' and status in ('hold','expired') and created_at > now() - interval '24 hours') >= 20 then
    raise exception 'too_many_attempts';
  end if;
  -- adicionales: solo los de ESTE servicio; precio y minutos salen de la base
  if cardinality(ad_ids) > 0 then
    select count(*), coalesce(sum(price),0), coalesce(sum(duration_min),0),
           coalesce(jsonb_agg(jsonb_build_object('id', id, 'name', name, 'price', price, 'min', duration_min) order by sort, id), '[]')
      into ad_n, ad_price, ad_min, ad_json
      from public.service_addons where id = any(ad_ids) and service_id = s.id and active;
    if ad_n <> cardinality(ad_ids) then raise exception 'bad_addon'; end if;
  end if;
  dur := s.duration_min + ad_min;
  if dur > 480 then raise exception 'bad_addon'; end if;
  -- preguntas previas: solo texto corto, claves simples, máximo 12
  if jsonb_typeof(coalesce(p_intake,'{}')) = 'object' then
    select coalesce(jsonb_object_agg(k, v), '{}') into v_intake from (
      select key as k, left(regexp_replace(value #>> '{}', '[[:cntrl:]]', ' ', 'g'), 200) as v
      from jsonb_each(p_intake)
      where key ~ '^[a-z_]{1,20}$' and jsonb_typeof(value) in ('string','number','boolean')
      limit 12) x;
  end if;
  tz := public.provider_tz(p.id);
  -- D30: % de Mercado Pago del plazo de acreditación que eligió el prestador (0 hasta que el admin lo cargue)
  v_mpct := public.mp_term_pct(st.payout_term);
  perform public.expire_holds(p.id);
  v_full := false;   -- el que faltó perdió su seña: no se le cobra el total en las próximas reservas
  -- premio de la tarjeta de sellos: ese mismo servicio gratis, con SU tarjeta llena, sin repetir
  if v_reward then
    if coalesce(p_extra,0) > 0 or cardinality(ad_ids) > 0 then raise exception 'bad_repeat'; end if;
    if not st.stamps_on or s.stamp_goal is null then raise exception 'reward_not_available'; end if;
    select stamps into v_have from public.loyalty_cards where provider_id = p.id and user_id = uid and service_id = s.id for update;
    if coalesce(v_have,0) < s.stamp_goal then raise exception 'not_enough_stamps'; end if;
  end if;
  -- la seña se paga SIEMPRE con Mercado Pago; 'cash' = el resto en efectivo en el local (si el prestador lo acepta y el cliente no tiene faltas)
  if v_cash then
    if not st.cash_ok or v_full then raise exception 'cash_not_allowed'; end if;
  end if;

  for i in 0 .. coalesce(p_extra,0) loop
    t := p_start + make_interval(days => 7 * coalesce(p_repeat_weeks,0) * i);
    lt := t at time zone tz;
    if not public.slot_fits(p.id, lt, dur)
       or (i = 0 and (t < now() + make_interval(mins => st.notice_min)
                      or lt::date > (now() at time zone tz)::date + st.ahead_days - 1))
       -- D15: una serie puede pasar los 31 días del turnero, pero ningún turno a más de 90 días desde hoy
       or (i > 0 and lt::date > (now() at time zone tz)::date + 90) then
      if i = 0 then raise exception 'slot_not_available'; end if;
      skipped := skipped + 1; continue;
    end if;
    disc := public.happy_disc(p.id, lt);
    v_price := case when v_reward then 0 else round((s.price + ad_price) * (100 - disc) / 100.0) end;
    dep := case when v_reward then 0 when st.pay_mode = 'full' or v_full then v_price else round(v_price * st.deposit_pct / 100.0) end;
    -- D34: comisión de TuTiempo = % del PRECIO FINAL del turno (con happy hour y adicionales), cobrada al reservar junto
    -- con la seña; el costo de Mercado Pago no cambia: total = (seña + comisión) / (1 − % MP), redondeado para arriba.
    parts := public.charge_parts(dep, v_price, v_cpct, v_mpct);
    v_fee := parts[1]; v_mp := parts[2];
    begin
      insert into public.bookings (provider_id, service_id, client_id, client_name, service_name, source, status,
                                   starts_at, ends_at, buffer_min, price, discount_pct, deposit, client_fee, mp_fee, mp_fee_pct, series_id, hold_expires_at, addons, intake, pay_method)
      values (p.id, s.id, uid, nm, s.name, 'app', 'hold', t, t + make_interval(mins => dur), st.buffer_min,
              v_price, disc, dep, v_fee, v_mp, case when v_mp > 0 then v_mpct else 0 end, sid, now() + interval '10 minutes', ad_json, v_intake, case when v_cash then 'cash' when v_reward then 'reward' else 'mp' end)
      returning id into bid;
    exception when exclusion_violation then
      if i = 0 then raise exception 'slot_taken'; end if;
      skipped := skipped + 1; continue;
    end;
    ids := ids || bid; deps := deps || dep; total := total + dep + v_fee + v_mp;
  end loop;

  -- Bloque 1 (H23): si hay que pagar con Mercado Pago, el prestador tiene que poder cobrar hoy
  if total - w > 0 and not public.provider_can_charge(p.id) then raise exception 'provider_mp_not_connected'; end if;
  -- sin saldo TuTiempo: se paga con Mercado Pago o en efectivo en el local
  if v_reward then perform public.stamp_add(p.id, uid, s.id, -s.stamp_goal, 'redeem', ids[1]); end if;
  if total - w = 0 then
    update public.bookings set status = 'confirmed', hold_expires_at = null where id = any(ids);
    perform public.link_client(p.id, uid, nm);
    perform public.notify_booking(ids[1], 'conf');
    return jsonb_build_object('status','confirmed','booking_ids', to_jsonb(ids), 'amount_due', 0, 'pay', case when v_cash then 'cash' when v_reward then 'reward' else 'mp' end,
                              'wallet_used', w, 'skipped', skipped, 'series_id', sid, 'price', v_price, 'duration', dur);
  end if;
  return jsonb_build_object('status','pending_payment','booking_ids', to_jsonb(ids), 'amount_due', total - w,
                            'wallet_used', w, 'skipped', skipped, 'series_id', sid, 'price', v_price, 'duration', dur,
                            'hold_expires_at', now() + interval '10 minutes');
end $$;

revoke all on function public.book_slot_core(uuid, bigint, text, text, boolean, bigint, timestamptz, int, int, text, bigint[], jsonb, bigint)
  from public, anon, authenticated, service_role;

create or replace function public.book_slot(p_service bigint, p_start timestamptz, p_repeat_weeks int default 0,
                                            p_extra int default 0, p_pay text default 'mp',
                                            p_addons bigint[] default '{}', p_intake jsonb default '{}')
returns jsonb
language plpgsql security definer set search_path = public as $$
declare uid uuid := auth.uid(); nm text;
begin
  if uid is null then raise exception 'login_required' using errcode = '28000'; end if;
  select coalesce(nullif(full_name,''),'Cliente') into nm from public.profiles where id = uid;
  return public.book_slot_core(uid, null, nm, null, false, p_service, p_start, p_repeat_weeks, p_extra, p_pay,
                               p_addons, p_intake, null);
end $$;

-- Cliente avisa que no va (o suelta un hold sin pagar): el cuerpo de cancel_by_client de 20261001000004_functions.sql,
-- con el turno ya leído y trabado por quien llama.
create or replace function public.cancel_client_core(b public.bookings) returns jsonb
language plpgsql security definer set search_path = public as $$
declare waiting int;
begin
  if b.status = 'hold' then
    update public.bookings set status = 'expired', hold_expires_at = now() - interval '1 second' where id = b.id;
    if b.paid_wallet > 0 then
      insert into public.wallet_movements (user_id, kind, amount, booking_id, note) values (b.client_id, 'refund', b.paid_wallet, b.id, 'Devolución: reserva sin pagar');
      update public.bookings set paid_wallet = 0 where id = b.id;
    end if;
    return jsonb_build_object('status','released');
  end if;
  if b.status <> 'confirmed' or b.starts_at <= now() then raise exception 'cannot_cancel'; end if;
  update public.bookings set status = 'cancelled_client' where id = b.id;
  perform public.stamp_refund(b.id);
  select count(*) into waiting from public.waitlist
   where provider_id = b.provider_id and day = (b.starts_at at time zone public.provider_tz(b.provider_id))::date;
  return jsonb_build_object('status','cancelled','kept_by_provider', b.paid_mp + b.paid_wallet, 'waitlist', waiting);
end $$;

revoke all on function public.cancel_client_core(public.bookings) from public, anon, authenticated, service_role;

create or replace function public.cancel_by_client(p_booking bigint) returns jsonb
language plpgsql security definer set search_path = public as $$
declare b public.bookings;
begin
  select * into b from public.bookings where id = p_booking and client_id = auth.uid() for update;
  if b.id is null then raise exception 'not_found'; end if;
  return public.cancel_client_core(b);
end $$;

-- ===================== 20261207150000_empleados.sql =====================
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

-- ===================== 20261207160000_empleados_turnero.sql =====================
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

-- ===================== 20261207170000_empleados_panel.sql =====================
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

-- ===================== 20261207180000_empleados_reasignar.sql =====================
-- F1 · Empleados (D68), parte 2c-1: reasignar un turno a otro integrante y avisarle al cliente.
--   · booking_reassign: solo el dueño; un turno confirmado que no empezó pasa a otro integrante activo que hace ese
--     servicio y trabaja a esa hora (su horario propio o el del negocio, D68 (5)); si su carril está ocupado, slot_taken
--     (lo frena bookings_no_overlap_lane). Queda en booking_staff_log. No cambia precio, seña ni cobro.
--   · aviso nuevo 'reassign' al cliente de la app (D68 (6)): campanita, push y email. ref = «turno-integrante-momento»
--     (cada cambio, su aviso); si el turno vuelve a cambiar antes de mandarse, el viejo se saltea ('stale').
--   · {profesional} en los mensajes del negocio (notify_booking): el nombre de pila de quien atiende (D68 (15)).

-- ---------- Tipos de aviso ----------
alter table public.client_messages drop constraint if exists client_messages_kind_check;
alter table public.client_messages add constraint client_messages_kind_check
  check (kind in ('msg','conf','r24','r2','rev','bday','cancel','offer','news','reassign'));
alter table public.push_outbox drop constraint if exists push_outbox_kind_check;
alter table public.push_outbox add constraint push_outbox_kind_check
  check (kind in ('conf','r24','r2','rev','bday','cancel','new_booking','client_cancel','cobros','mp_reconnect','new_follower','offer','news','holiday',
                  'account','msg','test','reassign')) not valid;
alter table public.email_outbox drop constraint if exists email_outbox_kind_check;
alter table public.email_outbox add constraint email_outbox_kind_check
  check (kind in ('conf','r24','r2','rev','bday','cancel','account','new_booking','client_cancel','mp_linked','mp_reconnect','reassign'));

-- el turno de un aviso: el ref es su id, o «id-integrante-momento» en 'reassign'
create or replace function public.message_booking_id(p_kind text, p_ref text) returns bigint
language sql immutable set search_path = public as $$
  select case when p_kind = 'bday' then null
              when p_ref ~ '^[0-9]{1,18}$' then p_ref::bigint
              when p_kind = 'reassign' and p_ref ~ '^[0-9]{1,18}-' then split_part(p_ref, '-', 1)::bigint end
$$;

-- ---------- Push y email del aviso (como en 20261112130000_avisos_solos.sql y 20261026033854_emails.sql, más 'reassign') ----------
create or replace function public.client_messages_push() returns trigger
language plpgsql security definer set search_path = public as $$
declare bid bigint; starts timestamptz;
begin
  if new.kind not in ('conf','r24','r2','rev','bday','cancel','offer','news','msg','reassign') then return null; end if;
  if new.kind in ('news','msg') then
    perform public.push_enqueue(new.user_id, new.kind, 'message', new.id, null, now() + interval '2 days');
    return null;
  end if;
  if new.kind = 'offer' then
    -- la oferta vale hasta que empieza el horario
    select o.starts_at into starts from public.slot_offers o where o.id = new.ref::bigint;
    if starts is null then return null; end if;
    perform public.push_enqueue(new.user_id, 'offer', 'message', new.id, null, starts);
    return null;
  end if;
  select id, starts_at into bid, starts from public.bookings where id = public.message_booking_id(new.kind, new.ref);
  perform public.push_enqueue(new.user_id, new.kind, 'message', new.id, bid,
    -- un recordatorio vale hasta que empieza el turno; el resto, dos días
    case when new.kind in ('r24','r2') and starts is not null then starts else now() + interval '2 days' end);
  return null;
end $$;

create or replace function public.client_messages_email() returns trigger
language plpgsql security definer set search_path = public as $$
declare bid bigint; starts timestamptz;
begin
  if new.kind not in ('conf','r24','r2','rev','bday','cancel','reassign') then return null; end if;
  if public.email_optional(new.kind) and not coalesce((select email_notices from public.profiles where id = new.user_id), true) then
    return null;
  end if;
  select id, starts_at into bid, starts from public.bookings where id = public.message_booking_id(new.kind, new.ref);
  insert into public.email_outbox (message_id, user_id, kind, booking_id, expires_at)
  values (new.id, new.user_id, new.kind, bid,
          -- un recordatorio vale hasta que empieza el turno; el resto, dos días
          case when new.kind in ('r24','r2') and starts is not null then starts else now() + interval '2 days' end)
  on conflict (message_id) do nothing;
  return null;
end $$;

-- ---------- {profesional} (como en 20261110190000_eliminar_bloquear.sql) ----------
create or replace function public.notify_booking(bid bigint, k text) returns void
language plpgsql security definer set search_path = public as $$
declare b record; t record; p record; lt timestamp; body text; who text;
        dias text[] := array['domingo','lunes','martes','miércoles','jueves','viernes','sábado'];
begin
  if bid is null then return; end if;
  select * into b from public.bookings where id = bid;
  if b is null or b.client_id is null or b.source <> 'app' then return; end if;
  if k = 'cancel' then
    if b.settle_by_provider then
      select true as enabled, '{barberia} tuvo que cancelar tu turno del {dia} a las {hora}. {barberia} se va a comunicar con vos para devolverte la seña ($' ||
             replace(to_char(b.paid_mp + b.paid_wallet, 'FM999,999,999'), ',', '.') || ') o pasarte el turno a otro día.' as body into t;
    else
      select true as enabled, '{barberia} tuvo que cancelar tu turno del {dia} a las {hora}.' ||
             case when b.paid_mp > 0 then ' Te devolvemos todo lo que pagaste ($' || replace(to_char(b.paid_mp + least(b.client_fee, b.app_fee) + b.paid_mp_fee, 'FM999,999,999'), ',', '.') || ').' else '' end ||
             case when public.client_blocked(b.provider_id, b.client_id) then '' else ' Reprogramalo cuando quieras desde Mis turnos: {link}' end as body into t;
    end if;
  else
    select enabled, mt.body into t from public.message_templates mt where provider_id = b.provider_id and key = k;
    if t is null or not t.enabled then return; end if;
  end if;
  select id, name, address, slug into p from public.providers where id = b.provider_id;
  lt := b.starts_at at time zone public.provider_tz(b.provider_id);
  -- F1 (D68 (6), (15)): {profesional} es el nombre de pila de quien atiende; sin integrante, el negocio
  who := coalesce((select nullif(split_part(btrim(s.name), ' ', 1), '') from public.provider_staff s where s.id = b.staff_id), p.name);
  body := replace(replace(replace(replace(replace(replace(replace(t.body,
            '{nombre}', split_part(coalesce(b.client_name, ''), ' ', 1)), '{barberia}', p.name),
            '{dia}', dias[extract(dow from lt)::int + 1] || ' ' || extract(day from lt)::int || '/' || extract(month from lt)::int),
            '{hora}', to_char(lt, 'HH24:MI')), '{direccion}', coalesce(p.address, '')), '{link}', public.provider_link(p.id, p.slug)), '{profesional}', who);
  if k = 'rev' and exists (select 1 from public.loyalty_events where booking_id = bid and kind = 'earn') then
    body := body || ' 🎟️ Sumaste 1 sello en tu tarjeta de ' || coalesce(b.service_name, 'este servicio') || '.';
  end if;
  insert into public.client_messages (provider_id, user_id, body, kind, ref)
  values (b.provider_id, b.client_id, left(body, 600), k, bid::text) on conflict do nothing;
end $$;

-- ---------- Asuntos (como en 20261206200000_mp_refuerzo_cuentas.sql, más 'reassign') ----------
create or replace function public.emails_due(p_limit int default 50)
returns table (id bigint, to_email text, subject text, body text, provider_name text, site_url text, optional boolean, for_provider boolean)
language plpgsql security definer set search_path = public as $$
declare r record; skip text; subj text; site text := (select s.site_url from public.app_settings s where s.id);
begin
  for r in select o.id, o.kind, o.expires_at, o.user_id, coalesce(m.body, n.body) as body, m.ref as mref, coalesce(pm.name, pn.name) as pname,
                  n.kind as nkind, n.ref as nref, n.provider_id as npid, pn.status as pstatus, (o.notice_id is not null) as to_provider,
                  u.email, u.email_confirmed_at, coalesce(pr.email_notices, true) as wants, coalesce(pr.email_bookings, true) as wants_bk,
                  b.status as bstatus, b.starts_at, b.staff_id as bstaff, b.provider_id as bpid, b.client_name,
                  b.starts_at at time zone public.provider_tz(b.provider_id) as lt
             from public.email_outbox o
             left join public.client_messages m on m.id = o.message_id
             left join public.providers pm on pm.id = m.provider_id
             left join public.provider_notices n on n.id = o.notice_id
             left join public.providers pn on pn.id = n.provider_id
             join auth.users u on u.id = o.user_id
             left join public.profiles pr on pr.id = o.user_id
             left join public.bookings b on b.id = o.booking_id
            where o.status = 'pending' and o.next_attempt_at <= now()
            order by o.next_attempt_at, o.id
            limit greatest(coalesce(p_limit, 50), 1)
            for update of o skip locked loop
    skip := case when not r.wants and public.email_optional(r.kind) then 'opt_out'
                 when r.kind in ('new_booking','client_cancel') and not r.wants_bk then 'opt_out'
                 when r.kind = 'new_booking' and (r.bstatus is distinct from 'confirmed' or r.starts_at <= now()) then 'stale'
                 when r.kind = 'client_cancel' and (r.bstatus is distinct from 'cancelled_client' or r.starts_at <= now()) then 'stale'
                 when r.email is null or r.email_confirmed_at is null then 'no_email'
                 when r.expires_at <= now() then 'stale'
                 when r.body is null or r.pname is null then 'stale'
                 when r.kind in ('r24','r2','conf','reassign') and (r.bstatus is distinct from 'confirmed' or r.starts_at <= now()) then 'stale'
                 -- F1 (D68 (6)): el turno ya cambió otra vez de integrante
                 when r.kind = 'reassign' and r.bstaff::text is distinct from split_part(r.mref, '-', 2) then 'stale'
                 when r.kind = 'account' and (r.pstatus = 'deleted' or (r.nkind = 'suspended') <> (r.pstatus = 'suspended')) then 'stale'
                 -- Etapa 1: los de Mercado Pago; «Volvé a conectar» no se manda si ya volvió a conectar
                 when r.kind in ('mp_linked','mp_reconnect') and r.pstatus = 'deleted' then 'stale'
                 when r.kind = 'mp_reconnect' and public.mp_connection_ok(r.npid) then 'stale'
            end;
    if skip is not null then
      update public.email_outbox set status = 'skipped', skip_reason = skip where email_outbox.id = r.id;
      continue;
    end if;
    subj := case r.kind
      when 'new_booking' then 'Nueva reserva: ' || public.booking_who(r.client_name) || ' · ' || public.push_when(r.starts_at, r.bpid)
      when 'client_cancel' then 'Se canceló una reserva: ' || public.booking_who(r.client_name) || ' · ' || public.push_when(r.starts_at, r.bpid)
      when 'mp_linked' then 'Se conectó otra cuenta de Mercado Pago a tu negocio'
      when 'mp_reconnect' then case when r.nref like 'renovar-%' then 'Revisá la conexión de tu cuenta de Mercado Pago'
                                    else 'Volvé a conectar tu cuenta de Mercado Pago' end
      when 'account' then case r.nkind when 'suspended' then 'Tu cuenta de TuTiempo está suspendida' else 'Tu cuenta de TuTiempo está activa de nuevo' end
      when 'conf' then 'Tu turno en ' || r.pname || ' quedó confirmado'
      when 'reassign' then 'Cambió quién te atiende en ' || r.pname
      when 'r24'  then 'Mañana tenés turno en ' || r.pname
      when 'r2'   then 'Hoy a las ' || to_char(r.lt, 'HH24:MI') || ' tenés turno en ' || r.pname
      when 'rev'  then '¿Qué tal tu turno en ' || r.pname || '?'
      when 'bday' then '¡Feliz cumpleaños de parte de ' || r.pname || '!'
      else case r.bstatus
             when 'cancelled_provider' then r.pname || ' canceló tu turno'
             when 'expired' then 'No pudimos confirmar tu turno en ' || r.pname
             else 'Tu turno en ' || r.pname || ' quedó cancelado' end
    end;
    update public.email_outbox set next_attempt_at = now() + interval '15 minutes' where email_outbox.id = r.id;
    id := r.id; to_email := r.email; subject := left(subj, 200); body := r.body; provider_name := r.pname; site_url := site;
    optional := public.email_optional(r.kind) or r.kind in ('new_booking','client_cancel'); for_provider := r.to_provider;
    return next;
  end loop;
end $$;

-- ---------- Push (como en 20261206200000_mp_refuerzo_cuentas.sql, más 'reassign') ----------
create or replace function public.push_due(p_limit int default 100)
returns table (id bigint, endpoint text, p256dh text, auth text, title text, body text, url text, tag text, ttl int, urgency text)
language plpgsql security definer set search_path = public as $$
declare r record; skip text; hday text; t text; b text; u text; who text; svc text; pname text; lt timestamp;
        b_status text; b_start timestamptz; b_pid bigint; b_svc text; b_client text; b_staff bigint;
        o_start timestamptz; o_pid bigint; o_slug text; o_body text; a_kind text; a_status text;
begin
  for r in select o.id, o.kind, o.source, o.source_id, o.booking_id, o.expires_at, s.endpoint, s.p256dh, s.auth,
                  coalesce(pr.push_notices, true) as wants, coalesce(pr.push_bookings, true) as wants_bookings,
                  coalesce(pr.push_followers, true) as wants_followers
             from public.push_outbox o
             join public.push_subscriptions s on s.id = o.subscription_id
             left join public.profiles pr on pr.id = o.user_id
            where o.status = 'pending' and o.next_attempt_at <= now()
            order by o.next_attempt_at, o.id
            limit greatest(coalesce(p_limit, 100), 1)
            for update of o skip locked loop
    b_status := null; b_start := null; b_pid := null; b_svc := null; b_client := null; b_staff := null;
    o_start := null; o_pid := null; o_slug := null; o_body := null; a_kind := null; a_status := null;
    if r.booking_id is not null then
      select bb.status, bb.starts_at, bb.provider_id, bb.service_name, bb.client_name, bb.staff_id
        into b_status, b_start, b_pid, b_svc, b_client, b_staff
        from public.bookings bb where bb.id = r.booking_id;
    end if;
    if r.kind = 'offer' then
      select so.starts_at, so.provider_id, p.slug, m.body into o_start, o_pid, o_slug, o_body
        from public.client_messages m
        join public.slot_offers so on so.id = m.ref::bigint
        join public.providers p on p.id = so.provider_id
       where m.id = r.source_id and m.kind = 'offer';
    end if;
    if r.kind = 'account' then
      select n.kind, p.status into a_kind, a_status
        from public.provider_notices n join public.providers p on p.id = n.provider_id where n.id = r.source_id;
    end if;
    skip := case when (public.push_optional(r.kind) and not r.wants) or (public.push_booking_kind(r.kind) and not r.wants_bookings)
                   or (r.kind = 'new_follower' and not r.wants_followers) then 'opt_out'
                 when r.expires_at <= now() then 'stale'
                 when r.kind in ('conf','r24','r2','new_booking','reassign') and (b_status is distinct from 'confirmed' or b_start <= now()) then 'stale'
                 -- F1 (D68 (6)): el turno ya cambió otra vez de integrante
                 when r.kind = 'reassign' and b_staff::text is distinct from
                        (select split_part(m.ref, '-', 2) from public.client_messages m where m.id = r.source_id) then 'stale'
                 when r.kind = 'client_cancel' and (b_start is null or b_start <= now()) then 'stale'
                 -- 10/11 (20261110120000_avisos_seguidores.sql): dejó de seguir al profesional → lo que quedaba en la cola de ese profesional ya no le llega
                 when r.kind in ('offer','news') and not exists (
                        select 1 from public.client_messages m join public.follows f on f.provider_id = m.provider_id and f.user_id = m.user_id
                         where m.id = r.source_id) then 'unfollowed'
                 when r.kind = 'offer' and (o_start is null or o_start <= now()) then 'stale'
                 -- 10/11 · feriados (D39): el de 7 días antes, si ya eligió; el de los turnos, si ya lo abrió; los dos, si el
                 -- admin sacó el feriado
                 when r.kind = 'holiday' and exists (select 1 from public.provider_notices n where n.id = r.source_id and (
                        not exists (select 1 from public.holidays h where h.day::text = n.ref)
                        or (n.kind = 'holiday' and exists (select 1 from public.provider_holidays d where d.provider_id = n.provider_id and d.day::text = n.ref))
                        or (n.kind = 'holiday_bookings' and exists (select 1 from public.provider_holidays d where d.provider_id = n.provider_id and d.day::text = n.ref and d.open)))) then 'stale'
                 -- 10/11 · cuenta: el aviso de suspendida solo mientras lo esté; el de activa, solo si no la volvieron a suspender
                 when r.kind = 'account' and (a_kind is null or a_status = 'deleted' or (a_kind = 'suspended') <> (a_status = 'suspended')) then 'stale'
            end;
    if skip is not null then
      update public.push_outbox set status = 'skipped', skip_reason = skip where push_outbox.id = r.id;
      continue;
    end if;
    t := null; b := null; u := null;
    if r.source = 'message' then
      select p.name into pname from public.client_messages m join public.providers p on p.id = m.provider_id where m.id = r.source_id;
      lt := b_start at time zone public.provider_tz(b_pid);
      case r.kind
        when 'conf' then t := 'Turno confirmado'; b := pname || ' · ' || public.push_when(b_start, b_pid);
        -- F1 (D68 (6)): otro integrante lo atiende (el texto lo arma booking_reassign)
        when 'reassign' then t := 'Cambió quién te atiende'; select m.body into b from public.client_messages m where m.id = r.source_id;
        when 'r24'  then t := 'Mañana tenés turno'; b := pname || ' a las ' || to_char(lt, 'HH24:MI');
        when 'r2'   then t := 'Hoy a las ' || to_char(lt, 'HH24:MI') || ' tenés turno'; b := pname || coalesce(' · ' || nullif(b_svc, ''), '');
        when 'rev'  then t := '¿Qué tal tu turno?'; b := 'Contale a ' || pname || ' cómo te fue';
        when 'bday' then t := '¡Feliz cumpleaños!'; b := 'De parte de ' || pname;
        when 'offer' then t := 'Turno libre en ' || pname; b := o_body;
        when 'news' then t := 'Novedad de ' || pname; select m.body into b from public.client_messages m where m.id = r.source_id;
        -- 12/11: el mensaje que el profesional le escribe (Clientes → Mensajes), con su texto
        when 'msg' then t := 'Mensaje de ' || pname; select m.body into b from public.client_messages m where m.id = r.source_id;
        else t := case when b_status = 'expired' then 'No pudimos confirmar tu turno' else 'Se canceló tu turno' end;
             b := pname || '. Abrí TuTiempo para ver el detalle.';
      end case;
      u := case when r.kind = 'news' then '/' || (select p.slug from public.client_messages m join public.providers p on p.id = m.provider_id where m.id = r.source_id)
                when r.kind = 'offer' then '/' || o_slug || '?dia=' || to_char(o_start at time zone public.provider_tz(o_pid), 'YYYY-MM-DD')
                when r.booking_id is not null and r.kind in ('conf','r24','r2','cancel','rev','reassign') then '/turno/' || r.booking_id
                else '/mis-turnos' end;
    elsif r.source = 'booking' then
      -- del cliente, solo el nombre de pila (sin apellido ni teléfono)
      who := left(coalesce(nullif(split_part(trim(b_client), ' ', 1), ''), 'Un cliente'), 30);
      svc := coalesce(nullif(b_svc, ''), 'Turno');
      t := case r.kind when 'new_booking' then 'Nueva reserva' else 'Se canceló una reserva' end;
      b := who || ' · ' || svc || ' · ' || public.push_when(b_start, b_pid);
      u := '/panel/agenda?dia=' || to_char(b_start at time zone public.provider_tz(b_pid), 'YYYY-MM-DD');
    else
      -- C06 (V8): un seguidor nuevo, con su nombre de pila (lo guarda el aviso; nada más). 4/11: a la pestaña Seguidores
      if r.kind = 'test' then
        -- 12/11: «Mandarme una de prueba» (Mi perfil → Notificaciones)
        t := 'Prueba de TuTiempo'; b := 'Si ves esto, las notificaciones funcionan en este dispositivo.'; u := '/';
      elsif r.kind = 'account' then
        -- 10/11 · cuenta suspendida (D43): llega siempre (aviso del servicio), a la Agenda, donde está el aviso fijo
        t := case a_kind when 'suspended' then 'Tu cuenta está suspendida' else 'Tu cuenta está activa de nuevo' end;
        b := case a_kind when 'suspended' then 'No aparecés en TuTiempo ni recibís reservas nuevas. Abrí tu panel para ver cómo resolverlo.'
                         else 'Ya aparecés en TuTiempo y podés recibir reservas nuevas.' end;
        u := '/panel/agenda';
      elsif r.kind = 'holiday' then
        -- 10/11 · feriados (D39): «El lunes 24/11 es feriado y tu agenda está cerrada. ¿Vas a trabajar?», a Horarios
        -- (Próximos feriados); «Tenés N turnos el …, que es feriado…», a la Agenda de ese día
        select n.body, case when n.kind = 'holiday_bookings' then n.ref end into b, hday from public.provider_notices n where n.id = r.source_id;
        if hday is not null then
          t := 'Turnos en un feriado'; u := '/panel/agenda?dia=' || hday;
        else
          t := 'Feriado: tu agenda está cerrada'; u := '/panel/horarios';
        end if;
      elsif r.kind = 'new_follower' then
        select n.body into b from public.provider_notices n where n.id = r.source_id;
        t := 'Nuevo seguidor'; b := left(coalesce(b, 'Alguien empezó a seguirte'), 120); u := '/panel/clientes?ver=seguidores';
      -- C41/C42 (V6): el aviso de TuTiempo para conectar Mercado Pago por primera vez ("Avisarle" en el admin)
      elsif r.kind = 'mp_reconnect' and (select n.kind from public.provider_notices n where n.id = r.source_id) = 'mp_connect' then
        t := 'Conectá Mercado Pago'; b := 'Sin Mercado Pago no podés cobrar señas ni recibir reservas online. Conectalo desde tu perfil.';
        u := '/panel/perfil';
      -- Etapa 1 · R-T2: no se pudo renovar la conexión (todavía cobra, vence pronto); si ya se arregló, no se manda
      elsif r.kind = 'mp_reconnect' and (select n.ref from public.provider_notices n where n.id = r.source_id) like 'renovar-%' then
        if public.mp_connection_ok((select n.provider_id from public.provider_notices n where n.id = r.source_id)) then
          t := null;
        else
          t := 'Revisá tu conexión con Mercado Pago'; b := 'No pudimos renovarla. Volvé a conectarla desde tu perfil para no dejar de cobrar señas.';
          u := '/panel/perfil';
        end if;
      -- Etapa 1 · R-S1: se conectó otra cuenta de Mercado Pago (mp_linked, push del tipo cobros)
      elsif r.kind = 'cobros' and (select n.kind from public.provider_notices n where n.id = r.source_id) = 'mp_linked' then
        t := 'Cambió tu cuenta de Mercado Pago'; b := 'Desde ahora las señas se cobran en la cuenta nueva. Si no fuiste vos, avisanos.';
        u := '/panel/perfil';
      elsif r.kind = 'mp_reconnect' and public.mp_connection_ok((select n.provider_id from public.provider_notices n where n.id = r.source_id)) then
        -- ya volvió a conectar: el aviso de «Volvé a conectar» no se manda
        t := null;
      else
        t := case r.kind when 'mp_reconnect' then 'Volvé a conectar Mercado Pago' else 'Novedad en tus cobros' end;
        b := case r.kind when 'mp_reconnect' then 'Hoy no podés cobrar señas. Conectalo desde tu perfil.' else 'Abrí tu panel para ver el detalle.' end;
        u := case r.kind when 'mp_reconnect' then '/panel/perfil' else '/panel/agenda' end;
      end if;
    end if;
    if t is null or b is null then
      update public.push_outbox set status = 'skipped', skip_reason = 'stale' where push_outbox.id = r.id;
      continue;
    end if;
    update public.push_outbox set next_attempt_at = now() + interval '2 minutes' where push_outbox.id = r.id;
    id := r.id; endpoint := r.endpoint; p256dh := r.p256dh; auth := r.auth; title := left(t, 80); body := left(b, 160); url := u;
    -- los avisos de un mismo turno se reemplazan entre sí en la pantalla (el recordatorio pisa a la confirmación)
    tag := case when r.booking_id is not null then 'turno-' || r.booking_id else r.kind || '-' || r.source_id end;
    -- cuánto la guarda el servicio de push si el dispositivo está apagado: hasta que vence, y nunca después del turno
    ttl := greatest(60, least(2419200, extract(epoch from (least(r.expires_at, case when r.kind in ('conf','r24','r2','new_booking','reassign') then b_start end) - now()))::int));
    urgency := case when r.kind in ('conf','reassign','cancel','r2','new_booking','client_cancel','mp_reconnect','account') then 'high' else 'normal' end;
    return next;
  end loop;
end $$;

-- ---------- Reasignar ----------
create or replace function public.booking_reassign(p_booking bigint, p_staff bigint) returns jsonb
language plpgsql security definer set search_path = public as $$
declare pid bigint := public.my_provider(); b record; s record; tz text; ls timestamp; le timestamp; nm text; body text; pname text;
        dias text[] := array['domingo','lunes','martes','miércoles','jueves','viernes','sábado'];
begin
  if pid is null then raise exception 'not_provider'; end if;
  select * into b from public.bookings where id = p_booking and provider_id = pid for update;
  if b.id is null or b.source not in ('app','manual') then raise exception 'not_found'; end if;
  if b.status <> 'confirmed' or b.starts_at <= now() then raise exception 'not_reassignable'; end if;
  -- el integrante de destino, trabado como en bookings_staff_guard (no se da de baja en el medio)
  select * into s from public.provider_staff where id = p_staff and provider_id = pid for share;
  if s.id is null then raise exception 'bad_staff'; end if;
  if s.id = b.staff_id then raise exception 'same_staff'; end if;
  if not s.active then raise exception 'staff_unavailable'; end if;
  if b.service_id is not null and not exists (select 1 from public.service_staff where service_id = b.service_id and staff_id = s.id) then
    raise exception 'staff_no_service';
  end if;
  -- dentro de una franja suya ese día (D68 (5)); los bloqueos y sus turnos los frena la restricción
  tz := public.provider_tz(pid); ls := b.starts_at at time zone tz; le := b.ends_at at time zone tz;
  if le::date <> ls::date or not exists (
       select 1 from public.staff_hours_of(s.id, extract(dow from ls)::int) h where ls::time >= h.opens and le::time <= h.closes) then
    raise exception 'outside_hours';
  end if;
  begin
    update public.bookings set staff_id = s.id where id = b.id;
  exception when exclusion_violation then raise exception 'slot_taken';
  end;
  insert into public.booking_staff_log (booking_id, from_staff, to_staff, by_user) values (b.id, b.staff_id, s.id, auth.uid());
  -- aviso al cliente de la app (D68 (6)); con su nombre de pila (D68 (15))
  if b.source = 'app' and b.client_id is not null then
    nm := coalesce(nullif(split_part(btrim(s.name), ' ', 1), ''), s.name);
    select name into pname from public.providers where id = pid;
    body := 'Tu turno del ' || dias[extract(dow from ls)::int + 1] || ' ' || extract(day from ls)::int || '/' || extract(month from ls)::int ||
            ' a las ' || to_char(ls, 'HH24:MI') || ' en ' || pname || ' ahora es con ' || nm || '. El horario no cambia.';
    insert into public.client_messages (provider_id, user_id, body, kind, ref)
    values (pid, b.client_id, left(body, 600), 'reassign',
            b.id || '-' || s.id || '-' || floor(extract(epoch from clock_timestamp()) * 1000)::bigint)
    on conflict do nothing;
  end if;
  return jsonb_build_object('id', b.id, 'staff_id', s.id, 'notified', b.source = 'app' and b.client_id is not null);
end $$;

-- ---------- Permisos ----------
revoke all on function public.booking_reassign(bigint, bigint) from public, anon;
grant execute on function public.booking_reassign(bigint, bigint) to authenticated;
revoke all on function public.message_booking_id(text, text) from public, anon, authenticated;
revoke execute on function public.emails_due(int), public.push_due(int) from public, anon, authenticated;
grant execute on function public.emails_due(int), public.push_due(int) to service_role;

