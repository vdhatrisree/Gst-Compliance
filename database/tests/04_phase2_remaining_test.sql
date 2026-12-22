-- Test 04 - notifications mark-as-read, blocked audit_logs writes,
-- admin/reference RLS (users, organizations, access_policies, role_permissions),
-- and auth.users signup trigger (everything is rolled back)
begin;

create temp table results (
    n           int,
    area        text,
    actor       text,
    op          text,
    expected    text,
    actual      text
);

do $$
declare
    v_auth uuid;
    rc     int;
    res    text;
    v_new_auth1 uuid := gen_random_uuid();
    v_new_auth2 uuid := gen_random_uuid();
    v_linked_id uuid;
    v_created_role text;
begin
    -- -----------------------------------------------------------------
    -- 1. Notifications mark-as-read (NTEST002 belongs to DEMO003 in ORG001)
    -- -----------------------------------------------------------------
    -- 1a. Recipient DEMO003 marks own notification as Read -> allowed
    select auth_user_id into v_auth from public.users where user_id = 'DEMO003';
    perform set_config('request.jwt.claims',
        json_build_object('sub', v_auth, 'role', 'authenticated')::text, true);
    set local role authenticated;
    update public.notifications set read_at = now()
    where notification_id = 'NTEST002';
    get diagnostics rc = row_count;
    reset role;
    insert into results values (1, 'notifications', 'DEMO003', 'mark own read', 'allowed',
        case when rc = 1 then 'allowed' else 'blocked' end);

    -- 1b. Admin DEMO001 (can SELECT org-wide, cannot UPDATE others' notifications) -> blocked
    select auth_user_id into v_auth from public.users where user_id = 'DEMO001';
    perform set_config('request.jwt.claims',
        json_build_object('sub', v_auth, 'role', 'authenticated')::text, true);
    set local role authenticated;
    update public.notifications set read_at = now()
    where notification_id = 'NTEST002';
    get diagnostics rc = row_count;
    reset role;
    insert into results values (2, 'notifications', 'DEMO001', 'mark other read', 'blocked',
        case when rc > 0 then 'allowed' else 'blocked' end);

    -- -----------------------------------------------------------------
    -- 2. Blocked writes to audit_logs (Admin & Auditor & Anon)
    -- -----------------------------------------------------------------
    -- 2a. Admin INSERT -> blocked
    select auth_user_id into v_auth from public.users where user_id = 'DEMO001';
    perform set_config('request.jwt.claims',
        json_build_object('sub', v_auth, 'role', 'authenticated')::text, true);
    set local role authenticated;
    begin
        insert into public.audit_logs (log_id, "timestamp", user_id, organization_id, document_id, action, decision, hash)
        values ('ATEST999', now(), 'DEMO001', 'ORG001', 'DTEST002', 'READ', 'ALLOWED', 'x');
        res := 'allowed';
    exception when insufficient_privilege then
        res := 'blocked';
    end;
    reset role;
    insert into results values (3, 'audit_logs', 'DEMO001', 'INSERT', 'blocked', res);

    -- 2b. Admin UPDATE -> blocked
    perform set_config('request.jwt.claims',
        json_build_object('sub', v_auth, 'role', 'authenticated')::text, true);
    set local role authenticated;
    begin
        update public.audit_logs set reason = 'tampered' where log_id = 'ATEST001';
        res := 'allowed';
    exception when insufficient_privilege then
        res := 'blocked';
    end;
    reset role;
    insert into results values (4, 'audit_logs', 'DEMO001', 'UPDATE', 'blocked', res);

    -- 2c. Admin DELETE -> blocked
    perform set_config('request.jwt.claims',
        json_build_object('sub', v_auth, 'role', 'authenticated')::text, true);
    set local role authenticated;
    begin
        delete from public.audit_logs where log_id = 'ATEST001';
        res := 'allowed';
    exception when insufficient_privilege then
        res := 'blocked';
    end;
    reset role;
    insert into results values (5, 'audit_logs', 'DEMO001', 'DELETE', 'blocked', res);

    -- -----------------------------------------------------------------
    -- 3. Admin & reference table RLS
    -- -----------------------------------------------------------------
    -- 3a. Non-admin (DEMO003) cannot update access_policies -> blocked
    select auth_user_id into v_auth from public.users where user_id = 'DEMO003';
    perform set_config('request.jwt.claims',
        json_build_object('sub', v_auth, 'role', 'authenticated')::text, true);
    set local role authenticated;
    update public.access_policies set decision = decision where policy_id = (select policy_id from public.access_policies limit 1);
    get diagnostics rc = row_count;
    reset role;
    insert into results values (6, 'access_policies', 'DEMO003', 'UPDATE', 'blocked',
        case when rc > 0 then 'allowed' else 'blocked' end);

    -- 3b. Non-admin (DEMO003) cannot update role_permissions -> blocked
    perform set_config('request.jwt.claims',
        json_build_object('sub', v_auth, 'role', 'authenticated')::text, true);
    set local role authenticated;
    update public.role_permissions set allowed = allowed where role = 'Auditor' and action = 'READ';
    get diagnostics rc = row_count;
    reset role;
    insert into results values (7, 'role_permissions', 'DEMO003', 'UPDATE', 'blocked',
        case when rc > 0 then 'allowed' else 'blocked' end);

    -- 3c. Admin (DEMO001) CAN update own org -> allowed
    select auth_user_id into v_auth from public.users where user_id = 'DEMO001';
    perform set_config('request.jwt.claims',
        json_build_object('sub', v_auth, 'role', 'authenticated')::text, true);
    set local role authenticated;
    update public.organizations set status = status where organization_id = 'ORG001';
    get diagnostics rc = row_count;
    reset role;
    insert into results values (8, 'organizations', 'DEMO001', 'UPDATE ORG001', 'allowed',
        case when rc = 1 then 'allowed' else 'blocked' end);

    -- 3d. Admin (DEMO001) CANNOT update ORG088 -> blocked
    perform set_config('request.jwt.claims',
        json_build_object('sub', v_auth, 'role', 'authenticated')::text, true);
    set local role authenticated;
    update public.organizations set status = status where organization_id = 'ORG088';
    get diagnostics rc = row_count;
    reset role;
    insert into results values (9, 'organizations', 'DEMO001', 'UPDATE ORG088', 'blocked',
        case when rc > 0 then 'allowed' else 'blocked' end);

    -- 3e. Non-admin (DEMO003) CANNOT insert into users -> blocked
    select auth_user_id into v_auth from public.users where user_id = 'DEMO003';
    perform set_config('request.jwt.claims',
        json_build_object('sub', v_auth, 'role', 'authenticated')::text, true);
    set local role authenticated;
    begin
        insert into public.users (user_id, name, organization_id, department, role, email, status, authority_level)
        values ('UTEST999', 'Blocked', 'ORG001', 'Tax', 'Auditor', 'blocked@demo.com', 'Active', 1);
        res := 'allowed';
    exception when insufficient_privilege then
        res := 'blocked';
    end;
    reset role;
    insert into results values (10, 'users', 'DEMO003', 'INSERT', 'blocked', res);

    -- -----------------------------------------------------------------
    -- 4. Signup trigger (runs as table owner inside rolled-back tx)
    -- -----------------------------------------------------------------
    -- 4a. Pre-provisioned public.users row auto-links by email
    insert into public.users (user_id, name, organization_id, department, role, email, status, authority_level)
    values ('UTRG001', 'Preprovisioned', 'ORG001', 'Tax', 'Accountant', 'preprov_test@demo.com', 'Active', 2);

    insert into auth.users (id, instance_id, aud, role, email, raw_user_meta_data, created_at, updated_at)
    values (v_new_auth1, '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated',
            'preprov_test@demo.com', '{}'::jsonb, now(), now());

    select auth_user_id into v_linked_id from public.users where user_id = 'UTRG001';
    insert into results values (11, 'signup_trigger', 'auth.users', 'link existing', 'allowed',
        case when v_linked_id = v_new_auth1 then 'allowed' else 'blocked' end);

    -- 4b. Brand-new email creates public.users row with default Auditor role
    insert into auth.users (id, instance_id, aud, role, email, raw_user_meta_data, created_at, updated_at)
    values (v_new_auth2, '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated',
            'brandnew_test@demo.com', '{"organization_id":"ORG001"}'::jsonb, now(), now());

    select role into v_created_role from public.users where auth_user_id = v_new_auth2;
    insert into results values (12, 'signup_trigger', 'auth.users', 'create default', 'allowed',
        case when v_created_role = 'Auditor' then 'allowed' else 'blocked' end);
end
$$;

select *, (expected = actual) as as_expected from results order by n;

rollback;

