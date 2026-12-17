import sqlite3, secrets, hashlib, time, calendar
from contextlib import contextmanager
from .config import DB

@contextmanager
def conn():
    c = sqlite3.connect(DB, check_same_thread=False)
    c.row_factory = sqlite3.Row
    try:
        yield c
        c.commit()
    finally:
        c.close()

def init():
    with conn() as c:
        c.executescript("""
        CREATE TABLE IF NOT EXISTS plans(
            name TEXT PRIMARY KEY, label TEXT, price INTEGER, rpm INTEGER, quota INTEGER);
        CREATE TABLE IF NOT EXISTS customers(
            id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT, email TEXT,
            key_hash TEXT UNIQUE, key_hint TEXT, plan TEXT,
            allow_ips TEXT DEFAULT '', active INTEGER DEFAULT 1,
            created_at INTEGER, revoked_at INTEGER);
        CREATE TABLE IF NOT EXISTS usage(
            id INTEGER PRIMARY KEY AUTOINCREMENT, customer_id INTEGER,
            ts INTEGER, path TEXT, status INTEGER);
        CREATE INDEX IF NOT EXISTS ix_usage ON usage(customer_id, ts);
        CREATE TABLE IF NOT EXISTS events(
            id TEXT PRIMARY KEY, source TEXT, name TEXT, league TEXT,
            start INTEGER, live INTEGER DEFAULT 0, allowed INTEGER DEFAULT 0,
            seen INTEGER, updated_at INTEGER);
        CREATE TABLE IF NOT EXISTS settings(k TEXT PRIMARY KEY, v TEXT);
        """)
        for n, l, p, r, q in [("trial", "Trial", 0, 30, 5000),
                              ("basic", "Basic", 999, 60, 300000),
                              ("pro", "Pro", 2999, 300, 3000000)]:
            c.execute("INSERT OR IGNORE INTO plans VALUES(?,?,?,?,?)", (n, l, p, r, q))

def setting(k):
    with conn() as c:
        r = c.execute("SELECT v FROM settings WHERE k=?", (k,)).fetchone()
    return r["v"] if r else None

def set_setting(k, v):
    with conn() as c:
        c.execute("INSERT INTO settings(k,v) VALUES(?,?) "
                  "ON CONFLICT(k) DO UPDATE SET v=excluded.v", (k, v))

def sync_events(src, rows):
    now = int(time.time())
    with conn() as c:
        for e in rows:
            c.execute("""INSERT INTO events(id,source,name,league,start,live,seen,updated_at)
                         VALUES(?,?,?,?,?,?,?,?)
                         ON CONFLICT(id) DO UPDATE SET name=excluded.name,
                           league=excluded.league, live=excluded.live,
                           seen=excluded.seen, updated_at=excluded.updated_at""",
                      (e["event_id"], src, e.get("name"), e.get("league"),
                       e.get("start"), int(bool(e.get("live"))), now, now))

def is_allowed(eid):
    with conn() as c:
        r = c.execute("SELECT allowed FROM events WHERE id=?", (eid,)).fetchone()
    return bool(r and r["allowed"])

def list_events(allowed_only=False, q=""):
    sql, args = "SELECT * FROM events WHERE 1=1", []
    if allowed_only:
        sql += " AND allowed=1"
    if q:
        sql += " AND (name LIKE ? OR league LIKE ?)"
        args += [f"%{q}%", f"%{q}%"]
    sql += " ORDER BY allowed DESC, live DESC, seen DESC LIMIT 300"
    with conn() as c:
        return c.execute(sql, args).fetchall()

def toggle_event(eid):
    with conn() as c:
        c.execute("UPDATE events SET allowed=1-allowed WHERE id=?", (eid,))

def allow_live():
    with conn() as c:
        c.execute("UPDATE events SET allowed=1 WHERE live=1")

def new_key(plan: str) -> str:
    return f"de_{plan}_{secrets.token_urlsafe(24)}"

def add_customer(name, email, plan, allow_ips=""):
    raw = new_key(plan)
    with conn() as c:
        cur = c.execute("""INSERT INTO customers(name,email,key_hash,key_hint,plan,allow_ips,created_at)
                           VALUES(?,?,?,?,?,?,?)""",
                        (name, email, hashlib.sha256(raw.encode()).hexdigest(),
                         raw[-6:], plan, allow_ips, int(time.time())))
        cid = cur.lastrowid
    return cid, raw

def rotate(cid):
    with conn() as c:
        row = c.execute("SELECT plan FROM customers WHERE id=?", (cid,)).fetchone()
        if not row:
            return None
        raw = new_key(row["plan"])
        c.execute("UPDATE customers SET key_hash=?, key_hint=? WHERE id=?",
                  (hashlib.sha256(raw.encode()).hexdigest(), raw[-6:], cid))
    return raw

def month_start():
    t = time.gmtime()
    return calendar.timegm((t.tm_year, t.tm_mon, 1, 0, 0, 0, 0, 0, 0))

def used(cid):
    with conn() as c:
        return c.execute("SELECT COUNT(*) n FROM usage WHERE customer_id=? AND ts>=?",
                         (cid, month_start())).fetchone()["n"]

def log_usage(cid, path, status):
    with conn() as c:
        c.execute("INSERT INTO usage(customer_id,ts,path,status) VALUES(?,?,?,?)",
                  (cid, int(time.time()), path, status))
