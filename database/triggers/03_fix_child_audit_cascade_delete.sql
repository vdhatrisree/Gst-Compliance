-- Trigger 03 - Fix trg_audit_child_table() on cascaded document deletes
-- When a document is deleted, ON DELETE CASCADE deletes child rows (licenses, renewals,
-- gst_compliance) after the parent document is gone. Skip audit_logs insert if the parent
-- document no longer exists, while still logging direct child-table deletes.
begin;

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
        if not exists (select 1 from public.documents d where d.document_id = v_doc) then
            return old;
        end if;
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

commit;

