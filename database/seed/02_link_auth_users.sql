-- Seed 02 - link Supabase Auth logins to profile rows (matched by email)
-- Create the logins first: Authentication -> Users -> Add user (tick Auto Confirm User)
update public.users u
set auth_user_id = a.id
from auth.users a
where lower(a.email) = lower(u.email)
  and u.auth_user_id is null
  and u.user_id in ('DEMO005','DEMO006','DEMO007','DEMO008','DEMO009','DEMO010','U088','U041');

-- Verification: expect 12 rows, all with a login
select u.user_id, u.organization_id, u.role, u.email, (u.auth_user_id is not null) as has_login
from public.users u
where u.auth_user_id is not null
order by u.organization_id, u.user_id;
