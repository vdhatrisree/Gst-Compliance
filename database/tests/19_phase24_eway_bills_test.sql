-- Test 19 - Phase 24 E-Way Bill Validity, State Thresholds & Alerts (rolled back)
begin;

create temp table results (
    n           int,
    check_name  text,
    expected    text,
    actual      text
);

do $$
declare
    v_ts   timestamptz := '2026-09-10 14:30:00+00';
    v_180  jsonb;
    v_350  jsonb;
    v_620  jsonb;
    v_odc  jsonb;
    v_mh   jsonb;
    v_inter jsonb;
    v_auth uuid;
    v_alert_cnt int;
begin
    v_180 := public.app_compute_eway_validity(v_ts, 180, 'Normal');
    v_350 := public.app_compute_eway_validity(v_ts, 350, 'Normal');
    v_620 := public.app_compute_eway_validity(v_ts, 620, 'Normal');
    v_odc := public.app_compute_eway_validity(v_ts, 45,  'Over-Dimensional');

    v_mh    := public.app_check_eway_required('27', '27', 75000); -- MH intrastate threshold = 100,000
    v_inter := public.app_check_eway_required('27', '29', 75000); -- Inter-state threshold = 50,000

    insert into results values
        (1, 'Normal 180 km = 1 day', '1', v_180->>'days_valid'),
        (2, 'Normal 350 km = 2 days', '2', v_350->>'days_valid'),
        (3, 'Normal 620 km = 4 days', '4', v_620->>'days_valid'),
        (4, 'ODC 45 km (20 km/day) = 3 days', '3', v_odc->>'days_valid'),
        (5, 'MH intrastate 75k not required', 'false', v_mh->>'required'),
        (6, 'Interstate 75k required', 'true', v_inter->>'required');

    -- Seed expiring-soon & expired-in-transit bills in ORG001
    insert into public.eway_bills
        (eway_bill_id, ewb_number, organization_id, from_state, to_state,
         consignment_value, distance_km, cargo_type, generated_at, valid_until, status)
    values
        ('EWB_T1', '141000000001', 'ORG001', '29', '27', 120000, 180, 'Normal',
         now() - interval '20 hours', now() + interval '2 hours', 'Active'),
        ('EWB_T2', '141000000002', 'ORG001', '29', '27', 90000, 180, 'Normal',
         now() - interval '30 hours', now() - interval '3 hours', 'In Transit');

    select auth_user_id into v_auth from public.users where user_id = 'DEMO003';
    perform set_config('request.jwt.claims',
        json_build_object('sub', v_auth, 'role', 'authenticated', 'aal', 'aal1')::text, true);
    set local role authenticated;
    select count(*) into v_alert_cnt from public.app_check_eway_alerts(6);
    reset role;

    insert into results values
        (7, 'Expiring-soon & expired-in-transit alerts detected', '2', v_alert_cnt::text);
end
$$;

select *, (expected = actual) as as_expected from results order by n;

rollback;

