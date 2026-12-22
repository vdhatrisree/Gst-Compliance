-- Trigger 01 - auto-link or create public.users row when a new auth.users login is created
-- Note: In production, disable open public signups in Supabase Auth (or require invite metadata
-- with organization_id) so new logins are not placed into a fallback organization.
begin;

create or replace function public.handle_new_auth_user()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
    v_user_id   text;
    v_name      text;
    v_org_id    text;
    v_dept      text;
    v_role      text;
    v_auth_lvl  smallint;
    v_raw_role  text;
    v_raw_lvl   text;
begin
    -- 1. If a pre-provisioned profile exists with this email, link it
    update public.users
    set auth_user_id = new.id
    where lower(email) = lower(new.email)
      and auth_user_id is null;

    if found then
        return new;
    end if;

    -- 2. Otherwise create a new profile row
    v_user_id := coalesce(
        nullif(trim(new.raw_user_meta_data->>'user_id'), ''),
        'U' || substr(replace(new.id::text, '-', ''), 1, 9)
    );

    v_name := coalesce(
        nullif(trim(new.raw_user_meta_data->>'name'), ''),
        nullif(split_part(coalesce(new.email, ''), '@', 1), ''),
        'New User'
    );

    v_org_id := coalesce(
        nullif(trim(new.raw_user_meta_data->>'organization_id'), ''),
        (select organization_id from public.organizations
         where status = 'Active'
         order by organization_id
         limit 1)
    );

    if v_org_id is null then
        raise exception 'Cannot create public.users row for auth user %: no active organization found', new.id;
    end if;

    v_dept := coalesce(
        nullif(trim(new.raw_user_meta_data->>'department'), ''),
        'General'
    );

    v_raw_role := nullif(trim(new.raw_user_meta_data->>'role'), '');
    if v_raw_role in (
        'Accountant', 'Admin', 'Auditor', 'Compliance Officer',
        'Finance Manager', 'HR Manager', 'IT Administrator',
        'Legal Advisor', 'Operations Head', 'Tax Consultant'
    ) then
        v_role := v_raw_role;
    else
        v_role := 'Auditor';  -- least-privileged default
    end if;

    v_raw_lvl := nullif(trim(new.raw_user_meta_data->>'authority_level'), '');
    if v_raw_lvl ~ '^[0-9]+$' then
        v_auth_lvl := least(5, greatest(1, v_raw_lvl::smallint));
    else
        v_auth_lvl := 1;
    end if;

    insert into public.users (
        user_id, name, organization_id, department,
        role, email, status, authority_level, auth_user_id
    )
    values (
        v_user_id, v_name, v_org_id, v_dept,
        v_role, new.email, 'Active', v_auth_lvl, new.id
    )
    on conflict (email) do update
        set auth_user_id = coalesce(public.users.auth_user_id, excluded.auth_user_id);

    return new;
end;
$$;

drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created
    after insert on auth.users
    for each row execute function public.handle_new_auth_user();

commit;

