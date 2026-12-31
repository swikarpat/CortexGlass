"""Structured JSON logging, OpenTelemetry spans, and Prometheus security metrics."""

from __future__ import annotations

import logging
import sys
from dataclasses import dataclass
from typing import Any

import structlog
from opentelemetry import trace
from opentelemetry.exporter.otlp.proto.http.trace_exporter import OTLPSpanExporter
from opentelemetry.sdk.resources import Resource
from opentelemetry.sdk.trace import TracerProvider
from opentelemetry.sdk.trace.export import BatchSpanProcessor, SimpleSpanProcessor
from opentelemetry.sdk.trace.export.in_memory_span_exporter import InMemorySpanExporter
from prometheus_client import CollectorRegistry, Counter

from app.config import Settings

_ACTIVE_EXPORTER: InMemorySpanExporter | None = None


@dataclass
class ControlPlaneMetrics:
    registry: CollectorRegistry
    auth_failures_total: Counter
    authz_denials_total: Counter
    rate_limit_hits_total: Counter
    audit_events_total: Counter


def create_metrics() -> ControlPlaneMetrics:
    reg = CollectorRegistry()
    return ControlPlaneMetrics(
        registry=reg,
        auth_failures_total=Counter(
            "cortexglass_auth_failures_total",
            "Failed authentication attempts.",
            ["reason"],
            registry=reg,
        ),
        authz_denials_total=Counter(
            "cortexglass_authz_denials_total",
            "RBAC authorization denials (HTTP 403).",
            ["required_scope"],
            registry=reg,
        ),
        rate_limit_hits_total=Counter(
            "cortexglass_rate_limit_hits_total",
            "Requests rejected by the token-bucket limiter (HTTP 429).",
            ["backend"],
            registry=reg,
        ),
        audit_events_total=Counter(
            "cortexglass_audit_events_total",
            "Append-only audit events written.",
            ["action", "outcome"],
            registry=reg,
        ),
    )


def _inject_trace(_logger: Any, _method: str, event_dict: dict[str, Any]) -> dict[str, Any]:
    span = trace.get_current_span()
    ctx = span.get_span_context() if span else None
    if ctx and ctx.is_valid:
        event_dict["trace_id"] = format(ctx.trace_id, "032x")
        event_dict["span_id"] = format(ctx.span_id, "016x")
    return event_dict


def _redact_secrets(_logger: Any, _method: str, event_dict: dict[str, Any]) -> dict[str, Any]:
    sensitive = {"password", "raw_key", "authorization", "refresh_token", "access_token", "api_key"}
    for k in list(event_dict.keys()):
        if k.lower() in sensitive:
            event_dict[k] = "[REDACTED]"
    return event_dict


def configure_logging(settings: Settings) -> None:
    level = getattr(logging, settings.log_level, logging.INFO)
    logging.basicConfig(format="%(message)s", stream=sys.stdout, level=level, force=True)
    renderer: Any = structlog.processors.JSONRenderer() if settings.log_json else structlog.dev.ConsoleRenderer()
    structlog.configure(
        processors=[
            structlog.processors.add_log_level,
            structlog.processors.TimeStamper(fmt="iso", utc=True),
            _inject_trace,
            _redact_secrets,
            renderer,
        ],
        wrapper_class=structlog.make_filtering_bound_logger(level),
        logger_factory=structlog.stdlib.LoggerFactory(),
        cache_logger_on_first_use=False,
    )


def configure_tracing(settings: Settings) -> tuple[TracerProvider, InMemorySpanExporter | None]:
    global _ACTIVE_EXPORTER
    existing = trace.get_tracer_provider()
    if isinstance(existing, TracerProvider):
        return existing, _ACTIVE_EXPORTER

    provider = TracerProvider(
        resource=Resource.create(
            {"service.name": settings.service_name, "deployment.environment": settings.service_env}
        )
    )
    if settings.otel_otlp_endpoint:
        provider.add_span_processor(BatchSpanProcessor(OTLPSpanExporter(endpoint=settings.otel_otlp_endpoint)))
        _ACTIVE_EXPORTER = None
    else:
        _ACTIVE_EXPORTER = InMemorySpanExporter()
        provider.add_span_processor(SimpleSpanProcessor(_ACTIVE_EXPORTER))
    trace.set_tracer_provider(provider)
    return provider, _ACTIVE_EXPORTER


def current_trace_id() -> str:
    span = trace.get_current_span()
    ctx = span.get_span_context() if span else None
    return format(ctx.trace_id, "032x") if (ctx and ctx.is_valid) else ""
