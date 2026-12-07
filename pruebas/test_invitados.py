"""F3 etapa 1 (D51, D71): reservas sin cuenta (invitados), apagadas por defecto.
Interruptores, la reserva del invitado (guest_book) con sus datos, la seña obligatoria, los topes y la idempotencia; el
enlace (ver, cancelar, pagar, borrar los datos); los avisos por email solo de una reserva pagada; la ficha en Clientes;
la limpieza; y los permisos (nada de las tablas nuevas se lee desde la app).
Base limpia aparte: emulación de Supabase + TODO_EN_UNO.sql."""
import base64, hashlib, json, sys, uuid, datetime as dt
from zoneinfo import ZoneInfo
import psycopg

DSN = sys.argv[1] if len(sys.argv) > 1 else "host=/tmp port=54329 dbname=tt_inv user=postgres"
TZ = ZoneInfo("America/Argentina/Buenos_Aires")
conn = psycopg.connect(DSN, autocommit=True)
F = 0


def ok(name, cond, extra=""):
    global F
    if not cond: F += 1
    print(("OK   " if cond else "FAIL ") + name + ("" if cond or not extra else "  → " + str(extra)))


def q(sql, args=None, uid=None, role=None):
    with conn.cursor() as c:
        try:
            c.execute("begin")
            if role or uid:
                r = role or "authenticated"
                claims = {"role": r, **({"sub": str(uid)} if uid else {})}
                c.execute("select set_config('request.jwt.claims', %s, true)", (json.dumps(claims),))
                c.execute(f"set local role {r}")
            c.execute(sql, args)
            rows = c.fetchall() if c.description else []
            c.execute("commit")
            return rows
        except Exception as e:
            c.execute("rollback")
            return e


def one(sql, args=None, **kw):
    r = q(sql, args, **kw)
    if isinstance(r, Exception): raise r
    return r[0][0] if r else None


def err(x, txt=None):
    return isinstance(x, Exception) and (txt is None or txt in str(x))


def at(days, hh, mm=0):
    return dt.datetime.combine(dt.datetime.now(TZ).date() + dt.timedelta(days=days), dt.time(hh, mm), TZ)


def mkuser(email, name):
    u = uuid.uuid4()
    q("insert into auth.users (id, email, raw_user_meta_data) values (%s, %s, %s)", (u, email, json.dumps({"full_name": name})))
    return u


def enc(text):
    return "v1:" + base64.b64encode(b"iv-de-prueba").decode() + ":" + base64.b64encode(text.encode()).decode()


def negocio(owner, name, dni, phone):
    pid = one("select register_provider(%s, 'Calle 1', array['b'], %s, %s)", (name, phone, dni), uid=owner)
    q("update providers set status = 'active' where id = %s", (pid,))
    q("update provider_settings set online = true, notice_min = 0, step_min = 30, ahead_days = 60 where provider_id = %s", (pid,))
    q("delete from provider_hours where provider_id = %s", (pid,))
    q("insert into provider_hours select %s, g, 1, '08:00', '21:00' from generate_series(0, 6) g", (pid,))
    acc = one("select mp_connect(%s, %s, %s, %s, 15552000)", (pid, f"mp-{pid}", enc("tok"), enc("ref")), role="service_role")
    return pid, acc


GB = ("select guest_book(%s::uuid, %s, %s, %s, null, null, %s, %s, %s, %s, %s)")


def gbook(sv, start, first="Ana", last="Pérez", phone="2284 555-111", email="ana@inv.ar", pay="mp", staff=None, req=None, role="service_role"):
    return q(GB, (str(req or uuid.uuid4()), sv, start, pay, first, last, phone, email, staff), role=role)


def got(r):
    if isinstance(r, Exception): raise r
    return r[0][0]


def h(tok):
    return hashlib.sha256(tok.encode()).hexdigest()


def pay(ids, pid, acc, ref):
    due = one("select sum(deposit + client_fee + mp_fee) from bookings where id = any(%s)", (ids,))
    return one("select confirm_payment(%s::bigint[], %s, %s, p_provider => %s, p_account => %s, p_fee_mp => 0)",
               (ids, ref, due, pid, acc), role="service_role")


