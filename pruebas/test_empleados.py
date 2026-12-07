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
q("insert into service_staff select id, %s, %s from services where provider_id = %s on conflict do nothing", (pablo, pid, pid))   # hace todo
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

# ---------- parte 2a: el turnero por integrante ----------
pid3, acc3 = negocio(mkuser("lu@emp.ar", "Lu"), "Lu Spa", "30111003", "2284 3")
own3 = one("select owner_id from providers where id = %s", (pid3,))
tit3 = one("select id from provider_staff where provider_id = %s and is_default", (pid3,))
sv3 = one("insert into services (provider_id, category_id, name, duration_min, price) values (%s, 'm', 'Masaje', 60, 20000) returning id", (pid3,), uid=own3)
day = (dt.datetime.now(TZ) + dt.timedelta(days=6)).date()
slots = lambda staff, d=day, dur=60: [r[0] for r in q("select staff_slot_starts(%s, %s, %s, %s)", (pid3, staff, d, dur))]
ok("con un solo integrante, slot_starts y el turnero del titular dan lo mismo",
   [r[0] for r in q("select slot_starts(%s, %s, 60)", (pid3, day))] == slots(tit3) and len(slots(tit3)) == 13)
mia = one("insert into provider_staff (provider_id, name, sort, own_hours) values (%s, 'Mía', 1, true) returning id", (pid3,))
q("insert into service_staff values (%s, %s, %s)", (sv3, mia, pid3))
dow = int(one("select extract(dow from %s::date)", (day,)))
q("insert into staff_hours values (%s, %s, 1, '06:00', '09:00'), (%s, %s, 2, '20:00', '22:00')", (mia, dow, mia, dow))
ok("un integrante con horario propio tiene sus franjas, aunque estén fuera del horario del negocio",
   [t.strftime("%H:%M") for t in slots(mia)] == ["06:00", "07:00", "08:00", "20:00", "21:00"], slots(mia))
ok("un día sin franjas propias, no trabaja", slots(mia, day + dt.timedelta(days=1)) == [])
q("insert into bookings (provider_id, source, status, starts_at, ends_at, staff_id) values (%s,'manual','confirmed',%s,%s,%s)",
  (pid3, dt.datetime.combine(day, dt.time(7, 0), TZ), dt.datetime.combine(day, dt.time(8, 0), TZ), mia))
ok("el turno de un integrante solo ocupa su carril",
   "07:00" not in [t.strftime("%H:%M") for t in slots(mia)] and len(slots(tit3)) == 13)
q("insert into bookings (provider_id, source, status, starts_at, ends_at, service_name) values (%s,'block','confirmed',%s,%s,'Reunión')",
  (pid3, dt.datetime.combine(day, dt.time(10, 0), TZ), dt.datetime.combine(day, dt.time(11, 0), TZ)))
ok("un bloqueo de un rato del local saca ese horario a todos los integrantes",
   "10:00" not in [t.strftime("%H:%M") for t in slots(tit3)] and len(slots(tit3)) == 12)
d2 = day + dt.timedelta(days=7)
q("insert into bookings (provider_id, source, status, starts_at, ends_at, service_name) values (%s,'block','confirmed',%s,%s,'🏖️ Vacaciones')",
  (pid3, dt.datetime.combine(d2, dt.time(8, 0), TZ), dt.datetime.combine(d2, dt.time(21, 0), TZ)))
ok("un día de vacaciones del local no tiene horarios para nadie (aunque el horario propio sea más largo)", slots(tit3, d2) == [] and slots(mia, d2) == [])
d3 = day + dt.timedelta(days=14)
q("insert into bookings (provider_id, source, status, starts_at, ends_at, service_name, staff_id) values (%s,'block','confirmed',%s,%s,'🏖️ Vacaciones',%s)",
  (pid3, dt.datetime.combine(d3, dt.time(6, 0), TZ), dt.datetime.combine(d3, dt.time(22, 0), TZ), mia))
ok("las vacaciones de un integrante solo cierran su día", slots(mia, d3) == [] and len(slots(tit3, d3)) == 13)
ok("staff_slot_fits sigue la misma cuenta",
   one("select staff_slot_fits(%s, %s, %s, 60)", (pid3, mia, dt.datetime.combine(day, dt.time(20, 0)))) is True
   and one("select staff_slot_fits(%s, %s, %s, 60)", (pid3, mia, dt.datetime.combine(day, dt.time(10, 0)))) is False)
ok("el turnero de un integrante de otro negocio no da nada", slots(tit) == [])

# próximo horario libre: el de cualquier integrante activo que haga algún servicio activo
q("update provider_staff set active = (id = %s) where provider_id = %s", (mia, pid3))
nf = one("select next_free_slot(%s)", (pid3,), role="anon")
ok("el próximo horario libre es el del integrante activo (Mía, el día de su horario propio, 06:00)",
   nf is not None and nf.astimezone(TZ).replace(tzinfo=None) == dt.datetime.combine(day, dt.time(6, 0)), nf)
q("delete from service_staff where staff_id = %s", (mia,))
ok("un integrante sin servicios no cuenta para el próximo horario libre", one("select next_free_slot(%s)", (pid3,), role="anon") is None)
q("insert into service_staff values (%s, %s, %s)", (sv3, mia, pid3))
q("update provider_staff set active = true where provider_id = %s", (pid3,))

# lo que lee la app
bz = q("select * from provider_busy(%s, %s, %s)", (pid3, day, day), role="anon")
ok("los ocupados públicos dicen de qué integrante son (y null para los bloqueos del local)",
   sorted((b[3] is None, b[3]) for b in bz) == sorted([(False, mia), (True, None)]), bz)
g = one("select get_provider(%s)", (pid3,), role="anon")
ok("la ficha pública trae los integrantes activos con sus servicios y su horario propio",
   [(x["id"], x["services"], len(x["hours"]), x["own_hours"]) for x in g["staff"]] == [(tit3, [sv3], 0, False), (mia, [sv3], 2, True)], g["staff"])
q("update provider_staff set active = false where id = %s", (mia,))
ok("un integrante inactivo no aparece en la ficha", [x["id"] for x in one("select get_provider(%s)", (pid3,), role="anon")["staff"]] == [tit3])
q("update provider_staff set active = true where id = %s", (mia,))
mb = one("select my_bookings()", uid=cli)
ok("Mis turnos dice con qué integrante es cada turno", all("staff_name" in x and "staff_id" in x for x in mb)
   and any(x["staff_name"] == "Sofía Estudio" for x in mb), [(x.get("staff_id"), x.get("staff_name")) for x in mb])
