"""
Local-only FastAPI CP-ABE Attribute Authority Service (Phases 12 & 13).
- Master secret & key-wrapping secret live only in memory/env (never in DB).
- /keygen verifies the caller's Supabase JWT and reads attributes from public.users.
- /encrypt-pdf & /decrypt-pdf provide hybrid AES-256-GCM + BSW07 CP-ABE PDF protection.
"""

from __future__ import annotations

import base64
import hashlib
import json
import os
import secrets
from typing import Any

from cryptography.hazmat.primitives.ciphers.aead import AESGCM
from fastapi import Depends, FastAPI, Header, HTTPException
from pydantic import BaseModel

from cpabe_bsw07 import BSW07Authority, compile_policy, norm_attr

app = FastAPI(title="GST Compliance CP-ABE Service", version="0.2.0")
authority = BSW07Authority()
USER_KEYSTORE: dict[str, dict[str, Any]] = {}


class KeygenRequest(BaseModel):
    user_id: str | None = None
    attributes: list[str] | None = None


class CompilePolicyRequest(BaseModel):
    organization_id: str
    document_type: str
    classification: str
    allowed_roles: list[str]


class EncryptRequest(BaseModel):
    dek_b64: str
    policy: str


class DecryptRequest(BaseModel):
    envelope: dict[str, Any]
    user_id: str


class EncryptPdfRequest(BaseModel):
    pdf_b64: str
    organization_id: str
    document_type: str
    classification: str
    allowed_roles: list[str] | None = None
    policy_override: str | None = None


class DecryptPdfRequest(BaseModel):
    ciphertext_b64: str
    wrapped_dek: dict[str, Any]
    user_id: str | None = None
    attributes: list[str] | None = None


class RotateEpochRequest(BaseModel):
    attribute: str


def _decode_jwt_sub(authorization: str | None = Header(default=None)) -> str:
    if not authorization or not authorization.startswith("Bearer "):
        raise HTTPException(status_code=401, detail="Missing Bearer JWT")
    token = authorization.split(" ", 1)[1].strip()
    jwt_secret = os.environ.get("SUPABASE_JWT_SECRET")

    parts = token.split(".")
    if len(parts) != 3:
        raise HTTPException(status_code=401, detail="Malformed JWT")

    if jwt_secret:
        import hmac

        signing_input = f"{parts[0]}.{parts[1]}".encode("ascii")
        expected_sig = base64.urlsafe_b64encode(
            hmac.new(jwt_secret.encode("utf-8"), signing_input, hashlib.sha256).digest()
        ).rstrip(b"=").decode("ascii")
        if not hmac.compare_digest(expected_sig, parts[2]):
            raise HTTPException(status_code=401, detail="Invalid JWT signature")

    payload_b64 = parts[1] + "=" * (-len(parts[1]) % 4)
    claims = json.loads(base64.urlsafe_b64decode(payload_b64))
    sub = claims.get("sub")
    if not sub:
        raise HTTPException(status_code=401, detail="JWT missing sub")
    return str(sub)


def _fetch_user_attributes_from_db(auth_sub: str) -> tuple[str, list[str]]:
    db_url = os.environ.get("SUPABASE_DB_URL")
    if not db_url:
        raise HTTPException(
            status_code=500,
            detail="SUPABASE_DB_URL not configured for attribute lookup",
        )
    import psycopg

    with psycopg.connect(db_url, autocommit=True) as conn:
        with conn.cursor() as cur:
            cur.execute(
                """
                SELECT user_id, organization_id, role, department, authority_level
                FROM public.users
                WHERE auth_user_id = %s::uuid
                """,
                (auth_sub,),
            )
            row = cur.fetchone()
            if not row:
                raise HTTPException(status_code=404, detail="User profile not found")
            uid, org_id, role, dept, auth_lvl = row
            attrs = [
                norm_attr("org", org_id),
                norm_attr("role", role),
                norm_attr("dept", dept),
                f"auth_lvl:{auth_lvl}",
            ]
            return uid, attrs


@app.get("/health")
def health():
    return {"ok": True, "scheme": "BSW07-BN128"}


@app.post("/setup")
def setup():
    pk = authority.setup()
    USER_KEYSTORE.clear()
    return {"public_key": pk}


@app.post("/compile-policy")
def compile_policy_endpoint(req: CompilePolicyRequest):
    return {
        "policy": compile_policy(
            req.organization_id, req.document_type, req.classification, req.allowed_roles
        )
    }


