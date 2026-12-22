-- Functions 06 - Phase 18 Defense-in-Depth RAG Search + AI Query Audit Logging
begin;

-- Allow audit_logs.document_id to be NULL for AI queries that return 0 authorized documents
alter table public.audit_logs alter column document_id drop not null;

-- Update app_append_audit_log & app_verify_audit_chain to handle nullable document_id cleanly
create or replace function public.app_append_audit_log(
    p_user_id             text,
    p_organization_id     text,
    p_document_id         text,
    p_action              text,
    p_decision            text,
    p_reason              text default null,
    p_network_device_data text default null
)
returns text
language plpgsql
security definer
set search_path = public
as $$
declare
    v_log_id    text;
    v_ts        timestamptz := clock_timestamp();
    v_prev_hash text;
    v_hash      text;
begin
    perform pg_advisory_xact_lock(hashtext(p_organization_id));

    select a.hash into v_prev_hash
    from public.audit_logs a
    where a.organization_id = p_organization_id
    order by a."timestamp" desc, a.log_id desc
    limit 1;

    v_prev_hash := coalesce(v_prev_hash, 'GENESIS');

    v_hash := encode(
        sha256(
            convert_to(
                v_prev_hash || '|' || v_ts::text || '|' || coalesce(p_user_id, 'SYSTEM') || '|' ||
                p_organization_id || '|' || coalesce(p_document_id, 'NONE') || '|' || p_action || '|' ||
                p_decision || '|' || coalesce(p_reason, ''),
                'UTF8'
            )
        ),
        'hex'
    );

    v_log_id := 'LOG' || substr(replace(gen_random_uuid()::text, '-', ''), 1, 7);

    insert into public.audit_logs (
        log_id, "timestamp", user_id, organization_id, document_id,
        action, decision, reason, network_device_data, prev_hash, hash
    )
    values (
        v_log_id, v_ts, p_user_id, p_organization_id, p_document_id,
        p_action, p_decision, p_reason, p_network_device_data, v_prev_hash, v_hash
    );

    return v_log_id;
end;
$$;

create or replace function public.app_verify_audit_chain(
    p_organization_id text default null
)
returns table (
    organization_id  text,
    total_rows       bigint,
    broken_links     bigint,
    hash_mismatches  bigint,
    is_valid         boolean,
    first_bad_log_id text
)
language plpgsql
stable
security definer
set search_path = public
as $$
declare
    v_org      record;
    v_row      record;
    v_prev     text;
    v_expected text;
    v_total    bigint;
    v_broken   bigint;
    v_mismatch bigint;
    v_bad_id   text;
begin
    for v_org in
        select distinct a.organization_id
        from public.audit_logs a
        where p_organization_id is null or a.organization_id = p_organization_id
        order by a.organization_id
    loop
        v_prev     := null;
        v_total    := 0;
        v_broken   := 0;
        v_mismatch := 0;
        v_bad_id   := null;

        for v_row in
            select a.*
            from public.audit_logs a
            where a.organization_id = v_org.organization_id
            order by a."timestamp" asc, a.log_id asc
        loop
            v_total := v_total + 1;

            if v_row.prev_hash is not null then
                if v_prev is not null and v_row.prev_hash is distinct from v_prev then
                    v_broken := v_broken + 1;
                    if v_bad_id is null then v_bad_id := v_row.log_id; end if;
                end if;

                v_expected := encode(
                    sha256(
                        convert_to(
                            v_row.prev_hash || '|' || v_row."timestamp"::text || '|' ||
                            coalesce(v_row.user_id, 'SYSTEM') || '|' ||
                            v_row.organization_id || '|' || coalesce(v_row.document_id, 'NONE') || '|' ||
                            v_row.action || '|' || v_row.decision || '|' ||
                            coalesce(v_row.reason, ''),
                            'UTF8'
                        )
                    ),
                    'hex'
                );

                if v_row.hash is distinct from v_expected then
                    v_mismatch := v_mismatch + 1;
                    if v_bad_id is null then v_bad_id := v_row.log_id; end if;
                end if;
            end if;

            v_prev := v_row.hash;
        end loop;

        organization_id  := v_org.organization_id;
        total_rows       := v_total;
        broken_links     := v_broken;
        hash_mismatches  := v_mismatch;
        is_valid         := (v_broken = 0 and v_mismatch = 0);
        first_bad_log_id := v_bad_id;
        return next;
    end loop;
end;
$$;

-- ---------------------------------------------------------------------
-- Defense-in-depth RAG retrieval:
--   1. Pre-filter: SECURITY INVOKER runs under caller's ai_chunks RLS.
--   2. Post-filter: explicitly re-checks app_decide('READ', ...) on parent document.
-- ---------------------------------------------------------------------
create or replace function public.app_rag_search(
    p_query_embedding extensions.vector(768),
    p_limit           integer default 5
)
returns table (
    chunk_id      varchar,
    document_id   varchar,
    document_name varchar,
    source_page   integer,
    chunk_text    text,
    similarity    double precision
)
language sql
stable
security invoker
set search_path = public, extensions
as $$
    with rls_candidates as (
        select
            c.chunk_id,
            c.document_id,
            c.source_page,
            c.chunk_text,
            1.0 - (c.embedding <=> p_query_embedding) as similarity
        from public.ai_chunks c
        where c.embedding is not null
        order by c.embedding <=> p_query_embedding
        limit greatest(coalesce(p_limit, 5) * 3, 10)
    )
    select
        rc.chunk_id,
        rc.document_id,
        d.document_name,
        rc.source_page,
        rc.chunk_text,
        rc.similarity
    from rls_candidates rc
    join public.documents d on d.document_id = rc.document_id
    where coalesce((public.app_decide(
        'READ',
        d.document_type,
        d.classification,
        d.organization_id,
        d.owner_user_id,
        d.filing_period
    )->>'allowed')::boolean, false)
    order by rc.similarity desc
    limit greatest(coalesce(p_limit, 5), 1);
$$;

grant execute on function public.app_rag_search(extensions.vector(768), integer) to authenticated;

-- ---------------------------------------------------------------------
-- Log every AI query to audit_logs (question hash + retrieved doc IDs; NO plaintext answers)
-- ---------------------------------------------------------------------
create or replace function public.app_log_ai_query(
    p_question_hash     text,
    p_retrieved_doc_ids text[],
    p_decision          text,
    p_reason            text default null
)
returns text
language plpgsql
security definer
set search_path = public
as $$
declare
    v_user   text := public.app_current_user_id()::text;
    v_org    text := public.app_current_org_id()::text;
    v_doc_id text := case
        when p_retrieved_doc_ids is not null and array_length(p_retrieved_doc_ids, 1) >= 1
            then p_retrieved_doc_ids[1]
        else null
    end;
    v_dec    text := case when upper(p_decision) = 'ALLOWED' then 'ALLOWED' else 'DENIED' end;
    v_info   text;
begin
    v_info := left(
        'qhash=' || left(coalesce(p_question_hash, ''), 16) ||
        '; docs=' || coalesce(array_to_string(p_retrieved_doc_ids, ','), 'none') ||
        coalesce('; ' || p_reason, ''),
        250
    );

    return public.app_append_audit_log(
        v_user,
        v_org,
        v_doc_id,
        'AI_QUERY',
        v_dec,
        v_info
    );
end;
$$;

revoke all on function public.app_log_ai_query(text, text[], text, text) from public, anon;
grant execute on function public.app_log_ai_query(text, text[], text, text) to authenticated, service_role;

commit;

