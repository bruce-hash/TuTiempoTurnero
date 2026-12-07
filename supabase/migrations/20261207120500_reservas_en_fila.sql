-- Reservas en fila por negocio (falla del CI en el PR de R0 a main, 7/12).
-- Con muchas reservas a la vez del mismo horario, cada inserción entra al índice de la restricción de no superposición
-- y espera a las otras que todavía no confirmaron; dos que se esperan entre sí son un «deadlock» para Postgres, que corta
-- a una con ese error. Nunca quedaban dos turnos en el mismo horario, pero el cliente recibía «deadlock detected» en vez
-- de «Ese horario se acaba de ocupar» (slot_taken).
-- Arreglo: antes de insertar un turno, la transacción toma un candado del negocio (pg_advisory_xact_lock, se suelta al
-- terminar). Las inserciones del mismo negocio van de a una: la que espera, al entrar, ve el turno de la anterior ya
-- confirmado o vuelto atrás y recibe slot_taken (o pasa). Entre negocios distintos no se esperan.
-- Va en un trigger para valer igual en toda función que inserta turnos (reserva, agenda a mano, bloqueos, vacaciones)
-- sin copiar ninguna. Las actualizaciones (pago tardío, reasignar) no lo toman: siguen como estaban.

create or replace function public.bookings_insert_queue() returns trigger
language plpgsql set search_path = public as $$
begin
  perform pg_advisory_xact_lock(hashtext('tt-book'), new.provider_id::int);
  return new;
end $$;

drop trigger if exists bookings_insert_queue on public.bookings;
create trigger bookings_insert_queue before insert on public.bookings
  for each row execute function public.bookings_insert_queue();

revoke all on function public.bookings_insert_queue() from public, anon, authenticated;
