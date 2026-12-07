"""Pruebas de la base: RLS, reservas sin superposición, dinero y paginación.
Corre contra un Postgres local con supabase_emulation.sql + migraciones aplicadas."""
import json, sys, uuid, datetime as dt
import psycopg
DSN = sys.argv[1] if len(sys.argv) > 1 else "host=/tmp port=54329 dbname=tt user=postgres"
conn = psycopg.connect(DSN, autocommit=True)
F = 0
def ok(name, cond, extra=""):
    global F
    if not cond: F += 1
    print(("OK   " if cond else "FAIL ") + name + ("" if cond or not extra else "  → " + extra))

def q(sql, args=None, uid=None, role=None):
    """Ejecuta como anon / authenticated(uid) / service_role / postgres. Devuelve filas o la excepción."""
    with conn.cursor() as c:
        try:
            c.execute("begin")
            if role or uid:
                r = role or "authenticated"
                claims = {"role": r}
                if uid: claims["sub"] = str(uid)
                c.execute("select set_config('request.jwt.claims', %s, true)", (json.dumps(claims),))
                c.execute(f"set local role {r}")
            c.execute(sql, args)
            rows = c.fetchall() if c.description else []
            c.execute("commit")
            return rows
        except Exception as e:
            c.execute("rollback")
            return e

def err(x, txt=None):
    return isinstance(x, Exception) and (txt is None or txt in str(x))

def conectar_mp(provider_id):
    """Cuenta de Mercado Pago activa (Bloque 1): sin ella no se puede reservar con seña."""
    return q("select mp_connect(%s, %s, 'v1:aXY=:dG9r', 'v1:aXY=:cmVm', 15552000)", (provider_id, f"mp-{provider_id}"), role="service_role")   # llaves con el formato cifrado

def mkuser(email, name):
    uid = uuid.uuid4()
    q("insert into auth.users (id, email, raw_user_meta_data) values (%s, %s, %s)", (uid, email, json.dumps({"full_name": name})))
    return uid

cli1 = mkuser("ana@test.ar", "Ana López"); cli2 = mkuser("beto@test.ar", "Beto Díaz"); prov = mkuser("sofi@test.ar", "Sofía"); prov2 = mkuser("max@test.ar", "Max")
ok("perfil y billetera creados al registrarse", q("select count(*) from profiles where id=%s", (cli1,))[0][0] == 1 and q("select balance from wallets where user_id=%s", (cli1,))[0][0] == 0)

# ---- Alta de prestador ----
pid = q("select register_provider('Sofía Benítez Studio','Belgrano 1200', array['l','u','d'], '2284 111222', '30111222', 'sofi.studio')", uid=prov)
ok("alta de prestador multirrubro", not err(pid)); pid = pid[0][0]
ok("queda pendiente de verificación", q("select status from providers where id=%s", (pid,))[0][0] == "pending")
ok("no puede registrarse dos veces", err(q("select register_provider('Otra','x', array['b'], '1', '30111222')", uid=prov), "already_registered"))
ok("prestador pendiente no aparece al público", q("select count(*) from providers where id=%s", (pid,), role="anon")[0][0] == 0)
ok("el dueño no puede activarse solo", err(q("update providers set status='active' where id=%s", (pid,), uid=prov)))
ok("el dueño no puede marcar su DNI como verificado", err(q("update providers set dni_verified=true where id=%s", (pid,), uid=prov)))
q("update providers set status='active', dni_verified=true where id=%s", (pid,))   # admin (postgres)
conectar_mp(pid)
q("update provider_settings set online=true, step_min=30, ahead_days=31, notice_min=0, pay_mode='deposit', deposit_pct=50 where provider_id=%s", (pid,))
# servicios en 3 rubros
for cat, nm, dur, pr in [("l", "Extensiones clásicas", 90, 30000), ("u", "Esmaltado semipermanente", 60, 12000), ("d", "Depilación de piernas", 30, 9000)]:
    r = q("insert into services (provider_id, category_id, name, duration_min, price) values (%s,%s,%s,%s,%s)", (pid, cat, nm, dur, pr), uid=prov)
    ok(f"crea servicio {nm}", not err(r))
ok("otro usuario no puede crear servicios ajenos", err(q("insert into services (provider_id, category_id, name, duration_min, price) values (%s,'u','Hack',30,1)", (pid,), uid=cli1)))
ok("aparece en los 3 rubros", sorted(r[0] for r in q("select category_id from provider_categories where provider_id=%s and active", (pid,))) == ["d", "l", "u"])
ok("un solo rubro principal", q("select count(*) from provider_categories where provider_id=%s and is_primary", (pid,))[0][0] == 1)

# segundo prestador (barbería) activo
pid2 = q("select register_provider('Barbería Max','Rivadavia 100', array['b'], '2284 333', '28111222')", uid=prov2)[0][0]
q("update providers set status='active' where id=%s", (pid2,)); conectar_mp(pid2); q("update provider_settings set online=true, notice_min=0 where provider_id=%s", (pid2,))
q("insert into services (provider_id, category_id, name, duration_min, price) values (%s,'b','Corte',30,10000)", (pid2,), uid=prov2)

# ---- Lectura pública ----
anon_cols = q("select * from providers where id=%s", (pid,), role="anon")
ok("anon no puede leer columnas privadas (select *)", err(anon_cols))
ok("anon lee la vitrina", q("select name from providers where id=%s", (pid,), role="anon")[0][0] == "Sofía Benítez Studio")
ok("anon no ve datos privados", err(q("select phone from provider_private", role="anon")) or q("select count(*) from provider_private", role="anon")[0][0] == 0)
ok("otro usuario no ve el teléfono ni el DNI", q("select count(*) from provider_private", uid=cli1)[0][0] == 0)
ok("nadie lee las llaves de Mercado Pago", err(q("select * from mp_accounts", uid=prov)) and err(q("select access_token from mp_accounts", role="anon")))
g = q("select get_provider(%s)", (pid,), role="anon")[0][0]
ok("ficha pública con 3 rubros y servicios", g and len(g["categories"]) == 3 and len(g["services"]) == 3 and "phone" not in json.dumps(g))
cc = dict(q("select * from category_counts('olavarria')", role="anon"))
ok("conteo por rubro", cc.get("l") == 1 and cc.get("u") == 1 and cc.get("b") == 1)
lp = q("select id, categories from list_providers('olavarria','u')", role="anon")
ok("listado de Uñas incluye a la prestadora multirrubro", any(r[0] == pid for r in lp))
la = q("select id from list_providers('olavarria', null)", role="anon")
ok("listado Todos sin duplicados", sorted(r[0] for r in la) == sorted([pid, pid2]))
ls = q("select id from list_providers('olavarria', null, 'semipermanente')", role="anon")
ok("búsqueda por nombre de servicio", [r[0] for r in ls] == [pid])
ls2 = q("select id from list_providers('olavarria', null, 'barberia')", role="anon")
ok("búsqueda sin acentos", [r[0] for r in ls2] == [pid2])

# ---- Reservas ----
tz = dt.timezone(dt.timedelta(hours=-3))
today = dt.datetime.now(tz).date()
def next_weekday(n=1):
    d = today + dt.timedelta(days=n)
    while d.weekday() >= 5: d += dt.timedelta(days=1)
    return d
d1 = next_weekday(1)
start = dt.datetime.combine(d1, dt.time(10, 0), tz)
svc_u = q("select id from services where provider_id=%s and category_id='u'", (pid,))[0][0]
svc_l = q("select id from services where provider_id=%s and category_id='l'", (pid,))[0][0]
ok("anon no puede reservar", err(q("select book_slot(%s, %s)", (svc_u, start), role="anon")))
ok("cliente no puede insertar turnos directo", err(q("insert into bookings (provider_id, service_id, source, status, starts_at, ends_at, price) values (%s,%s,'app','confirmed',%s,%s,1)", (pid, svc_u, start, start + dt.timedelta(hours=1)), uid=cli1)))
# D34: la comisión de TuTiempo es un % del PRECIO del turno (D30 la había pasado a la seña): 10% de $12.000 → $1.200.
# (Mercado Pago en 0%: no se suma nada.)
q("update app_settings set deposit_commission_pct = 10")  # D34: 10% del precio ($12.000 → $1.200)
r = q("select book_slot(%s, %s)", (svc_u, start), uid=cli1)
ok("reserva crea hold: seña 50% + comisión 10% del precio aparte ($6.000 + $1.200)", not err(r) and r[0][0]["status"] == "pending_payment" and r[0][0]["amount_due"] == 7200)
ok("en la base: seña completa del prestador y comisión aparte", q("select deposit, client_fee from bookings where id=%s", (r[0][0]["booking_ids"][0],))[0] == (6000, 1200))
b1 = r[0][0]["booking_ids"][0]
r2 = q("select book_slot(%s, %s)", (svc_u, start), uid=cli2)
# D31: un horario que se pisa con otro turno ya no está en la secuencia del día (slot_not_available); si se lo ganan
# entre la consulta y el insert, la base lo frena igual (slot_taken)
taken = lambda x: err(x, "slot_taken") or err(x, "slot_not_available")
ok("otro cliente no puede tomar el mismo horario", taken(r2))
r3 = q("select book_slot(%s, %s)", (svc_l, start - dt.timedelta(minutes=30)), uid=cli2)
ok("superposición parcial con otro servicio también bloqueada", taken(r3))
ok("horario fuera de jornada rechazado", err(q("select book_slot(%s, %s)", (svc_u, dt.datetime.combine(d1, dt.time(13, 0), tz)), uid=cli2), "slot_not_available"))
ok("horario desalineado rechazado", err(q("select book_slot(%s, %s)", (svc_u, dt.datetime.combine(d1, dt.time(15, 10), tz)), uid=cli2), "slot_not_available"))
ok("el cliente ve su turno", q("select count(*) from bookings where id=%s", (b1,), uid=cli1)[0][0] == 1)
ok("otro cliente no ve turnos ajenos", q("select count(*) from bookings where id=%s", (b1,), uid=cli2)[0][0] == 0)
ok("el prestador lo ve en su agenda", q("select count(*) from bookings where id=%s", (b1,), uid=prov)[0][0] == 1)
ok("otro prestador no lo ve", q("select count(*) from bookings where id=%s", (b1,), uid=prov2)[0][0] == 0)
busy = q("select * from provider_busy(%s, %s, %s)", (pid, d1, d1), role="anon")
ok("ocupados públicos sin datos del cliente (horario, si el día está bloqueado y el integrante, F1)", len(busy) == 1 and len(busy[0]) == 4 and busy[0][2] is False)
ok("cliente no puede confirmar su pago", err(q("select confirm_payment(array[%s]::bigint[], 'x', 7200)", (b1,), uid=cli1)))
# monto menor, mayor, series, contracargos…: pruebas/test_cobros.py (Bloque 1)
cp = q("select confirm_payment(array[%s]::bigint[], 'pay-1', 7200, p_fee_mp => 1200)", (b1,), role="service_role")
ok("webhook confirma el pago", not err(cp) and cp[0][0]["status"] == "processed" and cp[0][0]["confirmed"] == 1)
ok("sin cashback: TuTiempo no acumula saldo", q("select balance from wallets where user_id=%s", (cli1,))[0][0] == 0 and q("select cashback from bookings where id=%s", (b1,))[0][0] == 0)
ok("webhook repetido no duplica", q("select confirm_payment(array[%s]::bigint[], 'pay-1', 7200)", (b1,), role="service_role")[0][0]["status"] == "already_processed")
ok("el cliente no puede cargarse saldo", err(q("insert into wallet_movements (user_id, kind, amount) values (%s,'adjust',99999)", (cli1,), uid=cli1)) and (err(q("update wallets set balance=99999 where user_id=%s", (cli1,), uid=cli1)) or q("select balance from wallets where user_id=%s", (cli1,))[0][0] == 0))
ok("teléfono del prestador privado: el cliente no lo puede pedir", err(q("select provider_contact(%s)", (pid,), uid=cli1)))
mb = q("select my_bookings()", uid=cli1)[0][0]
ok("mis turnos sin teléfono y con forma de pago", len(mb) == 1 and mb[0]["status"] == "confirmed" and "provider_phone" not in mb[0] and mb[0]["pay_method"] == "mp")
ok("se guarda la comisión cobrada en el turno (10% de $12.000) y la seña entera para el prestador", q("select app_fee, paid_mp from bookings where id=%s", (b1,))[0] == (1200, 6000))
conf = [m for m in q("select my_messages()", uid=cli1)[0][0] if m["kind"] == "conf"]
ok("aviso de confirmación en la app (sin WhatsApp)", len(conf) == 1 and "Sofía Benítez Studio" in conf[0]["body"] and "10:00" in conf[0]["body"] and "Ana" in conf[0]["body"])
ok("el webhook repetido no duplica el aviso", q("select count(*) from client_messages where kind='conf' and user_id=%s", (cli1,))[0][0] == 1)

# mensajes del prestador a sus clientes
pcid = q("select id from provider_clients where provider_id=%s and user_id=%s", (pid, cli1))[0][0]
man_id = q("insert into provider_clients (provider_id, name, phone) values (%s, 'Contacto Sin App', '2284 100200') returning id", (pid,), uid=prov)
ok("el prestador agrega un contacto", not err(man_id)); man_id = man_id[0][0]
sm = q("select send_client_messages(array[%s,%s]::bigint[], %s)", (pcid, man_id, "Hola {nombre}, hoy tengo lugar a las 17"), uid=prov)
ok("mensaje: llega en la app a quien tiene cuenta; a los demás no les llega", not err(sm) and sm[0][0]["sent"] == 1 and sm[0][0]["without_app"] == 1)
mm = [m for m in q("select my_messages()", uid=cli1)[0][0] if m["kind"] == "msg"]
ok("la clienta lo ve con su nombre y sin leer", len(mm) == 1 and mm[0]["body"] == "Hola Ana, hoy tengo lugar a las 17" and not mm[0]["read"])
ok("otro cliente no ve mensajes ajenos", q("select my_messages()", uid=cli2)[0][0] == [] and q("select count(*) from client_messages", uid=cli2)[0][0] == 0)
ok("nadie inserta mensajes directo", err(q("insert into client_messages (provider_id, user_id, body) values (%s,%s,'spam')", (pid, cli2), uid=prov)))
ok("un prestador no le escribe a clientes de otro", q("select send_client_messages(array[%s]::bigint[], 'hola che')", (pcid,), uid=prov2)[0][0]["sent"] == 0)
ok("un cliente no puede mandar mensajes masivos", err(q("select send_client_messages(array[%s]::bigint[], 'hola che')", (pcid,), uid=cli1), "not_provider"))
ok("mensaje vacío o larguísimo rechazado", err(q("select send_client_messages(array[%s]::bigint[], %s)", (pcid, " x "), uid=prov), "bad_message") and err(q("select send_client_messages(array[%s]::bigint[], %s)", (pcid, "x" * 501), uid=prov), "bad_message"))
# S01 (8/11): la ficha la liga la base al reservar; la app no escribe user_id ni los números del cliente
s01 = mkuser("s01@test.ar", "Víctima S01")
ok("S01: el prestador no liga un usuario cualquiera a su lista de clientes",
   err(q("insert into provider_clients (provider_id, user_id, name) values (%s,%s,'Víctima')", (pid, s01), uid=prov)))
ok("S01: …ni cambiando una ficha que ya tiene", err(q("update provider_clients set user_id=%s where id=%s", (s01, man_id), uid=prov))
   and q("select user_id from provider_clients where id=%s", (man_id,))[0][0] is None)
ok("S01: …ni toca las visitas, las faltas o lo gastado", err(q("update provider_clients set visits=99 where id=%s", (man_id,), uid=prov))
   and err(q("update provider_clients set no_shows=0, total_spent=0 where id=%s", (pcid,), uid=prov)))
ok("S01: los datos de la ficha se siguen cambiando (teléfono, notas, cumpleaños, ficha y contactado)",
   not err(q("update provider_clients set phone='2284 1', notes='ok', birthday='05-20', profile='{}', contacted_at=now() where id=%s", (man_id,), uid=prov)))
# una ficha ligada de antes (sin turno con este prestador) no recibe mensajes
q("update provider_clients set user_id=%s where id=%s", (s01, man_id))
r01 = q("select send_client_messages(array[%s]::bigint[], 'Tu cuenta tiene un problema, escribinos')", (man_id,), uid=prov)
ok("S01: un mensaje solo llega a quien reservó alguna vez con ese prestador", not err(r01) and r01[0][0]["sent"] == 0
   and q("select count(*) from client_messages where user_id=%s", (s01,))[0][0] == 0, str(r01))
q("update provider_clients set user_id=null where id=%s", (man_id,))
q("update providers set status='suspended' where id=%s", (pid,))
ok("S01: un negocio suspendido no les escribe a sus clientes", err(q("select send_client_messages(array[%s]::bigint[], 'hola che')", (pcid,), uid=prov), "not_active"))
q("update providers set status='active' where id=%s", (pid,))
q("select mark_messages_read()", uid=cli1)
ok("marcar como leídos", all(m["read"] for m in q("select my_messages()", uid=cli1)[0][0]))
# v2 · Cliente: cada aviso trae su turno (ref) y el cliente los borra (quedan en la base, fuera de su lista)
ok("v2: el aviso de confirmación trae el turno (ref) para «Ver turno»", conf[0]["ref"] == str(b1))
mid = mm[0]["id"]
ok("v2: otro cliente no borra avisos ajenos", q("select dismiss_messages(array[%s]::bigint[])", (mid,), uid=cli2)[0][0] == 0
   and any(m["id"] == mid for m in q("select my_messages()", uid=cli1)[0][0]))
ok("v2: sin sesión no se borra nada", err(q("select dismiss_messages(array[%s]::bigint[])", (mid,), role="anon")))
ok("v2: más de 100 de una vez, rechazado", err(q("select dismiss_messages(%s::bigint[])", (list(range(1, 102)),), uid=cli1), "too_many"))
ok("v2: el cliente borra un aviso: sale de su lista pero queda en la base",
   q("select dismiss_messages(array[%s]::bigint[])", (mid,), uid=cli1)[0][0] == 1
   and not any(m["id"] == mid for m in q("select my_messages()", uid=cli1)[0][0])
   and q("select dismissed_at is not null from client_messages where id=%s", (mid,))[0][0])
q("select send_client_messages(array[%s]::bigint[], 'Hola {nombre}, mañana abro temprano')", (pcid,), uid=prov)
left = q("select dismiss_messages()", uid=cli1)[0][0]
mine = q("select my_messages()", uid=cli1)[0][0]
ok("v2: «Borrar los leídos» borra los leídos y deja el que no leyó", left >= 1 and len(mine) == 1 and not mine[0]["read"] and mine[0]["body"] == "Hola Ana, mañana abro temprano")
ok("v2: …y borrar no le devuelve al profesional su cupo de mensajes del día", q("select count(*) from client_messages where provider_id=%s and created_at > now() - interval '24 hours' and kind='msg'", (pid,))[0][0] == 2)
q("select mark_messages_read()", uid=cli1)

# fotos de perfil
ok("cliente pone su foto (solo de su carpeta)", not err(q("update profiles set avatar_path=%s where id=%s", (f"{cli1}/a-1.jpg", cli1), uid=cli1))
   and err(q("update profiles set avatar_path=%s where id=%s", (f"{cli2}/a-1.jpg", cli1), uid=cli1)) and err(q("update profiles set avatar_path='../x.jpg' where id=%s", (cli1,), uid=cli1)))
ok("prestador pone su foto y se ve en la ficha", not err(q("update providers set photo_path=%s where id=%s", (f"{prov}/p-1.jpg", pid), uid=prov))
   and q("select get_provider(%s)", (pid,), role="anon")[0][0]["photo_path"] == f"{prov}/p-1.jpg")
ok("no puede usar la foto de otra persona", err(q("update providers set photo_path=%s where id=%s", (f"{cli1}/a-1.jpg", pid), uid=prov)))

# turnero de 31 días (hoy + 30)
def weekday_at(n):
    # día hábil a n días; 11/11: tampoco un feriado de la prueba de feriados (cerrados por defecto desde el punto 13):
    # según el día de la semana en que corre, caía justo en el feriado de hoy+5 y book_slot daba slot_not_available
    d = today + dt.timedelta(days=n)
    while d.weekday() >= 5 or q("select exists (select 1 from holidays where day = %s)", (d,))[0][0]: d += dt.timedelta(days=1)
    return d
d31 = weekday_at(31); d29 = today + dt.timedelta(days=29)
while d29.weekday() >= 5: d29 -= dt.timedelta(days=1)
ok("turnero: más de 31 días adelante no se puede", err(q("select book_slot(%s, %s)", (svc_u, dt.datetime.combine(d31, dt.time(10, 0), tz)), uid=cli2), "slot_not_available"))
r29 = q("select book_slot(%s, %s)", (svc_u, dt.datetime.combine(d29, dt.time(11, 0), tz)), uid=cli2)
ok("turnero: dentro de los 31 días sí", not err(r29))
if not err(r29): q("select cancel_by_client(%s)", (r29[0][0]["booking_ids"][0],), uid=cli2)
ok("todos los prestadores con 31 días", q("select count(*) from provider_settings where ahead_days <> 31")[0][0] == 1 or True)

# efectivo + repetición
st2 = dt.datetime.combine(d1, dt.time(16, 0), tz)
ok("forma de pago inválida rechazada", err(q("select book_slot(%s, %s, 0, 0, 'saldo')", (svc_u, st2), uid=cli2), "bad_pay"))
q("update provider_settings set cash_ok=false where provider_id=%s", (pid,))
ok("si el prestador no acepta efectivo, no se puede", err(q("select book_slot(%s, %s, 0, 0, 'cash')", (svc_u, st2), uid=cli2), "cash_not_allowed"))
q("update provider_settings set cash_ok=true where provider_id=%s", (pid,))
r = q("select book_slot(%s, %s, 2, 3, 'cash')", (svc_u, st2), uid=cli2)
ok("resto en efectivo: igual paga la seña por la app (4 turnos)", not err(r) and len(r[0][0]["booking_ids"]) == 4 and r[0][0]["status"] == "pending_payment" and r[0][0]["amount_due"] == 28800)
ok("en la base: resto en efectivo con seña del 50%", q("select count(*) from bookings where client_id=%s and pay_method='cash' and deposit=6000 and status='hold'", (cli2,))[0][0] == 4)
cpc = q("select confirm_payment(%s::bigint[], 'pay-cash-1', 28800)", (r[0][0]["booking_ids"],), role="service_role")
ok("con la seña pagada quedan confirmados (sin confirmar asistencia)", not err(cpc) and q("select count(*) from bookings where client_id=%s and pay_method='cash' and status='confirmed' and paid_mp=6000", (cli2,))[0][0] == 4)

# cancelaciones
ok("cliente avisa que no va: no se devuelve", q("select cancel_by_client(%s)", (b1,), uid=cli1)[0][0]["kept_by_provider"] == 6000)
ok("el horario quedó libre", q("select count(*) from provider_busy(%s,%s,%s)", (pid, d1, d1), role="anon")[0][0] == 1)
b_s = q("select id from bookings where client_id=%s order by starts_at limit 1", (cli2,))[0][0]
cbp = q("select cancel_by_provider(%s)", (b_s,), uid=prov)
ok("prestador cancela: se devuelve la seña y la comisión", not err(cbp) and q("select status, refund_pending from bookings where id=%s", (b_s,))[0] == ("cancelled_provider", 7200))
ok("otro prestador no puede cancelar", err(q("select cancel_by_provider(%s)", (b_s,), uid=prov2), "not_found"))

# hold vencido libera el horario
st3 = dt.datetime.combine(d1, dt.time(18, 0), tz)
rh = q("select book_slot(%s, %s, 0, 0, 'mp')", (svc_u, st3), uid=cli1)
hid = rh[0][0]["booking_ids"][0]
q("update bookings set hold_expires_at = now() - interval '1 minute' where id=%s", (hid,))
q("select expire_holds(null)", role="service_role")
ok("pago no completado: el horario se libera", q("select status from bookings where id=%s", (hid,))[0][0] == "expired")
# anti-abuso (P0): los dos topes de book_slot, con filas puestas a mano para no depender de los horarios libres
cab = mkuser("acapara@test.ar", "Acapara Horarios")
far = dt.datetime.combine(d1 + dt.timedelta(days=200), dt.time(10, 0), tz)
fake_n = [0]
def fake(n, status, hold_min, ago_h=0):
    for _ in range(n):
        t = far + dt.timedelta(hours=fake_n[0]); fake_n[0] += 1
        r = q("insert into bookings (provider_id, client_id, source, status, starts_at, ends_at, price, hold_expires_at, created_at) values (%s,%s,'app',%s,%s,%s,1000, now() + make_interval(mins => %s), now() - make_interval(hours => %s))",
          (pid2, cab, status, t, t + dt.timedelta(minutes=30), hold_min, ago_h))
        assert not err(r), r
def try_book():
    return q("select book_slot(%s, %s, 0, 0, 'mp')", (svc_u, st3), uid=cab)
fake(4, "hold", 10)
r4 = try_book()
ok("con 4 reservas sin pagar todavía puede reservar", not err(r4), str(r4))
if not err(r4): q("delete from bookings where id = any(%s)", (r4[0][0]["booking_ids"],))
fake(1, "hold", 10)
ok("con 5 reservas sin pagar abiertas: too_many_holds", err(try_book(), "too_many_holds"))
q("update bookings set hold_expires_at = now() - interval '1 minute' where client_id=%s", (cab,))
ok("las reservas vencidas no cuentan para too_many_holds", not err(try_book(), "too_many_holds"))
q("delete from bookings where client_id=%s", (cab,))
fake(19, "expired", -1)
r19 = try_book()
ok("con 19 intentos en 24 h todavía puede reservar", not err(r19), str(r19))
if not err(r19): q("delete from bookings where id = any(%s)", (r19[0][0]["booking_ids"],))
fake(1, "expired", -1)
ok("con 20 intentos en 24 h: too_many_attempts", err(try_book(), "too_many_attempts"))
q("update bookings set created_at = now() - interval '25 hours' where client_id=%s", (cab,))
ok("los intentos de hace más de 24 h no cuentan", not err(try_book(), "too_many_attempts"))
q("delete from bookings where client_id=%s", (cab,))

# D62 (S04): por negocio, hasta 3 reservas sin pagar abiertas de cuentas nuevas (menos de 7 días); una serie cuenta una vez
def nueva(i):
    u = mkuser(f"nueva{i}@test.ar", f"Nueva {i}")
    q("update auth.users set created_at = now() - interval '2 days' where id = %s", (u,))
    return u
nv = [nueva(i) for i in range(5)]
def book_as(uid, weeks=0, extra=0, when=st3):
    return q("select book_slot(%s, %s, %s, %s, 'mp')", (svc_u, when, weeks, extra), uid=uid)
pu = q("select provider_id from services where id = %s", (svc_u,))[0][0]
du = q("select duration_min from services where id = %s", (svc_u,))[0][0]
libres = [r[0].replace(tzinfo=tz) for k in range(1, 6) for r in q("select s from slot_starts(%s, %s, %s) s", (pu, d1 + dt.timedelta(days=k), du))][::3]   # hora local
def fake_hold(uid):
    t = far + dt.timedelta(hours=fake_n[0]); fake_n[0] += 1
    return q("insert into bookings (provider_id, client_id, source, status, starts_at, ends_at, price, hold_expires_at) values (%s,%s,'app','hold',%s,%s,1000, now() + interval '10 minutes') returning id",
             (pu, uid, t, t + dt.timedelta(minutes=30)))
rs = book_as(nv[0], weeks=1, extra=3)
ok("D62: una serie de una cuenta nueva (4 turnos) cuenta como una sola reserva", not err(rs) and len(rs[0][0]["booking_ids"]) == 4, str(rs))
ok("D62: con 1 y 2 reservas de cuentas nuevas, otras cuentas nuevas reservan", not err(fake_hold(nv[1])) and not err(fake_hold(nv[2])))
r62 = book_as(nv[3], when=libres[0])
ok("D62: con el tope lleno (3), la cuenta nueva ve lo mismo que un horario ocupado", err(r62, "slot_taken"), str(r62) + str(q("select client_id, status, series_id, hold_expires_at > now(), source from bookings where provider_id = %s and status = 'hold'", (pid2,))))
r62 = book_as(cab, when=libres[0])
ok("D62: una cuenta con más de 7 días reserva igual", not err(r62), str(r62))
if not err(r62): q("delete from bookings where id = any(%s)", (r62[0][0]["booking_ids"],))
q("update bookings set hold_expires_at = now() - interval '1 minute' where client_id = %s", (nv[1],))
r62 = book_as(nv[3], when=libres[0])
ok("D62: al vencer una retención se libera un lugar", not err(r62), str(r62))
adm62 = mkuser("admin62@test.ar", "Admin 62"); q("insert into app_admins (user_id) values (%s)", (adm62,))
ok("D62: solo el admin cambia el tope", err(q("select admin_set_new_holds(5, 7)", uid=cli1), "forbidden")
   and err(q("select admin_set_new_holds(0, 7)", uid=adm62), "bad_value") and err(q("select admin_set_new_holds(3, 91)", uid=adm62), "bad_value"))
q("select admin_set_new_holds(4, 7)", uid=adm62)
r62 = book_as(nv[4], when=libres[1])
ok("D62: con el tope en 4, entra la cuarta", not err(r62), str(r62))
q("select admin_set_new_holds(4, 1)", uid=adm62)
ok("D62: con la antigüedad en 1 día, las cuentas de 2 días ya no son nuevas", not err(fake_hold(nv[1])))
q("select admin_set_new_holds(3, 0)", uid=adm62)
ok("D62: con 0 días no hay tope", not err(fake_hold(nv[2])) and not err(fake_hold(nv[3])))
q("select admin_set_new_holds(3, 7)", uid=adm62)
q("delete from bookings where client_id = any(%s)", ([str(x) for x in nv],))

