"""Atomic token-bucket rate limiter & JWT revocation store (Redis + in-memory fallback)."""

from __future__ import annotations

import threading
import time
from dataclasses import dataclass

import structlog

logger = structlog.get_logger(__name__)

# Atomic Redis Lua token bucket: refill + check + consume in a single server-side step
_TOKEN_BUCKET_LUA = """
local key = KEYS[1]
local capacity = tonumber(ARGV[1])
local refill_rate = tonumber(ARGV[2])
local now = tonumber(ARGV[3])
local cost = tonumber(ARGV[4])

local data = redis.call('HMGET', key, 'tokens', 'ts')
local tokens = tonumber(data[1])
local last_ts = tonumber(data[2])

if tokens == nil then
    tokens = capacity
    last_ts = now
else
    local elapsed = math.max(0, now - last_ts)
    tokens = math.min(capacity, tokens + elapsed * refill_rate)
    last_ts = now
end

if tokens >= cost then
    tokens = tokens - cost
    redis.call('HMSET', key, 'tokens', tokens, 'ts', last_ts)
    redis.call('EXPIRE', key, math.ceil(capacity / math.max(refill_rate, 0.001)) + 60)
    return {1, tokens, 0}
else
    local wait_s = (cost - tokens) / math.max(refill_rate, 0.001)
    redis.call('HMSET', key, 'tokens', tokens, 'ts', last_ts)
    redis.call('EXPIRE', key, math.ceil(capacity / math.max(refill_rate, 0.001)) + 60)
    return {0, tokens, wait_s}
end
"""


@dataclass(frozen=True)
class RateLimitDecision:
    allowed: bool
    remaining: float
    retry_after_seconds: int
    backend: str


class StateStore:
    def __init__(self, redis_url: str, capacity: int, refill_per_sec: float) -> None:
        self.capacity = capacity
        self.refill_per_sec = refill_per_sec
        self._redis = None
        self._lua = None
        self._lock = threading.Lock()
        self._buckets: dict[str, tuple[float, float]] = {}
        self._revoked: dict[str, float] = {}

        if redis_url:
            try:
                import redis

                client = redis.Redis.from_url(redis_url, socket_connect_timeout=1.5, socket_timeout=1.5)
                client.ping()
                self._redis = client
                self._lua = client.register_script(_TOKEN_BUCKET_LUA)
                logger.info("redis_connected", url=redis_url)
            except Exception as exc:  # noqa: BLE001
                logger.warning("redis_unavailable_using_memory_fallback", error=str(exc)[:160])

    @property
    def backend_name(self) -> str:
        return "redis" if self._redis is not None else "memory"

    def revoke_jti(self, jti: str, ttl_seconds: int) -> None:
        ttl = max(1, int(ttl_seconds))
        if self._redis is not None:
            self._redis.setex(f"revoked:jti:{jti}", ttl, "1")
            return
        with self._lock:
            self._revoked[jti] = time.monotonic() + ttl

    def is_jti_revoked(self, jti: str) -> bool:
        if self._redis is not None:
            return bool(self._redis.exists(f"revoked:jti:{jti}"))
        now = time.monotonic()
        with self._lock:
            exp = self._revoked.get(jti)
            if exp is None:
                return False
            if exp <= now:
                self._revoked.pop(jti, None)
                return False
            return True

    def check_rate_limit(self, subject_key: str, cost: float = 1.0) -> RateLimitDecision:
        now = time.time()
        redis_key = f"rl:bucket:{subject_key}"
        if self._redis is not None and self._lua is not None:
            try:
                allowed, remaining, wait_s = self._lua(
                    keys=[redis_key],
                    args=[self.capacity, self.refill_per_sec, now, cost],
                )
                return RateLimitDecision(
                    allowed=bool(int(allowed)),
                    remaining=round(float(remaining), 2),
                    retry_after_seconds=max(1, int(wait_s + 0.999)) if int(allowed) == 0 else 0,
                    backend="redis",
                )
            except Exception as exc:  # noqa: BLE001
                logger.warning("redis_ratelimit_fallback", error=str(exc)[:160])

        with self._lock:
            tokens, last_ts = self._buckets.get(subject_key, (float(self.capacity), now))
            elapsed = max(0.0, now - last_ts)
            tokens = min(float(self.capacity), tokens + elapsed * self.refill_per_sec)
            if tokens >= cost:
                tokens -= cost
                self._buckets[subject_key] = (tokens, now)
                return RateLimitDecision(
                    allowed=True,
                    remaining=round(tokens, 2),
                    retry_after_seconds=0,
                    backend="memory",
                )
            wait_s = (cost - tokens) / max(self.refill_per_sec, 0.001)
            self._buckets[subject_key] = (tokens, now)
            return RateLimitDecision(
                allowed=False,
                remaining=round(tokens, 2),
                retry_after_seconds=max(1, int(wait_s + 0.999)),
                backend="memory",
            )
