-- Test 01 - which documents can each login read? (changes nothing)
begin;

create temp table rls_results (
    user_id text, role text, org text, visible_docs int, doc_ids text
) on commit drop;

do $$
declare
    u record;
    n int;
    ids text;
begin
    for u in
        select user_id, role, organization_id, auth_user_id
        from public.users
        where auth_user_id is not null
        order by organization_id, user_id
    loop
        perform set_config('request.jwt.claims',
            json_build_object('sub', u.auth_user_id, 'role', 'authenticated')::text, true);
        set local role authenticated;

        select count(*), string_agg(document_id, ',' order by document_id)
          into n, ids
        from public.documents;

        reset role;
        insert into rls_results values (u.user_id, u.role, u.organization_id, n, ids);
    end loop;
end
$$;

select * from rls_results order by org, user_id;

rollback;
