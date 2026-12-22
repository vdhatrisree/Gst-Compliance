-- Test 12 - Phase 16 pgvector & ai_chunks RLS + Index Policy enforcement (rolled back)
begin;

create temp table results (
    n           int,
    check_name  text,
    expected    text,
    actual      text
);

do $$
declare
    v_auth uuid;
    v_cnt  int;
    v_ok   boolean;
begin
    -- 1. Seed a Public document chunk as table owner
    insert into public.ai_chunks
        (chunk_id, document_id, organization_id, classification, document_type, chunk_text, source_page)
    values
        ('CHK001', 'DTEST002', 'ORG001', 'Public', 'GST Certificate', 'Sample GST certificate text', 1);

    -- 2. ORG001 user (DEMO003) can SELECT chunk
    select auth_user_id into v_auth from public.users where user_id = 'DEMO003';
    perform set_config('request.jwt.claims',
        json_build_object('sub', v_auth, 'role', 'authenticated', 'aal', 'aal1')::text, true);
    set local role authenticated;
    select count(*) into v_cnt from public.ai_chunks where chunk_id = 'CHK001';
    reset role;
    insert into results values (1, 'ORG001 user reads own-org Public chunk', '1', v_cnt::text);

    -- 3. ORG088 user (U041) CANNOT SELECT ORG001 chunk
    select auth_user_id into v_auth from public.users where user_id = 'U041';
    perform set_config('request.jwt.claims',
        json_build_object('sub', v_auth, 'role', 'authenticated', 'aal', 'aal1')::text, true);
    set local role authenticated;
    select count(*) into v_cnt from public.ai_chunks where chunk_id = 'CHK001';
    reset role;
    insert into results values (2, 'ORG088 user blocked from ORG001 chunk', '0', v_cnt::text);

    -- 4. Confidential document (DTEST006) CANNOT be inserted into ai_chunks
    begin
        insert into public.ai_chunks
            (chunk_id, document_id, organization_id, classification, document_type, chunk_text, source_page)
        values
            ('CHK002', 'DTEST006', 'ORG001', 'Confidential', 'License', 'Secret', 1);
        v_ok := true;
    exception when check_violation then
        v_ok := false;
    end;
    insert into results values (3, 'Confidential chunk rejected by CHECK/index policy', 'false', v_ok::text);
end
$$;

select *, (expected = actual) as as_expected from results order by n;

rollback;

