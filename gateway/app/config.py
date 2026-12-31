"""Runtime configuration for CortexGlass Gateway (loaded from env)."""

from __future__ import annotations

import os
from dataclasses import dataclass
from pathlib import Path

DEFAULT_CASCADE: tuple[str, ...] = (
    "gemini-3-flash-preview",
    "gemini-3.1-flash-lite",
    "gemini-3.5-flash-lite",
    "gemini-2.5-flash",
    "gemini-4-hydrogen",
    "gemini-helium",
    "gemini-3.6-flash",
    "gemini-3.8-flash",
)


def _env_bool(name: str, default: bool) -> bool:
    raw = os.getenv(name)
    if raw is None:
        return default
    return raw.strip().lower() in ("1", "true", "yes", "on")


@dataclass(frozen=True)
class Settings:
    service_name: str = os.getenv("SERVICE_NAME", "cortexglass-gateway")
    service_env: str = os.getenv("SERVICE_ENV", "local")
    log_level: str = os.getenv("LOG_LEVEL", "INFO").upper()
    log_json: bool = _env_bool("LOG_JSON", True)

    mock_gemini: bool = _env_bool("MOCK_GEMINI", True)
    gemini_api_key: str = os.getenv("GEMINI_API_KEY", "").strip()
    models_file_path: str = os.getenv("MODELS_FILE_PATH", "~/.config/overlay/models.txt")
    gemini_timeout_seconds: float = float(os.getenv("GEMINI_TIMEOUT_SECONDS", "5.0"))
    gemini_thinking_level: str = os.getenv("GEMINI_THINKING_LEVEL", "LOW").upper()

    otel_otlp_endpoint: str = os.getenv("OTEL_EXPORTER_OTLP_ENDPOINT", "").strip()
    otel_console_export: bool = _env_bool("OTEL_CONSOLE_EXPORT", False)

    def resolve_api_key(self) -> str | None:
        if self.gemini_api_key:
            return self.gemini_api_key
        for candidate in (
            Path("~/.config/overlay/gemini_api_key.txt").expanduser(),
            Path("~/.config/overlay/api_key.txt").expanduser(),
        ):
            if candidate.is_file():
                val = candidate.read_text(encoding="utf-8").strip()
                if val:
                    return val
        return None

    def load_models(self) -> list[str]:
        path = Path(self.models_file_path).expanduser()
        if path.is_file():
            models: list[str] = []
            for raw in path.read_text(encoding="utf-8").splitlines():
                line = raw.split("#", 1)[0].strip()
                if line and line not in models:
                    models.append(line)
            if models:
                return models
        return list(DEFAULT_CASCADE)
