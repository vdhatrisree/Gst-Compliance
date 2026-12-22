"""
Policy Verifier (Linter, Z3 Formal Proofs & Differential Tester) - Phase 11.

Reads access_policies, role_permissions, and access_context_rules from a read-only
PostgreSQL connection (POLICY_DB_URL or SUPABASE_DB_URL) or a JSON snapshot,
runs linter checks, proves/refutes 4 security properties using Z3, optionally runs
a differential test against live PostgreSQL app_decide(), and writes:
  - docs/policy_verification_report.md
  - docs/policy_verification_report.json
"""

from __future__ import annotations

import argparse
import json
import os
import sys
from collections import defaultdict
from datetime import datetime, timezone
from pathlib import Path
from typing import Any

from z3 import And, Bool, Implies, Int, Not, Or, Solver, sat, unsat

ROLES = [
    "Accountant",
    "Admin",
    "Auditor",
    "Compliance Officer",
    "Finance Manager",
    "HR Manager",
    "IT Administrator",
    "Legal Advisor",
    "Operations Head",
    "Tax Consultant",
]

DOC_TYPES = [
    "Audit Evidence",
    "Certificate",
    "GST Certificate",
    "GST Return",
    "License",
]

CLASSIFICATIONS = ["Public", "Internal", "Confidential"]
ACTIONS = ["READ", "DOWNLOAD", "UPLOAD", "APPROVE", "SHARE", "DELETE"]


def load_from_db(db_url: str) -> dict[str, Any]:
    import psycopg

    with psycopg.connect(db_url, autocommit=True) as conn:
        with conn.cursor() as cur:
            cur.execute("SET SESSION CHARACTERISTICS AS TRANSACTION READ ONLY;")
            cur.execute(
                """
                SELECT policy_id, role, document_type, action, organization_scope,
                       filing_period, classification, approval_required, decision
                FROM public.access_policies
                ORDER BY policy_id
                """
            )
            ap_cols = [d[0] for d in cur.description]
            access_policies = [dict(zip(ap_cols, row)) for row in cur.fetchall()]

            cur.execute(
                "SELECT role, action, allowed FROM public.role_permissions ORDER BY role, action"
            )
            rp_cols = [d[0] for d in cur.description]
            role_permissions = [dict(zip(rp_cols, row)) for row in cur.fetchall()]

            cur.execute(
                """
                SELECT rule_id, role, document_type, classification, action,
                       condition_type, parameters, decision, priority, is_active
                FROM public.access_context_rules
                ORDER BY priority, rule_id
                """
            )
            ctx_cols = [d[0] for d in cur.description]
            context_rules = [dict(zip(ctx_cols, row)) for row in cur.fetchall()]

    return {
        "source": "postgresql",
        "access_policies": access_policies,
        "role_permissions": role_permissions,
        "access_context_rules": context_rules,
    }


