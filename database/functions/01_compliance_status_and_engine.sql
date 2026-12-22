-- Phase 5 - Single source of truth for expiry_date, computed compliance status,
-- escalation levels, and compliance check engine.
--
-- Single Source of Truth Decision for expiry_date:
--   * Licenses: licenses.expiry_date is authoritative. Updating licenses.expiry_date
--     syncs documents.expiry_date and any open (non-Completed) renewals.expiry_date.
--   * Non-license documents (renewal_required = true): documents.expiry_date is authoritative.
--   * GST returns: gst_compliance.due_date is authoritative.
begin;

-- ---------------------------------------------------------------------
-- 1. Sync trigger: licenses.expiry_date -> documents & open renewals
-- ---------------------------------------------------------------------
create or replace function public.sync_license_expiry_date()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
    if new.expiry_date is distinct from old.expiry_date then
        update public.documents
        set expiry_date = new.expiry_date
        where document_id = new.document_id
          and expiry_date is distinct from new.expiry_date;

        update public.renewals
        set expiry_date = new.expiry_date
        where document_id = new.document_id
          and renewal_status <> 'Completed'
          and expiry_date is distinct from new.expiry_date;
    end if;
    return new;
end;
$$;

drop trigger if exists trg_sync_license_expiry on public.licenses;
create trigger trg_sync_license_expiry
    after update of expiry_date on public.licenses
    for each row execute function public.sync_license_expiry_date();

-- ---------------------------------------------------------------------
-- 2. Computed status & escalation helpers
-- ---------------------------------------------------------------------
create or replace function public.app_compute_compliance_status(
    p_target_date  date,
    p_grace_days   integer,
    p_is_completed boolean,
    p_window_days  integer default 60
)
returns text
language plpgsql
stable
set search_path = public
as $$
declare
    v_days_left integer;
begin
    if coalesce(p_is_completed, false) or p_target_date is null then
        return 'valid';
    end if;

    v_days_left := p_target_date - current_date;

    if v_days_left < -greatest(coalesce(p_grace_days, 0), 0) then
        return 'overdue';
    elsif v_days_left < 0 then
        return 'expired';
    elsif v_days_left <= greatest(coalesce(p_window_days, 60), 0) then
        return 'expiring soon';
    end if;

    return 'valid';
end;
$$;

create or replace function public.app_compute_escalation_level(
    p_target_date date,
    p_grace_days  integer
)
returns smallint
language plpgsql
stable
set search_path = public
as $$
declare
    v_overdue_days integer;
    v_grace        integer := greatest(coalesce(p_grace_days, 0), 0);
begin
    if p_target_date is null or current_date <= p_target_date then
        return 0;
    end if;

    v_overdue_days := current_date - p_target_date;

    if v_overdue_days <= v_grace then
        return 1; -- expired, within grace period
    elsif v_overdue_days <= v_grace + 30 then
        return 2; -- past grace period (1-30 days)
    else
        return 3; -- severely overdue (>30 days past grace)
    end if;
end;
$$;

-- ---------------------------------------------------------------------
-- 3. Unified status view (security_invoker = true respects RLS)
-- ---------------------------------------------------------------------
create or replace view public.v_compliance_status
with (security_invoker = true)
as
select
    'license'::text as source_type,
    l.license_id    as record_id,
    l.organization_id,
    l.document_id,
    l.license_type || ' (' || l.license_number || ')' as label,
    l.expiry_date   as target_date,
    coalesce(l.grace_period, 0) as grace_period,
    (l.expiry_date - current_date) as days_remaining,
    public.app_compute_compliance_status(
        l.expiry_date,
        coalesce(l.grace_period, 0),
        false,
        60
    ) as computed_status,
    public.app_compute_escalation_level(l.expiry_date, coalesce(l.grace_period, 0)) as escalation_level
from public.licenses l

union all

select
    'renewal'::text as source_type,
    r.renewal_id    as record_id,
    r.organization_id,
    r.document_id,
    r.compliance_type as label,
    r.expiry_date   as target_date,
    r.grace_period::integer as grace_period,
    (r.expiry_date - current_date) as days_remaining,
    public.app_compute_compliance_status(
        r.expiry_date,
        r.grace_period::integer,
        (r.renewal_status = 'Completed'),
        r.reminder_1_days::integer
    ) as computed_status,
    public.app_compute_escalation_level(r.expiry_date, r.grace_period::integer) as escalation_level
from public.renewals r

union all

select
    'gst'::text     as source_type,
    g.gst_record_id as record_id,
    g.organization_id,
    g.document_id,
    g.return_type || ' · ' || g.tax_period as label,
    g.due_date      as target_date,
    0               as grace_period,
    (g.due_date - current_date) as days_remaining,
    public.app_compute_compliance_status(
        g.due_date,
        0,
        (g.filing_status in ('Filed', 'Late Filed')),
        7
    ) as computed_status,
    case
        when g.filing_status in ('Filed', 'Late Filed') then 0::smallint
        else public.app_compute_escalation_level(g.due_date, 0)
    end as escalation_level
