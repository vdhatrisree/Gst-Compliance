# Phase 14: Scale, Latency & Attack Evaluation

## 1. Synthetic Dataset
- **Path**: `D:\Downloads\gst_synthetic_100k.csv` (stored on `D:`)
- **Rows**: `100,000` documents (6.68 MB, generated in 0.186s)

## 2. Indexed vs Unindexed RLS Lookup
- Warm-up: `5` runs | Measured: `30` runs
- **Unindexed full scan**: avg `8.619 ms` (p95 `10.484 ms`)
- **Composite B-tree index**: avg `0.054 ms` (p95 `0.212 ms`)

![Index vs No Index](plots/index_vs_no_index.png)

## 3. Four-Configuration Comparison
- Policy checks: `50` warm-up, `200` measured runs
- CP-ABE checks: `2` warm-up, `5` measured runs

| Configuration | Avg Latency (ms) | p95 Latency (ms) |
| :--- | :---: | :---: |
| RBAC only | 0.00021 | 0.0003 |
| RBAC + ABAC | 0.00041 | 0.0005 |
| RBAC + ABAC + Context | 0.07048 | 0.0062 |
| RBAC + ABAC + Context + CP-ABE | 3853.99 | 4224.05 |

![Model Comparison](plots/model_comparison.png)

## 4. CP-ABE Scaling vs Attribute Count

| Attributes | Encrypt Avg (ms) | Decrypt Avg (ms) |
| :---: | :---: | :---: |
| 2 | 235.32 | 2018.93 |
| 4 | 412.36 | 3619.54 |
| 6 | 629.45 | 5438.95 |
| 8 | 825.97 | 7191.37 |
| 10 | 884.66 | 7547.05 |

![ABE Scaling](plots/abe_scaling.png)

## 5. Attack Suite Results (6/6 Blocked / Detected)

| Attack | Blocked / Caught | Mechanism |
| :--- | :---: | :--- |
| `cross_tenant_read` | **True** | DENY_TENANT_ISOLATION (app_decide hard tenant check) |
| `privilege_escalation_role_edit` | **True** | Blocked by users_update RLS policy (Admin-only) |
| `rpc_sql_injection` | **True** | Parameterized PL/pgSQL treats payload as literal string; returns DENY_NO_MATCH |
| `audit_log_tampering` | **True** | SHA-256 hash-chain mismatch detected (is_valid = false) |
| `expired_signed_url_reuse` | **True** | HTTP 403 Invalid/Expired JWT signature on signed URL |
| `cpabe_two_user_collusion` | **True** | BSW07 per-user random blinding scalar r prevents cross-user pairing cancellation |
