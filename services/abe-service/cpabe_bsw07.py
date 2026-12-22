"""
BSW07-style Pairing-Based CP-ABE Core over BN128 (py_ecc.optimized_bn128)
+ Policy Compiler + Epoch Revocation + AES-GCM Key Wrapping.
"""

from __future__ import annotations

import base64
import hashlib
import json
import os
import secrets
from dataclasses import dataclass
from typing import Any

from cryptography.hazmat.primitives.ciphers.aead import AESGCM
from py_ecc.optimized_bn128 import (
    FQ12,
    G1,
    G2,
    add,
    curve_order,
    multiply,
    normalize,
    pairing,
)

# ---------------------------------------------------------------------------
# Policy expression parser (AND / OR / parentheses)
# ---------------------------------------------------------------------------

@dataclass
class PolicyNode:
    kind: str  # "AND", "OR", "ATTR"
    value: str = ""
    children: list[PolicyNode] | None = None


def parse_policy(expr: str) -> PolicyNode:
    tokens = _tokenize(expr)
    node, pos = _parse_or(tokens, 0)
    if pos != len(tokens):
        raise ValueError(f"Unexpected token at {pos}: {tokens[pos:]}")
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
    return (left, pos) if len(children) == 1 else (PolicyNode("OR", children=children), pos)


def _parse_and(tokens: list[str], pos: int) -> tuple[PolicyNode, int]:
    left, pos = _parse_atom(tokens, pos)
    children = [left]
    while pos < len(tokens) and tokens[pos].upper() == "AND":
        right, pos = _parse_atom(tokens, pos + 1)
        children.append(right)
    return (left, pos) if len(children) == 1 else (PolicyNode("AND", children=children), pos)


def _parse_atom(tokens: list[str], pos: int) -> tuple[PolicyNode, int]:
    if pos >= len(tokens):
        raise ValueError("Unexpected end of policy")
    if tokens[pos] == "(":
        node, pos = _parse_or(tokens, pos + 1)
        if pos >= len(tokens) or tokens[pos] != ")":
            raise ValueError("Missing ')'")
        return node, pos + 1
    return PolicyNode("ATTR", value=tokens[pos]), pos + 1


# ---------------------------------------------------------------------------
# Policy compiler: document attributes + Allow roles -> CP-ABE policy string
# ---------------------------------------------------------------------------

def norm_attr(prefix: str, val: str) -> str:
    clean = val.strip().upper().replace(" ", "_")
    return f"{prefix}:{clean}"


def compile_policy(
    organization_id: str,
    document_type: str,
    classification: str,
    allowed_roles: list[str],
) -> str:
    org_attr = norm_attr("org", organization_id)
    type_attr = norm_attr("type", document_type)
    cls_attr = norm_attr("cls", classification)
    role_attrs = [norm_attr("role", r) for r in sorted(set(allowed_roles))]
    if not role_attrs:
        raise ValueError("At least one allowed role is required to compile policy")
    role_clause = role_attrs[0] if len(role_attrs) == 1 else "(" + " OR ".join(role_attrs) + ")"
    return f"{org_attr} AND {type_attr} AND {cls_attr} AND {role_clause}"


# ---------------------------------------------------------------------------
# Point serialization helpers (JSON-safe)
# ---------------------------------------------------------------------------

def _pt_to_json(pt: Any) -> list[Any]:
    n = normalize(pt)
    if len(n) == 2 and hasattr(n[0], "coeffs"):  # G2 (FQ2, FQ2)
        return [[int(c) for c in n[0].coeffs], [int(c) for c in n[1].coeffs]]
    return [int(n[0]), int(n[1])]


def _g1_from_json(arr: list[int]) -> Any:
    from py_ecc.optimized_bn128 import FQ
    return (FQ(arr[0]), FQ(arr[1]), FQ(1))


def _g2_from_json(arr: list[list[int]]) -> Any:
    from py_ecc.optimized_bn128 import FQ2
    return (FQ2(arr[0]), FQ2(arr[1]), FQ2([1, 0]))


def _hash_attr_g2(attr_with_epoch: str) -> Any:
    digest = hashlib.sha256(attr_with_epoch.encode("utf-8")).digest()
    scalar = (int.from_bytes(digest, "big") % (curve_order - 1)) + 1
    return multiply(G2, scalar)


def _gt_to_kek(gt_elem: FQ12) -> bytes:
    coeffs = ",".join(str(int(c)) for c in gt_elem.coeffs)
    return hashlib.sha256(coeffs.encode("utf-8")).digest()


def _eval_poly(coeffs: list[int], x: int) -> int:
    acc = 0
    for c in reversed(coeffs):
        acc = (acc * x + c) % curve_order
    return acc


