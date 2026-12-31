# CortexGlass Gateway — Phase 1 (Observability-First)

Enterprise-grade **Python 3 + FastAPI** observability lab living inside `CortexGlass/gateway/` without touching your live `SpatialHUD.app` daemon.

## Architecture

```text
[ Caller / curl / pytest ]
            |
            v
 [ FastAPI Gateway (:8080) ]
   |-- structlog JSON logs (auto trace_id + span_id + secret/PII redaction)
   |-- OpenTelemetry spans (prompt.redact -> gemini.attempt -> gemini.failover)
   |-- Prometheus /metrics (RPS, TTFT p50/p95/p99, failovers, redactions)
            |
            +--> [ Jaeger (:16686) ]     <- visual request trace waterfalls
            +--> [ Prometheus (:9090) ]  <- metrics + alert rules
            +--> [ Grafana (:3000) ]     <- auto-provisioned Golden Signals dashboard
```

*Moving to **Google Cloud** later?* Change one env var (`OTEL_EXPORTER_OTLP_ENDPOINT`) to point at your Cloud Trace OTLP collector — zero code rewrite.

## Run Locally with Docker Compose (Full UI Stack)

1. Start **Docker Desktop**.
2. From `gateway/`:
   ```bash
   docker compose up --build
   ```
3. Open the UIs:
   * **Jaeger (traces):** http://localhost:16686
   * **Prometheus (metrics + alerts):** http://localhost:9090
   * **Grafana (dashboards, login `admin` / `admin`):** http://localhost:3000
4. Generate realistic traces (0 API quota used when `MOCK_GEMINI=true`):
   ```bash
   curl -s -X POST http://localhost:8080/v1/simulate -H "Content-Type: application/json" -d '{"scenario":"happy"}' | python3 -m json.tool
   curl -s -X POST http://localhost:8080/v1/simulate -H "Content-Type: application/json" -d '{"scenario":"failover_chain"}' | python3 -m json.tool
   curl -s -X POST http://localhost:8080/v1/simulate -H "Content-Type: application/json" -d '{"scenario":"pii_redaction"}' | python3 -m json.tool
   curl -s -X POST http://localhost:8080/v1/simulate -H "Content-Type: application/json" -d '{"scenario":"all_fail"}' | python3 -m json.tool
   ```
   Copy the returned `trace_id` into Jaeger to inspect the full waterfall!

## Run Tests Without Docker

```bash
cd gateway
python3 -m venv .venv
source .venv/bin/activate
pip install -r requirements.txt
pytest -q
```

## Endpoints
* `GET /healthz` — service status & OTLP configuration flag
* `GET /metrics` — Prometheus scrape endpoint
* `GET /v1/models` — reads `~/.config/overlay/models.txt` (or default 8-model cascade)
* `POST /v1/solve` — scrubs secrets/PII, runs Gemini failover router with child spans
* `POST /v1/simulate` — fault-injection scenarios (`happy`, `failover_chain`, `pii_redaction`, `all_fail`) when `MOCK_GEMINI=true`
