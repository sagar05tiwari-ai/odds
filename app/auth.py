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
