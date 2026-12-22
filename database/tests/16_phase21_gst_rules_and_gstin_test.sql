-- Test 16 - Phase 21 GSTIN Checksum Vectors, gst_rules Admin Audit,
-- and Versioned Due-Date Calendar (rolled back)
begin;

create temp table results (
    n           int,
    check_name  text,
    expected    text,
    actual      text
);

do $$
declare
    v_valid_1  text := '29ABCDE1234F1Z' || public.app_gstin_checksum_char('29ABCDE1234F1Z');
    v_valid_2  text := '27PQRSX5678L1Z' || public.app_gstin_checksum_char('27PQRSX5678L1Z');
    v_bad_chk  text := '29ABCDE1234F1Z' || case when public.app_gstin_checksum_char('29ABCDE1234F1Z') = 'A' then 'B' else 'A' end;
    v_auth     uuid;
    v_ok       boolean;
    v_due_1    date;
    v_due_2    date;
    v_audit_cnt int;
begin
    -- 1. Shared GSTIN test vectors (matching TypeScript)
    insert into results values
        (1, 'valid GSTIN 29ABCDE1234F1Z?', 'true', public.app_is_valid_gstin(v_valid_1)::text),
        (2, 'valid GSTIN 27PQRSX5678L1Z?', 'true', public.app_is_valid_gstin(v_valid_2)::text),
        (3, 'invalid checksum rejected', 'false', public.app_is_valid_gstin(v_bad_chk)::text),
        (4, 'invalid state code 99 rejected', 'false', public.app_is_valid_gstin('99ABCDE1234F1Z' || coalesce(public.app_gstin_checksum_char('99ABCDE1234F1Z'), '0'))::text),
        (5, 'short GSTIN rejected', 'false', public.app_is_valid_gstin('29ABCDE1234F1Z')::text);

    -- 2. Non-admin (DEMO003) blocked from inserting into gst_rules
    select auth_user_id into v_auth from public.users where user_id = 'DEMO003';
    perform set_config('request.jwt.claims',
        json_build_object('sub', v_auth, 'role', 'authenticated', 'aal', 'aal1')::text, true);
    set local role authenticated;
    begin
        insert into public.gst_rules
            (rule_id, rule_key, rule_value, effective_from, source_reference, status)
        values
            ('RULE_BAD', 'GSTR3B_MONTHLY_DUE', '{"day_of_month": 25, "month_offset": 1}'::jsonb,
             '2026-10-01', 'Unauthorized', 'verified');
        v_ok := true;
    exception when insufficient_privilege then
        v_ok := false;
    end;
    reset role;
    insert into results values (6, 'non-admin blocked from editing gst_rules', 'false', v_ok::text);

    -- 3. Due date before rule override (September 2026 GSTR-3B Monthly -> 2026-10-20)
    v_due_1 := public.app_compute_gst_due_date('GSTR-3B', 'September 2026', 'MONTHLY');

    -- Admin (DEMO001) adds a new effective-dated rule (25th from 2026-09-01) -> audited + changes result
    select auth_user_id into v_auth from public.users where user_id = 'DEMO001';
    perform set_config('request.jwt.claims',
        json_build_object('sub', v_auth, 'role', 'authenticated', 'aal', 'aal1')::text, true);
    set local role authenticated;
    insert into public.gst_rules
        (rule_id, rule_key, rule_value, effective_from, source_reference, verified_date, status)
    values
        ('RULE_GSTR3B_M_V2', 'GSTR3B_MONTHLY_DUE', '{"day_of_month": 25, "month_offset": 1}'::jsonb,
         '2026-09-01', 'Extension Notification 2026', '2026-12-22', 'verified');
    reset role;

    v_due_2 := public.app_compute_gst_due_date('GSTR-3B', 'September 2026', 'MONTHLY');

    select count(*) into v_audit_cnt
    from public.audit_logs
    where action = 'GST_RULE_INSERT' and prev_hash is not null;

    insert into results values
        (7, 'GSTR-3B Sep 2026 default due date', '2026-10-20', v_due_1::text),
        (8, 'GSTR-3B Sep 2026 due date after rule change', '2026-10-25', v_due_2::text),
        (9, 'gst_rules change logged to audit_logs', 'true', (v_audit_cnt >= 1)::text);
end
$$;

select *, (expected = actual) as as_expected from results order by n;

rollback;

