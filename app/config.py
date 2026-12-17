import os
DB = os.getenv("DB_PATH", "data/deapi.db")
ADMIN_PASSWORD = os.environ["ADMIN_PASSWORD"]
if len(ADMIN_PASSWORD) < 16:
    raise RuntimeError("Set a strong ADMIN_PASSWORD")
