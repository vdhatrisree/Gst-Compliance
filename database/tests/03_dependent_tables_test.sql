begin;

create temp table vis (
    user_id text, role text, org text,
    helper_org text, helper_role text, helper_user text,
    documents int, licenses int, gst int, renewals int, workflow int, notifs int, audit int
);

do $$
declare
    u record;
    h_org text; h_role text; h_user text;
    d int; a int; b int; c int; w int; e int; f int;
begin
    for u in select user_id, role, organization_id, auth_user_id
             from public.users where auth_user_id is not null
             order by organization_id, user_id
    loop
        perform set_config('request.jwt.claims',
            json_build_object('sub', u.auth_user_id, 'role', 'authenticated')::text, true);
        set local role authenticated;

        h_org  := public.app_current_org_id()::text;
        h_role := public.app_current_role()::text;
        h_user := public.app_current_user_id()::text;

        select count(*) into d from public.documents;
        select count(*) into a from public.licenses;
        select count(*) into b from public.gst_compliance;
        select count(*) into c from public.renewals;
        select count(*) into w from public.workflow_events;
        select count(*) into e from public.notifications;
        select count(*) into f from public.audit_logs;

        reset role;
        insert into vis values (u.user_id, u.role, u.organization_id,
                                h_org, h_role, h_user, d, a, b, c, w, e, f);
    end loop;
end
$$;

select * from vis order by org, user_id;

rollback;