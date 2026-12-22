"""
Unit tests for services/ai-service (JWT enforcement, user context loading, and index policy).
"""

from __future__ import annotations

import base64
import hashlib
import hmac
import json

from fastapi.testclient import TestClient

from app import app, is_persistent_index_allowed


def _make_jwt(claims: dict, secret: str = "test-secret") -> str:
    hdr = base64.urlsafe_b64encode(b'{"alg":"HS256"}').rstrip(b"=").decode()
    pay = base64.urlsafe_b64encode(json.dumps(claims).encode()).rstrip(b"=").decode()
    sig = base64.urlsafe_b64encode(
        hmac.new(secret.encode(), f"{hdr}.{pay}".encode(), hashlib.sha256).digest()
    ).rstrip(b"=").decode()
    return f"{hdr}.{pay}.{sig}"


def test_refuses_missing_or_invalid_jwt(monkeypatch):
    monkeypatch.setenv("SUPABASE_JWT_SECRET", "test-secret")
    monkeypatch.delenv("SUPABASE_DB_URL", raising=False)
    client = TestClient(app)

    assert client.get("/me").status_code == 401
    assert client.get("/me", headers={"Authorization": "Bearer bad"}).status_code == 401

    bad_sig = _make_jwt(
        {"sub": "u1", "user_id": "DEMO001", "organization_id": "ORG001", "role_name": "Admin"},
        secret="wrong-secret",
    )
    assert client.get("/me", headers={"Authorization": f"Bearer {bad_sig}"}).status_code == 401


def test_valid_jwt_loads_context_and_index_policy(monkeypatch):
    monkeypatch.setenv("SUPABASE_JWT_SECRET", "test-secret")
    monkeypatch.delenv("SUPABASE_DB_URL", raising=False)
    client = TestClient(app)

    jwt = _make_jwt(
        {
            "sub": "00000000-0000-0000-0000-000000000002",
            "user_id": "DEMO002",
            "organization_id": "ORG001",
            "role_name": "Compliance Officer",
            "department": "Compliance",
        }
    )
    me = client.get("/me", headers={"Authorization": f"Bearer {jwt}"})
    assert me.status_code == 200
    assert me.json()["organization_id"] == "ORG001"
    assert me.json()["role"] == "Compliance Officer"

    # Public & Internal unencrypted -> persistent index allowed
    assert is_persistent_index_allowed("Public", None) is True
    assert is_persistent_index_allowed("Internal", None) is True
    # Confidential or CP-ABE encrypted -> persistent index DENIED
    assert is_persistent_index_allowed("Confidential", None) is False
    assert is_persistent_index_allowed("Internal", "AES-256-GCM+BSW07") is False

