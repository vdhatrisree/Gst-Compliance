-- Migration 10 - Phase 21 gst_state_codes, gst_rules, GSTIN checksum validator,
-- and versioned due-date calendar.
begin;

-- ---------------------------------------------------------------------
-- 1. Valid Indian GST State / UT Codes
-- ---------------------------------------------------------------------
create table if not exists public.gst_state_codes (
    state_code char(2) primary key,
    state_name varchar(80) not null
);

alter table public.gst_state_codes enable row level security;

drop policy if exists gst_state_codes_select on public.gst_state_codes;
create policy gst_state_codes_select on public.gst_state_codes
    for select to authenticated
    using (true);

insert into public.gst_state_codes (state_code, state_name) values
    ('01','Jammu & Kashmir'),('02','Himachal Pradesh'),('03','Punjab'),
    ('04','Chandigarh'),('05','Uttarakhand'),('06','Haryana'),
    ('07','Delhi'),('08','Rajasthan'),('09','Uttar Pradesh'),
    ('10','Bihar'),('11','Sikkim'),('12','Arunachal Pradesh'),
    ('13','Nagaland'),('14','Manipur'),('15','Mizoram'),
    ('16','Tripura'),('17','Meghalaya'),('18','Assam'),
    ('19','West Bengal'),('20','Jharkhand'),('21','Odisha'),
    ('22','Chhattisgarh'),('23','Madhya Pradesh'),('24','Gujarat'),
    ('26','Dadra & Nagar Haveli and Daman & Diu'),('27','Maharashtra'),
    ('28','Andhra Pradesh (Old)'),('29','Karnataka'),('30','Goa'),
    ('31','Lakshadweep'),('32','Kerala'),('33','Tamil Nadu'),
    ('34','Puducherry'),('35','Andaman & Nicobar Islands'),('36','Telangana'),
    ('37','Andhra Pradesh'),('38','Ladakh'),('97','Other Territory')
on conflict (state_code) do update set state_name = excluded.state_name;

-- ---------------------------------------------------------------------
-- 2. Versioned gst_rules table (Admin-only writes, audited to audit_logs)
-- ---------------------------------------------------------------------
create table if not exists public.gst_rules (
    rule_id          varchar(32) primary key,
    rule_key         varchar(60) not null,
    rule_value       jsonb not null,
    effective_from   date not null,
    effective_to     date,
    source_reference text not null,
    verified_date    date,
    status           varchar(16) not null default 'draft'
        check (status in ('draft', 'verified')),
    updated_at       timestamptz not null default now()
);

create index if not exists idx_gst_rules_key_eff
    on public.gst_rules(rule_key, effective_from desc);

alter table public.gst_rules enable row level security;

drop policy if exists gst_rules_select on public.gst_rules;
drop policy if exists gst_rules_admin_write on public.gst_rules;

create policy gst_rules_select on public.gst_rules
    for select to authenticated
    using (true);

create policy gst_rules_admin_write on public.gst_rules
    for all to authenticated
    using (public.app_current_role()::text = 'Admin')
    with check (public.app_current_role()::text = 'Admin');

-- Audit trigger for gst_rules changes
create or replace function public.trg_audit_gst_rules()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
    v_user text := public.app_current_user_id()::text;
    v_org  text := coalesce(public.app_current_org_id()::text, 'ORG001');
    v_key  text := coalesce(new.rule_key, old.rule_key);
    v_id   text := coalesce(new.rule_id, old.rule_id);
begin
    perform public.app_append_audit_log(
        v_user,
        v_org,
        null,
        'GST_RULE_' || tg_op,
        'ALLOWED',
        left('rule=' || v_id || ' key=' || v_key || ' status=' || coalesce(new.status, old.status), 250)
    );
    return coalesce(new, old);
end;
$$;

drop trigger if exists trg_gst_rules_audit on public.gst_rules;
create trigger trg_gst_rules_audit
    after insert or update or delete on public.gst_rules
    for each row execute function public.trg_audit_gst_rules();

-- Seed baseline GST due-date rules
insert into public.gst_rules
    (rule_id, rule_key, rule_value, effective_from, effective_to, source_reference, verified_date, status)
values
    ('RULE_GSTR1_M_V1', 'GSTR1_MONTHLY_DUE',
     '{"day_of_month": 11, "month_offset": 1}'::jsonb,
     '2017-07-01', null, 'CGST Rules Rule 59 / Notification 83/2020', '2026-12-22', 'verified'),
    ('RULE_GSTR1_Q_V1', 'GSTR1_QRMP_DUE',
     '{"day_of_month": 13, "month_offset": 1}'::jsonb,
     '2021-01-01', null, 'QRMP Scheme Notification 84/2020-CT', '2026-12-22', 'verified'),
    ('RULE_GSTR3B_M_V1', 'GSTR3B_MONTHLY_DUE',
     '{"day_of_month": 20, "month_offset": 1}'::jsonb,
     '2017-07-01', null, 'CGST Rule 61(5)', '2026-12-22', 'verified'),
    ('RULE_GSTR3B_Q_V1', 'GSTR3B_QRMP_DUE',
     '{"day_of_month": 22, "month_offset": 1}'::jsonb,
     '2021-01-01', null, 'QRMP Scheme Notification 84/2020-CT (Category X states)', '2026-12-22', 'verified')
