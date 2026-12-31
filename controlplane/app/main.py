"""FastAPI Control Plane: RS256 JWT, Argon2 API Keys, RBAC, Token Bucket, Audit Ledger."""

from __future__ import annotations

import json
import uuid
from dataclasses import dataclass
from datetime import datetime, timezone
from typing import Any

import jwt
import structlog
from fastapi import Depends, FastAPI, Header, HTTPException, Request, Response
from opentelemetry import trace
from opentelemetry.trace import Status, StatusCode
from prometheus_client import CONTENT_TYPE_LATEST, generate_latest
from pydantic import BaseModel, Field
from sqlalchemy import select
from sqlalchemy.orm import Session

from app.audit import append_audit, verify_audit_chain
from app.config import Settings
from app.db import build_engine, init_db
from app.models import APIKey, AuditEvent, User
from app.ratelimit import StateStore
from app.security import (
    JWTManager,
    generate_api_key,
    has_scope,
    hash_secret,
    load_or_generate_keys,
    scopes_for_role,
    verify_secret,
)
from app.telemetry import (
    ControlPlaneMetrics,
    configure_logging,
    configure_tracing,
    create_metrics,
    current_trace_id,
)

logger = structlog.get_logger(__name__)
tracer = trace.get_tracer("cortexglass.controlplane")


@dataclass(frozen=True)
class Principal:
    user_id: str
    email: str
    role: str
    scopes: frozenset[str]
    auth_method: str
    jti: str | None = None
    key_id: str | None = None


class RegisterRequest(BaseModel):
    email: str = Field(..., min_length=5, max_length=255)
    password: str = Field(..., min_length=8, max_length=128)
    # Self-registration strictly forbids admin role escalation.
    role: str = Field(default="candidate", pattern="^(viewer|candidate)$")


class LoginRequest(BaseModel):
    email: str
    password: str


class RefreshRequest(BaseModel):
    refresh_token: str


class CreateKeyRequest(BaseModel):
    name: str = Field(..., min_length=1, max_length=120)
    scopes: list[str] | None = None


class AuthorizeRequest(BaseModel):
    required_scope: str = Field(default="llm:invoke")


def _record_audit(
    db: Session,
    metrics: ControlPlaneMetrics,
    *,
    actor_id: str,
    actor_role: str,
    action: str,
    outcome: str,
    details: dict[str, Any] | None = None,
) -> AuditEvent:
    row = append_audit(
        db,
        trace_id=current_trace_id(),
        actor_id=actor_id,
        actor_role=actor_role,
        action=action,
        outcome=outcome,
        details=details,
    )
    metrics.audit_events_total.labels(action=action, outcome=outcome).inc()
    return row