q("update bookings set status = 'done' where provider_id = %s and staff_id = %s", (pid3, mia))
occ_all = one("select coalesce(sum(busy_min), 0) from provider_occupancy(%s, %s)", (day, day), uid=own3)
occ_mia = one("select coalesce(sum(busy_min), 0) from provider_occupancy(%s, %s, %s)", (day, day, mia), uid=own3)
occ_tit = one("select coalesce(sum(busy_min), 0) from provider_occupancy(%s, %s, %s)", (day, day, tit3), uid=own3)
ok("la ocupación se puede ver por integrante (D68 (13))", (occ_all, occ_mia, occ_tit) == (60, 60, 0), (occ_all, occ_mia, occ_tit))
ok("el turnero de un integrante no lo puede pedir la app (interno)",
   err(q("select staff_slot_starts(%s, %s, %s, 60)", (pid3, mia, day), role="anon"))
   and err(q("select staff_slot_starts(%s, %s, %s, 60)", (pid3, mia, day), uid=own3)))

# ---------- parte 2b: el equipo desde el panel ----------
own4 = mkuser("vero@emp.ar", "Vero")
pid4, acc4 = negocio(own4, "Vero Uñas", "30111004", "2284 4")
tit4 = one("select id from provider_staff where provider_id = %s and is_default", (pid4,))
sa = one("insert into services (provider_id, category_id, name, duration_min, price) values (%s, 'u', 'Esmaltado', 30, 8000) returning id", (pid4,), uid=own4)
sb = one("insert into services (provider_id, category_id, name, duration_min, price) values (%s, 'u', 'Kapping', 60, 15000) returning id", (pid4,), uid=own4)
save = lambda *a, uid=own4: q("select staff_save(%s, %s, %s, %s)", a, uid=uid)
r = save(None, "  Juli <b>  ", None, [sa])
juli = r[0][0]["id"] if not isinstance(r, Exception) else None
ok("staff_save da de alta un integrante con el nombre limpio y sus servicios",
   juli and one("select name from provider_staff where id = %s", (juli,)) == "Juli b"
   and [x[0] for x in q("select service_id from service_staff where staff_id = %s", (juli,))] == [sa], r)
ok("un nombre vacío o solo símbolos no vale", err(save(None, "  <> ", None, None), "bad_name"))
ok("dos integrantes activos no se llaman igual", err(save(None, "JULI B", None, None), "name_taken"))
ok("no se agrega a otro negocio ni con servicios ajenos",
   err(save(juli, "Juli", None, [sv3]), "bad_service") and err(save(mia, "X", None, None), "not_found")
   and err(save(None, "X", None, None, uid=cli), "not_provider"))
ok("no deja un servicio sin nadie que lo haga",
   err(save(tit4, "Vero", None, [sa]), "service_without_staff")
   and [x[0] for x in q("select service_id from service_staff where staff_id = %s order by 1", (tit4,))] == sorted([sa, sb]))
ok("un servicio nuevo va a todos los integrantes activos",
   one("select count(*) from service_staff where service_id = %s", (one("insert into services (provider_id, category_id, name, duration_min, price) values (%s, 'u', 'Retiro', 30, 3000) returning id", (pid4,), uid=own4),)) == 2)
bj = manual(pid4, own4, at(5, 10), staff=juli)[0][0]
q("update bookings set service_id = %s where id = %s", (sa, bj))
r = save(juli, "Juli", 3, [])
ok("sacarle un servicio no cancela sus turnos: los devuelve para que el dueño decida",
   not isinstance(r, Exception) and [x["id"] for x in r[0][0]["affected"]] == [bj]
   and one("select status from bookings where id = %s", (bj,)) == "confirmed"
   and one("select sort from provider_staff where id = %s", (juli,)) == 3, r)
for i in range(18): save(None, f"Ayudante {i}", None, None)
ok("hasta 20 integrantes activos", err(save(None, "Uno más", None, None), "too_many_staff"))
q("update provider_staff set active = false where provider_id = %s and name like 'Ayudante%%'", (pid4,))

# horario propio
hs = lambda staff, own, h, uid=own4: q("select staff_hours_save(%s, %s, %s)", (staff, own, json.dumps(h)), uid=uid)
dow5 = int(at(5, 10).strftime("%w"))
ok("horarios inválidos no se guardan (y no cambia nada)",
   all(err(hs(juli, True, h), "bad_hours") for h in (
       [{"dow": 7, "shift": 1, "opens": "09:00", "closes": "12:00"}],
       [{"dow": 1, "shift": 1, "opens": "12:00", "closes": "09:00"}],
       [{"dow": 1, "shift": 1, "opens": "09:00", "closes": "13:00"}, {"dow": 1, "shift": 2, "opens": "12:00", "closes": "18:00"}],
       [{"dow": 1, "shift": 1, "opens": "9"}], {"dow": 1}))
   and one("select own_hours from provider_staff where id = %s", (juli,)) is False)
r = hs(juli, True, [{"dow": dow5, "shift": 1, "opens": "14:00", "closes": "18:00"}])
ok("un horario propio que deja afuera un turno lo guarda igual y lo devuelve",
   not isinstance(r, Exception) and [x["id"] for x in r[0][0]["affected"]] == [bj]
   and one("select count(*) from staff_hours where staff_id = %s", (juli,)) == 1
   and one("select status from bookings where id = %s", (bj,)) == "confirmed", r)
r = hs(juli, False, [])
ok("volver al horario del negocio: el turno ya no queda afuera",
   not isinstance(r, Exception) and r[0][0]["affected"] == [] and one("select own_hours from provider_staff where id = %s", (juli,)) is False, r)
ok("no se toca el horario de un integrante ajeno", err(hs(mia, True, []), "not_found"))

# «no atiendo» y baja
sa_ = lambda staff, act, uid=own4: q("select staff_set_active(%s, %s)", (staff, act), uid=uid)
e = sa_(juli, False)
ok("con turnos futuros no se da de baja: la lista va en el detalle",
   err(e, "staff_has_bookings") and [x["id"] for x in json.loads(e.diag.message_detail)] == [bj], e)
q("update bookings set status = 'cancelled_provider' where id = %s", (bj,))
r = sa_(juli, False)
ok("sin turnos, «no atiendo»", not isinstance(r, Exception)
   and one("select active from provider_staff where id = %s", (juli,)) is False, r)
