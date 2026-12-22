"""
Unit tests for BSW07 pairing-based CP-ABE, collusion resistance, epoch revocation,
policy compiler, and FastAPI endpoints.
"""

from __future__ import annotations

import base64
import json
import secrets

import pytest
from fastapi.testclient import TestClient

from app import app
from cpabe_bsw07 import (
    BSW07Authority,
    compile_policy,
    decrypt_dek_with_raw_sk,
)


def _fake_jwt(sub: str) -> str:
    hdr = base64.urlsafe_b64encode(b'{"alg":"HS256"}').rstrip(b"=").decode()
    pay = base64.urlsafe_b64encode(json.dumps({"sub": sub}).encode()).rstrip(b"=").decode()
    return f"{hdr}.{pay}.sig"


def test_encrypt_decrypt_matching_attributes():
    auth = BSW07Authority()
    policy = compile_policy("ORG001", "GST Return", "Confidential", ["Accountant", "Admin"])
    assert policy == "org:ORG001 AND type:GST_RETURN AND cls:CONFIDENTIAL AND (role:ACCOUNTANT OR role:ADMIN)"

    dek = secrets.token_bytes(32)
    env = auth.encrypt_dek(dek, policy)
    sk_wrap = auth.keygen("DEMO003", ["org:ORG001", "type:GST_RETURN", "cls:CONFIDENTIAL", "role:ACCOUNTANT"])
    recovered = auth.decrypt_dek(env, sk_wrap)
    assert recovered == dek


def test_decrypt_fails_wrong_attributes():
    auth = BSW07Authority()
    policy = "org:ORG001 AND role:ADMIN"
    dek = secrets.token_bytes(32)
    env = auth.encrypt_dek(dek, policy)

    wrong_org = auth.keygen("U041", ["org:ORG088", "role:ADMIN"])
    with pytest.raises(PermissionError):
        auth.decrypt_dek(env, wrong_org)

    wrong_role = auth.keygen("DEMO006", ["org:ORG001", "role:HR_MANAGER"])
    with pytest.raises(PermissionError):
        auth.decrypt_dek(env, wrong_role)


def test_collusion_resistance():
    """
    Two users each hold half of the required attributes:
      User A has org:ORG001 (with random r_A)
      User B has role:ADMIN (with random r_B)
    Combining User A's D + org:ORG001 key with User B's role:ADMIN key MUST fail!
    """
    auth = BSW07Authority()
    dek = secrets.token_bytes(32)
    env = auth.encrypt_dek(dek, "org:ORG001 AND role:ADMIN")

    sk_a = auth.unwrap_user_key(auth.keygen("USER_A", ["org:ORG001"]))
    sk_b = auth.unwrap_user_key(auth.keygen("USER_B", ["role:ADMIN"]))

    # Collude by merging B's attribute key into A's key bundle
    colluded_sk = {
        "user_id": "COLLUDER",
        "D": sk_a["D"],
        "attr_epochs": {**sk_a["attr_epochs"], **sk_b["attr_epochs"]},
        "attr_keys": {**sk_a["attr_keys"], **sk_b["attr_keys"]},
    }

    with pytest.raises(PermissionError):
        decrypt_dek_with_raw_sk(env, colluded_sk)


def test_epoch_revocation_and_rekey():
    auth = BSW07Authority()
    policy = "org:ORG001 AND role:ACCOUNTANT"
    dek_v1 = secrets.token_bytes(32)

    sk_v1 = auth.keygen("DEMO003", ["org:ORG001", "role:ACCOUNTANT"])
    env_v1 = auth.encrypt_dek(dek_v1, policy)
    assert auth.decrypt_dek(env_v1, sk_v1) == dek_v1

    # Bump epoch for role:ACCOUNTANT -> old key cannot decrypt re-keyed document
    new_ep = auth.bump_epoch("role:ACCOUNTANT")
    assert new_ep == 2

    dek_v2 = secrets.token_bytes(32)
    env_v2 = auth.encrypt_dek(dek_v2, policy)
    with pytest.raises(PermissionError):
        auth.decrypt_dek(env_v2, sk_v1)

    # Re-issued key at epoch 2 succeeds
    sk_v2 = auth.keygen("DEMO003", ["org:ORG001", "role:ACCOUNTANT"])
    assert auth.decrypt_dek(env_v2, sk_v2) == dek_v2


def test_fastapi_endpoints():
    client = TestClient(app)
    assert client.get("/health").status_code == 200
    client.post("/setup")

    jwt = _fake_jwt("00000000-0000-0000-0000-000000000001")
    kg = client.post(
        "/keygen",
        headers={"Authorization": f"Bearer {jwt}"},
        json={"user_id": "DEMO001", "attributes": ["org:ORG001", "role:ADMIN"]},
    )
    assert kg.status_code == 200

    dek_b64 = base64.b64encode(b"0123456789abcdef0123456789abcdef").decode()
    enc = client.post("/encrypt", json={"dek_b64": dek_b64, "policy": "org:ORG001 AND role:ADMIN"})
    assert enc.status_code == 200
    env = enc.json()["envelope"]

    dec = client.post("/decrypt", json={"envelope": env, "user_id": "DEMO001"})
    assert dec.status_code == 200
    assert dec.json()["dek_b64"] == dek_b64

