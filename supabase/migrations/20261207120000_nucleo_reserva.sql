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