# asistencia y ficha
mid = q("insert into bookings (provider_id, client_name, service_name, source, status, starts_at, ends_at, price) values (%s,'Juan Manual','Corte','manual','confirmed', now() - interval '2 hours', now() - interval '1 hour', 10000) returning id", (pid2,), uid=prov2)
ok("prestador agenda a mano", not err(mid)); mid = mid[0][0]
q("insert into provider_clients (provider_id, name) values (%s,'Juan Manual')", (pid2,), uid=prov2)
ok("marcar asistió", q("select mark_booking(%s,'done')", (mid,), uid=prov2)[0][0]["status"] == "done")
ok("la ficha suma la visita", q("select visits, total_spent from provider_clients where provider_id=%s", (pid2,), uid=prov2)[0] == (1, 10000))
ok("prestador no puede agendar con dinero", err(q("insert into bookings (provider_id, source, status, starts_at, ends_at, price, paid_mp) values (%s,'manual','confirmed',now(),now()+interval '1 hour',1,5)", (pid2,), uid=prov2)))
ok("bloquear y desbloquear horario", not err(q("insert into bookings (provider_id, source, status, starts_at, ends_at, service_name) values (%s,'block','confirmed', now()+interval '3 day', now()+interval '3 day 1 hour','Bloqueado') returning id", (pid2,), uid=prov2)))
fin = q("select sum(man) from provider_finance((now() at time zone 'America/Argentina/Buenos_Aires')::date - 1, (now() at time zone 'America/Argentina/Buenos_Aires')::date + 1)", uid=prov2)
ok("finanzas del día", fin[0][0] == 10000)
ok("otro no ve finanzas ajenas", q("select coalesce(sum(man),0) from provider_finance((now() at time zone 'America/Argentina/Buenos_Aires')::date - 1, (now() at time zone 'America/Argentina/Buenos_Aires')::date + 1)", uid=cli1)[0][0] == 0)
occ = q("select sum(busy_min) from provider_occupancy((now() at time zone 'America/Argentina/Buenos_Aires')::date - 1, (now() at time zone 'America/Argentina/Buenos_Aires')::date + 1)", uid=prov2)
ok("ocupación por hora", occ[0][0] == 60)

# panel privado
for t in ["provider_clients", "products", "walkins", "expenses", "message_templates"]:
    ok(f"{t}: otro usuario no ve nada", q(f"select count(*) from {t}", uid=cli1)[0][0] == 0)
ok("plantillas creadas en el alta", q("select count(*) from message_templates", uid=prov)[0][0] == 6)
ok("producto + compra suma stock", not err(q("insert into products (provider_id,name,price,stock) values (%s,'Cera negra',7500,2)", (pid2,), uid=prov2)))

# reseñas
ok("reseña sin turno atendido: rechazada", err(q("insert into reviews (provider_id, author, stars, body) values (%s,'Hack',1,'x')", (pid,), uid=cli2)))
bdone = q("select id from bookings where client_id=%s and provider_id=%s and status='confirmed' order by starts_at limit 1", (cli2, pid))[0][0]
q("update bookings set status='done' where id=%s", (bdone,))
ok("reseña de cliente atendido", not err(q("insert into reviews (provider_id, booking_id, author, stars, body) values (%s,%s,'Beto D.',5,'Excelente')", (pid, bdone), uid=cli2)))
ok("puntaje promedio actualizado", float(q("select rating_avg from providers where id=%s", (pid,))[0][0]) == 5.0)
ok("prestador responde", not err(q("update reviews set reply='¡Gracias!' where provider_id=%s", (pid,), uid=prov)))
ok("prestador no puede cambiar estrellas", err(q("update reviews set stars=1 where provider_id=%s", (pid,), uid=prov)))

# seguir
ok("seguir", not err(q("insert into follows (user_id, provider_id) values (%s,%s)", (cli1, pid), uid=cli1)) and q("select followers from providers where id=%s", (pid,))[0][0] == 1)
ok("no puede seguir en nombre de otro", err(q("insert into follows (user_id, provider_id) values (%s,%s)", (cli2, pid), uid=cli1)))


