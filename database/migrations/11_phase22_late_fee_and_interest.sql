-- Migration 11 - Phase 22 Late Fee & Interest (Rule 88B) Calculator + Exposure View
begin;

-- ---------------------------------------------------------------------
-- 1. Seed versioned late-fee and interest rules in gst_rules
-- ---------------------------------------------------------------------
insert into public.gst_rules
    (rule_id, rule_key, rule_value, effective_from, effective_to, source_reference, verified_date, status)
values
    ('RULE_LF_GSTR1_V1', 'LATE_FEE_GSTR1',
     '{
       "nil_per_day": 20,
       "non_nil_per_day": 50,
       "caps": {
         "nil": 500,
         "up_to_1_5cr": 2000,
         "1_5cr_to_5cr": 5000,
         "above_5cr": 10000
       }
     }'::jsonb,
     '2021-06-01', null, 'CBIC Notification 19/2021-CT & 20/2021-CT', '2026-12-22', 'verified'),

    ('RULE_LF_GSTR3B_V1', 'LATE_FEE_GSTR3B',
     '{
       "nil_per_day": 20,
       "non_nil_per_day": 50,
       "caps": {
         "nil": 500,
         "up_to_1_5cr": 2000,
         "1_5cr_to_5cr": 5000,
         "above_5cr": 10000
       }
     }'::jsonb,
     '2021-06-01', null, 'CBIC Notification 19/2021-CT (CGST Sec 47)', '2026-12-22', 'verified'),

    ('RULE_INT_PRE2026', 'GST_INTEREST_METHOD',
     '{
       "method": "PRE_2026_NET_LIABILITY",
       "annual_rate_pct": 18.0,
       "excess_itc_rate_pct": 24.0,
       "deduct_cash_ledger": false
     }'::jsonb,
     '2017-07-01', '2025-12-31', 'CGST Sec 50(1) Proviso (pre-2026)', '2026-12-22', 'verified'),

    ('RULE_INT_RULE88B_2026', 'GST_INTEREST_METHOD',
     '{
       "method": "RULE_88B_NET_MINUS_CASH",
       "annual_rate_pct": 18.0,
       "excess_itc_rate_pct": 24.0,
       "deduct_cash_ledger": true
     }'::jsonb,
     '2026-01-01', null, 'CGST Rule 88B (effective Jan 2026)', '2026-12-22', 'verified')
on conflict (rule_id) do update
    set rule_value     = excluded.rule_value,
        effective_from = excluded.effective_from,
        effective_to   = excluded.effective_to,
        status         = excluded.status;

-- ---------------------------------------------------------------------
-- 2. Explainable Late Fee & Interest Calculator (to the paisa)
-- ---------------------------------------------------------------------
create or replace function public.app_calculate_gst_exposure(
    p_return_type          text,
    p_tax_period           text,
    p_due_date             date,
    p_filing_date          date default null,
    p_net_liability        numeric default 0,
    p_cash_ledger_min_bal  numeric default 0,
    p_is_nil               boolean default false,
    p_turnover_slab        text default 'above_5cr',
    p_excess_itc_amount    numeric default 0,
    p_excess_itc_days      integer default 0
)
returns jsonb
language plpgsql
stable
set search_path = public
as $$
declare
    v_period_start date := coalesce(public.app_period_start(p_tax_period), p_due_date);
    v_end_date     date := coalesce(p_filing_date, current_date);
    v_days         integer := greatest(0, v_end_date - p_due_date);

    v_lf_key       text;
    v_lf_rule_id   text;
    v_lf_val       jsonb;
    v_per_day      numeric := 0;
    v_cap          numeric := 0;
    v_raw_lf       numeric := 0;
    v_lf_total     numeric := 0;
    v_lf_cgst      numeric := 0;
    v_lf_sgst      numeric := 0;

    v_int_rule_id  text;
    v_int_val      jsonb;
    v_method       text;
    v_rate_pct     numeric;
    v_itc_rate_pct numeric;
    v_deduct_cash  boolean;
    v_int_base     numeric := 0;
    v_interest     numeric := 0;
    v_itc_interest numeric := 0;
    v_total        numeric := 0;
    v_steps        jsonb;
