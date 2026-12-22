-- Phase 6 - In-app notifications Realtime + delivery/retry tracking
begin;

-- 1. Enable Supabase Realtime on public.notifications
do $$
begin
    if not exists (
        select 1 from pg_publication_tables
        where pubname = 'supabase_realtime'
          and schemaname = 'public'
          and tablename = 'notifications'
    ) then
        alter publication supabase_realtime add table public.notifications;
    end if;
end
$$;

-- 2. Delivery & retry tracking columns
alter table public.notifications
    add column if not exists retry_count         smallint not null default 0,
    add column if not exists max_retries         smallint not null default 3,
    add column if not exists next_retry_at       timestamptz,
    add column if not exists last_error          text,
    add column if not exists provider_message_id text;

create index if not exists idx_notifications_pending_retry
    on public.notifications(status, next_retry_at)
    where status in ('Pending', 'Failed');

-- 3. Mark all own unread notifications as read (respects notifications_update_own RLS)
create or replace function public.app_mark_all_notifications_read()
returns integer
language plpgsql
security invoker
set search_path = public
as $$
declare
    v_count integer;
begin
    update public.notifications
    set read_at = now()
    where recipient_user_id = public.app_current_user_id()::text
      and read_at is null;

    get diagnostics v_count = row_count;
    return v_count;
end;
$$;

grant execute on function public.app_mark_all_notifications_read() to authenticated;

commit;