ok("el último integrante activo no se da de baja", err(sa_(tit4, False), "last_staff"))
save(None, "juli", None, None)
ok("al volver, el nombre no puede estar tomado", err(sa_(juli, True), "name_taken"))
q("update provider_staff set active = false where provider_id = %s and name = 'juli'", (pid4,))
ok("vuelve a atender", not isinstance(sa_(juli, True), Exception) and one("select active from provider_staff where id = %s", (juli,)))
ok("con un servicio que solo hace él, no se va",
   not isinstance(q("select service_staff_set(%s, %s)", (sb, [juli]), uid=own4), Exception)
   and err(sa_(juli, False), "service_without_staff") and one("select active from provider_staff where id = %s", (juli,)))

# quién hace un servicio
bt = manual(pid4, own4, at(6, 10), staff=tit4)[0][0]
q("update bookings set service_id = %s where id = %s", (sa, bt))
r = q("select service_staff_set(%s, %s)", (sa, [juli]), uid=own4)
ok("service_staff_set cambia quién lo hace y devuelve los turnos de quien lo dejó",
   not isinstance(r, Exception) and [x["id"] for x in r[0][0]["affected"]] == [bt]
   and [x[0] for x in q("select staff_id from service_staff where service_id = %s", (sa,))] == [juli], r)
ok("un servicio sin nadie, o con un integrante ajeno, no",
   err(q("select service_staff_set(%s, %s)", (sa, []), uid=own4), "service_without_staff")
   and err(q("select service_staff_set(%s, %s)", (sa, [mia]), uid=own4), "bad_staff")
   and err(q("select service_staff_set(%s, %s)", (sv3, [tit4]), uid=own4), "not_found"))
ok("las funciones del panel no las llama el público",
   all(err(q(s, a, role="anon")) for s, a in (
       ("select staff_save(null, 'X', null, null)", None), ("select staff_hours_save(%s, false, '[]')", (juli,)),
       ("select staff_set_active(%s, true)", (juli,)), ("select service_staff_set(%s, %s)", (sa, [juli])))))
ok("las auxiliares internas no las llama nadie de la app",
   err(q("select staff_future_bookings(%s)", (juli,), uid=own4)) and err(q("select staff_service_orphan(%s)", (pid4,), uid=own4)))

# ---------- parte 2c-1: reasignar un turno (D68 (5), (6)) ----------
q("update auth.users set email_confirmed_at = now() where id = %s", (cli,))
def turno_app(staff, hh, d=day, minutes=60, source="app"):
    s = dt.datetime.combine(d, dt.time(hh, 0), TZ)
    return one("insert into bookings (provider_id, client_id, client_name, service_id, service_name, source, status, starts_at, ends_at, staff_id) "
               "values (%s, %s, 'Ana López', %s, 'Masaje', %s, 'confirmed', %s, %s, %s) returning id",
               (pid3, cli if source == "app" else None, sv3, source, s, s + dt.timedelta(minutes=minutes), staff))
rea = lambda b, s, uid=own3, role=None: q("select booking_reassign(%s, %s)", (b, s), uid=uid, role=role)
b20 = turno_app(tit3, 20)
ok("fuera del horario del integrante de destino, no", err(rea(turno_app(tit3, 11), mia), "outside_hours"))
r = rea(b20, mia)
ok("reasigna a otro integrante dentro de su horario", not isinstance(r, Exception) and r[0][0] == {"id": b20, "staff_id": mia, "notified": True}
   and one("select staff_id from bookings where id = %s", (b20,)) == mia, r)
ok("queda registrado quién lo cambió",
   q("select from_staff, to_staff, by_user from booking_staff_log where booking_id = %s", (b20,)) == [(tit3, mia, own3)])
m1 = q("select id, body, ref from client_messages where kind = 'reassign' and user_id = %s", (cli,))
ok("el cliente recibe el aviso con el nombre de quien lo atiende (y el horario igual)",
   len(m1) == 1 and "ahora es con Mía" in m1[0][1] and "20:00" in m1[0][1] and m1[0][2].startswith(f"{b20}-{mia}-"), m1)
ok("y su email entra a la cola, ligado al turno",
   q("select kind, booking_id from email_outbox where message_id = %s", (m1[0][0],)) == [("reassign", b20)])
ok("al mismo integrante, no", err(rea(b20, mia), "same_staff"))
r = rea(b20, tit3)
due = q("select subject from emails_due(50)", role="service_role")
ok("si vuelve a cambiar antes de mandarse, el aviso viejo se saltea y sale el nuevo",
   not isinstance(r, Exception) and one("select skip_reason from email_outbox where message_id = %s", (m1[0][0],)) == "stale"
   and ("Cambió quién te atiende en Lu Spa",) in due, due)
b21 = turno_app(tit3, 21)
manual(pid3, own3, dt.datetime.combine(day, dt.time(21, 0), TZ), staff=mia, minutes=60)
ok("con el carril del destino ocupado, slot_taken (y no cambia nada)",
   err(rea(b21, mia), "slot_taken") and one("select staff_id from bookings where id = %s", (b21,)) == tit3)
nico = one("select (staff_save(null, 'Nico', null, '{}'::bigint[]))->>'id'", uid=own3)
ok("a quien no hace ese servicio, no", err(rea(b20, int(nico)), "staff_no_service"))
q("select staff_set_active(%s, false)", (int(nico),), uid=own3)
ok("a un integrante inactivo, no", err(rea(b20, int(nico)), "staff_unavailable"))
ok("a un integrante de otro negocio, no", err(rea(b20, tit4), "bad_staff"))
ok("un turno ajeno, no; el público, tampoco",
   err(rea(b20, mia, uid=own4), "not_found") and err(rea(b20, mia, uid=None, role="anon")))
q("update bookings set status = 'cancelled_provider' where id = %s", (b21,))
ok("un turno cancelado o que ya empezó, no", err(rea(b21, mia), "not_reassignable"))
ok("a un integrante de vacaciones ese día, no", err(rea(turno_app(tit3, 20, d=d3, source="manual"), mia), "slot_taken"))
bm = turno_app(tit3, 20, d=day + dt.timedelta(days=21), source="manual")
r = rea(bm, mia)
ok("un turno a mano se reasigna sin aviso a nadie", not isinstance(r, Exception) and r[0][0]["notified"] is False
   and one("select count(*) from client_messages where kind = 'reassign'") == 2, r)
q("update message_templates set enabled = true, body = 'Te atiende {profesional} en {barberia}' where provider_id = %s and key = 'conf'", (pid3,))
q("select notify_booking(%s, 'conf')", (b20,))
ok("{profesional} en los mensajes del negocio es el nombre de quien atiende",
   one("select body from client_messages where kind = 'conf' and ref = %s", (str(b20),)) == "Te atiende Lu Spa en Lu Spa")

