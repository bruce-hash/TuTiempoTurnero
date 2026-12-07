-- =====================================================================
-- TuTiempo · D66 (S15): al eliminar la cuenta, sus reseñas quedan firmadas como «Cliente» (sin su nombre).
-- delete_my_account como en 20261001000004_functions.sql más el cambio de author. Idempotente; no borra datos (la reseña
-- queda: estrellas, texto y respuesta del profesional).
-- =====================================================================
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
  -- D66: la reseña queda, sin el nombre de quien la escribió
  update public.reviews set author = 'Cliente' where client_id = uid;
  delete from auth.users where id = uid;   -- en cascada: perfil, billetera, seguidos, lista de espera
  return jsonb_build_object('status','deleted','cancelled', n);
end $$;
revoke execute on function public.delete_my_account() from public, anon;
grant execute on function public.delete_my_account() to authenticated;
