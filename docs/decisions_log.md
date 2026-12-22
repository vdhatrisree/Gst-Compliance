# Architecture & Security Decisions Log

| Phase | Decision | Rationale |
| :---: | :--- | :--- |
| **1** | `audit_logs` FKs changed to `ON DELETE RESTRICT` + `prev_hash` added | Prevent silent audit-trail deletion when a document or org is deleted; enable hash-chain tamper detection. |
| **2** | Two-layer RBAC (`role_permissions`) + ABAC (`access_policies`) with **Deny-wins** | `access_policies` alone covers ~100 of 900 combinations and has conflicting rules; baseline avoids lockouts while Deny-wins resolves conflicts deterministically. |
| **2** | Treat `'All Organizations'` scope (18 dataset rules) as `'Own Organization'` | Honoring cross-tenant `'All Organizations'` would violate multi-tenant isolation. |
| **5** | Single source of truth for `expiry_date` | `licenses.expiry_date` is authoritative for licenses (`trg_sync_license_expiry` syncs to `documents` and open `renewals`); `gst_compliance.due_date` is authoritative for GST returns. |
| **7** | Controlled `app_log_document_access()` / `app_log_decrypt_attempt()` RPCs | PostgreSQL RLS alone cannot insert audit rows on `SELECT`; RPCs log `READ`/`DOWNLOAD`/`DECRYPT` to the SHA-256 hash chain. |
| **10** | Context-aware `app_decide()` returning JSONB + `app_is_allowed()` wrapper | Adds `TIME_WINDOW`, `MFA_REQUIRED` (`aal2`), and `NETWORK_ZONE` (CIDR) with explainable reason codes without breaking existing RLS policies. |
| **11** | Remove `Auditor` `Allow` rules for `UPLOAD`/`APPROVE`/`DELETE` | Z3 formal verification flagged `Auditor` write-privilege violations; removing those rules restored least privilege (`READ` + `DOWNLOAD` only). |
| **12** | Pairing-based BSW07 CP-ABE via `py_ecc.optimized_bn128` + AES-256-GCM | `rabe` had no PyPI wheel and `cargo` was unavailable on Windows; `py_ecc` provides genuine bilinear pairing collusion resistance in `.venv` without WSL2 friction. |
| **13** | Store only AES-256-GCM ciphertext in Storage; keep DEKs CP-ABE-wrapped | Direct DB + Storage dumps reveal no readable PDFs; enforces attribute policies cryptographically on top of RLS. |
| **15** | Isolate `DEMO`/`TEST` rows until production cutover | Keeps all SQL/UI regression tests (`01`–`11`) runnable; `database/seed/04_cleanup_test_data.sql` removes them at production cutover. |

