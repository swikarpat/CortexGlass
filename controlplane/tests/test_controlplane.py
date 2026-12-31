"""Security, RBAC, rate-limit, audit-chain, and migration tests for CortexGlass Control Plane."""

from __future__ import annotations

import sys
from pathlib import Path

import pytest
from fastapi.testclient import TestClient
from sqlalchemy import text

CP_ROOT = Path(__file__).resolve().parent.parent
if str(CP_ROOT) not in sys.path:
    sys.path.insert(0, str(CP_ROOT))

from app.config import Settings
from app.main import create_app
from app.models import APIKey, User


@pytest.fixture()
def env(tmp_path: Path):
    db_file = tmp_path / "controlplane_test.db"
    cfg = Settings(
        service_name="cortexglass-controlplane-test",
        service_env="test",
        database_url=f"sqlite:///{db_file}",
        redis_url="",
        rate_limit_capacity=3,
        rate_limit_refill_per_sec=0.0,  # Never refill mid-test for deterministic 429 burst check
        bootstrap_admin_email="admin@example.com",
        bootstrap_admin_password="AdminStrongPassword!99",
    )
    app = create_app(cfg)
    with TestClient(app) as tc:
        yield tc, app


def _login(tc: TestClient, email: str, password: str) -> dict:
    resp = tc.post("/v1/auth/login", json={"email": email, "password": password})
    assert resp.status_code == 200, resp.text
    return resp.json()


def test_self_register_blocks_admin_escalation(env):
    tc, _ = env
    resp = tc.post("/v1/auth/register", json={"email": "hacker@example.com", "password": "Password123!", "role": "admin"})
    assert resp.status_code == 422


def test_jwt_lifecycle_refresh_rotation_and_logout_revocation(env):
    tc, _ = env
    r = tc.post("/v1/auth/register", json={"email": "dev@example.com", "password": "Password123!", "role": "candidate"})
    assert r.status_code == 201

    tokens = _login(tc, "dev@example.com", "Password123!")
    headers = {"Authorization": f"Bearer {tokens['access_token']}"}
    ok = tc.post("/v1/authorize", json={"required_scope": "llm:invoke"}, headers=headers)
    assert ok.status_code == 200
    assert ok.json()["auth_method"] == "jwt_rs256"

    # Refresh rotates and revokes the old refresh token
    ref = tc.post("/v1/auth/refresh", json={"refresh_token": tokens["refresh_token"]})
    assert ref.status_code == 200
    replay = tc.post("/v1/auth/refresh", json={"refresh_token": tokens["refresh_token"]})
    assert replay.status_code == 401

    # Logout immediately revokes the new access token
    new_headers = {"Authorization": f"Bearer {ref.json()['access_token']}"}
    assert tc.post("/v1/auth/logout", headers=new_headers).status_code == 200
    after_logout = tc.post("/v1/authorize", json={"required_scope": "llm:invoke"}, headers=new_headers)
    assert after_logout.status_code == 401


def test_rbac_blocks_viewer_from_llm_invoke(env):
    tc, _ = env
    assert tc.post("/v1/auth/register", json={"email": "view@example.com", "password": "Password123!", "role": "viewer"}).status_code == 201
    tokens = _login(tc, "view@example.com", "Password123!")
    headers = {"Authorization": f"Bearer {tokens['access_token']}"}

    assert tc.post("/v1/authorize", json={"required_scope": "models:read"}, headers=headers).status_code == 200
    denied = tc.post("/v1/authorize", json={"required_scope": "llm:invoke"}, headers=headers)
    assert denied.status_code == 403


def test_api_key_stored_as_argon2_hash_and_revokable(env):
    tc, app = env
    assert tc.post("/v1/auth/register", json={"email": "cli@example.com", "password": "Password123!", "role": "candidate"}).status_code == 201
    tokens = _login(tc, "cli@example.com", "Password123!")
    jwt_hdr = {"Authorization": f"Bearer {tokens['access_token']}"}

    created = tc.post("/v1/keys", json={"name": "spatialhud-mac"}, headers=jwt_hdr)
    assert created.status_code == 201
    raw_key = created.json()["api_key"]
    key_id = created.json()["id"]
    assert raw_key.startswith("cg_live_")

    # Plaintext key MUST never exist in DB
    with app.state.session_factory() as db:
        row = db.get(APIKey, key_id)
        assert row is not None
        assert row.key_hash != raw_key
        assert row.key_hash.startswith("$argon2")
        user_row = db.get(User, row.user_id)
        assert user_row is not None and user_row.password_hash.startswith("$argon2")

    # Works while active
    key_hdr = {"X-API-Key": raw_key}
    assert tc.post("/v1/authorize", json={"required_scope": "llm:invoke"}, headers=key_hdr).status_code == 200

    # Rejected immediately after revocation
    assert tc.delete(f"/v1/keys/{key_id}", headers=jwt_hdr).status_code == 200
    assert tc.post("/v1/authorize", json={"required_scope": "llm:invoke"}, headers=key_hdr).status_code == 401


def test_token_bucket_rate_limit_returns_429_with_retry_after(env):
    tc, _ = env
    assert tc.post("/v1/auth/register", json={"email": "burst@example.com", "password": "Password123!", "role": "candidate"}).status_code == 201
    tokens = _login(tc, "burst@example.com", "Password123!")
    hdr = {"Authorization": f"Bearer {tokens['access_token']}"}

    # Capacity=3, refill=0 -> first 3 allowed, 4th rejected with 429 + Retry-After
    for _ in range(3):
        assert tc.post("/v1/authorize", json={"required_scope": "llm:invoke"}, headers=hdr).status_code == 200
    blocked = tc.post("/v1/authorize", json={"required_scope": "llm:invoke"}, headers=hdr)
    assert blocked.status_code == 429
    assert int(blocked.headers["Retry-After"]) >= 1

    metrics_text = tc.get("/metrics").text
    assert 'cortexglass_rate_limit_hits_total{backend="memory"} 1.0' in metrics_text


def test_audit_hash_chain_detects_database_tampering(env):
    tc, app = env
    admin_tokens = _login(tc, "admin@example.com", "AdminStrongPassword!99")
    admin_hdr = {"Authorization": f"Bearer {admin_tokens['access_token']}"}

    # Chain starts valid
    verify_ok = tc.get("/v1/audit/verify", headers=admin_hdr)
    assert verify_ok.status_code == 200
    assert verify_ok.json()["valid"] is True
    assert verify_ok.json()["entries"] >= 2

    # Simulate insider tampering directly in SQL
    with app.state.session_factory() as db:
        db.execute(text("UPDATE audit_events SET action = 'tampered.action' WHERE seq = 1"))
        db.commit()

    verify_bad = tc.get("/v1/audit/verify", headers=admin_hdr)
    assert verify_bad.status_code == 200
    assert verify_bad.json()["valid"] is False
    assert verify_bad.json()["broken_seq"] == 1
    assert verify_bad.json()["reason"] == "event_hash_mismatch"


def test_non_admin_cannot_read_audit_ledger(env):
    tc, _ = env
    assert tc.post("/v1/auth/register", json={"email": "user@example.com", "password": "Password123!", "role": "candidate"}).status_code == 201
    tokens = _login(tc, "user@example.com", "Password123!")
    hdr = {"Authorization": f"Bearer {tokens['access_token']}"}
    assert tc.get("/v1/audit", headers=hdr).status_code == 403
    assert tc.get("/v1/audit/verify", headers=hdr).status_code == 403
