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
