-- Test 05 - Phase 5 compliance status computation, escalation levels,
-- v_compliance_status view, and run_compliance_check() engine (rolled back)
begin;

create temp table results (
    n           int,
    check_name  text,
    expected    text,
    actual      text
);

do $$
declare
    v_summary jsonb;
    v_view_cnt int;
begin
    -- 1. Status computation checks
    insert into results values
        (1, 'status: completed is valid', 'valid',
            public.app_compute_compliance_status(current_date - 10, 15, true, 60)),
        (2, 'status: >60 days is valid', 'valid',
            public.app_compute_compliance_status(current_date + 90, 15, false, 60)),
        (3, 'status: within 60 days is expiring soon', 'expiring soon',
            public.app_compute_compliance_status(current_date + 30, 15, false, 60)),
        (4, 'status: past expiry within grace is expired', 'expired',
            public.app_compute_compliance_status(current_date - 5, 15, false, 60)),
        (5, 'status: past expiry + grace is overdue', 'overdue',
            public.app_compute_compliance_status(current_date - 20, 15, false, 60));

    -- 2. Escalation level checks
    insert into results values
        (6, 'escalation: future date = 0', '0',
            public.app_compute_escalation_level(current_date + 5, 15)::text),
        (7, 'escalation: within grace = 1', '1',
            public.app_compute_escalation_level(current_date - 5, 15)::text),
        (8, 'escalation: 1-30d past grace = 2', '2',
            public.app_compute_escalation_level(current_date - 25, 15)::text),
        (9, 'escalation: >30d past grace = 3', '3',
            public.app_compute_escalation_level(current_date - 60, 15)::text);

    -- 3. View returns rows
    select count(*) into v_view_cnt from public.v_compliance_status;
    insert into results values
        (10, 'v_compliance_status has rows', 'true', (v_view_cnt > 0)::text);

    -- 4. Processing engine runs cleanly
    v_summary := public.run_compliance_check();
    insert into results values
        (11, 'run_compliance_check returns summary', 'true',
            (v_summary ? 'checked_at'
             and v_summary ? 'renewals_created'
             and v_summary ? 'renewals_escalated'
             and v_summary ? 'notifications_queued')::text);
end
$$;

select *, (expected = actual) as as_expected from results order by n;

rollback;