from public.gst_compliance g;

grant select on public.v_compliance_status to authenticated;

-- ---------------------------------------------------------------------
-- 4. Processing engine: create renewals, update escalations, queue alerts
-- ---------------------------------------------------------------------
create or replace function public.run_compliance_check()
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
    v_renewals_created     integer := 0;
    v_renewals_escalated   integer := 0;
    v_notifications_queued integer := 0;
    v_rec                  record;
    v_days_left            integer;
    v_alert_type           text;
    v_channel              text;
    v_new_esc              smallint;
    v_notif_id             text;
    v_ren_id               text;
begin
    -- 4a. Create renewal rows for licenses within 60 days of expiry lacking an open renewal
    for v_rec in
        select l.document_id, l.organization_id, l.expiry_date,
               coalesce(l.grace_period, 15) as grace_period,
               l.responsible_user
        from public.licenses l
        where l.renewal_required = true
          and l.expiry_date <= current_date + 60
          and not exists (
              select 1 from public.renewals r
              where r.document_id = l.document_id
                and r.renewal_status <> 'Completed'
          )
    loop
        v_ren_id := 'REN' || substr(md5(v_rec.document_id || v_rec.expiry_date::text), 1, 7);
        insert into public.renewals (
            renewal_id, document_id, organization_id, compliance_type,
            expiry_date, reminder_1_days, reminder_2_days, reminder_3_days,
            grace_period, responsible_user, approval_status, renewal_status,
            escalation_level
        )
        values (
            v_ren_id, v_rec.document_id, v_rec.organization_id, 'License Renewal',
            v_rec.expiry_date, 60, 30, 7,
            v_rec.grace_period::smallint, v_rec.responsible_user,
            'Pending',
            case when v_rec.expiry_date < current_date then 'Overdue' else 'Not Started' end,
            public.app_compute_escalation_level(v_rec.expiry_date, v_rec.grace_period)
        )
        on conflict (renewal_id) do nothing;

        if found then
            v_renewals_created := v_renewals_created + 1;
        end if;
    end loop;

    -- 4b. Update escalation levels & overdue status, and queue reminder/overdue notifications
    for v_rec in
        select r.*
        from public.renewals r
        where r.renewal_status <> 'Completed'
    loop
        v_days_left := v_rec.expiry_date - current_date;
        v_new_esc   := public.app_compute_escalation_level(v_rec.expiry_date, v_rec.grace_period::integer);

        if v_new_esc is distinct from v_rec.escalation_level
           or (v_days_left < 0 and v_rec.renewal_status in ('Not Started', 'In Progress')) then
            update public.renewals
            set escalation_level = v_new_esc,
                renewal_status = case
                    when v_days_left < 0 and renewal_status in ('Not Started', 'In Progress')
                        then 'Overdue'
                    else renewal_status
                end
            where renewal_id = v_rec.renewal_id;
            v_renewals_escalated := v_renewals_escalated + 1;
        end if;

        v_alert_type := null;
        v_channel    := 'In-app';

        if v_days_left < 0 then
            v_alert_type := 'Overdue Alert';
            v_channel    := 'Email + In-app';
        elsif v_days_left <= v_rec.reminder_3_days then
            v_alert_type := '7-Day Reminder';
            v_channel    := 'Email + In-app';
        elsif v_days_left <= v_rec.reminder_2_days then
            v_alert_type := '30-Day Reminder';
            v_channel    := 'Email + In-app';
        elsif v_days_left <= v_rec.reminder_1_days then
            v_alert_type := '60-Day Reminder';
            v_channel    := 'In-app';
        end if;

        if v_alert_type is not null and not exists (
            select 1 from public.notifications n
            where n.renewal_id = v_rec.renewal_id
              and n.alert_type = v_alert_type
              and n.escalation_level = v_new_esc
        ) then
            v_notif_id := 'NTF' || substr(
                md5(v_rec.renewal_id || v_alert_type || v_new_esc::text), 1, 7
            );
            insert into public.notifications (
                notification_id, renewal_id, recipient_user_id,
                alert_type, generated_at, channel, status, escalation_level
            )
            values (
                v_notif_id, v_rec.renewal_id, v_rec.responsible_user,
                v_alert_type, now(), v_channel, 'Pending', v_new_esc
            )
            on conflict (notification_id) do nothing;

            if found then
                v_notifications_queued := v_notifications_queued + 1;
            end if;
        end if;
    end loop;

    return jsonb_build_object(
        'checked_at', now(),
        'renewals_created', v_renewals_created,
        'renewals_escalated', v_renewals_escalated,
        'notifications_queued', v_notifications_queued
    );
end;
$$;

revoke all on function public.run_compliance_check() from public, anon, authenticated;
grant execute on function public.run_compliance_check() to service_role;

commit;

