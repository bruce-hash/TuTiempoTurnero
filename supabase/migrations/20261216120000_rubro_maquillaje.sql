-- =====================================================================
-- TuTiempo · Rubro «Maquillaje» (16/12, pedido del cliente): un rubro más, id 'k', slug 'maquillaje', al final de la lista.
-- No toca los rubros que ya están (si 'k' ya existe, no lo cambia). Va antes que el frontend nuevo: la app ofrece el rubro
-- en el alta y en el perfil, y provider_categories lo referencia (sin la fila, elegirlo daría error).
-- Idempotente; no borra datos.
-- =====================================================================
insert into public.categories (id, slug, name, sort) values ('k', 'maquillaje', 'Maquillaje', 7)
on conflict (id) do nothing;
