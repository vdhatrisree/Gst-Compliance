-- Policies 02 - RLS for tables that depend on documents, plus notifications and audit logs
-- licenses / gst_compliance / renewals / workflow_events follow their parent document.
-- notifications: own, plus organization-wide for Admin and Compliance Officer.
-- audit_logs: Admin, Auditor, Compliance Officer in their own organization; read-only.
begin;

do $$
declare t text; p record;
begin
    foreach t in array array['licenses','gst_compliance','renewals','workflow_events',
                             'notifications','audit_logs']
    loop
        for p in select policyname from pg_policies
                 where schemaname = 'public' and tablename = t
        loop
            execute format('drop policy %I on public.%I', p.policyname, t);
        end loop;
    end loop;
end
$$;

do $$
declare t text;
begin
    foreach t in array array['licenses','gst_compliance','renewals','workflow_events']
    loop
        execute format($f$
            create policy %1$s_select on public.%1$I for select to authenticated
            using (exists (select 1 from public.documents d
                           where d.document_id = %1$I.document_id))$f$, t);

        execute format($f$
            create policy %1$s_insert on public.%1$I for insert to authenticated
            with check (exists (select 1 from public.documents d
                where d.document_id = %1$I.document_id
                  and public.app_is_allowed('UPLOAD', d.document_type, d.classification,
                          d.organization_id, d.owner_user_id, d.filing_period)))$f$, t);

        execute format($f$
            create policy %1$s_update on public.%1$I for update to authenticated
            using (exists (select 1 from public.documents d
                where d.document_id = %1$I.document_id
                  and (public.app_is_allowed('UPLOAD', d.document_type, d.classification,
                          d.organization_id, d.owner_user_id, d.filing_period)
                    or public.app_is_allowed('APPROVE', d.document_type, d.classification,
                          d.organization_id, d.owner_user_id, d.filing_period))))
            with check (exists (select 1 from public.documents d
                where d.document_id = %1$I.document_id
                  and (public.app_is_allowed('UPLOAD', d.document_type, d.classification,
                          d.organization_id, d.owner_user_id, d.filing_period)
                    or public.app_is_allowed('APPROVE', d.document_type, d.classification,
                          d.organization_id, d.owner_user_id, d.filing_period))))$f$, t);

        execute format($f$
            create policy %1$s_delete on public.%1$I for delete to authenticated
            using (exists (select 1 from public.documents d
                where d.document_id = %1$I.document_id
                  and public.app_is_allowed('DELETE', d.document_type, d.classification,
                          d.organization_id, d.owner_user_id, d.filing_period)))$f$, t);
    end loop;
end
$$;

create or replace function public.app_notification_visible(p_recipient text)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
    select p_recipient = public.app_current_user_id()::text
        or (public.app_current_role()::text in ('Admin', 'Compliance Officer')
            and exists (select 1 from public.users r
                        where r.user_id = p_recipient
                          and r.organization_id = public.app_current_org_id()::text));
$$;

create policy notifications_select on public.notifications
    for select to authenticated
    using (public.app_notification_visible(recipient_user_id));

create policy notifications_update_own on public.notifications
    for update to authenticated
    using (recipient_user_id = public.app_current_user_id()::text)
    with check (recipient_user_id = public.app_current_user_id()::text);

create policy audit_logs_select on public.audit_logs
    for select to authenticated
    using (organization_id = public.app_current_org_id()::text
           and public.app_current_role()::text in ('Admin', 'Auditor', 'Compliance Officer'));

revoke insert, update, delete, truncate on public.audit_logs from anon, authenticated;

commit;