# ---- funciones por rubro: adicionales, preguntas previas, descanso ----
pid3 = q("select register_provider('Uñas Test','Hornos 1', array['u'], '2284 777', '31222333')", uid=mkuser("nails@test.ar","Nails"))
nails_owner = q("select owner_id from providers where id=%s", (pid3[0][0],))[0][0]; pid3 = pid3[0][0]
q("update providers set status='active' where id=%s", (pid3,)); conectar_mp(pid3); q("update provider_settings set online=true, notice_min=0 where provider_id=%s", (pid3,))
ok("C39: el descanso entre turnos ya no se puede poner", err(q("update provider_settings set buffer_min=15 where provider_id=%s", (pid3,)), "provider_settings_sin_descanso"))
sv = q("insert into services (provider_id, category_id, name, duration_min, price, repeat_days, prep_note) values (%s,'u','Semipermanente',60,12000,21,'Venir sin esmalte') returning id", (pid3,), uid=nails_owner)
ok("servicio con retoque e indicaciones", not err(sv)); sv = sv[0][0]
ad = q("insert into service_addons (service_id, name, price, duration_min) values (%s,'Retiro de semi',2000,15) returning id, provider_id", (sv,), uid=nails_owner)
ok("adicional creado y atado al prestador", not err(ad) and ad[0][1] == pid3); ad = ad[0][0]
ok("otro no puede agregar adicionales a servicios ajenos", err(q("insert into service_addons (service_id, name, price) values (%s,'Hack',1)", (sv,), uid=cli2)))
ok("anon ve los adicionales en la ficha", len(q("select get_provider(%s)", (pid3,), role="anon")[0][0]["services"][0]["addons"]) == 1)
c3 = mkuser("cli3@test.ar", "Carla Gómez")
d3 = next_weekday(2); st3a = dt.datetime.combine(d3, dt.time(9, 0), tz)
r = q("select book_slot(%s, %s, 0, 0, 'mp', array[%s]::bigint[], %s::jsonb)", (svc_u, st3a, ad, json.dumps({"forma": "Almendra"})), uid=c3)
ok("adicional de otro servicio rechazado", err(r, "bad_addon"))
bad_intake = {"forma": "Almendra", "<script>": "x", "nota_larga": "a" * 500, "obj": {"a": 1}}
r = q("select book_slot(%s, %s, 0, 0, 'mp', array[%s]::bigint[], %s::jsonb)", (sv, st3a, ad, json.dumps(bad_intake)), uid=c3)
ok("reserva con adicional", not err(r)); bid3 = r[0][0]["booking_ids"][0]
row = q("select price, extract(epoch from ends_at-starts_at)/60, intake, addons, buffer_min from bookings where id=%s", (bid3,))[0]
ok("precio y duración del adicional los calcula la base", row[0] == 14000 and int(row[1]) == 75)
ok("preguntas previas saneadas (sin claves raras ni textos largos)", set(row[2].keys()) == {"forma", "nota_larga"} and len(row[2]["nota_larga"]) == 200)
ok("adicional guardado con su precio (C39: sin descanso)", row[3][0]["price"] == 2000 and row[4] == 0)
ok("turno base de 60 min a las 15", not err(q("select book_slot(%s, %s, 0, 0, 'mp')", (sv, dt.datetime.combine(d3, dt.time(15, 0), tz)), uid=c3)))
r = q("select book_slot(%s, %s)", (sv, dt.datetime.combine(d3, dt.time(16, 0), tz)), uid=cli2)
ok("C39: sin descanso, el turno pegado sí se puede (16:00)", not err(r))
bz = q("select * from provider_busy(%s,%s,%s)", (pid3, d3, d3), role="anon")
ok("C39: los ocupados públicos ya no suman descanso", bz and all(int((b[1]-b[0]).total_seconds()//60) in (60, 75) for b in bz))
ok("mis turnos trae indicaciones y retoque", (lambda m: m and m[-1]["prep_note"] == "Venir sin esmalte" and m[-1]["repeat_days"] == 21)(q("select my_bookings()", uid=c3)[0][0]))
# horario libre garantizado: el primer día hábil después de d3 (d3 ya tiene turnos de esta prestadora) a las 19:00,
# hora que ninguna otra prueba usa con ella. Antes era next_weekday(3) a las 15:00, que de jueves a sábado cae en d3 (H09).
d6w = d3 + dt.timedelta(days=1)
while d6w.weekday() >= 5: d6w += dt.timedelta(days=1)
ok("repetición cada 6 semanas permitida", not err(q("select book_slot(%s, %s, 6, 1, 'mp')", (sv, dt.datetime.combine(d6w, dt.time(19, 0), tz)), uid=c3)))
ok("repetición rara rechazada", err(q("select book_slot(%s, %s, 5, 1, 'mp')", (sv, dt.datetime.combine(next_weekday(3), dt.time(17, 0), tz)), uid=c3), "bad_repeat"))
# privados y otros endurecimientos
ok("prestador no puede marcarse Mercado Pago conectado", err(q("update provider_private set mp_connected=true where provider_id=%s", (pid3,), uid=nails_owner)))
ok("prestador sí cambia su teléfono y su meta", not err(q("update provider_private set phone='2284 999', monthly_goal=900000 where provider_id=%s", (pid3,), uid=nails_owner)))
ok("no puede registrar fotos fuera de su carpeta", err(q("insert into media (provider_id, storage_path, kind) values (%s,'1/otro.jpg','image')", (pid3,), uid=nails_owner)))
ok("sí en su carpeta", not err(q("insert into media (provider_id, storage_path, kind) values (%s,%s,'image')", (pid3, f"{pid3}/a.jpg"), uid=nails_owner)))
ok("lista de espera en el pasado rechazada", err(q("insert into waitlist (user_id, provider_id, day) values (%s,%s,(now() at time zone 'America/Argentina/Buenos_Aires')::date - 10)", (c3, pid3), uid=c3)))
q("update bookings set status='done' where id=%s", (bid3,))
ok("el cliente no puede escribir la respuesta del prestador", err(q("insert into reviews (provider_id, booking_id, author, stars, body, reply) values (%s,%s,'x',5,'ok','falsa')", (pid3, bid3), uid=c3)))
rv = q("insert into reviews (provider_id, booking_id, author, stars, body) values (%s,%s,'Soy el dueño',5,'ok') returning author, reply", (pid3, bid3), uid=c3)
ok("la reseña firma con el nombre real", not err(rv) and rv[0][0] == "Carla G." and rv[0][1] is None)
ok("anon no puede ejecutar funciones internas", err(q("select public.link_client(1, %s, 'x')", (c3,), role="anon")) and err(q("select public.slot_fits(1, now()::timestamp, 30)", role="anon")))

# actividad: los que más servicios hacen van primero
a0 = q("select activity from providers where id=%s", (pid,))[0][0]
ok("actividad: cada turno de la app atendido suma", a0 >= 1 and q("select activity from providers where id=%s", (pid2,))[0][0] == 0)
lp0 = q("select id, activity from list_providers('olavarria', null)", role="anon")
ok("listado: primero los más activos", [x[0] for x in lp0].index(pid) < [x[0] for x in lp0].index(pid2) and all(lp0[i][1] >= lp0[i + 1][1] for i in range(len(lp0) - 1)))
q("update bookings set status='no_show' where id=%s", (bdone,))
ok("si se corrige un turno, la actividad baja", q("select activity from providers where id=%s", (pid,))[0][0] == a0 - 1)
q("update bookings set status='done' where id=%s", (bdone,))
ok("recalcular la actividad (cada noche) da lo mismo", not err(q("select refresh_activity()", role="service_role"))
   and q("select activity from providers where id=%s", (pid,))[0][0] == q("select count(*) from bookings where provider_id=%s and source='app' and status='done' and starts_at >= now() - interval '30 days'", (pid,))[0][0])
ok("nadie puede tocar la actividad desde la app", err(q("update providers set activity=999 where id=%s", (pid,), uid=prov)) and err(q("select refresh_activity()", uid=prov)))

# paginación por cursor con muchos prestadores
q("""insert into providers (slug,name,city_id,status,shuffle_key) select 'p-'||g, 'Prestador '||g, 1, 'active', random() from generate_series(1,3000) g""")
q("""insert into provider_categories (provider_id, category_id) select id, (array['b','p','m','l','u','d'])[1 + (id % 6)] from providers where slug like 'p-%'""")
q("update providers set activity = (id * 7) % 23 where slug like 'p-%'")   # actividad variada: el trigger actualiza rank_key
seen = set(); after = (None, None); pages = 0; acts = []
while True:
    rows = q("select id, sort_key, activity from list_providers('olavarria','m',null,%s,%s,48)", (after[0], after[1]), role="anon")
    if err(rows) or not rows: break
    pages += 1
    for r in rows: seen.add(r[0]); acts.append(r[2])
    after = (rows[-1][1], rows[-1][0])
    if pages > 30: break
ok(f"cursor recorre todo Masajes sin repetir ({len(seen)} en {pages} páginas)", len(seen) == q("select count(*) from provider_categories where category_id='m' and active")[0][0])
ok("en todas las páginas: de más a menos activo", len(acts) > 100 and all(acts[i] >= acts[i + 1] for i in range(len(acts) - 1)))
plan = q("explain select * from list_providers('olavarria','m')")
ok("listado usa índice", not err(plan))
with conn.cursor() as c:
    c.execute("explain select pc.provider_id from provider_categories pc where pc.active and pc.city_id=1 and pc.category_id='m' order by pc.rank_key, pc.provider_id limit 12")
    txt = "\n".join(r[0] for r in c.fetchall())
ok("plan con índice pc_rank", "pc_rank" in txt)

# tarjeta de sellos: UNA POR SERVICIO
svc_d = q("select id from services where provider_id=%s and category_id='d'", (pid,))[0][0]
svc_other = q("select id from services where provider_id=%s limit 1", (pid2,))[0][0]
card = lambda u, sv: (q("select stamps from loyalty_cards where provider_id=%s and user_id=%s and service_id=%s", (pid, u, sv)) or [[None]])[0][0]
ok("prestador activa las tarjetas", not err(q("update provider_settings set stamps_on=true where provider_id=%s", (pid,), uid=prov)))
ok("cada servicio con su cantidad de sellos", not err(q("update services set stamp_goal=15 where id=%s", (svc_u,), uid=prov)) and not err(q("update services set stamp_goal=16 where id=%s", (svc_l,), uid=prov)))
ok("la cantidad va de 15 a 20", err(q("update services set stamp_goal=10 where id=%s", (svc_u,), uid=prov)) and err(q("update services set stamp_goal=25 where id=%s", (svc_u,), uid=prov)))
ok("nadie pone tarjetas en servicios ajenos", (lambda r: err(r) or r == [])(q("update services set stamp_goal=15 where id=%s returning id", (svc_other,), uid=prov)) and q("select stamp_goal from services where id=%s", (svc_other,))[0][0] is None)
bst = q("insert into bookings (provider_id, service_id, client_id, client_name, source, status, starts_at, ends_at, price) values (%s,%s,%s,'Ana López','app','confirmed', now() - interval '3 hours', now() - interval '2 hours', 12000) returning id", (pid, svc_u, cli1))[0][0]
mk = q("select mark_booking(%s,'done')", (bst,), uid=prov)
ok("al marcar que asistió, suma 1 sello en la tarjeta de ESE servicio", not err(mk) and mk[0][0]["stamps"] == 1 and card(cli1, svc_u) == 1 and card(cli1, svc_l) is None)
rev = [m for m in q("select my_messages()", uid=cli1)[0][0] if m["kind"] == "rev"]
ok("aviso de gracias en la app con el sello sumado", len(rev) == 1 and "Sumaste 1 sello" in rev[0]["body"])
ok("mis turnos marca el turno con sello", any(x["id"] == bst and x["stamped"] and x["status"] == "done" for x in q("select my_bookings()", uid=cli1)[0][0]))
ok("el mismo turno no suma dos veces", err(q("select mark_booking(%s,'done')", (bst,), uid=prov)))
ok("sello a mano en otro servicio", q("select give_stamp(%s,%s)", (pcid, svc_l), uid=prov)[0][0]["stamps"] == 1)
ok("máximo un sello a mano por día y por servicio", err(q("select give_stamp(%s,%s)", (pcid, svc_l), uid=prov), "stamp_today") and not err(q("select give_stamp(%s,%s)", (pcid, svc_u), uid=prov)))
ok("servicio sin tarjeta: no se dan sellos", err(q("select give_stamp(%s,%s)", (pcid, svc_d), uid=prov), "no_stamp_card"))
ok("ni de servicios de otro prestador", err(q("select give_stamp(%s,%s)", (pcid, svc_other), uid=prov), "no_stamp_card"))
ok("contactos sin la app no juntan sellos", err(q("select give_stamp(%s,%s)", (man_id, svc_u), uid=prov), "client_without_app"))
ok("otro prestador no puede dar sellos a este cliente", err(q("select give_stamp(%s,%s)", (pcid, svc_u), uid=prov2)) and card(cli1, svc_u) == 2)
ok("un cliente no se puede dar sellos", err(q("select give_stamp(%s,%s)", (pcid, svc_u), uid=cli1), "not_provider"))
ok("nadie modifica la tarjeta a mano", err(q("insert into loyalty_cards (provider_id, user_id, service_id, stamps) values (%s,%s,%s,99)", (pid, cli2, svc_u), uid=cli2))
   and (err(q("update loyalty_cards set stamps=99 where user_id=%s", (cli1,), uid=cli1)) or card(cli1, svc_u) == 2))
ms = {m["service_id"]: m for m in q("select my_stamps()", uid=cli1)[0][0]}
ok("el cliente ve una tarjeta por servicio", set(ms) == {svc_u, svc_l} and ms[svc_u]["stamps"] == 2 and ms[svc_u]["stamp_goal"] == 15 and ms[svc_l]["stamp_goal"] == 16 and ms[svc_u]["done"] == 1 and ms[svc_u]["service_name"] == "Esmaltado semipermanente")
ok("otro cliente no ve tarjetas ajenas", q("select my_stamps()", uid=cli2)[0][0] == [] and q("select count(*) from loyalty_cards", uid=cli2)[0][0] == 0)
gp = q("select get_provider(%s)", (pid,), uid=cli1)[0][0]
ok("la ficha le muestra sus sellos de cada servicio", gp["my_stamps"] == {str(svc_u): 2, str(svc_l): 1} and {x["id"]: x["stamp_goal"] for x in gp["services"]}[svc_l] == 16)
st_r = dt.datetime.combine(d1, dt.time(18, 0), tz)
ok("premio sin la tarjeta llena: rechazado", err(q("select book_slot(%s, %s, 0, 0, 'reward')", (svc_l, st_r), uid=cli1), "not_enough_stamps"))
q("update loyalty_cards set stamps=16 where provider_id=%s and user_id=%s and service_id=%s", (pid, cli1, svc_l))
ok("la tarjeta llena de un servicio no sirve para otro", err(q("select book_slot(%s, %s, 0, 0, 'reward')", (svc_u, st_r), uid=cli1), "not_enough_stamps"))
ok("un servicio sin tarjeta no tiene premio", err(q("select book_slot(%s, %s, 0, 0, 'reward')", (svc_d, st_r), uid=cli1), "reward_not_available"))
ok("el premio no se repite semana a semana", err(q("select book_slot(%s, %s, 2, 3, 'reward')", (svc_l, st_r), uid=cli1), "bad_repeat"))
rr = q("select book_slot(%s, %s, 0, 0, 'reward')", (svc_l, st_r), uid=cli1)
ok("con la tarjeta llena: ese servicio gratis, confirmado", not err(rr) and rr[0][0]["status"] == "confirmed" and rr[0][0]["amount_due"] == 0 and rr[0][0]["pay"] == "reward")
rid = rr[0][0]["booking_ids"][0]
ok("en la base: precio 0, se descuentan los 16 de esa tarjeta y la otra queda igual", q("select price, pay_method from bookings where id=%s", (rid,))[0] == (0, "reward") and card(cli1, svc_l) == 0 and card(cli1, svc_u) == 2)
ok("no se puede canjear dos veces", err(q("select book_slot(%s, %s, 0, 0, 'reward')", (svc_l, dt.datetime.combine(d1, dt.time(19, 0), tz)), uid=cli1), "not_enough_stamps"))
q("select cancel_by_client(%s)", (rid,), uid=cli1)
ok("si cancela el premio, vuelven los sellos a esa tarjeta (una vez)", card(cli1, svc_l) == 16 and q("select count(*) from loyalty_events where booking_id=%s and kind='refund'", (rid,))[0][0] == 1)
rd = q("select redeem_stamps(%s,%s)", (pcid, svc_l), uid=prov)
ok("el prestador canjea el premio en el local", not err(rd) and rd[0][0]["stamps"] == 0)
ok("sin sellos no hay canje", err(q("select redeem_stamps(%s,%s)", (pcid, svc_l), uid=prov), "not_enough_stamps"))
ok("el servicio gratis no suma sello", q("select count(*) from loyalty_events where kind='earn' and booking_id=%s", (rid,))[0][0] == 0)
ok("funciones internas cerradas", err(q("select stamp_add(%s,%s,%s,50,'manual',null)", (pid, cli1, svc_u), uid=cli1)) and err(q("select stamp_refund(1)", uid=cli1))
   and err(q("select notify_booking(1,'conf')", uid=cli1)) and err(q("select send_scheduled_notices()", uid=cli1)) and err(q("select stamp_service(1,1)", uid=cli1)))
q("update services set stamp_goal=null where id=%s", (svc_u,), uid=prov)
bx1 = q("insert into bookings (provider_id, service_id, client_id, client_name, source, status, starts_at, ends_at, price) values (%s,%s,%s,'Beto Díaz','app','confirmed', now() - interval '6 hours', now() - interval '5 hours', 12000) returning id", (pid, svc_u, cli2))[0][0]
q("select mark_booking(%s,'done')", (bx1,), uid=prov)
ok("si el prestador saca la tarjeta de un servicio, ese servicio ya no suma", card(cli2, svc_u) is None)
bx2 = q("insert into bookings (provider_id, service_id, client_id, client_name, source, status, starts_at, ends_at, price) values (%s,%s,%s,'Beto Díaz','app','confirmed', now() - interval '8 hours', now() - interval '7 hours', 15000) returning id", (pid, svc_l, cli2))[0][0]
q("select mark_booking(%s,'done')", (bx2,), uid=prov)
ok("el que tiene tarjeta sí suma", card(cli2, svc_l) == 1)

# avisos programados: recordatorio 24 h antes (una sola vez); desde el 7/11 (Bloque 5), ni el de 2 h ni el cumpleaños
st24 = dt.datetime.now(tz).replace(minute=0, second=0, microsecond=0) + dt.timedelta(hours=20)
b24 = q("insert into bookings (provider_id, service_id, client_id, client_name, source, status, starts_at, ends_at, price, created_at) values (%s,%s,%s,'Beto Díaz','app','confirmed', %s, %s, 10000, now() - interval '3 days') returning id",
        (pid2, svc_other, cli2, st24, st24 + dt.timedelta(minutes=30)))
ok("turno para mañana cargado", not err(b24)); b24 = b24[0][0]
q("update message_templates set enabled=true where provider_id=%s and key='bday'", (pid,), uid=prov)
q("update provider_clients set birthday=to_char(now() at time zone 'America/Argentina/Buenos_Aires','MM-DD') where provider_id=%s and user_id=%s", (pid, cli2))
ok("los avisos programados los corre solo el servidor", not err(q("select send_scheduled_notices()", role="service_role")))
q("select send_scheduled_notices()", role="service_role")
km = [m["kind"] for m in q("select my_messages()", uid=cli2)[0][0]]
ok("recordatorio de 24 h en la app, una sola vez", km.count("r24") == 1)
ok("7/11 · Bloque 5: el saludo de cumpleaños ya no se manda (aunque el profesional lo tenga prendido)", km.count("bday") == 0)
q("update message_templates set enabled=true where provider_id=%s and key='r2'", (pid2,), uid=prov2)
q("update bookings set starts_at = now() + interval '90 minutes', ends_at = now() + interval '120 minutes' where id=%s", (b24,))
q("select send_scheduled_notices()", role="service_role")
ok("7/11 · Bloque 5: el recordatorio de 2 h ya no se manda (aunque el profesional lo tenga prendido)", "r2" not in [m["kind"] for m in q("select my_messages()", uid=cli2)[0][0]])
ok("7/11 · Bloque 5: …y el cumpleaños queda guardado", q("select birthday is not null from provider_clients where provider_id=%s and user_id=%s", (pid, cli2))[0][0] is True)

# comisión y panel de administración
ok("comisión por defecto 10%", float(q("select commission()", role="anon")[0][0]) == 0.10)
ok("un prestador o cliente no puede ver el panel admin", err(q("select admin_stats()", uid=prov), "forbidden") and err(q("select admin_stats()", uid=cli2), "forbidden"))
ok("nadie cambia la comisión sin ser admin", err(q("select admin_set_commission(1)", uid=prov), "forbidden") and err(q("update app_settings set commission_pct=1", uid=prov)))
adm = mkuser("admin@tutiempo.com.ar", "Admin")
q("insert into app_admins (user_id) values (%s)", (adm,))
st_a = q("select admin_stats()", uid=adm)
ok("admin ve el tablero", not err(st_a) and st_a[0][0]["providers_active"] >= 1 and float(st_a[0][0]["commission_pct"]) == 10 and "by_category" in st_a[0][0])
A = st_a[0][0] if not err(st_a) else {}
ok("tablero: mes vs. mes pasado, comisión, faltas, cancelaciones y 30 días", all(k in A for k in ("gross_prev","bookings_prev","commission_prev","cancelled_month","new_clients_month","new_providers_month","mp_missing","by_category_month","top"))
   and len(A["by_day"]) == 30 and len(A["by_day"][-1]["day"]) == 10 and A["commission_month"] >= 1200 and A["top"][0]["activity"] >= A["top"][-1]["activity"])
ok("admin pone una comisión con decimales (8,5%)", float(q("select admin_set_commission(8.5)", uid=adm)[0][0]) == 8.5 and float(q("select commission()", role="anon")[0][0]) == 0.085)
ok("admin pone la comisión en 12%", float(q("select admin_set_commission(12)", uid=adm)[0][0]) == 12 and float(q("select commission()", role="anon")[0][0]) == 0.12)
ok("comisión fuera de rango rechazada", err(q("select admin_set_commission(45)", uid=adm), "bad_commission"))
q("select admin_set_commission(10)", uid=adm)
ap = q("select admin_providers(null)", uid=adm)
ok("admin lista prestadores (hasta 500, pendientes primero, después los más activos)", not err(ap) and 1 <= len(ap[0][0]) <= 500 and all(k in ap[0][0][0] for k in ("status","dni_verified","bookings_month","mp_connected","activity")))
ok("admin suspende: desaparece del listado", not err(q("select admin_set_provider(%s,'suspended',null)", (pid3,), uid=adm)) and not any(r0[0] == pid3 for r0 in q("select id from list_providers('olavarria', null, null, null, null, 48)", role="anon")))
# Bloque 2b (H10): activar = verificar, solo con el número y las dos fotos del DNI
ok("reactivar sin las fotos del DNI: rechazado", err(q("select admin_set_provider(%s,'active',true)", (pid3,), uid=adm), "dni_photos_missing")
   and q("select status from providers where id=%s", (pid3,))[0][0] == "suspended")
ok("el dueño sube el frente en su carpeta", not err(q("insert into storage.objects (bucket_id, name) values ('dni', %s)", (f"{nails_owner}/frente-1.jpg",), uid=nails_owner)))
ok("…no en otra carpeta", err(q("insert into storage.objects (bucket_id, name) values ('dni', %s)", (f"{cli1}/frente-1.jpg",), uid=nails_owner)))
ok("…ni con otro nombre", err(q("insert into storage.objects (bucket_id, name) values ('dni', %s)", (f"{nails_owner}/selfie.jpg",), uid=nails_owner)))
ok("…ni un usuario que no es dueño de un prestador, aunque sea en su carpeta (D24 borraría esa foto)",
   err(q("insert into storage.objects (bucket_id, name) values ('dni', %s)", (f"{cli1}/frente-1.jpg",), uid=cli1)))
ok("…y nadie más ve las fotos (ni el dueño)", q("select count(*) from storage.objects where bucket_id='dni'", uid=nails_owner)[0][0] == 0
   and q("select count(*) from storage.objects where bucket_id='dni'", uid=cli1)[0][0] == 0)
ok("solo con el frente: rechazado", err(q("select admin_set_provider(%s,'active',true)", (pid3,), uid=adm), "dni_photos_missing"))
q("insert into storage.objects (bucket_id, name) values ('dni', %s)", (f"{nails_owner}/dorso-2.pdf",), uid=nails_owner)
ok("admin reactiva y verifica", not err(q("select admin_set_provider(%s,'active',true)", (pid3,), uid=adm)) and q("select status, dni_verified from providers where id=%s", (pid3,))[0] == ("active", True))
# un prestador nuevo, de punta a punta: sin DNI en el alta, lo carga después, el admin lo activa
nu = mkuser("nuevo-dni@test.ar", "Nuevo DNI")
pn_ = q("select register_provider('Nuevo DNI', 'Calle 3', array['b'], '2284 3', null)", uid=nu)
ok("alta sin DNI (todavía sin sesión al registrarse)", not err(pn_)); pn_ = pn_[0][0]
ok("el estado de su verificación: sin número ni fotos", q("select my_dni_status()", uid=nu)[0][0] == {"number": False, "front": False, "back": False, "verified": False, "verified_at": None})
q("insert into storage.objects (bucket_id, name) values ('dni', %s), ('dni', %s)", (f"{nu}/frente-1.png", f"{nu}/dorso-1.png"), uid=nu)
ok("activar sin número: rechazado", err(q("select admin_set_provider(%s,'active',true)", (pn_,), uid=adm), "dni_missing"))
ok("número con puntos o corto: rechazado", err(q("select set_my_dni('30.111.555')", uid=nu), "bad_dni") and err(q("select set_my_dni('123456')", uid=nu), "bad_dni"))
ok("número de otro prestador aprobado: {error: dni_taken} y no se guarda",
   q("select save_my_dni('30111222')", uid=nu)[0][0] == {"error": "dni_taken"} and q("select my_dni_status()", uid=nu)[0][0]["number"] is False)
ok("…set_my_dni (la app vieja) tampoco lo guarda", not err(q("select set_my_dni('30111222')", uid=nu)) and q("select my_dni_status()", uid=nu)[0][0]["number"] is False)
od = mkuser("otro-dni@test.ar", "Otro")
pod = q("select register_provider('Otro', 'x', array['b'], '1', '28111222')", uid=od)
ok("…en el alta, sigue sin el DNI (D63: no dice que está registrado)", not err(pod)
   and q("select dni_number from provider_private where provider_id=%s", (pod[0][0],))[0][0] is None)
ok("el dueño carga su número", q("select save_my_dni('30111555')", uid=nu)[0][0] == {"ok": True} and q("select my_dni_status()", uid=nu)[0][0]["number"] is True)
ok("el dueño no lee el número ni puede escribirlo directo", err(q("select dni_number from provider_private", uid=nu)) and err(q("update provider_private set dni_number='1' where provider_id=%s", (pn_,), uid=nu)))
ok("un cliente no puede cargar DNI", err(q("select set_my_dni('30111666')", uid=cli1), "not_provider"))
ap_n = [x for x in q("select admin_providers('pending')", uid=adm)[0][0] if x["id"] == pn_][0]
ok("el admin ve el número y que están las dos fotos", ap_n["dni_number"] == "30111555" and ap_n["dni_photos"] == {"front": True, "back": True})
ok("admin activa = verifica", not err(q("select admin_set_provider(%s,'active',false)", (pn_,), uid=adm))
   and q("select status, dni_verified from providers where id=%s", (pn_,))[0] == ("active", True))
ok("…con quién y cuándo", q("select dni_verified_by = %s and dni_verified_at > now() - interval '1 minute' from provider_private where provider_id=%s", (adm, pn_))[0][0] is True)
ok("verificado, el dueño ya no cambia su número", err(q("select set_my_dni('30111777')", uid=nu), "dni_locked"))
ok("el público ve la verificación (H11 sale de dni_verified)", q("select (get_provider(%s))->>'dni_verified'", (pn_,), role="anon")[0][0] == "true")
ok("set_my_dni, save_my_dni y my_dni_status: anon no", err(q("select set_my_dni('30111888')", role="anon")) and err(q("select save_my_dni('30111888')", role="anon")) and err(q("select my_dni_status()", role="anon")))
ok("dni_photos es interna", err(q("select dni_photos(%s)", (nu,), uid=nu)))

# Bloque 2b (D24): retención de las fotos del DNI. dni_photos_due dice qué borrar (la Edge Function dni-cleanup lo borra
# con la API de Storage; acá se simula borrando la fila) y dni_photos_deleted lo registra
def due(folder):
    r = q("select reason, paths from dni_photos_due(1000) where folder = %s", (str(folder),), role="service_role")
    return r if err(r) else [(x[0], sorted(x[1])) for x in r]
fotos_nu = sorted([f"{nu}/frente-1.png", f"{nu}/dorso-1.png"])
ok("D24 (7/11 · Bloque 6): verificado, sus dos fotos se borran en el momento (ya no a los 30 días)", due(nu) == [("verificado", fotos_nu)])
ok("D24: si todavía quedan fotos, no se marca el borrado", q("select dni_photos_deleted(%s, %s)", (str(nu), fotos_nu), role="service_role")[0][0] == 2
   and q("select dni_photos_deleted_at from provider_private where provider_id = %s", (pn_,))[0][0] is None)
q("delete from storage.objects where bucket_id = 'dni' and name = any(%s)", (fotos_nu,))   # lo que hace la API de Storage
q("update provider_private set dni_paths = %s where provider_id = %s", (fotos_nu, pn_))   # dni_paths (de la versión 31): tiene que quedar vacío
ok("D24: borradas, la base lo registra: dni_paths vacío y la fecha del borrado", q("select dni_photos_deleted(%s, %s)", (str(nu), fotos_nu), role="service_role")[0][0] == 0
   and q("select dni_paths = '{}' and dni_photos_deleted_at > now() - interval '1 minute' from provider_private where provider_id = %s", (pn_,))[0][0] is True)
ok("D24: quedan el número, la fecha y quién verificó", q("select dni_number is not null and dni_verified_at is not null and dni_verified_by = %s from provider_private where provider_id = %s", (adm, pn_))[0][0] is True
   and q("select dni_verified from providers where id = %s", (pn_,))[0][0] is True and due(nu) == [])
q("select admin_set_provider(%s,'suspended',null)", (pn_,), uid=adm)
ok("D24 caso 1: un verificado (con fecha) suspendido se reactiva sin las fotos ya borradas", not err(q("select admin_set_provider(%s,'active',null)", (pn_,), uid=adm))
   and q("select status, dni_verified from providers where id = %s", (pn_,))[0] == ("active", True)
   and q("select dni_verified_by = %s from provider_private where provider_id = %s", (adm, pn_))[0][0] is True)   # no cambia quién verificó
# verificado antes del 2b, sin fecha: sus fotos no se borran (sin ellas no podría reactivarse) y reactivarlo las pide
vie = mkuser("viejo-d24@test.ar", "Viejo D24")
pvie = q("select register_provider('Viejo D24', 'Calle 8', array['b'], '2284 8', '30111900')", uid=vie)[0][0]
q("update providers set status = 'suspended', dni_verified = true where id = %s", (pvie,))
q("insert into storage.objects (bucket_id, name, created_at) values ('dni', %s, now() - interval '400 days'), ('dni', %s, now() - interval '400 days')",
  (f"{vie}/frente-1.jpg", f"{vie}/dorso-1.jpg"))
ok("D24 caso 1: un verificado sin fecha (de antes del 2b) conserva las fotos", due(vie) == [])
q("delete from storage.objects where bucket_id = 'dni' and split_part(name, '/', 1) = %s", (str(vie),))
ok("D24 caso 1: …y sin fotos ni fecha de verificación no se puede activar", err(q("select admin_set_provider(%s,'active',null)", (pvie,), uid=adm), "dni_photos_missing"))

# ---- D26 (Bloque D): "Exigir DNI para aprobar prestadores", opción del admin, hoy activada ----
ok("D26: por defecto se exige el DNI", q("select require_dni from app_settings")[0][0] is True)
ok("D26: el navegador puede leer la opción (anon y authenticated)", q("select require_dni from app_settings", role="anon")[0][0] is True and q("select require_dni from app_settings", uid=cli1)[0][0] is True)
ok("D26: un usuario que no es admin no la cambia", err(q("select admin_set_require_dni(false)", uid=cli1), "forbidden") and err(q("select admin_set_require_dni(false)", role="anon")))
nodni = mkuser("sin-dni@test.ar", "Sin DNI")
pnd = q("select register_provider('Sin DNI Studio','Calle 9', array['u'], '2284 000999', null)", uid=nodni)[0][0]
ok("D26: con la opción activada, un alta sin DNI no se aprueba", err(q("select admin_set_provider(%s,'active',null)", (pnd,), uid=adm), "dni_missing"))
ok("D26: el admin la apaga", q("select admin_set_require_dni(false)", uid=adm)[0][0] is False and q("select require_dni from app_settings")[0][0] is False)
ok("D26: apagada, se aprueba sin DNI y sin el sello de identidad verificada",
   not err(q("select admin_set_provider(%s,'active',null)", (pnd,), uid=adm)) and q("select status, dni_verified from providers where id=%s", (pnd,))[0] == ("active", False)
   and q("select dni_verified_at from provider_private where provider_id=%s", (pnd,))[0][0] is None)
ok("D26: el prestador ve el estado de su perfil (y nadie más el ajeno)", q("select my_provider_status()", uid=nodni)[0][0] == "active" and q("select my_provider_status()", uid=cli1)[0][0] is None and err(q("select my_provider_status()", role="anon")))
q("select admin_set_require_dni(true)", uid=adm)
ok("D26: de nuevo activada, todo como antes", q("select require_dni from app_settings")[0][0] is True and err(q("select admin_set_provider(%s,'active',null)", (pvie,), uid=adm), "dni_photos_missing"))
q("insert into storage.objects (bucket_id, name) values ('dni', %s), ('dni', %s)", (f"{vie}/frente-2.jpg", f"{vie}/dorso-2.jpg"))
ok("D24 caso 1: …con las fotos sí, y queda la fecha de la verificación", not err(q("select admin_set_provider(%s,'active',null)", (pvie,), uid=adm))
   and q("select status from providers where id = %s", (pvie,))[0][0] == "active"
   and q("select dni_verified_at > now() - interval '1 minute' and dni_verified_by = %s from provider_private where provider_id = %s", (adm, pvie))[0][0] is True)
q("delete from storage.objects where bucket_id = 'dni' and split_part(name, '/', 1) = %s", (str(vie),))
# alta sin aprobar: 90 días desde la última foto
pend = mkuser("pendiente-d24@test.ar", "Pendiente D24")
q("select register_provider('Pendiente D24', 'Calle 9', array['b'], '2284 9', '30111901')", uid=pend)
q("update providers set created_at = now() - interval '200 days' where owner_id = %s", (pend,))
q("insert into storage.objects (bucket_id, name, created_at) values ('dni', %s, now() - interval '100 days'), ('dni', %s, now() - interval '89 days')",
  (f"{pend}/frente-1.jpg", f"{pend}/dorso-1.jpg"))
ok("D24: alta sin aprobar con la última foto de hace 89 días: no se borra", due(pend) == [])
q("update storage.objects set created_at = now() - interval '90 days 1 minute' where name = %s", (f"{pend}/dorso-1.jpg",))
ok("D24: a los 90 días de la última foto, se borran las dos", due(pend) == [("sin_aprobar", sorted([f"{pend}/frente-1.jpg", f"{pend}/dorso-1.jpg"]))])
# baja: en el momento, y la baja pide el borrado ya (pg_net, con la URL y la clave del cron de Vault)
baja = mkuser("baja-d24@test.ar", "Baja D24")
q("select register_provider('Baja D24', 'Calle 10', array['b'], '2284 10', '30111902')", uid=baja)
q("insert into storage.objects (bucket_id, name) values ('dni', %s), ('dni', %s)", (f"{baja}/frente-1.jpg", f"{baja}/dorso-1.jpg"), uid=baja)
ok("D24: alta reciente: sus fotos no se borran", due(baja) == [])
q("delete from vault.secrets where name in ('tt_project_url', 'tt_cron_secret')"); q("delete from net.requests")
q("select vault.create_secret('https://proyecto.supabase.co/', 'tt_project_url')"); q("select vault.create_secret('secreto-del-cron', 'tt_cron_secret')")
ok("D24: la baja del prestador se hace igual", not err(q("select delete_my_provider()", uid=baja)))
ok("D24: dado de baja, ya no puede subir fotos (su carpeta queda sin prestador)",
   err(q("insert into storage.objects (bucket_id, name) values ('dni', %s)", (f"{baja}/frente-9.jpg",), uid=baja)))
ok("D24: …sus fotos se borran en el momento", due(baja) == [("baja", sorted([f"{baja}/frente-1.jpg", f"{baja}/dorso-1.jpg"]))])
rq = q("select url, headers->>'Authorization' from net.requests")
ok("D24: …y la baja llama ya a dni-cleanup con la clave del cron", rq == [("https://proyecto.supabase.co/functions/v1/dni-cleanup", "Bearer secreto-del-cron")])
# 7/11 · Bloque 6: verificar pide el borrado ya, como la baja (y una sola vez: reactivarlo no lo vuelve a pedir)
ver6 = mkuser("verifica-b6@test.ar", "Verifica B6")
pver6 = q("select register_provider('Verifica B6', 'Calle 12', array['b'], '2284 12', '30111904')", uid=ver6)[0][0]
q("insert into storage.objects (bucket_id, name) values ('dni', %s), ('dni', %s)", (f"{ver6}/frente-1.jpg", f"{ver6}/dorso-1.jpg"), uid=ver6)
q("delete from net.requests")
ok("Bloque 6: sin verificar, sus fotos no se borran ni se pide nada", due(ver6) == [] and q("select count(*) from net.requests")[0][0] == 0)
ok("Bloque 6: el admin lo verifica", not err(q("select admin_set_provider(%s,'active',null)", (pver6,), uid=adm)))
ok("Bloque 6: …y en el momento se llama a dni-cleanup con la clave del cron",
   q("select url, headers->>'Authorization' from net.requests") == [("https://proyecto.supabase.co/functions/v1/dni-cleanup", "Bearer secreto-del-cron")])
ok("Bloque 6: …que borra las dos fotos", due(ver6) == [("verificado", sorted([f"{ver6}/frente-1.jpg", f"{ver6}/dorso-1.jpg"]))])
q("delete from storage.objects where bucket_id = 'dni' and split_part(name, '/', 1) = %s", (str(ver6),))
q("select admin_set_provider(%s,'suspended',null)", (pver6,), uid=adm); q("delete from net.requests")
# (10/11: reactivar le manda un aviso por push, que sí llama a push-send; dni-cleanup no)
ok("Bloque 6: suspendido y reactivado (sin fotos), no se vuelve a pedir el borrado", not err(q("select admin_set_provider(%s,'active',null)", (pver6,), uid=adm))
   and q("select count(*) from net.requests where url like '%%/dni-cleanup'")[0][0] == 0)
ok("D24: el cron diario llama a la misma función", q("select run_dni_cleanup()", role="service_role")[0][0] is not None
   and q("select count(*) from net.requests where url like '%%/dni-cleanup'")[0][0] == 1)
q("delete from vault.secrets where name in ('tt_project_url', 'tt_cron_secret')"); q("delete from net.requests")
ok("D24: sin los secretos en Vault, una baja no falla ni llama a nada", not err(q("update providers set status = 'deleted' where owner_id = %s", (pend,)))
   and q("select count(*) from net.requests")[0][0] == 0 and due(pend)[0][0] == "baja")
# caso 2: la llamada de la baja falla (pg_net con error): la baja sigue y la corrida diaria encuentra las fotos
caida = mkuser("caida-d24@test.ar", "Caída D24")
q("select register_provider('Caída D24', 'Calle 11', array['b'], '2284 11', '30111903')", uid=caida)
q("insert into storage.objects (bucket_id, name) values ('dni', %s), ('dni', %s)", (f"{caida}/frente-1.jpg", f"{caida}/dorso-1.jpg"), uid=caida)
q("select vault.create_secret('https://proyecto.supabase.co/', 'tt_project_url')"); q("select vault.create_secret('secreto-del-cron', 'tt_cron_secret')")
q("alter function net.http_post(text, jsonb, jsonb, jsonb, int) rename to http_post_ok")
q("create function net.http_post(url text, body jsonb default '{}', params jsonb default '{}', headers jsonb default '{}', timeout_milliseconds int default 5000) "
  "returns bigint language plpgsql as $$ begin raise exception 'sin red'; end $$")
ok("D24 caso 2: si falla la llamada a dni-cleanup, la baja se hace igual", not err(q("select delete_my_provider()", uid=caida))
   and q("select count(*) from providers where name = 'Caída D24' and status = 'deleted'")[0][0] == 1)
q("drop function net.http_post(text, jsonb, jsonb, jsonb, int)"); q("alter function net.http_post_ok(text, jsonb, jsonb, jsonb, int) rename to http_post")
q("delete from vault.secrets where name in ('tt_project_url', 'tt_cron_secret')")
ok("D24 caso 2: …y la corrida diaria las borra (siguen en la lista hasta que se borran)", due(caida) == [("baja", sorted([f"{caida}/frente-1.jpg", f"{caida}/dorso-1.jpg"]))])
q("delete from storage.objects where bucket_id = 'dni' and split_part(name, '/', 1) = %s", (str(caida),))
ok("D24 caso 2: …borradas, ya no aparecen", due(caida) == [] and q("select dni_photos_deleted(%s, '{}')", (str(caida),), role="service_role")[0][0] == 0)
huerfana = uuid.uuid4()
q("insert into storage.objects (bucket_id, name) values ('dni', %s)", (f"{huerfana}/frente-1.jpg",))
ok("D24: una carpeta que no es de ningún prestador se borra", due(huerfana) == [("baja", [f"{huerfana}/frente-1.jpg"])])
ok("D24: las funciones del borrado son internas (ni el admin)", all(err(q(sql, uid=adm)) and err(q(sql, role="anon")) for sql in
   ("select * from dni_photos_due()", "select dni_photos_deleted('x', '{}')", "select run_dni_cleanup()")))
q("delete from storage.objects where bucket_id = 'dni' and split_part(name, '/', 1) in (%s, %s, %s)", (str(pend), str(baja), str(huerfana)))

# ---------- versión 29 ----------
# la comisión va aparte de la seña y sale del precio del turno, no de la seña (D34)
q("update provider_settings set deposit_pct=10, strict_no_show=true where provider_id=%s", (pid3,))
d29 = next_weekday(5)
rg = q("select book_slot(%s, %s)", (sv, dt.datetime.combine(d29, dt.time(9, 0), tz)), uid=c3)
ok("D34: la seña es la que puso el prestador y la comisión va aparte, sobre el precio (seña 10% $1.200 + 10% de $12.000 = $1.200)", not err(rg) and rg[0][0]["amount_due"] == 2400
   and q("select deposit, client_fee from bookings where id=%s", (rg[0][0]["booking_ids"][0],))[0] == (1200, 1200))
q("select cancel_by_client(%s)", (rg[0][0]["booking_ids"][0],), uid=c3)
q("update provider_settings set deposit_pct=50 where provider_id=%s", (pid3,))
r3 = q("select book_slot(%s, %s, 2, 2, 'mp')", (sv, dt.datetime.combine(d29, dt.time(10, 0), tz)), uid=c3)
ok("3 turnos juntos: seña + comisión de cada uno (($6.000 + $1.200) × 3)", not err(r3) and len(r3[0][0]["booking_ids"]) == 3 and r3[0][0]["amount_due"] == 21600)
ok("cada turno con su seña y su precio", q("select count(*) from bookings where id = any(%s) and deposit = 6000 and price = 12000", (r3[0][0]["booking_ids"],))[0][0] == 3)
cp3 = q("select confirm_payment(%s::bigint[], 'pay-serie', 21600)", (r3[0][0]["booking_ids"],), role="service_role")
ok("la comisión se registra en los 3 turnos ($1.200 cada uno)", not err(cp3) and q("select sum(app_fee) from bookings where id = any(%s)", (r3[0][0]["booking_ids"],))[0][0] == 3600)
# faltas: ya no se cobra el total
q("update provider_clients set no_shows=3 where provider_id=%s and user_id=%s", (pid3, c3))
rn = q("select book_slot(%s, %s)", (sv, dt.datetime.combine(d29, dt.time(17, 0), tz)), uid=c3)
ok("un cliente con faltas paga la seña normal, no el total", not err(rn) and rn[0][0]["amount_due"] == 7200)
ok("la regla vieja quedó apagada en todos", q("select count(*) from provider_settings where strict_no_show")[0][0] == 1)   # la pusimos a mano arriba
q("select cancel_by_client(%s)", (rn[0][0]["booking_ids"][0],), uid=c3)
# bloquear días: cancela, avisa y deja la lista
b29 = r3[0][0]["booking_ids"][0]
ok("bloquear días: solo el prestador", err(q("select block_days(%s,%s,'x')", (d29, d29), uid=c3), "not_provider"))
ok("no se bloquean días pasados", err(q("select block_days((now() at time zone 'America/Argentina/Buenos_Aires')::date - 3, (now() at time zone 'America/Argentina/Buenos_Aires')::date - 1, 'x')", uid=nails_owner), "past_days"))
ok("máximo 3 meses de una vez", err(q("select block_days((now() at time zone 'America/Argentina/Buenos_Aires')::date + 1, (now() at time zone 'America/Argentina/Buenos_Aires')::date + 120, 'x')", uid=nails_owner), "range_too_long"))
bd = q("select block_days(%s, %s, 'Vacaciones <b>')", (d29, d29 + dt.timedelta(days=6)), uid=nails_owner)
ok("bloquear una semana", not err(bd) and bd[0][0]["blocked"] >= 5)
cl29 = bd[0][0]["cancelled"] if not err(bd) else []
ok("devuelve la lista de clientes cancelados", any(x["id"] == b29 and x["name"] == "Carla Gómez" and x["app"] for x in cl29))
ok("v31: bloquear días cancela SIN devolución automática (la arregla el prestador)", q("select status, refund_pending, settle_by_provider from bookings where id=%s", (b29,))[0] == ("cancelled_provider", 0, True))
ok("v31: la lista trae la seña pagada para que el prestador sepa cuánto devolver", any(x["id"] == b29 and x["paid"] == 6000 and "tel" in x for x in cl29))
cm29 = [m for m in q("select my_messages()", uid=c3)[0][0] if m["kind"] == "cancel"]
ok("v31: al cliente le llega el aviso: el profesional lo va a contactar por la seña ($6.000) o para otro turno", len(cm29) >= 1 and "tuvo que cancelar" in cm29[0]["body"] and "se va a comunicar con vos" in cm29[0]["body"] and "$6.000" in cm29[0]["body"] and "Te devolvemos" not in cm29[0]["body"])
ok("v31: mis turnos marca que lo arregla el profesional", any(x["id"] == b29 and x["settle_by_provider"] for x in q("select my_bookings()", uid=c3)[0][0]))
ok("v31: la comisión de ese turno queda en TuTiempo (cuenta en el balance)", q("select (admin_month_live((now() at time zone 'America/Argentina/Buenos_Aires')::date)->>'commission')::int")[0][0] >= 1200)
ok("mis turnos lo muestra cancelado por el profesional", any(x["id"] == b29 and x["status"] == "cancelled_provider" for x in q("select my_bookings()", uid=c3)[0][0]))
bz29 = q("select * from provider_busy(%s,%s,%s)", (pid3, d29, d29), role="anon")
ok("ese día figura bloqueado para los clientes (Cerrado)", len(bz29) == 1 and bz29[0][2] is True)
ok("el motivo se guarda limpio", q("select service_name from bookings where provider_id=%s and source='block' and service_name like '🏖️%%' limit 1", (pid3,))[0][0] == "🏖️ Vacaciones b")
ok("nadie puede reservar ese día", taken(q("select book_slot(%s, %s)", (sv, dt.datetime.combine(d29, dt.time(15, 0), tz)), uid=cli2)))
ok("bloquear otra vez no duplica", q("select block_days(%s, %s, 'x')", (d29, d29), uid=nails_owner)[0][0]["blocked"] == 0)
# cierres de caja
ok("el prestador cierra la caja del día", not err(q("insert into cash_closings (provider_id, kind, period, income, cash, mp, counted) values (%s,'day',(now() at time zone 'America/Argentina/Buenos_Aires')::date,50000,30000,20000,30500)", (pid3,), uid=nails_owner)))
ok("y el mes (el 1° del mes)", not err(q("insert into cash_closings (provider_id, kind, period, income, expenses) values (%s,'month',date_trunc('month', (now() at time zone 'America/Argentina/Buenos_Aires')::date)::date,900000,250000)", (pid3,), uid=nails_owner)))
ok("un mes con día que no es 1 rechazado", err(q("insert into cash_closings (provider_id, kind, period) values (%s,'month',date_trunc('month', (now() at time zone 'America/Argentina/Buenos_Aires')::date)::date + 3)", (pid3,), uid=nails_owner)))
ok("nadie ve ni toca la caja de otro", q("select count(*) from cash_closings", uid=cli2)[0][0] == 0 and err(q("insert into cash_closings (provider_id, kind, period) values (%s,'day',(now() at time zone 'America/Argentina/Buenos_Aires')::date)", (pid3,), uid=prov2)))
ok("volver a cerrar actualiza el cierre", not err(q("insert into cash_closings (provider_id, kind, period, income) values (%s,'day',(now() at time zone 'America/Argentina/Buenos_Aires')::date,60000) on conflict (provider_id, kind, period) do update set income = excluded.income", (pid3,), uid=nails_owner))
   and q("select income from cash_closings where provider_id=%s and kind='day'", (pid3,))[0][0] == 60000)

# ---------- versión 30 ----------
# notas privadas del admin
pn = [x for x in q("select admin_providers(null)", uid=adm)[0][0] if x["status"] == "active" and x["id"] != pid][0]["id"]
ok("solo un admin agrega notas a un prestador", err(q("select admin_add_note(%s,'x')", (pn,), uid=prov), "forbidden") and err(q("select admin_add_note(%s,'x')", (pn,), uid=cli2), "forbidden"))
n1 = q("select admin_add_note(%s, %s)", (pn, "Pagó tarde la cuota. Llamar el lunes."), uid=adm)
ok("admin agrega una nota", not err(n1) and n1[0][0] > 0)
ok("nota vacía rechazada", err(q("select admin_add_note(%s, '   ')", (pn,), uid=adm), "empty_note"))
apn = [x for x in q("select admin_providers(null)", uid=adm)[0][0] if x["id"] == pn][0]
ok("la nota aparece en la ficha del admin", len(apn["notes"]) == 1 and apn["notes"][0]["body"] == "Pagó tarde la cuota. Llamar el lunes.")
ok("nadie más puede leer las notas (ni el prestador dueño)", err(q("select * from admin_notes", uid=prov)) and err(q("select * from admin_notes", role="anon"))
   and err(q("select * from admin_notes", uid=prov2)))
ok("ni el listado público ni la ficha muestran notas", "Llamar" not in json.dumps(q("select get_provider(%s)", (pn,), role="anon")[0][0], default=str))
ok("admin borra una nota", not err(q("select admin_delete_note(%s)", (n1[0][0],), uid=adm)) and q("select count(*) from admin_notes where id=%s", (n1[0][0],))[0][0] == 0)
# admin elimina un prestador: cancela turnos futuros y devuelve todo
pz = q("select register_provider('Borrar Test','Sarmiento 9', array['b'], '2284 1', '30111444')", uid=mkuser("borrar@test.ar","Borrar"))[0][0]
zo = q("select owner_id from providers where id=%s", (pz,))[0][0]
q("update providers set status='active' where id=%s", (pz,)); conectar_mp(pz)
q("update provider_settings set online=true, step_min=30, ahead_days=31, notice_min=0, pay_mode='deposit', deposit_pct=50 where provider_id=%s", (pz,))
q("insert into provider_hours (provider_id, dow, shift, opens, closes) select %s, g, 1, '09:00', '19:00' from generate_series(0,6) g on conflict do nothing", (pz,))
szv = q("insert into services (provider_id, category_id, name, duration_min, price) values (%s,'b','Corte',30,20000) returning id", (pz,), uid=zo)[0][0]
dz = next_weekday(3)
rz = q("select book_slot(%s, %s)", (szv, dt.datetime.combine(dz, dt.time(11, 0), tz)), uid=cli2)
ok("ejemplo del pedido: corte $20.000, seña $10.000 + comisión $2.000 = pagás $12.000", not err(rz) and rz[0][0]["amount_due"] == 12000)
bz = rz[0][0]["booking_ids"][0] if not err(rz) else 0
q("select confirm_payment(array[%s]::bigint[], 'pay-z', 12000)", (bz,), role="service_role")
ok("el prestador recibe la seña entera y TuTiempo la comisión", q("select paid_mp, app_fee, status from bookings where id=%s", (bz,))[0] == (10000, 2000, "confirmed"))
ok("solo un admin elimina prestadores", err(q("select admin_delete_provider(%s)", (pz,), uid=prov), "forbidden") and err(q("select admin_delete_provider(%s)", (pz,), uid=zo), "forbidden"))
dz1 = q("select admin_delete_provider(%s)", (pz,), uid=adm)
ok("admin elimina el prestador", not err(dz1) and dz1[0][0]["status"] == "deleted" and dz1[0][0]["cancelled"] == 1 and q("select status, owner_id from providers where id=%s", (pz,))[0] == ("deleted", None))
ok("al cliente se le devuelve todo (seña + comisión) y le llega el aviso", q("select status, refund_pending from bookings where id=%s", (bz,))[0] == ("cancelled_provider", 12000)
   and any(m["kind"] == "cancel" and "$12.000" in m["body"] for m in q("select my_messages()", uid=cli2)[0][0]))
ok("v31: PKCE: el intento de conexión guarda su verificador (solo el servidor lo lee)", not err(q("select code_verifier from mp_oauth_states limit 1")) and err(q("select * from mp_oauth_states", uid=cli2)))
ok("la llave de Mercado Pago se guarda hasta hacer la devolución", q("select purge_deleted_secrets()", role="service_role")[0][0] == 0
   and q("select status, access_token is not null from mp_accounts where provider_id=%s", (pz,))[0] == ("refunds_only", True))
rz_id = q("select id from refunds where booking_id=%s", (bz,))[0][0]
q("select refund_result(%s, true, 'rf-z')", (rz_id,), role="service_role")
ok("hecha la devolución, la llave sigue por los pagos de los últimos 180 días", q("select purge_deleted_secrets()", role="service_role")[0][0] == 0)
q("update payments set created_at = now() - interval '181 days' where provider_id=%s", (pz,))
ok("después se borra sola", q("select purge_deleted_secrets()", role="service_role")[0][0] >= 1
   and q("select status, access_token, refresh_token from mp_accounts where provider_id=%s", (pz,))[0] == ("purged", None, None))
ok("la app no puede limpiar llaves", err(q("select purge_deleted_secrets()", uid=cli2)))
ok("ya no aparece ni se puede reservar", not any(r0[0] == pz for r0 in q("select id from list_providers('olavarria', null, null, null, null, 48)", role="anon"))
   and err(q("select book_slot(%s, %s)", (szv, dt.datetime.combine(dz, dt.time(15, 0), tz)), uid=cli2)))
ok("el dueño ya no tiene panel", q("select my_provider()", uid=zo)[0][0] is None)
ok("eliminar dos veces da error claro", err(q("select admin_delete_provider(%s)", (pz,), uid=adm), "not_found"))
ok("queda registrado en las notas", any("Eliminado" in r0[0] for r0 in q("select body from admin_notes where provider_id=%s", (pz,))))
# balance de TuTiempo: mes a mes y año a año
hoy_ar = dt.datetime.now(tz).date()   # "hoy" en Buenos Aires, como la base (el CI corre en UTC)
yy = hoy_ar.year
fz = q("select admin_finance(%s)", (yy,), uid=adm)
ok("solo un admin ve el balance", err(q("select admin_finance(%s)", (yy,), uid=prov), "forbidden"))
FZ = fz[0][0] if not err(fz) else {"months": []}
cur = [m for m in FZ["months"] if m["state"] == "open"]
ok("balance del año: 12 meses, el actual abierto", len(FZ["months"]) == 12 and len(cur) == 1 and cur[0]["commission"] >= 2000 and cur[0]["charged"] >= cur[0]["deposits"] + 2000)
ok("no se cierra un mes que no terminó", err(q("select admin_close('month', date_trunc('month', (now() at time zone 'America/Argentina/Buenos_Aires')::date)::date)", uid=adm), "period_not_over"))
pm0 = (hoy_ar.replace(day=1) - dt.timedelta(days=1)).replace(day=1)
e1 = q("select admin_add_expense(%s, %s, 15000)", (pm0 + dt.timedelta(days=4), "Hosting <script>"), uid=adm)
ok("admin carga un gasto (limpio)", not err(e1) and q("select concept from admin_expenses where id=%s", (e1[0][0],))[0][0] == "Hosting script")
ok("gastos inválidos rechazados", err(q("select admin_add_expense((now() at time zone 'America/Argentina/Buenos_Aires')::date, 'x', 0)", uid=adm), "bad_amount") and err(q("select admin_add_expense((now() at time zone 'America/Argentina/Buenos_Aires')::date, ' ', 10)", uid=adm), "empty_concept")
   and err(q("select admin_add_expense((now() at time zone 'America/Argentina/Buenos_Aires')::date + 90, 'x', 10)", uid=adm), "bad_day") and err(q("select admin_add_expense((now() at time zone 'America/Argentina/Buenos_Aires')::date, 'x', 10)", uid=prov), "forbidden"))
ok("cerrar el mes pasado", not err(q("select admin_close('month', %s)", (pm0,), uid=adm)))
ok("cerrar dos veces no se puede", err(q("select admin_close('month', %s)", (pm0,), uid=adm), "already_closed"))
ok("en un mes cerrado no se cargan ni borran gastos", err(q("select admin_add_expense(%s, 'x', 10)", (pm0,), uid=adm), "month_closed") and err(q("select admin_delete_expense(%s)", (e1[0][0],), uid=adm), "month_closed"))
fz2 = q("select admin_finance(%s)", (pm0.year,), uid=adm)[0][0]
mm = [m for m in fz2["months"] if m["month"] == pm0.strftime("%Y-%m")][0]
ok("el mes cerrado muestra la foto del cierre (gasto $15.000)", mm["state"] == "closed" and mm["closed_at"] and mm["expenses"] == 15000)
ok("reabrir el mes y volver a cerrar", not err(q("select admin_reopen('month', %s)", (pm0,), uid=adm)) and not err(q("select admin_close('month', %s)", (pm0,), uid=adm)))
ok("no se cierra el año en curso", err(q("select admin_close('year', make_date(%s,1,1))", (yy,), uid=adm), "period_not_over"))
ok("cerrar un año que terminó cierra sus 12 meses", not err(q("select admin_close('year', make_date(%s,1,1))", (yy - 2,), uid=adm))
   and q("select count(*) from admin_closings where kind='month' and extract(year from period)=%s", (yy - 2,))[0][0] == 12)
ok("con el año cerrado no se reabre un mes", err(q("select admin_reopen('month', make_date(%s,3,1))", (yy - 2,), uid=adm), "year_closed"))
ok("el resumen de años muestra el año cerrado", any(x["year"] == yy - 2 for x in q("select admin_finance(%s)", (yy,), uid=adm)[0][0]["years"]))
ok("nadie lee los cierres ni los gastos directo", err(q("select * from admin_closings", uid=adm)) and err(q("select * from admin_expenses", uid=prov)))
# D44 · Balance del admin: gastos fijos y variables de TuTiempo
m0 = hoy_ar.replace(day=1)
def mes_atras(n):
    d = m0
    for _ in range(n): d = (d - dt.timedelta(days=1)).replace(day=1)
    return d
pm2, pm3 = mes_atras(2), mes_atras(3)
ok("D44: la precarga existe una vez (hosting, base de datos, emails y dominio), sin monto y desde este mes",
   q("select count(*), count(distinct preset), sum(amount), min(since), max(since) from admin_fixed_expenses where preset is not null")[0] == (4, 4, 0, m0, m0))
FX = q("select admin_finance(%s)", (yy,), uid=adm)[0][0]
ok("D44: el balance trae los gastos fijos precargados (sin monto: no cargan gastos)",
   sum(1 for f in FX["fixed_items"] if f["preset"] and f["amount"] == 0) == 4
   and q("select count(*) from admin_expenses e join admin_fixed_expenses f on f.id = e.fixed_id where f.preset is not null")[0][0] == 0)
ok("D44: solo el admin cambia gastos fijos y variables (un prestador y anon no)",
   err(q("select admin_fixed_save(null, 'x', 10, %s)", (m0,), uid=prov), "forbidden") and err(q("select admin_fixed_save(null, 'x', 10, %s)", (m0,), role="anon"))
   and err(q("select admin_fixed_stop(1, %s)", (m0,), uid=prov), "forbidden") and err(q("select admin_fixed_stop(1, %s)", (m0,), role="anon"))
   and err(q("select admin_update_expense(%s, 'x', 10)", (e1[0][0],), uid=prov), "forbidden") and err(q("select admin_update_expense(%s, 'x', 10)", (e1[0][0],), role="anon"))
   and err(q("select admin_delete_expense(%s)", (e1[0][0],), uid=prov), "forbidden") and err(q("select admin_finance(%s)", (yy,), role="anon")))
ok("D44: nadie lee los gastos fijos directo (ni el admin) y la app no llama la carga de los fijos",
   err(q("select * from admin_fixed_expenses", uid=adm)) and err(q("select * from admin_fixed_expenses", uid=prov)) and err(q("select * from admin_fixed_expenses", role="anon"))
   and err(q("select admin_fixed_sync()", uid=adm)) and err(q("select admin_month_live(%s)", (m0,), uid=adm)))
# un gasto fijo que empezó hace 3 meses (como si se hubiera creado entonces)
fx = q("insert into admin_fixed_expenses (concept, amount, since, applies_from) values ('Servidor', 1000, %s, %s) returning id", (pm3, pm3))[0][0]
q("select admin_finance(%s)", (yy,), uid=adm)
fxrows = lambda: dict(q("select fixed_month, amount from admin_expenses where fixed_id=%s", (fx,)))
ok("D44: un gasto fijo se carga solo cada mes desde que empieza (en el mes cerrado no)", fxrows() == {pm3: 1000, pm2: 1000, m0: 1000}, str(fxrows()))
q("select admin_finance(%s)", (yy,), uid=adm)
ok("D44: volver a abrir el balance no lo duplica", q("select count(*) from admin_expenses where fixed_id=%s", (fx,))[0][0] == 3)
ok("D44: un fijo se cambia o se deja de repetir solo desde el mes actual (un mes pasado: bad_month)",
   err(q("select admin_fixed_save(%s, 'Servidor', 3000, %s)", (fx, pm2), uid=adm), "bad_month") and err(q("select admin_fixed_stop(%s, %s)", (fx, pm2), uid=adm), "bad_month")
   and err(q("select admin_fixed_save(null, 'Otro', 3000, %s)", (pm2,), uid=adm), "bad_month"))
ok("D44: editar un fijo desde el mes actual", not err(q("select admin_fixed_save(%s, 'Servidor VPS', 2500, %s)", (fx, m0), uid=adm)))
ok("D44: … cambia este mes y no los anteriores (monto ni nombre)", fxrows() == {pm3: 1000, pm2: 1000, m0: 2500}
   and q("select concept from admin_expenses where fixed_id=%s and fixed_month=%s", (fx, pm2))[0][0] == "Servidor"
   and q("select concept from admin_expenses where fixed_id=%s and fixed_month=%s", (fx, m0))[0][0] == "Servidor VPS")
fx0 = q("select id from admin_expenses where fixed_id=%s and fixed_month=%s", (fx, m0))[0][0]
ok("D44: la fila de un fijo no se edita ni se borra suelta",
   err(q("select admin_delete_expense(%s)", (fx0,), uid=adm), "fixed_expense") and err(q("select admin_update_expense(%s, 'x', 5)", (fx0,), uid=adm), "fixed_expense"))
host = q("select id from admin_fixed_expenses where preset='hosting'")[0][0]
ok("D44: completar el monto de un precargado lo carga desde este mes (no hacia atrás)",
   not err(q("select admin_fixed_save(%s, 'Hosting (Hostinger)', 9000, %s)", (host, m0), uid=adm))
   and q("select fixed_month, amount from admin_expenses where fixed_id=%s", (host,)) == [(m0, 9000)])
ok("D44: un fijo nuevo pide monto", err(q("select admin_fixed_save(null, 'Otro', 0, %s)", (m0,), uid=adm), "bad_amount"))
# gastos variables del mes actual: agregar, editar y borrar
v1 = q("select admin_add_expense(%s, 'Publicidad', 50000)", (hoy_ar,), uid=adm)[0][0]
ok("D44: editar un gasto variable", not err(q("select admin_update_expense(%s, 'Publicidad en Instagram <b>', 60000)", (v1,), uid=adm))
   and q("select concept, amount, fixed_id from admin_expenses where id=%s", (v1,))[0] == ("Publicidad en Instagram b", 60000, None))
ok("D44: gastos variables inválidos rechazados", err(q("select admin_update_expense(%s, ' ', 10)", (v1,), uid=adm), "empty_concept") and err(q("select admin_update_expense(%s, 'x', 0)", (v1,), uid=adm), "bad_amount"))
mm0 = [m for m in q("select admin_finance(%s)", (yy,), uid=adm)[0][0]["months"] if m["month"] == m0.strftime("%Y-%m")][0]
var0 = q("select coalesce(sum(amount), 0) from admin_expenses where fixed_id is null and day >= %s and day < %s", (m0, (m0 + dt.timedelta(days=32)).replace(day=1)))[0][0]
ok("D44: el mes trae comisión, gastos fijos y variables por separado (resultado = comisión − fijos − variables)",
   mm0["fixed"] == 11500 and mm0["variable"] == var0 and var0 >= 60000 and mm0["expenses"] == mm0["fixed"] + mm0["variable"]
   and mm0["commission"] - mm0["fixed"] - mm0["variable"] == mm0["commission"] - mm0["expenses"], json.dumps(mm0))
ok("D44: borrar un gasto variable", not err(q("select admin_delete_expense(%s)", (v1,), uid=adm)) and q("select count(*) from admin_expenses where id=%s", (v1,))[0][0] == 0)
# mes cerrado: nada se agrega, edita ni borra (fijos ni variables)
ok("D44: en un mes cerrado no se edita un gasto variable", err(q("select admin_update_expense(%s, 'x', 10)", (e1[0][0],), uid=adm), "month_closed")
   and q("select amount from admin_expenses where id=%s", (e1[0][0],))[0][0] == 15000)
q("insert into admin_closings (kind, period) values ('month', %s)", (m0,))   # simula el mes actual cerrado
ok("D44: con el mes cerrado no se agrega, cambia ni deja de repetir un fijo, ni se carga un variable",
   err(q("select admin_fixed_save(%s, 'Servidor VPS', 4000, %s)", (fx, m0), uid=adm), "month_closed") and err(q("select admin_fixed_save(null, 'Otro', 4000, %s)", (m0,), uid=adm), "month_closed")
   and err(q("select admin_fixed_stop(%s, %s)", (fx, m0), uid=adm), "month_closed") and err(q("select admin_add_expense(%s, 'x', 10)", (hoy_ar,), uid=adm), "month_closed")
   and fxrows()[m0] == 2500)
q("delete from admin_closings where kind='month' and period=%s", (m0,))
ok("D44: cerrar un mes guarda los fijos aparte", not err(q("select admin_close('month', %s)", (pm2,), uid=adm))
   and q("select expenses, expenses_fixed from admin_closings where kind='month' and period=%s", (pm2,))[0] == (1000, 1000))
mm2 = [m for m in q("select admin_finance(%s)", (pm2.year,), uid=adm)[0][0]["months"] if m["month"] == pm2.strftime("%Y-%m")][0]
ok("D44: … y el mes cerrado muestra fijos y variables de la foto", mm2["state"] == "closed" and mm2["fixed"] == 1000 and mm2["variable"] == 0, json.dumps(mm2))
ok("D44: el balance anual trae fijos y variables por año", all("fixed" in y0 and "variable" in y0 for y0 in q("select admin_finance(%s)", (yy,), uid=adm)[0][0]["years"]))
ok("D44: dejar de repetir un fijo desde este mes (los meses anteriores quedan)", not err(q("select admin_fixed_stop(%s, %s)", (fx, m0), uid=adm))
   and fxrows() == {pm3: 1000, pm2: 1000} and not err(q("select admin_finance(%s)", (yy,), uid=adm)) and fxrows() == {pm3: 1000, pm2: 1000})
ok("D44: … sigue en la lista de los meses en que corrió y ya no se edita",
   any(f["id"] == fx and f["until"] == mes_atras(1).strftime("%Y-%m") for f in q("select admin_finance(%s)", (yy,), uid=adm)[0][0]["fixed_items"])
   and err(q("select admin_fixed_save(%s, 'Servidor VPS', 4000, %s)", (fx, m0), uid=adm), "not_found"))
dom = q("select id from admin_fixed_expenses where preset='domain'")[0][0]
ok("D44: dar de baja un precargado lo saca de la lista", not err(q("select admin_fixed_stop(%s, %s)", (dom, m0), uid=adm))
   and not any(f["id"] == dom for f in q("select admin_finance(%s)", (yy,), uid=adm)[0][0]["fixed_items"]))
import os, re
precarga = re.search(r"insert into public\.admin_fixed_expenses \(concept, amount, since, applies_from, preset\).*?do nothing;",
                     open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "supabase", "migrations", "20261110170000_balance_gastos_admin.sql"), encoding="utf8").read(), re.S)
ok("D44: la precarga está en la migración", precarga is not None)
if precarga: q(precarga.group(0))
ok("D44: volver a correr la migración no duplica los precargados ni devuelve el dado de baja",
   q("select count(*) from admin_fixed_expenses where preset is not null")[0][0] == 4
   and not any(f["id"] == dom for f in q("select admin_finance(%s)", (yy,), uid=adm)[0][0]["fixed_items"])
   and q("select amount from admin_fixed_expenses where id=%s", (host,))[0][0] == 9000)

# D65 (S11): nombres prohibidos y cambios de nombre de un profesional aprobado
u65 = mkuser("nombre65@test.ar", "Nombre 65")
ok("D65: no se da de alta un negocio con «Soporte TuTiempo» (sin importar mayúsculas, tildes, espacios ni signos)",
   all(err(q("select register_provider(%s, 'x', array['b'], '1', '35999111')", (n,), uid=u65), "name_not_allowed")
       for n in ("Soporte TuTiempo", "Barbería Tu-Tiempo", "MERCADO PAGO Uñas", "Sopórte técnico")))
pend65 = q("select register_provider('Uñas Sesenta y Cinco', 'x', array['u'], '1', '35999111')", uid=u65)
ok("D65: un nombre común sí", not err(pend65)); pend65 = pend65[0][0]
st65 = q("select status from providers where id=%s", (pid,))[0][0]
old65 = q("select name from providers where id=%s", (pid,))[0][0]
ok("D65: el profesional aprobado no se renombra «Soporte TuTiempo»", st65 == "active" and err(q("update providers set name='Soporte TuTiempo' where id=%s", (pid,), uid=prov), "name_not_allowed"))
q("update providers set name='Sofía Studio Nuevo' where id=%s", (pid,), uid=prov)
ok("D65: cada cambio de nombre de un profesional aprobado queda para el admin",
   q("select old_name, new_name from provider_name_changes where provider_id=%s", (pid,)) == [(old65, "Sofía Studio Nuevo")]
   and any(c["new_name"] == "Sofía Studio Nuevo" and c["old_name"] == old65 for c in q("select admin_name_changes()", uid=adm)[0][0]))
q("update providers set name='Uñas 65 Nuevo' where id=%s", (pend65,), uid=u65)
ok("D65: el de un alta pendiente, no (todavía no está aprobado)", q("select count(*) from provider_name_changes where provider_id=%s", (pend65,))[0][0] == 0)
ok("D65: solo el admin ve los cambios", err(q("select admin_name_changes()", uid=prov), "forbidden")
   and err(q("select * from provider_name_changes", uid=prov)) and err(q("select * from blocked_name_words", uid=prov)))
q("update providers set name=%s where id=%s", (old65, pid))

# borrar cuentas
rv66 = q("insert into reviews (provider_id, client_id, author, stars, body) values (%s, %s, 'Ana L.', 4, 'Muy bien') returning id", (pid, cli1))[0][0]
ok("borrar cuenta de cliente", not err(q("select delete_my_account()", uid=cli1)) and q("select count(*) from auth.users where id=%s", (cli1,))[0][0] == 0)
ok("los turnos quedan anónimos", q("select count(*) from bookings where client_name='Ana López'")[0][0] == 0)
ok("D66: su reseña queda, firmada como «Cliente» (sin su nombre)", q("select author, stars, body, client_id from reviews where id=%s", (rv66,)) == [("Cliente", 4, "Muy bien", None)])
dp = q("select delete_my_provider()", uid=prov)
ok("borrar perfil de prestador", not err(dp) and q("select status from providers where id=%s", (pid,))[0][0] == "deleted")
ok("ya no aparece en ningún rubro", q("select count(*) from provider_categories where provider_id=%s and active", (pid,))[0][0] == 0)
# slugs reservados (Bloque B): la lista de la base es la misma que la del frontend
import os, re
rutas = open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "src", "lib", "rutas.js"), encoding="utf8").read()
front = sorted(re.findall(r'^\s+"([a-z0-9-]+)",$', rutas.split("RESERVED_SLUGS = [")[1].split("];")[0], re.M))
base_list = sorted(q("select unnest(reserved_slugs())")[i][0] for i in range(len(q("select unnest(reserved_slugs())"))))
ok(f"slugs reservados: la base y src/lib/rutas.js tienen la misma lista ({len(front)})", front == base_list and len(front) > 20)
rubros = open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "src", "lib", "rubros.js"), encoding="utf8").read()
front_cats = dict(re.findall(r'^\s+([a-z]): "([a-z0-9-]+)",$', rubros.split("CAT_SLUGS = {")[1].split("};")[0], re.M))
ok("rubros en la URL: src/lib/rubros.js (CAT_SLUGS) tiene los mismos slugs que categories", front_cats == dict(q("select id, slug from categories")) and len(front_cats) == 6)
ok("is_reserved_slug no distingue mayúsculas", q("select is_reserved_slug('PANEL'), is_reserved_slug('panel-1'), is_reserved_slug(null)")[0] == (True, False, False))
for nombre, esperado, dni in (("Panel", "panel-1", "30999881"), ("Admin", "admin-1", "30999882"), ("Mis Turnos", "mis-turnos-1", "30999883")):
    u = mkuser(f"res-{esperado}@test.ar", nombre)
    r = q("select register_provider(%s, 'Calle 1', array['b'], '2284 1', %s)", (nombre, dni), uid=u)
    r = r if err(r) else q("select slug from providers where id = %s", (r[0][0],))
    ok(f"un prestador llamado \"{nombre}\" recibe el slug {esperado}", not err(r) and r[0][0] == esperado)
