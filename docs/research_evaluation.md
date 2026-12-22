# Research Evaluation & Findings

This document summarizes the security architecture and empirical evaluation of **Context-Aware ABAC with SMT-Verified Policies** and **Hybrid CP-ABE (BSW07-style)** for the GST Compliance Management System.

## 1. System Architecture

```mermaid
flowchart LR
    U["User Browser (React + Vite)"] -->|"JWT + aal2 TOTP"| Auth["Supabase Auth"]
    U -->|"Anon Key + RLS"| PG["PostgreSQL (app_decide + RLS)"]
    PG -->|"JSONB Explanation + Audit Chain"| Audit["audit_logs (SHA-256 Chain)"]
    PG -.->|"Merkle Root"| Anchor["Tamper-Evident Merkle Anchoring"]
    U -->|"Signed URL (Ciphertext)"| Store["Private Storage Bucket"]
    U -->|"/encrypt-pdf, /decrypt-pdf"| ABE["services/abe-service (BSW07 BN128)"]
    ABE -->|"Read attributes"| PG
    Z3["tools/policy_verifier (Z3 SMT)"] -->|"Formal Proofs + Diff Test"| PG
```

## 2. Context-Aware ABAC with SMT-Verified Policies
- **Decision Function (`public.app_decide()`)**: Evaluates tenant isolation → explicit ABAC `Deny` → RBAC baseline (`role_permissions`) or explicit ABAC `Allow` → context rules (`MFA_REQUIRED`, `TIME_WINDOW`, `NETWORK_ZONE`), returning a structured JSONB explanation (`allowed`, `reason_code`, `reason_text`, `matched_rule_id`, `layer`).
- **Z3 Formal Verification** ([verify_policies.py](file:///d:/Projects/gst-compliance/tools/policy_verifier/verify_policies.py)):
  - Proved 4 invariants: `no_cross_organization_access`, `deny_always_overrides_allow`, `auditor_never_gains_write_actions` (after resolving the `Auditor` write-rule finding via [06_phase11_auditor_policy_fix.sql](file:///d:/Projects/gst-compliance/database/migrations/06_phase11_auditor_policy_fix.sql)), and `no_self_approval_non_admin`.

## 3. Hybrid CP-ABE (BSW07-style) & Tamper-Evident Anchoring
- **Hybrid CP-ABE** ([cpabe_bsw07.py](file:///d:/Projects/gst-compliance/services/abe-service/cpabe_bsw07.py)):
  - PDFs are encrypted with AES-256-GCM (`256-bit` random DEK). The DEK is encapsulated under a compiled policy expression (e.g. `org:ORG001 AND type:LICENSE AND cls:CONFIDENTIAL AND (role:ADMIN OR role:COMPLIANCE_OFFICER)`) using BSW07 bilinear pairings over BN128 (`py_ecc.optimized_bn128`).
  - User secret keys are stored AES-GCM wrapped with per-attribute epochs (`attr@e<epoch>`); epoch bumps invalidate old keys for newly re-keyed documents.
- **Tamper-Evident Merkle Anchoring** ([audit_anchor.py](file:///d:/Projects/gst-compliance/research/audit_anchor.py)):
  - Batches of `audit_logs` SHA-256 hashes are aggregated into binary Merkle roots with append-only anchor receipts. *(Note: this provides tamper-evident anchoring locally; public-ledger immutability requires publishing the Merkle root to an external public chain or timestamping authority.)*

## 4. Empirical Scale, Latency & Attack Results
Full reproducible tables and plots are in [phase14_evaluation.md](file:///d:/Projects/gst-compliance/docs/phase14_evaluation.md) (generated from 100,000 synthetic documents on `D:\Downloads\gst_synthetic_100k.csv`):

| Configuration | Avg Latency (ms) | p95 Latency (ms) | Warm-up / Runs |
| :--- | :---: | :---: | :---: |
| **RBAC only** | `0.00021` | `0.0003` | 50 / 200 |
| **RBAC + ABAC** | `0.00041` | `0.0005` | 50 / 200 |
| **RBAC + ABAC + Context** | `0.07048` | `0.0062` | 50 / 200 |
| **RBAC + ABAC + Context + CP-ABE** | `3853.99` | `4224.05` | 2 / 5 |

- **100k-Row Index Effect**: Unindexed scan `8.619 ms` (p95 `10.484 ms`) vs Composite B-tree Index `0.054 ms` (p95 `0.212 ms`).
- **Attack Suite**: **6/6 attacks blocked or detected** (cross-tenant read, `users.role` privilege escalation, RPC SQL injection, audit log tampering, expired signed URL reuse, and 2-user CP-ABE collusion).

## 5. Limitations
1. **`'All Organizations'` scope (18 dataset rules)**: Overridden to `'Own Organization'` in `app_decide()` so multi-tenant isolation is never violated.
2. **Trust placed in the Attribute Authority**: `services/abe-service/` holds the BSW07 master secret ($\alpha, \beta$) and `ABE_KEY_WRAP_SECRET`. While a database/storage dump reveals nothing readable, compromise of the Attribute Authority itself would allow forging attribute keys.
3. **Synthetic Dataset**: The 100k-row scale benchmark and 12 demo logins use synthetic data (`SYN*`, `DEMO*`, `DTEST*`) rather than production taxpayer filings; real-world skew in document sizes and policy complexity may differ.
4. **Pure-Python BN128 Pairings**: `py_ecc` is ~50–100× slower than native Rust/C pairing libraries (`rabe`/`mcl`), making single-document BSW07 decryption ~3.6s for 4 attributes; production deployment should swap the pairing backend while keeping the same envelope/epoch format.