def _lagrange_coeff(indices: list[int], target_idx: int) -> int:
    num = 1
    den = 1
    for j in indices:
        if j != target_idx:
            num = (num * (-j % curve_order)) % curve_order
            den = (den * ((target_idx - j) % curve_order)) % curve_order
    return (num * pow(den, curve_order - 2, curve_order)) % curve_order


# ---------------------------------------------------------------------------
# BSW07 Authority + Key Wrapping + Epoch Revocation
# ---------------------------------------------------------------------------

class BSW07Authority:
    def __init__(self, wrap_secret: bytes | None = None) -> None:
        self.wrap_secret = wrap_secret or os.environ.get(
            "ABE_KEY_WRAP_SECRET", ""
        ).encode("utf-8") or secrets.token_bytes(32)
        if len(self.wrap_secret) < 32:
            self.wrap_secret = hashlib.sha256(self.wrap_secret).digest()
        else:
            self.wrap_secret = self.wrap_secret[:32]

        self.alpha: int = 0
        self.beta: int = 0
        self.pk: dict[str, Any] = {}
        self.epochs: dict[str, int] = {}
        self.setup()

    def setup(self) -> dict[str, Any]:
        self.alpha = secrets.randbelow(curve_order - 1) + 1
        self.beta = secrets.randbelow(curve_order - 1) + 1
        h = multiply(G1, self.beta)
        e_gg_alpha = pairing(G2, G1) ** self.alpha
        self.pk = {
            "h": _pt_to_json(h),
            "e_gg_alpha": [int(c) for c in e_gg_alpha.coeffs],
        }
        return self.pk

    def epoch_of(self, attr: str) -> int:
        return self.epochs.get(attr, 1)

    def bump_epoch(self, attr: str) -> int:
        new_ep = self.epoch_of(attr) + 1
        self.epochs[attr] = new_ep
        return new_ep

    def _tag_attr(self, attr: str, epoch: int | None = None) -> str:
        ep = self.epoch_of(attr) if epoch is None else epoch
        return f"{attr}@e{ep}"

    def keygen(self, user_id: str, attributes: list[str]) -> dict[str, Any]:
        """Generate a BSW07 secret key and return it AES-GCM wrapped."""
        r = secrets.randbelow(curve_order - 1) + 1
        inv_beta = pow(self.beta, curve_order - 2, curve_order)
        d_exp = ((self.alpha + r) * inv_beta) % curve_order
        d_pt = multiply(G2, d_exp)

        attr_keys: dict[str, dict[str, Any]] = {}
        attr_epochs: dict[str, int] = {}
        for attr in attributes:
            ep = self.epoch_of(attr)
            tagged = self._tag_attr(attr, ep)
            r_j = secrets.randbelow(curve_order - 1) + 1
            d_j = add(multiply(G2, r), multiply(_hash_attr_g2(tagged), r_j))
            d_prime_j = multiply(G1, r_j)
            attr_keys[tagged] = {
                "D_j": _pt_to_json(d_j),
                "D_prime_j": _pt_to_json(d_prime_j),
            }
            attr_epochs[attr] = ep

        raw_sk = {
            "user_id": user_id,
            "D": _pt_to_json(d_pt),
            "attr_epochs": attr_epochs,
            "attr_keys": attr_keys,
        }
        return self.wrap_user_key(raw_sk)

    def wrap_user_key(self, raw_sk: dict[str, Any]) -> dict[str, Any]:
        nonce = secrets.token_bytes(12)
        aes = AESGCM(self.wrap_secret)
        pt = json.dumps(raw_sk).encode("utf-8")
        ct = aes.encrypt(nonce, pt, raw_sk["user_id"].encode("utf-8"))
        return {
            "user_id": raw_sk["user_id"],
            "attr_epochs": raw_sk["attr_epochs"],
            "nonce": base64.b64encode(nonce).decode("ascii"),
            "wrapped_sk": base64.b64encode(ct).decode("ascii"),
        }

    def unwrap_user_key(self, wrapped: dict[str, Any]) -> dict[str, Any]:
        aes = AESGCM(self.wrap_secret)
        nonce = base64.b64decode(wrapped["nonce"])
        ct = base64.b64decode(wrapped["wrapped_sk"])
        pt = aes.decrypt(nonce, ct, wrapped["user_id"].encode("utf-8"))
        return json.loads(pt.decode("utf-8"))

    def encrypt_dek(self, dek: bytes, policy_expr: str) -> dict[str, Any]:
        tree = parse_policy(policy_expr)
        s = secrets.randbelow(curve_order - 1) + 1
        h = _g1_from_json(self.pk["h"])
        e_gg_alpha = FQ12(self.pk["e_gg_alpha"])

        c_pt = multiply(h, s)
        session_gt = e_gg_alpha ** s
        kek = _gt_to_kek(session_gt)

        nonce = secrets.token_bytes(12)
        wrapped_dek = AESGCM(kek).encrypt(nonce, dek, policy_expr.encode("utf-8"))

        sealed_tree, used_epochs = self._seal_node(tree, s)
        return {
            "scheme": "BSW07-BN128",
            "policy": policy_expr,
            "epochs": used_epochs,
            "C": _pt_to_json(c_pt),
            "dek_nonce": base64.b64encode(nonce).decode("ascii"),
            "wrapped_dek": base64.b64encode(wrapped_dek).decode("ascii"),
            "tree": sealed_tree,
        }

    def _seal_node(self, node: PolicyNode, secret: int) -> tuple[dict[str, Any], dict[str, int]]:
        if node.kind == "ATTR":
            ep = self.epoch_of(node.value)
            tagged = self._tag_attr(node.value, ep)
            c_y = multiply(G1, secret)
            c_prime_y = multiply(_hash_attr_g2(tagged), secret)
            return (
                {
                    "kind": "ATTR",
                    "attr": node.value,
                    "tagged": tagged,
                    "C_y": _pt_to_json(c_y),
                    "C_prime_y": _pt_to_json(c_prime_y),
                },
                {node.value: ep},
            )

        children = node.children or []
        threshold = len(children) if node.kind == "AND" else 1
        coeffs = [secret] + [secrets.randbelow(curve_order) for _ in range(threshold - 1)]
        sealed_children = []
        epochs_acc: dict[str, int] = {}
        for idx, child in enumerate(children, start=1):
            s_child = _eval_poly(coeffs, idx)
            c_dict, c_eps = self._seal_node(child, s_child)
            epochs_acc.update(c_eps)
            sealed_children.append({"index": idx, "node": c_dict})
        return {"kind": node.kind, "threshold": threshold, "children": sealed_children}, epochs_acc

    def decrypt_dek(self, envelope: dict[str, Any], wrapped_key: dict[str, Any]) -> bytes:
        sk = self.unwrap_user_key(wrapped_key)
        return decrypt_dek_with_raw_sk(envelope, sk)


