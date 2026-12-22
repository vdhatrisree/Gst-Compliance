-- Trigger 02 - Automatic audit_logs + workflow_events triggers
-- Logs document INSERT/UPDATE and child table (licenses, gst_compliance, renewals)
-- INSERT/UPDATE/DELETE to audit_logs, and enforces approval_required on document inserts.
begin;

-- 1. Enforce approval_required before inserting a document
create or replace function public.trg_documents_enforce_approval()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
    v_role text := public.app_current_role()::text;
begin
    if v_role is not null
       and public.app_requires_approval(
           v_role, new.document_type, new.classification, 'UPLOAD', new.filing_period
       )
       and not public.app_is_allowed(
           'APPROVE', new.document_type, new.classification,
           new.organization_id, new.owner_user_id, new.filing_period
       ) then
        new.status := 'Pending Review';
    end if;
    return new;
end;
$$;

drop trigger if exists trg_documents_before_insert_approval on public.documents;
create trigger trg_documents_before_insert_approval
    before insert on public.documents
    for each row execute function public.trg_documents_enforce_approval();

-- 2. Log document INSERT/UPDATE to audit_logs and create initial workflow_event on INSERT
create or replace function public.trg_audit_documents()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
    v_user  text := public.app_current_user_id()::text;
    v_wf_id text;
begin
    if tg_op = 'INSERT' then
        perform public.app_append_audit_log(
            coalesce(v_user, new.owner_user_id),
            new.organization_id,
            new.document_id,
            'UPLOAD',
            'ALLOWED',
            'Document created (' || new.status || ')'
        );

        v_wf_id := 'WF' || substr(replace(gen_random_uuid()::text, '-', ''), 1, 8);
        insert into public.workflow_events (
            workflow_id, document_id, submitted_by, submitted_at,
            verified_by, verification_status, approved_at, comments
        )
        values (
            v_wf_id,
            new.document_id,
            coalesce(v_user, new.owner_user_id),
            now(),
            case when new.status = 'Pending Review' then null else coalesce(v_user, new.owner_user_id) end,
            case when new.status = 'Pending Review' then 'Pending Review' else 'Approved' end,
            case when new.status = 'Pending Review' then null else now() end,
            case when new.status = 'Pending Review' then 'Awaiting approval per policy' else 'Auto-approved on upload' end
        );
    elsif tg_op = 'UPDATE' then
        perform public.app_append_audit_log(
            v_user,
            new.organization_id,
            new.document_id,
            'UPDATE',
            'ALLOWED',
            'Document updated (status: ' || old.status || ' -> ' || new.status || ')'
        );
    end if;

    return new;
end;
$$;

drop trigger if exists trg_audit_documents_after on public.documents;
create trigger trg_audit_documents_after
    after insert or update on public.documents
    for each row execute function public.trg_audit_documents();

-- 3. Log child table INSERT/UPDATE/DELETE to audit_logs
create or replace function public.trg_audit_child_table()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
    v_user text := public.app_current_user_id()::text;
    v_org  text;
    v_doc  text;
begin
    if tg_op = 'DELETE' then
        v_org := old.organization_id;
        v_doc := old.document_id;
    else
        v_org := new.organization_id;
        v_doc := new.document_id;
    end if;

    perform public.app_append_audit_log(
        v_user,
        v_org,
        v_doc,
        tg_op,
        'ALLOWED',
        'Table ' || tg_table_name || ' ' || tg_op
    );

    return coalesce(new, old);
end;
$$;

do $$
declare t text;
begin
    foreach t in array array['licenses', 'gst_compliance', 'renewals']
    loop
        execute format('drop trigger if exists trg_audit_%1$s on public.%1$I', t);
        execute format(
            'create trigger trg_audit_%1$s
                 after insert or update or delete on public.%1$I
                 for each row execute function public.trg_audit_child_table()', t);
    end loop;
end
$$;

commit;