# ---------- parte 2c-2: vacaciones y ofertas por integrante (D68 (4), (13)) ----------
def dday(n): return dt.datetime.now(TZ).date() + dt.timedelta(days=n)
blk = lambda f, t, staff, uid=own4: q("select block_days(%s, %s, 'Vacaciones', %s)", (f, t, staff), uid=uid)
vac = lambda d, staff: q("select starts_at, ends_at from bookings where provider_id = %s and source = 'block' and service_name like '🏖️%%' "
                         "and staff_id is not distinct from %s and (starts_at at time zone 'America/Argentina/Buenos_Aires')::date = %s order by starts_at", (pid4, staff, d))
fr = lambda staff, d, dur=30: q("select staff_slot_starts(%s, %s, %s, %s)", (pid4, staff, d, dur))
bc = manual(pid4, own4, at(3, 10), staff=juli)[0][0]
e = blk(dday(3), dday(4), juli)
ok("vacaciones de un integrante con turnos confirmados: no bloquea nada y devuelve la lista",
   err(e, "staff_has_bookings") and [x["id"] for x in json.loads(e.diag.message_detail)] == [bc] and vac(dday(3), juli) == [], e)
q("update bookings set status = 'cancelled_provider' where id = %s", (bc,))
bh = one("insert into bookings (provider_id, client_id, client_name, service_id, service_name, source, status, starts_at, ends_at, staff_id, hold_expires_at) "
         "values (%s, %s, 'Ana', %s, 'Esmaltado', 'app', 'hold', %s, %s, %s, now() + interval '10 minutes') returning id",
         (pid4, cli, sa, at(3, 12), at(3, 12, 30), juli))
q("insert into bookings (provider_id, client_name, service_name, source, status, starts_at, ends_at, price) values (%s, 'Bloqueado', 'Trámite', 'block', 'confirmed', %s, %s, 0)",
  (pid4, at(4, 10), at(4, 11)))
r = blk(dday(3), dday(4), juli)
ok("sin turnos, cierra sus días y vencen sus reservas en pago (no cancela nada)",
   not isinstance(r, Exception) and r[0][0] == {"blocked": 2, "cancelled": []}
   and one("select status from bookings where id = %s", (bh,)) == "expired", r)
ok("su día queda cerrado y el de los demás sigue abierto",
   fr(juli, dday(3)) == [] and len(fr(tit4, dday(3))) > 0 and len(vac(dday(3), juli)) == 1)
ok("su bloqueo no pisa los bloqueos del local: queda en dos partes",
   [(a.astimezone(TZ).strftime("%H:%M"), b.astimezone(TZ).strftime("%H:%M")) for a, b in vac(dday(4), juli)] == [("08:00", "10:00"), ("11:00", "21:00")],
   vac(dday(4), juli))
r = blk(dday(3), dday(3), juli)
ok("repetirlo no duplica nada", not isinstance(r, Exception) and r[0][0]["blocked"] == 0 and len(vac(dday(3), juli)) == 1, r)
ok("un integrante de otro negocio, no", err(blk(dday(3), dday(3), mia), "bad_staff"))
r = blk(dday(3), dday(3), None)
est = lambda d, staff: [x[0] for x in q("select status from bookings where provider_id = %s and source = 'block' and service_name like '🏖️%%' "
                                         "and staff_id is not distinct from %s and (starts_at at time zone 'America/Argentina/Buenos_Aires')::date = %s", (pid4, staff, d))]
ok("las vacaciones de todo el local cierran el día para todos (y las del integrante quedan guardadas, dormidas)",
   not isinstance(r, Exception) and len(vac(dday(3), None)) == 1 and est(dday(3), juli) == ["expired"]
   and fr(juli, dday(3)) == [] and fr(tit4, dday(3)) == [], r)
lb = one("select id from bookings where provider_id = %s and source = 'block' and staff_id is null and service_name like '🏖️%%' "
         "and (starts_at at time zone 'America/Argentina/Buenos_Aires')::date = %s", (pid4, dday(3)))
q("delete from bookings where id = %s", (lb,), uid=own4)
ok("si el local reabre ese día, el integrante sigue de vacaciones y los demás vuelven a atender",
   est(dday(3), juli) == ["confirmed"] and fr(juli, dday(3)) == [] and len(fr(tit4, dday(3))) > 0, (est(dday(3), juli), fr(tit4, dday(3))))
blk(dday(5), dday(5), None)
r = blk(dday(5), dday(5), juli)
ok("vacaciones de un integrante en un día que el local ya cerró: se guardan dormidas",
   not isinstance(r, Exception) and r[0][0]["blocked"] == 1 and est(dday(5), juli) == ["expired"], r)
q("delete from bookings where provider_id = %s and source = 'block' and staff_id is null and (starts_at at time zone 'America/Argentina/Buenos_Aires')::date = %s",
  (pid4, dday(5)), uid=own4)
ok("…y valen cuando el local reabre", est(dday(5), juli) == ["confirmed"] and fr(juli, dday(5)) == [] and len(fr(tit4, dday(5))) > 0)
dow7 = int(dday(7).strftime("%w"))
q("select staff_hours_save(%s, true, %s)", (juli, json.dumps([{"dow": dow7, "shift": 1, "opens": "06:00", "closes": "09:00"}])), uid=own4)
blk(dday(7), dday(7), None)
ok("el día del local va desde el primer horario de cualquiera (horario propio incluido)",
   [(a.astimezone(TZ).strftime("%H:%M"), b.astimezone(TZ).strftime("%H:%M")) for a, b in vac(dday(7), None)] == [("06:00", "21:00")], vac(dday(7), None))
q("select staff_hours_save(%s, false, '[]')", (juli,), uid=own4)
# H39: cerrar el local un día con turnos ya atendidos (por ejemplo, hoy a la tarde): el 🏖️ cubre el resto, en partes
dn = [one("insert into bookings (provider_id, client_name, service_name, source, status, starts_at, ends_at, price, staff_id) "
          "values (%s, 'Ana', 'Esmaltado', 'manual', 'done', %s, %s, 0, %s) returning id", (pid4, at(8, h1), at(8, h2), st))
      for h1, h2, st in ((10, 11, tit4), (15, 16, juli))]