own = mkuser("duena@inv.ar", "Dueña")
pid, acc = negocio(own, "Barbería Invitada", "30111222", "2284111111")
q("update app_settings set deposit_commission_pct = 0")
sv = one("insert into services (provider_id, category_id, name, duration_min, price) values (%s, 'b', 'Corte', 30, 10000) returning id", (pid,), uid=own)
free = one("insert into services (provider_id, category_id, name, duration_min, price) values (%s, 'b', 'Consulta', 30, 0) returning id", (pid,), uid=own)

# ---------- interruptores ----------
ok("sale apagado: guests_on = false", one("select guests_on from app_settings") is False and one("select guests_enabled()", role="anon") is False)
ok("apagado, guest_book responde guests_off", err(gbook(sv, at(3, 10)), "guests_off"))
adm = mkuser("admin@inv.ar", "Admin"); q("insert into app_admins (user_id) values (%s)", (adm,))
ok("solo el admin lo prende", err(q("select admin_set_guests(true)", uid=own), "forbidden") and one("select admin_set_guests(true)", uid=adm) is True)
ok("el interruptor de cada negocio sale prendido", one("select guests_ok from provider_settings where provider_id = %s", (pid,)) is True)
q("update provider_settings set guests_ok = false where provider_id = %s", (pid,), uid=own)
ok("con el del negocio apagado (lo cambia la dueña), guests_off", err(gbook(sv, at(3, 10)), "guests_off"))
q("update provider_settings set guests_ok = true where provider_id = %s", (pid,), uid=own)

# ---------- permisos ----------
ok("ni anon ni authenticated pueden llamar a guest_book (solo la Edge Function)",
   err(gbook(sv, at(3, 10), role="anon")) and err(gbook(sv, at(3, 10), role="authenticated")))
ok("nadie de la app lee booking_guests ni guest_links",
   err(q("select * from booking_guests", role="anon")) and err(q("select * from guest_links", uid=own)) and err(q("select * from booking_guests", uid=own)))
ok("las funciones internas no tienen grant", all(err(q(s, role="anon")) for s in [
   "select guest_link_issue(1)", "select guest_release(1)", "select guest_hold_ids('x')", "select guests_purge()",
   "select link_guest_client(1)", "select guest_anonymize(1)", "select guest_email_link(1, 'x')"]))
ok("book_slot_core sigue sin grant (ni para el invitado)", err(q("select book_slot_core(null, 1, 'x', '1', true, %s, %s, 0, 0, 'mp', null, null, null)", (sv, at(3, 10)), role="anon")))

# ---------- datos y seña ----------
ok("nombre vacío: bad_guest_name", err(gbook(sv, at(3, 10), first="  "), "bad_guest_name"))
ok("nombre de más de 40: bad_guest_name", err(gbook(sv, at(3, 10), first="A" * 41), "bad_guest_name"))
ok("celular corto: bad_guest_phone", err(gbook(sv, at(3, 10), phone="1234"), "bad_guest_phone"))
ok("email sin formato: bad_guest_email", err(gbook(sv, at(3, 10), email="ana@inv"), "bad_guest_email"))
ok("con sellos: bad_pay", err(gbook(sv, at(3, 10), pay="reward"), "bad_pay"))
ok("un servicio de precio 0 no se reserva sin cuenta (y no queda nada)",
   err(gbook(free, at(3, 10)), "guest_needs_deposit") and one("select count(*) from booking_guests") == 0)

req = uuid.uuid4()
r = got(gbook(sv, at(3, 10), req=req))
bid = r["booking_ids"][0]; tok = r["guest_token"]
b = q("select client_id, guest_id, client_name, client_phone, status, source, staff_id is not null, deposit > 0 from bookings where id = %s", (bid,))[0]
ok("reserva: un hold de la app sin cuenta, con el invitado, su nombre y su celular (solo dígitos)",
   b[0] is None and b[1] is not None and b[2] == "Ana Pérez" and b[3] == "2284555111" and b[4] == "hold" and b[5] == "app" and b[6] and b[7], b)
gid = b[1]
ok("devuelve un enlace de 64 hex (en la base, solo su hash)",
   len(tok) == 64 and one("select count(*) from guest_links where guest_id = %s and token_hash = %s and via = 'browser'", (gid, h(tok))) == 1
   and one("select count(*) from guest_links where token_hash = %s", (tok,)) == 0)
ok("email_key: minúsculas (para contar), el email se guarda tal cual",
   q("select email, email_key from booking_guests where id = %s", (gid,))[0] == ("ana@inv.ar", "ana@inv.ar"))
