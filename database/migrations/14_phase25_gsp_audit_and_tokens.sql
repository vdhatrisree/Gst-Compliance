-- Migration 14 - Phase 25 GSP Connections (encrypted token metadata) & Audit Logging
begin;

create table if not exists public.gsp_connections (
    connection_id       varchar(24) primary key,
    organization_id     varchar not null references public.organizations(organization_id) on delete cascade,
    provider            varchar(32) not null check (provider in ('quicko_sandbox', 'mock')),
    token_status        varchar(16) not null default 'active'
        check (token_status in ('active', 'revoked', 'expired')),
    encrypted_token_ref text, -- reference/wrapped blob only; raw secrets stay in Edge Function env
    last_request_id     varchar(64),
    updated_at          timestamptz not null default now()
);

alter table public.gsp_connections enable row level security;

drop policy if exists gsp_connections_select on public.gsp_connections;
drop policy if exists gsp_connections_admin_write on public.gsp_connections;

create policy gsp_connections_select on public.gsp_connections
    for select to authenticated
    using (organization_id = public.app_current_org_id()::text);

create policy gsp_connections_admin_write on public.gsp_connections
    for all to authenticated
    using (organization_id = public.app_current_org_id()::text
           and public.app_current_role()::text = 'Admin')
    with check (organization_id = public.app_current_org_id()::text
                and public.app_current_role()::text = 'Admin');

-- Log every external GSP call to audit_logs (request_id + operation; NEVER log secrets)
create or replace function public.app_log_gsp_call(
    p_provider   text,
    p_operation  text,
    p_request_id text,
    p_decision   text,
    p_reason     text default null
)
returns text
language plpgsql
security definer
set search_path = public
as $$
declare
    v_user text := public.app_current_user_id()::text;
    v_org  text := public.app_current_org_id()::text;
    v_dec  text := case when upper(p_decision) = 'ALLOWED' then 'ALLOWED' else 'DENIED' end;
begin
    return public.app_append_audit_log(
        v_user,
        v_org,
        null,
        'GSP_' || upper(left(p_operation, 20)),
        v_dec,
        left('provider=' || p_provider || ' req_id=' || coalesce(p_request_id, 'none') ||
             coalesce(' ' || p_reason, ''), 250)
    );
end;
$$;

revoke all on function public.app_log_gsp_call(text, text, text, text, text) from public, anon;
grant execute on function public.app_log_gsp_call(text, text, text, text, text) to authenticated, service_role;

commit;