def decrypt_dek_with_raw_sk(envelope: dict[str, Any], sk: dict[str, Any]) -> bytes:
    """BSW07 decryption using an unwrapped user secret key."""
    attr_keys: dict[str, dict[str, Any]] = sk["attr_keys"]
    a_gt = _decrypt_node(envelope["tree"], attr_keys)
    if a_gt is None:
        raise PermissionError("User attributes do not satisfy policy (or epoch revoked)")

    c_pt = _g1_from_json(envelope["C"])
    d_pt = _g2_from_json(sk["D"])
    e_cd = pairing(d_pt, c_pt)
    session_gt = e_cd * a_gt.inv()
    kek = _gt_to_kek(session_gt)

    nonce = base64.b64decode(envelope["dek_nonce"])
    wrapped_dek = base64.b64decode(envelope["wrapped_dek"])
    try:
        return AESGCM(kek).decrypt(nonce, wrapped_dek, envelope["policy"].encode("utf-8"))
    except Exception as exc:
        raise PermissionError("Decryption failed (collusion or invalid key)") from exc


def _decrypt_node(node: dict[str, Any], attr_keys: dict[str, dict[str, Any]]) -> FQ12 | None:
    if node["kind"] == "ATTR":
        k_entry = attr_keys.get(node["tagged"])
        if not k_entry:
            return None
        c_y = _g1_from_json(node["C_y"])
        c_prime_y = _g2_from_json(node["C_prime_y"])
        d_j = _g2_from_json(k_entry["D_j"])
        d_prime_j = _g1_from_json(k_entry["D_prime_j"])
        return pairing(d_j, c_y) * pairing(c_prime_y, d_prime_j).inv()

    threshold: int = node["threshold"]
    satisfied: list[tuple[int, FQ12]] = []
    for child in node["children"]:
        val = _decrypt_node(child["node"], attr_keys)
        if val is not None:
            satisfied.append((child["index"], val))
            if len(satisfied) == threshold:
                break

    if len(satisfied) < threshold:
        return None

    indices = [idx for idx, _ in satisfied]
    acc = FQ12.one()
    for idx, f_z in satisfied:
        lam = _lagrange_coeff(indices, idx)
        acc = acc * (f_z ** lam)
    return acc

