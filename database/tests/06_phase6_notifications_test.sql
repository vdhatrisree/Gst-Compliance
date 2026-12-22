-- Test 06 - Phase 6 notifications Realtime publication, retry columns,
-- and app_mark_all_notifications_read() (rolled back)
begin;

create temp table results (
    n           int,
    check_name  text,
    expected    text,
    actual      text
);

do $$
declare
    v_pub    boolean;
    v_cols   int;
    v_auth   uuid;
    v_marked int;
    v_other  timestamptz;
begin
    -- 1. notifications is in supabase_realtime publication
    select exists (
        select 1 from pg_publication_tables
        where pubname = 'supabase_realtime'
          and schemaname = 'public'
          and tablename = 'notifications'
    ) into v_pub;
    insert into results values (1, 'supabase_realtime includes notifications', 'true', v_pub::text);

    -- 2. Retry / delivery columns exist
    select count(*) into v_cols
    from information_schema.columns
    where table_schema = 'public'
      and table_name = 'notifications'
      and column_name in ('retry_count','max_retries','next_retry_at','last_error','provider_message_id');
    insert into results values (2, 'retry tracking columns exist', '5', v_cols::text);

    -- 3. app_mark_all_notifications_read() marks only own unread rows
    select auth_user_id into v_auth from public.users where user_id = 'DEMO003';
    perform set_config('request.jwt.claims',
        json_build_object('sub', v_auth, 'role', 'authenticated')::text, true);
    set local role authenticated;

    v_marked := public.app_mark_all_notifications_read();
    reset role;

    select read_at into v_other from public.notifications where notification_id = 'NTEST001';
    insert into results values
        (3, 'DEMO003 marked own unread notification', 'true', (v_marked >= 1)::text),
        (4, 'other user notification untouched', 'true', (v_other is null)::text);
end
$$;

select *, (expected = actual) as as_expected from results order by n;

rollback;

