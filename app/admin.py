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