on conflict (rule_id) do update
    set rule_value = excluded.rule_value,
        status     = excluded.status;

-- ---------------------------------------------------------------------
-- 3. Official Base-36 GSTIN Checksum Validator in SQL
-- ---------------------------------------------------------------------
create or replace function public.app_gstin_checksum_char(p_first14 text)
returns char(1)
language plpgsql
immutable
set search_path = public
as $$
declare
    v_chars constant text := '0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ';
    v_total integer := 0;
    v_code  integer;
    v_fac   integer;
    v_prod  integer;
    v_chk   integer;
    i       integer;
begin
    if p_first14 is null or length(p_first14) <> 14 then
        return null;
    end if;

    for i in 1..14 loop
        v_code := position(substr(upper(p_first14), i, 1) in v_chars) - 1;
        if v_code < 0 then
            return null;
        end if;
        v_fac := case when (i - 1) % 2 = 0 then 1 else 2 end;
        v_prod := v_code * v_fac;
        v_total := v_total + (v_prod / 36) + (v_prod % 36);
    end loop;

    v_chk := (36 - (v_total % 36)) % 36;
    return substr(v_chars, v_chk + 1, 1);
end;
$$;

create or replace function public.app_is_valid_gstin(p_gstin text)
returns boolean
language plpgsql
stable
set search_path = public
as $$
declare
    v_g text := upper(trim(coalesce(p_gstin, '')));
begin
    if length(v_g) <> 15 then
        return false;
    end if;
    if v_g !~ '^[0-9]{2}[A-Z]{5}[0-9]{4}[A-Z][1-9A-Z]Z[0-9A-Z]$' then
        return false;
    end if;
    if not exists (
        select 1 from public.gst_state_codes s where s.state_code = substr(v_g, 1, 2)
    ) then
        return false;
    end if;
    return substr(v_g, 15, 1) = public.app_gstin_checksum_char(substr(v_g, 1, 14));
end;
$$;

grant execute on function public.app_gstin_checksum_char(text) to authenticated;
grant execute on function public.app_is_valid_gstin(text) to authenticated;

-- Replace format-only checks with checksum-validated NOT VALID constraints
alter table public.organizations drop constraint if exists organizations_gstin_format_check;
alter table public.organizations drop constraint if exists organizations_gstin_checksum_check;
alter table public.organizations
    add constraint organizations_gstin_checksum_check
    check (public.app_is_valid_gstin(gstin)) not valid;

alter table public.gst_compliance drop constraint if exists gst_compliance_gstin_format_check;
alter table public.gst_compliance drop constraint if exists gst_compliance_gstin_checksum_check;
alter table public.gst_compliance
    add constraint gst_compliance_gstin_checksum_check
    check (public.app_is_valid_gstin(gstin)) not valid;

-- ---------------------------------------------------------------------
-- 4. Versioned Due-Date Calculator driven by gst_rules
-- ---------------------------------------------------------------------
create or replace function public.app_compute_gst_due_date(
    p_return_type text,
    p_tax_period  text,
    p_filer_type  text default 'MONTHLY'
)
returns date
language plpgsql
stable
set search_path = public
as $$
declare
    v_period_start date := public.app_period_start(p_tax_period);
    v_rule_key     text;
    v_rule         jsonb;
    v_day          integer;
    v_offset       integer;
begin
    if v_period_start is null then
        raise exception 'Invalid tax_period: %', p_tax_period;
    end if;

    v_rule_key := case
        when upper(p_return_type) = 'GSTR-1' and upper(p_filer_type) = 'QRMP' then 'GSTR1_QRMP_DUE'
        when upper(p_return_type) = 'GSTR-1' then 'GSTR1_MONTHLY_DUE'
        when upper(p_return_type) = 'GSTR-3B' and upper(p_filer_type) = 'QRMP' then 'GSTR3B_QRMP_DUE'
        when upper(p_return_type) = 'GSTR-3B' then 'GSTR3B_MONTHLY_DUE'
        else null
    end;

    if v_rule_key is null then
        raise exception 'Unsupported return_type/filer_type: % / %', p_return_type, p_filer_type;
    end if;

    select r.rule_value into v_rule
    from public.gst_rules r
    where r.rule_key = v_rule_key
      and r.status = 'verified'
      and r.effective_from <= v_period_start
      and (r.effective_to is null or r.effective_to >= v_period_start)
    order by r.effective_from desc
    limit 1;

    if v_rule is null then
        raise exception 'No verified rule found for % on %', v_rule_key, v_period_start;
    end if;

    v_day    := (v_rule->>'day_of_month')::integer;
    v_offset := coalesce((v_rule->>'month_offset')::integer, 1);

    return (v_period_start + make_interval(months => v_offset, days => v_day - 1))::date;
end;
$$;

grant execute on function public.app_compute_gst_due_date(text, text, text) to authenticated;

commit;