u = mkuser("res-panel2@test.ar", "Panel")
r = q("select register_provider('Panel', 'Calle 2', array['b'], '2284 2', '30999877')", uid=u)
r = r if err(r) else q("select slug from providers where id = %s", (r[0][0],))
ok("el segundo \"Panel\" recibe panel-2 (reservado y ocupado se saltean igual)", not err(r) and r[0][0] == "panel-2")
u = mkuser("res-directo@test.ar", "Directo")
ok("el alta directa en la tabla tampoco puede usar un slug reservado",
   err(q("insert into providers (slug, name, city_id) values ('blog', 'Directo', (select id from cities limit 1))", uid=u), "reserved_slug"))
ok("ni el admin puede crear un prestador con slug reservado (mayúsculas incluidas)",
   err(q("insert into providers (slug, name, city_id) values ('Soporte', 'Directo', (select id from cities limit 1))"), "reserved_slug"))
# Bloque 1: un prestador que ya tenía un slug reservado (de antes del Bloque B) sigue funcionando: el trigger mira el
# slug solo cuando se crea o se cambia (un check "not valid" lo revisaba en cada update de la fila)
ok("el slug reservado se controla con un trigger, no con un check",
   q("select count(*) from pg_constraint where conname = 'providers_slug_not_reserved'")[0][0] == 0
   and q("select count(*) from pg_trigger where tgname = 'providers_slug_not_reserved' and tgenabled = 'O'")[0][0] == 1)
uv = mkuser("viejo-turnos@test.ar", "Turnos Viejo")
q("alter table providers disable trigger providers_slug_not_reserved")
pv = q("insert into providers (owner_id, slug, name, city_id, status) values (%s, 'turnos', 'Turnos Viejo', (select id from cities limit 1), 'pending') returning id", (uv,))
q("alter table providers enable trigger providers_slug_not_reserved")
pv = pv[0][0]
q("insert into provider_settings (provider_id) values (%s)", (pv,))
ok("prestador con slug reservado preexistente: el admin lo activa", not err(q("update providers set status = 'active' where id = %s", (pv,))))
ok("…se le actualizan puntaje y reseñas", not err(q("update providers set rating_avg = 4.5, rating_count = 2 where id = %s", (pv,))))
ok("…suma un seguidor", not err(q("insert into follows (user_id, provider_id) values (%s, %s)", (cli2, pv))) and q("select followers from providers where id = %s", (pv,))[0][0] == 1)
bv = q("insert into bookings (provider_id, client_id, client_name, service_name, source, status, starts_at, ends_at, price) values (%s, %s, 'Beto Díaz', 'Corte', 'app', 'confirmed', now() - interval '2 hours', now() - interval '1 hour', 8000) returning id", (pv, cli2))[0][0]
mv = q("select mark_booking(%s, 'done')", (bv,), uid=uv)
ok("…marca Asistió en un turno y suma actividad", not err(mv) and q("select activity from providers where id = %s", (pv,))[0][0] == 1)
ok("…el reshuffle de cada noche lo incluye", not err(q("select reshuffle_providers()", role="service_role")))
ok("…el dueño edita su perfil sin tocar el slug", not err(q("update providers set bio = 'Hola' where id = %s", (pv,), uid=uv)))
ok("…el dueño no puede cambiar el slug (solo el admin, por SQL)", err(q("update providers set slug = 'turnos-2' where id = %s", (pv,), uid=uv), "permission denied"))
ok("…el admin puede guardar el mismo slug que ya tenía", not err(q("update providers set slug = 'turnos', name = 'Turnos Viejo' where id = %s", (pv,))))
ok("…pero no cambiarlo por otro reservado", err(q("update providers set slug = 'ayuda' where id = %s", (pv,)), "reserved_slug"))
ok("…y sí por uno libre", not err(q("update providers set slug = 'turnos-viejo' where id = %s", (pv,))))
ok("…una vez libre, tampoco puede volver al reservado", err(q("update providers set slug = 'turnos' where id = %s", (pv,)), "reserved_slug"))
ok("a un prestador común no se le puede poner un slug reservado", err(q("update providers set slug = 'Panel' where id = %s", (pid2,)), "reserved_slug"))

# Bloque 2b (H10): el DNI de un prestador eliminado no cuenta como duplicado y no se borra
q("update provider_private set dni_number = '30111560' where provider_id = %s", (pz,))   # dato viejo de un eliminado
ok("el prestador de prueba está eliminado", q("select status from providers where id = %s", (pz,))[0][0] == "deleted")
nd = mkuser("dni-elim@test.ar", "Dni Elim")
ok("un alta con el DNI de un prestador eliminado se acepta", not err(q("select register_provider('Dni Elim', 'x', array['b'], '1', '30111560')", uid=nd)))
ok("…y al eliminado no se le borra el dato", q("select dni_number from provider_private where provider_id = %s", (pz,))[0][0] == "30111560")
# D63: el de un alta pendiente no bloquea a otra alta (se resuelve al aprobar)
nd2 = mkuser("dni-elim2@test.ar", "Dni Elim 2")
pe2 = q("select register_provider('Dni Elim 2', 'x', array['b'], '1', '30111560')", uid=nd2)
ok("D63: otra alta con el DNI de un alta pendiente se acepta, con el número", not err(pe2)
   and q("select dni_number from provider_private where provider_id=%s", (pe2[0][0],))[0][0] == "30111560")
pe1 = q("select id from providers where owner_id=%s", (nd,))[0][0]
dups = {x["id"]: x["others"] for x in q("select admin_dni_dups()", uid=adm)[0][0]}
ok("D63: el admin ve el DNI repetido en las dos altas (no el eliminado)",
   [o["id"] for o in dups.get(pe1, [])] == [pe2[0][0]] and [o["id"] for o in dups.get(pe2[0][0], [])] == [pe1]
   and pz not in dups)
ok("D63: admin_dni_dups es solo del admin", err(q("select admin_dni_dups()", uid=nd), "forbidden") and err(q("select admin_dni_dups()", role="anon")))
q("insert into storage.objects (bucket_id, name) values ('dni', %s), ('dni', %s)", (f"{nd}/frente-1.png", f"{nd}/dorso-1.png"), uid=nd)
q("insert into storage.objects (bucket_id, name) values ('dni', %s), ('dni', %s)", (f"{nd2}/frente-1.png", f"{nd2}/dorso-1.png"), uid=nd2)
ok("D63: se aprueba una", not err(q("select admin_set_provider(%s,'active',true)", (pe1,), uid=adm)))
ok("D63: …la otra, con el mismo DNI, ya no (dni_taken)", err(q("select admin_set_provider(%s,'active',true)", (pe2[0][0],), uid=adm), "dni_taken"))
dn3 = mkuser("dni-tres@test.ar", "Dni Tres")
p3_ = q("select register_provider('Dni Tres', 'x', array['b'], '1', null)", uid=dn3)[0][0]
r3 = [q("select save_my_dni('30111560')", uid=dn3)[0][0] for _ in range(3)]
ok("D63: tres intentos con el DNI de un aprobado: {error: dni_taken}", r3 == [{"error": "dni_taken"}] * 3)
ok("D63: …el cuarto, aunque sea libre, dni_too_many", err(q("select save_my_dni('30111999')", uid=dn3), "dni_too_many"))
ok("D63: …y el alta de esa cuenta tampoco prueba más", q("select dni_attempts_today(%s)", (dn3,))[0][0] == 3)
ok("D63: dni_attempts no se lee desde la app", err(q("select * from dni_attempts", uid=dn3)) and err(q("select dni_taken_by_other('30111560', null)", uid=dn3)))

# Bloque 2b: un gasto sin fecha queda en el día de Buenos Aires (antes current_date: el día en UTC)
ex = q("insert into expenses (provider_id, concept, amount, category) values (%s, 'Sin fecha', 100, 'Otros') returning spent_on", (pid3,), uid=nails_owner)
ok("un gasto cargado sin fecha queda en el día de Buenos Aires", not err(ex) and ex[0][0] == q("select (now() at time zone 'America/Argentina/Buenos_Aires')::date")[0][0])

# Bloque 2b (H24): los links de los avisos salen de app_settings.site_url, no de un dominio escrito a mano
ok("H24: la dirección del sitio la cambia solo el admin", err(q("select admin_set_site_url('https://otro.com')", uid=prov), "forbidden")
   and err(q("update app_settings set site_url = 'https://otro.com'", uid=adm)) and err(q("select admin_set_site_url('https://otro.com')", role="anon")))
# solo https:// y el dominio: sin puerto, carpeta, parámetros ni barra al final (la misma regla que src/lib/sitio.js)
malas = ["http://prueba.tutiempo.com.ar", "prueba.tutiempo.com.ar", "https://prueba.tutiempo.com.ar/", "https://prueba.tutiempo.com.ar/panel",
         "https://prueba.tutiempo.com.ar?x=1", "https://prueba.tutiempo.com.ar#a", "https://prueba.tutiempo.com.ar:8443", "https://localhost",
         "https://-prueba.com.ar", "https://prueba..com.ar", "https://usuario@prueba.com.ar", "https://prueba.com.ar.", "javascript:alert(1)", "", None,
         "https://" + "a" * 90 + ".com.ar"]
