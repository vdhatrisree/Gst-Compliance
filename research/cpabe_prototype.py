"""
Policy-Tree CP-ABE Prototype (Shamir Threshold Access Tree + Authenticated Encryption)
for the GST Compliance Research Layer (Phase 8).

Supports:
- Authority setup, attribute key generation, JSON keystore persistence, and key rotation
- Monotone boolean policy trees (AND / OR) over user attributes (e.g. org, role, dept, clearance)
- Authenticated document encryption (SHA-256 CTR + HMAC-SHA256)
"""

from __future__ import annotations

import hashlib
import hmac
import json
import secrets
from dataclasses import dataclass
from pathlib import Path
from typing import Any

# 256-bit prime field for Shamir secret sharing (2^256 - 189)
FIELD_PRIME = (1 << 256) - 189


@dataclass
class PolicyNode:
    kind: str  # "AND", "OR", or "ATTR"
    value: str = ""
    children: list[PolicyNode] | None = None


def parse_policy(expr: str) -> PolicyNode:
    """Parse a boolean policy expression with AND, OR, and parentheses."""
    tokens = _tokenize(expr)
    node, pos = _parse_or(tokens, 0)
    if pos != len(tokens):
        raise ValueError(f"Unexpected token at position {pos}: {tokens[pos:]}")
    return node


def _tokenize(expr: str) -> list[str]:
    tokens: list[str] = []
    i = 0
    while i < len(expr):
        ch = expr[i]
        if ch.isspace():
            i += 1
        elif ch in ("(", ")"):
            tokens.append(ch)
            i += 1
        else:
            j = i
            while j < len(expr) and not expr[j].isspace() and expr[j] not in ("(", ")"):
                j += 1
            tokens.append(expr[i:j])
            i = j
    return tokens


def _parse_or(tokens: list[str], pos: int) -> tuple[PolicyNode, int]:
    left, pos = _parse_and(tokens, pos)
    children = [left]
    while pos < len(tokens) and tokens[pos].upper() == "OR":
        right, pos = _parse_and(tokens, pos + 1)
        children.append(right)
    if len(children) == 1:
        return left, pos
    return PolicyNode(kind="OR", children=children), pos


def _parse_and(tokens: list[str], pos: int) -> tuple[PolicyNode, int]:
    left, pos = _parse_atom(tokens, pos)
    children = [left]
    while pos < len(tokens) and tokens[pos].upper() == "AND":
        right, pos = _parse_atom(tokens, pos + 1)
        children.append(right)
    if len(children) == 1:
        return left, pos
    return PolicyNode(kind="AND", children=children), pos


def _parse_atom(tokens: list[str], pos: int) -> tuple[PolicyNode, int]:
    if pos >= len(tokens):
        raise ValueError("Unexpected end of policy expression")
    if tokens[pos] == "(":
        node, pos = _parse_or(tokens, pos + 1)
        if pos >= len(tokens) or tokens[pos] != ")":
            raise ValueError("Missing closing parenthesis in policy")
        return node, pos + 1
    # Support multi-word attributes quoted or unquoted? Keep single token like role:Compliance_Officer
    return PolicyNode(kind="ATTR", value=tokens[pos]), pos + 1


def _derive_attr_key(msk: bytes, attr: str, version: int) -> bytes:
    msg = f"v{version}:{attr}".encode("utf-8")
    return hmac.new(msk, msg, hashlib.sha256).digest()


def _xor_stream(key: bytes, nonce: bytes, data: bytes) -> bytes:
    out = bytearray(len(data))
    counter = 0
    offset = 0
    while offset < len(data):
        block = hashlib.sha256(key + nonce + counter.to_bytes(4, "big")).digest()
        chunk_len = min(len(block), len(data) - offset)
        for k in range(chunk_len):
            out[offset + k] = data[offset + k] ^ block[k]
        offset += chunk_len
        counter += 1
    return bytes(out)


def _eval_poly(coeffs: list[int], x: int) -> int:
    acc = 0
    for c in reversed(coeffs):
        acc = (acc * x + c) % FIELD_PRIME
    return acc


def _lagrange_zero(points: list[tuple[int, int]]) -> int:
    secret = 0
    for i, (xi, yi) in enumerate(points):
        num = 1
        den = 1
        for j, (xj, _) in enumerate(points):
            if i != j:
                num = (num * (-xj % FIELD_PRIME)) % FIELD_PRIME
                den = (den * ((xi - xj) % FIELD_PRIME)) % FIELD_PRIME
        lagrange = (num * pow(den, FIELD_PRIME - 2, FIELD_PRIME)) % FIELD_PRIME
        secret = (secret + yi * lagrange) % FIELD_PRIME
    return secret


