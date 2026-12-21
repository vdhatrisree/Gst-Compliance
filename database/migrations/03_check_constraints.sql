-- =====================================================================
-- Migration 03 - CHECK constraints and grace_period conversion
-- Values below come from your actual data (preflight queries 1 to 3).
-- One transaction: if any statement fails, nothing is applied.
-- If you later need a new status or role value, drop and recreate
-- the matching constraint.
-- =====================================================================

begin;

-- ---------------------------------------------------------------------
-- 1. licenses.grace_period: '7 days' / '15 days' / '30 days' -> integer days
--    (same type as renewals.grace_period)
-- ---------------------------------------------------------------------
alter table public.licenses
    alter column grace_period type integer
    using nullif(regexp_replace(grace_period, '[^0-9]', '', 'g'), '')::integer;

alter table public.licenses
    add constraint licenses_grace_period_check
    check (grace_period is null or grace_period >= 0);

-- ---------------------------------------------------------------------
-- 2. Allowed values
-- ---------------------------------------------------------------------
alter table public.users
    add constraint users_role_check
    check (role in (
        'Accountant', 'Admin', 'Auditor', 'Compliance Officer',
        'Finance Manager', 'HR Manager', 'IT Administrator',
        'Legal Advisor', 'Operations Head', 'Tax Consultant'
    ));

alter table public.documents
    add constraint documents_status_check
    check (status in ('Active', 'Expired', 'Filed', 'Pending Review'));

alter table public.licenses
    add constraint licenses_status_check
    check (status in ('Active', 'Expired', 'Renewal Due'));

alter table public.gst_compliance
    add constraint gst_compliance_filing_status_check
    check (filing_status in ('Filed', 'Late Filed', 'Pending'));

alter table public.notifications
    add constraint notifications_channel_check
    check (channel in ('Email', 'Email + In-app', 'In-app', 'SMS'));

alter table public.notifications
    add constraint notifications_status_check
    check (status in ('Delivered', 'Failed', 'Pending', 'Sent'));

alter table public.renewals
    add constraint renewals_approval_status_check
    check (approval_status in ('Approved', 'In Review', 'Pending', 'Rejected'));

alter table public.renewals
    add constraint renewals_renewal_status_check
    check (renewal_status in (
        'Completed', 'In Progress', 'Not Started', 'Overdue', 'Submitted'
    ));

alter table public.workflow_events
    add constraint workflow_events_verification_status_check
    check (verification_status in (
        'Approved', 'Pending Review', 'Rejected', 'Resubmission Requested'
    ));

-- ---------------------------------------------------------------------
-- 3. GSTIN format (15 characters). NOT VALID means existing rows are not
--    checked (your synthetic data may not follow the real format), but
--    every new or updated row must match.
-- ---------------------------------------------------------------------
alter table public.organizations
    add constraint organizations_gstin_format_check
    check (gstin ~ '^[0-9]{2}[A-Z]{5}[0-9]{4}[A-Z][1-9A-Z]Z[0-9A-Z]$') not valid;

alter table public.gst_compliance
    add constraint gst_compliance_gstin_format_check
    check (gstin ~ '^[0-9]{2}[A-Z]{5}[0-9]{4}[A-Z][1-9A-Z]Z[0-9A-Z]$') not valid;

commit;
