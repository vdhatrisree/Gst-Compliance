"""
Phase 13 Integration Tests:
1. Encrypted PDF blob contains no readable plaintext (%PDF header absent).
2. User passing RLS (same org) but lacking CP-ABE attributes is blocked from decrypting.
3. Re-key job updates policy_expr, wrapped_dek, and key_epoch when policies/epochs change.
4. RLS-vs-ABE consistency report shows 0 unexpected mismatches.
"""

from __future__ import annotations

import base64
import json

import pytest
from fastapi.testclient import TestClient

from app import app
from cpabe_bsw07 import BSW07Authority
from rekey_and_consistency import build_consistency_report, rekey_encrypted_documents


def _fake_jwt(sub: str) -> str:
    hdr = base64.urlsafe_b64encode(b'{"alg":"HS256"}').rstrip(b"=").decode()
    pay = base64.urlsafe_b64encode(json.dumps({"sub": sub}).encode()).rstrip(b"=").decode()
    return f"{hdr}.{pay}.sig"


def test_encrypted_pdf_storage_and_attribute_enforcement():
    client = TestClient(app)
    client.post("/setup")

    sample_pdf = b"%PDF-1.4\n1 0 obj\n<< /Title (Confidential GST Return) >>\nendobj\n"
    enc_res = client.post(
        "/encrypt-pdf",
        json={
            "pdf_b64": base64.b64encode(sample_pdf).decode("ascii"),
            "organization_id": "ORG001",
            "document_type": "License",
            "classification": "Confidential",
            "allowed_roles": ["Admin", "Compliance Officer"],
        },
    )
    assert enc_res.status_code == 200
    payload = enc_res.json()

    # Ciphertext blob has no readable PDF header
    ct_bytes = base64.b64decode(payload["ciphertext_b64"])
    assert b"%PDF" not in ct_bytes
    assert b"Confidential GST Return" not in ct_bytes
    assert payload["plaintext_hash"] != payload["ciphertext_hash"]

    # User who passes org RLS (ORG001) but has HR Manager role cannot decrypt
    hr_jwt = _fake_jwt("00000000-0000-0000-0000-000000000006")
    denied_res = client.post(
        "/decrypt-pdf",
        headers={"Authorization": f"Bearer {hr_jwt}"},
        json={
            "ciphertext_b64": payload["ciphertext_b64"],
            "wrapped_dek": payload["wrapped_dek"],
            "user_id": "DEMO006",
            "attributes": ["org:ORG001", "type:LICENSE", "cls:CONFIDENTIAL", "role:HR_MANAGER"],
        },
    )
    assert denied_res.status_code == 403

    # Matching Compliance Officer decrypts cleanly
    co_jwt = _fake_jwt("00000000-0000-0000-0000-000000000002")
    ok_res = client.post(
        "/decrypt-pdf",
        headers={"Authorization": f"Bearer {co_jwt}"},
        json={
            "ciphertext_b64": payload["ciphertext_b64"],
            "wrapped_dek": payload["wrapped_dek"],
            "user_id": "DEMO002",
            "attributes": [
                "org:ORG001",
                "type:LICENSE",
                "cls:CONFIDENTIAL",
                "role:COMPLIANCE_OFFICER",
            ],
        },
    )
    assert ok_res.status_code == 200
    assert base64.b64decode(ok_res.json()["pdf_b64"]) == sample_pdf


def test_rekey_job_and_consistency_report():
    users = [
        {"user_id": "DEMO001", "organization_id": "ORG001", "role": "Admin"},
        {"user_id": "DEMO006", "organization_id": "ORG001", "role": "HR Manager"},
        {"user_id": "U041", "organization_id": "ORG088", "role": "Accountant"},
    ]
    docs = [
        {
            "document_id": "DTEST006",
            "organization_id": "ORG001",
            "document_type": "License",
            "classification": "Confidential",
        },
        {
            "document_id": "DTEST012",
            "organization_id": "ORG088",
            "document_type": "GST Return",
            "classification": "Confidential",
        },
    ]
    rp = [
        {"role": "Admin", "action": "READ", "allowed": True},
        {"role": "HR Manager", "action": "READ", "allowed": True},
        {"role": "Accountant", "action": "READ", "allowed": True},
    ]
    ap = [
        {
            "role": "HR Manager",
            "document_type": "License",
            "classification": "Confidential",
            "action": "READ",
            "decision": "Deny",
        }
    ]

    report = build_consistency_report(users, docs, rp, ap)
    assert report["pairs_checked"] == 6
    assert report["mismatches_count"] == 0

    auth = BSW07Authority()
    auth.bump_epoch("role:ADMIN")
    rekeyed = rekey_encrypted_documents(auth, docs, {"DTEST006": b"k" * 32}, rp, ap)
    assert len(rekeyed) == 1
    assert rekeyed[0]["key_epoch"] == 2
    assert "role:HR_MANAGER" not in rekeyed[0]["policy_expr"]

