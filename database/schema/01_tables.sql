-- =====================================================================
-- GST Compliance Management System - schema snapshot (before Phase 1 fixes)
--
-- REFERENCE ONLY. Reconstructed from information_schema / pg_constraint.
-- Do NOT run this on the live Supabase database - the tables already exist.
-- Notes:
--   * varchar lengths are only known for workflow_events (10/30/200);
--     other varchar columns are shown without a length.
--   * gstin is shown as char(15) (assumed GSTIN length).
--   * This file is for version control and for rebuilding a fresh
--     project. Re-export it after every schema change.
-- =====================================================================

create table public.organizations (
    organization_id    varchar primary key,
    organization_name  varchar not null unique,
    business_type      varchar not null,
    state              varchar not null,
    industry           varchar not null,
    gstin              char(15) not null unique,
    registered_date    date not null,
    status             varchar not null,
    constraint organizations_status_check
        check (status in ('Active', 'Inactive', 'Suspended'))
);

create table public.users (
    user_id          varchar primary key,
    name             varchar not null,
    organization_id  varchar not null
        references public.organizations(organization_id) on delete cascade,
    department       varchar not null,
    role             varchar not null,
    email            varchar not null unique,
    status           varchar not null,
    authority_level  smallint not null,
    auth_user_id     uuid unique
        references auth.users(id) on delete cascade,
    constraint users_status_check
        check (status in ('Active', 'Inactive', 'Suspended')),
    constraint users_authority_level_check
        check (authority_level between 1 and 5)
);

create table public.documents (
    document_id       varchar primary key,
    organization_id   varchar not null
        references public.organizations(organization_id) on delete cascade,
    document_name     varchar not null unique,
    document_type     varchar not null,
    subtype           varchar not null,
    issue_date        date not null,
    filing_period     varchar,
    expiry_date       date,
    renewal_required  boolean not null default false,
    authority         varchar not null,
    owner_user_id     varchar not null
        references public.users(user_id) on delete restrict,
    classification    varchar not null,
    status            varchar not null,
    constraint documents_classification_check
        check (classification in ('Public', 'Internal', 'Confidential'))
);

create table public.gst_compliance (
    gst_record_id    varchar primary key,
    organization_id  varchar not null
        references public.organizations(organization_id) on delete cascade,
    gstin            char(15) not null,
    return_type      varchar not null,
    financial_year   varchar not null,
    tax_period       varchar not null,
    due_date         date not null,
    filing_date      date,
    filing_status    varchar not null,
    taxable_value    numeric not null,
    cgst             numeric not null default 0,
    sgst             numeric not null default 0,
    igst             numeric not null default 0,
    total_tax        numeric not null,
    document_id      varchar not null
        references public.documents(document_id) on delete cascade
);

create table public.licenses (
    license_id         varchar primary key,
    organization_id    varchar not null
        references public.organizations(organization_id) on delete cascade,
    license_type       varchar not null,
    license_number     varchar not null unique,
    issuing_authority  varchar not null,
    issue_date         date not null,
    expiry_date        date not null,
    renewal_required   boolean not null default true,
    renewal_period     varchar,
    grace_period       varchar,
    responsible_user   varchar not null
        references public.users(user_id) on delete restrict,
    status             varchar not null,
    document_id        varchar not null
        references public.documents(document_id) on delete cascade
);

create table public.access_policies (
    policy_id           varchar primary key,
    role                varchar not null,
    document_type       varchar not null,
    action              varchar not null,
    organization_scope  varchar not null,
    filing_period       varchar,
    classification      varchar not null,
    approval_required   boolean not null default false,
    decision            varchar not null,
    constraint access_policies_decision_check
        check (decision in ('Allow', 'Deny'))
);

create table public.renewals (
    renewal_id        varchar primary key,
    document_id       varchar not null
        references public.documents(document_id) on delete cascade,
    organization_id   varchar not null
        references public.organizations(organization_id) on delete cascade,
    compliance_type   varchar not null,
    expiry_date       date not null,
    reminder_1_days   smallint not null default 60,
    reminder_2_days   smallint not null default 30,
    reminder_3_days   smallint not null default 7,
    grace_period      smallint not null,
    responsible_user  varchar not null
        references public.users(user_id) on delete restrict,
    approval_status   varchar not null,
    renewal_status    varchar not null,
    escalation_level  smallint not null default 0
);

create table public.notifications (
    notification_id    varchar primary key,
    renewal_id         varchar not null
        references public.renewals(renewal_id) on delete cascade,
    recipient_user_id  varchar not null
        references public.users(user_id) on delete cascade,
    alert_type         varchar not null,
    generated_at       date not null,
    channel            varchar not null,
    status             varchar not null,
    escalation_level   smallint not null default 0
);

create table public.audit_logs (
    log_id               varchar primary key,
    "timestamp"          timestamp without time zone not null,
    user_id              varchar not null
        references public.users(user_id) on delete set null,
    organization_id      varchar not null
        references public.organizations(organization_id) on delete cascade,
    document_id          varchar not null
        references public.documents(document_id) on delete cascade,
    action               varchar not null,
    decision             varchar not null,
    reason               varchar,
    network_device_data  varchar,
    hash                 varchar not null,
    constraint audit_logs_decision_check
        check (decision in ('ALLOWED', 'DENIED'))
);

create table public.workflow_events (
    workflow_id          varchar(10) primary key,
    document_id          varchar(10) not null
        references public.documents(document_id) on delete cascade,
    submitted_by         varchar(10) not null
        references public.users(user_id) on delete restrict,
    submitted_at         timestamp without time zone not null,
    verified_by          varchar(10)
        references public.users(user_id) on delete set null,
    verification_status  varchar(30) not null,
    approved_at          timestamp without time zone,
    comments             varchar(200)
);
