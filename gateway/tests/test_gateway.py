"""Unit & observability tests for CortexGlass Gateway Phase 1."""

from __future__ import annotations

import json
import sys
from pathlib import Path

import pytest
from fastapi.testclient import TestClient

GATEWAY_ROOT = Path(__file__).resolve().parent.parent
if str(GATEWAY_ROOT) not in sys.path:
    sys.path.insert(0, str(GATEWAY_ROOT))

from app.config import Settings
from app.main import create_app
from app.redaction import redact_log_event, redact_text


@pytest.fixture()
def client():
    cfg = Settings(
        service_name="cortexglass-gateway-test",
        service_env="test",
        mock_gemini=True,
        otel_otlp_endpoint="",
        otel_console_export=False,
        log_json=True,
        models_file_path="/nonexistent/models.txt",  # Force deterministic default cascade
    )
    app = create_app(cfg)
    with TestClient(app) as tc:
        yield tc, app


def test_healthz_and_trace_header(client):
    tc, _ = client
    resp = tc.get("/healthz")
    assert resp.status_code == 200
    body = resp.json()
    assert body["status"] == "ok"
    assert body["mock_gemini"] is True
    assert "X-Trace-Id" in resp.headers
    assert len(resp.headers["X-Trace-Id"]) == 32


def test_models_endpoint_returns_default_cascade(client):
    tc, _ = client
    resp = tc.get("/v1/models")
    assert resp.status_code == 200
    data = resp.json()
    assert data["count"] == 8
    assert data["models"][0] == "gemini-3-flash-preview"


def test_redact_text_and_log_processor():
    sample = "key=AIzaSyFAKEKEYVALUE123456789012345 email a@b.com phone 555-234-5678 ssn 123-45-6789 Bearer abcdefghij"
    scrubbed, counts = redact_text(sample)
    assert "AIzaSyFAKEKEYVALUE" not in scrubbed
    assert "a@b.com" not in scrubbed
    assert "555-234-5678" not in scrubbed
    assert "123-45-6789" not in scrubbed
    assert "abcdefghij" not in scrubbed
    assert counts["gemini_key"] == 1
    assert counts["email"] == 1
    assert counts["phone"] == 1
    assert counts["ssn"] == 1
    assert counts["bearer_token"] == 1

    log_out = redact_log_event(None, "info", {"api_key": "super-secret", "msg": "contact a@b.com"})
    assert log_out["api_key"] == "[REDACTED]"
    assert "a@b.com" not in log_out["msg"]


def test_failover_chain_emits_spans_and_metrics(client):
    tc, app = client
    app.state.memory_exporter.clear()

    resp = tc.post("/v1/simulate", json={"scenario": "failover_chain"})
    assert resp.status_code == 200
    body = resp.json()
    assert len(body["attempts"]) == 3
    assert body["attempts"][0]["outcome"] == "timeout"
    assert body["attempts"][1]["outcome"] == "http_429"
    assert body["attempts"][2]["outcome"] == "ok"
    assert body["model"] == "gemini-3.5-flash-lite"
    assert body["trace_id"] == resp.headers["X-Trace-Id"]

    span_names = [s.name for s in app.state.memory_exporter.get_finished_spans()]
    assert "POST /v1/simulate" in span_names
    assert "prompt.redact" in span_names
    assert "gemini.attempt[gemini-3-flash-preview]" in span_names
    assert "gemini.attempt[gemini-3.1-flash-lite]" in span_names
    assert "gemini.attempt[gemini-3.5-flash-lite]" in span_names
    assert span_names.count("gemini.failover") == 2

    metrics_text = tc.get("/metrics").text
    assert 'cortexglass_model_failovers_total{from_model="gemini-3-flash-preview",reason="timeout"} 1.0' in metrics_text
    assert 'cortexglass_model_failovers_total{from_model="gemini-3.1-flash-lite",reason="http_429"} 1.0' in metrics_text
    assert 'cortexglass_model_attempts_total{model="gemini-3.5-flash-lite",outcome="ok"} 1.0' in metrics_text


def test_pii_redaction_scenario_masks_before_model(client):
    tc, _ = client
    resp = tc.post("/v1/simulate", json={"scenario": "pii_redaction"})
    assert resp.status_code == 200
    body = resp.json()
    assert body["redacted"]["email"] == 1
    assert body["redacted"]["phone"] == 1
    assert body["redacted"]["gemini_key"] == 1
    assert "AIzaSyFAKEKEYVALUE" not in body["answer"]
    assert "user@example.com" not in body["answer"]

    metrics_text = tc.get("/metrics").text
    assert 'cortexglass_redactions_total{category="gemini_key"} 1.0' in metrics_text


def test_all_models_fail_returns_502_with_trace(client):
    tc, app = client
    app.state.memory_exporter.clear()

    resp = tc.post("/v1/simulate", json={"scenario": "all_fail"})
    assert resp.status_code == 502
    detail = resp.json()["detail"]
    assert detail["error"] == "all_models_failed"
    assert len(detail["attempts"]) == 8
    assert detail["trace_id"] == resp.headers["X-Trace-Id"]

    spans = app.state.memory_exporter.get_finished_spans()
    root = next(s for s in spans if s.name == "POST /v1/simulate")
    assert root.status.status_code.name == "ERROR"


def test_grafana_dashboard_json_is_valid():
    dash = GATEWAY_ROOT / "infra" / "grafana" / "provisioning" / "dashboards" / "cortexglass_gateway.json"
    parsed = json.loads(dash.read_text(encoding="utf-8"))
    assert parsed["uid"] == "cortexglass-gateway-v1"
    assert len(parsed["panels"]) >= 6