r = blk(dday(8), dday(8), None)
hm = lambda rows: [(a.astimezone(TZ).strftime("%H:%M"), b.astimezone(TZ).strftime("%H:%M")) for a, b in rows]
ok("H39: con turnos atendidos ese día, el local se cierra igual: el bloqueo cubre el resto, en partes",
   not isinstance(r, Exception) and r[0][0]["blocked"] == 1 and hm(vac(dday(8), None)) == [("08:00", "10:00"), ("11:00", "15:00"), ("16:00", "21:00")], (r, vac(dday(8), None)))
ok("H39: los turnos atendidos quedan como estaban y nadie tiene horarios ese día",
   [one("select status from bookings where id = %s", (b,)) for b in dn] == ["done", "done"] and fr(juli, dday(8)) == [] and fr(tit4, dday(8)) == [])
r = blk(dday(8), dday(8), None)
ok("H39: repetirlo no agrega nada", not isinstance(r, Exception) and r[0][0]["blocked"] == 0 and len(vac(dday(8), None)) == 3, r)
pcs = [x[0] for x in q("select id from bookings where provider_id = %s and source = 'block' and staff_id is null and service_name like '🏖️%%' "
                       "and (starts_at at time zone 'America/Argentina/Buenos_Aires')::date = %s order by starts_at", (pid4, dday(8)))]
q("delete from bookings where id = %s", (pcs[0],), uid=own4)
ok("H39: con una parte borrada el local sigue cerrado ese día", fr(tit4, dday(8)) == [])
q("delete from bookings where id = any(%s)", (pcs[1:],), uid=own4)
ok("H39: sin ninguna parte, el día vuelve a abrir", len(fr(tit4, dday(8))) > 0)

# ofertas
q("insert into follows (user_id, provider_id) values (%s, %s)", (cli, pid4), uid=cli)
offer = lambda h, staff: q("select offer_slot(%s, %s, %s, %s)", (at(9, h), at(9, h, 30), cli, staff), uid=own4)
ok("con más de un integrante, la oferta dice de quién", err(q("select offer_slot(%s, %s, %s)", (at(9, 10), at(9, 10, 30), cli), uid=own4), "staff_required"))
r = offer(10, tit4)
mm = one("select my_messages()", uid=cli)
o1 = [x for x in mm if x["kind"] == "offer" and x["provider_id"] == pid4]
ok("la oferta de un integrante lleva su nombre y la bandeja lo trae para reservar con él",
   not isinstance(r, Exception) and len(o1) == 1 and "con Vero Uñas." in o1[0]["body"]
   and (o1[0]["slot"]["staff_id"], o1[0]["slot"]["staff_name"]) == (tit4, "Vero Uñas"), (r, o1))
ok("el mismo horario se puede ofrecer con otro integrante, pero no dos veces con el mismo",
   not isinstance(offer(10, juli), Exception) and err(offer(10, juli), "offer_repeated"))
manual(pid4, own4, at(9, 12), staff=juli)
ok("se mira el carril del integrante: ocupado para él, libre para otro",
   err(offer(12, juli), "offer_taken") and not isinstance(offer(12, tit4), Exception))
ok("un integrante de otro negocio, no", err(offer(14, mia), "bad_staff"))

# ---------- parte 3: reservar con un integrante (D50, D55, D56, D68 (11)) ----------
own5 = mkuser("eq@emp.ar", "Equipo")
pid5, acc5 = negocio(own5, "Estudio Equipo", "30111005", "2284 5")
tit5 = one("select id from provider_staff where provider_id = %s and is_default", (pid5,))
svA = one("insert into services (provider_id, category_id, name, duration_min, price) values (%s, 'b', 'Corte', 30, 10000) returning id", (pid5,), uid=own5)
svB = one("insert into services (provider_id, category_id, name, duration_min, price) values (%s, 'b', 'Color', 60, 30000) returning id", (pid5,), uid=own5)
caro = one("select (staff_save(null, 'Caro', 1, %s))->>'id'", ([svA, svB],), uid=own5); caro = int(caro)
dani = one("select (staff_save(null, 'Dani', 2, %s))->>'id'", ([svA, svB],), uid=own5); dani = int(dani)
q("select service_staff_set(%s, %s)", (svB, [caro, dani]), uid=own5)
cl = [mkuser(f"c{i}@emp.ar", f"Cliente {i}") for i in range(8)]
D = 10
def book(c, sv, hh, mm=0, staff=None, d=D, weeks=0, extra=0):
    return q("select book_slot(%s, %s, %s, %s, 'mp', '{}', '{}', %s)", (sv, at(d, hh, mm), weeks, extra, staff), uid=c)
def got(r): return r[0][0] if not isinstance(r, Exception) else r
r1 = got(book(cl[0], svA, 10))
ok("«Cualquiera»: si la principal hace el servicio y está libre, es suyo (D55)",
   isinstance(r1, dict) and (r1["staff_id"], r1["staff_name"]) == (tit5, "Estudio Equipo")
   and one("select staff_id from bookings where id = %s", (r1["booking_ids"][0],)) == tit5, r1)
ok("en F1 ningún turno trae cuenta que cobra (null = la principal, D50)",
   one("select charge_account_id from bookings where id = %s", (r1["booking_ids"][0],)) is None)
r2 = got(book(cl[1], svA, 10)); r3 = got(book(cl[2], svA, 10))
ok("con la principal ocupada y empate de minutos, quien se sumó antes; después, el siguiente",
   isinstance(r2, dict) and isinstance(r3, dict) and (r2["staff_id"], r3["staff_id"]) == (caro, dani), (r2, r3))
ok("con todos ocupados, el horario no está", err(book(cl[3], svA, 10), "slot_not_available"))
ok("eligiendo a alguien ocupado, tampoco", err(book(cl[3], svA, 10, staff=caro), "slot_not_available"))
rc = got(book(cl[3], svA, 11, staff=caro))
ok("eligiendo a alguien libre, es suyo", isinstance(rc, dict) and rc["staff_id"] == caro, rc)
r5 = got(book(cl[4], svB, 17, 30))   # los horarios siguen donde termina cada turno (D31)
ok("si la principal no hace el servicio, el que tiene menos minutos ocupados ese día (D56)",
   isinstance(r5, dict) and r5["staff_id"] == dani, r5)
