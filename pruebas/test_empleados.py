"""F1 · Empleados (D50, D68): integrantes, carriles y la base de la agenda por integrante.
Parte 1: titulares, servicios por integrante, un carril por integrante (bookings_no_overlap_lane), bloqueos del local,
integrante obligatorio o inactivo (bookings_staff_guard), cuenta que cobra (charge_account_id) y permisos.
Base limpia aparte: emulación de Supabase + TODO_EN_UNO.sql."""
import base64, json, sys, uuid, datetime as dt
from zoneinfo import ZoneInfo
import psycopg

DSN = sys.argv[1] if len(sys.argv) > 1 else "host=/tmp port=54329 dbname=tt_emp user=postgres"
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


def manual(pid, owner, start, staff=None, source="manual", minutes=30):
    cols = "provider_id, source, status, starts_at, ends_at, client_name" + (", staff_id" if staff else "")
    vals = "%s, %s, 'confirmed', %s, %s, 'Cliente a mano'" + (", %s" if staff else "")
    args = [pid, source, start, start + dt.timedelta(minutes=minutes)] + ([staff] if staff else [])
    return q(f"insert into bookings ({cols}) values ({vals}) returning id, staff_id", args, uid=owner)


owner = mkuser("sofi@emp.ar", "Sofía")
owner2 = mkuser("max@emp.ar", "Max")
cli = mkuser("ana@emp.ar", "Ana")
pid, acc = negocio(owner, "Sofía Estudio", "30111001", "2284 1")
pid2, acc2 = negocio(owner2, "Barbería Max", "30111002", "2284 2")

# ---------- titulares y servicios ----------
tit = q("select id, name, active from provider_staff where provider_id = %s and is_default", (pid,))
ok("un negocio nuevo nace con su titular, activo y con el nombre del negocio", len(tit) == 1 and tit[0][1:] == ("Sofía Estudio", True), tit)
tit = tit[0][0]
tit2 = one("select id from provider_staff where provider_id = %s and is_default", (pid2,))
sv = one("insert into services (provider_id, category_id, name, duration_min, price) values (%s, 'b', 'Corte', 30, 10000) returning id", (pid,), uid=owner)
ok("un servicio nuevo va al titular", q("select staff_id from service_staff where service_id = %s", (sv,)) == [(tit,)])

# ---------- negocio de una persona: todo igual que hoy ----------
r = one("select book_slot(%s, %s)", (sv, at(2, 10)), uid=cli)
b1 = r["booking_ids"][0]
ok("con un solo integrante, la reserva de la app va al titular y sin cuenta que cobra (null = la principal)",
   q("select staff_id, charge_account_id from bookings where id = %s", (b1,)) == [(tit, None)])
m = manual(pid, owner, at(2, 11))
ok("con un solo integrante, el turno a mano sin integrante va al titular (una app vieja sigue andando)", not err(m) and m[0][1] == tit, m)
ok("dos turnos a la misma hora en un negocio de una persona siguen chocando", err(manual(pid, owner, at(2, 11, 15)), "bookings_no_overlap_lane"))

# ---------- un segundo integrante (las funciones del panel llegan en la parte 2) ----------
pablo = one("insert into provider_staff (provider_id, name, sort) values (%s, 'Pablo', 1) returning id", (pid,))
sv2 = one("insert into services (provider_id, category_id, name, duration_min, price) values (%s, 'b', 'Barba', 30, 5000) returning id", (pid,), uid=owner)
ok("con equipo, un servicio nuevo va a todos los integrantes activos (D68 (10))",
   sorted(r[0] for r in q("select staff_id from service_staff where service_id = %s", (sv2,))) == sorted([tit, pablo]))
ok("con equipo, el turno a mano tiene que decir de quién es (staff_required)", err(manual(pid, owner, at(3, 9)), "staff_required"))
mp_ = manual(pid, owner, at(3, 9), pablo)
mt_ = manual(pid, owner, at(3, 9), tit)
ok("dos integrantes a la misma hora no chocan (un carril cada uno)", not err(mp_) and not err(mt_) and mp_[0][1] == pablo, (mp_, mt_))
ok("el mismo integrante a la misma hora choca", err(manual(pid, owner, at(3, 9, 15), pablo), "bookings_no_overlap_lane"))
ok("un bloqueo de todo el local choca con el turno de cualquier integrante", err(manual(pid, owner, at(3, 9), source="block"), "bookings_no_overlap_lane"))
blk = manual(pid, owner, at(3, 14), source="block", minutes=60)
ok("un bloqueo del local queda sin integrante", not err(blk) and blk[0][1] is None, blk)
ok("…y frena a todos los integrantes en ese rato",
   err(manual(pid, owner, at(3, 14, 30), pablo), "bookings_no_overlap_lane") and err(manual(pid, owner, at(3, 14, 30), tit), "bookings_no_overlap_lane"))
ok("un bloqueo de un integrante (vacaciones) solo frena a ese integrante",
   not err(manual(pid, owner, at(3, 16), pablo, source="block", minutes=60)) and not err(manual(pid, owner, at(3, 16), tit))
   and err(manual(pid, owner, at(3, 16, 30), pablo), "bookings_no_overlap_lane"))
