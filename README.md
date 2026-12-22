# GST Compliance Management System

Multi-tenant GST & compliance management platform with **Context-Aware ABAC (SMT-verified via Z3)**, **Hybrid CP-ABE (BSW07-style)** encrypted document storage, **TOTP MFA**, and a **SHA-256 hash-chained audit trail**.

## Architecture & Repository Structure
- `frontend/` — React + TypeScript + Vite app (Supabase Auth + TOTP MFA, role-filtered dashboard, encrypted PDF upload/download, Admin/Auditor access explanation panel)
- `backend/functions/` — Supabase Edge Functions (`compliance-check`, `send-notifications`)
- `services/abe-service/` — Local FastAPI Attribute Authority implementing BSW07 pairing-based CP-ABE (`py_ecc.optimized_bn128`) + AES-256-GCM
- `tools/policy_verifier/` — Z3 SMT policy prover, linter, and differential tester against PostgreSQL `app_decide()`
- `database/` — Numbered SQL migrations, RLS policies, functions, triggers, `pg_cron` jobs, seed/cleanup scripts, and verification tests (`00`–`11`)
- `research/` — Phase 8 & Phase 14 scale/latency benchmarks, 100k-row generator, and 6-scenario attack suite
- `docs/` — [threat_model.md](docs/threat_model.md), [decisions_log.md](docs/decisions_log.md), [research_evaluation.md](docs/research_evaluation.md), [phase14_evaluation.md](docs/phase14_evaluation.md), [cpabe_trust_model.md](docs/cpabe_trust_model.md), [deployment_and_dpdp.md](docs/deployment_and_dpdp.md), [progress.md](docs/progress.md)

## Quick Start & Reproducing Everything (Windows / `D:` Drive)

### 1. Environment
Copy `.env.example` to `.env` and fill `VITE_SUPABASE_URL` and `VITE_SUPABASE_ANON_KEY` (keep `SUPABASE_SERVICE_ROLE_KEY` server-side only).

### 2. Frontend (`frontend/`)
```powershell
cd frontend
npm install
npm run build   # type-check + production bundle
npm run dev     # starts http://localhost:5173 (proxies /abe-api -> :8000)
```

### 3. CP-ABE Service & Tests (`services/abe-service/`)
```powershell
.\.venv\Scripts\python.exe -m pytest -v services/abe-service
# Optional local server for encrypted PDF upload/download in dev:
cd services/abe-service
..\..\.venv\Scripts\uvicorn.exe app:app --host 127.0.0.1 --port 8000
```

### 4. Z3 Policy Verifier (`tools/policy_verifier/`)
```powershell
# Offline snapshot check:
.\.venv\Scripts\python.exe tools/policy_verifier/verify_policies.py --snapshot tools/policy_verifier/sample_rules.json --strict
# Live PostgreSQL check + differential test:
$env:POLICY_DB_URL = "<read-only-postgres-url>"
.\.venv\Scripts\python.exe tools/policy_verifier/verify_policies.py --strict
```

### 5. Scale, Latency & Attack Evaluation (`research/phase14/`)
```powershell
.\.venv\Scripts\python.exe research/phase14/run_all.py
```
Outputs `D:\Downloads\gst_synthetic_100k.csv`, `docs/phase14_evaluation.md`, `docs/phase14_results.json`, and plots in `docs/plots/`.

### 6. Database Verification Tests
Run `database/tests/01_documents_rls_test.sql` through `11_phase13_encrypted_docs_test.sql` in the Supabase SQL Editor (all are wrapped in `begin; ... rollback;`). Before production cutover, run `database/seed/04_cleanup_test_data.sql`.
