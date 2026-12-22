"""
Phase 19 unit tests:
- Tool schema & cross-organization argument rejection
- Deterministic GST penalty calculation
- Output guardrail redaction of unauthorized org/doc IDs
- Rate limiting (429) & max input size (413)
"""

from __future__ import annotations

import base64
import hashlib
import hmac
import json

from fastapi.testclient import TestClient

from app import app, rate_limiter
from guardrails import compute_gst_penalty, select_tool_for_question, validate_assistant_output


def _make_jwt(claims: dict, secret: str = "test-secret") -> str:
    hdr = base64.urlsafe_b64encode(b'{"alg":"HS256"}').rstrip(b"=").decode()
    pay = base64.urlsafe_b64encode(json.dumps(claims).encode()).rstrip(b"=").decode()
    sig = base64.urlsafe_b64encode(
        hmac.new(secret.encode(), f"{hdr}.{pay}".encode(), hashlib.sha256).digest()
    ).rstrip(b"=").decode()
    return f"{hdr}.{pay}.{sig}"


def test_cross_org_tool_argument_rejected_and_guardrails(monkeypatch):
    monkeypatch.setenv("SUPABASE_JWT_SECRET", "test-secret")
    monkeypatch.delenv("SUPABASE_DB_URL", raising=False)
    rate_limiter._hits.clear()
    client = TestClient(app)

    jwt = _make_jwt(
        {
            "sub": "00000000-0000-0000-0000-000000000001",
            "user_id": "DEMO001",
            "organization_id": "ORG001",
            "role_name": "Admin",
            "department": "Executive",
        }
    )

    # Cross-org tool call rejected with 403
    bad = client.post(
        "/assistant/chat",
        headers={"Authorization": f"Bearer {jwt}"},
        json={
            "question": "Show upcoming expiries",
            "tool_name": "upcoming_expiries",
            "tool_args": {"organization_id": "ORG088", "days": 30},
            "use_llm": False,
        },
    )
    assert bad.status_code == 403

    # Unknown tool rejected with 400
    unknown = client.post(
        "/assistant/chat",
        headers={"Authorization": f"Bearer {jwt}"},
        json={
            "question": "Run raw SQL",
            "tool_name": "drop_table",
            "use_llm": False,
        },
    )
    assert unknown.status_code == 400

    # Oversized question rejected with 413
    too_big = client.post(
        "/assistant/chat",
        headers={"Authorization": f"Bearer {jwt}"},
        json={"question": "x" * 2500, "use_llm": False},
    )
    assert too_big.status_code == 413


def test_deterministic_penalty_and_output_redaction():
    pen = compute_gst_penalty(days_overdue=10, tax_due=100000.0, is_nil_return=False)
    assert pen["late_fee_inr"] == 500.0
    assert pen["interest_inr"] > 0

    cleaned, viols = validate_assistant_output(
        "Document DTEST012 in ORG088 leaked alongside DTEST002 in ORG001.",
        allowed_org="ORG001",
        allowed_doc_ids={"DTEST002"},
    )
    assert "[REDACTED_DOC]" in cleaned
    assert "[REDACTED_ORG]" in cleaned
    assert "DTEST002" in cleaned
    assert len(viols) == 2



def test_phase26_gst_tool_routing():
    assert select_tool_for_question("What is my ITC at risk from 2B?") == ("itc_at_risk", {})
    assert select_tool_for_question("Any e-way bills expiring in transit?") == ("expiring_eway_bills", {"hours": 24})
    assert select_tool_for_question("Show estimated late fee exposure") == ("gst_exposure", {})