ok("el enlace vive hasta el fin del turno + 30 días",
   abs((one("select expires_at from guest_links where guest_id = %s", (gid,)) - (at(3, 10) + dt.timedelta(minutes=30, days=30))).total_seconds()) < 2)
ok("guest_email_key: sin +etiqueta y, en Gmail, sin puntos",
   one("select guest_email_key(' Ana.Perez+turnos@GMail.com ')") == "anaperez@gmail.com" and one("select guest_email_key('a.b+x@inv.ar')") == "a.b@inv.ar")

# ---------- idempotencia ----------
r2 = got(gbook(sv, at(3, 10), req=req))
ok("el mismo intento otra vez: los mismos turnos, otro enlace, sin otro invitado",
   r2["booking_ids"] == [bid] and r2.get("repeat") and r2["guest_token"] != tok and one("select count(*) from booking_guests") == 1)
ok("el mismo intento con otros datos: bad_request", err(gbook(sv, at(3, 10), req=req, email="otra@inv.ar"), "bad_request"))

# ---------- con el enlace ----------
res = one("select guest_reservation(%s)", (tok,), role="anon")
ok("guest_reservation (anon) con el enlace: negocio, turno, estado, monto y el email enmascarado",
   res and res["provider"]["name"] == "Barbería Invitada" and res["bookings"][0]["id"] == bid and res["bookings"][0]["status"] == "hold"
   and res["bookings"][0]["can_pay"] and res["email"] == "a•••@inv.ar" and res["first_name"] == "Ana" and res["provider"]["phone"] is None, res)
ok("un token inválido, inventado o en mayúsculas da null (sin decir por qué)",
   one("select guest_reservation('x')", role="anon") is None and one("select guest_reservation(%s)", ("0" * 64,), role="anon") is None
   and one("select guest_reservation(%s)", (tok.upper(),), role="anon") is None)
ok("guest_hold_ids da los turnos que esperan el pago", one("select guest_hold_ids(%s)", (tok,), role="service_role") == [bid])
one("select checkout_open(%s::bigint[], %s)", ([bid], acc))
ok("…y nada si se acaba de abrir un cobro (15 s)", one("select guest_hold_ids(%s)", (tok,), role="service_role") is None)

# ---------- pago y avisos ----------
cli_before = one("select count(*) from provider_clients where provider_id = %s", (pid,))
res = pay([bid], pid, acc, "P-INV-1")
ok("el pago confirma el turno del invitado", one("select status from bookings where id = %s", (bid,)) == "confirmed", res)
m = q("select user_id, guest_id, kind from client_messages where guest_id = %s", (gid,))
ok("aviso conf con guest_id (sin usuario)", m == [(None, gid, "conf")], m)
ok("…que va a la cola de emails del invitado, y no a push",
   one("select count(*) from email_outbox where guest_id = %s and kind = 'conf' and user_id is null", (gid,)) == 1
   and one("select count(*) from push_outbox where booking_id = %s and kind = 'conf'", (bid,)) == 0)
ok("la ficha del invitado en Clientes, con su celular", one("select count(*) from provider_clients where provider_id = %s", (pid,)) == cli_before + 1
   and q("select c.name, c.phone, c.user_id from booking_guests g join provider_clients c on c.id = g.provider_client_id where g.id = %s", (gid,)) == [("Ana Pérez", "2284555111", None)])
ok("con el turno pagado, el invitado ve el teléfono del negocio", one("select guest_reservation(%s)", (tok,), role="anon")["provider"]["phone"] == "2284111111")
due = q("select id, to_email, subject, guest, optional from emails_due(50)", role="service_role")
mine = [d for d in due if d[3]]
ok("emails_due: el del invitado va a su email (sin confirmar: su reserva está pagada), marcado guest y no opcional",
   len(mine) == 1 and mine[0][1] == "ana@inv.ar" and "quedó confirmado" in mine[0][2] and mine[0][4] is False, due)
out_id = mine[0][0]
etok = "e" * 64
ok("guest_email_link registra el hash del enlace del email (una vez por fila)",
   one("select guest_email_link(%s, %s)", (out_id, h(etok)), role="service_role") is True
   and one("select guest_email_link(%s, %s)", (out_id, h(etok)), role="service_role") is True
   and one("select count(*) from guest_links where outbox_id = %s", (out_id,)) == 1)
