# API
GET /health is public. Send X-API-Key on all /v1 calls.

    curl -H "X-API-Key: $API_KEY" http://127.0.0.1:8000/v1/events
    curl -H "X-API-Key: $API_KEY" http://127.0.0.1:8000/v1/events/demo/odds

GET /v1/events?live=true lists published live events without markets.
GET /v1/events/{eid}/odds includes markets. GET /v1/usage reports plan, requests per minute and monthly use before this call.
401 means invalid or missing key, 403 revoked or restricted, 404 unavailable event, 429 limit reached, 503 unreadable feed.
Interactive schema at /docs.