def create_app(settings: Settings | None = None) -> FastAPI:
    cfg = settings or Settings()
    configure_logging(cfg)
    _, memory_exporter = configure_tracing(cfg)
    metrics = create_metrics()

    engine = build_engine(cfg.database_url)
    session_factory = init_db(engine)
    key_pair = load_or_generate_keys(cfg)
    if key_pair.ephemeral and cfg.service_env not in ("test", "local"):
        logger.warning("ephemeral_rsa_keys_in_use", env=cfg.service_env)
    jwt_mgr = JWTManager(
        keys=key_pair,
        access_ttl=cfg.jwt_access_ttl_seconds,
        refresh_ttl=cfg.jwt_refresh_ttl_seconds,
    )
    store = StateStore(
        redis_url=cfg.redis_url,
        capacity=cfg.rate_limit_capacity,
        refill_per_sec=cfg.rate_limit_refill_per_sec,
    )

    # Seed optional bootstrap admin from environment only (never hardcoded).
    if cfg.bootstrap_admin_email and cfg.bootstrap_admin_password:
        with session_factory() as db:
            exists = db.execute(select(User).where(User.email == cfg.bootstrap_admin_email.lower())).scalar_one_or_none()
            if not exists:
                admin = User(
                    id=str(uuid.uuid4()),
                    email=cfg.bootstrap_admin_email.lower(),
                    password_hash=hash_secret(cfg.bootstrap_admin_password),
                    role="admin",
                    is_active=True,
                )
                db.add(admin)
                db.commit()
                _record_audit(
                    db, metrics, actor_id=admin.id, actor_role="admin", action="bootstrap.admin", outcome="ok"
                )

    app = FastAPI(title="CortexGlass Control Plane", version="0.1.0")
    app.state.settings = cfg
    app.state.engine = engine
    app.state.session_factory = session_factory
    app.state.jwt_mgr = jwt_mgr
    app.state.store = store
    app.state.metrics = metrics
    app.state.memory_exporter = memory_exporter

    def get_db():
        db = session_factory()
        try:
            yield db
        finally:
            db.close()

    def authenticate(
        authorization: str | None = Header(default=None),
        x_api_key: str | None = Header(default=None),
        db: Session = Depends(get_db),
    ) -> Principal:
        with tracer.start_as_current_span("auth.verify") as span:
            if authorization and authorization.lower().startswith("bearer "):
                token = authorization.split(" ", 1)[1].strip()
                try:
                    claims = jwt_mgr.decode(token, expected_type="access")
                except jwt.ExpiredSignatureError as exc:
                    metrics.auth_failures_total.labels(reason="token_expired").inc()
                    span.set_status(Status(StatusCode.ERROR, description="token_expired"))
                    raise HTTPException(status_code=401, detail="Access token expired") from exc
                except jwt.InvalidTokenError as exc:
                    metrics.auth_failures_total.labels(reason="token_invalid").inc()
                    span.set_status(Status(StatusCode.ERROR, description="token_invalid"))
                    raise HTTPException(status_code=401, detail="Invalid access token") from exc

                if store.is_jti_revoked(claims["jti"]):
                    metrics.auth_failures_total.labels(reason="token_revoked").inc()
                    span.set_status(Status(StatusCode.ERROR, description="token_revoked"))
                    raise HTTPException(status_code=401, detail="Access token revoked")

                user = db.get(User, claims["sub"])
                if not user or not user.is_active:
                    metrics.auth_failures_total.labels(reason="user_inactive").inc()
                    raise HTTPException(status_code=401, detail="User inactive or missing")

                span.set_attribute("auth.method", "jwt_rs256")
                span.set_attribute("auth.role", user.role)
                return Principal(
                    user_id=user.id,
                    email=user.email,
                    role=user.role,
                    scopes=frozenset(claims.get("scopes", scopes_for_role(user.role))),
                    auth_method="jwt_rs256",
                    jti=claims["jti"],
                )

            if x_api_key:
                prefix = x_api_key.split(".", 1)[0]
                candidates = db.execute(
                    select(APIKey).where(APIKey.key_prefix == prefix, APIKey.revoked_at.is_(None))
                ).scalars().all()
                matched = next((k for k in candidates if verify_secret(x_api_key, k.key_hash)), None)
                if not matched:
                    metrics.auth_failures_total.labels(reason="api_key_invalid").inc()
                    span.set_status(Status(StatusCode.ERROR, description="api_key_invalid"))
                    raise HTTPException(status_code=401, detail="Invalid or revoked API key")

                user = db.get(User, matched.user_id)
                if not user or not user.is_active:
                    metrics.auth_failures_total.labels(reason="user_inactive").inc()
                    raise HTTPException(status_code=401, detail="User inactive or missing")

                matched.last_used_at = datetime.now(timezone.utc)
                db.commit()
                span.set_attribute("auth.method", "api_key_argon2")
                span.set_attribute("auth.role", user.role)
                granted = frozenset(s for s in matched.scopes.split(",") if s)
                return Principal(
                    user_id=user.id,
                    email=user.email,
                    role=user.role,
                    scopes=granted,
                    auth_method="api_key_argon2",
                    key_id=matched.id,
                )

            metrics.auth_failures_total.labels(reason="missing_credentials").inc()
            span.set_status(Status(StatusCode.ERROR, description="missing_credentials"))
            raise HTTPException(status_code=401, detail="Missing Bearer JWT or X-API-Key header")

    def require_scope(required: str, principal: Principal, db: Session) -> None:
        with tracer.start_as_current_span("authz.rbac_check") as span:
            span.set_attribute("authz.required_scope", required)
            span.set_attribute("authz.role", principal.role)
            if not has_scope(set(principal.scopes), required):
                metrics.authz_denials_total.labels(required_scope=required).inc()
                span.set_status(Status(StatusCode.ERROR, description="forbidden"))
                _record_audit(
                    db,
                    metrics,
                    actor_id=principal.user_id,
                    actor_role=principal.role,
                    action="authz.denied",
                    outcome="denied",
                    details={"required_scope": required},
                )
                raise HTTPException(status_code=403, detail=f"Missing required scope: {required}")

    @app.middleware("http")
    async def trace_middleware(request: Request, call_next):
        with tracer.start_as_current_span(f"{request.method} {request.url.path}") as span:
            response = await call_next(request)
            span.set_attribute("http.status_code", response.status_code)
            if response.status_code >= 500:
                span.set_status(Status(StatusCode.ERROR, description=f"HTTP {response.status_code}"))
            tid = current_trace_id()
            if tid:
                response.headers["X-Trace-Id"] = tid
            return response

    @app.get("/healthz")
    def healthz() -> dict[str, Any]:
        return {
            "status": "ok",
            "service": cfg.service_name,
            "ratelimit_backend": store.backend_name,
            "db_dialect": engine.dialect.name,
            "ephemeral_jwt_keys": key_pair.ephemeral,
        }

    @app.get("/metrics")
    def prom_metrics() -> Response:
        return Response(content=generate_latest(metrics.registry), media_type=CONTENT_TYPE_LATEST)

    @app.post("/v1/auth/register", status_code=201)
    def register(req: RegisterRequest, db: Session = Depends(get_db)) -> dict[str, Any]:
        email = req.email.strip().lower()
        if db.execute(select(User).where(User.email == email)).scalar_one_or_none():
            raise HTTPException(status_code=409, detail="Email already registered")
        user = User(
            id=str(uuid.uuid4()),
            email=email,
            password_hash=hash_secret(req.password),
            role=req.role,
            is_active=True,
        )
        db.add(user)
        db.commit()
        _record_audit(db, metrics, actor_id=user.id, actor_role=user.role, action="auth.register", outcome="ok")
        logger.info("user_registered", user_id=user.id, role=user.role)
        return {"id": user.id, "email": user.email, "role": user.role, "scopes": scopes_for_role(user.role)}

    @app.post("/v1/auth/login")
    def login(req: LoginRequest, db: Session = Depends(get_db)) -> dict[str, Any]:
        email = req.email.strip().lower()
        user = db.execute(select(User).where(User.email == email)).scalar_one_or_none()
        if not user or not user.is_active or not verify_secret(req.password, user.password_hash):
            metrics.auth_failures_total.labels(reason="bad_password").inc()
            _record_audit(
                db, metrics, actor_id=email, actor_role="unknown", action="auth.login", outcome="denied"
            )
            raise HTTPException(status_code=401, detail="Invalid credentials")
        pair = jwt_mgr.issue_pair(user.id, user.email, user.role)
        _record_audit(db, metrics, actor_id=user.id, actor_role=user.role, action="auth.login", outcome="ok")
        return {
            "access_token": pair["access_token"],
            "refresh_token": pair["refresh_token"],
            "token_type": pair["token_type"],
            "expires_in": pair["expires_in"],
            "role": user.role,
            "scopes": scopes_for_role(user.role),
        }

    @app.post("/v1/auth/refresh")
    def refresh(req: RefreshRequest, db: Session = Depends(get_db)) -> dict[str, Any]:
        try:
            claims = jwt_mgr.decode(req.refresh_token, expected_type="refresh")
        except jwt.InvalidTokenError as exc:
            metrics.auth_failures_total.labels(reason="refresh_invalid").inc()
            raise HTTPException(status_code=401, detail="Invalid refresh token") from exc

        if store.is_jti_revoked(claims["jti"]):
            metrics.auth_failures_total.labels(reason="refresh_revoked").inc()
            raise HTTPException(status_code=401, detail="Refresh token already used or revoked")

        user = db.get(User, claims["sub"])
        if not user or not user.is_active:
            raise HTTPException(status_code=401, detail="User inactive or missing")

        # Refresh token rotation: revoke the old jti immediately.
        store.revoke_jti(claims["jti"], cfg.jwt_refresh_ttl_seconds)
        pair = jwt_mgr.issue_pair(user.id, user.email, user.role)
        _record_audit(db, metrics, actor_id=user.id, actor_role=user.role, action="auth.refresh", outcome="ok")
        return {
            "access_token": pair["access_token"],
            "refresh_token": pair["refresh_token"],
            "token_type": pair["token_type"],
            "expires_in": pair["expires_in"],
        }

    @app.post("/v1/auth/logout")
    def logout(principal: Principal = Depends(authenticate), db: Session = Depends(get_db)) -> dict[str, str]:
        if principal.jti:
            store.revoke_jti(principal.jti, cfg.jwt_access_ttl_seconds)
        _record_audit(db, metrics, actor_id=principal.user_id, actor_role=principal.role, action="auth.logout", outcome="ok")
        return {"status": "revoked"}

    @app.post("/v1/keys", status_code=201)
    def create_key(
        req: CreateKeyRequest,
        principal: Principal = Depends(authenticate),
        db: Session = Depends(get_db),
    ) -> dict[str, Any]:
        require_scope("keys:self", principal, db)
        allowed = set(scopes_for_role(principal.role))
        requested = set(req.scopes) if req.scopes else allowed
        if not requested.issubset(allowed):
            raise HTTPException(status_code=403, detail="Cannot grant scopes exceeding caller role")

        raw_key, prefix, hashed = generate_api_key()
        row = APIKey(
            id=str(uuid.uuid4()),
            user_id=principal.user_id,
            name=req.name,
            key_prefix=prefix,
            key_hash=hashed,
            scopes=",".join(sorted(requested)),
        )
        db.add(row)
        db.commit()
        _record_audit(
            db,
            metrics,
            actor_id=principal.user_id,
            actor_role=principal.role,
            action="keys.create",
            outcome="ok",
            details={"key_id": row.id, "prefix": prefix},
        )
        return {
            "id": row.id,
            "name": row.name,
            "prefix": prefix,
            "scopes": sorted(requested),
            "api_key": raw_key,  # Returned once only — stored as Argon2id hash in DB.
        }

    @app.get("/v1/keys")
    def list_keys(principal: Principal = Depends(authenticate), db: Session = Depends(get_db)) -> dict[str, Any]:
        query = select(APIKey) if "keys:manage" in principal.scopes else select(APIKey).where(APIKey.user_id == principal.user_id)
        rows = db.execute(query.order_by(APIKey.created_at.desc())).scalars().all()
        return {
            "keys": [
                {
                    "id": k.id,
                    "name": k.name,
                    "prefix": k.key_prefix,
                    "scopes": [s for s in k.scopes.split(",") if s],
                    "revoked_at": k.revoked_at.isoformat() if k.revoked_at else None,
                    "last_used_at": k.last_used_at.isoformat() if k.last_used_at else None,
                }
                for k in rows
            ]
        }

    @app.delete("/v1/keys/{key_id}")
    def revoke_key(key_id: str, principal: Principal = Depends(authenticate), db: Session = Depends(get_db)) -> dict[str, str]:
        row = db.get(APIKey, key_id)
        if not row:
            raise HTTPException(status_code=404, detail="API key not found")
        if row.user_id != principal.user_id and "keys:manage" not in principal.scopes:
            raise HTTPException(status_code=403, detail="Not permitted to revoke this key")
        row.revoked_at = datetime.now(timezone.utc)
        db.commit()
        _record_audit(
            db,
            metrics,
            actor_id=principal.user_id,
            actor_role=principal.role,
            action="keys.revoke",
            outcome="ok",
            details={"key_id": key_id},
        )
        return {"status": "revoked", "id": key_id}

    @app.post("/v1/authorize")
    def authorize_request(
        req: AuthorizeRequest,
        response: Response,
        principal: Principal = Depends(authenticate),
        db: Session = Depends(get_db),
    ) -> dict[str, Any]:
        """Policy decision point called by the Data Plane before invoking an LLM."""
        require_scope(req.required_scope, principal, db)
        subject = principal.key_id or principal.user_id
        with tracer.start_as_current_span("ratelimit.token_bucket") as span:
            decision = store.check_rate_limit(subject)
            span.set_attribute("ratelimit.backend", decision.backend)
            span.set_attribute("ratelimit.allowed", decision.allowed)
            span.set_attribute("ratelimit.remaining", decision.remaining)
            if not decision.allowed:
                metrics.rate_limit_hits_total.labels(backend=decision.backend).inc()
                span.set_status(Status(StatusCode.ERROR, description="rate_limited"))
                _record_audit(
                    db,
                    metrics,
                    actor_id=principal.user_id,
                    actor_role=principal.role,
                    action="ratelimit.rejected",
                    outcome="denied",
                    details={"scope": req.required_scope, "backend": decision.backend},
                )
                raise HTTPException(
                    status_code=429,
                    detail="Rate limit exceeded",
                    headers={"Retry-After": str(decision.retry_after_seconds)},
                )

        response.headers["X-RateLimit-Remaining"] = str(decision.remaining)
        return {
            "allowed": True,
            "user_id": principal.user_id,
            "role": principal.role,
            "auth_method": principal.auth_method,
            "remaining": decision.remaining,
            "backend": decision.backend,
            "trace_id": current_trace_id(),
        }

    @app.get("/v1/audit")
    def get_audit_events(
        limit: int = 50,
        principal: Principal = Depends(authenticate),
        db: Session = Depends(get_db),
    ) -> dict[str, Any]:
        require_scope("audit:read", principal, db)
        rows = db.execute(select(AuditEvent).order_by(AuditEvent.seq.desc()).limit(min(limit, 200))).scalars().all()
        return {
            "events": [
                {
                    "seq": r.seq,
                    "event_id": r.event_id,
                    "trace_id": r.trace_id,
                    "actor_id": r.actor_id,
                    "actor_role": r.actor_role,
                    "action": r.action,
                    "outcome": r.outcome,
                    "details": json.loads(r.detail_json),
                    "created_at": r.created_at,
                    "prev_hash": r.prev_hash,
                    "event_hash": r.event_hash,
                }
                for r in rows
            ]
        }

    @app.get("/v1/audit/verify")
    def verify_audit(principal: Principal = Depends(authenticate), db: Session = Depends(get_db)) -> dict[str, Any]:
        require_scope("audit:read", principal, db)
        return verify_audit_chain(db)

    return app


app = create_app()