ok("…otra llave para la misma fila no suma otro enlace", one("select guest_email_link(%s, %s)", (out_id, h("f" * 64)), role="service_role") is False)
ok("…y solo para filas de invitados", err(q("select guest_email_link(1, %s)", (h(etok),), role="service_role"), "not_found") or one("select guest_id from email_outbox where id = 1") is None)
ok("abrir el enlace del email comprueba el email (una sola vez)",
   one("select guest_reservation(%s)", (etok,), role="anon")["bookings"][0]["status"] == "confirmed"
   and one("select email_verified_at is not null from booking_guests where id = %s", (gid,)))

# recordatorio de 24 h
q("update bookings set created_at = now() - interval '5 days', starts_at = now() + interval '20 hours', ends_at = now() + interval '20 hours 30 minutes' where id = %s", (bid,))
one("select send_scheduled_notices()")
one("select send_scheduled_notices()")
ok("r24 al invitado, una sola vez", one("select count(*) from client_messages where guest_id = %s and kind = 'r24'", (gid,)) == 1)

# cancelar desde el enlace
ok("guest_cancel con otro turno: not_found", err(q("select guest_cancel(%s, %s)", (tok, bid + 999), role="anon"), "not_found"))
ok("guest_cancel con un token inválido: not_found", err(q("select guest_cancel(%s, %s)", ("0" * 64, bid), role="anon"), "not_found"))
ok("guest_forget con un turno por delante: has_bookings", err(q("select guest_forget(%s)", (tok,), role="anon"), "has_bookings"))
cres = one("select guest_cancel(%s, %s)", (tok, bid), role="anon")
ok("guest_cancel: el turno pagado queda cancelado por el cliente, sin devolución (D07)",
   cres["status"] == "cancelled" and one("select status from bookings where id = %s", (bid,)) == "cancelled_client"
   and one("select count(*) from refunds where booking_id = %s", (bid,)) == 0, cres)
ok("…con la constancia por email (D71)",
   one("select count(*) from client_messages where guest_id = %s and kind = 'cancel' and body like 'Cancelaste tu turno%%'", (gid,)) == 1
   and one("select count(*) from email_outbox where guest_id = %s and kind = 'cancel'", (gid,)) == 1)
ok("…y la dueña recibe el aviso de cancelación", one("select count(*) from provider_notices where provider_id = %s and kind = 'client_cancel'", (pid,)) == 1)

# borrar los datos
fr = one("select guest_forget(%s)", (tok,), role="anon")
gg = q("select first_name, last_name, phone, email, anonymized_at is not null from booking_guests where id = %s", (gid,))[0]
ok("guest_forget: sin datos de contacto, «Cliente eliminado» en la agenda, el enlace ya no anda",
   fr["status"] == "forgotten" and gg == (None, None, None, None, True)
   and q("select client_name, client_phone from bookings where id = %s", (bid,)) == [("Cliente eliminado", None)]
   and one("select guest_reservation(%s)", (tok,), role="anon") is None and one("select guest_reservation(%s)", (etok,), role="anon") is None)
ok("los emails que quedaban en la cola no salen", all(d[0] != out_id for d in q("select id from emails_due(50)", role="service_role")))

# ---------- topes (D51, D71) ----------
q("delete from email_outbox")
expire = lambda: q("update bookings set status = 'expired' where provider_id = %s and status = 'hold'", (pid,))
got(gbook(sv, at(4, 9), email="Juan.Perez@gmail.com", phone="1100000001"))
got(gbook(sv, at(4, 10), email="juanperez+x@gmail.com", phone="1100000002"))
ok("por email: 2 esperando pago; el tercero (otro alias de Gmail), guest_limit",
   err(gbook(sv, at(4, 11), email="j.u.a.n.perez@googlemail.com", phone="1100000003"), "guest_limit"))
expire()
got(gbook(sv, at(4, 12), email="c1@inv.ar", phone="1100000009"))
got(gbook(sv, at(4, 13), email="c2@inv.ar", phone="11-0000-0009"))
ok("por celular: 2 esperando pago (con otro formato); el tercero, guest_limit",
   err(gbook(sv, at(4, 14), email="c3@inv.ar", phone="(11) 0000 0009"), "guest_limit"))
q("update bookings set status = 'expired' where provider_id = %s and status = 'hold'", (pid,))
for i in range(3):
    got(gbook(sv, at(5, 9 + i), email=f"n{i}@inv.ar", phone=f"22000000{i}0"))
