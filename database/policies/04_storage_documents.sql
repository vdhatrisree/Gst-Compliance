-- Policies 04 - Private Supabase Storage bucket + RLS policies + download permission check
-- Run in the Supabase SQL Editor.
begin;

-- 1. Private bucket for compliance PDFs (20 MB limit, PDF only)
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values (
    'compliance-documents',
    'compliance-documents',
    false,
    20971520,
    array['application/pdf']
)
on conflict (id) do update
    set public = false,
        file_size_limit = 20971520,
        allowed_mime_types = array['application/pdf'];

-- 2. RPC helper so the frontend can explicitly verify DOWNLOAD permission before
--    requesting a short-lived signed URL
create or replace function public.app_can_download_document(p_document_id text)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
    select exists (
        select 1
        from public.documents d
        where d.document_id = p_document_id
          and public.app_is_allowed(
              'DOWNLOAD',
              d.document_type,
              d.classification,
              d.organization_id,
              d.owner_user_id,
              d.filing_period
          )
    );
$$;

grant execute on function public.app_can_download_document(text) to authenticated;

-- 3. Storage object policies matching public.documents RLS
drop policy if exists compliance_docs_storage_select on storage.objects;
drop policy if exists compliance_docs_storage_insert on storage.objects;
drop policy if exists compliance_docs_storage_update on storage.objects;
drop policy if exists compliance_docs_storage_delete on storage.objects;

-- DOWNLOAD / signed URL generation requires DOWNLOAD permission on the linked document
create policy compliance_docs_storage_select on storage.objects
    for select to authenticated
    using (
        bucket_id = 'compliance-documents'
        and exists (
            select 1 from public.documents d
            where d.storage_path = name
              and public.app_is_allowed(
                  'DOWNLOAD',
                  d.document_type,
                  d.classification,
                  d.organization_id,
                  d.owner_user_id,
                  d.filing_period
              )
        )
    );

-- UPLOAD requires own-org folder prefix + UPLOAD permission on the linked document
create policy compliance_docs_storage_insert on storage.objects
    for insert to authenticated
    with check (
        bucket_id = 'compliance-documents'
        and (storage.foldername(name))[1] = public.app_current_org_id()::text
        and exists (
            select 1 from public.documents d
            where d.storage_path = name
              and public.app_is_allowed(
                  'UPLOAD',
                  d.document_type,
                  d.classification,
                  d.organization_id,
                  d.owner_user_id,
                  d.filing_period
              )
        )
    );

-- UPDATE requires UPLOAD permission on the linked document
create policy compliance_docs_storage_update on storage.objects
    for update to authenticated
    using (
        bucket_id = 'compliance-documents'
        and exists (
            select 1 from public.documents d
            where d.storage_path = name
              and public.app_is_allowed(
                  'UPLOAD',
                  d.document_type,
                  d.classification,
                  d.organization_id,
                  d.owner_user_id,
                  d.filing_period
              )
        )
    );

-- DELETE requires DELETE permission on the linked document
create policy compliance_docs_storage_delete on storage.objects
    for delete to authenticated
    using (
        bucket_id = 'compliance-documents'
        and exists (
            select 1 from public.documents d
            where d.storage_path = name
              and public.app_is_allowed(
                  'DELETE',
                  d.document_type,
                  d.classification,
                  d.organization_id,
                  d.owner_user_id,
                  d.filing_period
              )
        )
    );

commit;

