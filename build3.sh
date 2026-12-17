#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
umask 077
mkdir -p app docs data
if [[ ! -e app/__init__.py ]]; then
cat > app/__init__.py <<'EOF'

EOF
fi
if [[ ! -e app/config.py ]]; then
cat > app/config.py <<'EOF'
import os
DB = os.getenv("DB_PATH", "data/deapi.db")
ADMIN_PASSWORD = os.environ["ADMIN_PASSWORD"]
if len(ADMIN_PASSWORD) < 16:
    raise RuntimeError("Set a strong ADMIN_PASSWORD")
EOF
fi
if [[ ! -e app/db.py ]]; then
cat > app/db.py <<'EOF'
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
EOF
fi
if [[ ! -e app/auth.py ]]; then
cat > app/auth.py <<'EOF'
import hashlib, time
from fastapi import HTTPException, Request, Header
from . import db
_rpm: dict[int, tuple[int, int]] = {}

async def key_guard(request: Request, x_api_key: str | None = Header(None)):
    raw = x_api_key
    if not raw:
        raise HTTPException(401, {"code": "missing_key",
                                  "message": "X-API-Key header chahiye"})
    with db.conn() as c:
        r = c.execute("SELECT * FROM customers WHERE key_hash=?",
                      (hashlib.sha256(raw.encode()).hexdigest(),)).fetchone()
        if not r:
            raise HTTPException(401, {"code": "bad_key"})
        if not r["active"]:
            raise HTTPException(403, {"code": "revoked"})
        ip = request.client.host
        if r["allow_ips"] and ip not in [i.strip() for i in r["allow_ips"].split(",") if i.strip()]:
            raise HTTPException(403, {"code": "ip_not_allowlisted", "ip": ip})
        plan = c.execute("SELECT * FROM plans WHERE name=?", (r["plan"],)).fetchone()
        n = db.used(r["id"])
        quota = plan["quota"] if plan else 0
        if quota and n >= quota:
            raise HTTPException(429, {"code": "quota_exceeded", "used": n, "quota": quota})
        rpm = plan["rpm"] if plan else 30
        now = int(time.time())
        cnt, reset = _rpm.get(r["id"], (0, now + 60))
        if now > reset:
            cnt, reset = 0, now + 60
        cnt += 1
        if cnt > rpm:
            raise HTTPException(429, {"code": "rate_limited", "retry_after": reset - now})
        _rpm[r["id"]] = (cnt, reset)
        return {"id": r["id"], "name": r["name"], "plan": r["plan"],
                "rpm": rpm, "quota": quota, "used": n}
EOF
fi
if [[ ! -e app/api.py ]]; then
cat > app/api.py <<'EOF'
import json
from pathlib import Path
from fastapi import APIRouter, Depends, HTTPException, Request
from . import db, auth
from .config import DB

def feed():
    try:
        rows = json.loads(Path(DB).with_name("events.json").read_text("utf-8"))
        index = {e["event_id"]: e for e in rows}
        if len(index) != len(rows) or not all(isinstance(k, str) and k for k in index):
            raise ValueError
        return index
    except (OSError, ValueError, TypeError, KeyError):
        raise HTTPException(503, "Feed unavailable")

async def meter(request: Request, user=Depends(auth.key_guard)):
    status = 500
    try:
        yield user
        status = 200
    except HTTPException as exc:
        status = exc.status_code
        raise
    finally:
        db.log_usage(user["id"], request.url.path, status)

router = APIRouter(prefix="/v1", dependencies=[Depends(meter)])

@router.get("/events")
async def events(live: bool | None = None):
    return [{k:v for k,v in e.items() if k != "markets"}
            for key,e in feed().items() if db.is_allowed(key)
            and (live is None or bool(e.get("live")) == live)]

@router.get("/events/{eid}/odds")
async def odds(eid: str):
    event = feed().get(eid)
    if not event or not db.is_allowed(eid):
        raise HTTPException(404, "Event unavailable")
    return event

@router.get("/usage")
async def usage(user=Depends(meter)):
    return user
EOF
fi
if [[ ! -e app/views.py ]]; then
cat > app/views.py <<'EOF'
from html import escape

def dashboard(events, customers):
    html = """<!doctype html><meta charset=utf-8><title>DEAPI</title>
    <style>body{font:17px system-ui;margin:5% auto;max-width:800px;color:#153449}
    button,input,select{padding:8px;margin:5px}form{border-bottom:1px solid #ddd}</style>
    <h1>DEAPI</h1><h2>Events</h2>"""
    for e in events:
        html += f"""<form method=post action="/admin/toggle">
        <input type=hidden name=eid value="{escape(e['id'])}">
        <button>{'Hide' if e['allowed'] else 'Publish'}</button>
        {escape(e['name'] or e['id'])}</form>"""
    html += """<h2>Customers</h2><form method=post action="/admin/create">
    <input required name=name placeholder=Name><input type=email name=email required placeholder=Email>
    <select name=plan><option>trial<option>basic<option>pro</select><button>Create key</button></form>"""
    for c in customers:
        html += f"""<form method=post action="/admin/customer/{c['id']}">
        {escape(c['name'])} / {escape(c['plan'])}
        <button name=action value=rotate>Rotate key</button>
        <button name=action value=revoke>Revoke</button></form>"""
    return html