ok("por negocio: titular sola, el cuarto a la vez da guest_limit", err(gbook(sv, at(5, 13), email="n9@inv.ar", phone="2200000099"), "guest_limit"))
for n in ("Pablo", "Juan", "Lu"):
    one("select staff_save(null, %s, null, %s)", (n, [sv]), uid=own)
ok("con 3 integrantes más (4 activos): 3 + 3 = 6",
   not err(gbook(sv, at(5, 13), email="n4@inv.ar", phone="2200000040")) and not err(gbook(sv, at(5, 14), email="n5@inv.ar", phone="2200000050"))
   and not err(gbook(sv, at(5, 15), email="n6@inv.ar", phone="2200000060")) and err(gbook(sv, at(5, 16), email="n7@inv.ar", phone="2200000070"), "guest_limit"))
for i in range(4):
    one("select staff_save(null, %s, null, %s)", (f"Extra {i}", [sv]), uid=own)
q("update bookings set status = 'expired' where provider_id = %s and status = 'hold'", (pid,))
n_ok = 0
for i in range(10):
    if not err(gbook(sv, at(6, 9 + i), email=f"m{i}@inv.ar", phone=f"33000000{i}0")): n_ok += 1
ok("nunca más de 8 a la vez (8 activos ya darían 10)", n_ok == 8, n_ok)
q("update bookings set status = 'expired' where provider_id = %s and status = 'hold'", (pid,))
tries = []
for i in range(7):
    t = gbook(sv, at(7, 9 + i), email="mucho@inv.ar", phone=f"44000000{i}0")
    tries.append(t)
    if not isinstance(t, Exception): q("update bookings set status = 'expired' where id = any(%s)", (t[0][0]["booking_ids"],))
ok("por email: 6 intentos en 24 h; el séptimo, guest_limit", sum(1 for t in tries if not isinstance(t, Exception)) == 6 and err(tries[6], "guest_limit"), tries)
ok("D33: el email de una cuenta de negocio recibe el mismo error que el tope", err(gbook(sv, at(8, 10), email="DUENA@inv.ar", phone="5500000000"), "guest_limit"))

# ---------- la dueña cancela; mark_booking; el horario ya no estaba ----------
q("update bookings set status = 'expired' where provider_id = %s and status = 'hold'", (pid,))
r = got(gbook(sv, at(9, 10), first="Bea", last="Gómez", email="bea@inv.ar", phone="6600000000"))
b2 = r["booking_ids"][0]; tok2 = r["guest_token"]; gid2 = one("select guest_id from bookings where id = %s", (b2,))
pay([b2], pid, acc, "P-INV-2")
one("select cancel_by_provider(%s)", (b2,), uid=own)
body = one("select body from client_messages where guest_id = %s and kind = 'cancel'", (gid2,))
ok("la dueña cancela: al invitado, «reservá de nuevo» (no «Mis turnos») y la devolución en curso",
   body and "reservá de nuevo" in body and "Mis turnos" not in body and one("select count(*) from refunds where booking_id = %s", (b2,)) == 1, body)
r = got(gbook(sv, at(10, 10), first="Bea", last="Gómez", email="bea@inv.ar", phone="6600000000"))
b3 = r["booking_ids"][0]; gid3 = one("select guest_id from bookings where id = %s", (b3,))
pay([b3], pid, acc, "P-INV-3")
ok("misma persona (nombre y celular): la misma ficha en Clientes",
   one("select provider_client_id from booking_guests where id = %s", (gid3,)) == one("select provider_client_id from booking_guests where id = %s", (gid2,)))
q("update bookings set starts_at = now() - interval '1 hour', ends_at = now() - interval '30 minutes' where id = %s", (b3,))
one("select mark_booking(%s, 'done')", (b3,), uid=own)
ok("asistió: suma la visita en su ficha y no hay pedido de reseña",
   one("select visits from provider_clients where id = (select provider_client_id from booking_guests where id = %s)", (gid3,)) == 1
   and one("select count(*) from client_messages where guest_id = %s and kind = 'rev'", (gid3,)) == 0)
