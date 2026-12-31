# CortexGlass Control Plane

Identity, RBAC authorization, API key management, distributed token-bucket rate limiting, and tamper-evident audit ledger — decoupled cleanly from the `gateway/` Data Plane and the local `SpatialHUD.app` macOS daemon.

## Architecture

```text
[ Caller / Data Plane ]
           | (Bearer RS256 JWT or X-API-Key)
           v
 [ FastAPI Control Plane (:8090) ]
   |-- auth.verify       (RS256 JWT + Redis jti revocation OR Argon2id API key)
   |-- authz.rbac_check  (viewer / candidate / admin least-privilege scopes)
   |-- ratelimit.bucket  (atomic Redis Lua token bucket -> 429 + Retry-After)
   |-- audit.append      (SHA-256 hash-chained row in PostgreSQL)
           |
           +--> [ PostgreSQL 16 ]  (users, api_keys, audit_events via Alembic)
           +--> [ Redis 7 ]        (token buckets + revoked JWT jti store)
```

## Run Locally with Docker Compose

```bash
cd controlplane
cp .env.example .env
# Optional: set BOOTSTRAP_ADMIN_EMAIL / BOOTSTRAP_ADMIN_PASSWORD in .env
docker compose up --build
```

Startup automatically runs `alembic upgrade head` before serving on `http://localhost:8090`.

## Run Tests & Migrations Without Docker

```bash
cd controlplane
python3 -m venv .venv
source .venv/bin/activate
pip install -r requirements.txt
pytest -q
```

## Endpoints
* `GET /healthz` — DB dialect, rate-limit backend (`redis` or `memory`), key status
* `GET /metrics` — Prometheus security counters (`auth_failures`, `authz_denials`, `rate_limit_hits`, `audit_events`)
* `POST /v1/auth/register` — self-registration (`viewer` or `candidate` only — never `admin`)
* `POST /v1/auth/login` — issues short-lived RS256 access token + rotating refresh token
* `POST /v1/auth/refresh` — revokes old refresh `jti`, returns fresh token pair
* `POST /v1/auth/logout` — revokes current access `jti` immediately
* `POST /v1/keys` / `GET /v1/keys` / `DELETE /v1/keys/{id}` — Argon2id-hashed API keys (raw key shown once only)
* `POST /v1/authorize` — policy decision point checking auth + RBAC scope + token-bucket quota
* `GET /v1/audit` / `GET /v1/audit/verify` — inspect audit ledger & verify SHA-256 hash chain (`admin` only)
