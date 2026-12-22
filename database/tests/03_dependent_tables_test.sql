-- Test 03 - how many rows of each dependent table can each login see? (changes nothing)
begin;

create temp table vis (user_id text, role text, org text,
    licenses int, gst int, renewals int, workflow int, notifs int, audit int);

do $$
declare
    u record; a int; b int; c int; d int; e int; f int;
begin
    for u in select user_id, role, organization_id, auth_user_id
             from public.users where auth_user_id is not null
             order by organization_id, user_id
    loop
        perform set_config('request.jwt.claims',
            json_build_object('sub', u.auth_user_id, 'role', 'authenticated')::text, true);
        set local role authenticated;

        select count(*) into a from public.licenses;
        select count(*) into b from public.gst_compliance;
        select count(*) into c from public.renewals;
        select count(*) into d from public.workflow_events;
        select count(*) into e from public.notifications;
        select count(*) into f from public.audit_logs;

        reset role;
        insert into vis values (u.user_id, u.role, u.organization_id, a, b, c, d, e, f);
    end loop;
end
$$;

select * from vis order by org, user_id;

rollback;
