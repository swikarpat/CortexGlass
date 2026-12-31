"""Append-only SHA-256 hash-chained audit ledger and tamper verifier."""

from __future__ import annotations

import hashlib
import json
import uuid
from datetime import datetime, timezone
from typing import Any

from sqlalchemy import select
from sqlalchemy.orm import Session

from app.models import AuditEvent

GENESIS_HASH = "GENESIS"


def _compute_hash(
    *,
    event_id: str,
    trace_id: str,
    actor_id: str,
    actor_role: str,
    action: str,
    outcome: str,
    detail_json: str,
    created_at: str,
    prev_hash: str,
) -> str:
    canonical = json.dumps(
        {
            "event_id": event_id,
            "trace_id": trace_id,
            "actor_id": actor_id,
            "actor_role": actor_role,
            "action": action,
            "outcome": outcome,
            "detail_json": detail_json,
            "created_at": created_at,
            "prev_hash": prev_hash,
        },
        sort_keys=True,
        separators=(",", ":"),
    )
    return hashlib.sha256(canonical.encode("utf-8")).hexdigest()


def append_audit(
    db: Session,
    *,
    trace_id: str,
    actor_id: str,
    actor_role: str,
    action: str,
    outcome: str,
    details: dict[str, Any] | None = None,
) -> AuditEvent:
    last = db.execute(select(AuditEvent).order_by(AuditEvent.seq.desc()).limit(1)).scalar_one_or_none()
    prev_hash = last.event_hash if last else GENESIS_HASH
    event_id = str(uuid.uuid4())
    created_at = datetime.now(timezone.utc).isoformat()
    detail_json = json.dumps(details or {}, sort_keys=True, separators=(",", ":"))
    event_hash = _compute_hash(
        event_id=event_id,
        trace_id=trace_id,
        actor_id=actor_id,
        actor_role=actor_role,
        action=action,
        outcome=outcome,
        detail_json=detail_json,
        created_at=created_at,
        prev_hash=prev_hash,
    )
    row = AuditEvent(
        event_id=event_id,
        trace_id=trace_id,
        actor_id=actor_id,
        actor_role=actor_role,
        action=action,
        outcome=outcome,
        detail_json=detail_json,
        created_at=created_at,
        prev_hash=prev_hash,
        event_hash=event_hash,
    )
    db.add(row)
    db.commit()
    db.refresh(row)
    return row


def verify_audit_chain(db: Session) -> dict[str, Any]:
    rows = db.execute(select(AuditEvent).order_by(AuditEvent.seq.asc())).scalars().all()
    expected_prev = GENESIS_HASH
    for row in rows:
        if row.prev_hash != expected_prev:
            return {
                "valid": False,
                "entries": len(rows),
                "broken_seq": row.seq,
                "reason": "prev_hash_mismatch",
            }
        recomputed = _compute_hash(
            event_id=row.event_id,
            trace_id=row.trace_id,
            actor_id=row.actor_id,
            actor_role=row.actor_role,
            action=row.action,
            outcome=row.outcome,
            detail_json=row.detail_json,
            created_at=row.created_at,
            prev_hash=row.prev_hash,
        )
        if row.event_hash != recomputed:
            return {
                "valid": False,
                "entries": len(rows),
                "broken_seq": row.seq,
                "reason": "event_hash_mismatch",
            }
        expected_prev = row.event_hash
    return {"valid": True, "entries": len(rows), "broken_seq": None, "reason": "ok"}
