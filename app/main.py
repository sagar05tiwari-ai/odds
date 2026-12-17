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
