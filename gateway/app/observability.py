"""The 3 Pillars of Observability: Structured Logs, OpenTelemetry Traces, Prometheus Metrics."""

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
from opentelemetry.sdk.trace.export import (
    BatchSpanProcessor,
    ConsoleSpanExporter,
    SimpleSpanProcessor,
)
from opentelemetry.sdk.trace.export.in_memory_span_exporter import InMemorySpanExporter
from prometheus_client import CollectorRegistry, Counter, Gauge, Histogram

from app.config import Settings
from app.redaction import redact_log_event


@dataclass
class Metrics:
    registry: CollectorRegistry
    requests_total: Counter
    active_requests: Gauge
    request_duration_seconds: Histogram
    model_attempts_total: Counter
    model_failovers_total: Counter
    model_ttft_seconds: Histogram
    redactions_total: Counter
    tokens_out_total: Counter


def create_metrics() -> Metrics:
    """Isolated CollectorRegistry so pytest suites never collide on global collectors."""
    reg = CollectorRegistry()
    return Metrics(
        registry=reg,
        requests_total=Counter(
            "cortexglass_requests_total",
            "Total HTTP requests handled by CortexGlass Gateway.",
            ["method", "route", "status"],
            registry=reg,
        ),
        active_requests=Gauge(
            "cortexglass_active_requests",
            "In-flight solve requests currently executing.",
            registry=reg,
        ),
        request_duration_seconds=Histogram(
            "cortexglass_request_duration_seconds",
            "End-to-end request latency in seconds.",
            ["route", "mode"],
            buckets=(0.05, 0.1, 0.25, 0.5, 1.0, 2.0, 3.5, 5.0, 8.0, 12.0, 20.0),
            registry=reg,
        ),
        model_attempts_total=Counter(
            "cortexglass_model_attempts_total",
            "Every upstream Gemini model call attempt.",
            ["model", "outcome"],
            registry=reg,
        ),
        model_failovers_total=Counter(
            "cortexglass_model_failovers_total",
            "Failover transitions from one Gemini model to the next.",
            ["from_model", "reason"],
            registry=reg,
        ),
        model_ttft_seconds=Histogram(
            "cortexglass_model_ttft_seconds",
            "Time to first non-thought token from upstream model.",
            ["model"],
            buckets=(0.05, 0.1, 0.25, 0.5, 0.75, 1.0, 1.5, 2.0, 3.0, 5.0, 8.0),
            registry=reg,
        ),
        redactions_total=Counter(
            "cortexglass_redactions_total",
            "Sensitive items redacted prior to logging/upstream inference.",
            ["category"],
            registry=reg,
        ),
        tokens_out_total=Counter(
            "cortexglass_tokens_out_total",
            "Approximate output tokens streamed back to callers.",
            ["model"],
            registry=reg,
        ),
    )


def _inject_trace_context(_logger: Any, _method_name: str, event_dict: dict[str, Any]) -> dict[str, Any]:
    span = trace.get_current_span()
    ctx = span.get_span_context() if span else None
    if ctx and ctx.is_valid:
        event_dict["trace_id"] = format(ctx.trace_id, "032x")
        event_dict["span_id"] = format(ctx.span_id, "016x")
    return event_dict


def configure_logging(settings: Settings) -> None:
    level = getattr(logging, settings.log_level, logging.INFO)
    logging.basicConfig(format="%(message)s", stream=sys.stdout, level=level, force=True)

    renderer: Any = (
        structlog.processors.JSONRenderer()
        if settings.log_json
        else structlog.dev.ConsoleRenderer(colors=True)
    )
    structlog.configure(
        processors=[
            structlog.contextvars.merge_contextvars,
            structlog.processors.add_log_level,
            structlog.processors.TimeStamper(fmt="iso", utc=True),
            _inject_trace_context,
            redact_log_event,
            renderer,
        ],
        wrapper_class=structlog.make_filtering_bound_logger(level),
        context_class=dict,
        logger_factory=structlog.stdlib.LoggerFactory(),
        cache_logger_on_first_use=False,
    )


_ACTIVE_MEMORY_EXPORTER: InMemorySpanExporter | None = None


def configure_tracing(settings: Settings) -> tuple[TracerProvider, InMemorySpanExporter | None]:
    global _ACTIVE_MEMORY_EXPORTER
    existing = trace.get_tracer_provider()
    if isinstance(existing, TracerProvider):
        return existing, _ACTIVE_MEMORY_EXPORTER

    resource = Resource.create(
        {
            "service.name": settings.service_name,
            "deployment.environment": settings.service_env,
        }
    )
    provider = TracerProvider(resource=resource)

    if settings.otel_otlp_endpoint:
        otlp = OTLPSpanExporter(endpoint=settings.otel_otlp_endpoint)
        provider.add_span_processor(BatchSpanProcessor(otlp))
        _ACTIVE_MEMORY_EXPORTER = None
    else:
        _ACTIVE_MEMORY_EXPORTER = InMemorySpanExporter()
        provider.add_span_processor(SimpleSpanProcessor(_ACTIVE_MEMORY_EXPORTER))

    if settings.otel_console_export:
        provider.add_span_processor(SimpleSpanProcessor(ConsoleSpanExporter()))

    trace.set_tracer_provider(provider)
    return provider, _ACTIVE_MEMORY_EXPORTER


def current_trace_id() -> str:
    span = trace.get_current_span()
    ctx = span.get_span_context() if span else None
    return format(ctx.trace_id, "032x") if (ctx and ctx.is_valid) else ""
