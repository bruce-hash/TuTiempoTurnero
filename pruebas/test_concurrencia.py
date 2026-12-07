"""Reservas a la vez (P0, Caso 5 del análisis de impacto): conexiones reales de Postgres contra el mismo horario.
Fija el comportamiento de hoy antes de tocar book_slot (núcleo de reserva) y la constraint (integrantes, F1):
  · muchos clientes piden el mismo horario a la vez → uno solo gana, el resto recibe slot_taken (o slot_not_available
    si llega cuando el ganador ya confirmó) (casos a y b: hoy todo va al carril del titular);
  · una inserción que choca con otra todavía sin confirmar espera: si la primera confirma, la segunda da slot_taken; si
    vuelve atrás, la segunda pasa;
  · pago tardío contra una reserva nueva (caso g): uno solo se queda con el horario y, si pierde el pago, queda
    registrado con su devolución (un pago aprobado nunca queda sin turno ni sin devolución).
Sincronización con barreras y mirando quién espera a quién en Postgres (pg_blocking_pids), nunca con sleep fijo.
Base limpia aparte: emulación de Supabase + TODO_EN_UNO.sql."""
import base64, json, sys, threading, time, uuid, datetime as dt
from zoneinfo import ZoneInfo
import psycopg

DSN = sys.argv[1] if len(sys.argv) > 1 else "host=/tmp port=54329 dbname=tt_conc user=postgres"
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


def at(days, hh, mm=0):
    # "hoy" de Buenos Aires, como la base (el CI corre en UTC)
    return dt.datetime.combine(dt.datetime.now(TZ).date() + dt.timedelta(days=days), dt.time(hh, mm), TZ)


def mkuser(email, name):
    u = uuid.uuid4()
    q("insert into auth.users (id, email, raw_user_meta_data) values (%s, %s, %s)", (u, email, json.dumps({"full_name": name})))
    return u


def enc(text):
    return "v1:" + base64.b64encode(b"iv-de-prueba").decode() + ":" + base64.b64encode(text.encode()).decode()


class Tx:
    """Una transacción abierta en su propia conexión, con la sesión de un cliente o de service_role."""
    def __init__(self, uid=None, role=None):
        self.c = psycopg.connect(DSN, autocommit=True)
        self.pid = self.c.info.backend_pid
        self.cur = self.c.cursor()
        self.cur.execute("begin")
        r = role or "authenticated"
        claims = {"role": r, **({"sub": str(uid)} if uid else {})}
        self.cur.execute("select set_config('request.jwt.claims', %s, true)", (json.dumps(claims),))
        self.cur.execute(f"set local role {r}")

    def run(self, sql, args=None):
        """Ejecuta sin cerrar la transacción. Devuelve el primer valor o la excepción (y entonces vuelve atrás)."""
        try:
            self.cur.execute(sql, args)
            return self.cur.fetchone()[0] if self.cur.description else None
        except Exception as e:
            self.cur.execute("rollback")
            return e

    def end(self, commit=True):
        try:
            self.cur.execute("commit" if commit else "rollback")
        finally:
            self.c.close()


def code(r):
    if isinstance(r, Exception):
        for k in ("slot_taken", "slot_not_available"):
            if k in str(r): return k
        return str(r)[:80]
    return "ok"


def wait_blocked(waiter_pid, holder_pid, limit=15):
    """Espera a que la conexión waiter quede trabada por holder (la inserción espera a la otra transacción)."""
    end = time.monotonic() + limit
    while time.monotonic() < end:
        if holder_pid in (one("select pg_blocking_pids(%s)", (waiter_pid,)) or []):
            return True
        time.sleep(0.01)   # sondeo del estado, no sincronización: la condición la decide Postgres
    return False


def in_thread(fn):
    out = {}
    th = threading.Thread(target=lambda: out.setdefault("r", fn()))
    th.start()
    return th, out


# ---------- Datos: un negocio con Mercado Pago, servicio de $10.000 (seña 50% + comisión 10% del precio = $6.000) ----------
owner = mkuser("prov@conc.ar", "Prov Concurrencia")
pid = one("select register_provider('Prov Concurrencia', 'Calle 1', array['b'], '2284 000999', '30999111')", uid=owner)
q("update providers set status = 'active' where id = %s", (pid,))
q("update provider_settings set online = true, notice_min = 0, step_min = 30, ahead_days = 60, deposit_pct = 50, pay_mode = 'deposit' where provider_id = %s", (pid,))
q("delete from provider_hours where provider_id = %s", (pid,))
q("insert into provider_hours select %s, g, 1, '08:00', '21:00' from generate_series(0, 6) g", (pid,))
q("update app_settings set deposit_commission_pct = 10")
acc = one("select mp_connect(%s, 'mp-conc', %s, %s, 15552000)", (pid, enc("tok"), enc("ref")), role="service_role")
sv = one("insert into services (provider_id, category_id, name, duration_min, price) values (%s, 'b', 'Corte', 30, 10000) returning id", (pid,), uid=owner)
N = 20
clients = [mkuser(f"cli{i}@conc.ar", f"Cliente {i}") for i in range(N)]
ok("datos de la prueba listos", acc and sv)


