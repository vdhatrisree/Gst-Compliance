-- Functions 09 - Auto-create renewals & instant notifications for renewable documents
-- 1. Updates run_compliance_check() to also scan public.documents (renewal_required = true)
-- 2. Adds an AFTER INSERT OR UPDATE trigger on public.documents so uploading/updating
--    a renewable document expiring within 60 days (or overdue) immediately creates
--    its renewal + notification row (triggering Supabase Realtime right away).
begin;

-- Helper: create renewal + due notification for a single renewable document
create or replace function public.app_sync_document_renewal_and_notify(p_document_id text)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
    v_doc        record;
    v_ren_id     text;
    v_ren        record;
    v_days_left  integer;
    v_esc        smallint;
    v_alert_type text;
    v_channel    text;
    v_notif_id   text;
begin
    select * into v_doc
    from public.documents
    where document_id = p_document_id;

    if not found
       or not coalesce(v_doc.renewal_required, false)
       or v_doc.expiry_date is null
       or v_doc.expiry_date > current_date + 60 then
        return;
    end if;

    -- Ensure an open renewal exists for this document
    select * into v_ren
    from public.renewals
    where document_id = v_doc.document_id
      and renewal_status <> 'Completed'
    limit 1;

    if not found then
        v_ren_id := 'RN' || substr(md5(v_doc.document_id || v_doc.expiry_date::text), 1, 8);
        insert into public.renewals (
            renewal_id, document_id, organization_id, compliance_type,
            expiry_date, reminder_1_days, reminder_2_days, reminder_3_days,
            grace_period, responsible_user, approval_status, renewal_status,
            escalation_level
        )
        values (
            v_ren_id, v_doc.document_id, v_doc.organization_id,
            case when v_doc.document_type = 'License' then 'License Renewal' else v_doc.document_type || ' Renewal' end,
            v_doc.expiry_date, 60, 30, 7,
            15, v_doc.owner_user_id,
            'Pending',
            case when v_doc.expiry_date < current_date then 'Overdue' else 'Not Started' end,
            public.app_compute_escalation_level(v_doc.expiry_date, 15)
        )
        on conflict (renewal_id) do nothing;

        select * into v_ren
        from public.renewals
        where document_id = v_doc.document_id
          and renewal_status <> 'Completed'
        limit 1;
    end if;

    if v_ren.renewal_id is null then
        return;
    end if;

    v_days_left := v_ren.expiry_date - current_date;
    v_esc       := public.app_compute_escalation_level(v_ren.expiry_date, v_ren.grace_period::integer);

    if v_days_left < 0 then
        v_alert_type := 'Overdue Alert';
        v_channel    := 'Email + In-app';
    elsif v_days_left <= v_ren.reminder_3_days then
        v_alert_type := '7-Day Reminder';
        v_channel    := 'Email + In-app';
    elsif v_days_left <= v_ren.reminder_2_days then
        v_alert_type := '30-Day Reminder';
        v_channel    := 'Email + In-app';
    elsif v_days_left <= v_ren.reminder_1_days then
        v_alert_type := '60-Day Reminder';
        v_channel    := 'In-app';
    else
        return;
    end if;

    if not exists (
        select 1 from public.notifications n
        where n.renewal_id = v_ren.renewal_id
          and n.alert_type = v_alert_type
          and n.escalation_level = v_esc
    ) then
        v_notif_id := 'NT' || substr(md5(v_ren.renewal_id || v_alert_type || v_esc::text), 1, 8);
        insert into public.notifications (
            notification_id, renewal_id, recipient_user_id,
            alert_type, generated_at, channel, status, escalation_level
        )
        values (
            v_notif_id, v_ren.renewal_id, v_ren.responsible_user,
            v_alert_type, now(), v_channel, 'Pending', v_esc
        )
        on conflict (notification_id) do nothing;
    end if;
end;
$$;

-- Trigger on documents so uploads/updates notify immediately
create or replace function public.trg_documents_auto_notify()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
    if coalesce(new.renewal_required, false) and new.expiry_date is not null then
        perform public.app_sync_document_renewal_and_notify(new.document_id);
    end if;
    return new;
end;
$$;

drop trigger if exists trg_documents_after_auto_notify on public.documents;
create trigger trg_documents_after_auto_notify
    after insert or update of expiry_date, renewal_required on public.documents
    for each row execute function public.trg_documents_auto_notify();

-- Also update run_compliance_check() to include renewable documents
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
    -- 1. Licenses within 60 days lacking an open renewal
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
        v_ren_id := 'RN' || substr(md5(v_rec.document_id || v_rec.expiry_date::text), 1, 8);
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

    -- 2. Documents (non-license or general) with renewal_required = true within 60 days
    for v_rec in
        select d.document_id, d.organization_id, d.document_type, d.expiry_date, d.owner_user_id
        from public.documents d
        where d.renewal_required = true
          and d.expiry_date is not null
          and d.expiry_date <= current_date + 60
          and not exists (
              select 1 from public.renewals r
              where r.document_id = d.document_id
                and r.renewal_status <> 'Completed'
          )
    loop
        v_ren_id := 'RN' || substr(md5(v_rec.document_id || v_rec.expiry_date::text), 1, 8);
        insert into public.renewals (
            renewal_id, document_id, organization_id, compliance_type,
            expiry_date, reminder_1_days, reminder_2_days, reminder_3_days,
            grace_period, responsible_user, approval_status, renewal_status,
            escalation_level
        )
        values (
            v_ren_id, v_rec.document_id, v_rec.organization_id, v_rec.document_type || ' Renewal',
            v_rec.expiry_date, 60, 30, 7,
            15, v_rec.owner_user_id,
            'Pending',
            case when v_rec.expiry_date < current_date then 'Overdue' else 'Not Started' end,
            public.app_compute_escalation_level(v_rec.expiry_date, 15)
        )
        on conflict (renewal_id) do nothing;

        if found then
            v_renewals_created := v_renewals_created + 1;
        end if;
    end loop;

    -- 3. Update escalations & queue notifications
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
            v_notif_id := 'NT' || substr(
                md5(v_rec.renewal_id || v_alert_type || v_new_esc::text), 1, 8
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

commit;

