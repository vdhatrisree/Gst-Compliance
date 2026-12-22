-- Migration 06 - Phase 11 Policy Verification fix
-- Resolves the Z3 Auditor invariant violation by removing any Auditor Allow rules
-- for UPLOAD, APPROVE, or DELETE in access_policies (Auditor stays READ + DOWNLOAD only).
begin;

delete from public.access_policies
where role = 'Auditor'
  and action in ('UPLOAD', 'APPROVE', 'DELETE')
  and decision = 'Allow';

commit;