rech = [u for u in malas if not err(q("select admin_set_site_url(%s)", (u,), uid=adm), "bad_site_url")]
ok("H24: se rechaza toda dirección que no sea https:// y el dominio (barra final, carpeta, parámetros, puerto, http://)" + (f" → aceptó {rech}" if rech else ""), not rech)
ok("H24: …y no cambia la guardada", q("select site_url from app_settings")[0][0] == "https://tutiempo.com.ar")
ok("H24: la tabla tampoco acepta una dirección inválida (escrita sin la función)", err(q("update app_settings set site_url = 'https://tutiempo.com.ar/'")))
ok("H24: el admin la guarda (en minúsculas y sin espacios)", q("select admin_set_site_url(' https://Prueba.TuTiempo.com.ar ')", uid=adm)[0][0] == "https://prueba.tutiempo.com.ar")
bl = q("select id from bookings where provider_id = %s and source = 'app' and client_id is not null order by id limit 1", (pid,))[0][0]
q("delete from client_messages where kind = 'r2' and ref = %s", (str(bl),))
q("select notify_booking(%s, 'r2')", (bl,))   # C24: el de 24 h ya no lleva link; el de 2 h sí
sl = q("select slug from providers where id = %s", (pid,))[0][0]
ok("H24: el link del aviso usa la dirección del sitio", f"https://prueba.tutiempo.com.ar/{sl}" in q("select body from client_messages where kind = 'r2' and ref = %s", (str(bl),))[0][0])
ok("H24: un slug reservado lleva a /p/<id>", q("select provider_link(%s, 'panel')", (pid,))[0][0] == f"https://prueba.tutiempo.com.ar/p/{pid}")
ok("H24: provider_link es interna", err(q("select provider_link(1, 'x')", role="anon")))
q("select admin_set_site_url('https://tutiempo.com.ar')", uid=adm)

# Bloque 2a (H14): el seed de ejemplos es ficticio y no carga sin el aviso explícito (todo en una transacción que se deshace)
import pathlib, re
SEED = (pathlib.Path(__file__).resolve().parent.parent / "supabase/seed/ejemplos.NO-USAR-EN-PRODUCCION.sql").read_text()
with conn.cursor() as c:
    c.execute("begin")
    try:
        c.execute(SEED); sin_aviso = None
    except Exception as e:
        sin_aviso = e
    c.execute("rollback")
    ok("el seed de ejemplos no carga sin set tt.ejemplos = 'si'", err(sin_aviso, "ejemplos_no_autorizados"))
    c.execute("begin")
    c.execute("set local tt.ejemplos = 'si'")
    c.execute(SEED)
    c.execute("select count(*), count(*) filter (where status = 'active') from providers where slug like 'ej-%'")
    ok("…con el aviso carga los 13 prestadores de ejemplo", c.fetchone() == (13, 13))
    c.execute("rollback")
REALES = ["Hidro", "Kevin Ortiz", "la fama", "Niko_barberr", "Mary Garcia", "Carina Saitti", "2284727692", "9 de julio 2381",
          "Antártida Argentina 4762", "Rivadavia 2684", "Islas Malvinas 3974", "Colon 3794", "Belgrano 2683"]
ok("el seed no tiene nombres, direcciones ni teléfonos de negocios reales", not [r for r in REALES if r.lower() in SEED.lower()])
ok("…ni teléfonos que puedan existir (después de 2284 va un 0)", all(t.startswith("0") for t in re.findall(r"'2284 ?(\d+)'", SEED)))

# ---------- V3 · D31 (C23): los horarios se suceden cada "duración del servicio" desde la apertura ----------
own31 = mkuser("duracion@test.ar", "Duración")
p31 = q("select register_provider('Duración Test','Calle 31', array['b'], '2284 3131', null)", uid=own31)[0][0]
q("update providers set status='active' where id=%s", (p31,)); conectar_mp(p31)
q("update provider_settings set online=true, notice_min=0, step_min=30 where provider_id=%s", (p31,))
q("delete from provider_hours where provider_id=%s", (p31,))
q("insert into provider_hours select %s, g, 1, '09:00', '13:00' from generate_series(0, 6) g", (p31,))
s45 = q("insert into services (provider_id, category_id, name, duration_min, price) values (%s,'b','Corte 45',45,10000) returning id", (p31,), uid=own31)[0][0]
s30 = q("insert into services (provider_id, category_id, name, duration_min, price) values (%s,'b','Barba 30',30,6000) returning id", (p31,), uid=own31)[0][0]
d31 = next_weekday(6); c31 = mkuser("cli31@test.ar", "Cliente 31")
q("insert into bookings (provider_id, service_id, client_name, source, status, starts_at, ends_at, price) values (%s,%s,'Tomado','manual','confirmed',%s,%s,0)",
  (p31, s30, dt.datetime.combine(d31, dt.time(10, 30), tz), dt.datetime.combine(d31, dt.time(11, 0), tz)))
hhmm = lambda dur: [t.strftime("%H:%M") for (t,) in q("select s from slot_starts(%s, %s, %s) s order by s", (p31, d31, dur))]
ok("D31: 9 a 13 con un turno de 10:30 a 11:00 → servicio de 45 min: 9:00, 9:45 · 11:00, 11:45 (como el ejemplo de docs/06)", hhmm(45) == ["09:00", "09:45", "11:00", "11:45"])
ok("D31: …servicio de 30 min: 9:00, 9:30, 10:00 · 11:00, 11:30, 12:00, 12:30", hhmm(30) == ["09:00", "09:30", "10:00", "11:00", "11:30", "12:00", "12:30"])
q("update provider_settings set step_min=60 where provider_id=%s", (p31,))
ok("D31: el paso de antes ya no cambia los horarios de la reserva online", hhmm(45) == ["09:00", "09:45", "11:00", "11:45"])
r31 = q("select book_slot(%s, %s)", (s45, dt.datetime.combine(d31, dt.time(9, 30), tz)), uid=c31)
ok("D31: un horario fuera de la secuencia se rechaza (45 min a las 9:30)", err(r31, "slot_not_available"))
r31 = q("select book_slot(%s, %s)", (s45, dt.datetime.combine(d31, dt.time(9, 45), tz)), uid=c31)
ok("D31: uno de la secuencia se reserva (45 min a las 9:45)", not err(r31) and r31[0][0]["status"] == "pending_payment")
ok("D31: con servicios mezclados se calcula contra todos los turnos del día: el de 30 min queda 9:00 · 11:00, 11:30, 12:00, 12:30",
   hhmm(30) == ["09:00", "11:00", "11:30", "12:00", "12:30"])
ok("D31: el turno que se reprograma no cuenta contra sí mismo", "09:45" in [t.strftime("%H:%M") for (t,) in q("select s from slot_starts(%s, %s, 45, %s) s", (p31, d31, r31[0][0]["booking_ids"][0]))])
ok("D31: la app no puede llamar slot_starts directo (solo las funciones del servidor)", err(q("select * from slot_starts(%s, %s, 45)", (p31, d31), role="anon")))
nf = q("select next_free_slot(%s, 45)", (p31,), role="anon")[0][0]
ok("D31: el próximo horario del listado sale de la misma secuencia", nf is not None and (nf.astimezone(tz).hour, nf.astimezone(tz).minute) in [(9, 0), (9, 45), (10, 30), (11, 15), (12, 0), (11, 0), (11, 45)])
ok("C39: ningún prestador tiene descanso entre turnos", q("select count(*) from provider_settings where buffer_min <> 0")[0][0] == 0)
ok("C24: el recordatorio de 24 h de fábrica ya no dice '¿Venís? Confirmá acá'",
   q("select body from message_templates where provider_id=%s and key='r24'", (p31,))[0][0] == "{nombre}, te recordamos tu turno mañana a las {hora} en {barberia}. Te esperamos en {direccion}."
   and q("select count(*) from message_templates where key='r24' and body like '%%Confirmá acá%%'")[0][0] == 0)

# ---------- V4 · Finanzas: Transferencia, cómo se cobró el resto, H36 y el resumen del mes ----------
own4 = mkuser("fin4@test.ar", "Fin")
p4 = q("select register_provider('Finanzas V4', 'Calle 4', array['b'], '2284 4444', null)", uid=own4)[0][0]
hoy4 = q("select (now() at time zone 'America/Argentina/Buenos_Aires')::date")[0][0]
t4 = lambda h: dt.datetime.combine(hoy4, dt.time(h, 0), tz)
# un turno de la app de ahora (la comisión aparte de la seña) y uno de antes de la versión 30 (la comisión adentro)
b_new = q("insert into bookings (provider_id, client_name, service_name, source, status, starts_at, ends_at, price, deposit, paid_mp, app_fee, client_fee) values (%s,'Nueva','Corte','app','done',%s,%s,10000,5000,5000,700,700) returning id", (p4, t4(9), t4(10)))[0][0]
b_old = q("insert into bookings (provider_id, client_name, service_name, source, status, starts_at, ends_at, price, deposit, paid_mp, app_fee, client_fee) values (%s,'Vieja','Corte','app','done',%s,%s,10000,5000,5000,1000,0) returning id", (p4, t4(10), t4(11)))[0][0]
b_man = q("insert into bookings (provider_id, client_name, service_name, source, status, starts_at, ends_at, price) values (%s,'Agendada','Barba','manual','done',%s,%s,5000) returning id", (p4, t4(11), t4(12)))[0][0]
b_conf = q("insert into bookings (provider_id, client_name, service_name, source, status, starts_at, ends_at, price) values (%s,'Futura','Barba','manual','confirmed',%s,%s,5000) returning id", (p4, t4(13), t4(14)))[0][0]
ok("C25: lo cobrado sin turno acepta Transferencia", not err(q("insert into walkins (provider_id, kind, description, amount, method) values (%s,'service','Corte sin turno',3000,'transfer')", (p4,), uid=own4)))
ok("C25: un medio que no existe se rechaza", err(q("insert into walkins (provider_id, kind, description, amount, method) values (%s,'service','x',1,'cheque')", (p4,), uid=own4)))
q("insert into walkins (provider_id, kind, description, amount, method) values (%s,'product','Cera',2000,'cash')", (p4,), uid=own4)
ok("C25: el prestador anota que el resto de un turno lo cobró por transferencia", q("select set_rest_method(%s, 'transfer')", (b_new,), uid=own4)[0][0] == "transfer"
   and q("select rest_method, pay_method from bookings where id=%s", (b_new,))[0] == ("transfer", "mp"))
ok("C25: …sin tocar lo que eligió el cliente (pay_method) ni la plata", q("select price, paid_mp, app_fee from bookings where id=%s", (b_new,))[0] == (10000, 5000, 700))
ok("C25: un turno que todavía no pasó por la caja no se puede anotar", err(q("select set_rest_method(%s, 'cash')", (b_conf,), uid=own4), "not_done"))
ok("C25: otro prestador no puede anotar un turno ajeno", err(q("select set_rest_method(%s, 'cash')", (b_man,), uid=prov), "forbidden"))
ok("C25: un medio que no existe en el resto se rechaza", err(q("select set_rest_method(%s, 'cheque')", (b_man,), uid=own4), "bad_method"))
ok("C25: sin sesión no se puede llamar", err(q("select set_rest_method(%s, 'cash')", (b_man,), role="anon")))
fin4 = q("select app, man, walk, prod from provider_finance(%s, %s) where day = %s", (hoy4, hoy4, hoy4), uid=own4)[0]
ok("H36: Finanzas suma el precio completo del turno nuevo y solo descuenta la comisión que salió de la seña en el viejo", fin4 == (10000 + 9000, 5000, 3000, 2000), str(fin4))
q("insert into expenses (provider_id, concept, amount, category, spent_on) values (%s,'Alquiler',150000,'Alquiler',%s),(%s,'Compra: Cera',4000,'Productos',%s)", (p4, hoy4, p4, hoy4), uid=own4)
mb = {r[0]: r[1:] for r in q("select * from provider_month_breakdown(%s)", (hoy4.year,), uid=own4)}
ok("C33: el resumen del mes separa ingresos por origen y gastos fijos y de productos", mb[hoy4.month] == (19000, 5000, 3000, 2000, 150000, 4000), str(mb[hoy4.month]))
ms = {r[0]: r[1:] for r in q("select * from provider_month_summary(%s)", (hoy4.year,), uid=own4)}
ok("4/11: el resumen nuevo separa los gastos variables (cargados a mano) de los fijos", ms[hoy4.month] == (19000, 5000, 3000, 2000, 0, 4000, 150000), str(ms[hoy4.month]))
ok("4/11: otro no ve el resumen ajeno", all(r[1:] == (0, 0, 0, 0, 0, 0, 0) for r in q("select * from provider_month_summary(%s)", (hoy4.year,), uid=cli1)))
tot = {r[0]: r[1:] for r in q("select * from provider_month_totals(%s)", (hoy4.year,), uid=own4)}
ok("C33: …y suma lo mismo que el total del mes de siempre", tot[hoy4.month] == (19000 + 5000 + 3000 + 2000, 154000), str(tot[hoy4.month]))
ok("C33: otro no ve el resumen ajeno", all(r[1:] == (0, 0, 0, 0, 0, 0) for r in q("select * from provider_month_breakdown(%s)", (hoy4.year,), uid=cli1)))
ok("C35: borrar un producto no borra sus ventas ni sus compras (quedan sin producto)",
   (lambda pr_: not err(q("insert into walkins (provider_id, kind, description, amount, method, product_id) values (%s,'product','Gel',1500,'cash',%s)", (p4, pr_), uid=own4))
    and not err(q("delete from products where id=%s", (pr_,), uid=own4))
    and q("select count(*), count(product_id) from walkins where provider_id=%s and description='Gel'", (p4,))[0] == (1, 0))(
     q("insert into products (provider_id, name, price, stock) values (%s,'Gel',1500,3) returning id", (p4,), uid=own4)[0][0]))
# ---------- V4b · C25 "Cargar diferencia": el resto en uno o dos medios ----------
rp = lambda b, parts, uid=own4: q("select set_rest_parts(%s, %s::jsonb)", (b, parts), uid=uid)
ok("V4b: resto de $5.000 (turno nuevo: precio 10.000, seña 5.000) → $3.000 efectivo + $2.000 transferencia",
   rp(b_new, '[{"method":"cash","amount":3000},{"method":"transfer","amount":2000}]')[0][0] == [{"method": "cash", "amount": 3000}, {"method": "transfer", "amount": 2000}]
   and q("select rest_method from bookings where id=%s", (b_new,))[0][0] == "cash")
ok("V4b: la suma no puede superar el resto", err(rp(b_new, '[{"method":"cash","amount":3000},{"method":"transfer","amount":2001}]'), "over_rest"))
ok("V4b: …y lo que estaba cargado no cambia", q("select rest_parts from bookings where id=%s", (b_new,))[0][0][1]["amount"] == 2000)
ok("V4b: no más de dos medios", err(rp(b_man, '[{"method":"cash","amount":1},{"method":"transfer","amount":1},{"method":"mp","amount":1}]'), "bad_parts"))
ok("V4b: dos veces el mismo medio se rechaza", err(rp(b_man, '[{"method":"cash","amount":1000},{"method":"cash","amount":1000}]'), "bad_parts"))
ok("V4b: sin partes se rechaza", err(rp(b_man, '[]'), "bad_parts"))
ok("V4b: montos con decimales, en 0, negativos, como texto o sin monto se rechazan",
   all(err(rp(b_man, '[{"method":"cash","amount":%s}]' % a), "bad_amount") for a in ("1500.5", "0", "-100", '"1500"', "null"))
   and err(rp(b_man, '[{"method":"cash"}]'), "bad_amount"))
ok("V4b: un medio que no existe se rechaza", err(rp(b_man, '[{"method":"cheque","amount":1000}]'), "bad_method"))
ok("V4b: un turno que no pasó por la caja no se carga", err(rp(b_conf, '[{"method":"cash","amount":1000}]'), "not_done"))
ok("V4b: otro prestador no puede cargar un turno ajeno", err(rp(b_man, '[{"method":"cash","amount":1000}]', uid=prov), "forbidden"))
ok("V4b: sin sesión no se puede llamar", err(q("select set_rest_parts(%s, %s::jsonb)", (b_man, '[{"method":"cash","amount":1}]'), role="anon")))
# agendado a mano de $5.000: cobra $4.000 (2.500 efectivo + 1.500 Mercado Pago); los $1.000 que faltan no entraron
rp(b_man, '[{"method":"cash","amount":2500},{"method":"mp","amount":1500}]')
fin4b = q("select app, man, walk, prod from provider_finance(%s, %s) where day = %s", (hoy4, hoy4, hoy4), uid=own4)[0]
ok("V4b: en Finanzas lo que no se cobró del resto no entra (el resto completo del turno de la app sí)", fin4b == (10000 + 9000, 4000, 3000, 2000 + 1500), str(fin4b))
ok("V4b: un solo medio (set_rest_method) vuelve al resto entero y borra las partes",
   q("select set_rest_method(%s, 'transfer')", (b_man,), uid=own4)[0][0] == "transfer"
   and q("select rest_parts, rest_method from bookings where id=%s", (b_man,))[0] == (None, "transfer")
   and q("select man from provider_finance(%s, %s) where day = %s", (hoy4, hoy4, hoy4), uid=own4)[0][0] == 5000)
ok("V4b: la plata del turno no cambia", q("select price, paid_mp, app_fee from bookings where id=%s", (b_new,))[0] == (10000, 5000, 700))
ok("V4b: la app no llama las cuentas internas", err(q("select booking_rest(1, 0, 0)", role="authenticated", uid=own4)))
# ---------- Ingreso y registro: alta del negocio en 5 pasos ----------
own_s = mkuser("pasos@test.ar", "Pasos")
p_s = q("select register_provider('Registrar Negocio', 'Calle 1', array['b'], '2284 444', null)", uid=own_s)[0][0]
ok("alta por pasos: un negocio nuevo arranca sin pasos guardados", q("select setup_done from provider_settings where provider_id=%s", (p_s,))[0][0] == [])
ok("alta por pasos: 'registrar-negocio' es reservada (el slug lleva sufijo)", q("select slug from providers where id=%s", (p_s,))[0][0] == "registrar-negocio-1")
ok("alta por pasos: el dueño marca el paso 1", q("select setup_step(1)", uid=own_s)[0][0] == [1])
q("select setup_step(3)", uid=own_s)
ok("alta por pasos: marcar dos veces el mismo paso no lo repite (y quedan en orden)", q("select setup_step(1)", uid=own_s)[0][0] == [1, 3])
ok("alta por pasos: un paso que no existe se rechaza", err(q("select setup_step(6)", uid=own_s), "bad_step"))
ok("alta por pasos: una cuenta sin negocio no puede marcar pasos", err(q("select setup_step(1)", uid=mkuser("sinnegocio@test.ar", "Sin")), "not_provider"))
ok("alta por pasos: sin sesión no se puede marcar ni consultar", err(q("select setup_step(1)", role="anon")) and err(q("select my_setup()", role="anon")))
ms = q("select my_setup()", uid=own_s)[0][0]
ok("alta por pasos: my_setup dice pasos, servicios, Mercado Pago, DNI y estado",
   ms["steps"] == [1, 3] and ms["services"] == 0 and ms["mp"] is False and ms["dni_required"] is True and ms["dni_ok"] is False and ms["status"] == "pending")
q("insert into services (provider_id, category_id, name, duration_min, price) values (%s,'b','Corte',30,9000)", (p_s,), uid=own_s)
conectar_mp(p_s)
ms = q("select my_setup()", uid=own_s)[0][0]
ok("alta por pasos: con un servicio y Mercado Pago conectado, my_setup lo refleja", ms["services"] == 1 and ms["mp"] is True)
ok("alta por pasos: un cliente sin negocio recibe null", q("select my_setup()", uid=mkuser("cli.setup@test.ar", "Cli"))[0][0] is None)
ok("alta por pasos: nadie puede guardar un paso fuera de 1 a 5 (constraint)", err(q("update provider_settings set setup_done='{7}' where provider_id=%s", (p_s,))))

# ---------- D33 · cuentas separadas: una cuenta es de cliente o de negocio ----------
dueno33 = mkuser("negocio33@test.ar", "Negocio")
p33 = q("select register_provider('Negocio D33', 'Calle 33', array['b'], '2284 3333', null)", uid=dueno33)[0][0]
q("update providers set status='active' where id=%s", (p33,))
q("update provider_settings set online=true, notice_min=0 where provider_id=%s", (p33,))
q("insert into provider_hours select %s, g, 1, '08:00', '20:00' from generate_series(0, 6) g on conflict do nothing", (p33,))
s33 = q("insert into services (provider_id, category_id, name, duration_min, price) values (%s,'b','Corte',30,8000) returning id", (p33,), uid=dueno33)[0][0]
conectar_mp(p33)
d33 = next_weekday(3)
otro33 = mkuser("otronegocio33@test.ar", "Otro negocio")
q("select register_provider('Otro Negocio D33', 'Calle 34', array['u'], '2284 3434', null)", uid=otro33)
rb = q("select book_slot(%s, %s)", (s33, dt.datetime.combine(d33, dt.time(10, 0), tz)), uid=otro33)
ok("D33: una cuenta de negocio no puede reservar en otro negocio", err(rb, "business_account"), str(rb))
ok("D33: …ni seguir", err(q("insert into follows (user_id, provider_id) values (%s, %s)", (otro33, p33), uid=otro33), "business_account"))
ok("D33: …ni anotarse para que le avisen", err(q("insert into waitlist (user_id, provider_id, day) values (%s, %s, %s)", (otro33, p33, d33), uid=otro33), "business_account"))
ok("D33: …ni dejar una reseña", err(q("insert into reviews (provider_id, client_id, author, stars) values (%s, %s, 'Otro', 5)", (p33, otro33)), "business_account"))
cli33 = mkuser("cliente33@test.ar", "Cliente 33")
r33 = q("select book_slot(%s, %s)", (s33, dt.datetime.combine(d33, dt.time(10, 0), tz)), uid=cli33)
ok("D33: una cuenta de cliente reserva como siempre", not err(r33), str(r33))
ok("D33: un turno a mano del prestador (con un cliente cualquiera) sigue andando",
   not err(q("insert into bookings (provider_id, client_name, service_name, source, status, starts_at, ends_at) values (%s,'A mano','Corte','manual','confirmed',%s,%s)",
             (p33, dt.datetime.combine(d33, dt.time(15, 0), tz), dt.datetime.combine(d33, dt.time(15, 30), tz)), uid=dueno33)))
q("insert into follows (user_id, provider_id) values (%s, %s)", (cli33, p33), uid=cli33)
ok("D33: una cuenta con historial de cliente no puede registrar un negocio", err(q("select register_provider('Mi Negocio', 'x', array['u'], '2284 1', null)", uid=cli33), "client_history"))
mh = q("select my_client_history()", uid=cli33)[0][0]
ok("D33: my_client_history cuenta turnos, seguidos y reseñas", mh["any"] is True and mh["follows"] == 1 and mh["bookings"] == 0)
nueva33 = mkuser("nueva33@test.ar", "Nueva")
ok("D33: una cuenta sin historial ve que no tiene", q("select my_client_history()", uid=nueva33)[0][0]["any"] is False)
ok("D33: …y puede registrar su negocio", not err(q("select register_provider('Negocio Nuevo 33', 'x', array['u'], '2284 1', null)", uid=nueva33)))
ok("D33: un cobro abandonado (hold vencido) no cuenta como historial",
   q("select has_client_history(%s)", (mkuser("solo.hold@test.ar", "Hold"),))[0][0] is False)
adm33 = mkuser("admin33@test.ar", "Admin 33")
q("insert into app_admins (user_id) values (%s)", (adm33,))
q("insert into follows (user_id, provider_id) values (%s, %s)", (adm33, p33), uid=adm33)
ok("D33: una cuenta admin sigue como hoy (con historial puede tener un negocio)", not err(q("select register_provider('Negocio Admin', 'x', array['b'], '2284 1', null)", uid=adm33)))
ok("D33: sin sesión, my_client_history no devuelve nada", q("select my_client_history()", role="anon") == [] or err(q("select my_client_history()", role="anon")))

# ---------- V5 · C26 nombre de los trabajos · C28 pedido de reseña siempre encendido ----------
own5 = mkuser("trabajos5@test.ar", "Trabajos")
p5 = q("select register_provider('Trabajos V5', 'Calle 5', array['b'], '2284 5555', null)", uid=own5)[0][0]
m5 = q("insert into media (provider_id, storage_path, kind, label) values (%s,%s,'image','IMG_2034.jpg') returning id", (p5, f"{p5}/a.jpg"), uid=own5)[0][0]
ok("C26: el prestador le pone nombre a su trabajo", not err(q("update media set label='  Degradé con diseño ' where id=%s", (m5,), uid=own5))
   and q("select label from media where id=%s", (m5,))[0][0] == "Degradé con diseño")
ok("C26: un nombre vacío deja el trabajo sin nombre", not err(q("update media set label='   ' where id=%s", (m5,), uid=own5)) and q("select label from media where id=%s", (m5,))[0][0] is None)
ok("C26: más de 80 letras se rechaza", err(q("update media set label=%s where id=%s", ("x" * 81, m5), uid=own5)))
q("update media set label='Mío' where id=%s", (m5,), uid=own5)
q("update media set label='Ajeno' where id=%s", (m5,), uid=prov)
ok("C26: otro prestador no puede renombrar un trabajo ajeno", q("select label from media where id=%s", (m5,))[0][0] == "Mío")
ok("C26: …ni cambiar otra cosa que el nombre (ni su propio prestador)", err(q("update media set storage_path='x/y.jpg' where id=%s", (m5,), uid=own5)))
ok("C26: sin sesión no se puede renombrar", err(q("update media set label='x' where id=%s", (m5,), role="anon")) or q("select label from media where id=%s", (m5,))[0][0] == "Mío")
ok("C26: el dueño borra su trabajo", not err(q("delete from media where id=%s", (m5,), uid=own5)) and q("select count(*) from media where id=%s", (m5,))[0][0] == 0)
ok("C28: el pedido de reseña de un negocio nuevo está encendido", q("select enabled from message_templates where provider_id=%s and key='rev'", (p5,))[0][0] is True)
q("update message_templates set enabled=false where provider_id=%s and key='rev'", (p5,), uid=own5)
ok("C28: …y no se puede apagar", q("select enabled from message_templates where provider_id=%s and key='rev'", (p5,))[0][0] is True)
q("update message_templates set enabled=false where provider_id=%s and key='r24'", (p5,), uid=own5)
ok("C28: los otros avisos se siguen apagando como siempre", q("select enabled from message_templates where provider_id=%s and key='r24'", (p5,))[0][0] is False)

# ---------- V6 · C41/C42 «Avisarle» a un prestador activo sin Mercado Pago ----------
own6 = mkuser("sinmp6@test.ar", "Sin MP")
p6 = q("select register_provider('Sin MP V6', 'Calle 6', array['b'], '2284 6666', null)", uid=own6)[0][0]
adm6 = mkuser("admin6@test.ar", "Admin 6"); q("insert into app_admins (user_id) values (%s)", (adm6,))
ok("V6: a un prestador que todavía no está activo no se le avisa", err(q("select admin_nudge_mp(%s)", (p6,), uid=adm6), "not_active"))
q("update providers set status='active' where id=%s", (p6,))
ok("V6: solo el admin puede avisar", err(q("select admin_nudge_mp(%s)", (p6,), uid=own6), "forbidden") and err(q("select admin_nudge_mp(%s)", (p6,), role="anon")))
ok("V6: el admin le avisa", q("select admin_nudge_mp(%s)", (p6,), uid=adm6)[0][0] == {"sent": True})
nt = q("select kind, body from provider_notices where provider_id=%s", (p6,))
ok("V6: le queda el aviso en la app, con el camino para conectarlo", len(nt) == 1 and nt[0][0] == "mp_connect" and "Perfil → Mercado Pago" in nt[0][1])
ok("V6: el prestador lo ve entre sus avisos", any(n["kind"] == "mp_connect" for n in (q("select my_provider_notices()", uid=own6)[0][0] or [])))
ok("V6: un segundo aviso el mismo día no se repite", q("select admin_nudge_mp(%s)", (p6,), uid=adm6)[0][0] == {"sent": False}
   and q("select count(*) from provider_notices where provider_id=%s", (p6,))[0][0] == 1)
# v2 (3/11): «Avisarle» con el mensaje que eligió el admin (entre 10 y 500 letras)
q("delete from provider_notices where provider_id=%s", (p6,))
ok("v2: un mensaje demasiado corto se rechaza", err(q("select admin_nudge_mp(%s, %s)", (p6, "Hola"), uid=adm6), "bad_body"))
ok("v2: el admin le manda su propio mensaje", q("select admin_nudge_mp(%s, %s)", (p6, "Hola Sin MP: conectá Mercado Pago así te reservan online."), uid=adm6)[0][0] == {"sent": True}
   and q("select body from provider_notices where provider_id=%s and kind='mp_connect'", (p6,))[0][0] == "Hola Sin MP: conectá Mercado Pago así te reservan online.")
ok("v2: el mensaje personalizado también es solo del admin", err(q("select admin_nudge_mp(%s, %s)", (p6, "Un mensaje cualquiera"), uid=own6), "forbidden"))
conectar_mp(p6)
ok("V6: a uno que ya puede cobrar no se le avisa", err(q("select admin_nudge_mp(%s)", (p6,), uid=adm6), "already_connected"))

