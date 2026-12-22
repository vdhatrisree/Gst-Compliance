-- Test 15 - Phase 19 Assistant Tools RLS & Calculations (rolled back)
begin;

create temp table results (
    n           int,
    check_name  text,
    expected    text,
    actual      text
);

do $$
declare
    v_auth    uuid;
    v_cnt_01  int;
    v_cnt_88  int;
    v_tax_01  numeric;
    v_tax_88  numeric;
begin
    -- 1. ORG001 Admin (DEMO001) sees ORG001 renewals & tax totals (GTEST001+GTEST002 = 54000)
    select auth_user_id into v_auth from public.users where user_id = 'DEMO001';
    perform set_config('request.jwt.claims',
        json_build_object('sub', v_auth, 'role', 'authenticated', 'aal', 'aal1')::text, true);
    set local role authenticated;
    select count(*) into v_cnt_01 from public.app_tool_renewal_status();
    select coalesce(sum(total_tax), 0) into v_tax_01 from public.app_tool_tax_totals(null);
    reset role;

    -- 2. ORG088 user (U041) sees only ORG088 renewals & tax totals (GTEST003 = 27000)
    select auth_user_id into v_auth from public.users where user_id = 'U041';
    perform set_config('request.jwt.claims',
        json_build_object('sub', v_auth, 'role', 'authenticated', 'aal', 'aal1')::text, true);
    set local role authenticated;
    select count(*) into v_cnt_88 from public.app_tool_renewal_status();
    select coalesce(sum(total_tax), 0) into v_tax_88 from public.app_tool_tax_totals(null);
    reset role;

    insert into results values
        (1, 'ORG001 renewal count = 2', '2', v_cnt_01::text),
        (2, 'ORG088 renewal count = 1', '1', v_cnt_88::text),
        (3, 'ORG001 tax total >= 54000', 'true', (v_tax_01 >= 54000)::text),
        (4, 'ORG088 tax total = 27000', 'true', (v_tax_88 = 27000)::text);
end
$$;

select *, (expected = actual) as as_expected from results order by n;

rollback;

