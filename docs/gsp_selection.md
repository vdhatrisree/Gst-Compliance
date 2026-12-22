# Phase 25: GSP Provider Spike & Selection

## 1. Candidate GSP Comparison

| Criteria | Quicko GST API | Masters India | ClearTax / IrisGST |
| :--- | :--- | :--- | :--- |
| **Sandbox Availability** | Self-serve developer sandbox with API key + secret | Requires ASP onboarding & sales approval | Enterprise onboarding required before sandbox |
| **Documentation** | Public REST API docs (Auth, GSTIN, GSTR-2B, EWB) | Good, gated behind partner portal | Enterprise portal docs |
| **Onboarding Delay** | Low (developer portal signup) | Medium (1–2 weeks ASP verification) | High (enterprise contract + KYC) |
| **Pricing Model** | Usage-based metering (pay per API call) | Tiered monthly/annual ASP plans | Annual enterprise license |
| **Token Management** | Taxpayer OTP/session token; supports portal revocation | GSP session token | Managed ASP session |

## 2. Decision
- **Selected Sandbox Adapter**: **Quicko Sandbox** behind a **provider-neutral adapter interface** (`verify_gstin`, `fetch_gstr2b`, `fetch_filing_status`, `eway_bill_status`).
- **Offline & CI Adapter**: **MockGspAdapter** replaying recorded JSON fixtures so all tests and demos run deterministically without network calls or production credentials.
- **Scope**: Read-only operations only (`verify_gstin`, `fetch_gstr2b`, `fetch_filing_status`, `eway_bill_status`). Return filing (`GSTR-1`/`GSTR-3B` upload/submit) is out of scope.
- **Portal Token Revocation**: Because taxpayers can view API token activity and revoke active tokens on the GST portal, any HTTP `401` / `TOKEN_REVOKED` response marks the connection `revoked` in `public.gsp_connections` and surfaces a clear re-authentication prompt without crashing or leaking secrets.

