-- Migration 07 - Phase 13 Encrypted Documents & Decrypt Audit Logging
begin;

-- 1. Add CP-ABE / AES-256-GCM metadata columns to public.documents
alter table public.documents
    add column if not exists encryption_scheme text,
    add column if not exists wrapped_dek       jsonb,
    add column if not exists policy_expr       text,
    add column if not exists key_epoch         integer not null default 1,
    add column if not exists ciphertext_hash   char(64);

-- 2. Allow encrypted ciphertext blobs (application/octet-stream) alongside PDFs
update storage.buckets
set allowed_mime_types = array['application/pdf', 'application/octet-stream']
where id = 'compliance-documents';

-- 3. Controlled decrypt audit logger (writes every decrypt attempt to audit_logs hash chain)
create or replace function public.app_log_decrypt_attempt(
    p_document_id text,
    p_decision    text,
    p_reason      text default null
)
returns text
language plpgsql
security definer
set search_path = public
as $$
declare
    v_doc  record;
    v_user text := public.app_current_user_id()::text;
    v_dec  text := case when upper(p_decision) = 'ALLOWED' then 'ALLOWED' else 'DENIED' end;
begin
    select document_id, organization_id
    into v_doc
    from public.documents
    where document_id = p_document_id;

    if not found then
        raise exception 'Document % not found', p_document_id;
    end if;

    return public.app_append_audit_log(
        v_user,
        v_doc.organization_id,
        v_doc.document_id,
        'DECRYPT',
        v_dec,
        coalesce(p_reason, case when v_dec = 'ALLOWED' then 'CP-ABE decrypt succeeded' else 'CP-ABE decrypt denied' end)
    );
end;
$$;

revoke all on function public.app_log_decrypt_attempt(text, text, text) from public, anon;
grant execute on function public.app_log_decrypt_attempt(text, text, text) to authenticated, service_role;

commit;

