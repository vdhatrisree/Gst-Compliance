-- Test 13 - Phase 17 extraction_results RLS & human confirmation (rolled back)
begin;

create temp table results (
    n           int,
    check_name  text,
    expected    text,
    actual      text
);

do $$
declare
    v_auth   uuid;
    v_gst_id text;
    v_ok     boolean;
begin
    -- 1. Seed a pending_review extraction for DTEST004 (ORG001)
    insert into public.extraction_results
        (extraction_id, document_id, organization_id, extracted_json, confidence, validation_flags, status)
    values (
        'EXTTEST01',
        'DTEST004',
        'ORG001',
        '{
            "gstin": "29ABCDE1234F1Z5",
            "return_type": "GSTR-1",
            "tax_period": "September 2026",
            "taxable_value": 100000,
            "cgst": 9000,
            "sgst": 9000,
            "igst": 0,
            "total_tax": 18000,
            "filing_date": "2026-10-10"
        }'::jsonb,
        0.950,
        '[]'::jsonb,
        'pending_review'
    );

    -- 2. Auditor (DEMO004, lacks UPLOAD) CANNOT confirm extraction
    select auth_user_id into v_auth from public.users where user_id = 'DEMO004';
    perform set_config('request.jwt.claims',
        json_build_object('sub', v_auth, 'role', 'authenticated', 'aal', 'aal1')::text, true);
    set local role authenticated;
    begin
        v_gst_id := public.app_confirm_extraction('EXTTEST01', 'confirmed');
        v_ok := true;
    exception when others then
        v_ok := false;
    end;
    reset role;
    insert into results values (1, 'Auditor blocked from confirming extraction', 'false', v_ok::text);

    -- 3. Accountant (DEMO003, has UPLOAD) CAN confirm extraction -> creates gst_compliance row
    select auth_user_id into v_auth from public.users where user_id = 'DEMO003';
    perform set_config('request.jwt.claims',
        json_build_object('sub', v_auth, 'role', 'authenticated', 'aal', 'aal1')::text, true);
    set local role authenticated;
    v_gst_id := public.app_confirm_extraction('EXTTEST01', 'confirmed');
    reset role;
    insert into results values (2, 'Accountant confirms extraction into gst_compliance', 'true', (v_gst_id is not null)::text);
end
$$;

select *, (expected = actual) as as_expected from results order by n;

rollback;

