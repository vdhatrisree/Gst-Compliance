-- Migration 08 - Phase 16 pgvector + ai_chunks table with RLS
-- Index Policy: ONLY Public and Internal (non-CP-ABE-encrypted) documents may be stored
-- in ai_chunks. Confidential or CP-ABE-encrypted documents are never persisted here.
begin;

create extension if not exists vector with schema extensions;

create table if not exists public.ai_chunks (
    chunk_id        varchar(32) primary key,
    document_id     varchar not null
        references public.documents(document_id) on delete cascade,
    organization_id varchar not null
        references public.organizations(organization_id) on delete cascade,
    classification  varchar not null
        check (classification in ('Public', 'Internal')),
    document_type   varchar not null,
    chunk_text      text not null,
    embedding       extensions.vector(768),
    source_page     integer,
    created_at      timestamptz not null default now()
);

create index if not exists idx_ai_chunks_org_doc
    on public.ai_chunks(organization_id, document_id);

alter table public.ai_chunks enable row level security;

drop policy if exists ai_chunks_select on public.ai_chunks;
drop policy if exists ai_chunks_insert on public.ai_chunks;
drop policy if exists ai_chunks_delete on public.ai_chunks;

-- SELECT allowed only where user can READ the parent document via app_decide()
create policy ai_chunks_select on public.ai_chunks
    for select to authenticated
    using (
        exists (
            select 1
            from public.documents d
            where d.document_id = ai_chunks.document_id
              and d.organization_id = ai_chunks.organization_id
              and coalesce((public.app_decide(
                  'READ',
                  d.document_type,
                  d.classification,
                  d.organization_id,
                  d.owner_user_id,
                  d.filing_period
              )->>'allowed')::boolean, false)
        )
    );

-- INSERT allowed only for Public/Internal non-encrypted documents where user has UPLOAD permission
create policy ai_chunks_insert on public.ai_chunks
    for insert to authenticated
    with check (
        classification in ('Public', 'Internal')
        and exists (
            select 1
            from public.documents d
            where d.document_id = ai_chunks.document_id
              and d.organization_id = ai_chunks.organization_id
              and d.classification in ('Public', 'Internal')
              and d.encryption_scheme is null
              and coalesce((public.app_decide(
                  'UPLOAD',
                  d.document_type,
                  d.classification,
                  d.organization_id,
                  d.owner_user_id,
                  d.filing_period
              )->>'allowed')::boolean, false)
        )
    );

-- DELETE allowed where user can DELETE the parent document
create policy ai_chunks_delete on public.ai_chunks
    for delete to authenticated
    using (
        exists (
            select 1
            from public.documents d
            where d.document_id = ai_chunks.document_id
              and coalesce((public.app_decide(
                  'DELETE',
                  d.document_type,
                  d.classification,
                  d.organization_id,
                  d.owner_user_id,
                  d.filing_period
              )->>'allowed')::boolean, false)
        )
    );

commit;

