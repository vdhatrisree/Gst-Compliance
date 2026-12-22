-- Functions 07 - Phase 19 Fixed Parameterized Assistant Tools (SECURITY INVOKER -> RLS enforced)
begin;

-- 1. Upcoming expiries within p_days (default 60)
create or replace function public.app_tool_upcoming_expiries(
    p_days integer default 60
)
returns table (
    source_type      text,
    record_id        varchar,
    document_id      varchar,
    document_name    varchar,
    label            text,
    expiry_date      date,
    days_remaining   integer,
    computed_status  text
)
language sql
stable
security invoker
set search_path = public
as $$
    select
        v.source_type,
        v.record_id,
        v.document_id,
        d.document_name,
        v.label,
        v.target_date as expiry_date,
        v.days_remaining,
        v.computed_status
    from public.v_compliance_status v
    join public.documents d on d.document_id = v.document_id
    where v.source_type in ('license', 'renewal')
      and v.days_remaining between 0 and greatest(coalesce(p_days, 60), 1)
    order by v.days_remaining asc;
$$;

grant execute on function public.app_tool_upcoming_expiries(integer) to authenticated;

-- 2. Overdue filings & renewals with deterministic late-fee estimate
create or replace function public.app_tool_overdue_filings()
returns table (
    source_type        text,
    record_id          varchar,
    document_id        varchar,
    document_name      varchar,
    label              text,
    due_or_expiry_date date,
    days_overdue       integer,
    estimated_late_fee numeric
)
language sql
stable
security invoker
set search_path = public
as $$
    select
        v.source_type,
        v.record_id,
        v.document_id,
        d.document_name,
        v.label,
        v.target_date as due_or_expiry_date,
        abs(v.days_remaining) as days_overdue,
        case
            when v.source_type = 'gst' then least(abs(v.days_remaining) * 50, 10000)::numeric
            else 0::numeric
        end as estimated_late_fee
    from public.v_compliance_status v
    join public.documents d on d.document_id = v.document_id
    where v.days_remaining < 0
      and v.computed_status in ('expired', 'overdue')
    order by days_overdue desc;
$$;

grant execute on function public.app_tool_overdue_filings() to authenticated;

-- 3. Tax totals by financial year and return type
create or replace function public.app_tool_tax_totals(
    p_financial_year text default null
)
returns table (
    financial_year varchar,
    return_type    varchar,
    record_count   bigint,
    taxable_value  numeric,
    cgst           numeric,
    sgst           numeric,
    igst           numeric,
    total_tax      numeric
)
language sql
stable
security invoker
set search_path = public
as $$
    select
        g.financial_year,
        g.return_type,
        count(*) as record_count,
        coalesce(sum(g.taxable_value), 0) as taxable_value,
        coalesce(sum(g.cgst), 0) as cgst,
        coalesce(sum(g.sgst), 0) as sgst,
        coalesce(sum(g.igst), 0) as igst,
        coalesce(sum(g.total_tax), 0) as total_tax
    from public.gst_compliance g
    where p_financial_year is null or g.financial_year = p_financial_year
    group by g.financial_year, g.return_type
    order by g.financial_year desc, g.return_type asc;
$$;

grant execute on function public.app_tool_tax_totals(text) to authenticated;

-- 4. Renewal status summary
create or replace function public.app_tool_renewal_status()
returns table (
    renewal_id       varchar,
    document_id      varchar,
    document_name    varchar,
    compliance_type  varchar,
    expiry_date      date,
    approval_status  varchar,
    renewal_status   varchar,
    escalation_level smallint
)
language sql
stable
security invoker
set search_path = public
as $$
    select
        r.renewal_id,
        r.document_id,
        d.document_name,
        r.compliance_type,
        r.expiry_date,
        r.approval_status,
        r.renewal_status,
        r.escalation_level
    from public.renewals r
    join public.documents d on d.document_id = r.document_id
    order by r.expiry_date asc;
$$;

grant execute on function public.app_tool_renewal_status() to authenticated;

commit;