begin
    v_lf_key := case
        when upper(p_return_type) = 'GSTR-1' then 'LATE_FEE_GSTR1'
        else 'LATE_FEE_GSTR3B'
    end;

    select r.rule_id, r.rule_value into v_lf_rule_id, v_lf_val
    from public.gst_rules r
    where r.rule_key = v_lf_key
      and r.status = 'verified'
      and r.effective_from <= v_period_start
      and (r.effective_to is null or r.effective_to >= v_period_start)
    order by r.effective_from desc
    limit 1;

    if v_lf_val is null then
        -- Fallback if period predates 2021-06-01
        v_lf_rule_id := 'FALLBACK_SEC47';
        v_per_day := case when p_is_nil then 20 else 50 end;
        v_cap := 10000;
    else
        v_per_day := case
            when p_is_nil then (v_lf_val->>'nil_per_day')::numeric
            else (v_lf_val->>'non_nil_per_day')::numeric
        end;
        v_cap := coalesce(
            (v_lf_val->'caps'->>(case when p_is_nil then 'nil' else p_turnover_slab end))::numeric,
            10000
        );
    end if;

    v_raw_lf   := round(v_days * v_per_day, 2);
    v_lf_total := round(least(v_raw_lf, v_cap), 2);
    v_lf_cgst  := round(v_lf_total / 2.0, 2);
    v_lf_sgst  := round(v_lf_total - v_lf_cgst, 2);

    -- Interest rule selected by tax period effective date
    select r.rule_id, r.rule_value into v_int_rule_id, v_int_val
    from public.gst_rules r
    where r.rule_key = 'GST_INTEREST_METHOD'
      and r.status = 'verified'
      and r.effective_from <= v_period_start
      and (r.effective_to is null or r.effective_to >= v_period_start)
    order by r.effective_from desc
    limit 1;

    v_method       := coalesce(v_int_val->>'method', 'RULE_88B_NET_MINUS_CASH');
    v_rate_pct     := coalesce((v_int_val->>'annual_rate_pct')::numeric, 18.0);
    v_itc_rate_pct := coalesce((v_int_val->>'excess_itc_rate_pct')::numeric, 24.0);
    v_deduct_cash  := coalesce((v_int_val->>'deduct_cash_ledger')::boolean, true);

    if v_deduct_cash then
        v_int_base := greatest(0, coalesce(p_net_liability, 0) - coalesce(p_cash_ledger_min_bal, 0));
    else
        v_int_base := greatest(0, coalesce(p_net_liability, 0));
    end if;

    v_interest := round(v_int_base * (v_rate_pct / 100.0) * (v_days::numeric / 365.0), 2);
    v_itc_interest := round(
        greatest(0, coalesce(p_excess_itc_amount, 0))
        * (v_itc_rate_pct / 100.0)
        * (greatest(0, coalesce(p_excess_itc_days, 0))::numeric / 365.0),
        2
    );
    v_total := round(v_lf_total + v_interest + v_itc_interest, 2);

    v_steps := jsonb_build_array(
        jsonb_build_object(
            'step', 'days_delayed',
            'detail', format('Days from day after due date (%s) to %s = %s days', p_due_date, v_end_date, v_days)
        ),
        jsonb_build_object(
            'step', 'late_fee',
            'rule_id', v_lf_rule_id,
            'detail', format('%s days x INR %s/day = INR %s, capped at INR %s (CGST %s + SGST %s)',
                             v_days, v_per_day, v_raw_lf, v_cap, v_lf_cgst, v_lf_sgst)
        ),
        jsonb_build_object(
            'step', 'interest',
            'rule_id', v_int_rule_id,
            'method', v_method,
            'detail', format('%s: base INR %s x %s%% x (%s/365) = INR %s',
                             v_method, v_int_base, v_rate_pct, v_days, v_interest)
        ),
        jsonb_build_object(
            'step', 'excess_itc_interest',
            'rule_id', v_int_rule_id,
            'detail', format('Excess ITC INR %s x %s%% x (%s/365) = INR %s',
                             coalesce(p_excess_itc_amount, 0), v_itc_rate_pct, coalesce(p_excess_itc_days, 0), v_itc_interest)
        )
    );

    return jsonb_build_object(
        'is_estimate', true,
        'days_delayed', v_days,
        'late_fee', jsonb_build_object(
            'rule_id', v_lf_rule_id,
            'per_day', v_per_day,
            'cap', v_cap,
            'total', v_lf_total,
            'cgst', v_lf_cgst,
            'sgst', v_lf_sgst
        ),
        'interest', jsonb_build_object(
            'rule_id', v_int_rule_id,
            'method', v_method,
            'rate_pct', v_rate_pct,
            'excess_itc_rate_pct', v_itc_rate_pct,
            'interest_base', v_int_base,
            'amount', v_interest,
            'excess_itc_interest', v_itc_interest
        ),
        'total_exposure', v_total,
        'steps', v_steps
    );
end;
$$;

grant execute on function public.app_calculate_gst_exposure(
    text, text, date, date, numeric, numeric, boolean, text, numeric, integer
) to authenticated;

-- ---------------------------------------------------------------------
-- 3. Exposure view for overdue/pending GST compliance rows (RLS via security_invoker)
-- ---------------------------------------------------------------------
create or replace view public.v_gst_exposure
with (security_invoker = true)
as
select
    g.gst_record_id,
    g.organization_id,
    g.document_id,
    g.return_type,
    g.tax_period,
    g.due_date,
    g.filing_date,
    g.filing_status,
    g.total_tax,
    public.app_calculate_gst_exposure(
        g.return_type,
        g.tax_period,
        g.due_date,
        g.filing_date,
        g.total_tax,
        0,
        (g.total_tax = 0),
        'above_5cr',
        0,
        0
    ) as exposure
from public.gst_compliance g
where g.filing_status = 'Pending'
  and g.due_date < current_date;

grant select on public.v_gst_exposure to authenticated;

commit;

