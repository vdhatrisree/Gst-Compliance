-- Migration 09 - Phase 17 extraction_results table + RLS + confirm RPC
-- Nothing is written to gst_compliance automatically: a user with UPLOAD permission
-- must review and confirm the extracted values via app_confirm_extraction().
begin;

create table if not exists public.extraction_results (
    extraction_id    varchar(24) primary key,
    document_id      varchar not null
        references public.documents(document_id) on delete cascade,
    organization_id  varchar not null
        references public.organizations(organization_id) on delete cascade,
    extracted_json   jsonb not null,
    confidence       numeric(4, 3) not null default 0.000,
    validation_flags jsonb not null default '[]'::jsonb,
    status           varchar(20) not null default 'pending_review'
        check (status in ('pending_review', 'confirmed', 'rejected')),
    reviewed_by      varchar references public.users(user_id) on delete set null,
    reviewed_at      timestamptz,
    gst_record_id    varchar references public.gst_compliance(gst_record_id) on delete set null,
    created_at       timestamptz not null default now()
);

create index if not exists idx_extraction_results_org_doc
    on public.extraction_results(organization_id, document_id);

alter table public.extraction_results enable row level security;

drop policy if exists extraction_results_select on public.extraction_results;
drop policy if exists extraction_results_insert on public.extraction_results;
drop policy if exists extraction_results_update on public.extraction_results;

create policy extraction_results_select on public.extraction_results
    for select to authenticated
    using (
        exists (
            select 1 from public.documents d
            where d.document_id = extraction_results.document_id
              and coalesce((public.app_decide(
                  'READ', d.document_type, d.classification,
                  d.organization_id, d.owner_user_id, d.filing_period
              )->>'allowed')::boolean, false)
        )
    );

create policy extraction_results_insert on public.extraction_results
    for insert to authenticated
    with check (
        exists (
            select 1 from public.documents d
            where d.document_id = extraction_results.document_id
              and d.organization_id = extraction_results.organization_id
              and coalesce((public.app_decide(
                  'UPLOAD', d.document_type, d.classification,
                  d.organization_id, d.owner_user_id, d.filing_period
              )->>'allowed')::boolean, false)
        )
    );

create policy extraction_results_update on public.extraction_results
    for update to authenticated
    using (
        exists (
            select 1 from public.documents d
            where d.document_id = extraction_results.document_id
              and coalesce((public.app_decide(
                  'UPLOAD', d.document_type, d.classification,
                  d.organization_id, d.owner_user_id, d.filing_period
              )->>'allowed')::boolean, false)
        )
    )
    with check (
        exists (
            select 1 from public.documents d
            where d.document_id = extraction_results.document_id
              and coalesce((public.app_decide(
                  'UPLOAD', d.document_type, d.classification,
                  d.organization_id, d.owner_user_id, d.filing_period
              )->>'allowed')::boolean, false)
        )
    );

-- Human-in-the-loop confirmation RPC: writes confirmed values into gst_compliance
create or replace function public.app_confirm_extraction(
    p_extraction_id text,
    p_decision      text,
    p_corrected     jsonb default null
)
returns text
language plpgsql
security definer
set search_path = public
as $$
declare
    v_ext    record;
    v_doc    record;
    v_user   text := public.app_current_user_id()::text;
    v_vals   jsonb;
    v_gst_id text;
    v_due    date;
    v_filing date;
    v_fy     text;
begin
    if p_decision not in ('confirmed', 'rejected') then
        raise exception 'Invalid extraction decision: %', p_decision;
    end if;

    select * into v_ext from public.extraction_results where extraction_id = p_extraction_id;
    if not found then
        raise exception 'Extraction % not found', p_extraction_id;
    end if;

    select * into v_doc from public.documents where document_id = v_ext.document_id;

    if not coalesce((public.app_decide(
        'UPLOAD', v_doc.document_type, v_doc.classification,
        v_doc.organization_id, v_doc.owner_user_id, v_doc.filing_period
    )->>'allowed')::boolean, false) then
        raise exception 'Permission denied: UPLOAD permission required to review extractions';
    end if;

    v_vals := coalesce(p_corrected, v_ext.extracted_json);

    if p_decision = 'rejected' then
        update public.extraction_results
        set status = 'rejected',
            reviewed_by = v_user,
            reviewed_at = now()
        where extraction_id = p_extraction_id;
        return null;
    end if;

    v_gst_id := 'G' || substr(replace(gen_random_uuid()::text, '-', ''), 1, 9);
    v_filing := nullif(v_vals->>'filing_date', '')::date;
    v_due    := coalesce(v_filing, current_date);
    v_fy     := extract(year from v_due)::text || '-' || right((extract(year from v_due)::int + 1)::text, 2);

    insert into public.gst_compliance (
        gst_record_id, organization_id, gstin, return_type, financial_year,
        tax_period, due_date, filing_date, filing_status,
        taxable_value, cgst, sgst, igst, total_tax, document_id
    )
    values (
        v_gst_id,
        v_doc.organization_id,
        v_vals->>'gstin',
        v_vals->>'return_type',
        v_fy,
        v_vals->>'tax_period',
        v_due,
        v_filing,
        'Filed',
        (v_vals->>'taxable_value')::numeric,
        (v_vals->>'cgst')::numeric,
        (v_vals->>'sgst')::numeric,
        (v_vals->>'igst')::numeric,
        (v_vals->>'total_tax')::numeric,
        v_doc.document_id
    );

    update public.extraction_results
    set extracted_json = v_vals,
        status         = 'confirmed',
        reviewed_by    = v_user,
        reviewed_at    = now(),
        gst_record_id  = v_gst_id
    where extraction_id = p_extraction_id;

    return v_gst_id;
end;
$$;

revoke all on function public.app_confirm_extraction(text, text, jsonb) from public, anon;
grant execute on function public.app_confirm_extraction(text, text, jsonb) to authenticated, service_role;

commit;

