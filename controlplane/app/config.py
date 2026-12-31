"""Runtime settings for CortexGlass Control Plane."""

from __future__ import annotations

import os
from dataclasses import dataclass


def _env_bool(name: str, default: bool) -> bool:
    raw = os.getenv(name)
    if raw is None:
        return default
    return raw.strip().lower() in ("1", "true", "yes", "on")


from pathlib import Path

_DEFAULT_DB_PATH = Path(__file__).resolve().parent.parent / "data" / "controlplane.db"


@dataclass(frozen=True)
class Settings:
    service_name: str = os.getenv("SERVICE_NAME", "cortexglass-controlplane")
    service_env: str = os.getenv("SERVICE_ENV", "local")
    log_level: str = os.getenv("LOG_LEVEL", "INFO").upper()
    log_json: bool = _env_bool("LOG_JSON", True)

    database_url: str = os.getenv("DATABASE_URL", f"sqlite:///{_DEFAULT_DB_PATH}")
    redis_url: str = os.getenv("REDIS_URL", "").strip()

    jwt_private_key_path: str = os.getenv("JWT_PRIVATE_KEY_PATH", "").strip()
    jwt_public_key_path: str = os.getenv("JWT_PUBLIC_KEY_PATH", "").strip()
    jwt_access_ttl_seconds: int = int(os.getenv("JWT_ACCESS_TTL_SECONDS", "900"))
    jwt_refresh_ttl_seconds: int = int(os.getenv("JWT_REFRESH_TTL_SECONDS", "604800"))

    rate_limit_capacity: int = int(os.getenv("RATE_LIMIT_CAPACITY", "10"))
    rate_limit_refill_per_sec: float = float(os.getenv("RATE_LIMIT_REFILL_PER_SEC", "2.0"))

    bootstrap_admin_email: str = os.getenv("BOOTSTRAP_ADMIN_EMAIL", "").strip()
    bootstrap_admin_password: str = os.getenv("BOOTSTRAP_ADMIN_PASSWORD", "").strip()

    otel_otlp_endpoint: str = os.getenv("OTEL_EXPORTER_OTLP_ENDPOINT", "").strip()
