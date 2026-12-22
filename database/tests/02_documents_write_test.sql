-- Test 02 - insert / update / delete rules on documents (everything is rolled back)
begin;

create temp table scenarios (n int, user_id text, op text, target text, expected text);
insert into scenarios values
 (1,  'DEMO003', 'INSERT', 'ORG001',   'allowed'),
 (2,  'DEMO003', 'INSERT', 'ORG088',   'blocked'),
 (3,  'DEMO004', 'INSERT', 'ORG001',   'blocked'),
 (4,  'DEMO003', 'DELETE', 'DTEST002', 'blocked'),
 (5,  'DEMO001', 'DELETE', 'DTEST007', 'allowed'),
 (6,  'DEMO004', 'UPDATE', 'DTEST002', 'blocked'),
 (7,  'DEMO002', 'UPDATE', 'DTEST010', 'allowed'),
 (8,  'U041',    'UPDATE', 'DTEST001', 'blocked'),
 (9,  'U041',    'DELETE', 'DOC080',   'blocked'),
 (10, 'ANON',    'SELECT', 'documents','blocked');

create temp table write_results (n int, user_id text, op text, target text, expected text, actual text);

do $$
declare
    s record;
    v_auth uuid;
    rc int;
    res text;
begin
    for i in 1..10 loop
        select * into s from scenarios where n = i;

        if s.user_id <> 'ANON' then
            select auth_user_id into v_auth from public.users where user_id = s.user_id;
            perform set_config('request.jwt.claims',
                json_build_object('sub', v_auth, 'role', 'authenticated')::text, true);
            set local role authenticated;
        else
            perform set_config('request.jwt.claims', '{}', true);
            set local role anon;
        end if;

        begin
            if s.op = 'INSERT' then
                insert into public.documents
                    (document_id, organization_id, document_name, document_type, subtype,
                     issue_date, authority, owner_user_id, classification, status)
                values ('DW' || lpad(s.n::text, 3, '0'), s.target, 'WRITETEST_' || s.n || '.pdf',
                        'GST Return', 'GSTR-1', current_date, 'GST Portal', 'DEMO001',
                        'Internal', 'Filed');
                res := 'allowed';
            elsif s.op = 'UPDATE' then
                update public.documents set status = status where document_id = s.target;
                get diagnostics rc = row_count;
                res := case when rc > 0 then 'allowed' else 'blocked' end;
            elsif s.op = 'DELETE' then
                delete from public.documents where document_id = s.target;
                get diagnostics rc = row_count;
                res := case when rc > 0 then 'allowed' else 'blocked' end;
            else
                select count(*) into rc from public.documents;
                res := case when rc > 0 then 'allowed' else 'blocked' end;
            end if;
        exception when insufficient_privilege then
            res := 'blocked';
        end;

        reset role;
        insert into write_results values (s.n, s.user_id, s.op, s.target, s.expected, res);
    end loop;
end
$$;

select *, (expected = actual) as as_expected from write_results order by n;

rollback;
