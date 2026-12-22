-- Test 17 - Phase 22 Late Fee & Interest (Rule 88B) Worked Examples (rolled back)
begin;

create temp table results (
    n           int,
    check_name  text,
    expected    text,
    actual      text
);

do $$
declare
    v_rule88b  jsonb;
    v_pre2026  jsonb;
    v_nil_cap  jsonb;
    v_slab_cap jsonb;
    v_itc      jsonb;
begin
    -- 1. Published Rule 88B worked example:
    --    Net liability 100,000, min cash balance 20,000, 30 days delayed @ 18%
    --    Interest = (100000 - 20000) * 0.18 * (30/365) = 1183.56
    v_rule88b := public.app_calculate_gst_exposure(
        'GSTR-3B', 'February 2026', '2026-03-20', '2026-04-19',
        100000, 20000, false, 'above_5cr', 0, 0
    );

    -- 2. Pre-2026 same numbers -> deduct_cash_ledger = false -> 100000 * 0.18 * (30/365) = 1479.45
    v_pre2026 := public.app_calculate_gst_exposure(
        'GSTR-3B', 'February 2025', '2025-03-20', '2025-04-19',
        100000, 20000, false, 'above_5cr', 0, 0
    );

    -- 3. Nil return 40 days delayed: 40 * 20 = 800 -> capped at 500.00 (250 CGST + 250 SGST)
    v_nil_cap := public.app_calculate_gst_exposure(
        'GSTR-3B', 'February 2026', '2026-03-20', '2026-04-29',
        0, 0, true, 'nil', 0, 0
    );

    -- 4. Non-nil up_to_1_5cr 60 days delayed: 60 * 50 = 3000 -> capped at 2000.00 (1000 + 1000)
    v_slab_cap := public.app_calculate_gst_exposure(
        'GSTR-1', 'February 2026', '2026-03-11', '2026-05-10',
        50000, 0, false, 'up_to_1_5cr', 0, 0
    );

    -- 5. Excess ITC 50,000 for 30 days @ 24% -> 50000 * 0.24 * (30/365) = 986.30
    v_itc := public.app_calculate_gst_exposure(
        'GSTR-3B', 'February 2026', '2026-03-20', '2026-03-20',
        0, 0, false, 'above_5cr', 50000, 30
    );

    insert into results values
        (1, 'Rule 88B method selected for 2026', 'RULE_88B_NET_MINUS_CASH', v_rule88b->'interest'->>'method'),
        (2, 'Rule 88B interest to the paisa (1183.56)', '1183.56', (v_rule88b->'interest'->>'amount')),
        (3, 'Rule 88B late fee 30d non-nil (1500.00)', '1500.00', (v_rule88b->'late_fee'->>'total')),
        (4, 'Pre-2026 method selected automatically', 'PRE_2026_NET_LIABILITY', v_pre2026->'interest'->>'method'),
        (5, 'Pre-2026 interest to the paisa (1479.45)', '1479.45', (v_pre2026->'interest'->>'amount')),
        (6, 'Nil return late fee capped at 500.00', '500.00', (v_nil_cap->'late_fee'->>'total')),
        (7, 'Nil CGST/SGST split (250.00)', '250.00', (v_nil_cap->'late_fee'->>'cgst')),
        (8, 'Slab up_to_1_5cr capped at 2000.00', '2000.00', (v_slab_cap->'late_fee'->>'total')),
        (9, 'Excess ITC interest @ 24% (986.30)', '986.30', (v_itc->'interest'->>'excess_itc_interest'));
end
$$;

select *, (expected = actual) as as_expected from results order by n;

rollback;