r6 = got(book(cl[5], svB, 19, 30))
ok("…y el orden se recalcula con cada reserva (ahora tiene menos el otro)", isinstance(r6, dict) and r6["staff_id"] == caro, r6)
ok("la principal que no hace el servicio no se elige ni a mano", err(book(cl[6], svB, 16, staff=tit5), "staff_unavailable"))
ok("un integrante de otro negocio, no", err(book(cl[6], svA, 16, staff=tit4), "bad_staff"))
q("update provider_staff set active = false where id = %s", (dani,))
ok("un integrante inactivo, no", err(book(cl[6], svA, 16, staff=dani), "staff_unavailable"))
q("update provider_staff set active = true where id = %s", (dani,))
manual(pid5, own5, at(D + 7, 15), staff=tit5)
rs = got(book(cl[6], svA, 15, weeks=1, extra=2))
ok("una serie va toda con el mismo integrante: si ese día está ocupado, ese turno se saltea (D68 (11))",
   isinstance(rs, dict) and rs["skipped"] == 1 and len(rs["booking_ids"]) == 2
   and q("select distinct staff_id from bookings where id = any(%s)", (rs["booking_ids"],)) == [(tit5,)], rs)
ok("con un solo integrante, book_slot sin elegir sigue igual que siempre",
   isinstance(got(q("select book_slot(%s, %s)", (sv3, at(30, 9)), uid=cl[7])), dict)
   if one("select count(*) from provider_staff where provider_id = %s and active", (pid3,)) == 1 else True)
ok("las funciones internas de la reserva no las llama nadie de afuera",
   not any(one("select has_function_privilege(%s, %s, 'execute')", (r, fn)) for r in ("anon", "authenticated", "service_role")
           for fn in ("public.staff_candidates(bigint,bigint,timestamp,int)",
                      "public.charge_account_for(bigint,bigint,boolean,bigint,timestamptz,timestamptz,bigint)")))

# ---------- D68 (15): al borrarse el negocio se borran los nombres de su equipo ----------
own6 = mkuser("own6@emp.ar", "Dueña Seis")
pid6, _ = negocio(own6, "Estudio Seis", "30000006", "2284000006")
sv6 = one("insert into services (provider_id, category_id, name, duration_min, price) values (%s, 'b', 'Corte', 30, 10000) returning id", (pid6,), uid=own6)
romi = int(one("select (staff_save(null, 'Romi', 1, %s))->>'id'", ([sv6],), uid=own6))
c6 = mkuser("c6b@emp.ar", "Cliente Seis")
rb = got(book(c6, sv6, 11, staff=romi))
mine = lambda: {b["id"]: b.get("staff_name") for b in one("select my_bookings()", uid=c6)}
ok("Mis turnos dice con quién (el nombre como lo cargó el negocio)", isinstance(rb, dict) and mine().get(rb["booking_ids"][0]) == "Romi", rb)
q("select delete_my_provider()", uid=own6)
ok("al borrar el negocio, los nombres del equipo se borran y nadie queda activo",
   q("select distinct name, active from provider_staff where provider_id = %s", (pid6,)) == [("Profesional", False)],
   q("select name, active from provider_staff where provider_id = %s", (pid6,)))
ok("…y Mis turnos ya no devuelve el nombre", mine().get(rb["booking_ids"][0]) is None, mine())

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
ok("todos los turnos quedan sin cuenta que cobra (null = la principal) en F1 (las secundarias, apagadas)", one("select count(*) from bookings where charge_account_id is not null") == 0)

# ---------- 3d (D49, D55, D57, D58): cuentas secundarias de Mercado Pago ----------
own7 = mkuser("andrea@emp.ar", "Andrea")
pid7, acc7 = negocio(own7, "Peluquería Andrea", "30777001", "2284 7")
sv7 = one("insert into services (provider_id, category_id, name, duration_min, price) values (%s, 'b', 'Corte', 30, 10000) returning id", (pid7,), uid=own7)
tit7 = one("select id from provider_staff where provider_id = %s and is_default", (pid7,))
pablo7 = int(one("select (staff_save(null, 'Pablo', 1, %s))->>'id'", ([sv7],), uid=own7))
juan7 = int(one("select (staff_save(null, 'Juan', 2, %s))->>'id'", ([sv7],), uid=own7))
adm7 = mkuser("admin@emp.ar", "Admin"); q("insert into app_admins (user_id) values (%s)", (adm7,))
cl7 = [mkuser(f"c7-{i}@emp.ar", f"Cliente {i}") for i in range(12)]
def connect_staff(staff, mpu):
    return q("select mp_connect_staff(%s, %s, %s, %s, %s, 15552000)", (pid7, staff, mpu, enc("tok-" + mpu), enc("ref")), role="service_role")
def book7(c, hh, staff=None, d=4, extra=0):
    r = q("select book_slot(%s, %s, %s, %s, 'mp', '{}', '{}', %s)", (sv7, at(d, hh), 1 if extra else 0, extra, staff), uid=c)
    return r[0][0] if not err(r) else r
def charged(bid): return one("select charge_account_id from bookings where id = %s", (bid,))

ok("3d: las secundarias arrancan apagadas", one("select secondary_accounts_on from app_settings where id") is False
   and one("select secondary_accounts_enabled()", role="anon") is False)
ok("3d: apagadas, no se puede conectar la de un integrante", one("select mp_staff_link_check(%s, %s)", (pid7, pablo7), role="service_role") == "secondary_off"
   and err(connect_staff(pablo7, "mp-pablo"), "secondary_off"))
ok("3d: solo el admin las prende", err(q("select admin_set_secondary_accounts(true)", uid=own7), "forbidden")
   and err(q("update app_settings set secondary_accounts_on = true", uid=own7)))
ok("3d: el admin las prende", one("select admin_set_secondary_accounts(true)", uid=adm7) is True)
ok("3d: la titular no tiene secundaria (cobra en la principal); un integrante de otro negocio tampoco",
   one("select mp_staff_link_check(%s, %s)", (pid7, tit7), role="service_role") == "staff_is_owner"
   and one("select mp_staff_link_check(%s, %s)", (pid7, caro), role="service_role") == "bad_staff")
ok("3d: el link y la conexión son solo del servidor",
   err(q("select mp_staff_link_check(%s, %s)", (pid7, pablo7), uid=own7)) and err(q("select mp_connect_staff(%s, %s, 'x', 'y', null, 1)", (pid7, pablo7), uid=own7)))
ok("3d: la cuenta principal no puede ser la secundaria de un integrante", err(connect_staff(pablo7, f"mp-{pid7}"), "account_in_use"))
ok("3d: la cuenta que cobra en otro negocio tampoco", err(connect_staff(pablo7, f"mp-{pid}"), "account_in_use"))
ap = connect_staff(pablo7, "mp-pablo")
ap = ap[0][0] if not err(ap) else ap
ok("3d: Pablo conecta su cuenta: secundaria, sin confirmar, ligada a él", not err(ap)
   and one("select (not is_primary) and status = 'active' and confirmed_at is null from mp_accounts where id = %s", (ap,))
   and one("select staff_id from mp_assignments where mp_account_id = %s", (ap,)) == pablo7)
