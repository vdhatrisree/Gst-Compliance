-- Test 20 - Phase 25 GSP Connections RLS & Audit Logging (rolled back)
begin;

create temp table results (
    n           int,
    check_name  text,
    expected    text,
    actual      text
);

do $$
declare
    v_auth   uuid;
    v_ok     boolean;
    v_log_id text;
    v_valid  boolean;
begin
    -- 1. Non-admin (DEMO003) blocked from inserting gsp_connections
    select auth_user_id into v_auth from public.users where user_id = 'DEMO003';
    perform set_config('request.jwt.claims',
        json_build_object('sub', v_auth, 'role', 'authenticated', 'aal', 'aal1')::text, true);
    set local role authenticated;
    begin
        insert into public.gsp_connections (connection_id, organization_id, provider, token_status)
        values ('GSP_BAD', 'ORG001', 'quicko_sandbox', 'active');
        v_ok := true;
    exception when insufficient_privilege then
        v_ok := false;
    end;
    reset role;
    insert into results values (1, 'non-admin blocked from gsp_connections', 'false', v_ok::text);

    -- 2. Admin (DEMO001) can create gsp_connections & log GSP call without secrets
    select auth_user_id into v_auth from public.users where user_id = 'DEMO001';
    perform set_config('request.jwt.claims',
        json_build_object('sub', v_auth, 'role', 'authenticated', 'aal', 'aal1')::text, true);
    set local role authenticated;
    insert into public.gsp_connections (connection_id, organization_id, provider, token_status)
    values ('GSP_T1', 'ORG001', 'quicko_sandbox', 'active');
    v_log_id := public.app_log_gsp_call('quicko_sandbox', 'fetch_gstr2b', 'req-12345', 'ALLOWED', '200 OK');
    reset role;

    select is_valid into v_valid from public.app_verify_audit_chain('ORG001');
    insert into results values
        (2, 'GSP call logged to audit_logs', 'true', (v_log_id like 'LOG%')::text),
        (3, 'ORG001 audit chain valid', 'true', v_valid::text);
end
$$;

select *, (expected = actual) as as_expected from results order by n;

rollback;

