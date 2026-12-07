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
