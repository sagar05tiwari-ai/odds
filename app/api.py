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
