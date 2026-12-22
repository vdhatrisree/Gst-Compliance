-- Migration 12 - Phase 23 GSTR-2B & GSTR-3B Reconciliation Tables, RLS & ITC Time-Limit Rule
begin;

-- 1. Seed ITC claiming time-limit rule (Sec 16(4) CGST Act: Nov 30 of next FY)
insert into public.gst_rules
    (rule_id, rule_key, rule_value, effective_from, effective_to, source_reference, verified_date, status)
values
    ('RULE_ITC_TIMELIMIT_V1', 'ITC_TIME_LIMIT',
     '{"cutoff_month": 11, "cutoff_day": 30}'::jsonb,
     '2022-10-01', null, 'CGST Sec 16(4) Finance Act 2022 (Nov 30 of following FY)', '2026-12-22', 'verified')
on conflict (rule_id) do update
    set rule_value = excluded.rule_value,
        status     = excluded.status;

-- 2. Purchase Invoices (Books)
create table if not exists public.purchase_invoices (
    invoice_id     varchar(32) primary key,
    organization_id varchar not null references public.organizations(organization_id) on delete cascade,
    supplier_gstin char(15) not null,
    invoice_number varchar(64) not null,
    invoice_date   date not null,
    tax_period     varchar(32) not null,
    taxable_value  numeric(14, 2) not null,
    cgst           numeric(14, 2) not null default 0,
    sgst           numeric(14, 2) not null default 0,
    igst           numeric(14, 2) not null default 0,
    total_tax      numeric(14, 2) not null,
    itc_claimed    numeric(14, 2) not null,
    source_hash    char(64),
    created_at     timestamptz not null default now()
);

-- 3. GSTR-2B Entries (with IMS action & draft-change warning)
create table if not exists public.gstr2b_entries (
    entry_id                varchar(32) primary key,
    organization_id         varchar not null references public.organizations(organization_id) on delete cascade,
    supplier_gstin          char(15) not null,
    invoice_number          varchar(64) not null,
    invoice_date            date not null,
    return_period           varchar(32) not null,
    taxable_value           numeric(14, 2) not null,
    cgst                    numeric(14, 2) not null default 0,
    sgst                    numeric(14, 2) not null default 0,
    igst                    numeric(14, 2) not null default 0,
    total_tax               numeric(14, 2) not null,
    itc_available           numeric(14, 2) not null,
    ims_action              varchar(16) not null default 'NO_ACTION'
        check (ims_action in ('ACCEPTED', 'REJECTED', 'PENDING', 'NO_ACTION')),
    ims_changed_after_draft boolean not null default false,
    source_hash             char(64),
    created_at              timestamptz not null default now()
);

-- 4. GSTR-3B ITC Summary
create table if not exists public.gstr3b_itc_summary (
    summary_id        varchar(32) primary key,
    organization_id   varchar not null references public.organizations(organization_id) on delete cascade,
    tax_period        varchar(32) not null,
    claimed_cgst      numeric(14, 2) not null default 0,
    claimed_sgst      numeric(14, 2) not null default 0,
    claimed_igst      numeric(14, 2) not null default 0,
    total_itc_claimed numeric(14, 2) not null,
    created_at        timestamptz not null default now()
);

-- 5. Reconciliation Runs & Results
create table if not exists public.reconciliation_runs (
    run_id                varchar(32) primary key,
    organization_id       varchar not null references public.organizations(organization_id) on delete cascade,
    tax_period            varchar(32) not null,
    tolerance_inr         numeric(10, 2) not null default 1.00,
    total_2b_eligible_itc numeric(14, 2) not null default 0,
    total_3b_claimed_itc  numeric(14, 2) not null default 0,
    itc_at_risk           numeric(14, 2) not null default 0,
    summary_counts        jsonb not null default '{}'::jsonb,
    created_by            varchar references public.users(user_id) on delete set null,
    created_at            timestamptz not null default now()
);

create table if not exists public.reconciliation_results (
    result_id           varchar(32) primary key,
    run_id              varchar(32) not null references public.reconciliation_runs(run_id) on delete cascade,
    organization_id     varchar not null references public.organizations(organization_id) on delete cascade,
    purchase_invoice_id varchar(32) references public.purchase_invoices(invoice_id) on delete set null,
    gstr2b_entry_id     varchar(32) references public.gstr2b_entries(entry_id) on delete set null,
    category            varchar(24) not null
        check (category in ('matched', 'amount_mismatch', 'in_2b_only', 'in_books_only', 'duplicate', 'wrong_period')),
    itc_at_risk         numeric(14, 2) not null default 0,
    ims_warning         text,
    time_limit_warning  text,
    details             text,
    created_at          timestamptz not null default now()
);

-- 6. Enable RLS on all 5 tables (org-scoped + role checks matching documents pattern)
do $$
declare t text; p record;
begin
    foreach t in array array[
        'purchase_invoices', 'gstr2b_entries', 'gstr3b_itc_summary',
        'reconciliation_runs', 'reconciliation_results'
    ]
    loop
        execute format('alter table public.%I enable row level security', t);
        for p in select policyname from pg_policies where schemaname = 'public' and tablename = t
        loop
            execute format('drop policy %I on public.%I', p.policyname, t);
        end loop;

        execute format($f$
            create policy %1$s_select on public.%1$I for select to authenticated
            using (organization_id = public.app_current_org_id()::text
                   and coalesce((public.app_decide('READ', 'GST Return', 'Internal',
                       organization_id, public.app_current_user_id()::text, null)->>'allowed')::boolean, false))$f$, t);

        execute format($f$
            create policy %1$s_insert on public.%1$I for insert to authenticated
            with check (organization_id = public.app_current_org_id()::text
                        and coalesce((public.app_decide('UPLOAD', 'GST Return', 'Internal',
                            organization_id, public.app_current_user_id()::text, null)->>'allowed')::boolean, false))$f$, t);

        execute format($f$
            create policy %1$s_delete on public.%1$I for delete to authenticated
            using (organization_id = public.app_current_org_id()::text
                   and coalesce((public.app_decide('DELETE', 'GST Return', 'Internal',
                       organization_id, public.app_current_user_id()::text, null)->>'allowed')::boolean, false))$f$, t);
    end loop;
end
$$;

-- 7. Audit logger for reconciliation runs
create or replace function public.app_log_reconciliation_run(
    p_run_id      text,
    p_itc_at_risk numeric
)
returns text
language plpgsql
security definer
set search_path = public
as $$
declare
    v_user text := public.app_current_user_id()::text;
    v_org  text := public.app_current_org_id()::text;
begin
    return public.app_append_audit_log(
        v_user,
        v_org,
        null,
        'RECONCILE_2B_3B',
        'ALLOWED',
        left('run=' || p_run_id || ' itc_at_risk=INR ' || coalesce(p_itc_at_risk, 0)::text, 250)
    );
end;
$$;

revoke all on function public.app_log_reconciliation_run(text, numeric) from public, anon;
grant execute on function public.app_log_reconciliation_run(text, numeric) to authenticated, service_role;

commit;