ok("no se puede agendar con un integrante de otro negocio", err(manual(pid, owner, at(3, 18), tit2), "bookings_staff_fk"))
ok("la app no escribe la cuenta que cobra",
   err(q("insert into bookings (provider_id, source, status, starts_at, ends_at, staff_id, charge_account_id) values (%s,'manual','confirmed',%s,%s,%s,%s)",
         (pid, at(3, 19), at(3, 19, 30), tit, acc), uid=owner)))

# ---------- integrante inactivo («no atiendo», baja) ----------
q("update provider_staff set active = false where id = %s", (pablo,))
ok("con un integrante inactivo no se agenda (staff_unavailable, como horario ocupado)", err(manual(pid, owner, at(4, 9), pablo), "staff_unavailable"))
m = manual(pid, owner, at(4, 9))
ok("sin integrante, va al único activo", not err(m) and m[0][1] == tit, m)
q("update provider_staff set active = (id = %s) where provider_id = %s", (pablo, pid))   # la dueña «no atiende»
m = manual(pid, owner, at(4, 10))
ok("D68 (14): si la dueña marcó «no atiendo», un turno a mano nunca queda a su nombre", not err(m) and m[0][1] == pablo, m)
ok("…ni eligiéndola", err(manual(pid, owner, at(4, 11), tit), "staff_unavailable"))

# pago tardío de un hold de un integrante que se dio de baja → devolución (slot_taken), nunca sin turno ni devolución
r = one("select book_slot(%s, %s)", (sv, at(5, 10)), uid=cli)
bh = r["booking_ids"][0]
ok("la reserva de la app va al único integrante activo (Pablo)", one("select staff_id from bookings where id = %s", (bh,)) == pablo)
q("update bookings set hold_expires_at = now() - interval '1 minute' where id = %s", (bh,))
q("select expire_holds(null)")
q("update provider_staff set active = (id = %s) where provider_id = %s", (tit, pid))
q("update app_settings set deposit_commission_pct = 0")
due = one("select deposit + client_fee + mp_fee from bookings where id = %s", (bh,))
res = one("select confirm_payment(%s::bigint[], 'P-EMP-1', %s, p_provider => %s, p_account => %s, p_fee_mp => 0)", ([bh], due, pid, acc), role="service_role")
ok("pago tardío de un integrante dado de baja: se registra y se devuelve todo (slot_taken)",
   res.get("refunded") == 1 and one("select status from bookings where id = %s", (bh,)) == "expired"
   and q("select reason from refunds where booking_id = %s", (bh,)) == [("slot_taken",)], res)

# «Deshacer asistió» con un integrante inactivo no es un compromiso nuevo: no se frena
done_b = one("insert into bookings (provider_id, source, status, starts_at, ends_at, staff_id) values (%s,'manual','done', now() - interval '3 hours', now() - interval '150 minutes', %s) returning id", (pid, pablo))
ok("un turno atendido de un integrante inactivo puede volver a Confirmado (Deshacer asistió)",
   not err(q("update bookings set status = 'confirmed' where id = %s", (done_b,))))

# ---------- permisos ----------
ok("el dueño ve sus integrantes", sorted(r[0] for r in q("select id from provider_staff", uid=owner)) == sorted([tit, pablo]))
ok("otro dueño no ve los integrantes ajenos ni sus servicios",
   q("select count(*) from provider_staff where provider_id = %s", (pid,), uid=owner2)[0][0] == 0
   and q("select count(*) from service_staff where provider_id = %s", (pid,), uid=owner2)[0][0] == 0)
ok("el público no lee las tablas de integrantes (solo por la ficha)",
   all(err(q(f"select * from {t}", role="anon")) for t in ("provider_staff", "service_staff", "staff_hours", "booking_staff_log")))
ok("nadie de la app lee la cuenta vinculada de un integrante (user_id)", err(q("select user_id from provider_staff", uid=owner)))
ok("el dueño no escribe los integrantes directo (solo por funciones)",
   err(q("insert into provider_staff (provider_id, name) values (%s, 'X')", (pid,), uid=owner))
   and err(q("update provider_staff set active = true where id = %s", (pablo,), uid=owner))
   and err(q("insert into service_staff values (%s, %s, %s)", (sv, pablo, pid), uid=owner)))
ok("todas las tablas nuevas tienen RLS",
   one("select bool_and(relrowsecurity) from pg_class where relname in ('provider_staff','service_staff','staff_hours','booking_staff_log')"))

# ---------- invariantes ----------
ok("cada negocio tiene exactamente un titular",
   one("select count(*) from providers p where (select count(*) from provider_staff s where s.provider_id = p.id and s.is_default) <> 1") == 0)
ok("ningún turno de la app o a mano queda sin integrante", one("select count(*) from bookings where source in ('app','manual') and staff_id is null") == 0)
ok("todos los turnos quedan sin cuenta que cobra (null = la principal) en F1", one("select count(*) from bookings where charge_account_id is not null") == 0)

print("TODO OK" if not F else f"{F} FALLAS")
sys.exit(1 if F else 0)
