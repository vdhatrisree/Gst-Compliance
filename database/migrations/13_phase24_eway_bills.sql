-- Migration 13 - Phase 24 E-Way Bill Tracking, State Thresholds, Validity & Alerts
begin;

-- 1. Seed E-Way Bill validity & extension rules in gst_rules
insert into public.gst_rules
    (rule_id, rule_key, rule_value, effective_from, effective_to, source_reference, verified_date, status)
values
    ('RULE_EWB_VALIDITY_V1', 'EWAY_VALIDITY_RULES',
     '{
       "normal_km_per_day": 200,
       "odc_km_per_day": 20,
       "extension_window_hours": 8,
       "max_doc_age_days": 180,
       "central_threshold_inr": 50000
     }'::jsonb,
     '2021-01-01', null, 'CGST Rule 138(10) (200 km/day Normal, 20 km/day ODC)', '2026-12-22', 'verified')
on conflict (rule_id) do update
    set rule_value = excluded.rule_value,
        status     = excluded.status;

-- 2. State-level intrastate E-Way Bill thresholds
create table if not exists public.eway_state_thresholds (
    state_code             char(2) primary key references public.gst_state_codes(state_code),
    intrastate_threshold   numeric(12, 2) not null default 50000,
    notes                  text
);

alter table public.eway_state_thresholds enable row level security;
drop policy if exists eway_state_thresholds_select on public.eway_state_thresholds;
create policy eway_state_thresholds_select on public.eway_state_thresholds
    for select to authenticated using (true);

insert into public.eway_state_thresholds (state_code, intrastate_threshold, notes) values
    ('07', 100000, 'Delhi intrastate threshold INR 1,00,000'),
    ('27', 100000, 'Maharashtra intrastate threshold INR 1,00,000'),
    ('29', 50000,  'Karnataka intrastate threshold INR 50,000'),
    ('33', 100000, 'Tamil Nadu intrastate threshold INR 1,00,000')
on conflict (state_code) do update
    set intrastate_threshold = excluded.intrastate_threshold,
        notes = excluded.notes;

-- 3. E-Way Bills table
create table if not exists public.eway_bills (
    eway_bill_id        varchar(24) primary key,
    ewb_number          varchar(20) not null unique,
    organization_id     varchar not null references public.organizations(organization_id) on delete cascade,
    document_id         varchar references public.documents(document_id) on delete set null,
    purchase_invoice_id varchar(32) references public.purchase_invoices(invoice_id) on delete set null,
    from_state          char(2) not null references public.gst_state_codes(state_code),
    to_state            char(2) not null references public.gst_state_codes(state_code),
    consignment_value   numeric(14, 2) not null,
    distance_km         integer not null check (distance_km > 0),
    cargo_type          varchar(20) not null default 'Normal'
        check (cargo_type in ('Normal', 'Over-Dimensional')),
    generated_at        timestamptz not null default now(),
    valid_until         timestamptz not null,
    vehicle_number      varchar(20),
    status              varchar(20) not null default 'Active'
        check (status in ('Active', 'In Transit', 'Delivered', 'Expired', 'Cancelled')),
    extension_history   jsonb not null default '[]'::jsonb,
    created_at          timestamptz not null default now()
);

create index if not exists idx_eway_bills_org_valid
    on public.eway_bills(organization_id, valid_until);

alter table public.eway_bills enable row level security;

drop policy if exists eway_bills_select on public.eway_bills;
drop policy if exists eway_bills_insert on public.eway_bills;
drop policy if exists eway_bills_update on public.eway_bills;
drop policy if exists eway_bills_delete on public.eway_bills;

create policy eway_bills_select on public.eway_bills
    for select to authenticated
    using (organization_id = public.app_current_org_id()::text
           and coalesce((public.app_decide('READ', 'GST Return', 'Internal',
               organization_id, public.app_current_user_id()::text, null)->>'allowed')::boolean, false));

create policy eway_bills_insert on public.eway_bills
    for insert to authenticated
    with check (organization_id = public.app_current_org_id()::text
                and coalesce((public.app_decide('UPLOAD', 'GST Return', 'Internal',
                    organization_id, public.app_current_user_id()::text, null)->>'allowed')::boolean, false));

create policy eway_bills_update on public.eway_bills
    for update to authenticated
    using (organization_id = public.app_current_org_id()::text
           and coalesce((public.app_decide('UPLOAD', 'GST Return', 'Internal',
               organization_id, public.app_current_user_id()::text, null)->>'allowed')::boolean, false));

