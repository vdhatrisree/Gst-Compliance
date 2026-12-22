# Phase 11: Policy Verification Report

- Generated at: `2026-12-22T05:51:20.918597+00:00`
- Source: `snapshot:d:\Projects\gst-compliance\tools\policy_verifier\sample_rules.json`
- ABAC rules: `2` | Context rules: `1`

## 1. Z3 Formal Proofs

| Property | Status | Details / Counterexample |
| :--- | :--- | :--- |
| `no_cross_organization_access` | **PROVED** | No user can ever access a document belonging to a different organization. |
| `deny_always_overrides_allow` | **PROVED** | An explicit ABAC Deny rule always overrides RBAC or ABAC Allow. |
| `auditor_never_gains_write_actions` | **PROVED** | Auditor must never gain UPLOAD, APPROVE, or DELETE on any document. |
| `no_self_approval_non_admin` | **PROVED** | Non-Admin users cannot approve their own workflow submission (separation of duties). |

## 2. Linter Findings
- **Conflicting Allow/Deny tuples**: 0
- **Uncovered ABAC tuples (out of 900)**: 898 (without RBAC baseline: 345)
- **Shadowed rules**: 0
- **Redundant Allow rules (already granted by RBAC)**: 0
- **Roles with no READ path**: None

## 3. Differential Test (Z3 Model vs PostgreSQL `app_decide()`)
- Skipped: Offline snapshot mode (no DB URL)
