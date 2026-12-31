"""Gemini multi-model failover router with per-attempt OpenTelemetry spans."""

from __future__ import annotations

import asyncio
import json
import time
from dataclasses import dataclass
from typing import Any

import httpx
import structlog
from opentelemetry import trace
from opentelemetry.trace import Status, StatusCode

from app.config import Settings
from app.observability import Metrics

logger = structlog.get_logger(__name__)
tracer = trace.get_tracer("cortexglass.gemini_router")


class AllModelsFailedError(RuntimeError):
    def __init__(self, last_error: str, attempts: list[dict[str, Any]]) -> None:
        super().__init__(last_error)
        self.last_error = last_error
        self.attempts = attempts


@dataclass
class SolveResult:
    text: str
    model: str
    ttft_ms: float
    total_ms: float
    attempts: list[dict[str, Any]]
    tokens_out_est: int


def _estimate_tokens(text: str) -> int:
    return max(1, len(text) // 4) if text else 0


class GeminiRouter:
    def __init__(self, settings: Settings, metrics: Metrics) -> None:
        self.settings = settings
        self.metrics = metrics

    async def solve(
        self,
        prompt: str,
        mode: str = "coding",
        simulate_failures: dict[str, str] | None = None,
        models_override: list[str] | None = None,
    ) -> SolveResult:
        """Try models in cascade order, recording a child span & metric per attempt."""
        models = models_override or self.settings.load_models()
        faults = simulate_failures or {}
        attempts: list[dict[str, Any]] = []
        last_error = "No models configured"

        for idx, model in enumerate(models):
            with tracer.start_as_current_span(f"gemini.attempt[{model}]") as span:
                span.set_attribute("llm.vendor", "google")
                span.set_attribute("llm.model", model)
                span.set_attribute("llm.attempt_index", idx)
                span.set_attribute("cortex.mode", mode)
                span.set_attribute("cortex.mock", self.settings.mock_gemini)

                t0 = time.monotonic()
                try:
                    if self.settings.mock_gemini:
                        text, ttft_s = await self._call_mock(model, prompt, mode, faults.get(model))
                    else:
                        text, ttft_s = await self._call_live_sse(model, prompt)

                    total_s = time.monotonic() - t0
                    tokens_est = _estimate_tokens(text)

                    span.set_attribute("llm.ttft_ms", round(ttft_s * 1000, 2))
                    span.set_attribute("llm.total_ms", round(total_s * 1000, 2))
                    span.set_attribute("llm.tokens_out_est", tokens_est)
                    span.set_status(Status(StatusCode.OK))

                    self.metrics.model_attempts_total.labels(model=model, outcome="ok").inc()
                    self.metrics.model_ttft_seconds.labels(model=model).observe(ttft_s)
                    self.metrics.tokens_out_total.labels(model=model).inc(tokens_est)

                    attempt_rec = {
                        "model": model,
                        "outcome": "ok",
                        "ttft_ms": round(ttft_s * 1000, 2),
                        "total_ms": round(total_s * 1000, 2),
                    }
                    attempts.append(attempt_rec)
                    logger.info("model_attempt_ok", **attempt_rec, tokens_out_est=tokens_est, mode=mode)

                    return SolveResult(
                        text=text,
                        model=model,
                        ttft_ms=attempt_rec["ttft_ms"],
                        total_ms=attempt_rec["total_ms"],
                        attempts=attempts,
                        tokens_out_est=tokens_est,
                    )

                except Exception as exc:  # noqa: BLE001
                    total_s = time.monotonic() - t0
                    reason = self._classify_error(exc)
                    last_error = f"{model}: {reason} ({exc})"

                    span.record_exception(exc)
                    span.set_attribute("llm.failover_reason", reason)
                    span.set_attribute("llm.total_ms", round(total_s * 1000, 2))
                    span.set_status(Status(StatusCode.ERROR, description=reason))

                    self.metrics.model_attempts_total.labels(model=model, outcome=reason).inc()
                    attempts.append(
                        {
                            "model": model,
                            "outcome": reason,
                            "total_ms": round(total_s * 1000, 2),
                            "error": str(exc)[:160],
                        }
                    )
                    logger.warning(
                        "model_attempt_failed",
                        model=model,
                        reason=reason,
                        total_ms=round(total_s * 1000, 2),
                        error=str(exc)[:160],
                    )
                    if idx < len(models) - 1:
                        self.metrics.model_failovers_total.labels(from_model=model, reason=reason).inc()
                        with tracer.start_as_current_span("gemini.failover") as fspan:
                            fspan.set_attribute("from_model", model)
                            fspan.set_attribute("to_model", models[idx + 1])
                            fspan.set_attribute("reason", reason)
                    continue

        raise AllModelsFailedError(last_error=last_error, attempts=attempts)

    @staticmethod
    def _classify_error(exc: Exception) -> str:
        msg = str(exc).lower()
        if isinstance(exc, (TimeoutError, asyncio.TimeoutError, httpx.TimeoutException)) or "timeout" in msg:
            return "timeout"
        if "429" in msg:
            return "http_429"
        if "503" in msg:
            return "http_503"
        if "404" in msg:
            return "http_404"
        if "400" in msg:
            return "http_400"
        if "empty" in msg:
            return "empty_response"
        return "error"

    async def _call_mock(
        self,
        model: str,
        prompt: str,
        mode: str,
        fault: str | None,
    ) -> tuple[str, float]:
        t0 = time.monotonic()
        if fault == "timeout":
            await asyncio.sleep(0.12)
            raise TimeoutError(f"Simulated timeout on {model}")
        if fault == "429":
            await asyncio.sleep(0.03)
            raise RuntimeError("HTTP 429: Free-tier quota reached")
        if fault == "503":
            await asyncio.sleep(0.04)
            raise RuntimeError("HTTP 503: Model temporarily overloaded")
        if fault == "404":
            await asyncio.sleep(0.02)
            raise RuntimeError("HTTP 404: Model retired")

        # Small realistic mock delay so Grafana TTFT histograms show distinct buckets.
        await asyncio.sleep(0.06)
        ttft_s = time.monotonic() - t0
        preview = prompt.strip().splitlines()[0][:80] if prompt.strip() else "(empty)"
        reply = (
            f"[mock:{model} mode={mode}] Processed request safely.\n"
            f"Summary: {preview}"
        )
        return reply, ttft_s

    async def _call_live_sse(self, model: str, prompt: str) -> tuple[str, float]:
        api_key = self.settings.resolve_api_key()
        if not api_key:
            raise RuntimeError("GEMINI_API_KEY missing")

        url = (
            f"https://generativelanguage.googleapis.com/v1beta/models/"
            f"{model}:streamGenerateContent?key={api_key}&alt=sse"
        )
        gen_config: dict[str, Any] = {"maxOutputTokens": 1024}
        if model.startswith("gemini-2.5"):
            gen_config["temperature"] = 0.1
            gen_config["thinkingConfig"] = {"thinkingBudget": 0}
        else:
            gen_config["thinkingConfig"] = {"thinkingLevel": self.settings.gemini_thinking_level}

        payload = {
            "contents": [{"role": "user", "parts": [{"text": prompt}]}],
            "generationConfig": gen_config,
        }

        t0 = time.monotonic()
        ttft_s: float | None = None
        chunks: list[str] = []

        async with httpx.AsyncClient(timeout=self.settings.gemini_timeout_seconds) as client:
            async with client.stream("POST", url, json=payload) as resp:
                if resp.status_code != 200:
                    body = (await resp.aread()).decode("utf-8", errors="ignore")[:200]
                    raise RuntimeError(f"HTTP {resp.status_code}: {body}")

                async for line in resp.aiter_lines():
                    line = line.strip()
                    if not line.startswith("data:"):
                        continue
                    data_str = line[5:].strip()
                    if not data_str or data_str == "[DONE]":
                        continue
                    try:
                        event = json.loads(data_str)
                    except json.JSONDecodeError:
                        continue
                    for cand in event.get("candidates", []):
                        for part in cand.get("content", {}).get("parts", []):
                            if part.get("thought") is True:
                                continue
                            txt = part.get("text", "")
                            if txt:
                                if ttft_s is None:
                                    ttft_s = time.monotonic() - t0
                                chunks.append(txt)

        text = "".join(chunks).strip()
        if not text:
            raise RuntimeError("Empty non-thought response")
        return text, ttft_s if ttft_s is not None else (time.monotonic() - t0)