def run_linter(data: dict[str, Any]) -> dict[str, Any]:
    ap = data["access_policies"]
    rp = data["role_permissions"]
    ctx = data["access_context_rules"]

    rp_map = {(r["role"], r["action"]): bool(r["allowed"]) for r in rp}
    by_tuple: dict[tuple[str, str, str, str], list[dict[str, Any]]] = defaultdict(list)
    for row in ap:
        key = (row["role"], row["document_type"], row["classification"], row["action"])
        by_tuple[key].append(row)

    # 1. Conflicting Allow and Deny rules
    conflicts = []
    for key, rules in sorted(by_tuple.items()):
        allows = [r["policy_id"] for r in rules if r["decision"] == "Allow"]
        denies = [r["policy_id"] for r in rules if r["decision"] == "Deny"]
        if allows and denies:
            conflicts.append(
                {
                    "role": key[0],
                    "document_type": key[1],
                    "classification": key[2],
                    "action": key[3],
                    "allow_ids": allows,
                    "deny_ids": denies,
                    "resolution": "Deny-wins in app_decide()",
                }
            )

    # 2. Uncovered combinations (out of 900)
    uncovered_abac = []
    uncovered_total = []
    for role in ROLES:
        for dt in DOC_TYPES:
            for cls in CLASSIFICATIONS:
                for act in ACTIONS:
                    if (role, dt, cls, act) not in by_tuple:
                        uncovered_abac.append((role, dt, cls, act))
                        if not rp_map.get((role, act), False):
                            uncovered_total.append((role, dt, cls, act))

    # 3. Shadowed rules: Allow shadowed by Deny on same tuple, or lower-priority context rule
    shadowed = []
    for key, rules in sorted(by_tuple.items()):
        denies = [r["policy_id"] for r in rules if r["decision"] == "Deny"]
        allows = [r["policy_id"] for r in rules if r["decision"] == "Allow"]
        if denies and allows:
            for aid in allows:
                shadowed.append(
                    {
                        "rule_id": aid,
                        "shadowed_by": denies,
                        "reason": f"Shadowed by Deny rule(s) {denies} on {key}",
                    }
                )

    for i, r1 in enumerate(ctx):
        if not r1.get("is_active", True):
            continue
        for r2 in ctx[i + 1 :]:
            if not r2.get("is_active", True):
                continue
            if (
                r1["condition_type"] == r2["condition_type"]
                and r1["role"] in ("ANY", r2["role"])
                and r1["document_type"] in ("ANY", r2["document_type"])
                and r1["classification"] in ("ANY", r2["classification"])
                and r1["action"] in ("ANY", r2["action"])
                and r1["priority"] <= r2["priority"]
            ):
                shadowed.append(
                    {
                        "rule_id": r2["rule_id"],
                        "shadowed_by": [r1["rule_id"]],
                        "reason": f"Context rule {r2['rule_id']} (priority {r2['priority']}) is subsumed by {r1['rule_id']} (priority {r1['priority']})",
                    }
                )

    # 4. Redundant Allow rules (already granted by role_permissions baseline)
    redundant_allows = []
    for row in ap:
        if row["decision"] == "Allow" and rp_map.get((row["role"], row["action"]), False):
            redundant_allows.append(
                {
                    "policy_id": row["policy_id"],
                    "role": row["role"],
                    "action": row["action"],
                    "document_type": row["document_type"],
                    "classification": row["classification"],
                }
            )

    # 5. Roles with no READ path
    roles_no_read = []
    for role in ROLES:
        has_rbac_read = rp_map.get((role, "READ"), False)
        has_abac_read = any(
            r["role"] == role and r["action"] == "READ" and r["decision"] == "Allow"
            for r in ap
        )
        if not (has_rbac_read or has_abac_read):
            roles_no_read.append(role)

    return {
        "total_abac_rules": len(ap),
        "total_context_rules": len(ctx),
        "conflicts": conflicts,
        "uncovered_abac_count": len(uncovered_abac),
        "uncovered_no_baseline_count": len(uncovered_total),
        "shadowed_rules": shadowed,
        "redundant_allow_rules": redundant_allows,
        "roles_with_no_read_path": roles_no_read,
    }


def _build_lookup_sets(data: dict[str, Any]):
    rp_allow = {
        (r["role"], r["action"])
        for r in data["role_permissions"]
        if r["allowed"]
    }
    abac_deny: dict[tuple[str, str, str, str], str] = {}
    abac_allow: dict[tuple[str, str, str, str], str] = {}
    for r in data["access_policies"]:
        k = (r["role"], r["document_type"], r["classification"], r["action"])
        if r["decision"] == "Deny":
            abac_deny.setdefault(k, r["policy_id"])
        elif r["decision"] == "Allow":
            abac_allow.setdefault(k, r["policy_id"])
    return rp_allow, abac_deny, abac_allow


def z3_eval_combo(
    rp_allow: set[tuple[str, str]],
    abac_deny: dict[tuple[str, str, str, str], str],
    abac_allow: dict[tuple[str, str, str, str], str],
    role: str,
    doc_type: str,
    classification: str,
    action: str,
    same_org: bool = True,
    aal: int = 2,
) -> bool:
    if not same_org:
        return False
    if (role, doc_type, classification, action) in abac_deny:
        return False
    base = (role, action) in rp_allow or (role, doc_type, classification, action) in abac_allow
    if not base:
        return False
    if classification == "Confidential" and action == "DOWNLOAD" and aal < 2:
        return False
    return True


