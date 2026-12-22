-- Seed 04 - cleanup of TEST / DEMO rows before production cutover (Phase 9)
-- DO NOT RUN during Phase 3-8 while the 12 demo logins are used for testing.
-- Note: audit_logs has ON DELETE RESTRICT to documents and organizations, so ATEST%
-- rows must be deleted before DTEST% documents.
-- Also remove the corresponding DEMO/U041/U088 logins in Supabase Dashboard -> Authentication -> Users.

begin;

delete from public.audit_logs      where log_id like 'ATEST%';
delete from public.notifications   where notification_id like 'NTEST%';
delete from public.workflow_events where workflow_id like 'WTEST%';
delete from public.renewals        where renewal_id like 'RTEST%';
delete from public.gst_compliance  where gst_record_id like 'GTEST%';
delete from public.licenses        where license_id like 'LTEST%';
delete from public.documents       where document_id like 'DTEST%';
delete from public.users           where user_id like 'DEMO%';

commit;

