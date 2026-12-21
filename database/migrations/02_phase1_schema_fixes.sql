-- =====================================================================
-- Migration 02 - Phase 1 schema fixes
-- Run in the Supabase SQL Editor. Everything is inside one transaction:
-- if any statement fails, nothing is applied.
-- Policy (RLS) changes are NOT in this file; they belong to Phase 2.
-- =====================================================================

begin;

-- ---------------------------------------------------------------------
-- 1. audit_logs: make the audit trail survive deletes
--    - user_id becomes nullable so ON DELETE SET NULL can actually work
--      (also allows system actions such as cron jobs with no user)
--    - deleting a document or organization is blocked while logs exist
-- ---------------------------------------------------------------------
alter table public.audit_logs alter column user_id drop not null;

alter table public.audit_logs drop constraint audit_logs_document_id_fkey;
alter table public.audit_logs
    add constraint audit_logs_document_id_fkey
    foreign key (document_id) references public.documents(document_id)
    on delete restrict;

alter table public.audit_logs drop constraint audit_logs_organization_id_fkey;
alter table public.audit_logs
    add constraint audit_logs_organization_id_fkey
    foreign key (organization_id) references public.organizations(organization_id)
    on delete restrict;

-- hash chain support: each row stores the hash of the previous row
alter table public.audit_logs add column if not exists prev_hash varchar;

-- ---------------------------------------------------------------------
-- 2. documents: link each row to its PDF in Supabase Storage
--    Nullable because existing synthetic rows have no uploaded file.
-- ---------------------------------------------------------------------
alter table public.documents
    add column if not exists storage_path text,
    add column if not exists file_hash    char(64),   -- SHA-256 hex
    add column if not exists file_size    bigint,
    add column if not exists mime_type    text;

-- ---------------------------------------------------------------------
-- 3. Timestamps: use timestamptz (existing values are read as UTC;
--    change 'UTC' below if your synthetic data was meant to be IST)
-- ---------------------------------------------------------------------
alter table public.audit_logs
    alter column "timestamp" type timestamptz
    using "timestamp" at time zone 'UTC';

alter table public.workflow_events
    alter column submitted_at type timestamptz using submitted_at at time zone 'UTC',
    alter column approved_at  type timestamptz using approved_at  at time zone 'UTC';

alter table public.notifications
    alter column generated_at type timestamptz
    using generated_at::timestamp at time zone 'UTC';

alter table public.notifications
    add column if not exists sent_at timestamptz,
    add column if not exists read_at timestamptz;

-- ---------------------------------------------------------------------
-- 4. created_at / updated_at on the main tables + auto-update trigger
-- ---------------------------------------------------------------------
create or replace function public.set_updated_at()
returns trigger
language plpgsql
set search_path = public
as $$
begin
    new.updated_at = now();
    return new;
end;
$$;

do $$
declare
    t text;
begin
    foreach t in array array[
        'organizations', 'users', 'documents',
        'licenses', 'renewals', 'gst_compliance'
    ]
    loop
        execute format(
            'alter table public.%I
                 add column if not exists created_at timestamptz not null default now(),
                 add column if not exists updated_at timestamptz not null default now()', t);
        execute format('drop trigger if exists trg_set_updated_at on public.%I', t);
        execute format(
            'create trigger trg_set_updated_at
                 before update on public.%I
                 for each row execute function public.set_updated_at()', t);
    end loop;
end
$$;

-- ---------------------------------------------------------------------
-- 5. Indexes on foreign-key / RLS columns (Postgres does not create
--    these automatically)
-- ---------------------------------------------------------------------
create index if not exists idx_users_org              on public.users(organization_id);
create index if not exists idx_documents_org          on public.documents(organization_id);
create index if not exists idx_documents_owner        on public.documents(owner_user_id);
create index if not exists idx_gst_org                on public.gst_compliance(organization_id);
create index if not exists idx_gst_document           on public.gst_compliance(document_id);
create index if not exists idx_licenses_org           on public.licenses(organization_id);
create index if not exists idx_licenses_document      on public.licenses(document_id);
create index if not exists idx_licenses_responsible   on public.licenses(responsible_user);
create index if not exists idx_renewals_org           on public.renewals(organization_id);
create index if not exists idx_renewals_document      on public.renewals(document_id);
create index if not exists idx_renewals_responsible   on public.renewals(responsible_user);
create index if not exists idx_notifications_renewal  on public.notifications(renewal_id);
create index if not exists idx_notifications_user     on public.notifications(recipient_user_id);
create index if not exists idx_audit_org              on public.audit_logs(organization_id);
create index if not exists idx_audit_document         on public.audit_logs(document_id);
create index if not exists idx_audit_user             on public.audit_logs(user_id);
create index if not exists idx_audit_timestamp        on public.audit_logs("timestamp");
create index if not exists idx_workflow_document      on public.workflow_events(document_id);
create index if not exists idx_workflow_submitted_by  on public.workflow_events(submitted_by);
create index if not exists idx_workflow_verified_by   on public.workflow_events(verified_by);

commit;

-- =====================================================================
-- OPTIONAL - run separately, ONLY after checking the result of
-- preflight query 3 (licenses.grace_period values).
-- Makes licenses.grace_period an integer number of days, matching
-- renewals.grace_period. If the text holds things like '3 months',
-- convert those by hand instead of using this.
--
-- alter table public.licenses
--     alter column grace_period type integer
--     using nullif(regexp_replace(grace_period, '[^0-9]', '', 'g'), '')::integer;
-- =====================================================================