@app.post("/keygen")
def keygen(req: KeygenRequest, sub: str = Depends(_decode_jwt_sub)):
    if req.attributes and req.user_id and not os.environ.get("SUPABASE_DB_URL"):
        uid, attrs = req.user_id, req.attributes
    else:
        uid, attrs = _fetch_user_attributes_from_db(sub)

    wrapped = authority.keygen(uid, attrs)
    USER_KEYSTORE[uid] = wrapped
    return {"user_id": uid, "attr_epochs": wrapped["attr_epochs"], "wrapped_key": wrapped}


@app.post("/encrypt")
def encrypt(req: EncryptRequest):
    dek = base64.b64decode(req.dek_b64)
    env = authority.encrypt_dek(dek, req.policy)
    return {"envelope": env}


@app.post("/decrypt")
def decrypt(req: DecryptRequest):
    wrapped = USER_KEYSTORE.get(req.user_id)
    if not wrapped:
        raise HTTPException(status_code=404, detail="No wrapped key for user")
    try:
        dek = authority.decrypt_dek(req.envelope, wrapped)
    except PermissionError as exc:
        raise HTTPException(status_code=403, detail=str(exc)) from exc
    return {"dek_b64": base64.b64encode(dek).decode("ascii")}


@app.post("/encrypt-pdf")
def encrypt_pdf(req: EncryptPdfRequest):
    pdf_bytes = base64.b64decode(req.pdf_b64)
    plaintext_hash = hashlib.sha256(pdf_bytes).hexdigest()

    if req.policy_override:
        policy = req.policy_override
    else:
        roles = req.allowed_roles or [
            "Admin",
            "Compliance Officer",
            "IT Administrator",
            "Legal Advisor",
            "Operations Head",
            "Finance Manager",
            "Accountant",
            "Tax Consultant",
            "Auditor",
            "HR Manager",
        ]
        policy = compile_policy(
            req.organization_id, req.document_type, req.classification, roles
        )

    dek = secrets.token_bytes(32)
    nonce = secrets.token_bytes(12)
    ct = AESGCM(dek).encrypt(nonce, pdf_bytes, policy.encode("utf-8"))
    ciphertext_blob = nonce + ct
    ciphertext_hash = hashlib.sha256(ciphertext_blob).hexdigest()

    wrapped_dek = authority.encrypt_dek(dek, policy)
    max_epoch = max(wrapped_dek.get("epochs", {}).values(), default=1)

    return {
        "encryption_scheme": "AES-256-GCM+BSW07",
        "policy_expr": policy,
        "key_epoch": max_epoch,
        "plaintext_hash": plaintext_hash,
        "ciphertext_hash": ciphertext_hash,
        "wrapped_dek": wrapped_dek,
        "ciphertext_b64": base64.b64encode(ciphertext_blob).decode("ascii"),
    }


@app.post("/decrypt-pdf")
def decrypt_pdf(req: DecryptPdfRequest, sub: str = Depends(_decode_jwt_sub)):
    if req.attributes and req.user_id and not os.environ.get("SUPABASE_DB_URL"):
        uid = req.user_id
        wrapped_sk = USER_KEYSTORE.get(uid) or authority.keygen(uid, req.attributes)
        USER_KEYSTORE[uid] = wrapped_sk
    else:
        uid, attrs = _fetch_user_attributes_from_db(sub)
        wrapped_sk = USER_KEYSTORE.get(uid)
        if not wrapped_sk:
            wrapped_sk = authority.keygen(uid, attrs)
            USER_KEYSTORE[uid] = wrapped_sk

    try:
        dek = authority.decrypt_dek(req.wrapped_dek, wrapped_sk)
    except PermissionError as exc:
        raise HTTPException(status_code=403, detail=str(exc)) from exc

    blob = base64.b64decode(req.ciphertext_b64)
    if len(blob) < 13:
        raise HTTPException(status_code=400, detail="Invalid ciphertext blob")
    nonce, ct = blob[:12], blob[12:]
    try:
        pdf_bytes = AESGCM(dek).decrypt(
            nonce, ct, req.wrapped_dek["policy"].encode("utf-8")
        )
    except Exception as exc:
        raise HTTPException(status_code=403, detail="Ciphertext authentication failed") from exc

    return {
        "pdf_b64": base64.b64encode(pdf_bytes).decode("ascii"),
        "plaintext_hash": hashlib.sha256(pdf_bytes).hexdigest(),
    }


@app.post("/rotate-epoch")
def rotate_epoch(req: RotateEpochRequest):
    new_epoch = authority.bump_epoch(req.attribute)
    return {"attribute": req.attribute, "epoch": new_epoch}
