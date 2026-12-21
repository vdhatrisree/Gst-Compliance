-- Run these in the Supabase SQL Editor BEFORE the migration.
-- Supabase shows only the last query's result, so run them one at a time
-- (select one query and click Run), or send me the outputs.

-- 1. Role values actually stored (policies compare against these strings)
select role, count(*) from public.users group by role order by role;

-- 2. Status-like columns (needed for CHECK constraints in migration 03)
select 'licenses.status' as col, status as value, count(*) from public.licenses group by status
union all
select 'documents.status', status, count(*) from public.documents group by status
union all
select 'renewals.renewal_status', renewal_status, count(*) from public.renewals group by renewal_status
union all
select 'renewals.approval_status', approval_status, count(*) from public.renewals group by approval_status
union all
select 'notifications.status', status, count(*) from public.notifications group by status
union all
select 'notifications.channel', channel, count(*) from public.notifications group by channel
union all
select 'gst_compliance.filing_status', filing_status, count(*) from public.gst_compliance group by filing_status
union all
select 'workflow_events.verification_status', verification_status, count(*) from public.workflow_events group by verification_status
order by 1, 2;

-- 3. licenses.grace_period text values (decides how to convert it to integer days)
select grace_period, count(*) from public.licenses group by grace_period order by 1;

-- 4. Row counts per table (sanity check before and after the migration)
select 'organizations' as t, count(*) from public.organizations
union all select 'users', count(*) from public.users
union all select 'documents', count(*) from public.documents
union all select 'licenses', count(*) from public.licenses
union all select 'renewals', count(*) from public.renewals
union all select 'notifications', count(*) from public.notifications
union all select 'audit_logs', count(*) from public.audit_logs
union all select 'workflow_events', count(*) from public.workflow_events
union all select 'gst_compliance', count(*) from public.gst_compliance
union all select 'access_policies', count(*) from public.access_policies;
