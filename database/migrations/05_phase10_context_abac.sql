-- Migration 05 - Phase 10 Context-Aware ABAC tables (access_context_rules, network_zones)
begin;

-- ---------------------------------------------------------------------
-- 1. Trusted network zones (CIDR ranges)
-- ---------------------------------------------------------------------
create table if not exists public.network_zones (
    zone_id         varchar(20) primary key,
    organization_id varchar references public.organizations(organization_id) on delete cascade,
    zone_name       varchar(80) not null,
    cidr            cidr not null,
    is_trusted      boolean not null default true,
    created_at      timestamptz not null default now()
);

alter table public.network_zones enable row level security;

drop policy if exists network_zones_select on public.network_zones;
create policy network_zones_select on public.network_zones
    for select to authenticated
    using (organization_id is null or organization_id = public.app_current_org_id()::text);

drop policy if exists network_zones_admin_write on public.network_zones;
create policy network_zones_admin_write on public.network_zones
    for all to authenticated
    using (public.app_current_role()::text = 'Admin'
           and (organization_id is null or organization_id = public.app_current_org_id()::text))
    with check (public.app_current_role()::text = 'Admin'
                and (organization_id is null or organization_id = public.app_current_org_id()::text));

-- ---------------------------------------------------------------------
-- 2. Context-aware access rules (TIME_WINDOW, MFA_REQUIRED, NETWORK_ZONE)
-- ---------------------------------------------------------------------
create table if not exists public.access_context_rules (
    rule_id        varchar(24) primary key,
    role           varchar not null
        check (role in (
            'ANY', 'Accountant', 'Admin', 'Auditor', 'Compliance Officer',
            'Finance Manager', 'HR Manager', 'IT Administrator',
            'Legal Advisor', 'Operations Head', 'Tax Consultant'
        )),
    document_type  varchar not null,
    classification varchar not null
        check (classification in ('ANY', 'Public', 'Internal', 'Confidential')),
    action         varchar not null
        check (action in ('ANY', 'READ', 'DOWNLOAD', 'UPLOAD', 'APPROVE', 'SHARE', 'DELETE')),
    condition_type varchar(30) not null
        check (condition_type in ('TIME_WINDOW', 'MFA_REQUIRED', 'NETWORK_ZONE')),
    parameters     jsonb not null default '{}'::jsonb,
    decision       varchar(10) not null
        check (decision in ('Allow', 'Deny')),
    priority       integer not null default 100,
    is_active      boolean not null default true,
    description    text,
    created_at     timestamptz not null default now()
);

alter table public.access_context_rules enable row level security;

drop policy if exists access_context_rules_select on public.access_context_rules;
create policy access_context_rules_select on public.access_context_rules
    for select to authenticated
    using (true);

drop policy if exists access_context_rules_admin_write on public.access_context_rules;
create policy access_context_rules_admin_write on public.access_context_rules
    for all to authenticated
    using (public.app_current_role()::text = 'Admin')
    with check (public.app_current_role()::text = 'Admin');

-- ---------------------------------------------------------------------
-- 3. Default rule: Require MFA (aal2) for Confidential document downloads
-- ---------------------------------------------------------------------
insert into public.access_context_rules (
    rule_id, role, document_type, classification, action,
    condition_type, parameters, decision, priority, is_active, description
)
values (
    'CTX_MFA_CONF_DL',
    'ANY',
    'ANY',
    'Confidential',
    'DOWNLOAD',
    'MFA_REQUIRED',
    '{"min_aal": "aal2"}'::jsonb,
    'Deny',
    10,
    true,
    'Require TOTP MFA (aal2) before downloading Confidential documents'
)
on conflict (rule_id) do update
    set parameters = excluded.parameters,
        is_active  = excluded.is_active;

commit;

