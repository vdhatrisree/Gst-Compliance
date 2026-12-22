# Phase 9: Hardening, DPDP Act Compliance, Backups & Deployment

## 1. Environments (`dev`, `staging`, `production`)
Maintain three separate Supabase projects and GitHub Environments (`dev`, `staging`, `production`), each with its own secrets:
- **Frontend (`VITE_*` only — safe for browser)**:
  - `VITE_SUPABASE_URL`
  - `VITE_SUPABASE_ANON_KEY`
- **Backend / Edge Functions / CI (never in frontend)**:
  - `SUPABASE_SERVICE_ROLE_KEY`
  - `SUPABASE_DB_URL` (for GitHub Actions `sql-tests` job and `backup_to_d.ps1`)
  - `RESEND_API_KEY`, `NOTIFICATION_FROM_EMAIL`, `CRON_SECRET`

## 2. Monitoring & Error Logging
- [04_hardening_monitoring_and_dpdp.sql](file:///d:/Projects/gst-compliance/database/functions/04_hardening_monitoring_and_dpdp.sql) creates `public.error_logs` (RLS enabled; readable only by `Admin` and `IT Administrator` in their own organization) and `public.app_log_error()`.
- **Function Permission Review**: `PUBLIC` and `anon` execute privileges are revoked on all `SECURITY DEFINER` RPCs (`run_compliance_check`, `app_is_allowed`, `app_can_download_document`, `app_log_document_access`, `app_verify_audit_chain`, `app_decide_workflow`, `app_dpdp_anonymize_user`, `app_dpdp_purge_expired_notifications`).

## 3. Backup Routine (`D:\Backups\gst-compliance`)
Because the Supabase free plan has no scheduled automated backups:
- Git tracks all SQL definitions (`database/`).
- Run [backup_to_d.ps1](file:///d:/Projects/gst-compliance/scripts/backup_to_d.ps1) (e.g., via Windows Task Scheduler daily) to archive `database/`, `docs/`, and (when `pg_dump` + `SUPABASE_DB_URL` are set) a full `public_schema_dump.sql` to `D:\Backups\gst-compliance\`, pruning backups older than 30 days.

## 4. DPDP Act (Digital Personal Data Protection Act) Review
- **Personal Data Inventory**:
  - `public.users`: `name`, `email`, `department`, `auth_user_id`.
  - `public.audit_logs`: `user_id`, `network_device_data`.
- **Retention & Erasure Rules**:
  - **GST records, compliance documents & `audit_logs`**: retained for **8 years** (statutory tax/audit requirement; `audit_logs` uses `ON DELETE RESTRICT` on `documents`/`organizations` and `ON DELETE SET NULL` on `users`).
  - **Read `notifications`**: purged after **365 days** via `public.app_dpdp_purge_expired_notifications(365)` (`service_role` only).
  - **User erasure requests**: call `public.app_dpdp_anonymize_user(user_id)` (Admin-only within own org), which redacts `name`, `email`, `department`, marks `status = 'Inactive'`, and clears `auth_user_id` without breaking `documents`/`audit_logs` foreign keys.

## 5. Key Rotation Schedule
- **Supabase `anon` / `service_role` keys**: rotate quarterly or immediately on suspected exposure via Supabase Dashboard -> Settings -> API, then update `.env` / GitHub Environment secrets and redeploy Edge Functions.
- **Edge Function secrets (`CRON_SECRET`, `RESEND_API_KEY`)**: rotate every 90 days via `supabase secrets set`.
- **CP-ABE attribute keys**: rotate via `CPABEAuthority.rotate()` (increments `key_version` and re-issues attribute bundles).

## 6. Production Cutover Cleanup Checklist
Before opening the `production` environment to real users:
1. Run [04_cleanup_test_data.sql](file:///d:/Projects/gst-compliance/database/seed/04_cleanup_test_data.sql) to remove `ATEST%`, `NTEST%`, `WTEST%`, `RTEST%`, `GTEST%`, `LTEST%`, `DTEST%`, and `DEMO%` rows.
2. Delete the 12 test logins (`DEMO001`–`DEMO010`, `U041`, `U088`) in Supabase Dashboard -> Authentication -> Users.
3. Disable open public signups in Supabase Auth (use invite-only / Admin-provisioned onboarding).
4. Set `SUPABASE_DB_URL` in GitHub Repository Secrets to enable the live `sql-tests` job in [ci.yml](file:///d:/Projects/gst-compliance/.github/workflows/ci.yml).

