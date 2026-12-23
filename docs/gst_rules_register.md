# GST Rules Register (Phase 26)

Every rule in `public.gst_rules` is versioned by `effective_from` / `effective_to`, editable only by `Admin` (audited to `audit_logs`), and carries a verification status (`verified` or `draft`).

| Rule ID | Rule Key | Effective From | Effective To | Source Reference | Status |
| :--- | :--- | :---: | :---: | :--- | :---: |
| `RULE_GSTR1_M_V1` | `GSTR1_MONTHLY_DUE` | `2017-07-01` | — | CGST Rules Rule 59 / Notification 83/2020 | `verified` |
| `RULE_GSTR1_Q_V1` | `GSTR1_QRMP_DUE` | `2021-01-01` | — | QRMP Scheme Notification 84/2020-CT | `verified` |
| `RULE_GSTR3B_M_V1` | `GSTR3B_MONTHLY_DUE` | `2017-07-01` | — | CGST Rule 61(5) | `verified` |
| `RULE_GSTR3B_Q_V1` | `GSTR3B_QRMP_DUE` | `2021-01-01` | — | QRMP Scheme Notification 84/2020-CT (Category X) | `verified` |
| `RULE_LF_GSTR1_V1` | `LATE_FEE_GSTR1` | `2021-06-01` | — | CBIC Notification 19/2021-CT & 20/2021-CT | `verified` |
| `RULE_LF_GSTR3B_V1` | `LATE_FEE_GSTR3B` | `2021-06-01` | — | CBIC Notification 19/2021-CT (CGST Sec 47) | `verified` |
| `RULE_INT_PRE2026` | `GST_INTEREST_METHOD` | `2017-07-01` | `2025-12-31` | CGST Sec 50(1) Proviso (pre-2026) | `verified` |
| `RULE_INT_RULE88B_2026` | `GST_INTEREST_METHOD` | `2026-01-01` | — | CGST Rule 88B (effective Jan 2026) | `verified` |
| `RULE_ITC_TIMELIMIT_V1` | `ITC_TIME_LIMIT` | `2022-10-01` | — | CGST Sec 16(4) Finance Act 2022 (Nov 30) | `verified` |
| `RULE_EWB_VALIDITY_V1` | `EWAY_VALIDITY_RULES` | `2021-01-01` | — | CGST Rule 138(10) (200 km/day Normal, 20 km/day ODC) | `verified` |

## Limitations & Disclaimers
1. **Estimates Only**: Late-fee and Rule 88B interest figures shown on the dashboard and in notifications are automated estimates, not statutory tax assessments.
2. **Professional Review Required**: Rule values (including turnover-slab caps, state-specific E-Way Bill thresholds, and the configurable 24% excess ITC rate) must be reviewed by a qualified Chartered Accountant / GST practitioner before filing.
3. **Sandbox & Mock Data**: GSP integration uses Quicko Sandbox and offline `MockGspAdapter` fixtures — sandbox data is not live GSTN taxpayer data.