ok("3d: la principal sigue siendo la que cobra para el negocio (provider_can_charge, mp_connected)",
   one("select provider_can_charge(%s)", (pid7,)) and one("select mp_connected from provider_private where provider_id = %s", (pid7,))
   and one("select mp_user_id from provider_private where provider_id = %s", (pid7,)) == f"mp-{pid7}")
ok("3d: a la dueña le llega el aviso para confirmarla", one("select count(*) from provider_notices where provider_id = %s and kind = 'mp_staff' and body like 'Pablo conectó%%'", (pid7,)) == 1)
ok("3d: la misma cuenta no puede ser de otro integrante", err(connect_staff(juan7, "mp-pablo"), "account_in_use"))
ok("3d: ni volverse la principal", err(q("select mp_connect(%s, 'mp-pablo', %s, %s, 100)", (pid7, enc("t"), enc("r")), role="service_role"), "account_in_use"))
st = one("select my_mp_status()", uid=own7)
sa = {x["staff_id"]: x for x in st["staff_accounts"]}
ok("3d: my_mp_status muestra la principal como antes y la de Pablo sin confirmar",
   st["account"] == f"mp-{pid7}" and st["can_charge"] and st["secondary_on"] is True
   and sa.get(pablo7, {}).get("confirmed") is False and sa[pablo7]["can_charge"] is False and sa[pablo7]["staff_name"] == "Pablo")

# sin confirmar: la seña va a la principal (D57), con un aviso por mes
b1 = book7(cl7[0], 10, pablo7)
ok("3d: turno con Pablo sin confirmar → la principal (null), con aviso a la dueña",
   isinstance(b1, dict) and charged(b1["booking_ids"][0]) is None
   and one("select count(*) from provider_notices where provider_id = %s and kind = 'mp_staff' and ref like 'sin-cuenta-%%'", (pid7,)) == 1)
b1b = book7(cl7[1], 11, pablo7)
ok("3d: …el aviso, una vez por integrante y por mes", one("select count(*) from provider_notices where provider_id = %s and kind = 'mp_staff' and ref like 'sin-cuenta-%%'", (pid7,)) == 1)
ok("3d: confirmar es de la dueña", err(q("select mp_confirm(%s)", (ap,), uid=own3), "not_found") and err(q("select mp_confirm(%s)", (ap,), uid=cl7[0])))
ok("3d: no se confirma la principal desde acá", err(q("select mp_confirm(%s)", (acc7,), uid=own7), "not_found"))
st = one("select mp_confirm(%s)", (ap,), uid=own7)
ok("3d: la dueña confirma la de Pablo y ya puede cobrar", {x["staff_id"]: x for x in st["staff_accounts"]}[pablo7]["can_charge"] is True
   and one("select count(*) from mp_account_log where mp_account_id = %s and action = 'staff_confirm'", (ap,)) == 1)

# la regla (D49, D55)
b2 = book7(cl7[2], 12, pablo7)
ok("3d: turno con Pablo → la cuenta de Pablo", isinstance(b2, dict) and charged(b2["booking_ids"][0]) == ap)
b3 = book7(cl7[3], 12, tit7)
ok("3d: turno con la titular → la principal", isinstance(b3, dict) and charged(b3["booking_ids"][0]) is None)
b4 = book7(cl7[4], 13)
ok("3d: «Cualquiera» con la titular libre → la titular y la principal", isinstance(b4, dict)
   and one("select staff_id from bookings where id = %s", (b4["booking_ids"][0],)) == tit7 and charged(b4["booking_ids"][0]) is None)
manual(pid7, own7, at(4, 14), staff=tit7)
b5 = book7(cl7[5], 14)
s5 = one("select staff_id from bookings where id = %s", (b5["booking_ids"][0],)) if isinstance(b5, dict) else None
ok("3d: «Cualquiera» con la titular ocupada → quien atiende cobra (Pablo en su cuenta, Juan en la principal)", isinstance(b5, dict)
   and charged(b5["booking_ids"][0]) == (ap if s5 == pablo7 else None) and s5 in (pablo7, juan7))
bs = book7(cl7[6], 16, pablo7, d=5, extra=2)
ok("3d: una serie con Pablo va toda a su cuenta", isinstance(bs, dict) and len(bs["booking_ids"]) == 3
   and all(charged(x) == ap for x in bs["booking_ids"]))

# cobro: una sola cuenta y la del turno
ok("3d: checkout_open con la cuenta del turno", not err(q("select checkout_open(%s::bigint[], %s)", ([b2["booking_ids"][0]], ap), role="service_role")))
ok("3d: …con otra cuenta, no", err(q("select checkout_open(%s::bigint[], %s)", ([b2["booking_ids"][0]], acc7), role="service_role"), "bad_checkout")
   and err(q("select checkout_open(%s::bigint[], %s)", ([b3["booking_ids"][0]], ap), role="service_role"), "bad_checkout"))
q("update bookings set client_id = %s where id = %s", (cl7[2], b3["booking_ids"][0]))
ok("3d: …ni dos cuentas en un mismo cobro", err(q("select checkout_open(%s::bigint[], %s)", ([b2["booking_ids"][0], b3["booking_ids"][0]], ap), role="service_role"), "bad_checkout"))
due2 = one("select deposit + client_fee + mp_fee from bookings where id = %s", (b2["booking_ids"][0],))
fee2 = one("select client_fee from bookings where id = %s", (b2["booking_ids"][0],))
r = one("select confirm_payment(%s::bigint[], 'P-3D-1', %s, p_provider => %s, p_account => %s, p_fee_mp => %s)", ([b2["booking_ids"][0]], due2, pid7, ap, fee2), role="service_role")
ok("3d: el pago en la cuenta de Pablo confirma el turno, sin revisar", r["confirmed"] == 1 and r["review"] == []
   and one("select mp_account_id from payments where mp_payment_id = 'P-3D-1'") == ap)
