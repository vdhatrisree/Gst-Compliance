-- Test 10 - Phase 10 Context-Aware ABAC & Explainable Decisions (rolled back)
-- Verifies every reason_code, Confidential download MFA enforcement (aal1 vs aal2),
-- TIME_WINDOW, NETWORK_ZONE, and app_check_access audit logging.
begin;

create temp table results (
    n           int,
    check_name  text,
    expected    text,
    actual      text
);

do $$
declare
    v_auth uuid;
    v_dec  jsonb;
    v_cnt  int;
    v_cur_h int := extract(hour from (now() at time zone 'UTC'))::integer;
    v_bad_start int := (v_cur_h + 2) % 24;
    v_bad_end   int := (v_cur_h + 3) % 24;
begin
    -- 1. DENY_UNAUTHENTICATED (anon)
    perform set_config('request.jwt.claims', '{}', true);
    set local role anon;
    v_dec := public.app_decide('READ', 'GST Return', 'Internal', 'ORG001', 'DEMO001', null);
    reset role;
    insert into results values (1, 'DENY_UNAUTHENTICATED', 'DENY_UNAUTHENTICATED', v_dec->>'reason_code');

    -- 2. DENY_TENANT_ISOLATION (ORG088 user on ORG001 doc)
    select auth_user_id into v_auth from public.users where user_id = 'U041';
    perform set_config('request.jwt.claims',
        json_build_object('sub', v_auth, 'role', 'authenticated', 'aal', 'aal1')::text, true);
    set local role authenticated;
    v_dec := public.app_decide('READ', 'GST Return', 'Internal', 'ORG001', 'DEMO001', null);
    reset role;
    insert into results values (2, 'DENY_TENANT_ISOLATION', 'DENY_TENANT_ISOLATION', v_dec->>'reason_code');

    -- 3. DENY_ABAC_RULE (HR Manager DEMO006 on Confidential License)
    select auth_user_id into v_auth from public.users where user_id = 'DEMO006';
    perform set_config('request.jwt.claims',
        json_build_object('sub', v_auth, 'role', 'authenticated', 'aal', 'aal1')::text, true);
    set local role authenticated;
    v_dec := public.app_decide('READ', 'License', 'Confidential', 'ORG001', 'DEMO002', null);
    reset role;
    insert into results values (3, 'DENY_ABAC_RULE', 'DENY_ABAC_RULE', v_dec->>'reason_code');

    -- 4. DENY_NO_MATCH (Auditor DEMO004 attempting UPLOAD)
    select auth_user_id into v_auth from public.users where user_id = 'DEMO004';
    perform set_config('request.jwt.claims',
        json_build_object('sub', v_auth, 'role', 'authenticated', 'aal', 'aal1')::text, true);
    set local role authenticated;
    v_dec := public.app_decide('UPLOAD', 'GST Return', 'Internal', 'ORG001', 'DEMO004', null);
    reset role;
    insert into results values (4, 'DENY_NO_MATCH', 'DENY_NO_MATCH', v_dec->>'reason_code');

    -- 5. ALLOW_RBAC (Admin DEMO001 READ)
    select auth_user_id into v_auth from public.users where user_id = 'DEMO001';
    perform set_config('request.jwt.claims',
        json_build_object('sub', v_auth, 'role', 'authenticated', 'aal', 'aal1')::text, true);
    set local role authenticated;
    v_dec := public.app_decide('READ', 'GST Return', 'Internal', 'ORG001', 'DEMO001', null);
    reset role;
    insert into results values (5, 'ALLOW_RBAC', 'ALLOW_RBAC', v_dec->>'reason_code');

    -- 6. DENY_CONTEXT_MFA (Confidential DOWNLOAD without aal2)
    select auth_user_id into v_auth from public.users where user_id = 'DEMO002';
    perform set_config('request.jwt.claims',
        json_build_object('sub', v_auth, 'role', 'authenticated', 'aal', 'aal1')::text, true);
    set local role authenticated;
    v_dec := public.app_check_access('DTEST006', 'DOWNLOAD');
    reset role;
    insert into results values
        (6, 'Confidential DOWNLOAD blocked without MFA', 'DENY_CONTEXT_MFA', v_dec->>'reason_code'),
        (7, 'Confidential DOWNLOAD layer is context deny', 'context deny', v_dec->>'layer');

    -- 7. Confidential DOWNLOAD succeeds with aal2
    perform set_config('request.jwt.claims',
        json_build_object('sub', v_auth, 'role', 'authenticated', 'aal', 'aal2')::text, true);
    set local role authenticated;
    v_dec := public.app_check_access('DTEST006', 'DOWNLOAD');
    reset role;
    insert into results values
        (8, 'Confidential DOWNLOAD allowed with aal2', 'true', (v_dec->>'allowed'));

    -- 8. Verify app_check_access logged both DENIED and ALLOWED entries to audit_logs
    select count(*) into v_cnt
    from public.audit_logs
    where document_id = 'DTEST006'
      and action = 'DOWNLOAD'
      and prev_hash is not null;
    insert into results values (9, 'app_check_access logged both attempts', 'true', (v_cnt >= 2)::text);

    -- 9. DENY_CONTEXT_TIME (temporary rule outside current UTC hour)
    insert into public.access_context_rules
        (rule_id, role, document_type, classification, action, condition_type, parameters, decision, priority)
    values
        ('CTX_TEST_TIME', 'ANY', 'GST Certificate', 'Public', 'READ', 'TIME_WINDOW',
         jsonb_build_object('tz', 'UTC', 'start_hour', v_bad_start, 'end_hour', v_bad_end), 'Deny', 20);

    perform set_config('request.jwt.claims',
        json_build_object('sub', v_auth, 'role', 'authenticated', 'aal', 'aal1')::text, true);
    set local role authenticated;
    v_dec := public.app_decide('READ', 'GST Certificate', 'Public', 'ORG001', 'DEMO001', null);
    reset role;
    insert into results values (10, 'DENY_CONTEXT_TIME', 'DENY_CONTEXT_TIME', v_dec->>'reason_code');
    delete from public.access_context_rules where rule_id = 'CTX_TEST_TIME';

    -- 10. DENY_CONTEXT_NETWORK & trusted IP pass
    insert into public.network_zones (zone_id, organization_id, zone_name, cidr, is_trusted)
    values ('ZONE_TEST', 'ORG001', 'Office VPN', '10.10.0.0/16', true);

    insert into public.access_context_rules
        (rule_id, role, document_type, classification, action, condition_type, parameters, decision, priority)
    values
        ('CTX_TEST_NET', 'ANY', 'GST Certificate', 'Public', 'READ', 'NETWORK_ZONE',
         '{"zone_id": "ZONE_TEST"}'::jsonb, 'Deny', 30);

    perform set_config('request.jwt.claims',
        json_build_object('sub', v_auth, 'role', 'authenticated', 'aal', 'aal1')::text, true);
    perform set_config('request.headers', '{"x-forwarded-for": "203.0.113.50"}'::text, true);
    set local role authenticated;
    v_dec := public.app_decide('READ', 'GST Certificate', 'Public', 'ORG001', 'DEMO001', null);
    reset role;
    insert into results values (11, 'DENY_CONTEXT_NETWORK on untrusted IP', 'DENY_CONTEXT_NETWORK', v_dec->>'reason_code');

    perform set_config('request.headers', '{"x-forwarded-for": "10.10.1.25"}'::text, true);
    set local role authenticated;
    v_dec := public.app_decide('READ', 'GST Certificate', 'Public', 'ORG001', 'DEMO001', null);
    reset role;
    insert into results values (12, 'Allowed on trusted CIDR IP', 'true', (v_dec->>'allowed'));
end
$$;

select *, (expected = actual) as as_expected from results order by n;

rollback;

