"""
Local-only FastAPI CP-ABE Attribute Authority Service (Phase 12).
- Master secret & key-wrapping secret live only in memory/env (never in DB).
- /keygen verifies the caller's Supabase JWT and reads attributes from public.users.
"""

from __future__ import annotations

import base64
import json
import os
from typing import Any

from fastapi import Depends, FastAPI, Header, HTTPException
from pydantic import BaseModel

from cpabe_bsw07 import BSW07Authority, compile_policy, norm_attr

app = FastAPI(title="GST Compliance CP-ABE Service", version="0.1.0")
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


class RotateEpochRequest(BaseModel):
    attribute: str


def _decode_jwt_sub(authorization: str | None = Header(default=None)) -> str:
    if not authorization or not authorization.startswith("Bearer "):
        raise HTTPException(status_code=401, detail="Missing Bearer JWT")
    token = authorization.split(" ", 1)[1].strip()
    jwt_secret = os.environ.get("SUPABASE_JWT_SECRET")

    if jwt_secret:
        # Verify HS256 signature using cryptography HMAC
        import hashlib
        import hmac

        parts = token.split(".")
        if len(parts) != 3:
            raise HTTPException(status_code=401, detail="Malformed JWT")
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

    # Local dev mode without SUPABASE_JWT_SECRET: parse payload sub
    parts = token.split(".")
    if len(parts) != 3:
        raise HTTPException(status_code=401, detail="Malformed JWT")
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


@app.post("/rotate-epoch")
def rotate_epoch(req: RotateEpochRequest):
    new_epoch = authority.bump_epoch(req.attribute)
    return {"attribute": req.attribute, "epoch": new_epoch}