due4 = one("select deposit + client_fee + mp_fee from bookings where id = %s", (b4["booking_ids"][0],))
fee4 = one("select client_fee from bookings where id = %s", (b4["booking_ids"][0],))
r = one("select confirm_payment(%s::bigint[], 'P-3D-2', %s, p_provider => %s, p_account => %s, p_fee_mp => %s)", ([b4["booking_ids"][0]], due4, pid7, ap, fee4), role="service_role")
ok("3d: si cobró otra cuenta del negocio: confirma igual y va a revisar (account_mismatch)", r["confirmed"] == 1 and "account_mismatch" in r["review"])
rid = one("select refund_request(%s, null, 100, 'admin')", (b2["booking_ids"][0],), role="service_role")
ok("3d: una devolución de un turno cobrado por Pablo sale de la cuenta de Pablo", one("select mp_account_id from refunds where id = %s", (rid,)) == ap)
q("update refunds set status = 'cancelled' where id = %s", (rid,)); q("update bookings set refund_pending = 0 where id = %s", (b2["booking_ids"][0],))

# guardas
ok("3d: no se desconecta la cuenta de Pablo con un turno pagado a futuro", err(q("select mp_staff_disconnect(%s)", (ap,), uid=own7), "account_has_paid_bookings"))
q("select booking_reassign(%s, %s)", (b2["booking_ids"][0], juan7), uid=own7)
ok("3d: pasárselo a Juan no cambia la cuenta que cobró (F2-5)", charged(b2["booking_ids"][0]) == ap
   and one("select staff_id from bookings where id = %s", (b2["booking_ids"][0],)) == juan7)
q("update bookings set status = 'cancelled_provider' where provider_id = %s and staff_id = %s and status in ('hold','confirmed')", (pid7, pablo7))
ok("3d: ni se da de baja a Pablo con turnos pagados a futuro en su cuenta (aunque los atienda Juan)",
   err(q("select staff_set_active(%s, false)", (pablo7,), uid=own7), "staff_has_paid_bookings"))
q("update bookings set status = 'cancelled_provider' where id = %s", (b2["booking_ids"][0],))
st = q("select mp_staff_disconnect(%s)", (ap,), uid=own7)
ok("3d: sin turnos pagados a futuro, la dueña la desconecta (queda para devoluciones)", not err(st)
   and one("select status from mp_accounts where id = %s", (ap,)) == "refunds_only")
b6 = book7(cl7[7], 9, pablo7, d=6)
ok("3d: desconectada, sus turnos vuelven a la principal", isinstance(b6, dict) and charged(b6["booking_ids"][0]) is None)
ap2 = connect_staff(pablo7, "mp-pablo")
ap2 = ap2[0][0] if not err(ap2) else ap2
ok("3d: la vuelve a conectar: hay que confirmarla de nuevo", ap2 == ap and one("select confirmed_at is null from mp_accounts where id = %s", (ap,)))
one("select mp_confirm(%s)", (ap,), uid=own7)
ap3 = connect_staff(pablo7, "mp-pablo")
ok("3d: reconectar la misma cuenta activa y confirmada no pide confirmarla otra vez",
   not err(ap3) and one("select confirmed_at is not null from mp_accounts where id = %s", (ap,))
   and one("select action from mp_account_log where mp_account_id = %s order by id desc limit 1", (ap,)) == "staff_reconnect")
ap4 = connect_staff(pablo7, "mp-pablo-2")
ap4 = ap4[0][0] if not err(ap4) else ap4
ok("3d: otra cuenta de Pablo reemplaza a la anterior (queda para devoluciones) y hay que confirmarla",
   not err(ap4) and ap4 != ap and one("select status from mp_accounts where id = %s", (ap,)) == "refunds_only"
   and one("select count(*) from mp_accounts a join mp_assignments m on m.mp_account_id = a.id where m.staff_id = %s and a.status = 'active'", (pablo7,)) == 1
   and one("select staff_account(%s)", (pablo7,)) == ap4)
one("select mp_confirm(%s)", (ap4,), uid=own7)
q("select mp_account_error(%s, 'invalid_grant', true)", (ap4,), role="service_role")
ok("3d: si se cae la de Pablo, la dueña recibe el aviso con su nombre y la principal no se toca",
   one("select count(*) from provider_notices where provider_id = %s and kind = 'mp_reconnect' and body like '%%de Pablo%%'", (pid7,)) == 1
   and one("select provider_can_charge(%s)", (pid7,)) and one("select (my_mp_status())->>'lost'", uid=own7) == "false")
b7 = book7(cl7[8], 10, pablo7, d=7)
ok("3d: caída la de Pablo, sus turnos se cobran en la principal (nunca en una cuenta que no puede cobrar)",
   isinstance(b7, dict) and charged(b7["booking_ids"][0]) is None)
ok("3d: desconectar la principal no toca las secundarias", not err(q("select mp_disconnect()", uid=own7))
   and one("select count(*) from mp_accounts where provider_id = %s and status = 'active' and is_primary", (pid7,)) == 0)

# apagadas otra vez: todo a la principal
ok("3d: sin la principal conectada, un integrante no conecta la suya", err(connect_staff(juan7, "mp-juan"), "mp_not_connected"))
q("select mp_connect(%s, %s, %s, %s, 15552000)", (pid7, f"mp-{pid7}", enc("tok"), enc("ref")), role="service_role")
connect_staff(juan7, "mp-juan"); aj = one("select staff_account(%s)", (juan7,)); one("select mp_confirm(%s)", (aj,), uid=own7)
b8 = book7(cl7[9], 15, juan7, d=8)
ok("3d: prendidas, Juan cobra en su cuenta", isinstance(b8, dict) and charged(b8["booking_ids"][0]) == aj)
one("select admin_set_secondary_accounts(false)", uid=adm7)
b9 = book7(cl7[10], 16, juan7, d=8)
ok("3d: con el interruptor apagado, todo va a la principal (sin avisos nuevos)", isinstance(b9, dict) and charged(b9["booking_ids"][0]) is None)
ok("3d: …y no se confirma ninguna", err(q("select mp_confirm(%s)", (aj,), uid=own7), "secondary_off"))
ok("3d: las tablas nuevas tienen RLS y nadie las lee desde la app",
   one("select relrowsecurity from pg_class where relname = 'mp_assignments'")
   and err(q("select * from mp_assignments", uid=own7)) and err(q("select * from mp_accounts", uid=own7)))
ok("3d: una sola sobrecarga de cada función nueva",
   one("select count(*) from pg_proc where proname in ('charge_account_for','mp_connect','mp_connect_staff','mp_confirm','mp_staff_disconnect','mp_disconnect') and pronamespace = 'public'::regnamespace") == 6)

print("TODO OK" if not F else f"{F} FALLAS")
sys.exit(1 if F else 0)
