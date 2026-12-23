-- Functions 08 - Phase 26 GST Dashboard & Assistant Tools (SECURITY INVOKER -> RLS enforced)
begin;

-- 1. Overdue GST exposure summary (uses Phase 22 app_calculate_gst_exposure)
create or replace function public.app_tool_gst_exposure()
returns table (
    gst_record_id   varchar,
    document_id     varchar,
    return_type     varchar,
    tax_period      varchar,
    due_date        date,
    total_tax       numeric,
    total_exposure  numeric,
    is_estimate     boolean
)
language sql
stable
security invoker
set search_path = public
as $$
    select
        v.gst_record_id,
        v.document_id,
        v.return_type,
        v.tax_period,
        v.due_date,
        v.total_tax,
        (v.exposure->>'total_exposure')::numeric as total_exposure,
        coalesce((v.exposure->>'is_estimate')::boolean, true) as is_estimate
    from public.v_gst_exposure v
    order by v.due_date asc;
$$;

-- 2. Latest GSTR-2B vs 3B ITC at risk summary (RLS enforced)
create or replace function public.app_tool_itc_at_risk()
returns table (
    run_id                varchar,
    tax_period            varchar,
    total_2b_eligible_itc numeric,
    total_3b_claimed_itc  numeric,
    itc_at_risk           numeric,
    summary_counts        jsonb,
    created_at            timestamptz
)
language sql
stable
security invoker
set search_path = public
as $$
    select
        r.run_id,
        r.tax_period,
        r.total_2b_eligible_itc,
        r.total_3b_claimed_itc,
        r.itc_at_risk,
        r.summary_counts,
        r.created_at
    from public.reconciliation_runs r
    order by r.created_at desc
    limit 5;
$$;

-- 3. E-way bills expiring within p_hours (RLS enforced)
create or replace function public.app_tool_expiring_eway_bills(
    p_hours integer default 24
)
returns table (
    eway_bill_id varchar,
    ewb_number   varchar,
    alert_type   text,
    valid_until  timestamptz,
    hours_left   numeric
)
language sql
stable
security invoker
set search_path = public
as $$
    select eway_bill_id, ewb_number, alert_type, valid_until, hours_left
    from public.app_check_eway_alerts(p_hours);
$$;

grant execute on function public.app_tool_gst_exposure() to authenticated;
grant execute on function public.app_tool_itc_at_risk() to authenticated;
grant execute on function public.app_tool_expiring_eway_bills(integer) to authenticated;

commit;