class CPABEAuthority:
    """Manages master secret, attribute key issuance, storage, and rotation."""

    def __init__(self, msk: bytes | None = None, key_version: int = 1) -> None:
        self.msk = msk or secrets.token_bytes(32)
        self.key_version = key_version

    def keygen(self, user_id: str, attributes: list[str]) -> dict[str, Any]:
        keys = {
            attr: _derive_attr_key(self.msk, attr, self.key_version).hex()
            for attr in attributes
        }
        return {
            "user_id": user_id,
            "key_version": self.key_version,
            "attributes": list(attributes),
            "keys": keys,
        }

    def rotate(self, keystore: dict[str, dict[str, Any]]) -> dict[str, dict[str, Any]]:
        """Increment key_version and re-issue attribute keys for all users."""
        self.key_version += 1
        rotated: dict[str, dict[str, Any]] = {}
        for uid, entry in keystore.items():
            rotated[uid] = self.keygen(uid, entry["attributes"])
        return rotated

    def save_keystore(self, path: Path, keystore: dict[str, dict[str, Any]]) -> None:
        payload = {
            "key_version": self.key_version,
            "users": keystore,
        }
        path.write_text(json.dumps(payload, indent=2), encoding="utf-8")

    def encrypt_document(self, plaintext: bytes, policy_expr: str) -> dict[str, Any]:
        tree = parse_policy(policy_expr)
        dek_int = secrets.randbelow(FIELD_PRIME - 1) + 1
        dek_bytes = dek_int.to_bytes(32, "big")
        nonce = secrets.token_bytes(16)
        ciphertext = _xor_stream(dek_bytes, nonce, plaintext)
        tag = hmac.new(dek_bytes, nonce + ciphertext, hashlib.sha256).hexdigest()

        sealed_tree = self._seal_node(tree, dek_int)
        return {
            "key_version": self.key_version,
            "policy": policy_expr,
            "nonce": nonce.hex(),
            "ciphertext": ciphertext.hex(),
            "tag": tag,
            "tree": sealed_tree,
        }

    def _seal_node(self, node: PolicyNode, secret: int) -> dict[str, Any]:
        if node.kind == "ATTR":
            attr_key = _derive_attr_key(self.msk, node.value, self.key_version)
            share_bytes = secret.to_bytes(32, "big")
            share_nonce = secrets.token_bytes(16)
            enc_share = _xor_stream(attr_key, share_nonce, share_bytes)
            return {
                "kind": "ATTR",
                "value": node.value,
                "nonce": share_nonce.hex(),
                "enc_share": enc_share.hex(),
            }

        children = node.children or []
        threshold = len(children) if node.kind == "AND" else 1
        coeffs = [secret] + [secrets.randbelow(FIELD_PRIME) for _ in range(threshold - 1)]
        sealed_children = []
        for idx, child in enumerate(children, start=1):
            child_secret = _eval_poly(coeffs, idx)
            sealed_children.append(
                {"index": idx, "node": self._seal_node(child, child_secret)}
            )
        return {
            "kind": node.kind,
            "threshold": threshold,
            "children": sealed_children,
        }


def decrypt_document(envelope: dict[str, Any], user_key_bundle: dict[str, Any]) -> bytes:
    """Attempt to decrypt a CP-ABE envelope using a user's attribute key bundle."""
    if envelope["key_version"] != user_key_bundle["key_version"]:
        raise PermissionError(
            f"Key version mismatch: document v{envelope['key_version']} vs user v{user_key_bundle['key_version']}"
        )

    user_keys: dict[str, str] = user_key_bundle["keys"]
    secret = _unseal_node(envelope["tree"], user_keys)
    if secret is None:
        raise PermissionError("User attributes do not satisfy document access policy")

    dek_bytes = secret.to_bytes(32, "big")
    nonce = bytes.fromhex(envelope["nonce"])
    ciphertext = bytes.fromhex(envelope["ciphertext"])
    expected_tag = hmac.new(dek_bytes, nonce + ciphertext, hashlib.sha256).hexdigest()
    if not hmac.compare_digest(expected_tag, envelope["tag"]):
        raise ValueError("Ciphertext integrity check failed")

    return _xor_stream(dek_bytes, nonce, ciphertext)


def _unseal_node(node: dict[str, Any], user_keys: dict[str, str]) -> int | None:
    if node["kind"] == "ATTR":
        hex_key = user_keys.get(node["value"])
        if not hex_key:
            return None
        attr_key = bytes.fromhex(hex_key)
        share_bytes = _xor_stream(
            attr_key, bytes.fromhex(node["nonce"]), bytes.fromhex(node["enc_share"])
        )
        return int.from_bytes(share_bytes, "big")

    threshold: int = node["threshold"]
    recovered: list[tuple[int, int]] = []
    for child_entry in node["children"]:
        val = _unseal_node(child_entry["node"], user_keys)
        if val is not None:
            recovered.append((child_entry["index"], val))
            if len(recovered) == threshold:
                break

    if len(recovered) < threshold:
        return None
    return _lagrange_zero(recovered)


if __name__ == "__main__":
    auth = CPABEAuthority()
    policy = "(org:ORG001 AND (role:Admin OR role:Compliance_Officer))"

    keystore = {
        "DEMO001": auth.keygen("DEMO001", ["org:ORG001", "role:Admin"]),
        "DEMO002": auth.keygen("DEMO002", ["org:ORG001", "role:Compliance_Officer"]),
        "DEMO006": auth.keygen("DEMO006", ["org:ORG001", "role:HR_Manager"]),
        "U041": auth.keygen("U041", ["org:ORG088", "role:Admin"]),
    }

    sample_pdf = b"%PDF-1.4\n1 0 obj\n<< /Type /Catalog >>\nendobj\n"
    env = auth.encrypt_document(sample_pdf, policy)

    for uid in ("DEMO001", "DEMO002", "DEMO006", "U041"):
        try:
            pt = decrypt_document(env, keystore[uid])
            print(f"{uid}: DECRYPTED OK ({len(pt)} bytes)")
        except PermissionError as exc:
            print(f"{uid}: BLOCKED ({exc})")

    # Key rotation test
    rotated_store = auth.rotate(keystore)
    try:
        decrypt_document(env, rotated_store["DEMO001"])
        print("Rotation check: UNEXPECTED SUCCESS with v2 key on v1 envelope")
    except PermissionError as exc:
        print(f"Rotation check: v2 key rejected on v1 envelope ({exc})")

