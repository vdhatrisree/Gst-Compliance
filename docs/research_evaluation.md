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
    U -->|"/extract-gst, /rag/query, /assistant/chat"| AI["services/ai-service (FastAPI + Guardrails)"]
    AI -->|"Local CPU Inference + Embeddings"| Ollama["Ollama (qwen3:4b-instruct / nomic-embed-text)"]
    AI -->|"RLS Pre/Post-Filter (app_rag_search)"| PG
    PG -->|"Versioned Rules + Calculators"| Rules["gst_rules + Rule 88B / E-Way / 2B-3B"]
    Edge["Edge Function: gsp-proxy"] -->|"Read-Only Sandbox / Mock"| GSP["GSP Adapter (Quicko / Mock)"]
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
5. **Small Local AI Models & OCR**: Local CPU models (`qwen3:4b-instruct` at `9.32 tok/s`, `qwen2.5:3b` at `13.29 tok/s`) can still misread complex layouts, so GST extractions require human confirmation (`app_confirm_extraction()`); `Confidential` and CP-ABE documents are not persistently searchable in `ai_chunks`; and Tesseract OCR accuracy varies with scan DPI/skew.

## 6. Local AI Evaluation, Privacy & DPDP Alignment (Phases 16–20)
Full reproducible results are in [phase20_ai_evaluation.md](file:///d:/Projects/gst-compliance/docs/phase20_ai_evaluation.md) and [phase17_extraction_accuracy.md](file:///d:/Projects/gst-compliance/docs/phase17_extraction_accuracy.md):
- **Leakage Tests (4 scenarios)**: Unfiltered baseline leaked **`4/4`**; with access filtering (RLS + `app_decide` + Index Policy + `validate_assistant_output()`), leakage dropped to **`0/4`**.
- **Quality Tests**: **`100.0%`** retrieval hit rate and **`100.0%`** citation correctness across `55` known-answer questions (`0.626 ms` avg in-memory retrieval); **`100.0%`** field-level GST extraction accuracy across `105` synthetic PDFs (clean, messy, rotated).
- **CPU Performance & Memory**: Python evaluation process RSS **`45.16 MB`**; `nomic-embed-text` (`768`-dim) `1992.69 ms` cold; `qwen3:4b-instruct` `9.32 tok/s`; `qwen2.5:3b` `13.29 tok/s`.
- **Privacy & DPDP Act Alignment**: All LLM inference and embedding generation run locally via Ollama (no third-party cloud AI APIs receive taxpayer PDFs). `Confidential` and CP-ABE-encrypted documents are never persisted in `ai_chunks`. `app_log_ai_query()` records only the SHA-256 `question_hash`, `retrieved_doc_ids`, and `decision` in `audit_logs`—plaintext questions and answers are not logged.

## 7. GST Rules Engine, Calculators, Reconciliation & E-Way Bills (Phases 21–26)
- **GSTIN Checksum & Versioned Rules** ([10_phase21_gst_rules_and_state_codes.sql](file:///d:/Projects/gst-compliance/database/migrations/10_phase21_gst_rules_and_state_codes.sql), [gstin.ts](file:///d:/Projects/gst-compliance/frontend/src/lib/gstin.ts)): Base-36 checksum + state-code validation in both SQL and TypeScript (`9/9` SQL checks + TS vector suite passing).
- **Late Fee & Rule 88B Interest** ([17_phase22_late_fee_interest_test.sql](file:///d:/Projects/gst-compliance/database/tests/17_phase22_late_fee_interest_test.sql)): Matched all worked examples to the paisa (`1183.56` Rule 88B post-2026 vs `1479.45` pre-2026, `500.00` nil cap, `2000.00` slab cap, `986.30` excess ITC interest).
- **GSTR-2B vs GSTR-3B Reconciliation** ([test_reconciler.py](file:///d:/Projects/gst-compliance/services/reconciliation/test_reconciler.py)): **`100%` precision and `100%` recall** on planted mismatches across all 6 categories (`matched`, `amount_mismatch`, `in_2b_only`, `in_books_only`, `duplicate`, `wrong_period`), with IMS draft-change warnings and Sec 16(4) time-limit checks.
- **E-Way Bill Validity & GSP Sandbox** ([19_phase24_eway_bills_test.sql](file:///d:/Projects/gst-compliance/database/tests/19_phase24_eway_bills_test.sql), [test_gsp_integration.py](file:///d:/Projects/gst-compliance/services/reconciliation/test_gsp_integration.py)): `180/350/620 km` = `1/2/4 days`, `45 km` ODC = `3 days`, `3/3` GSP adapter & offline reconciliation tests passing. See [gst_rules_register.md](file:///d:/Projects/gst-compliance/docs/gst_rules_register.md) for the full rules register and limitations.
