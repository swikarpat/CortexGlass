"""Argon2id hashing, RS256 JWT tokens, and RBAC scope enforcement."""

from __future__ import annotations

import secrets
import uuid
from dataclasses import dataclass
from datetime import datetime, timedelta, timezone
from pathlib import Path

import jwt
from argon2 import PasswordHasher
from argon2.exceptions import VerifyMismatchError
from cryptography.hazmat.primitives import serialization
from cryptography.hazmat.primitives.asymmetric import rsa

from app.config import Settings

# Least-privilege RBAC matrix: role -> granted scopes
ROLE_SCOPES: dict[str, frozenset[str]] = {
    "viewer": frozenset({"models:read"}),
    "candidate": frozenset({"models:read", "llm:invoke", "keys:self"}),
    "admin": frozenset({"models:read", "llm:invoke", "keys:self", "keys:manage", "audit:read", "simulate:run"}),
}

_hasher = PasswordHasher()


def hash_secret(raw: str) -> str:
    return _hasher.hash(raw)


def verify_secret(raw: str, hashed: str) -> bool:
    try:
        return _hasher.verify(hashed, raw)
    except (VerifyMismatchError, ValueError):
        return False


def generate_api_key() -> tuple[str, str, str]:
    """Return (raw_key, lookup_prefix, argon2_hash). Raw key is shown once only."""
    token_id = secrets.token_hex(4)
    secret_part = secrets.token_urlsafe(24)
    prefix = f"cg_live_{token_id}"
    raw_key = f"{prefix}.{secret_part}"
    return raw_key, prefix, hash_secret(raw_key)


def scopes_for_role(role: str) -> list[str]:
    return sorted(ROLE_SCOPES.get(role, frozenset()))


def has_scope(scopes: set[str], required: str) -> bool:
    return required in scopes


@dataclass(frozen=True)
class RSAKeyPair:
    private_pem: bytes
    public_pem: bytes
    kid: str
    ephemeral: bool


def load_or_generate_keys(settings: Settings) -> RSAKeyPair:
    if settings.jwt_private_key_path and settings.jwt_public_key_path:
        priv = Path(settings.jwt_private_key_path).read_bytes()
        pub = Path(settings.jwt_public_key_path).read_bytes()
        return RSAKeyPair(private_pem=priv, public_pem=pub, kid="configured-rsa-1", ephemeral=False)

    private_key = rsa.generate_private_key(public_exponent=65537, key_size=2048)
    priv_pem = private_key.private_bytes(
        encoding=serialization.Encoding.PEM,
        format=serialization.PrivateFormat.PKCS8,
        encryption_algorithm=serialization.NoEncryption(),
    )
    pub_pem = private_key.public_key().public_bytes(
        encoding=serialization.Encoding.PEM,
        format=serialization.PublicFormat.SubjectPublicKeyInfo,
    )
    return RSAKeyPair(private_pem=priv_pem, public_pem=pub_pem, kid="ephemeral-rsa-dev", ephemeral=True)


class JWTManager:
    def __init__(self, keys: RSAKeyPair, access_ttl: int, refresh_ttl: int, issuer: str = "cortexglass-controlplane") -> None:
        self.keys = keys
        self.access_ttl = access_ttl
        self.refresh_ttl = refresh_ttl
        self.issuer = issuer

    def _issue(self, *, user_id: str, email: str, role: str, token_type: str, ttl: int) -> tuple[str, str, int]:
        now = datetime.now(timezone.utc)
        jti = str(uuid.uuid4())
        exp = now + timedelta(seconds=ttl)
        payload = {
            "iss": self.issuer,
            "sub": user_id,
            "email": email,
            "role": role,
            "scopes": scopes_for_role(role),
            "typ": token_type,
            "jti": jti,
            "iat": int(now.timestamp()),
            "exp": int(exp.timestamp()),
        }
        token = jwt.encode(payload, self.keys.private_pem, algorithm="RS256", headers={"kid": self.keys.kid})
        return token, jti, ttl

    def issue_pair(self, user_id: str, email: str, role: str) -> dict:
        access, access_jti, access_ttl = self._issue(
            user_id=user_id, email=email, role=role, token_type="access", ttl=self.access_ttl
        )
        refresh, refresh_jti, refresh_ttl = self._issue(
            user_id=user_id, email=email, role=role, token_type="refresh", ttl=self.refresh_ttl
        )
        return {
            "access_token": access,
            "refresh_token": refresh,
            "token_type": "bearer",
            "expires_in": access_ttl,
            "access_jti": access_jti,
            "refresh_jti": refresh_jti,
            "refresh_ttl": refresh_ttl,
        }

    def decode(self, token: str, expected_type: str = "access") -> dict:
        claims = jwt.decode(
            token,
            self.keys.public_pem,
            algorithms=["RS256"],
            issuer=self.issuer,
            options={"require": ["exp", "iat", "sub", "jti", "typ", "role"]},
        )
        if claims.get("typ") != expected_type:
            raise jwt.InvalidTokenError(f"Expected {expected_type} token")
        return claims
