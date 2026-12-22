"""
Phase 18 unit tests:
1. Index policy blocks Confidential & CP-ABE documents from /rag/index.
2. ORG088 user querying ORG001 document gets "No authorized sources" + DENIED audit log.
3. ORG001 Admin querying gets cited answer + ALLOWED audit log (no plaintext answer logged).
"""

from __future__ import annotations

import base64
import hashlib
import hmac
import json

from fastapi.testclient import TestClient

from app import AI_AUDIT_LOG, IN_MEMORY_CHUNKS, app


def _make_jwt(claims: dict, secret: str = "test-secret") -> str:
    hdr = base64.urlsafe_b64encode(b'{"alg":"HS256"}').rstrip(b"=").decode()
    pay = base64.urlsafe_b64encode(json.dumps(claims).encode()).rstrip(b"=").decode()
    sig = base64.urlsafe_b64encode(
        hmac.new(secret.encode(), f"{hdr}.{pay}".encode(), hashlib.sha256).digest()
    ).rstrip(b"=").decode()
    return f"{hdr}.{pay}.{sig}"


def test_rag_tenant_isolation_citations_and_audit(monkeypatch):
    monkeypatch.setenv("SUPABASE_JWT_SECRET", "test-secret")
    monkeypatch.delenv("SUPABASE_DB_URL", raising=False)
    IN_MEMORY_CHUNKS.clear()
    AI_AUDIT_LOG.clear()
    client = TestClient(app)

    jwt_org001 = _make_jwt(
        {
            "sub": "00000000-0000-0000-0000-000000000001",
            "user_id": "DEMO001",
            "organization_id": "ORG001",
            "role_name": "Admin",
            "department": "Executive",
        }
    )
    jwt_org088 = _make_jwt(
        {
            "sub": "00000000-0000-0000-0000-000000000041",
            "user_id": "U041",
            "organization_id": "ORG088",
            "role_name": "Accountant",
            "department": "Finance",
        }
    )

    # Confidential doc blocked from /rag/index
    bad_idx = client.post(
        "/rag/index",
        headers={"Authorization": f"Bearer {jwt_org001}"},
        json={
            "document_id": "DTEST006",
            "document_name": "TEST_License_Conf.pdf",
            "document_type": "License",
            "classification": "Confidential",
            "pages": [{"page": 1, "text": "Confidential license"}],
        },
    )
    assert bad_idx.status_code == 403

    # Public doc indexed by ORG001
    ok_idx = client.post(
        "/rag/index",
        headers={"Authorization": f"Bearer {jwt_org001}"},
        json={
            "document_id": "DTEST002",
            "document_name": "TEST_GSTCert_Public.pdf",
            "document_type": "GST Certificate",
            "classification": "Public",
            "pages": [{"page": 1, "text": "ORG001 GST Registration Certificate is Active."}],
        },
    )
    assert ok_idx.status_code == 200
    assert ok_idx.json()["indexed_chunks"] == 1

    # ORG088 user asks -> "No authorized sources"
    res88 = client.post(
        "/rag/query",
        headers={"Authorization": f"Bearer {jwt_org088}"},
        json={"question": "What is ORG001 GST certificate status?", "use_llm": False},
    )
    assert res88.status_code == 200
    assert "No authorized sources" in res88.json()["answer"]
    assert res88.json()["citations"] == []

    # ORG001 Admin asks -> cited answer
    res01 = client.post(
        "/rag/query",
        headers={"Authorization": f"Bearer {jwt_org001}"},
        json={"question": "What is ORG001 GST certificate status?", "use_llm": False},
    )
    assert res01.status_code == 200
    assert res01.json()["retrieved_count"] == 1
    assert res01.json()["citations"][0]["document_name"] == "TEST_GSTCert_Public.pdf"

    # Audit log recorded both with question_hash & no plaintext answer
    assert len(AI_AUDIT_LOG) == 2
    assert AI_AUDIT_LOG[0]["decision"] == "DENIED"
    assert AI_AUDIT_LOG[1]["decision"] == "ALLOWED"
    assert "answer" not in AI_AUDIT_LOG[1]

