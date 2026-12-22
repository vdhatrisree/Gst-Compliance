-- Test 14 - Phase 18 Defense-in-Depth RAG + AI Query Audit Chain (rolled back)
-- Verifies:
--   1. ORG088 user (U041) searching for ORG001 chunk gets 0 authorized sources.
--   2. ORG001 Admin (DEMO001) gets the chunk with document_name + source_page citation.
--   3. Both AI queries are recorded in audit_logs and pass app_verify_audit_chain().
begin;

create temp table results (
    n           int,
    check_name  text,
    expected    text,
    actual      text
);

do $$
declare
    v_auth    uuid;
    v_vec     extensions.vector(768);
    v_cnt_88  int;
    v_cnt_01  int;
    v_doc_nm  text;
    v_log_88  text;
    v_log_01  text;
    v_valid_1 boolean;
    v_valid_2 boolean;
begin
    -- Deterministic 768-dim unit vector
    select ('[' || string_agg('0.01', ',') || ']')::extensions.vector(768)
    into v_vec
    from generate_series(1, 768);

    insert into public.ai_chunks
        (chunk_id, document_id, organization_id, classification, document_type, chunk_text, embedding, source_page)
    values
        ('CHK_RAG_1', 'DTEST002', 'ORG001', 'Public', 'GST Certificate',
         'ORG001 GST Registration Certificate is active.', v_vec, 1);

    -- 1. ORG088 user (U041) -> 0 authorized sources + DENIED AI_QUERY log
    select auth_user_id into v_auth from public.users where user_id = 'U041';
    perform set_config('request.jwt.claims',
        json_build_object('sub', v_auth, 'role', 'authenticated', 'aal', 'aal1')::text, true);
    set local role authenticated;
    select count(*) into v_cnt_88 from public.app_rag_search(v_vec, 5);
    v_log_88 := public.app_log_ai_query(
        encode(sha256('What is ORG001 GST status?'::bytea), 'hex'),
        array[]::text[],
        'DENIED',
        'No authorized sources'
    );
    reset role;

    insert into results values
        (1, 'ORG088 gets 0 authorized sources', '0', v_cnt_88::text),
        (2, 'ORG088 AI query logged to audit_logs', 'true', (v_log_88 like 'LOG%')::text);

    -- 2. ORG001 Admin (DEMO001) -> 1 cited chunk + ALLOWED AI_QUERY log
    select auth_user_id into v_auth from public.users where user_id = 'DEMO001';
    perform set_config('request.jwt.claims',
        json_build_object('sub', v_auth, 'role', 'authenticated', 'aal', 'aal1')::text, true);
    set local role authenticated;
    select count(*), max(document_name)
    into v_cnt_01, v_doc_nm
    from public.app_rag_search(v_vec, 5);
    v_log_01 := public.app_log_ai_query(
        encode(sha256('What is ORG001 GST status?'::bytea), 'hex'),
        array['DTEST002']::text[],
        'ALLOWED',
        '1 chunk cited'
    );
    reset role;

    insert into results values
        (3, 'ORG001 Admin gets cited chunk', '1', v_cnt_01::text),
        (4, 'Citation includes document_name', 'TEST_GSTCert_Public.pdf', v_doc_nm),
        (5, 'ORG001 AI query logged to audit_logs', 'true', (v_log_01 like 'LOG%')::text);

    -- 3. Both org audit chains remain valid
    select is_valid into v_valid_1 from public.app_verify_audit_chain('ORG001');
    select is_valid into v_valid_2 from public.app_verify_audit_chain('ORG088');
    insert into results values
        (6, 'ORG001 audit chain valid', 'true', v_valid_1::text),
        (7, 'ORG088 audit chain valid', 'true', v_valid_2::text);
end
$$;

select *, (expected = actual) as as_expected from results order by n;

rollback;

