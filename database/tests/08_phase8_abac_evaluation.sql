-- Test 08 - Phase 8 ABAC Engine Evaluation:
-- 1. Rule coverage across the 10 roles x 5 doc_types x 3 classifications x 6 actions (900 combos)
-- 2. Conflict handling (same tuple having both Allow and Deny)
-- 3. 'All Organizations' scope count
-- 4. Decision latency benchmark (1,000 calls to app_is_allowed())
begin;

-- 1. Coverage & conflict metrics
with abac_combos as (
    select role, document_type, classification, action,
           bool_or(decision = 'Allow') as has_allow,
           bool_or(decision = 'Deny')  as has_deny,
           count(*) as rule_count
    from public.access_policies
    group by role, document_type, classification, action
)
select
    (select count(*) from public.access_policies) as total_abac_rules,
    (select count(*) from abac_combos)            as distinct_combos_covered,
    round((select count(*) from abac_combos) * 100.0 / 900.0, 2) as pct_of_900_combos,
    (select count(*) from abac_combos where has_allow and has_deny) as conflicting_combos,
    (select count(*) from public.access_policies where organization_scope = 'All Organizations') as all_org_scope_rules,
    (select count(*) from public.role_permissions where allowed = true) as rbac_baseline_allows;

-- 2. Decision latency benchmark (1,000 evaluations as DEMO002)
do $$
declare
    v_auth    uuid;
    v_start   timestamptz;
    v_end     timestamptz;
    v_total_ms numeric;
    v_res     boolean;
begin
    select auth_user_id into v_auth from public.users where user_id = 'DEMO002';
    perform set_config('request.jwt.claims',
        json_build_object('sub', v_auth, 'role', 'authenticated')::text, true);
    set local role authenticated;

    v_start := clock_timestamp();
    for i in 1..1000 loop
        v_res := public.app_is_allowed(
            'READ', 'License', 'Confidential', 'ORG001', 'DEMO002', null
        );
    end loop;
    v_end := clock_timestamp();
    reset role;

    v_total_ms := extract(epoch from (v_end - v_start)) * 1000.0;
    raise notice 'app_is_allowed() x1000: total = % ms, avg = % ms/call',
        round(v_total_ms, 2), round(v_total_ms / 1000.0, 4);
end
$$;

rollback;