EOF
fi
if [[ ! -e app/admin.py ]]; then
cat > app/admin.py <<'EOF'
import secrets
from fastapi import APIRouter, Depends, Form, HTTPException, Request
from fastapi.responses import HTMLResponse, RedirectResponse
from fastapi.security import HTTPBasic
from . import db, views
from .api import feed
from .config import ADMIN_PASSWORD

def guard(request: Request, login=Depends(HTTPBasic())):
    if login.username != "admin" or not secrets.compare_digest(login.password.encode(), ADMIN_PASSWORD.encode()):
        raise HTTPException(401, headers={"WWW-Authenticate": "Basic"})
    if request.method == "POST" and request.headers.get("origin") != str(request.base_url).rstrip("/"):
        raise HTTPException(403)

router = APIRouter(prefix="/admin", dependencies=[Depends(guard)])

@router.get("", response_class=HTMLResponse)
def home():
    rows = feed()
    db.sync_events("local", rows.values())
    with db.conn() as conn:
        customers = conn.execute("SELECT id,name,plan FROM customers WHERE active=1").fetchall()
    return views.dashboard([e for e in db.list_events() if e["id"] in rows], customers)

@router.post("/toggle")
def toggle(eid: str = Form(...)):
    db.toggle_event(eid)
    return RedirectResponse("/admin", 303)

@router.post("/create")
def create(name: str = Form(...), email: str = Form(...), plan: str = Form(...)):
    if plan not in ("trial", "basic", "pro"):
        raise HTTPException(400)
    cid, key = db.add_customer(name, email, plan)
    return {"id": cid, "save_key_now": key}

@router.post("/customer/{cid}")
def change(cid: int, action: str = Form(...)):
    with db.conn() as conn:
        if not conn.execute("SELECT 1 FROM customers WHERE id=? AND active=1", (cid,)).fetchone():
            raise HTTPException(404)
        if action == "revoke":
            conn.execute("UPDATE customers SET active=0 WHERE id=?", (cid,))
            return RedirectResponse("/admin", 303)
    if action == "rotate":
        return {"save_key_now": db.rotate(cid)}
    raise HTTPException(400)
EOF
fi
if [[ ! -e app/main.py ]]; then
cat > app/main.py <<'EOF'
from fastapi import FastAPI
from . import api, admin, db

db.init()
app = FastAPI(title="DEAPI")
app.include_router(api.router)
app.include_router(admin.router)

@app.middleware("http")
async def private(request, call_next):
    response = await call_next(request)
    response.headers["Cache-Control"] = "no-store"
    return response

@app.get("/health")
def health():
    return {"ok": True}
EOF
fi
if [[ ! -e requirements.txt ]]; then
cat > requirements.txt <<'EOF'
fastapi>=0.115,<1
uvicorn[standard]>=0.34,<1
python-multipart>=0.0.20
EOF
fi
if [[ ! -e events.example.json ]]; then
cat > events.example.json <<'EOF'
[{"event_id":"demo","name":"North vs South","live":true,"markets":[{"name":"Winner","prices":{"North":1.8,"South":2.1}}]}]
EOF
fi
if [[ ! -e .gitignore ]]; then
cat > .gitignore <<'EOF'
.env
data/
__pycache__/
.venv/
EOF
fi
if [[ ! -e README.md ]]; then
cat > README.md <<'EOF'
# DEAPI local edition
Run bash build3.sh in a fresh folder with Bash and Python 3.11+ (python3).
The script creates .env once. Existing source files are preserved.
From the project root run

    python3 -m venv .venv
    source .venv/bin/activate
    python -m pip install -r requirements.txt
    python -m uvicorn app.main:app --env-file .env --host 127.0.0.1 --workers 1

Open http://127.0.0.1:8000/admin with username admin and ADMIN_PASSWORD from .env.
Publish the fictional demo and create a customer. Save the displayed key immediately.
Return to /admin after creating or rotating a key. See docs/API.md.

Replace data/events.json atomically with your own licensed data matching events.example.json.
Use unique stable string IDs without slashes. Publication persists by ID. Dashboard shows up to 300 database rows.
Use locally. No external provider, TLS or public hosting is configured. Monthly limits can overshoot under concurrent requests.
EOF
fi
if [[ ! -e docs/API.md ]]; then
cat > docs/API.md <<'EOF'
# API
GET /health is public. Send X-API-Key on all /v1 calls.

    curl -H "X-API-Key: $API_KEY" http://127.0.0.1:8000/v1/events
    curl -H "X-API-Key: $API_KEY" http://127.0.0.1:8000/v1/events/demo/odds

GET /v1/events?live=true lists published live events without markets.
GET /v1/events/{eid}/odds includes markets. GET /v1/usage reports plan, requests per minute and monthly use before this call.
401 means invalid or missing key, 403 revoked or restricted, 404 unavailable event, 429 limit reached, 503 unreadable feed.
Interactive schema at /docs.
EOF
fi
if [[ ! -e data/events.json ]]; then cp events.example.json data/events.json; fi
if [[ ! -e .env ]]; then
python3 - <<'PY'
import secrets
with open(".env","x") as out:
    print("ADMIN_PASSWORD="+secrets.token_hex(24), file=out)
    print("SECRET="+secrets.token_hex(32), file=out)
    print("DB_PATH=data/deapi.db", file=out)
PY
fi
echo "See README.md for startup instructions."