def taken_at(start):
    return one("select count(*) from bookings where provider_id = %s and starts_at = %s and status in ('hold','confirmed')", (pid, start))


# ---------- a/b) muchos clientes, el mismo horario, al mismo tiempo ----------
start = at(3, 10)
results = [None] * N
barrier = threading.Barrier(N)


who = clients


def attempt(i):
    tx = Tx(uid=who[i])
    barrier.wait()
    r = tx.run("select book_slot(%s, %s)", (sv, start))
    results[i] = code(r)
    tx.end(commit=not isinstance(r, Exception))


# el que llega cuando el ganador ya confirmó ve el horario ocupado antes de insertar (slot_not_available, «Ese horario ya
# no está disponible»); el que choca en la inserción, slot_taken («Ese horario se acaba de ocupar»). Sin «deadlock
# detected»: las inserciones del mismo negocio van en fila (bookings_insert_queue). Cinco rondas, porque el deadlock
# dependía del orden en que llegaban (en el CI falló 1 de 2 veces, en local casi nunca).
rounds = []
for rnd in range(5):
    start = at(3, 10 + rnd)
    who = clients if rnd == 0 else [mkuser(f"r{rnd}c{i}@conc.ar", f"Ronda {rnd} {i}") for i in range(N)]
    results = [None] * N
    barrier = threading.Barrier(N)
    ths = [threading.Thread(target=attempt, args=(i,)) for i in range(N)]
    [t.start() for t in ths]; [t.join() for t in ths]
    rounds.append((results.count("ok") == 1 and results.count("slot_taken") + results.count("slot_not_available") == N - 1
                   and taken_at(start) == 1, results))
ok(f"{N} reservas a la vez del mismo horario (5 rondas): gana una sola y las demás reciben slot_taken o slot_not_available",
   all(r[0] for r in rounds), [r[1] for r in rounds if not r[0]])
ok("en la base queda un solo turno en cada horario", all(taken_at(at(3, 10 + rnd)) == 1 for rnd in range(5)))

# ---------- la inserción espera a la otra transacción sin confirmar ----------
for commit in (True, False):
    start = at(4, 11 if commit else 12)
    a = Tx(uid=clients[0]); b = Tx(uid=clients[1])
    ra = a.run("select book_slot(%s, %s)", (sv, start))
    th, out = in_thread(lambda: b.run("select book_slot(%s, %s)", (sv, start)))
    blocked = wait_blocked(b.pid, a.pid)
    # espera en la fila del negocio (candado), no dentro del índice: así nunca se traban entre sí
    queued = one("select count(*) from pg_locks where pid = %s and not granted and locktype = 'advisory'", (b.pid,)) == 1
    a.end(commit=commit)
    th.join()
    rb = out["r"]; b.end(commit=not isinstance(rb, Exception))
    if commit:
        ok("la segunda reserva espera en la fila del negocio (candado), no en el índice", queued)
        ok("la segunda reserva espera a la primera sin confirmar y, al confirmarse la primera, recibe slot_taken",
           code(ra) == "ok" and blocked and code(rb) == "slot_taken", (code(ra), blocked, code(rb)))
    else:
        ok("si la primera vuelve atrás, la segunda (que esperaba) se queda con el horario",
           code(ra) == "ok" and blocked and code(rb) == "ok" and taken_at(start) == 1, (code(ra), blocked, code(rb)))

# ---------- g) pago tardío contra una reserva nueva ----------
def late_hold(start, cli):
    bid = one("select book_slot(%s, %s)", (sv, start), uid=cli)["booking_ids"][0]
    q("update bookings set hold_expires_at = now() - interval '1 minute' where id = %s", (bid,))
    q("select expire_holds(null)")
    return bid


PAY = ("select confirm_payment(%s::bigint[], %s, 6000, p_provider => %s, p_account => %s, p_fee_mp => 1000)")


def pay_state(bid, pay_id):
    st = one("select status from bookings where id = %s", (bid,))
    out = one("select outcome from payments where mp_payment_id = %s", (pay_id,))
    ref = q("select amount, reason from refunds where booking_id = %s", (bid,))
    return st, out, ref


# g1) el cliente nuevo confirma primero (sin cerrar), el pago espera → el pago se registra y se devuelve
start = at(5, 9)
b1 = late_hold(start, clients[2])
nb = Tx(uid=clients[3])
rn = nb.run("select book_slot(%s, %s)", (sv, start))
pay_tx = Tx(role="service_role")
th, out = in_thread(lambda: pay_tx.run(PAY, ([b1], "P-G1", pid, acc)))
blocked = wait_blocked(pay_tx.pid, nb.pid)
nb.end(commit=True); th.join()
rp = out["r"]; pay_tx.end(commit=not isinstance(rp, Exception))
st, outc, ref = pay_state(b1, "P-G1")
ok("g) la reserva nueva gana: el pago tardío esperó, quedó registrado y con devolución total (slot_taken)",
   code(rn) == "ok" and blocked and code(rp) == "ok" and rp.get("refunded") == 1 and st == "expired" and outc == "refund"
   and ref == [(6000, "slot_taken")] and taken_at(start) == 1, (code(rn), blocked, rp, st, outc, ref))

