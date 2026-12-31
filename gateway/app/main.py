"""FastAPI Data Plane & Observability Gateway for CortexGlass (Logs, Traces, Metrics)."""

from __future__ import annotations

import time
from typing import Any

import structlog
from fastapi import FastAPI, HTTPException, Request, Response
from opentelemetry import trace
from opentelemetry.trace import Status, StatusCode
from prometheus_client import CONTENT_TYPE_LATEST, generate_latest
from pydantic import BaseModel, Field

from app.config import Settings
from app.gemini_router import AllModelsFailedError, GeminiRouter
from app.observability import (
    Metrics,
    configure_logging,
    configure_tracing,
    create_metrics,
    current_trace_id,
)
from app.redaction import redact_text

logger = structlog.get_logger(__name__)
tracer = trace.get_tracer("cortexglass.gateway")


class SolveRequest(BaseModel):
    prompt: str = Field(..., min_length=1, max_length=32000)
    mode: str = Field(default="coding", pattern="^(coding|design|general)$")
    simulate_failures: dict[str, str] = Field(
        default_factory=dict,
        description="Optional mock fault map, e.g. {'gemini-3-flash-preview': 'timeout'}",
    )


class SimulateRequest(BaseModel):
    scenario: str = Field(
        default="failover_chain",
        pattern="^(happy|failover_chain|all_fail|pii_redaction)$",
    )


def create_app(settings: Settings | None = None) -> FastAPI:
    cfg = settings or Settings()
    configure_logging(cfg)
    tracer_provider, memory_exporter = configure_tracing(cfg)
    metrics: Metrics = create_metrics()
    router = GeminiRouter(settings=cfg, metrics=metrics)

    app = FastAPI(title="CortexGlass Observability Gateway", version="0.1.0")
    app.state.settings = cfg
    app.state.metrics = metrics
    app.state.router = router
    app.state.tracer_provider = tracer_provider
    app.state.memory_exporter = memory_exporter

    @app.middleware("http")
    async def trace_and_metrics_middleware(request: Request, call_next):
        route = request.url.path
        method = request.method
        t0 = time.monotonic()
        with tracer.start_as_current_span(f"{method} {route}") as span:
            span.set_attribute("http.method", method)
            span.set_attribute("http.route", route)
            response = await call_next(request)
            elapsed_ms = round((time.monotonic() - t0) * 1000, 2)
            span.set_attribute("http.status_code", response.status_code)
            span.set_attribute("http.duration_ms", elapsed_ms)
            if response.status_code >= 500:
                span.set_status(Status(StatusCode.ERROR, description=f"HTTP {response.status_code}"))
            tid = current_trace_id()
            if tid:
                response.headers["X-Trace-Id"] = tid
            if route != "/metrics":
                metrics.requests_total.labels(
                    method=method,
                    route=route,
                    status=str(response.status_code),
                ).inc()
                logger.info(
                    "http_request",
                    method=method,
                    route=route,
                    status=response.status_code,
                    duration_ms=elapsed_ms,
                )
            return response

    @app.get("/healthz")
    async def healthz() -> dict[str, Any]:
        return {
            "status": "ok",
            "service": cfg.service_name,
            "env": cfg.service_env,
            "mock_gemini": cfg.mock_gemini,
            "otlp_configured": bool(cfg.otel_otlp_endpoint),
        }

    @app.get("/metrics")
    async def prometheus_metrics() -> Response:
        return Response(content=generate_latest(metrics.registry), media_type=CONTENT_TYPE_LATEST)

    @app.get("/v1/models")
    async def list_models() -> dict[str, Any]:
        models = cfg.load_models()
        return {"count": len(models), "models": models, "mock_gemini": cfg.mock_gemini}

    @app.post("/v1/solve")
    async def solve(req: SolveRequest) -> dict[str, Any]:
        t0 = time.monotonic()
        metrics.active_requests.inc()
        try:
            with tracer.start_as_current_span("prompt.redact") as rspan:
                clean_prompt, redacted_counts = redact_text(req.prompt)
                total_redacted = sum(redacted_counts.values())
                rspan.set_attribute("redact.total", total_redacted)
                for cat, cnt in redacted_counts.items():
                    rspan.set_attribute(f"redact.{cat}", cnt)
                    metrics.redactions_total.labels(category=cat).inc()
                if total_redacted:
                    logger.info("prompt_redacted", categories=redacted_counts, total=total_redacted)

            result = await router.solve(
                prompt=clean_prompt,
                mode=req.mode,
                simulate_failures=req.simulate_failures if cfg.mock_gemini else None,
            )
            elapsed_s = time.monotonic() - t0
            metrics.request_duration_seconds.labels(route="/v1/solve", mode=req.mode).observe(elapsed_s)

            return {
                "trace_id": current_trace_id(),
                "model": result.model,
                "mode": req.mode,
                "ttft_ms": result.ttft_ms,
                "total_ms": round(elapsed_s * 1000, 2),
                "redacted": redacted_counts,
                "attempts": result.attempts,
                "answer": result.text,
            }
        except AllModelsFailedError as exc:
            span = trace.get_current_span()
            span.set_status(Status(StatusCode.ERROR, description="all_models_failed"))
            logger.error("all_models_failed", attempts=exc.attempts, error=exc.last_error)
            raise HTTPException(
                status_code=502,
                detail={
                    "error": "all_models_failed",
                    "trace_id": current_trace_id(),
                    "attempts": exc.attempts,
                },
            ) from exc
        finally:
            metrics.active_requests.dec()

    @app.post("/v1/simulate")
    async def simulate(req: SimulateRequest) -> dict[str, Any]:
        """Generate realistic mock traces/logs/metrics (only when MOCK_GEMINI=true)."""
        if not cfg.mock_gemini:
            raise HTTPException(status_code=400, detail="Set MOCK_GEMINI=true to run fault simulations.")

        models = cfg.load_models()
        if req.scenario == "happy":
            return await solve(SolveRequest(prompt="Explain Kafka outbox pattern.", mode="design"))
        if req.scenario == "failover_chain":
            faults: dict[str, str] = {}
            if len(models) >= 1:
                faults[models[0]] = "timeout"
            if len(models) >= 2:
                faults[models[1]] = "429"
            return await solve(
                SolveRequest(
                    prompt="Implement LRU cache in Python.",
                    mode="coding",
                    simulate_failures=faults,
                )
            )
        if req.scenario == "pii_redaction":
            return await solve(
                SolveRequest(
                    prompt="Email me at user@example.com or 555-234-5678 with key AIzaSyFAKEKEYVALUE123456789012345",
                    mode="general",
                )
            )
        # all_fail
        faults = {m: "503" for m in models}
        return await solve(
            SolveRequest(prompt="Trigger total outage alert test.", mode="design", simulate_failures=faults)
        )

    return app


app = create_app()