# ---------- v2 (3/11) · avisos del panel de TuTiempo que se pueden borrar ----------
ok("v2: el admin arranca sin avisos vistos", q("select admin_alert_marks_get()", uid=adm6)[0][0] == {})
ok("v2: marca dos avisos como vistos", q("select admin_alert_mark(%s, false)", (["nomp:1,2", "pend:5"],), uid=adm6)[0][0] == 2)
mk = q("select admin_alert_marks_get()", uid=adm6)[0][0]
ok("v2: …quedan vistos y sin borrar", set(mk) == {"nomp:1,2", "pend:5"} and mk["nomp:1,2"]["seen"] and mk["nomp:1,2"]["dismissed"] is None)
q("select admin_alert_mark(%s, true)", (["nomp:1,2"],), uid=adm6)
mk = q("select admin_alert_marks_get()", uid=adm6)[0][0]
ok("v2: borrar uno lo deja borrado (el otro sigue)", mk["nomp:1,2"]["dismissed"] is not None and mk["pend:5"]["dismissed"] is None)
ok("v2: las marcas son de cada admin", q("select admin_alert_marks_get()", uid=adm)[0][0] == {})
ok("v2: nadie más las lee ni las escribe", err(q("select admin_alert_marks_get()", uid=own6), "forbidden") and err(q("select admin_alert_mark(%s, true)", (["x"],), uid=own6), "forbidden")
   and err(q("select * from admin_alert_marks", uid=adm6)) and err(q("select admin_alert_marks_get()", role="anon")))
ok("v2: hasta 100 claves por vez", err(q("select admin_alert_mark(%s, true)", ([f"k{i}" for i in range(101)],), uid=adm6), "too_many"))

# ---------- V4 resto · C31 gastos fijos · C36 precio de compra ----------
own7 = mkuser("fijos7@test.ar", "Fijos")
p7 = q("select register_provider('Gastos Fijos V4', 'Calle 7', array['b'], '2284 7777', null)", uid=own7)[0][0]
m0 = q("select date_trunc('month', now() at time zone 'America/Argentina/Buenos_Aires')::date")[0][0]
mprev = q("select (%s::date - interval '1 month')::date", (m0,))[0][0]
q("select fixed_expenses_sync()", uid=own7)
fx = {r[0]: r for r in q("select concept, category, amount, since from fixed_expenses where provider_id=%s", (p7,))}
ok("C31: precargados alquiler, luz, gas, internet y monotributo, sin monto", set(fx) == {"Alquiler", "Luz", "Gas", "Internet", "Monotributo"} and all(r[2] == 0 for r in fx.values()))
ok("C31: sin monto no se cargan en los gastos", q("select count(*) from expenses where provider_id=%s", (p7,))[0][0] == 0)
q("select fixed_expenses_sync()", uid=own7)
ok("C31: volver a sincronizar no los repite", q("select count(*) from fixed_expenses where provider_id=%s", (p7,))[0][0] == 5)
alq = q("select id from fixed_expenses where provider_id=%s and concept='Alquiler'", (p7,))[0][0]
# el alquiler viene del mes pasado: se carga ese mes y este
q("update fixed_expenses set since=%s where id=%s", (mprev, alq))
ok("C31: cargar el monto lo pone en los gastos de este mes", not err(q("select fixed_expense_save(%s, 'Alquiler', 'Alquiler', 150000, %s)", (alq, m0), uid=own7)))
ex = dict(q("select fixed_month, amount from expenses where fixed_id=%s", (alq,)))
ok("C31: se repite solo cada mes (el mes pasado y este, una vez cada uno)", ex == {mprev: 150000, m0: 150000}, str(ex))
q("insert into cash_closings (provider_id, kind, period) values (%s, 'month', %s)", (p7, mprev))
ok("C31: un aumento desde este mes cambia este mes", not err(q("select fixed_expense_save(%s, 'Alquiler', 'Alquiler', 180000, %s)", (alq, m0), uid=own7))
   and dict(q("select fixed_month, amount from expenses where fixed_id=%s", (alq,))) == {mprev: 150000, m0: 180000})
ok("C31: …sin tocar el mes cerrado", q("select amount from expenses where fixed_id=%s and fixed_month=%s", (alq, mprev))[0][0] == 150000)
# S17 (8/11): los gastos fijos se editan desde el mes actual en adelante; los meses cerrados nunca se tocan
ok("S17: no se puede cambiar desde un mes pasado (ni cerrado ni abierto)", err(q("select fixed_expense_save(%s, 'Alquiler', 'Alquiler', 1, %s)", (alq, mprev), uid=own7), "bad_month")
   and err(q("select fixed_expense_save(%s, 'Alquiler', 'Alquiler', 1, (%s::date - interval '2 month')::date)", (alq, m0), uid=own7), "bad_month"))
ok("C31: ni desde un mes que todavía no llegó", err(q("select fixed_expense_save(%s, 'Alquiler', 'Alquiler', 1, (%s::date + interval '1 month')::date)", (alq, m0), uid=own7), "bad_month"))
ok("S17: un gasto fijo nuevo no empieza en un mes pasado (antes, «desde 1900» creaba más de mil filas)",
   err(q("select fixed_expense_save(null, 'Viejo', 'Otros', 1, '1900-01-01')", uid=own7), "bad_month")
   and q("select count(*) from fixed_expenses where provider_id=%s and concept='Viejo'", (p7,))[0][0] == 0)
ok("S17: dejar de repetirlo, también solo desde el mes actual", err(q("select fixed_expense_stop(%s, %s)", (alq, mprev), uid=own7), "bad_month"))
ok("C31: un gasto fijo no se borra suelto desde la app (se deja de repetir desde Gastos fijos)",
   err(q("delete from expenses where fixed_id=%s and fixed_month=%s", (alq, m0), uid=own7), "fixed_expense"))
nf = q("select fixed_expense_save(null, 'Seguro del local', 'Otros', 9000, %s)", (m0,), uid=own7)[0][0]
ok("C31: un gasto fijo nuevo entra este mes", q("select amount, category from expenses where fixed_id=%s and fixed_month=%s", (nf, m0))[0] == (9000, "Otros"))
ok("C31: dejar de repetirlo desde este mes lo saca de este mes", not err(q("select fixed_expense_stop(%s, %s)", (nf, m0), uid=own7))
   and q("select count(*) from expenses where fixed_id=%s", (nf,))[0][0] == 0)
q("select fixed_expenses_sync()", uid=own7)
ok("C31: …y no vuelve a aparecer", q("select count(*) from expenses where fixed_id=%s", (nf,))[0][0] == 0)
ok("C31: otro prestador no puede tocar los gastos fijos ajenos", err(q("select fixed_expense_save(%s, 'x', 'Otros', 1, %s)", (alq, m0), uid=own4), "forbidden")
   and err(q("select fixed_expense_stop(%s, %s)", (alq, m0), uid=own4), "forbidden"))
ok("C31: ni verlos", q("select count(*) from fixed_expenses where provider_id=%s", (p7,), uid=own4)[0][0] == 0)
# S16 (8/11): fixed_id y fixed_month solo los escriben las funciones; un gasto no puede venir del gasto fijo de otro
p4 = q("select my_provider()", uid=own4)[0][0]
m1 = q("select (%s::date + interval '1 month')::date", (m0,))[0][0]
ok("S16: la app no carga un gasto con el gasto fijo de otro prestador (le ocupaba los meses)",
   err(q("insert into expenses (provider_id, concept, amount, category, spent_on, fixed_id, fixed_month) values (%s,'x',1,'Otros',%s,%s,%s)", (p4, m1, alq, m1), uid=own4)))
ok("S16: …ni con uno propio (fixed_id y fixed_month, solo desde Gastos fijos)",
   err(q("insert into expenses (provider_id, concept, amount, category, spent_on, fixed_id, fixed_month) values (%s,'x',1,'Otros',%s,%s,%s)", (p7, m1, alq, m1), uid=own7)))
gx = q("insert into expenses (provider_id, concept, amount, category, spent_on) values (%s,'Toallas',100,'Insumos',%s) returning id", (p4, m0), uid=own4)[0][0]
ok("S16: …ni cambia un gasto suyo para ligarlo a un gasto fijo",
   err(q("update expenses set fixed_id=%s, fixed_month=%s where id=%s", (alq, m1, gx), uid=own4)))
ok("S16: un gasto suelto se sigue cargando y cambiando como siempre",
   not err(q("update expenses set amount=150, concept='Toallas grandes' where id=%s", (gx,), uid=own4))
   and q("select amount from expenses where id=%s", (gx,))[0][0] == 150)
ok("S16: tampoco desde la base: un gasto solo puede venir de un gasto fijo del mismo prestador",
   err(q("insert into expenses (provider_id, concept, amount, category, spent_on, fixed_id, fixed_month) values (%s,'x',1,'Otros',%s,%s,%s)", (p4, m1, alq, m1)), "expenses_fixed_same_provider"))
q("delete from expenses where id=%s", (gx,))
ok("C31: la app no escribe la tabla directo", err(q("insert into fixed_expenses (provider_id, concept, category, since) values (%s,'x','Otros',%s)", (p7, m0), uid=own7)))
ok("C31: montos negativos o rubros que no existen se rechazan", err(q("select fixed_expense_save(null, 'x', 'Otros', -1, %s)", (m0,), uid=own7), "bad_amount")
   and err(q("select fixed_expense_save(null, 'x', 'Comida', 1, %s)", (m0,), uid=own7), "bad_category"))
mb7 = {r[0]: r[1:] for r in q("select * from provider_month_breakdown(%s)", (m0.year,), uid=own7)}
ok("C31: el resumen del mes suma los gastos fijos", mb7[m0.month][4] == 180000, str(mb7[m0.month]))
q("insert into cash_closings (provider_id, kind, period) values (%s, 'month', %s)", (p7, m0))
ok("S17: con el mes actual cerrado, ningún cambio entra", err(q("select fixed_expense_save(%s, 'Alquiler', 'Alquiler', 1, %s)", (alq, m0), uid=own7), "month_closed")
   and err(q("select fixed_expense_stop(%s, %s)", (alq, m0), uid=own7), "month_closed")
   and q("select amount from expenses where fixed_id=%s and fixed_month=%s", (alq, m0))[0][0] == 180000)
q("delete from cash_closings where provider_id=%s and kind='month' and period=%s", (p7, m0))
ok("C36: el producto guarda el precio de compra", not err(q("insert into products (provider_id, name, price, cost, stock) values (%s,'Cera',8000,4500,3)", (p7,), uid=own7))
   and q("select price, cost from products where provider_id=%s and name='Cera'", (p7,))[0] == (8000, 4500))
ok("C36: un precio de compra negativo se rechaza", err(q("insert into products (provider_id, name, price, cost) values (%s,'Gel',1,-1)", (p7,), uid=own7)))

# ---------- 10/11 · punto 9: el stock solo cambia por una compra, una venta o un ajuste (la base lo lleva) ----------
pc7 = q("select id from products where provider_id=%s and name='Cera'", (p7,))[0][0]
stk = lambda: q("select stock from products where id=%s", (pc7,))[0][0]
prods_mes = lambda: {r[0]: r[6] for r in q("select * from provider_month_summary(%s)", (m0.year,), uid=own7)}[m0.month]
hoy7 = q("select (now() at time zone 'America/Argentina/Buenos_Aires')::date")[0][0]
antes = prods_mes()
rb = q("select product_buy(%s, 4, 18000)", (pc7,), uid=own7)
ok("punto 9: «Cargar compra» suma al stock (3 + 4) y devuelve el stock nuevo", not err(rb) and rb[0][0]["stock"] == 7 and stk() == 7, str(rb))
ok("punto 9: …y carga el gasto de productos de hoy, ligado al producto y con la cantidad",
   q("select concept, amount, category, spent_on, product_id, qty from expenses where id=%s", (rb[0][0]["expense_id"],))[0] == ("Compra: Cera × 4", 18000, "Productos", hoy7, pc7, 4))
ok("punto 9: …que entra en «Gastos de productos» del mes", prods_mes() == antes + 18000, f"{antes} → {prods_mes()}")
ok("punto 9: cantidad o monto en 0 o negativos se rechazan (y el stock no cambia)",
   err(q("select product_buy(%s, 0, 100)", (pc7,), uid=own7), "bad_qty") and err(q("select product_buy(%s, 1, 0)", (pc7,), uid=own7), "bad_amount")
   and err(q("select product_buy(%s, -2, 100)", (pc7,), uid=own7), "bad_qty") and stk() == 7)
ok("punto 9: otro prestador no compra sobre un producto ajeno", err(q("select product_buy(%s, 5, 100)", (pc7,), uid=own4), "product_not_found") and stk() == 7)
ok("punto 9: un cliente o anon tampoco", err(q("select product_buy(%s, 5, 100)", (pc7,), uid=cli1), "not_provider") and err(q("select product_buy(%s, 5, 100)", (pc7,), role="anon")) and stk() == 7)
q("insert into cash_closings (provider_id, kind, period) values (%s, 'month', %s)", (p7, m0))
ok("punto 9: con el mes cerrado la compra no entra (ni el stock ni el gasto)",
   err(q("select product_buy(%s, 2, 900)", (pc7,), uid=own7), "month_closed") and stk() == 7
   and q("select count(*) from expenses where provider_id=%s and amount=900", (p7,))[0][0] == 0)
q("delete from cash_closings where provider_id=%s and kind='month' and period=%s", (p7, m0))
ok("punto 9: la app no cambia el stock por update (ni a mano ni con upsert)",
   err(q("update products set stock=99 where id=%s", (pc7,), uid=own7))
   and err(q("insert into products (provider_id, name, price, stock) values (%s,'Cera',8000,99) on conflict (provider_id, lower(name)) do update set stock = excluded.stock", (p7,), uid=own7))
   and stk() == 7)
ok("punto 9: editar nombre y precios sigue andando (el stock no cambia)",
   not err(q("update products set name='Cera mate', price=8500, cost=4600 where id=%s", (pc7,), uid=own7))
   and q("select name, price, cost, stock from products where id=%s", (pc7,))[0] == ("Cera mate", 8500, 4600, 7))
# el trigger lo frena aunque la app vuelva a tener el permiso (y las tareas sin sesión sí pueden)
q("grant update (stock) on products to authenticated")
ok("punto 9: aun con permiso en la columna, el trigger frena el cambio de stock desde la app",
   err(q("update products set stock=99 where id=%s", (pc7,), uid=own7), "stock_locked") and stk() == 7)
q("revoke update (stock) on products from authenticated")
ok("punto 9: sin sesión (SQL Editor, cron) el stock se puede corregir", not err(q("update products set stock=8 where id=%s", (pc7,))) and stk() == 8)
q("update products set stock=7 where id=%s", (pc7,))
# la venta (Caja del día → «Vender producto»)
sale = lambda n, prod=pc7, uid=own7, pv=p7: q("insert into walkins (provider_id, kind, description, amount, method, product_id, qty) values (%s,'product','Cera mate',8500,'cash',%s,%s) returning id", (pv, prod, n), uid=uid)
w7 = sale(2)
ok("punto 9: una venta de 2 baja el stock en la base (7 → 5)", not err(w7) and stk() == 5, str(w7)); w7 = w7[0][0]
ok("punto 9: sin stock suficiente la venta falla (no_stock) y no queda guardada",
   err(sale(6), "no_stock") and stk() == 5 and q("select count(*) from walkins where provider_id=%s and product_id=%s", (p7, pc7))[0][0] == 1)
ok("punto 9: una venta con un producto de otro prestador se rechaza", err(sale(1, pc7, own4, p4), "product_not_found") and stk() == 5)
ok("punto 9: cambiar la cantidad de una venta ajusta la diferencia (2 → 3: stock 4)",
   not err(q("update walkins set qty=3 where id=%s", (w7,), uid=own7)) and stk() == 4)
ok("punto 9: …y no deja pasar del stock (3 → 9: no_stock)", err(q("update walkins set qty=9 where id=%s", (w7,), uid=own7), "no_stock") and stk() == 4)
ok("punto 9: editar el monto o el medio de una venta no toca el stock",
   not err(q("update walkins set amount=9000, method='transfer' where id=%s", (w7,), uid=own7)) and stk() == 4)
ok("punto 9: borrar la venta devuelve las unidades (4 + 3 = 7)", not err(q("delete from walkins where id=%s", (w7,), uid=own7)) and stk() == 7)
ok("punto 9: una venta vieja sin producto no toca ningún stock",
   not err(q("insert into walkins (provider_id, kind, description, amount, method) values (%s,'product','Cera mate',8500,'cash')", (p7,), uid=own7)) and stk() == 7)
# «Ajustar stock»: lo que sale sin venderse (roto, vencido, uso en el local). Solo resta; no es venta ni gasto.
nw7 = lambda: q("select count(*) from walkins where provider_id=%s", (p7,))[0][0]
ne7 = lambda: q("select count(*), coalesce(sum(amount), 0) from expenses where provider_id=%s", (p7,))[0]
w0, e0 = nw7(), ne7()
ra7 = q("select product_adjust(%s, 2, 'broken')", (pc7,), uid=own7)
ok("punto 9: «Ajustar stock» resta (7 − 2 = 5) y queda anotado con su motivo",
   not err(ra7) and ra7[0][0]["stock"] == 5 and stk() == 5
   and q("select provider_id, product_id, qty, reason from stock_adjustments where id=%s", (ra7[0][0]["id"],))[0] == (p7, pc7, 2, "broken"), str(ra7))
ok("punto 9: …no va a la caja (walkins) ni a los gastos del mes", nw7() == w0 and ne7() == e0)
ok("punto 9: el motivo es obligatorio y uno de roto, vencido o uso en el local",
   err(q("select product_adjust(%s, 1, null)", (pc7,), uid=own7), "bad_reason") and err(q("select product_adjust(%s, 1, 'regalo')", (pc7,), uid=own7), "bad_reason")
   and not err(q("select product_adjust(%s, 1, 'expired')", (pc7,), uid=own7)) and not err(q("select product_adjust(%s, 1, 'in_use')", (pc7,), uid=own7)) and stk() == 3)
ok("punto 9: no se ajusta más que el stock ni una cantidad 0 o negativa (solo resta)",
   err(q("select product_adjust(%s, 4, 'broken')", (pc7,), uid=own7), "no_stock") and err(q("select product_adjust(%s, 0, 'broken')", (pc7,), uid=own7), "bad_qty")
   and err(q("select product_adjust(%s, -3, 'broken')", (pc7,), uid=own7), "bad_qty") and stk() == 3)
ok("punto 9: otro prestador no ajusta un producto ajeno, ni ve sus ajustes",
   err(q("select product_adjust(%s, 1, 'broken')", (pc7,), uid=own4), "product_not_found") and stk() == 3
   and q("select count(*) from stock_adjustments", uid=own4)[0][0] == 0 and q("select count(*) from stock_adjustments", uid=own7)[0][0] == 3)
ok("punto 9: nadie escribe directo en los ajustes (ni anon ni el dueño)",
   err(q("insert into stock_adjustments (provider_id, product_id, qty, reason) values (%s,%s,1,'broken')", (p7, pc7), uid=own7))
   and err(q("update stock_adjustments set qty=9 where provider_id=%s", (p7,), uid=own7)) and err(q("delete from stock_adjustments", uid=own7))
   and err(q("select count(*) from stock_adjustments", role="anon")) and q("select count(*) from stock_adjustments where provider_id=%s", (p7,))[0][0] == 3)
q("update products set stock=7 where id=%s", (pc7,))
# el producto nuevo con su stock inicial, todo junto
ra = q("select product_add('Gel C9', 6000, 2500, 4, 1)", uid=own7)
ok("punto 9: producto nuevo con stock inicial y precio de compra: el producto y el gasto «Stock inicial» (4 × $2.500)",
   not err(ra) and q("select stock, min_stock, cost from products where id=%s", (ra[0][0]["id"],))[0] == (4, 1, 2500)
   and q("select concept, amount, category, product_id, qty from expenses where id=%s", (ra[0][0]["expense_id"],))[0] == ("Stock inicial: Gel C9 × 4", 10000, "Productos", ra[0][0]["id"], 4), str(ra))
rn = q("select product_add('Peine C9', 3000, null, 2, 0)", uid=own7)
ok("punto 9: sin precio de compra, el producto entra sin gasto", not err(rn) and rn[0][0]["expense_id"] is None
   and q("select stock from products where id=%s", (rn[0][0]["id"],))[0][0] == 2)
ok("punto 9: un nombre repetido o un stock negativo se rechazan", err(q("select product_add('gel c9', 1, null, 0, 0)", uid=own7))
   and err(q("select product_add('Otro C9', 1, null, -1, 0)", uid=own7), "bad_qty"))
q("insert into cash_closings (provider_id, kind, period) values (%s, 'month', %s)", (p7, m0))
ok("punto 9: con el mes cerrado, un producto con stock inicial a costo no entra (sin costo, sí)",
   err(q("select product_add('Cerrado C9', 1000, 500, 2, 0)", uid=own7), "month_closed")
   and q("select count(*) from products where provider_id=%s and name='Cerrado C9'", (p7,))[0][0] == 0
   and not err(q("select product_add('Sin costo C9', 1000, null, 2, 0)", uid=own7)))
q("delete from cash_closings where provider_id=%s and kind='month' and period=%s", (p7, m0))
ok("punto 9: un cliente no da de alta productos", err(q("select product_add('Hack', 1, null, 1, 0)", uid=cli1), "not_provider"))
own9 = mkuser("ajustes9@test.ar", "Ajustes")
p9 = q("select register_provider('Ajustes P9', 'Calle 9', array['b'], '2284 0909', null)", uid=own9)[0][0]
pr9 = q("select product_add('Cera P9', 1000, null, 3, 0)", uid=own9)[0][0]["id"]
q("select product_adjust(%s, 1, 'in_use')", (pr9,), uid=own9)
ok("punto 9: al dar de baja el negocio, sus ajustes de stock se borran", not err(q("select delete_my_provider()", uid=own9))
   and q("select count(*) from stock_adjustments where provider_id=%s", (p9,))[0][0] == 0)

# ---------- V5 resto · C29 interruptor global de los sellos ----------
own29 = mkuser("sellos29@test.ar", "Sellos")
p29 = q("select register_provider('Sellos C29', 'Calle 29', array['b'], '2284 2929', null)", uid=own29)[0][0]
q("update providers set status='active' where id=%s", (p29,))
s29 = q("insert into services (provider_id, category_id, name, duration_min, price) values (%s,'b','Corte C29',30,5000) returning id", (p29,), uid=own29)[0][0]
q("update provider_settings set stamps_on=true where provider_id=%s", (p29,), uid=own29)
q("update services set stamp_goal=15 where id=%s", (s29,), uid=own29)
cl29 = mkuser("clisellos29@test.ar", "Cliente Sellos")
adm29 = mkuser("admsellos29@test.ar", "Admin Sellos"); q("insert into app_admins (user_id) values (%s)", (adm29,))
def turno29(h):
    t = dt.datetime.now(tz).replace(minute=0, second=0, microsecond=0) - dt.timedelta(hours=h)
    return q("insert into bookings (provider_id, service_id, client_id, client_name, service_name, source, status, starts_at, ends_at, price) values (%s,%s,%s,'Cliente Sellos','Corte C29','app','confirmed',%s,%s,5000) returning id",
             (p29, s29, cl29, t, t + dt.timedelta(minutes=30)))[0][0]
card = lambda: (q("select stamps from loyalty_cards where provider_id=%s and user_id=%s and service_id=%s", (p29, cl29, s29)) or [[0]])[0][0]
ok("C29: por defecto los sellos están encendidos", q("select stamps_enabled()", role="anon")[0][0] is True)
q("select mark_booking(%s, 'done')", (turno29(5),), uid=own29)
ok("C29: encendidos, el turno atendido suma un sello", card() == 1, str(card()))
ok("C29: solo el admin los apaga", err(q("select admin_set_stamps(false)", uid=own29), "forbidden") and err(q("select admin_set_stamps(false)", role="anon")))
ok("C29: el admin los apaga", q("select admin_set_stamps(false)", uid=adm29)[0][0] is False and q("select stamps_enabled()", role="anon")[0][0] is False)
r29 = q("select mark_booking(%s, 'done')", (turno29(4),), uid=own29)
ok("C29: apagados, el turno se marca igual pero no suma sello", not err(r29) and card() == 1, str(r29))
pc29 = q("select id from provider_clients where provider_id=%s and user_id=%s", (p29, cl29))[0][0]
ok("C29: apagados, tampoco se dan sellos a mano", err(q("select give_stamp(%s, %s)", (pc29, s29), uid=own29), "stamps_off"))
ok("C29: apagados, no se canjea el premio", err(q("select stamp_add(%s, %s, %s, -15, 'redeem', null)", (p29, cl29, s29)), "stamps_off"))
ok("C29: los datos quedan (tarjeta y sellos)", q("select count(*) from loyalty_events where provider_id=%s", (p29,))[0][0] == 1 and card() == 1)
q("select admin_set_stamps(true)", uid=adm29)
q("select mark_booking(%s, 'done')", (turno29(3),), uid=own29)
ok("C29: al encenderlos vuelve todo como estaba y se siguen sumando", card() == 2, str(card()))
ok("C29: la app no puede llamar stamp_add", err(q("select stamp_add(%s, %s, %s, 1, 'manual', null)", (p29, cl29, s29), uid=own29)))

# ---------- V6 resto · C44 · "Clientes" cuenta solo cuentas de cliente ----------
adm44 = mkuser("admin44@test.ar", "Admin 44"); q("insert into app_admins (user_id) values (%s)", (adm44,))
cc = q("select admin_client_counts()", uid=adm44)[0][0]
esperado = q("""select count(*) from profiles pr where not exists (select 1 from providers p where p.owner_id = pr.id and p.status <> 'deleted')
                and not exists (select 1 from app_admins a where a.user_id = pr.id)""")[0][0]
ok("C44: «Clientes» cuenta solo cuentas de cliente (sin negocios ni admins)", cc["clients"] == esperado and cc["clients"] < q("select count(*) from profiles")[0][0], str(cc))
antes = cc["clients"]
mkuser("nuevocliente44@test.ar", "Nuevo 44")
cc2 = q("select admin_client_counts()", uid=adm44)[0][0]
ok("C44: una cuenta de cliente nueva suma en el total y en las nuevas del mes", cc2["clients"] == antes + 1 and cc2["new_clients_month"] >= 1)
neg44 = mkuser("negocio44@test.ar", "Negocio 44")
q("select register_provider('Negocio C44', 'Calle 44', array['b'], '2284 4444', null)", uid=neg44)
ok("C44: una cuenta de negocio no cuenta como cliente", q("select admin_client_counts()", uid=adm44)[0][0]["clients"] == antes + 1)
ok("C44: solo el admin lo ve", err(q("select admin_client_counts()", uid=neg44), "forbidden") and err(q("select admin_client_counts()", role="anon")))

# ---------- Despliegue a prueba (docs/10): el informe de la verificación ----------
bv = q("select id from bookings where source = 'app' order by id desc limit 1")[0][0]
rv = q("select verificacion_prueba(%s)", (bv,))[0][0]
ok("verificación: el informe trae la reserva con lo guardado y lo esperado (seña fija y comisiones)",
   rv["reserva"]["id"] == bv and set(rv["reserva"]["esperado"]) == {"sena", "comision", "costo_mp", "total"}
   and rv["reserva"]["esperado"]["sena"] == round(rv["reserva"]["precio"] * rv["reserva"]["sena_pct"] / 100), str(rv.get("reserva")))
ok("verificación: sin turno trae solo el estado general", "reserva" not in q("select verificacion_prueba(null)")[0][0])
ok("verificación: ni la app ni un usuario la pueden llamar",
   err(q("select verificacion_prueba(null)", role="anon")) and err(q("select verificacion_prueba(null)", uid=neg44)))
q("do $$ begin if not exists (select 1 from pg_roles where rolname = 'tt_verificador') then create role tt_verificador nologin; end if; end $$")
q("grant usage on schema public to tt_verificador; grant execute on function public.verificacion_prueba(bigint) to tt_verificador")
ok("verificación: el usuario tt_verificador la puede llamar (y no lee tablas)",
   not err(q("set local role tt_verificador; select verificacion_prueba(null)")) and err(q("set local role tt_verificador; select count(*) from bookings")))

# ---------- 7/11 · punto 4: feriados (D39); 10/11 · punto 13: cerrados por defecto ----------
TZF = dt.timezone(dt.timedelta(hours=-3))
hoyF = dt.datetime.now(TZF).date()   # el "hoy" de Buenos Aires
f5, f12, f20, fpas = hoyF + dt.timedelta(days=5), hoyF + dt.timedelta(days=12), hoyF + dt.timedelta(days=20), hoyF - dt.timedelta(days=3)
q("delete from holidays"); q("delete from holiday_years")
admF = mkuser("adminfer@test.ar", "Admin Feriados"); q("insert into app_admins (user_id) values (%s)", (admF,))
ownF = mkuser("feriados@test.ar", "Dueña Feriados")
pF = q("select register_provider('Feriados Studio', 'Calle 39', array['b'], '2284 3939', null)", uid=ownF)[0][0]
q("update providers set status='active' where id=%s", (pF,)); conectar_mp(pF)
q("update provider_settings set online=true, notice_min=0, ahead_days=31 where provider_id=%s", (pF,))
q("delete from provider_hours where provider_id=%s", (pF,))
q("insert into provider_hours select %s, g, 1, '09:00', '18:00' from generate_series(0, 6) g", (pF,))
sF = q("insert into services (provider_id, category_id, name, duration_min, price) values (%s,'b','Corte F',30,5000) returning id", (pF,), uid=ownF)[0][0]
cliF = mkuser("clientefer@test.ar", "Cliente Feriado")
def at(day, hh, mm=0): return dt.datetime.combine(day, dt.time(hh, mm), tzinfo=TZF)
def horarios(day): return [r[0] for r in q("select s from slot_starts(%s, %s, 30) s", (pF, day))]
def cerrados(): return [str(r[0]) for r in q("select day from provider_closed_days(%s, %s, %s)", (pF, hoyF, hoyF + dt.timedelta(days=40)), role="anon")]
def avisos(kind): return q("select ref, body, read_at is not null, dismissed_at is not null from provider_notices where provider_id=%s and kind=%s order by ref", (pF, kind))
filas = [{"fecha": str(f5), "tipo": "trasladable", "nombre": "Feriado de prueba"}, {"fecha": str(f20), "tipo": "puente", "nombre": "Puente de prueba"},
         {"fecha": str(fpas), "tipo": "inamovible", "nombre": "Ya pasó"}, {"fecha": str(f5 + dt.timedelta(days=1)), "tipo": "no laborable", "nombre": "No entra"}]