create policy eway_bills_delete on public.eway_bills
    for delete to authenticated
    using (organization_id = public.app_current_org_id()::text
           and coalesce((public.app_decide('DELETE', 'GST Return', 'Internal',
               organization_id, public.app_current_user_id()::text, null)->>'allowed')::boolean, false));

-- 4. Validity calculator (Normal: 200 km/day, ODC: 20 km/day, ending at midnight)
create or replace function public.app_compute_eway_validity(
    p_generated_at timestamptz,
    p_distance_km  integer,
    p_cargo_type   text default 'Normal'
)
returns jsonb
language plpgsql
stable
set search_path = public
as $$
declare
    v_rule       jsonb;
    v_km_per_day integer;
    v_days       integer;
    v_valid_end  timestamptz;
begin
    select r.rule_value into v_rule
    from public.gst_rules r
    where r.rule_key = 'EWAY_VALIDITY_RULES'
      and r.status = 'verified'
      and r.effective_from <= p_generated_at::date
      and (r.effective_to is null or r.effective_to >= p_generated_at::date)
    order by r.effective_from desc
    limit 1;

    if p_cargo_type = 'Over-Dimensional' then
        v_km_per_day := coalesce((v_rule->>'odc_km_per_day')::integer, 20);
    else
        v_km_per_day := coalesce((v_rule->>'normal_km_per_day')::integer, 200);
    end if;

    v_days := greatest(1, ceil(p_distance_km::numeric / v_km_per_day::numeric)::integer);
    -- Each validity day ends at 23:59:59 of the target day
    v_valid_end := date_trunc('day', p_generated_at)
                   + make_interval(days => v_days)
                   - interval '1 second';

    return jsonb_build_object(
        'days_valid', v_days,
        'km_per_day', v_km_per_day,
        'valid_until', v_valid_end
    );
end;
$$;

-- 5. Applicability check (central 50,000 vs state intrastate threshold)
create or replace function public.app_check_eway_required(
    p_from_state        char(2),
    p_to_state          char(2),
    p_consignment_value numeric
)
returns jsonb
language plpgsql
stable
set search_path = public
as $$
declare
    v_threshold numeric := 50000;
    v_scope     text := 'Inter-state (Central)';
begin
    if p_from_state = p_to_state then
        v_scope := 'Intra-state (' || p_from_state || ')';
        select coalesce(t.intrastate_threshold, 50000) into v_threshold
        from public.eway_state_thresholds t
        where t.state_code = p_from_state;
        v_threshold := coalesce(v_threshold, 50000);
    end if;

    return jsonb_build_object(
        'required', (p_consignment_value >= v_threshold),
        'threshold_inr', v_threshold,
        'scope', v_scope
    );
end;
$$;

-- 6. E-Way Bill Expiry & Extension-Window Alert Evaluator
create or replace function public.app_check_eway_alerts(
    p_warn_hours integer default 8
)
returns table (
    eway_bill_id   varchar,
    ewb_number     varchar,
    alert_type     text,
    valid_until    timestamptz,
    hours_left     numeric
)
language sql
stable
security invoker
set search_path = public
as $$
    select
        e.eway_bill_id,
        e.ewb_number,
        case
            when e.valid_until < now() and e.status = 'In Transit' then 'expired_in_transit'
            when e.valid_until < now() and now() - e.valid_until <= interval '8 hours' then 'extension_window_closing'
            when e.valid_until >= now() and e.valid_until - now() <= make_interval(hours => greatest(coalesce(p_warn_hours, 8), 1)) then 'expiring_soon'
            else 'ok'
        end as alert_type,
        e.valid_until,
        round(extract(epoch from (e.valid_until - now())) / 3600.0, 2) as hours_left
    from public.eway_bills e
    where e.status in ('Active', 'In Transit')
      and (
          e.valid_until < now()
          or e.valid_until - now() <= make_interval(hours => greatest(coalesce(p_warn_hours, 8), 1))
      )
    order by e.valid_until asc;
$$;

grant execute on function public.app_compute_eway_validity(timestamptz, integer, text) to authenticated;
grant execute on function public.app_check_eway_required(char, char, numeric) to authenticated;
grant execute on function public.app_check_eway_alerts(integer) to authenticated;

commit;