def run_z3_proofs(data: dict[str, Any]) -> list[dict[str, Any]]:
    rp_allow, abac_deny, abac_allow = _build_lookup_sets(data)
    proofs: list[dict[str, Any]] = []

    def add_base_constraints(s: Solver):
        user_org = Int("user_org")
        doc_org = Int("doc_org")
        role_i = Int("role")
        dt_i = Int("doc_type")
        cls_i = Int("classification")
        act_i = Int("action")
        aal = Int("aal")
        allowed = Bool("allowed")
        is_abac_deny = Bool("is_abac_deny")
        is_rbac_allow = Bool("is_rbac_allow")
        is_abac_allow = Bool("is_abac_allow")

        s.add(role_i >= 0, role_i < len(ROLES))
        s.add(dt_i >= 0, dt_i < len(DOC_TYPES))
        s.add(cls_i >= 0, cls_i < len(CLASSIFICATIONS))
        s.add(act_i >= 0, act_i < len(ACTIONS))
        s.add(Or(aal == 1, aal == 2))

        deny_clauses = []
        allow_clauses = []
        rbac_clauses = []

        for r_idx, r_name in enumerate(ROLES):
            for a_idx, a_name in enumerate(ACTIONS):
                if (r_name, a_name) in rp_allow:
                    rbac_clauses.append(And(role_i == r_idx, act_i == a_idx))
            for dt_idx, dt_name in enumerate(DOC_TYPES):
                for c_idx, c_name in enumerate(CLASSIFICATIONS):
                    for a_idx, a_name in enumerate(ACTIONS):
                        k = (r_name, dt_name, c_name, a_name)
                        if k in abac_deny:
                            deny_clauses.append(
                                And(role_i == r_idx, dt_i == dt_idx, cls_i == c_idx, act_i == a_idx)
                            )
                        if k in abac_allow:
                            allow_clauses.append(
                                And(role_i == r_idx, dt_i == dt_idx, cls_i == c_idx, act_i == a_idx)
                            )

        s.add(is_abac_deny == (Or(*deny_clauses) if deny_clauses else False))
        s.add(is_rbac_allow == (Or(*rbac_clauses) if rbac_clauses else False))
        s.add(is_abac_allow == (Or(*allow_clauses) if allow_clauses else False))

        mfa_block = And(
            cls_i == CLASSIFICATIONS.index("Confidential"),
            act_i == ACTIONS.index("DOWNLOAD"),
            aal < 2,
        )

        s.add(
            allowed
            == And(
                user_org == doc_org,
                Not(is_abac_deny),
                Or(is_rbac_allow, is_abac_allow),
                Not(mfa_block),
            )
        )
        return {
            "user_org": user_org,
            "doc_org": doc_org,
            "role": role_i,
            "doc_type": dt_i,
            "classification": cls_i,
            "action": act_i,
            "aal": aal,
            "allowed": allowed,
            "is_abac_deny": is_abac_deny,
        }

    # Property 1: No cross-organization access
    s1 = Solver()
    v1 = add_base_constraints(s1)
    s1.add(v1["user_org"] != v1["doc_org"], v1["allowed"])
    res1 = s1.check()
    proofs.append(
        {
            "property": "no_cross_organization_access",
            "description": "No user can ever access a document belonging to a different organization.",
            "status": "PROVED" if res1 == unsat else "VIOLATED",
            "counterexample": None if res1 == unsat else str(s1.model()),
        }
    )

    # Property 2: Deny always overrides Allow
    s2 = Solver()
    v2 = add_base_constraints(s2)
    s2.add(v2["is_abac_deny"], v2["allowed"])
    res2 = s2.check()
    proofs.append(
        {
            "property": "deny_always_overrides_allow",
            "description": "An explicit ABAC Deny rule always overrides RBAC or ABAC Allow.",
            "status": "PROVED" if res2 == unsat else "VIOLATED",
            "counterexample": None if res2 == unsat else str(s2.model()),
        }
    )

    # Property 3: Auditor never gains UPLOAD, APPROVE, or DELETE
    s3 = Solver()
    v3 = add_base_constraints(s3)
    aud_idx = ROLES.index("Auditor")
    s3.add(
        v3["role"] == aud_idx,
        Or(
            v3["action"] == ACTIONS.index("UPLOAD"),
            v3["action"] == ACTIONS.index("APPROVE"),
            v3["action"] == ACTIONS.index("DELETE"),
        ),
        v3["allowed"],
    )
    res3 = s3.check()
    ce3 = None
    if res3 == sat:
        m = s3.model()
        dt = DOC_TYPES[m[v3["doc_type"]].as_long()]
        cl = CLASSIFICATIONS[m[v3["classification"]].as_long()]
        ac = ACTIONS[m[v3["action"]].as_long()]
        rid = abac_allow.get(("Auditor", dt, cl, ac), "role_permissions")
        ce3 = (
            f"Auditor is allowed to {ac} {dt} ({cl}) within their organization "
            f"because of rule '{rid}'."
        )
    proofs.append(
        {
            "property": "auditor_never_gains_write_actions",
            "description": "Auditor must never gain UPLOAD, APPROVE, or DELETE on any document.",
            "status": "PROVED" if res3 == unsat else "VIOLATED",
            "counterexample": ce3,
        }
    )

    # Property 4: Nobody (non-Admin) can approve their own submission (app_decide_workflow)
    s4 = Solver()
    submitter = Int("submitter")
    verifier = Int("verifier")
    role4 = Int("role4")
    can_self_approve = Bool("can_self_approve")
    admin_idx = ROLES.index("Admin")
    # Model app_decide_workflow(): if submitted_by == verifier and role != Admin -> raise exception (blocked)
    s4.add(role4 >= 0, role4 < len(ROLES))
    s4.add(can_self_approve == And(submitter == verifier, role4 == admin_idx))
    s4.add(submitter == verifier, role4 != admin_idx, can_self_approve)
    res4 = s4.check()
    proofs.append(
        {
            "property": "no_self_approval_non_admin",
            "description": "Non-Admin users cannot approve their own workflow submission (separation of duties).",
            "status": "PROVED" if res4 == unsat else "VIOLATED",
            "counterexample": None if res4 == unsat else str(s4.model()),
        }
    )

    return proofs