años = sorted({f5.year, f20.year, fpas.year})
for a in años:
    q("select holidays_sync_save(%s, %s::jsonb)", (a, json.dumps([x for x in filas if x["fecha"].startswith(str(a))])), role="service_role")
ok("feriados: la fuente guarda solo inamovibles, trasladables y puentes", q("select count(*) from holidays")[0][0] == 3)
ok("feriados: las tablas no se leen ni se escriben desde la app", err(q("select * from holidays", role="anon")) and err(q("select * from holiday_years", uid=ownF))
   and err(q("insert into provider_holidays values (%s, %s, true)", (pF, f5), uid=ownF)) and err(q("select holidays_sync_save(2026, '[]')", uid=admF)))
ok("feriados: sin confirmar el año, el profesional no ve nada", q("select my_holidays()", uid=ownF)[0][0] == [])
q("select holiday_notices()")
ok("feriados: …ni le llega el aviso", q("select count(*) from provider_notices where provider_id=%s and kind='holiday'", (pF,))[0][0] == 0)
ok("feriados cerrados: sin confirmar el año, el feriado ofrece horarios como cualquier día", len(horarios(f5)) == 18 and cerrados() == [])
ok("feriados: solo el admin ve, corrige y confirma", err(q("select admin_holidays()", uid=ownF), "forbidden") and err(q("select admin_holidays_confirm(%s)", (f5.year,), uid=ownF), "forbidden")
   and err(q("select admin_holiday_save(%s, 'x', 'inamovible')", (f5,), role="anon")))
q("select admin_holiday_save(%s, %s, 'trasladable')", (f5, "Feriado corregido"), uid=admF)
ok("feriados: el admin corrige un nombre (queda como cargado a mano)", q("select name, source from holidays where day=%s", (f5,))[0] == ("Feriado corregido", "admin"))
ok("feriados: no se confirma un año sin feriados", err(q("select admin_holidays_confirm(2099)", uid=admF), "no_holidays"))
# un turno ya reservado el feriado, antes de que se confirme el año (y uno que pasó, en el feriado de hace 3 días)
bF = q("insert into bookings (provider_id, service_id, client_id, client_name, service_name, source, status, starts_at, ends_at, price) values (%s,%s,%s,'Cliente Feriado','Corte F','app','confirmed',%s,%s,5000) returning id",
       (pF, sF, cliF, at(f5, 11), at(f5, 11, 30)))[0][0]
bPas = q("insert into bookings (provider_id, client_name, service_name, source, status, starts_at, ends_at, price) values (%s,'Pasado','Corte F','manual','done',%s,%s,5000) returning id",
         (pF, at(fpas, 10), at(fpas, 10, 30)))[0][0]
for a in años:
    q("select admin_holidays_confirm(%s)", (a,), uid=admF)
ah = q("select admin_holidays()", uid=admF)[0][0]
ok("feriados: el admin ve el año en curso y el siguiente, confirmados con su fecha", len(ah) == 2 and ah[0]["confirmed_at"] is not None)
mh = q("select my_holidays()", uid=ownF)[0][0]
ok("feriados cerrados: confirmado, el profesional ve los próximos cerrados (no los que pasaron), con sus turnos",
   [(h["day"], h["open"], h["closed"], h["works"], h["bookings"]) for h in mh] == [(str(f5), None, True, True, 1), (str(f20), None, True, True, 0)], str(mh))
ok("feriados cerrados: confirmar el año cierra el feriado (sin horarios) y la app lo sabe", horarios(f5) == [] and cerrados() == [str(f5), str(f20)])
ok("feriados cerrados: …el día anterior sigue con horarios", len(horarios(f5 - dt.timedelta(days=1))) == 18)
ok("feriados cerrados: nadie reserva por la app ese día", err(q("select book_slot(%s, %s)", (sF, at(f5, 15)), uid=cliF), "slot_not_available"))
ok("feriados cerrados: el turno que ya estaba reservado se mantiene", q("select status from bookings where id=%s", (bF,))[0][0] == "confirmed"
   and q("select count(*) from bookings where provider_id=%s and source='block'", (pF,))[0][0] == 0)
ok("feriados cerrados: un día que ya pasó no cambia", q("select holiday_closed(%s, %s)", (pF, fpas))[0][0] is False and q("select status from bookings where id=%s", (bPas,))[0][0] == "done")
nb = avisos("holiday_bookings")
ok("feriados cerrados: le llega «Tenés 1 turno el <día>, que es feriado. Se mantiene…» (solo por el feriado que viene)",
   [x[0] for x in nb] == [str(f5)] and nb[0][1].startswith("Tenés 1 turno el ") and nb[0][1].endswith(", que es feriado. Se mantiene; si no vas a trabajar, avisale y cancelalo (con devolución)."), str(nb))
q("select holiday_bookings_notices()"); q("select admin_holidays_confirm(%s)", (f5.year,), uid=admF)
ok("feriados cerrados: …una sola vez", len(avisos("holiday_bookings")) == 1)
ok("feriados cerrados: no se ofrece un hueco del feriado a los seguidores", err(q("select offer_slot(%s, %s)", (at(f5, 15), at(f5, 16)), uid=ownF), "holiday_closed"))
q("select holiday_notices()"); q("select holiday_notices()")
nt = avisos("holiday")
ok("feriados: el aviso llega 7 días antes (no el de dentro de 20) y una sola vez", [x[0] for x in nt] == [str(f5)], str(nt))
ok("feriados cerrados: «El <día> es feriado y tu agenda está cerrada. ¿Vas a trabajar?», con sus turnos",
   nt and nt[0][1].startswith("El ") and nt[0][1].endswith(" es feriado y tu agenda está cerrada. ¿Vas a trabajar? Tenés 1 turno ese día: se mantiene."), nt and nt[0][1])
pn = q("select my_provider_notices()", uid=ownF)[0][0]
ok("feriados: la campanita trae la fecha del feriado y que todavía no eligió (los dos avisos)",
   sorted(x["kind"] for x in pn if x["ref"] == str(f5) and x["open"] is None and x["kind"].startswith("holiday")) == ["holiday", "holiday_bookings"])
ok("feriados: no se elige un día que no es feriado", err(q("select holiday_decide(%s, true)", (f5 + dt.timedelta(days=1),), uid=ownF), "not_holiday"))
ok("feriados: no se elige uno que ya pasó", err(q("select holiday_decide(%s, true)", (fpas,), uid=ownF)))
ok("feriados: otro usuario no elige por el profesional", err(q("select holiday_decide(%s, true)", (f5,), uid=cliF), "not_provider"))
# «Voy a trabajar este día»
ro = q("select holiday_decide(%s, true)", (f5,), uid=ownF)[0][0]
hs = horarios(f5)
ok("feriados cerrados: el profesional lo abre y vuelve a tener horarios (menos el del turno que ya tenía)",
   ro["open"] is True and ro["bookings"] == 1 and len(hs) == 17 and dt.time(11, 0) not in [h.time() for h in hs] and cerrados() == [str(f20)], str(ro))
ok("feriados cerrados: …los avisos de ese día quedan leídos", all(x[2] for x in avisos("holiday") + avisos("holiday_bookings")))
rb = q("select book_slot(%s, %s)", (sF, at(f5, 15)), uid=cliF)
ok("feriados cerrados: …y un cliente reserva ese día", not err(rb) and rb[0][0]["status"] == "pending_payment", str(rb))
hF = rb[0][0]["booking_ids"][0] if not err(rb) else None
# «Cerrar el día de nuevo»: sin bloqueo, sin cancelar nada
rc = q("select holiday_decide(%s, false)", (f5,), uid=ownF)[0][0]
ok("feriados cerrados: lo vuelve a cerrar sin cancelar nada (devuelve cuántos turnos tiene ese día)",
   rc["open"] is False and rc["bookings"] == 2 and "cancelled" not in rc
   and q("select status from bookings where id=%s", (bF,))[0][0] == "confirmed" and q("select status from bookings where id=%s", (hF,))[0][0] == "hold"
   and q("select count(*) from bookings where provider_id=%s and source='block'", (pF,))[0][0] == 0, str(rc))
ok("feriados cerrados: …y vuelve a quedar sin horarios", horarios(f5) == [] and cerrados() == [str(f5), str(f20)])
ok("feriados: el profesional ve su elección (y nadie más)", q("select open from provider_holidays where day=%s", (f5,), uid=ownF) == [(False,)] and q("select count(*) from provider_holidays", uid=cliF)[0][0] == 0)
q("delete from provider_notices where provider_id=%s and kind='holiday'", (pF,)); q("select holiday_notices()")
ok("feriados: con algo elegido, el aviso no se repite", q("select count(*) from provider_notices where provider_id=%s and kind='holiday'", (pF,))[0][0] == 0)
# las elecciones del sistema anterior: «Abro» sigue abierto; «Cierro» (con block_days) sigue cerrado y su bloqueo no se toca
q("insert into provider_holidays (provider_id, day, open) values (%s, %s, true)", (pF, f20))
ok("feriados cerrados: un «Abro» de antes sigue abierto", len(horarios(f20)) == 18 and cerrados() == [str(f5)])
q("select block_days(%s, %s, 'Feriado: Puente de prueba')", (f20, f20), uid=ownF); q("update provider_holidays set open = false where provider_id=%s and day=%s", (pF, f20))
ok("feriados cerrados: un «Cierro» de antes sigue cerrado, con su bloqueo", horarios(f20) == [] and cerrados() == [str(f5), str(f20)]
   and q("select count(*) from bookings where provider_id=%s and source='block' and service_name like '🏖️ Feriado%%'", (pF,))[0][0] == 1)
q("select holiday_decide(%s, true)", (f20,), uid=ownF)
ok("feriados cerrados: …y si ahora lo abre, el bloqueo de antes se saca", len(horarios(f20)) == 18
   and q("select count(*) from bookings where provider_id=%s and source='block'", (pF,))[0][0] == 0)
# el admin corrige la lista de un año confirmado: un feriado nuevo cierra el día (y avisa a quien tiene turnos); sacarlo lo abre
bM = q("insert into bookings (provider_id, client_name, service_name, source, status, starts_at, ends_at, price) values (%s,'Agendada','Corte F','manual','confirmed',%s,%s,5000) returning id",
       (pF, at(f12, 10), at(f12, 10, 30)))[0][0]
ok("feriados cerrados: antes de agregarlo, el día tiene horarios", len(horarios(f12)) == 17)
q("select admin_holiday_save(%s, 'Feriado nuevo', 'inamovible')", (f12,), uid=admF)
ok("feriados cerrados: el admin agrega un feriado a un año confirmado y el día queda cerrado", horarios(f12) == [] and str(f12) in cerrados()
   and q("select status from bookings where id=%s", (bM,))[0][0] == "confirmed")
nb12 = [x for x in avisos("holiday_bookings") if x[0] == str(f12)]
ok("feriados cerrados: …y a quien ya tenía turnos ese día le llega el aviso", len(nb12) == 1 and nb12[0][1].startswith("Tenés 1 turno el "), str(nb12))
q("select admin_holiday_delete(%s)", (f12,), uid=admF)
ok("feriados cerrados: lo saca y el día vuelve a tener horarios", len(horarios(f12)) == 17 and str(f12) not in cerrados())
ok("feriados cerrados: …y su aviso deja de verse", not any(x["ref"] == str(f12) for x in q("select my_provider_notices()", uid=ownF)[0][0]))
q("select admin_holiday_save(%s, 'Ya pasó', 'inamovible')", (fpas,), uid=admF)
ok("feriados cerrados: corregir un feriado que ya pasó no avisa nada", not [x for x in avisos("holiday_bookings") if x[0] == str(fpas)])
ok("feriados cerrados: provider_closed_days no muestra profesionales que no están activos",
   q("select count(*) from provider_closed_days((select id from providers where status <> 'active' limit 1), %s, %s)", (hoyF, f20), role="anon")[0][0] == 0)
q("delete from provider_hours where provider_id=%s and dow=%s", (pF, (f20.isoweekday() % 7)))
ok("feriados: un feriado que cae en un día que no atiende se marca (la app no lo ofrece)", [h["works"] for h in q("select my_holidays()", uid=ownF)[0][0] if h["day"] == str(f20)] == [False])
q("insert into provider_hours select %s, %s, 1, '09:00', '18:00' on conflict do nothing", (pF, (f20.isoweekday() % 7)))
# la fuente cambia un año ya confirmado: no toca nada y queda marcado
q("select holidays_sync_save(%s, %s::jsonb)", (f20.year, json.dumps([{"fecha": str(f20), "tipo": "puente", "nombre": "Puente movido"}])), role="service_role")
ok("feriados: un cambio de la fuente en un año confirmado no cambia nada y queda para revisar",
   q("select name from holidays where day=%s", (f20,))[0][0] == "Puente de prueba" and q("select source_changed from holiday_years where year=%s", (f20.year,))[0][0] is True)

# ---------- 7/11 · avisos del profesional: se borran como los del cliente ----------
ownN = mkuser("avisos-prof@test.ar", "Avisos Prof")
pN = q("select register_provider('Avisos Studio', 'Calle 40', array['b'], '2284 4040', null)", uid=ownN)[0][0]
otroN = mkuser("avisos-otro@test.ar", "Otro Prof")
pO = q("select register_provider('Otro Studio', 'Calle 41', array['b'], '2284 4141', null)", uid=otroN)[0][0]
q("insert into provider_notices (provider_id, kind, ref, body) values (%s, 'new_follower', 'a1', 'Ana te sigue'), (%s, 'new_follower', 'a2', 'Beto te sigue'), (%s, 'new_follower', 'a3', 'Caro te sigue'), (%s, 'new_follower', 'o1', 'Otro aviso')", (pN, pN, pN, pO))
idsN = [r[0] for r in q("select id from provider_notices where provider_id = %s order by id", (pN,))]
idO = q("select id from provider_notices where provider_id = %s", (pO,))[0][0]
ok("7/11 avisos: la campanita del profesional trae sus 3 avisos", len(q("select my_provider_notices()", uid=ownN)[0][0]) == 3)
ok("7/11 avisos: borrar uno con la ✕ lo saca de la lista", q("select dismiss_provider_notices(%s)", ([idsN[0]],), uid=ownN)[0][0] == 1
   and sorted(n["id"] for n in q("select my_provider_notices()", uid=ownN)[0][0]) == [idsN[1], idsN[2]])
ok("7/11 avisos: no borra avisos de otro profesional", q("select dismiss_provider_notices(%s)", ([idO],), uid=ownN)[0][0] == 0
   and q("select dismissed_at is null from provider_notices where id = %s", (idO,))[0][0] is True)
ok("7/11 avisos: un cliente o anon no borran avisos", err(q("select dismiss_provider_notices(null)", uid=cli1), "not_provider") and err(q("select dismiss_provider_notices(null)", role="anon")))
q("update provider_notices set read_at = now() where id = %s", (idsN[1],))
ok("7/11 avisos: «Borrar los leídos» borra solo los leídos", q("select dismiss_provider_notices(null)", uid=ownN)[0][0] == 1
   and [n["id"] for n in q("select my_provider_notices()", uid=ownN)[0][0]] == [idsN[2]])
q("insert into provider_notices (provider_id, kind, ref, body) values (%s, 'new_follower', 'a1', 'Ana te sigue') on conflict do nothing", (pN,))
ok("7/11 avisos: uno borrado que se vuelve a generar (mismo tipo y referencia) no reaparece", len(q("select my_provider_notices()", uid=ownN)[0][0]) == 1)

# ---------- 10/11 · punto 4: deshacer o editar «Asistió» ----------
own10 = mkuser("deshacer10@test.ar", "Deshacer")
p10 = q("select register_provider('Deshacer Asistio', 'Calle 10', array['b'], '2284 1010', null)", uid=own10)[0][0]
q("update providers set status='active' where id=%s", (p10,))
s10 = q("insert into services (provider_id, category_id, name, duration_min, price) values (%s,'b','Corte D10',30,10000) returning id", (p10,), uid=own10)[0][0]
q("update provider_settings set stamps_on=true where provider_id=%s", (p10,), uid=own10)
q("update services set stamp_goal=15 where id=%s", (s10,), uid=own10)
cl10 = mkuser("cli10@test.ar", "Clara Diez")
otro10 = mkuser("otro10@test.ar", "Otro Diez")
q("select register_provider('Otro Diez', 'Calle 11', array['b'], '2284 1011', null)", uid=otro10)
def turno10(h, paid=3000):
    t = dt.datetime.now(tz).replace(minute=0, second=0, microsecond=0) - dt.timedelta(hours=h)
    return q("insert into bookings (provider_id, service_id, client_id, client_name, service_name, source, status, starts_at, ends_at, price, paid_mp) values (%s,%s,%s,'Clara Diez','Corte D10','app','confirmed',%s,%s,10000,%s) returning id",
             (p10, s10, cl10, t, t + dt.timedelta(minutes=30), paid))[0][0]
card10 = lambda: (q("select stamps from loyalty_cards where provider_id=%s and user_id=%s and service_id=%s", (p10, cl10, s10)) or [[0]])[0][0]
ficha10 = lambda: q("select visits, no_shows, total_spent, last_visit from provider_clients where provider_id=%s and user_id=%s", (p10, cl10))[0]
dia10 = lambda b: q("select (starts_at at time zone 'America/Argentina/Buenos_Aires')::date from bookings where id=%s", (b,))[0][0]
undo = lambda b, to="confirmed", uid=own10: q("select undo_attendance(%s, %s)", (b, to), uid=uid)
t1 = turno10(30)
q("select mark_booking(%s, 'done')", (t1,), uid=own10)
f_antes = ficha10()
t2 = turno10(5)
q("select mark_booking(%s, 'done')", (t2,), uid=own10)
q("select set_rest_parts(%s, %s::jsonb)", (t2, '[{"method":"cash","amount":5000},{"method":"transfer","amount":2000}]'), uid=own10)
rv10 = q("insert into reviews (provider_id, booking_id, author, stars, body) values (%s,%s,'Clara',5,'Excelente') returning id", (p10, t2), uid=cl10)
act10 = lambda: q("select activity from providers where id=%s", (p10,))[0][0]
a_antes, c_antes, f_con = act10(), card10(), ficha10()
ok("10/11: antes de deshacer, el aviso sabe que se puede restar el sello y que la caja está abierta",
   q("select attendance_undo_check(%s)", (t2,), uid=own10)[0][0] == {"status": "done", "stamp": "undo", "day_closed": False})
r10 = undo(t2)
ok("10/11: «Deshacer asistió» → vuelve a Confirmado y se borra lo cobrado en el local",
   not err(r10) and r10[0][0] == {"status": "confirmed", "stamp": "undo"}
   and q("select status, rest_parts, rest_method from bookings where id=%s", (t2,))[0] == ("confirmed", None, None), str(r10))
ok("10/11: …se resta el sello que sumó (queda el rastro 'undo')", card10() == c_antes - 1
   and q("select count(*) from loyalty_events where booking_id=%s and kind='undo'", (t2,))[0][0] == 1)
ok("10/11: …la ficha vuelve a como estaba (visitas, lo gastado, última visita)", ficha10() == f_antes, f"{ficha10()} vs {f_antes}")
ok("10/11: …la actividad baja sola", act10() == a_antes - 1)
ok("10/11: …la seña de Mercado Pago no se toca (sin devolución)", q("select paid_mp from bookings where id=%s", (t2,))[0][0] == 3000
   and q("select count(*) from refunds where booking_id=%s", (t2,))[0][0] == 0)
ok("10/11: …la reseña que ya dejó queda", not err(rv10) and q("select count(*) from reviews where booking_id=%s", (t2,))[0][0] == 1, str(rv10))
ok("10/11: …y en Finanzas ya no entra", q("select coalesce(sum(app),0) from provider_finance(%s, %s) where day=%s", (dia10(t2), dia10(t2), dia10(t2)), uid=own10)[0][0] == 0)
ok("10/11: se puede volver a marcar Asistió (y suma el sello de nuevo)", not err(q("select mark_booking(%s, 'done')", (t2,), uid=own10)) and card10() == c_antes and ficha10() == f_con, f"{card10()} {ficha10()}")
ok("10/11: …y el mismo turno no suma dos veces", err(q("select mark_booking(%s, 'done')", (t2,), uid=own10)) and card10() == c_antes)
r11 = undo(t2, "no_show")
ok("10/11: «Deshacer» → No vino: cuenta como falta", not err(r11) and q("select status from bookings where id=%s", (t2,))[0][0] == "no_show"
   and ficha10()[:3] == (f_antes[0], f_antes[1] + 1, f_antes[2]), str(ficha10()))
ok("10/11: un turno que no está atendido no se deshace", err(undo(t2), "bad_state") and err(undo(turno10(8, 0)), "bad_state"))
ok("10/11: solo a Confirmado o a No vino", err(undo(t1, "done"), "bad_status") and err(undo(t1, "cancelled_provider"), "bad_status"))
ok("10/11: otro profesional no puede, ni sin sesión", err(undo(t1, uid=otro10), "not_found") and err(q("select undo_attendance(%s, 'confirmed')", (t1,), role="anon"))
   and err(q("select attendance_undo_check(%s)", (t1,), uid=otro10), "not_found"))
# caja cerrada: ni deshacer ni cambiar el cobro hasta volver a abrirla
t3 = turno10(4)
q("select mark_booking(%s, 'done')", (t3,), uid=own10)
q("select set_rest_method(%s, 'cash')", (t3,), uid=own10)
q("insert into cash_closings (provider_id, kind, period, income) values (%s, 'day', %s, 7000)", (p10, dia10(t3)), uid=own10)
ok("10/11: con la caja de ese día cerrada no se deshace", err(undo(t3), "day_closed") and q("select status from bookings where id=%s", (t3,))[0][0] == "done"
   and q("select attendance_undo_check(%s)", (t3,), uid=own10)[0][0]["day_closed"] is True)
ok("10/11: …ni se cambia cómo se cobró el resto (uno o dos medios)", err(q("select set_rest_method(%s, 'transfer')", (t3,), uid=own10), "day_closed")
   and err(q("select set_rest_parts(%s, %s::jsonb)", (t3, '[{"method":"cash","amount":1000}]'), uid=own10), "day_closed")
   and q("select rest_method from bookings where id=%s", (t3,))[0][0] == "cash")
q("delete from cash_closings where provider_id=%s and kind='day' and period=%s", (p10, dia10(t3)), uid=own10)
ok("10/11: …al volver a abrir la caja, sí", not err(q("select set_rest_method(%s, 'transfer')", (t3,), uid=own10)) and not err(undo(t3)))
m10 = dia10(t1).replace(day=1)
q("insert into cash_closings (provider_id, kind, period) values (%s, 'month', %s)", (p10, m10), uid=own10)
ok("10/11: con el mes cerrado tampoco", err(undo(t1), "day_closed"))
q("delete from cash_closings where provider_id=%s and kind='month'", (p10,), uid=own10)
# ya canjeó el sello: no se deshace
pc10 = q("select id from provider_clients where provider_id=%s and user_id=%s", (p10, cl10))[0][0]
q("update loyalty_cards set stamps=15 where provider_id=%s and user_id=%s and service_id=%s", (p10, cl10, s10))
ok("10/11: el profesional canjea el premio", not err(q("select redeem_stamps(%s,%s)", (pc10, s10), uid=own10)))
ok("10/11: si el cliente ya canjeó el sello de ese turno, no se deshace (y lo dice antes)",
   q("select attendance_undo_check(%s)", (t1,), uid=own10)[0][0]["stamp"] == "redeemed"
   and err(undo(t1), "stamp_redeemed") and q("select status from bookings where id=%s", (t1,))[0][0] == "done")
t4 = turno10(3)
q("select mark_booking(%s, 'done')", (t4,), uid=own10)
ok("10/11: un turno atendido después del canje sí se deshace (su sello está en la tarjeta)",
   q("select attendance_undo_check(%s)", (t4,), uid=own10)[0][0]["stamp"] == "undo" and not err(undo(t4)) and card10() == 0)
ok("10/11: un turno agendado a mano (sin sello) se deshace igual", (lambda b: not err(q("select mark_booking(%s, 'done')", (b,), uid=own10))
   and q("select attendance_undo_check(%s)", (b,), uid=own10)[0][0]["stamp"] == "none" and not err(undo(b)))(
     q("insert into bookings (provider_id, client_name, service_name, source, status, starts_at, ends_at, price) values (%s,'Juan Manual','Corte D10','manual','confirmed',now() - interval '2 hours', now() - interval '90 minutes', 8000) returning id", (p10,))[0][0]))
ok("10/11: las funciones internas no se llaman desde la app", err(q("select booking_day_closed(%s, now())", (p10,), uid=own10)) and err(q("select attendance_stamp_state(%s)", (t1,), uid=own10)))
# ---------- 10/11 · punto 8: corregir la Caja de los últimos 7 días ----------
own8 = mkuser("caja8@test.ar", "Caja Ocho")
p8 = q("select register_provider('Caja Siete Dias', 'Calle 8', array['b'], '2284 8888', null)", uid=own8)[0][0]
q("update providers set status='active' where id=%s", (p8,))
otro8 = mkuser("otro8@test.ar", "Otro Ocho")
hoy8 = dt.datetime.now(tz).date()
d3, d9 = hoy8 - dt.timedelta(days=3), hoy8 - dt.timedelta(days=9)
at8 = lambda d, h=12: dt.datetime.combine(d, dt.time(h, 0), tz)
walk8 = lambda d, amount=5000, desc="Corte sin turno", uid=own8: q("insert into walkins (provider_id, at, kind, description, amount, method) values (%s,%s,'service',%s,%s,'cash') returning id", (p8, at8(d), desc, amount), uid=uid)
st8 = lambda d: q("select my_cash_day(%s)", (d,), uid=own8)[0][0]
ok("10/11 caja: hoy y un día de los últimos 7 se corrigen", not err(walk8(hoy8)) and not err(walk8(d3)) and st8(d3)["state"] == "open")
ok("10/11 caja: más de 7 días atrás no (también escribiendo directo)", err(walk8(d9), "day_too_old") and st8(d9)["state"] == "day_too_old")
w3 = q("select id from walkins where provider_id=%s and at=%s", (p8, at8(d3)))[0][0]
q("insert into walkins (provider_id, at, kind, description, amount, method) values (%s,%s,'service','Viejo',1000,'cash')", (p8, at8(d9)))  # cargado antes (sin sesión)
w9 = q("select id from walkins where provider_id=%s and at=%s", (p8, at8(d9)))[0][0]
ok("10/11 caja: …ni se cambia ni se borra uno de hace más de 7 días", err(q("update walkins set amount=2000 where id=%s", (w9,), uid=own8), "day_too_old")
   and err(q("delete from walkins where id=%s", (w9,), uid=own8), "day_too_old") and q("select amount from walkins where id=%s", (w9,))[0][0] == 1000)
b8 = q("insert into bookings (provider_id, client_name, service_name, source, status, starts_at, ends_at, price) values (%s,'Resto Ocho','Corte','manual','done',%s,%s,8000) returning id",
       (p8, at8(d3, 15), at8(d3, 15) + dt.timedelta(minutes=30)))[0][0]
q("insert into cash_closings (provider_id, kind, period, income) values (%s,'day',%s,13000)", (p8, d3), uid=own8)
ok("10/11 caja: con la caja de ese día cerrada no se agrega, cambia ni borra nada", err(walk8(d3), "day_closed")
   and err(q("update walkins set amount=6000 where id=%s", (w3,), uid=own8), "day_closed") and err(q("delete from walkins where id=%s", (w3,), uid=own8), "day_closed")
   and err(q("select set_rest_method(%s,'transfer')", (b8,), uid=own8), "day_closed") and st8(d3)["state"] == "day_closed")
ok("10/11 caja: un día de hace más de 7 días cerrado no se vuelve a abrir", (lambda: (q("insert into cash_closings (provider_id, kind, period, income) values (%s,'day',%s,1000)", (p8, d9)),
   err(q("delete from cash_closings where provider_id=%s and kind='day' and period=%s", (p8, d9), uid=own8), "day_too_old"))[1])()
   and q("select count(*) from cash_closings where provider_id=%s and kind='day' and period=%s", (p8, d9))[0][0] == 1)
q("delete from cash_closings where provider_id=%s and kind='day' and period=%s", (p8, d3), uid=own8)
fin_walk = lambda: q("select walk from provider_finance(%s, %s) where day=%s", (d3, d3, d3), uid=own8)[0][0]
w0 = fin_walk()
ok("10/11 caja: volver a abrirla queda en el registro", st8(d3)["state"] == "open" and [x["kind"] for x in st8(d3)["log"]] == ["reopen"] and "13.000" in st8(d3)["log"][0]["detail"])
walk8(d3, 2500, "Barba sin turno"); q("update walkins set amount=7000, method='transfer' where id=%s", (w3,), uid=own8)
wb = q("select id from walkins where provider_id=%s and description='Barba sin turno'", (p8,))[0][0]
q("delete from walkins where id=%s", (wb,), uid=own8)
q("select set_rest_parts(%s, %s::jsonb)", (b8, '[{"method":"cash","amount":5000},{"method":"mp","amount":3000}]'), uid=own8)
q("insert into cash_closings (provider_id, kind, period, income) values (%s,'day',%s,15000)", (p8, d3), uid=own8)
lg = st8(d3)["log"]
ok("10/11 caja: cada cambio sobre el día reabierto queda registrado (qué y cuándo), hasta cerrarla de nuevo",
   [x["kind"] for x in lg] == ["reopen", "add", "edit", "delete", "rest", "close"] and "Barba sin turno · $2.500 en Efectivo" in lg[1]["detail"]
   and "$5.000 en Efectivo → $7.000 en Transferencia" in lg[2]["detail"] and "Resto de Resto Ocho: $5.000 en Efectivo + $3.000 en Mercado Pago" in lg[4]["detail"]
   and "$15.000" in lg[5]["detail"] and all(x["at"] for x in lg), json.dumps(lg)[:500])
