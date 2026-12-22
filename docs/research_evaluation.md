# Phase 8: Research Layer Evaluation & Findings

## 1. ABAC Engine Evaluation
- **Architecture**: Two-layer access control in `public.app_is_allowed()`:
  1. Hard tenant isolation (`p_organization_id = app_current_org_id()`).
  2. Explicit `Deny` rules in `access_policies` (always win).
  3. RBAC baseline (`role_permissions`, 10 roles × 6 actions = 60 cells) OR explicit `Allow` in `access_policies`.
- **Rule Coverage**: As documented in the dataset review, `access_policies` contains ~100 rules out of 900 possible `(role, document_type, classification, action)` combinations, with 4 roles having no `READ` rule in `access_policies` alone. Pairing `access_policies` with `role_permissions` prevents lockouts (e.g., for `Admin`) while preserving fine-grained ABAC restrictions.
- **Conflict Handling**: Conflicting rules (such as `Finance Manager` + `License` + `Confidential` + `READ` having both `Allow` and `Deny`) are resolved deterministically by **Deny-wins**.
- **SQL Evaluation Script**: [08_phase8_abac_evaluation.sql](file:///d:/Projects/gst-compliance/database/tests/08_phase8_abac_evaluation.sql) measures live rule coverage, conflict count, `'All Organizations'` rule count, and 1,000-call `app_is_allowed()` latency inside PostgreSQL.

## 2. CP-ABE Prototype (Key Generation, Storage, Rotation)
- **Implementation**: [cpabe_prototype.py](file:///d:/Projects/gst-compliance/research/cpabe_prototype.py)
- **Design**: Hybrid policy-tree encapsulation using Shamir threshold secret sharing over a 256-bit prime field (`GF(2^256 - 189)`) for monotone `(AND, OR)` attribute trees, paired with SHA-256 CTR encryption and HMAC-SHA256 integrity tags.
- **Lifecycle**:
  - `CPABEAuthority.keygen()`: derives versioned per-attribute keys (`v{key_version}:{attr}`).
  - `save_keystore()`: persists versioned user attribute key bundles.
  - `rotate()`: increments `key_version` and re-issues attribute keys; verified that `v2` keys are rejected on `v1` envelopes until re-keyed.
- **Verified Policy Enforcement**:
  - `DEMO001` (`ORG001`, `Admin`) and `DEMO002` (`ORG001`, `Compliance_Officer`) decrypted the `(org:ORG001 AND (role:Admin OR role:Compliance_Officer))` envelope.
  - `DEMO006` (`ORG001`, `HR_Manager`) and `U041` (`ORG088`, `Admin`) were cryptographically blocked.

## 3. Optional Blockchain Anchoring
- **Implementation**: [audit_anchor.py](file:///d:/Projects/gst-compliance/research/audit_anchor.py)
- Aggregates batches of `audit_logs` SHA-256 hashes into a binary Merkle tree (`build_merkle_root()`) and emits an immutable anchor receipt (`anchor_audit_batch()`) so external verification can detect any retroactive DB rewrite even by a privileged DB role.

## 4. Comparative Evaluation: RBAC vs RBAC+ABAC vs RBAC+ABAC+CP-ABE

Benchmark from [benchmark_models.py](file:///d:/Projects/gst-compliance/research/benchmark_models.py) (500 iterations, 8,704-byte payload, Python 3.13):

| Model | Avg Decision / Decrypt Latency | Tenant Isolation | Attribute & Period Granularity | Conflict Resolution | Protection Against Storage / DBA Compromise |
| :--- | :--- | :--- | :--- | :--- | :--- |
| **RBAC only** | `0.00009 ms` | Coarse (if org filter added) | None (role × action only) | N/A | No (plaintext in storage) |
| **RBAC + ABAC (RLS)** | `0.00016 ms` | Enforced at DB row level | High (doc type, classification, dept, filing period) | Deterministic Deny-wins | No (database/storage admin can still read files) |
| **RBAC + ABAC + CP-ABE** | `1.21506 ms` (decrypt) / `1.20294 ms` (encrypt) / `0.00757 ms` (keygen) | Enforced both in DB and cryptographically | High (embedded in ciphertext policy tree) | Policy tree + Deny-wins | **Yes** (storage files remain encrypted under attribute policy) |

## 5. Known Limitations
1. **`'All Organizations'` scope (18 rules)**: Treated as `'Own Organization'` in `app_is_allowed()` because honoring cross-tenant `All Organizations` would break tenant isolation in a multi-tenant SaaS deployment.
2. **Sparse `access_policies` dataset**: Requires the `role_permissions` baseline to avoid locking out valid roles.
3. **CP-ABE prototype**: Uses a Shamir threshold-tree + symmetric HMAC/CTR construction to model CP-ABE policy trees, key storage, and rotation without native PBC/GMP pairing C-extensions on Windows; a production pairing-based deployment (e.g., BSW07) would replace the leaf key derivation with bilinear pairings while keeping the same key-versioning and hybrid DEK architecture.
4. **Blockchain anchoring**: Implemented as a local append-only Merkle receipt prototype; production anchoring would submit `merkle_root` to an external L2/timestamping service.