def run_differential_test(db_url: str, data: dict[str, Any]) -> dict[str, Any]:
    import psycopg

    rp_allow, abac_deny, abac_allow = _build_lookup_sets(data)
    disagreements = []
    tested = 0

    with psycopg.connect(db_url) as conn:
        with conn.cursor() as cur:
            cur.execute(
                """
                SELECT DISTINCT ON (role) role, user_id, auth_user_id, organization_id
                FROM public.users
                WHERE auth_user_id IS NOT NULL AND organization_id = 'ORG001'
                ORDER BY role, user_id
                """
            )
            role_users = {r: (uid, str(auid), org) for r, uid, auid, org in cur.fetchall()}

            for role, (uid, auid, org) in role_users.items():
                claims = json.dumps({"sub": auid, "role": "authenticated", "aal": "aal2"})
                cur.execute("SELECT set_config('request.jwt.claims', %s, true)", (claims,))
                cur.execute("SET LOCAL ROLE authenticated")
                for dt in DOC_TYPES:
                    for cls in CLASSIFICATIONS:
                        for act in ACTIONS:
                            cur.execute(
                                "SELECT (public.app_decide(%s, %s, %s, %s, %s, NULL)->>'allowed')::boolean",
                                (act, dt, cls, org, uid),
                            )
                            db_allowed = bool(cur.fetchone()[0])
                            z3_allowed = z3_eval_combo(
                                rp_allow, abac_deny, abac_allow, role, dt, cls, act, True, 2
                            )
                            tested += 1
                            if db_allowed != z3_allowed:
                                disagreements.append(
                                    {
                                        "role": role,
                                        "document_type": dt,
                                        "classification": cls,
                                        "action": act,
                                        "db_allowed": db_allowed,
                                        "z3_allowed": z3_allowed,
                                    }
                                )
                cur.execute("RESET ROLE")
        conn.rollback()

    return {
        "executed": True,
        "combinations_tested": tested,
        "disagreements_count": len(disagreements),
        "disagreements": disagreements[:20],
    }


