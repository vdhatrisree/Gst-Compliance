-- Phase 9 - Monitoring (error_logs), DPDP Act retention/erasure helpers,
-- and function permission hardening
begin;

-- ---------------------------------------------------------------------
-- 1. Application / Edge Function error_logs table (RLS enabled)
-- ---------------------------------------------------------------------
create table if not exists public.error_logs (
    error_id        varchar(16) primary key,
    occurred_at     timestamptz not null default now(),
    organization_id varchar references public.organizations(organization_id) on delete set null,
    user_id         varchar references public.users(user_id) on delete set null,
    source          varchar(60) not null, -- e.g. 'frontend', 'compliance-check', 'send-notifications'
    severity        varchar(16) not null default 'ERROR'
        check (severity in ('WARN', 'ERROR', 'CRITICAL')),
    message         text not null,
    context         jsonb
);

create index if not exists idx_error_logs_org_time
    on public.error_logs(organization_id, occurred_at desc);

alter table public.error_logs enable row level security;

drop policy if exists error_logs_select_admin on public.error_logs;
create policy error_logs_select_admin on public.error_logs
    for select to authenticated
    using (
        organization_id = public.app_current_org_id()::text
        and public.app_current_role()::text in ('Admin', 'IT Administrator')
    );

revoke insert, update, delete, truncate on public.error_logs from anon, authenticated;

-- Controlled logger callable by authenticated frontend or service_role
create or replace function public.app_log_error(
    p_source   text,
    p_message  text,
    p_severity text default 'ERROR',
    p_context  jsonb default null
)
returns text
language plpgsql
security definer
set search_path = public
as $$
declare
    v_id  text := 'ERR' || substr(replace(gen_random_uuid()::text, '-', ''), 1, 10);
    v_sev text := case when p_severity in ('WARN', 'ERROR', 'CRITICAL') then p_severity else 'ERROR' end;
begin
    insert into public.error_logs (
        error_id, organization_id, user_id, source, severity, message, context
    )
    values (
        v_id,
        public.app_current_org_id()::text,
        public.app_current_user_id()::text,
        left(coalesce(nullif(trim(p_source), ''), 'unknown'), 60),
        v_sev,
        left(coalesce(p_message, 'Unknown error'), 2000),
        p_context
    );
    return v_id;
end;
$$;

revoke all on function public.app_log_error(text, text, text, jsonb) from public, anon;
grant execute on function public.app_log_error(text, text, text, jsonb) to authenticated, service_role;

-- ---------------------------------------------------------------------
-- 2. DPDP Act: PII anonymization & retention purge helpers
-- ---------------------------------------------------------------------
create or replace function public.app_dpdp_anonymize_user(p_target_user_id text)
returns boolean
language plpgsql
security definer
set search_path = public
as $$
declare
    v_target record;
    v_caller_role text := public.app_current_role()::text;
    v_caller_org  text := public.app_current_org_id()::text;
begin
    select * into v_target from public.users where user_id = p_target_user_id;
    if not found then
        return false;
    end if;

    -- Require Admin in same org (or service_role where current_role is null/postgres)
    if v_caller_role is not null then
        if v_caller_role <> 'Admin' or v_caller_org is distinct from v_target.organization_id then
            raise exception 'Only an Admin of the same organization can anonymize user %', p_target_user_id;
        end if;
    end if;

    update public.users
    set name         = 'Anonymized User',
        email        = 'anonymized_' || p_target_user_id || '@redacted.invalid',
        department   = 'Redacted',
        status       = 'Inactive',
        auth_user_id = null
    where user_id = p_target_user_id;

    return true;
end;
$$;

revoke all on function public.app_dpdp_anonymize_user(text) from public, anon;
grant execute on function public.app_dpdp_anonymize_user(text) to authenticated, service_role;

create or replace function public.app_dpdp_purge_expired_notifications(
    p_retention_days integer default 365
)
returns integer
language plpgsql
security definer
set search_path = public
as $$
declare
    v_deleted integer;
begin
    if coalesce(p_retention_days, 0) < 30 then
        raise exception 'Retention period must be at least 30 days';
    end if;

    delete from public.notifications
    where read_at is not null
      and generated_at < now() - make_interval(days => p_retention_days);

    get diagnostics v_deleted = row_count;
    return v_deleted;
end;
$$;

revoke all on function public.app_dpdp_purge_expired_notifications(integer) from public, anon, authenticated;
grant execute on function public.app_dpdp_purge_expired_notifications(integer) to service_role;

-- ---------------------------------------------------------------------
-- 3. Permission hardening review on all SECURITY DEFINER RPCs
-- ---------------------------------------------------------------------
revoke all on function public.app_is_allowed(text, text, text, text, text, text) from public, anon;
grant execute on function public.app_is_allowed(text, text, text, text, text, text) to authenticated, service_role;

revoke all on function public.app_can_download_document(text) from public, anon;
grant execute on function public.app_can_download_document(text) to authenticated, service_role;

revoke all on function public.app_log_document_access(text, text, text) from public, anon;
grant execute on function public.app_log_document_access(text, text, text) to authenticated, service_role;

revoke all on function public.app_verify_audit_chain(text) from public, anon;
grant execute on function public.app_verify_audit_chain(text) to authenticated, service_role;

revoke all on function public.app_decide_workflow(text, text, text) from public, anon;
grant execute on function public.app_decide_workflow(text, text, text) to authenticated, service_role;

commit;

