-- Policies 03 - RLS for users, organizations, access_policies, and role_permissions
-- users: own-organization read for authenticated; Admin-only insert/update/delete within own org.
-- organizations: own-organization read for authenticated; Admin-only update on own org (no client insert/delete).
-- access_policies & role_permissions: read for authenticated; Admin-only insert/update/delete.
begin;

do $$
declare t text; p record;
begin
    foreach t in array array['users', 'organizations', 'access_policies', 'role_permissions']
    loop
        execute format('alter table public.%I enable row level security', t);
        for p in select policyname from pg_policies
                 where schemaname = 'public' and tablename = t
        loop
            execute format('drop policy %I on public.%I', p.policyname, t);
        end loop;
    end loop;
end
$$;

-- ---------------------------------------------------------------------
-- users
-- ---------------------------------------------------------------------
create policy users_select on public.users
    for select to authenticated
    using (organization_id = public.app_current_org_id()::text);

create policy users_insert on public.users
    for insert to authenticated
    with check (organization_id = public.app_current_org_id()::text
                and public.app_current_role()::text = 'Admin');

create policy users_update on public.users
    for update to authenticated
    using (organization_id = public.app_current_org_id()::text
           and public.app_current_role()::text = 'Admin')
    with check (organization_id = public.app_current_org_id()::text
                and public.app_current_role()::text = 'Admin');

create policy users_delete on public.users
    for delete to authenticated
    using (organization_id = public.app_current_org_id()::text
           and public.app_current_role()::text = 'Admin');

-- ---------------------------------------------------------------------
-- organizations
-- ---------------------------------------------------------------------
create policy organizations_select on public.organizations
    for select to authenticated
    using (organization_id = public.app_current_org_id()::text);

create policy organizations_update on public.organizations
    for update to authenticated
    using (organization_id = public.app_current_org_id()::text
           and public.app_current_role()::text = 'Admin')
    with check (organization_id = public.app_current_org_id()::text
                and public.app_current_role()::text = 'Admin');

-- ---------------------------------------------------------------------
-- access_policies
-- ---------------------------------------------------------------------
create policy access_policies_select on public.access_policies
    for select to authenticated
    using (true);

create policy access_policies_insert on public.access_policies
    for insert to authenticated
    with check (public.app_current_role()::text = 'Admin');

create policy access_policies_update on public.access_policies
    for update to authenticated
    using (public.app_current_role()::text = 'Admin')
    with check (public.app_current_role()::text = 'Admin');

create policy access_policies_delete on public.access_policies
    for delete to authenticated
    using (public.app_current_role()::text = 'Admin');

-- ---------------------------------------------------------------------
-- role_permissions
-- ---------------------------------------------------------------------
create policy role_permissions_select on public.role_permissions
    for select to authenticated
    using (true);

create policy role_permissions_insert on public.role_permissions
    for insert to authenticated
    with check (public.app_current_role()::text = 'Admin');

create policy role_permissions_update on public.role_permissions
    for update to authenticated
    using (public.app_current_role()::text = 'Admin')
    with check (public.app_current_role()::text = 'Admin');

create policy role_permissions_delete on public.role_permissions
    for delete to authenticated
    using (public.app_current_role()::text = 'Admin');

commit;