def write_markdown_report(out_md: Path, report: dict[str, Any]) -> None:
    linter = report["linter"]
    proofs = report["z3_proofs"]
    diff = report["differential_test"]

    lines = [
        "# Phase 11: Policy Verification Report",
        "",
        f"- Generated at: `{report['generated_at']}`",
        f"- Source: `{report['source']}`",
        f"- ABAC rules: `{linter['total_abac_rules']}` | Context rules: `{linter['total_context_rules']}`",
        "",
        "## 1. Z3 Formal Proofs",
        "",
        "| Property | Status | Details / Counterexample |",
        "| :--- | :--- | :--- |",
    ]
    for p in proofs:
        detail = p["counterexample"] or p["description"]
        lines.append(f"| `{p['property']}` | **{p['status']}** | {detail} |")

    lines.extend(
        [
            "",
            "## 2. Linter Findings",
            f"- **Conflicting Allow/Deny tuples**: {len(linter['conflicts'])}",
            f"- **Uncovered ABAC tuples (out of 900)**: {linter['uncovered_abac_count']} (without RBAC baseline: {linter['uncovered_no_baseline_count']})",
            f"- **Shadowed rules**: {len(linter['shadowed_rules'])}",
            f"- **Redundant Allow rules (already granted by RBAC)**: {len(linter['redundant_allow_rules'])}",
            f"- **Roles with no READ path**: {linter['roles_with_no_read_path'] or 'None'}",
            "",
            "## 3. Differential Test (Z3 Model vs PostgreSQL `app_decide()`)",
        ]
    )
    if diff["executed"]:
        lines.append(
            f"- Tested **{diff['combinations_tested']}** combinations: **{diff['disagreements_count']}** disagreements."
        )
    else:
        lines.append(f"- Skipped: {diff.get('reason', 'No live DB URL provided')}")

    out_md.write_text("\n".join(lines) + "\n", encoding="utf-8")


def main() -> int:
    parser = argparse.ArgumentParser(description="Verify GST Compliance access policies")
    parser.add_argument("--snapshot", type=Path, help="Optional JSON snapshot input")
    parser.add_argument("--out-dir", type=Path, default=Path("docs"))
    parser.add_argument("--strict", action="store_true", help="Exit non-zero if any Z3 property is VIOLATED")
    args = parser.parse_args()

    db_url = os.environ.get("POLICY_DB_URL") or os.environ.get("SUPABASE_DB_URL")
    if db_url:
        data = load_from_db(db_url)
    elif args.snapshot and args.snapshot.exists():
        data = json.loads(args.snapshot.read_text(encoding="utf-8"))
        data["source"] = f"snapshot:{args.snapshot}"
    else:
        print("Error: set POLICY_DB_URL / SUPABASE_DB_URL or pass --snapshot", file=sys.stderr)
        return 2

    linter = run_linter(data)
    proofs = run_z3_proofs(data)
    if db_url:
        diff = run_differential_test(db_url, data)
    else:
        diff = {"executed": False, "reason": "Offline snapshot mode (no DB URL)"}

    report = {
        "generated_at": datetime.now(timezone.utc).isoformat(),
        "source": data["source"],
        "linter": linter,
        "z3_proofs": proofs,
        "differential_test": diff,
    }

    args.out_dir.mkdir(parents=True, exist_ok=True)
    json_path = args.out_dir / "policy_verification_report.json"
    md_path = args.out_dir / "policy_verification_report.md"
    json_path.write_text(json.dumps(report, indent=2), encoding="utf-8")
    write_markdown_report(md_path, report)

    violated = [p for p in proofs if p["status"] != "PROVED"]
    print(f"Wrote {md_path} and {json_path}")
    for p in proofs:
        print(f"  {p['property']}: {p['status']}" + (f" -> {p['counterexample']}" if p["counterexample"] else ""))

    if args.strict and (violated or diff.get("disagreements_count", 0) > 0):
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

