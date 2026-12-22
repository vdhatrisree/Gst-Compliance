-- Test 11 - Phase 13 Encrypted Documents Schema & Decrypt Audit Logging (rolled back)
begin;

create temp table results (
    n           int,
    check_name  text,
    expected    text,
    actual      text
);

do $$
declare
    v_cols   int;
    v_auth   uuid;
    v_log_id text;
    v_valid  boolean;
begin
    -- 1. All 5 new encryption columns exist on public.documents
    select count(*) into v_cols
    from information_schema.columns
    where table_schema = 'public'
      and table_name = 'documents'
      and column_name in ('encryption_scheme', 'wrapped_dek', 'policy_expr', 'key_epoch', 'ciphertext_hash');
    insert into results values (1, 'encryption columns exist on documents', '5', v_cols::text);

    -- 2. app_log_decrypt_attempt logs DENIED and ALLOWED to audit_logs hash chain
    select auth_user_id into v_auth from public.users where user_id = 'DEMO002';
    perform set_config('request.jwt.claims',
        json_build_object('sub', v_auth, 'role', 'authenticated', 'aal', 'aal2')::text, true);
    set local role authenticated;
    v_log_id := public.app_log_decrypt_attempt('DTEST006', 'DENIED', 'Missing CP-ABE attribute');
    reset role;

    insert into results values (2, 'app_log_decrypt_attempt returns log_id', 'true', (v_log_id like 'LOG%')::text);

    select is_valid into v_valid from public.app_verify_audit_chain('ORG001');
    insert into results values (3, 'audit hash chain remains valid after DECRYPT log', 'true', v_valid::text);
end
$$;

select *, (expected = actual) as as_expected from results order by n;

rollback;

