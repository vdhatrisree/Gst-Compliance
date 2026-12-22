-- Migration 04 - baseline role permissions (RBAC layer)
begin;

create table if not exists public.role_permissions (
    role     varchar not null,
    action   varchar not null,
    allowed  boolean not null default false,
    primary key (role, action),
    constraint role_permissions_role_check check (role in (
        'Accountant', 'Admin', 'Auditor', 'Compliance Officer',
        'Finance Manager', 'HR Manager', 'IT Administrator',
        'Legal Advisor', 'Operations Head', 'Tax Consultant')),
    constraint role_permissions_action_check check (action in (
        'READ', 'DOWNLOAD', 'UPLOAD', 'APPROVE', 'SHARE', 'DELETE'))
);

alter table public.role_permissions enable row level security;

drop policy if exists role_permissions_read_authenticated on public.role_permissions;
create policy role_permissions_read_authenticated
    on public.role_permissions for select
    to authenticated
    using (true);

insert into public.role_permissions (role, action, allowed)
select r.role, a.action, (a.action = any (r.allowed_actions))
from (values
    ('Admin',              array['READ','DOWNLOAD','UPLOAD','APPROVE','SHARE','DELETE']),
    ('IT Administrator',   array['READ','DOWNLOAD','UPLOAD','SHARE']),
    ('Compliance Officer', array['READ','DOWNLOAD','UPLOAD','APPROVE','SHARE']),
    ('Legal Advisor',      array['READ','DOWNLOAD','UPLOAD','SHARE']),
    ('Operations Head',    array['READ','DOWNLOAD','UPLOAD','SHARE']),
    ('Finance Manager',    array['READ','DOWNLOAD','UPLOAD','APPROVE']),
    ('Accountant',         array['READ','DOWNLOAD','UPLOAD']),
    ('Tax Consultant',     array['READ','DOWNLOAD','UPLOAD']),
    ('Auditor',            array['READ','DOWNLOAD']),
    ('HR Manager',         array['READ','DOWNLOAD'])
) as r(role, allowed_actions)
cross join (values ('READ'), ('DOWNLOAD'), ('UPLOAD'), ('APPROVE'), ('SHARE'), ('DELETE')) as a(action)
on conflict (role, action) do update set allowed = excluded.allowed;

commit;
