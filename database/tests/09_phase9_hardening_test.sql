-- Test 09 - Phase 9 hardening: error_logs RLS, DPDP anonymization,
-- and anon execution blocks on SECURITY DEFINER functions (rolled back)
begin;

create temp table results (
    n           int,
    check_name  text,
    expected    text,
    actual      text
);

do $$
declare
    v_auth      uuid;
    v_rls_count int;
    v_anon_ok   boolean;
    v_err_id    text;
    v_anon_res  boolean;
    v_email     text;
begin
    -- 1. All public tables have RLS enabled
    select count(*) into v_rls_count
    from pg_tables
    where schemaname = 'public' and rowsecurity = false;
    insert into results values (1, 'zero public tables without RLS', '0', v_rls_count::text);

    -- 2. anon cannot execute app_log_document_access
    perform set_config('request.jwt.claims', '{}', true);
    set local role anon;
    begin
        v_anon_ok := public.app_log_document_access('DTEST002', 'READ');
    exception when insufficient_privilege then
        v_anon_ok := false;
    end;
    reset role;
    insert into results values (2, 'anon blocked from app_log_document_access', 'false', v_anon_ok::text);

    -- 3. Authenticated user can log error; Admin can read it
    select auth_user_id into v_auth from public.users where user_id = 'DEMO001';
    perform set_config('request.jwt.claims',
        json_build_object('sub', v_auth, 'role', 'authenticated')::text, true);
    set local role authenticated;
    v_err_id := public.app_log_error('frontend', 'Test error log', 'WARN', '{"test":true}'::jsonb);
    reset role;
    insert into results values (3, 'app_log_error returns ID', 'true', (v_err_id like 'ERR%')::text);

    -- 4. Non-admin cannot anonymize a user
    select auth_user_id into v_auth from public.users where user_id = 'DEMO003';
    perform set_config('request.jwt.claims',
        json_build_object('sub', v_auth, 'role', 'authenticated')::text, true);
    set local role authenticated;
    begin
        v_anon_res := public.app_dpdp_anonymize_user('DEMO006');
    exception when others then
        v_anon_res := false;
    end;
    reset role;
    insert into results values (4, 'non-admin blocked from DPDP anonymize', 'false', v_anon_res::text);

    -- 5. Admin CAN anonymize user in own org
    select auth_user_id into v_auth from public.users where user_id = 'DEMO001';
    perform set_config('request.jwt.claims',
        json_build_object('sub', v_auth, 'role', 'authenticated')::text, true);
    set local role authenticated;
    v_anon_res := public.app_dpdp_anonymize_user('DEMO006');
    reset role;

    select email into v_email from public.users where user_id = 'DEMO006';
    insert into results values
        (5, 'admin can DPDP anonymize own-org user', 'true', v_anon_res::text),
        (6, 'anonymized email redacted', 'true', (v_email like 'anonymized_%@redacted.invalid')::text);
end
$$;

select *, (expected = actual) as as_expected from results order by n;

rollback;

