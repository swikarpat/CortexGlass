"""Secret & PII scrubbing before anything hits logs, traces, or upstream LLMs."""

from __future__ import annotations

import re
from typing import Any

# Ordered rules so specific credentials are masked before generic patterns.
_PATTERNS: list[tuple[str, re.Pattern[str], str]] = [
    ("gemini_key", re.compile(r"AIza[0-9A-Za-z\-_]{20,}"), "[REDACTED_GEMINI_KEY]"),
    ("bearer_token", re.compile(r"(?i)bearer\s+[A-Za-z0-9\-._~+/]+=*"), "Bearer [REDACTED_TOKEN]"),
    ("api_key_kv", re.compile(r"(?i)(api[_-]?key|token|secret|password)\s*([:=])\s*['\"]?([A-Za-z0-9\-._]{8,})['\"]?"), r"\1\2[REDACTED]"),
    ("ssn", re.compile(r"\b\d{3}-\d{2}-\d{4}\b"), "[REDACTED_SSN]"),
    ("email", re.compile(r"\b[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}\b"), "[REDACTED_EMAIL]"),
    ("phone", re.compile(r"(?<!\w)(?:\+?1[-.\s]?)?\(?\d{3}\)?[-.\s]\d{3}[-.\s]\d{4}(?!\w)"), "[REDACTED_PHONE]"),
]


def redact_text(text: str) -> tuple[str, dict[str, int]]:
    """Return scrubbed text and counts per matched category."""
    counts: dict[str, int] = {}
    out = text
    for label, pattern, replacement in _PATTERNS:
        out, n = pattern.subn(replacement, out)
        if n:
            counts[label] = n
    return out, counts


def redact_log_event(_logger: Any, _method_name: str, event_dict: dict[str, Any]) -> dict[str, Any]:
    """structlog processor ensuring no secret/PII string leaks into JSON logs."""
    sensitive_keys = {"api_key", "authorization", "cookie", "password", "secret", "x-api-key"}
    cleaned: dict[str, Any] = {}
    for k, v in event_dict.items():
        if k.lower() in sensitive_keys:
            cleaned[k] = "[REDACTED]"
        elif isinstance(v, str):
            scrubbed, _ = redact_text(v)
            cleaned[k] = scrubbed
        elif isinstance(v, dict):
            cleaned[k] = {
                sk: ("[REDACTED]" if sk.lower() in sensitive_keys else (redact_text(sv)[0] if isinstance(sv, str) else sv))
                for sk, sv in v.items()
            }
        else:
            cleaned[k] = v
    return cleaned