# g2) el pago confirma primero (sin cerrar), la reserva nueva espera → slot_taken para el cliente nuevo
start = at(5, 10)
b2 = late_hold(start, clients[4])
pay_tx = Tx(role="service_role")
rp = pay_tx.run(PAY, ([b2], "P-G2", pid, acc))
nb = Tx(uid=clients[5])
th, out = in_thread(lambda: nb.run("select book_slot(%s, %s)", (sv, start)))
blocked = wait_blocked(nb.pid, pay_tx.pid)
pay_tx.end(commit=True); th.join()
rn = out["r"]; nb.end(commit=not isinstance(rn, Exception))
st, outc, ref = pay_state(b2, "P-G2")
ok("g) el pago tardío gana: confirma el turno y la reserva nueva (que esperaba) recibe slot_taken",
   code(rp) == "ok" and blocked and code(rn) == "slot_taken" and st == "confirmed" and outc != "refund" and ref == []
   and taken_at(start) == 1, (code(rp), blocked, code(rn), st, outc, ref))

# g3) a la vez, varias veces: sea cual sea el orden, un solo turno y ningún pago sin turno ni sin devolución
bad = []
for k in range(8):
    start = at(6, 9 + k)
    bid = late_hold(start, clients[6 + k])
    pay_id = f"P-G3-{k}"
    bar = threading.Barrier(2)
    res = {}

    def pay_side():
        tx = Tx(role="service_role"); bar.wait()
        r = tx.run(PAY, ([bid], pay_id, pid, acc)); tx.end(commit=not isinstance(r, Exception)); res["pay"] = r

    def book_side():
        tx = Tx(uid=clients[6 + k + 1]); bar.wait()
        r = tx.run("select book_slot(%s, %s)", (sv, start)); tx.end(commit=not isinstance(r, Exception)); res["book"] = code(r)

    t1 = threading.Thread(target=pay_side); t2 = threading.Thread(target=book_side)
    t1.start(); t2.start(); t1.join(); t2.join()
    st, outc, ref = pay_state(bid, pay_id)
    fine = (code(res["pay"]) == "ok" and taken_at(start) == 1 and
            ((st == "confirmed" and res["book"] == "slot_taken" and ref == []) or
             (st == "expired" and res["book"] == "ok" and outc == "refund" and ref == [(6000, "slot_taken")])))
    if not fine: bad.append((k, code(res["pay"]), res["book"], st, outc, ref))
ok("g) pago tardío y reserva nueva a la vez (8 veces): un solo turno por horario y el pago siempre con turno o con devolución",
   not bad, bad)

# ---------- F1 · «Cualquiera» con dos integrantes (D55: si el elegido se ocupa en ese instante, el siguiente) ----------
tit = one("select id from provider_staff where provider_id = %s and is_default", (pid,))
st2 = one("insert into provider_staff (provider_id, name, sort) values (%s, 'Segunda', 1) returning id", (pid,))
q("insert into service_staff values (%s, %s, %s)", (sv, st2, pid))
fresh = [mkuser(f"eq{i}@conc.ar", f"Equipo {i}") for i in range(N + 2)]
start = at(9, 10)
a = Tx(uid=fresh[0]); b = Tx(uid=fresh[1])
ra = a.run("select book_slot(%s, %s)", (sv, start))
th, out = in_thread(lambda: b.run("select book_slot(%s, %s)", (sv, start)))
blocked = wait_blocked(b.pid, a.pid)
a.end(commit=True)
th.join()
rb = out["r"]; b.end(commit=not isinstance(rb, Exception))
ok("«Cualquiera»: la segunda espera a la primera (la principal) y, al ocuparse, queda con la otra integrante",
   code(ra) == "ok" and blocked and code(rb) == "ok"
   and one("select staff_id from bookings where id = %s", (rb["booking_ids"][0],)) == st2
   and one("select staff_id from bookings where id = %s", (ra["booking_ids"][0],)) == tit, (code(ra), blocked, code(rb)))
start = at(9, 11)
results = [None] * N
barrier = threading.Barrier(N)


def attempt_team(i):
    tx = Tx(uid=fresh[i + 2])
    barrier.wait()
    r = tx.run("select book_slot(%s, %s)", (sv, start))
    results[i] = code(r)
    tx.end(commit=not isinstance(r, Exception))


ths = [threading.Thread(target=attempt_team, args=(i,)) for i in range(N)]
[t.start() for t in ths]; [t.join() for t in ths]
ok(f"{N} reservas «Cualquiera» a la vez con dos integrantes: ganan exactamente dos, una por carril",
   results.count("ok") == 2 and results.count("slot_taken") + results.count("slot_not_available") == N - 2
   and sorted(r[0] for r in q("select staff_id from bookings where provider_id = %s and starts_at = %s and status in ('hold','confirmed')", (pid, start))) == sorted([tit, st2]),
   results)

print("TODO OK" if not F else f"{F} FALLAS")
sys.exit(1 if F else 0)
