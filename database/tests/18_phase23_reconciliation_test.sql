-- Test 18 - Phase 23 Reconciliation RLS & Audit Chain (rolled back)
begin;

create temp table results (
    n           int,
    check_name  text,
    expected    text,
    actual      text
);

do $$
declare
    v_auth    uuid;
    v_cnt_01  int;
    v_cnt_88  int;
    v_ok      boolean;
    v_log_id  text;
    v_valid   boolean;
begin
    -- 1. Seed purchase_invoice & gstr2b_entry in ORG001
    insert into public.purchase_invoices
        (invoice_id, organization_id, supplier_gstin, invoice_number, invoice_date,
         tax_period, taxable_value, cgst, sgst, igst, total_tax, itc_claimed)
    values
        ('PINV_T1', 'ORG001', '29ABCDE1234F1ZW', 'INV-001', '2026-09-05',
         'September 2026', 10000, 900, 900, 0, 1800, 1800);

    -- 2. ORG001 Accountant (DEMO003) reads ORG001 invoice
    select auth_user_id into v_auth from public.users where user_id = 'DEMO003';
    perform set_config('request.jwt.claims',
        json_build_object('sub', v_auth, 'role', 'authenticated', 'aal', 'aal1')::text, true);
    set local role authenticated;
    select count(*) into v_cnt_01 from public.purchase_invoices where invoice_id = 'PINV_T1';
    v_log_id := public.app_log_reconciliation_run('RUN_T1', 1800.00);
    reset role;

    -- 3. ORG088 user (U041) blocked from ORG001 invoice
    select auth_user_id into v_auth from public.users where user_id = 'U041';
    perform set_config('request.jwt.claims',
        json_build_object('sub', v_auth, 'role', 'authenticated', 'aal', 'aal1')::text, true);
    set local role authenticated;
    select count(*) into v_cnt_88 from public.purchase_invoices where invoice_id = 'PINV_T1';
    reset role;

    -- 4. Auditor (DEMO004) blocked from inserting purchase_invoices
    select auth_user_id into v_auth from public.users where user_id = 'DEMO004';
    perform set_config('request.jwt.claims',
        json_build_object('sub', v_auth, 'role', 'authenticated', 'aal', 'aal1')::text, true);
    set local role authenticated;
    begin
        insert into public.purchase_invoices
            (invoice_id, organization_id, supplier_gstin, invoice_number, invoice_date,
             tax_period, taxable_value, total_tax, itc_claimed)
        values
            ('PINV_BAD', 'ORG001', '29ABCDE1234F1ZW', 'INV-999', '2026-09-05',
             'September 2026', 100, 18, 18);
        v_ok := true;
    exception when insufficient_privilege then
        v_ok := false;
    end;
    reset role;

    select is_valid into v_valid from public.app_verify_audit_chain('ORG001');

    insert into results values
        (1, 'ORG001 Accountant reads ORG001 purchase_invoice', '1', v_cnt_01::text),
        (2, 'ORG088 user blocked from ORG001 purchase_invoice', '0', v_cnt_88::text),
        (3, 'Auditor blocked from inserting purchase_invoice', 'false', v_ok::text),
        (4, 'Reconciliation run logged to audit_logs', 'true', (v_log_id like 'LOG%')::text),
        (5, 'ORG001 audit chain valid', 'true', v_valid::text);
end
$$;

select *, (expected = actual) as as_expected from results order by n;

rollback;