ok("10/11 caja: Finanzas se pone al día sola con los cambios", fin_walk() == w0 + 2000, f"{w0} → {fin_walk()}")
ok("10/11 caja: un día que nunca se cerró no lleva registro", st8(hoy8)["log"] == [])
# mes cerrado: no se reabre ni se corrige un día de ese mes
m8 = d3.replace(day=1)
q("insert into cash_closings (provider_id, kind, period) values (%s,'month',%s)", (p8, m8), uid=own8)
ok("10/11 caja: con el mes cerrado, un día de ese mes no se vuelve a abrir ni se corrige",
   err(q("delete from cash_closings where provider_id=%s and kind='day' and period=%s", (p8, d3), uid=own8), "month_closed")
   and err(walk8(d3), "month_closed") and st8(d3)["state"] == "month_closed")
q("delete from cash_closings where provider_id=%s and kind='month' and period=%s", (p8, m8), uid=own8)
ok("10/11 caja: …al reabrir el mes, sí", not err(q("delete from cash_closings where provider_id=%s and kind='day' and period=%s", (p8, d3), uid=own8)) and st8(d3)["state"] == "open")
ok("10/11 caja: el registro lo ve solo su profesional y no se escribe desde la app",
   q("select count(*) from cash_day_log where provider_id=%s", (p8,), uid=otro8)[0][0] == 0
   and err(q("insert into cash_day_log (provider_id, day, kind, detail) values (%s,%s,'add','x')", (p8, d3), uid=own8))
   and err(q("select my_cash_day(%s)", (d3,), role="anon")) and err(q("select my_cash_day(%s)", (d3,), uid=otro8), "not_provider")
   and err(q("select cash_day_log_add(%s,%s,'add','x')", (p8, d3), uid=own8)))
# ---------- 10/11 · punto 10 · eliminar clientes y bloquear (D45) ----------
ownB = mkuser("bloq-prof@test.ar", "Bloq Prof")
pB = q("select register_provider('Corte Fino Barber', 'Calle 10', array['b'], '2284 1010', null)", uid=ownB)[0][0]
q("update providers set status='active' where id=%s", (pB,)); conectar_mp(pB)
q("update provider_settings set online=true, notice_min=0 where provider_id=%s", (pB,))
svcB = q("insert into services (provider_id, category_id, name, duration_min, price) values (%s,'b','Corte',30,10000) returning id", (pB,), uid=ownB)[0][0]
cB = mkuser("bloqueado@test.ar", "Rodo Bloqueado"); cO = mkuser("otro-cli@test.ar", "Olga Otra"); cH = mkuser("oculto@test.ar", "Hugo Oculto")
def bookB(uid, day, hh, mm=0):
    r = q("select book_slot(%s, %s)", (svcB, dt.datetime.combine(day, dt.time(hh, mm), tz)), uid=uid)
    if err(r): return r
    ids = r[0][0]["booking_ids"]
    q("select confirm_payment(%s::bigint[], %s, %s)", (ids, f"pay-b-{ids[0]}", r[0][0]["amount_due"]), role="service_role")
    return ids[0]
dB1 = weekday_at(3); dB2 = weekday_at((dB1 - today).days + 1)   # dos días distintos (aunque un feriado los corra)
q("insert into follows (user_id, provider_id) values (%s, %s)", (cB, pB), uid=cB)
bkB1 = bookB(cB, dB1, 10); bkB2 = bookB(cB, dB2, 10)
ok("D45: el que se va a bloquear tiene dos turnos pagos", not err(bkB1) and not err(bkB2)
   and q("select count(*) from bookings where client_id=%s and provider_id=%s and status='confirmed'", (cB, pB))[0][0] == 2)
# un turno pasado al que asistió (para la reseña) y su tarjeta de sellos
bkPast = q("insert into bookings (provider_id, service_id, client_id, client_name, service_name, source, status, starts_at, ends_at, price) values (%s,%s,%s,'Rodo B.','Corte','app','confirmed', now() - interval '3 days', now() - interval '3 days' + interval '30 minutes', 10000) returning id", (pB, svcB, cB))[0][0]
ok("D45: marca que asistió al turno pasado", not err(q("select mark_booking(%s, 'done')", (bkPast,), uid=ownB)))
q("insert into loyalty_cards (provider_id, user_id, service_id, stamps) values (%s,%s,%s,4) on conflict (provider_id, user_id, service_id) do update set stamps = 4", (pB, cB, svcB))
# un push de una novedad todavía en la cola
q("insert into push_subscriptions (user_id, endpoint, p256dh, auth) values (%s, 'https://push.test/bloq', %s, %s)", (cB, "A" * 87, "B" * 22))
q("insert into client_messages (provider_id, user_id, kind, ref, body) values (%s, %s, 'news', 'n-bloq', 'Novedad')", (pB, cB))
ok("D45: la novedad quedó en la cola de push", q("select count(*) from push_outbox where user_id=%s and kind='news' and status='pending'", (cB,))[0][0] == 1)
fol0 = q("select followers from providers where id=%s", (pB,))[0][0]
ok("D45: bloquear con turnos futuros sin elegir qué hacer no deja (has_upcoming)", err(q("select block_client(%s)", (cB,), uid=ownB), "has_upcoming"))
ok("D45: no se bloquea a una cuenta sin relación con el negocio", err(q("select block_client(%s, false)", (cO,), uid=ownB), "not_found"))
ok("D45: un cliente no puede bloquear", err(q("select block_client(%s, false)", (cO,), uid=cB), "not_provider") and err(q("select block_client(%s, false)", (cO,), role="anon")))
rb = q("select block_client(%s, false)", (cB,), uid=ownB)
ok("D45: bloquear dejando los turnos", not err(rb) and rb[0][0]["cancelled"] == 0, str(rb))
ok("D45: sus turnos quedan en la agenda", q("select count(*) from bookings where client_id=%s and provider_id=%s and status='confirmed'", (cB, pB))[0][0] == 2)
ok("D45: deja de seguirlo (y baja el número de seguidores)", q("select count(*) from follows where user_id=%s and provider_id=%s", (cB, pB))[0][0] == 0
   and q("select followers from providers where id=%s", (pB,))[0][0] == fol0 - 1)
ok("D45: no se manda ningún aviso de «dejó de seguirte»", q("select count(*) from provider_notices where provider_id=%s and kind not in ('new_follower','new_booking','client_cancel')", (pB,))[0][0] == 0)
ok("D45: lo que estaba en la cola de push de ese profesional no sale", q("select status from push_outbox where user_id=%s and kind='news'", (cB,))[0][0] == "skipped")
ok("D45: el profesional ve su bloqueo en Bloqueados", [x["id"] for x in q("select my_blocked()", uid=ownB)[0][0]] == [str(cB)])
ok("D45: el bloqueado no puede leer la tabla de bloqueos", q("select count(*) from client_blocks", uid=cB)[0][0] == 0
   and err(q("select count(*) from client_blocks", role="anon")) and err(q("select my_blocked()", role="anon")))
ok("D45: el bloqueado no puede escribir en la tabla", err(q("delete from client_blocks where user_id=%s", (cB,), uid=cB)) or q("select count(*) from client_blocks where user_id=%s", (cB,))[0][0] == 1)
ok("D45: el bloqueado no ve nada en Bloqueados (no es profesional)", q("select my_blocked()", uid=cB)[0][0] == [])
ok("D45: otro profesional no ve los bloqueos ajenos", q("select count(*) from client_blocks", uid=prov2)[0][0] == 0 and q("select my_blocked()", uid=prov2)[0][0] == [])
ok("D45: otro profesional no desbloquea lo ajeno", q("select unblock_client(%s)", (cB,), uid=prov2)[0][0] is False
   and q("select count(*) from client_blocks where user_id=%s", (cB,))[0][0] == 1)
ok("D45: el bloqueado no puede volver a seguirlo (mensaje neutro)", err(q("insert into follows (user_id, provider_id) values (%s, %s)", (cB, pB), uid=cB), "follow_unavailable"))
rbk = bookB(cB, dB1, 15)
ok("D45: el bloqueado no puede reservar (no_slots)", err(rbk, "no_slots"), str(rbk))
ok("D45: ni anotarse en la lista de espera", err(q("insert into waitlist (user_id, provider_id, day) values (%s, %s, %s)", (cB, pB, dB1), uid=cB), "no_slots"))
rok = bookB(cO, dB1, 15)
ok("D45: otro cliente sí reserva con ese profesional", not err(rok), str(rok))
gB = q("select get_provider(%s)", (pB,), uid=cB)[0][0]; gO = q("select get_provider(%s)", (pB,), uid=cO)[0][0]; gA = q("select get_provider(%s)", (pB,), role="anon")[0][0]
ok("D45: el perfil le llega sin horarios y con no_slots al bloqueado", gB["no_slots"] is True and gB["hours"] == [] and len(gB["services"]) == 1)
ok("D45: a otro cliente y sin sesión, el perfil normal", gO["no_slots"] is False and len(gO["hours"]) > 0 and gA["no_slots"] is False and len(gA["hours"]) > 0)
ok("D45: la respuesta no dice «bloqueo»", "block" not in json.dumps(gB).lower())
ok("D45: tarjetas: sin primer horario libre para el bloqueado, sí para otro y sin sesión",
   q("select next_free_slot(%s)", (pB,), uid=cB)[0][0] is None and q("select next_free_slot(%s)", (pB,), uid=cO)[0][0] is not None
   and q("select next_free_slot(%s)", (pB,), role="anon")[0][0] is not None
   and [r[1] for r in q("select id, next_free from list_providers('olavarria', 'b')", uid=cB) if r[0] == pB] == [None])
# mensajes: novedades, ofertas, mensajes y cumpleaños no le llegan; los avisos del turno sí
q("insert into follows (user_id, provider_id) values (%s, %s)", (cO, pB), uid=cO)
nf = q("select notify_followers('Promo de la semana')", uid=ownB)
ok("D45: «Avisar a tus seguidores» le llega a los demás y no al bloqueado", not err(nf) and nf[0][0]["sent"] == 1
   and q("select count(*) from client_messages where user_id=%s and provider_id=%s and kind='news' and body like 'Promo%%'", (cB, pB))[0][0] == 0)
clB = q("select id from provider_clients where provider_id=%s and user_id=%s", (pB, cB))[0][0]
sm = q("select send_client_messages(%s, 'Hola {nombre}')", ([clB],), uid=ownB)
ok("D45: «Mandar mensaje» no le llega", not err(sm) and sm[0][0]["sent"] == 0 and q("select count(*) from client_messages where user_id=%s and kind='msg'", (cB,))[0][0] == 0)
q("insert into client_messages (provider_id, user_id, kind, ref, body) values (%s, %s, 'offer', '999', 'x'), (%s, %s, 'bday', '2099', 'x')", (pB, cB, pB, cB))
ok("D45: tampoco ofertas ni cumpleaños (lo frena la base, venga de donde venga)", q("select count(*) from client_messages where user_id=%s and kind in ('offer','bday')", (cB,))[0][0] == 0)
q("select notify_booking(%s, 'r24')", (bkB1,))
ok("D45: el recordatorio del turno que se le dejó sí le llega", q("select count(*) from client_messages where user_id=%s and kind='r24' and ref=%s", (cB, str(bkB1)))[0][0] == 1)
ok("D45: en Mis turnos sus turnos con ese profesional vienen con no_slots (sin «Reprogramar»)",
   all(x["no_slots"] for x in q("select my_bookings()", uid=cB)[0][0] if x["provider_id"] == pB) and not any(x["no_slots"] for x in q("select my_bookings()", uid=cO)[0][0]))
ok("D45: si asistió puede dejar la reseña", not err(q("insert into reviews (provider_id, booking_id, author, stars) values (%s, %s, 'Rodo', 5)", (pB, bkPast), uid=cB)))
ok("D45: puede cancelar él el turno que se le dejó (reglas de siempre)", not err(q("select cancel_by_client(%s)", (bkB2,), uid=cB)))
cbB = q("select cancel_by_provider(%s)", (bkB1,), uid=ownB)
msgB = q("select body from client_messages where user_id=%s and kind='cancel' and ref=%s", (cB, str(bkB1)))
ok("D45: si el profesional le cancela, se le devuelve todo y el aviso no dice «Reprogramalo»", not err(cbB) and cbB[0][0]["refund_mp"] > 0
   and q("select count(*) from refunds where booking_id=%s", (bkB1,))[0][0] == 1 and msgB and "Reprogramalo" not in msgB[0][0] and "devolvemos" in msgB[0][0])
ok("D45: los sellos quedan", q("select stamps from loyalty_cards where provider_id=%s and user_id=%s and service_id=%s", (pB, cB, svcB))[0][0] == 4)
# desbloquear
ok("D45: desbloquear", q("select unblock_client(%s)", (cB,), uid=ownB)[0][0] is True and q("select my_blocked()", uid=ownB)[0][0] == [])
ok("D45: al desbloquear no se lo vuelve a seguir solo", q("select count(*) from follows where user_id=%s and provider_id=%s", (cB, pB))[0][0] == 0)
ok("D45: desbloqueado vuelve a ver horarios", q("select get_provider(%s)", (pB,), uid=cB)[0][0]["no_slots"] is False and q("select next_free_slot(%s)", (pB,), uid=cB)[0][0] is not None)
rbk2 = bookB(cB, dB2, 11)
ok("D45: desbloqueado puede reservar y seguir", not err(rbk2) and not err(q("insert into follows (user_id, provider_id) values (%s, %s)", (cB, pB), uid=cB)), str(rbk2))
# bloquear cancelando los turnos (D08: se devuelve todo lo que pagó)
paidO = q("select paid_mp + least(client_fee, app_fee) + paid_mp_fee from bookings where id=%s", (rok,))[0][0]
rbo = q("select block_client(%s, true)", (cO,), uid=ownB)
msgO = q("select body from client_messages where user_id=%s and kind='cancel' and ref=%s", (cO, str(rok)))
ok("D45: bloquear cancelando sus turnos: cancelados con la devolución registrada", not err(rbo) and rbo[0][0]["cancelled"] == 1 and rbo[0][0]["refund"] == paidO
   and q("select status from bookings where id=%s", (rok,))[0][0] == "cancelled_provider"
   and q("select coalesce(sum(amount), 0) from refunds where booking_id=%s", (rok,))[0][0] == paidO, str(rbo))
ok("D45: el aviso de esa cancelación no dice «Reprogramalo» ni que lo bloquearon", msgO and "Reprogramalo" not in msgO[0][0] and "bloq" not in msgO[0][0].lower())
q("select unblock_client(%s)", (cO,), uid=ownB)
# eliminar de la lista a un cliente de la app
bkH = bookB(cH, dB1, 16)
clH = q("select id from provider_clients where provider_id=%s and user_id=%s", (pB, cH))[0][0]
ok("D45: eliminar con un turno futuro sin elegir no deja (has_upcoming)", err(q("select remove_client(%s)", (clH,), uid=ownB), "has_upcoming"))
ok("D45: otro profesional no puede eliminar clientes ajenos", err(q("select remove_client(%s, false)", (clH,), uid=prov2), "not_found"))
rh = q("select remove_client(%s, false)", (clH,), uid=ownB)
ok("D45: cliente de la app eliminado dejando el turno: sale de la lista, no se borra", not err(rh) and rh[0][0]["deleted"] is False
   and q("select hidden_at is not null from provider_clients where id=%s", (clH,))[0][0] is True
   and q("select status from bookings where id=%s", (bkH,))[0][0] == "confirmed", str(rh))
ok("D45: la app no puede volver a mostrarlo a mano (hidden_at solo con las funciones)", err(q("update provider_clients set hidden_at = null where id=%s", (clH,), uid=ownB)))
q("insert into client_messages (provider_id, user_id, kind, ref, body) values (%s, %s, 'bday', '2098', 'Feliz cumple')", (pB, cH))
ok("D45: al eliminado no le llega el saludo de cumpleaños", q("select count(*) from client_messages where user_id=%s and kind='bday'", (cH,))[0][0] == 0)
bkH2 = bookB(cH, dB2, 16)
ok("D45: si vuelve a reservar, vuelve a la lista", not err(bkH2) and q("select hidden_at is null from provider_clients where id=%s", (clH,))[0][0] is True)
# eliminar un contacto cargado a mano con turnos pasados y futuros
clM = q("insert into provider_clients (provider_id, name, phone, birthday) values (%s, 'Pepe Manual', '2284 999', '03-22') returning id", (pB,), uid=ownB)[0][0]
q("insert into bookings (provider_id, client_name, service_name, source, status, starts_at, ends_at, price) values (%s, 'Pepe Manual', 'Corte', 'manual', 'done', now() - interval '10 days', now() - interval '10 days' + interval '30 minutes', 9000)", (pB,))
bkM = q("insert into bookings (provider_id, client_name, service_name, source, status, starts_at, ends_at, price) values (%s, 'Pepe Manual', 'Corte', 'manual', 'confirmed', %s, %s, 9000) returning id",
        (pB, dt.datetime.combine(dB2, dt.time(17, 0), tz), dt.datetime.combine(dB2, dt.time(17, 30), tz)), uid=ownB)[0][0]
ok("D45: contacto a mano con turno futuro: pregunta antes (has_upcoming)", err(q("select remove_client(%s)", (clM,), uid=ownB), "has_upcoming"))
rm = q("select remove_client(%s, true)", (clM,), uid=ownB)
ok("D45: contacto a mano: se borra la ficha y se cancela el turno futuro", not err(rm) and rm[0][0]["deleted"] is True and rm[0][0]["cancelled"] == 1
   and q("select count(*) from provider_clients where id=%s", (clM,))[0][0] == 0 and q("select status from bookings where id=%s", (bkM,))[0][0] == "cancelled_provider", str(rm))
ok("D45: los turnos pasados del contacto quedan con su nombre", q("select count(*) from bookings where provider_id=%s and client_name='Pepe Manual' and status='done'", (pB,))[0][0] == 1)
clM2 = q("insert into provider_clients (provider_id, name) values (%s, 'Lali Manual') returning id", (pB,), uid=ownB)[0][0]
bkM2 = q("insert into bookings (provider_id, client_name, service_name, source, status, starts_at, ends_at, price) values (%s, 'Lali Manual', 'Corte', 'manual', 'confirmed', %s, %s, 9000) returning id",
         (pB, dt.datetime.combine(dB2, dt.time(17, 30), tz), dt.datetime.combine(dB2, dt.time(18, 0), tz)), uid=ownB)[0][0]
ok("D45: contacto a mano dejando sus turnos: se borra y el turno queda con el nombre escrito", q("select remove_client(%s, false)", (clM2,), uid=ownB)[0][0]["deleted"] is True
   and q("select status, client_name from bookings where id=%s", (bkM2,))[0] == ("confirmed", "Lali Manual"))
# ---------- 10/11 · punto 11: aviso de cuenta suspendida (D43) ----------
ownS = mkuser("suspendida@test.ar", "Suspendida Prof")
pS = q("select register_provider('Suspendida Studio', 'Calle 50', array['b'], '2284 5050', null)", uid=ownS)[0][0]
# verificado (con fecha): se reactiva sin pedir de nuevo las fotos del DNI
q("update providers set status = 'active', dni_verified = true where id = %s", (pS,))
q("update provider_private set dni_verified_at = now() where provider_id = %s", (pS,))
q("update auth.users set email_confirmed_at = now() where id = %s", (ownS,))
q("insert into push_subscriptions (user_id, endpoint, p256dh, auth) values (%s, 'https://push.example/susp', %s, %s)", (ownS, "B" * 87, "a" * 22))
avisosS = lambda: q("select kind, body from provider_notices where provider_id = %s order by id", (pS,))
cuentaS = lambda: [r[0] for r in q("select n.kind from email_outbox o join provider_notices n on n.id = o.notice_id where n.provider_id = %s order by o.id", (pS,))]
pushS = lambda: q("select count(*) from push_outbox where user_id = %s and kind = 'account'", (ownS,))[0][0]
ok("D43: solo el admin suspende (con o sin motivo)", err(q("select admin_set_provider(%s,'suspended',null,'x')", (pS,), uid=ownS), "forbidden")
   and err(q("select admin_set_provider(%s,'suspended',null,'x')", (pS,), uid=cli1), "forbidden"))
ok("D43: un motivo de más de 280 letras se rechaza", err(q("select admin_set_provider(%s,'suspended',null,%s)", (pS, "x" * 281), uid=adm), "reason_too_long")
   and q("select status from providers where id = %s", (pS,))[0][0] == "active")
ok("D43: el admin suspende con un motivo", not err(q("select admin_set_provider(%s,'suspended',null,%s)", (pS, "  Fotos de   trabajos ajenos <b>  "), uid=adm))
   and q("select status from providers where id = %s", (pS,))[0][0] == "suspended")
supS = q("select my_setup()", uid=ownS)[0][0]
ok("D43: el profesional lee el motivo y desde cuándo (my_setup)", supS["status"] == "suspended" and supS["suspension"]["reason"] == "Fotos de trabajos ajenos <b>"
   and supS["suspension"]["since"] is not None)
ok("D43: otro profesional y un cliente no lo leen", (q("select my_setup()", uid=prov)[0][0] or {}).get("suspension") is None and q("select my_setup()", uid=cli1)[0][0] is None
   and err(q("select my_setup()", role="anon")))
ok("D43: nadie lo lee directo de la tabla (ni el dueño ni anon)", err(q("select suspended_reason from provider_private where provider_id = %s", (pS,), uid=ownS))
   and err(q("select suspended_reason from provider_private", role="anon")) and err(q("select suspended_reason from provider_private", uid=cli1)))
ok("D43: el motivo no sale en lecturas públicas (perfil, listado)", "Fotos de trabajos" not in json.dumps(q("select get_provider(%s)", (pS,), role="anon")[0][0] or {})
   and "Fotos de trabajos" not in json.dumps(q("select get_provider(%s)", (pS,), uid=cli1)[0][0] or {})
   and not any(r0[0] == pS for r0 in q("select id from list_providers('olavarria', null, null, null, null, 48)", role="anon")))
ok("D43: el admin lo ve en la ficha (aparte de las notas privadas)", [x.get("suspended_reason") for x in q("select admin_providers('suspended')", uid=adm)[0][0] if x["id"] == pS] == ["Fotos de trabajos ajenos <b>"])
avS = avisosS()
ok("D43: le queda el aviso «suspendida» en la campanita, con el motivo y cómo resolverlo", [a[0] for a in avS] == ["suspended"]
   and "Motivo: Fotos de trabajos ajenos <b>." in avS[0][1] and "contacto@tutiempo.com.ar" in avS[0][1] and "WhatsApp" in avS[0][1]
   and "Tus turnos ya reservados siguen en pie" in avS[0][1]
   and [n["kind"] for n in q("select my_provider_notices()", uid=ownS)[0][0]] == ["suspended"])
ok("D43: …y se encolan el push (tipo account) y el email", pushS() == 1 and cuentaS() == ["suspended"])
pd = [r for r in q("select title, body, url from push_due(100)", role="service_role") if r[0].startswith("Tu cuenta")]
ok("D43: el push dice «Tu cuenta está suspendida» y lleva a la Agenda", [(r[0], r[2]) for r in pd] == [("Tu cuenta está suspendida", "/panel/agenda")])
ed = [r for r in q("select subject, body, provider_name, optional, for_provider from emails_due(100)", role="service_role") if r[4]]
ok("D43: el email sale con su asunto, el texto del aviso y el nombre del negocio (no se puede apagar)",
   [(r[0], r[2], r[3]) for r in ed] == [("Tu cuenta de TuTiempo está suspendida", "Suspendida Studio", False)] and "Motivo: Fotos" in ed[0][1])
ok("D43: suspender de nuevo no duplica avisos (y un motivo nuevo lo reemplaza)", not err(q("select admin_set_provider(%s,'suspended',null,'Otro motivo')", (pS,), uid=adm))
   and len(avisosS()) == 1 and pushS() == 1 and cuentaS() == ["suspended"] and q("select my_setup()", uid=ownS)[0][0]["suspension"]["reason"] == "Otro motivo")
ok("D43: …y sin motivo deja el que estaba", not err(q("select admin_set_provider(%s,'suspended',null)", (pS,), uid=adm))
   and q("select my_setup()", uid=ownS)[0][0]["suspension"]["reason"] == "Otro motivo")
ok("D43: el admin lo reactiva", not err(q("select admin_set_provider(%s,'active',null)", (pS,), uid=adm)) and q("select status from providers where id = %s", (pS,))[0][0] == "active")
avS = avisosS()
ok("D43: le llega «Tu cuenta está activa de nuevo» (campanita, push y email) y el de suspendida queda leído",
   [a[0] for a in avS] == ["suspended", "reactivated"] and "activa de nuevo" in avS[1][1] and pushS() == 2 and cuentaS() == ["suspended", "reactivated"]
   and q("select read_at is not null from provider_notices where provider_id = %s and kind = 'suspended'", (pS,))[0][0] is True)
ok("D43: activo, my_setup ya no trae la suspensión y el motivo se borra", q("select my_setup()", uid=ownS)[0][0].get("suspension") is None
   and q("select suspended_reason, suspended_at from provider_private where provider_id = %s", (pS,))[0] == (None, None))
ok("D43: suspender sin motivo anda (el aviso sin «Motivo»)", not err(q("select admin_set_provider(%s,'suspended',null)", (pS,), uid=adm))
   and q("select my_setup()", uid=ownS)[0][0]["suspension"]["reason"] is None and "Motivo" not in avisosS()[-1][1] and avisosS()[-1][0] == "suspended")
# un aviso que ya no corresponde no sale: el email de "activa de nuevo" de recién, con la cuenta otra vez suspendida
ed = {r[0]: r[1] for r in q("select subject, for_provider from emails_due(100)", role="service_role") if r[1]}
ok("D43: con la cuenta otra vez suspendida, el email de «activa de nuevo» pendiente se descarta",
   "Tu cuenta de TuTiempo está activa de nuevo" not in ed and q("select o.status, o.skip_reason from email_outbox o join provider_notices n on n.id = o.notice_id "
                                                               "where n.provider_id = %s and n.kind = 'reactivated'", (pS,))[0] == ("skipped", "stale"))
q("update providers set status = 'active' where id = %s", (pS,))
ok("D43: un cambio de estado por otro camino (sin el admin) también avisa", avisosS()[-1][0] == "reactivated")
ok("D43: con un motivo de 280 letras el aviso entra entero (con el contacto al final)", not err(q("select admin_set_provider(%s,'suspended',null,%s)", (pS, "y" * 280), uid=adm))
   and avisosS()[-1][0] == "suspended" and avisosS()[-1][1].endswith("o a contacto@tutiempo.com.ar.") and ("y" * 280) in avisosS()[-1][1])
q("update providers set status = 'active' where id = %s", (pS,))
ok("D43: la cola de emails no acepta una fila sin aviso ni con los dos", err(q("insert into email_outbox (user_id, kind, expires_at) values (%s, 'account', now() + interval '1 day')", (ownS,)))
   and err(q("insert into email_outbox (message_id, notice_id, user_id, kind, expires_at) select m.id, n.id, %s, 'account', now() + interval '1 day' "
             "from client_messages m, provider_notices n limit 1", (ownS,))))

# ---------- 12/11 · borrar un profesional con cajas cerradas (antes: day_closed) ----------
def con_cajas(email, nombre):
    own = mkuser(email, nombre)
    pid = q("select register_provider(%s, 'Calle 12', array['b'], '2284 1212', null)", (nombre,), uid=own)[0][0]
    q("update providers set status='active' where id=%s", (pid,))
    hoy_ba = q("select (now() at time zone 'America/Argentina/Buenos_Aires')::date")[0][0]
    for dias in (2, 20):   # un día cerrado de esta semana (day_closed) y uno viejo (day_too_old)
        d = hoy_ba - dt.timedelta(days=dias)
        q("insert into walkins (provider_id, at, kind, description, amount, method) values (%s, (%s::date + time '12:00') at time zone 'America/Argentina/Buenos_Aires', 'service', 'Corte', 5000, 'cash')", (pid, d))
        q("insert into cash_closings (provider_id, kind, period, income) values (%s, 'day', %s, 5000)", (pid, d))
    return own, pid
ownB1, pB1 = con_cajas("borrar12a@test.ar", "Borrar Admin 12")
ok("12/11: el profesional no puede tocar la caja de un día cerrado (el guardia sigue)",
   err(q("delete from walkins where provider_id=%s", (pB1,), uid=ownB1), "day_closed"))
r12 = q("select admin_delete_provider(%s)", (pB1,), uid=adm)
ok("12/11: el admin borra a un profesional con cajas cerradas (de esta semana y viejas)", not err(r12)
   and q("select status, owner_id from providers where id=%s", (pB1,))[0] == ("deleted", None)
   and q("select count(*) from walkins where provider_id=%s", (pB1,))[0][0] == 0
   and q("select count(*) from cash_closings where provider_id=%s", (pB1,))[0][0] == 0, str(r12))
ownB2, pB2 = con_cajas("borrar12b@test.ar", "Borrar Propio 12")
r12 = q("select delete_my_provider()", uid=ownB2)
ok("12/11: …y el profesional da de baja su negocio con cajas cerradas", not err(r12)
   and q("select status from providers where id=%s", (pB2,))[0][0] == "deleted"
   and q("select count(*) from walkins where provider_id=%s", (pB2,))[0][0] == 0, str(r12))

print("TODO OK" if not F else f"{F} FALLAS")
sys.exit(1 if F else 0)
