-- =====================================================================
-- TuTiempo · D67 (S18): el tope del registro de avisos de Mercado Pago no lo llenan los avisos falsos.
-- - El tope de 500 registros por hora de mp_webhook_events cuenta solo los rechazos de antes de procesar
--   (bad_signature, stale_signature, no_signature, bad_request): cualquiera puede mandarlos.
-- - Esos rechazos se guardan sin número de pago (el número viene de un pedido sin firma válida, no prueba nada), así la
--   deduplicación de 24 h los junta en una fila por motivo y prestador, con hits.
-- - Los registros de pagos reales (recovered, unknown_provider, wrong_collector y los demás) nunca quedan afuera.
-- mp_webhook_event como en 20261111000000_mp_firma.sql más eso. Idempotente; no borra datos.
-- =====================================================================
create or replace function public.mp_webhook_event(p_payment_id text, p_provider bigint, p_account bigint, p_reason text,
                                                   p_detail text default null, p_diag jsonb default null) returns void
language plpgsql security definer set search_path = public as $$
declare early boolean := p_reason in ('bad_signature','stale_signature','no_signature','bad_request');
        pay text := case when p_reason in ('bad_signature','stale_signature','no_signature','bad_request') then null
                         else nullif(left(regexp_replace(coalesce(p_payment_id, ''), '[^A-Za-z0-9_-]', '', 'g'), 40), '') end;
        prov bigint := (select id from public.providers where id = p_provider);
        acc bigint := (select id from public.mp_accounts where id = p_account);
        det text := nullif(left(btrim(regexp_replace(coalesce(p_detail, ''), '[[:cntrl:]<>]', ' ', 'g')), 160), '');
        dg jsonb := case when jsonb_typeof(p_diag) = 'object' then p_diag end;
        hit bigint;
begin
  -- un diagnóstico demasiado largo no se guarda entero: queda la marca
  if dg is not null and octet_length(dg::text) > 2000 then dg := jsonb_build_object('truncated', true); end if;
  -- D67: el tope cuenta solo los rechazos de antes de procesar
  if early and (select count(*) from public.mp_webhook_events
                 where last_at > now() - interval '1 hour'
                   and reason in ('bad_signature','stale_signature','no_signature','bad_request')) >= 500 then
    return;
  end if;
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
revoke execute on function public.mp_webhook_event(text, bigint, bigint, text, text, jsonb) from public, anon, authenticated;
grant execute on function public.mp_webhook_event(text, bigint, bigint, text, text, jsonb) to service_role;
