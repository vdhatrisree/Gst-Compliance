"""
Phase 13 - Re-key job & RLS-vs-ABE Consistency Report.

1. rekey_encrypted_documents(): recomputes CP-ABE policy_expr from current
   access_policies + role_permissions and re-wraps DEKs under current epochs.
2. build_consistency_report(): compares RLS READ visibility against CP-ABE
   policy satisfaction for every (user, document) pair and flags any mismatch.
"""

from __future__ import annotations

import json
import os
import sys
from pathlib import Path
from typing import Any

from cpabe_bsw07 import BSW07Authority, PolicyNode, compile_policy, norm_attr, parse_policy


def eval_policy_attrs(node: PolicyNode, user_attrs: set[str]) -> bool:
    if node.kind == "ATTR":
        return node.value in user_attrs
    children = node.children or []
    if node.kind == "AND":
        return all(eval_policy_attrs(c, user_attrs) for c in children)
    return any(eval_policy_attrs(c, user_attrs) for c in children)


def rls_allows_read(
    user: dict[str, Any],
    doc: dict[str, Any],
    rp_allow: set[tuple[str, str]],
    abac_deny: set[tuple[str, str, str, str]],
    abac_allow: set[tuple[str, str, str, str]],
) -> bool:
    if user["organization_id"] != doc["organization_id"]:
        return False
    key = (user["role"], doc["document_type"], doc["classification"], "READ")
    if key in abac_deny:
        return False
    return (user["role"], "READ") in rp_allow or key in abac_allow


def allowed_roles_for_doc(
    doc: dict[str, Any],
    roles: list[str],
    rp_allow: set[tuple[str, str]],
    abac_deny: set[tuple[str, str, str, str]],
    abac_allow: set[tuple[str, str, str, str]],
) -> list[str]:
    allowed = []
    for role in roles:
        key = (role, doc["document_type"], doc["classification"], "READ")
        if key in abac_deny:
            continue
        if (role, "READ") in rp_allow or key in abac_allow:
            allowed.append(role)
    return allowed


def build_consistency_report(
    users: list[dict[str, Any]],
    documents: list[dict[str, Any]],
    role_permissions: list[dict[str, Any]],
    access_policies: list[dict[str, Any]],
) -> dict[str, Any]:
    rp_allow = {
        (r["role"], r["action"]) for r in role_permissions if r["allowed"]
    }
    abac_deny = {
        (r["role"], r["document_type"], r["classification"], r["action"])
        for r in access_policies
        if r["decision"] == "Deny"
    }
    abac_allow = {
        (r["role"], r["document_type"], r["classification"], r["action"])
        for r in access_policies
        if r["decision"] == "Allow"
    }
    all_roles = sorted({u["role"] for u in users} | {r["role"] for r in role_permissions})

    mismatches: list[dict[str, Any]] = []
    checked = 0

    for doc in documents:
        policy_expr = doc.get("policy_expr")
        if not policy_expr:
            roles = allowed_roles_for_doc(doc, all_roles, rp_allow, abac_deny, abac_allow)
            policy_expr = compile_policy(
                doc["organization_id"], doc["document_type"], doc["classification"], roles
            )
        tree = parse_policy(policy_expr)

        for user in users:
            rls_ok = rls_allows_read(user, doc, rp_allow, abac_deny, abac_allow)
            user_attrs = {
                norm_attr("org", user["organization_id"]),
                norm_attr("role", user["role"]),
                norm_attr("type", doc["document_type"]),
                norm_attr("cls", doc["classification"]),
            }
            abe_ok = eval_policy_attrs(tree, user_attrs)
            checked += 1
            if rls_ok != abe_ok:
                mismatches.append(
                    {
                        "user_id": user["user_id"],
                        "role": user["role"],
                        "user_org": user["organization_id"],
                        "document_id": doc["document_id"],
                        "doc_org": doc["organization_id"],
                        "rls_allows_read": rls_ok,
                        "abe_can_decrypt": abe_ok,
                    }
                )

    return {
        "pairs_checked": checked,
        "mismatches_count": len(mismatches),
        "mismatches": mismatches[:50],
    }


def rekey_encrypted_documents(
    authority: BSW07Authority,
    documents: list[dict[str, Any]],
    deks_by_doc: dict[str, bytes],
    role_permissions: list[dict[str, Any]],
    access_policies: list[dict[str, Any]],
) -> list[dict[str, Any]]:
    rp_allow = {(r["role"], r["action"]) for r in role_permissions if r["allowed"]}
    abac_deny = {
        (r["role"], r["document_type"], r["classification"], r["action"])
        for r in access_policies
        if r["decision"] == "Deny"
    }
    abac_allow = {
        (r["role"], r["document_type"], r["classification"], r["action"])
        for r in access_policies
        if r["decision"] == "Allow"
    }
    all_roles = sorted({r["role"] for r in role_permissions})

    updated = []
    for doc in documents:
        doc_id = doc["document_id"]
        if doc_id not in deks_by_doc:
            continue
        roles = allowed_roles_for_doc(doc, all_roles, rp_allow, abac_deny, abac_allow)
        new_policy = compile_policy(
            doc["organization_id"], doc["document_type"], doc["classification"], roles
        )
        new_wrapped = authority.encrypt_dek(deks_by_doc[doc_id], new_policy)
        new_epoch = max(new_wrapped.get("epochs", {}).values(), default=1)
        updated.append(
            {
                "document_id": doc_id,
                "policy_expr": new_policy,
                "wrapped_dek": new_wrapped,
                "key_epoch": new_epoch,
            }
        )
    return updated


def run_live_consistency_report(db_url: str, out_path: Path) -> dict[str, Any]:
    import psycopg

    with psycopg.connect(db_url, autocommit=True) as conn:
        with conn.cursor() as cur:
            cur.execute("SELECT user_id, organization_id, role FROM public.users")
            users = [
                {"user_id": r[0], "organization_id": r[1], "role": r[2]}
                for r in cur.fetchall()
            ]
            cur.execute(
                "SELECT document_id, organization_id, document_type, classification, policy_expr FROM public.documents"
            )
            docs = [
                {
                    "document_id": r[0],
                    "organization_id": r[1],
                    "document_type": r[2],
                    "classification": r[3],
                    "policy_expr": r[4],
                }
                for r in cur.fetchall()
            ]
            cur.execute("SELECT role, action, allowed FROM public.role_permissions")
            rp = [{"role": r[0], "action": r[1], "allowed": r[2]} for r in cur.fetchall()]
            cur.execute(
                "SELECT role, document_type, classification, action, decision FROM public.access_policies"
            )
            ap = [
                {
                    "role": r[0],
                    "document_type": r[1],
                    "classification": r[2],
                    "action": r[3],
                    "decision": r[4],
                }
                for r in cur.fetchall()
            ]

    report = build_consistency_report(users, docs, rp, ap)
    out_path.write_text(json.dumps(report, indent=2), encoding="utf-8")
    return report


if __name__ == "__main__":
    db_url = os.environ.get("SUPABASE_DB_URL")
    if not db_url:
        print("SUPABASE_DB_URL not set; run unit tests via pytest.", file=sys.stderr)
        raise SystemExit(0)
    out = Path(__file__).resolve().parents[2] / "docs" / "rls_abe_consistency_report.json"
    rep = run_live_consistency_report(db_url, out)
    print(json.dumps(rep, indent=2))