one("select undo_attendance(%s, 'confirmed')", (b3,), uid=own)
ok("deshacer asistió resta la visita en su ficha", one("select visits from provider_clients where id = (select provider_client_id from booking_guests where id = %s)", (gid3,)) == 0)
cuenta = mkuser("bea.cuenta@inv.ar", "Bea Gómez")
q("insert into profiles (id, full_name) values (%s, 'Bea Gómez') on conflict (id) do update set full_name = excluded.full_name", (cuenta,))
one("select link_client(%s, %s, 'Bea Gómez')", (pid, cuenta))
ok("una cuenta con el mismo nombre no se queda con la ficha del invitado",
   one("select user_id from provider_clients where id = (select provider_client_id from booking_guests where id = %s)", (gid3,)) is None)

# pago tardío de un hold vencido: devolución y aviso al invitado
r = got(gbook(sv, at(11, 10), first="Caro", last="Ruiz", email="caro@inv.ar", phone="7700000000"))
b4 = r["booking_ids"][0]; gid4 = one("select guest_id from bookings where id = %s", (b4,))
q("update bookings set hold_expires_at = now() - interval '1 minute' where id = %s", (b4,))
q("select expire_holds(null)")
one("insert into bookings (provider_id, source, status, starts_at, ends_at, client_name, staff_id) values (%s, 'manual', 'confirmed', %s, %s, 'Otro', %s) returning id",
    (pid, at(11, 10), at(11, 10) + dt.timedelta(minutes=30), one("select staff_id from bookings where id = %s", (b4,))), uid=own)
res = pay([b4], pid, acc, "P-INV-4")
ok("pago tardío con el horario ocupado: devolución (nunca sin turno ni devolución) y aviso al invitado",
   one("select count(*) from refunds where booking_id = %s and reason = 'slot_taken'", (b4,)) == 1
   and one("select count(*) from client_messages where guest_id = %s and kind = 'cancel'", (gid4,)) == 1, res)

# guest_release
r = got(gbook(sv, at(12, 10), first="Dani", last="Paz", email="dani@inv.ar", phone="8800000000"))
gid5 = one("select guest_id from bookings where id = %s", (r["booking_ids"][0],))
ok("guest_release suelta los horarios si no se pudo abrir el cobro",
   one("select guest_release(%s)", (gid5,), role="service_role") == 1 and one("select status from bookings where id = %s", (r["booking_ids"][0],)) == "expired")
ok("…y el enlace de una reserva sin pagar no manda emails", one("select count(*) from email_outbox where guest_id = %s", (gid5,)) == 0)

# ---------- limpieza ----------
q("update booking_guests set created_at = now() - interval '200 days' where id = %s", (gid3,))
q("update bookings set starts_at = now() - interval '190 days', ends_at = now() - interval '190 days' + interval '30 minutes' where guest_id = %s", (gid3,))
q("update guest_links set expires_at = now() - interval '40 days' where guest_id = %s", (gid2,))
res = one("select daily_cleanup()")
ok("daily_cleanup: anonimiza a los 180 días del último turno y borra los enlaces vencidos hace más de 30",
   one("select anonymized_at is not null from booking_guests where id = %s", (gid3,)) and one("select count(*) from guest_links where guest_id = %s", (gid2,)) == 0
   and res["guests"]["guests"] >= 1, res)
ok("…y no toca a los de turnos recientes", one("select anonymized_at is null from booking_guests where id = %s", (gid4,)))

# ---------- las cuentas, igual que antes ----------
cli = mkuser("cli@inv.ar", "Cliente Cuenta")
r = one("select book_slot(%s, %s)", (sv, at(13, 10)), uid=cli)
ok("una cuenta reserva como siempre (sin invitado ni celular)",
   q("select client_id, guest_id, client_phone from bookings where id = %s", (r["booking_ids"][0],)) == [(cli, None, None)])
ok("bookings_guest_app: un invitado con client_id no entra",
   err(q("update bookings set guest_id = %s where id = %s", (gid4, r["booking_ids"][0])), "bookings_guest_app"))
ok("client_messages_who: ni usuario ni invitado no entra", err(q("insert into client_messages (provider_id, body, kind, ref) values (%s, 'x', 'conf', 'x')", (pid,)), "client_messages_who"))
ok("una sola sobrecarga de cada función nueva", one("""select count(*) from pg_proc where pronamespace = 'public'::regnamespace
   and proname in ('guest_book','guest_reservation','guest_cancel','guest_forget','guest_hold_ids','guest_release','guest_email_link',
                   'guests_purge','link_guest_client','guest_anonymize','guest_link_issue','admin_set_guests','guests_enabled')""") == 13)

print("TODO OK" if F == 0 else f"{F} FALLAS")
sys.exit(1 if F else 0)
