-- Test 07 - Phase 7 audit triggers, hash-chain verification, tamper detection,
-- controlled download logging, and approval workflow (rolled back)
begin;

create temp table results (
    n           int,
    check_name  text,
    expected    text,
    actual      text
);

do $$
declare
    v_auth       uuid;
    v_doc_id     text := 'DT70001';
    v_wf_id      text;
    v_log_cnt    int;
    v_wf_status  text;
    v_doc_status text;
    v_valid_1    boolean;
    v_valid_2    boolean;
    v_dl_ok      boolean;
    v_bad_id     text;
begin
    -- 1. Uploader DEMO003 inserts a document -> audit_logs + workflow_events created
    select auth_user_id into v_auth from public.users where user_id = 'DEMO003';
    perform set_config('request.jwt.claims',
        json_build_object('sub', v_auth, 'role', 'authenticated')::text, true);
    set local role authenticated;

    insert into public.documents
        (document_id, organization_id, document_name, document_type, subtype,
         issue_date, authority, owner_user_id, classification, status)
    values
        (v_doc_id, 'ORG001', 'PHASE7_TEST.pdf', 'GST Return', 'GSTR-1',
         current_date, 'GST Portal', 'DEMO003', 'Internal', 'Active');

    -- 2. Controlled download logging
    v_dl_ok := public.app_log_document_access(v_doc_id, 'DOWNLOAD', '127.0.0.1');
    reset role;

    select count(*) into v_log_cnt
    from public.audit_logs
    where document_id = v_doc_id and prev_hash is not null;

    insert into results values
        (1, 'download access logged & allowed', 'true', v_dl_ok::text),
        (2, 'audit_logs chained entries created (>=2)', 'true', (v_log_cnt >= 2)::text);

    -- 3. Verify hash chain is valid before tampering
    select is_valid into v_valid_1
    from public.app_verify_audit_chain('ORG001');
    insert into results values (3, 'audit hash chain valid', 'true', v_valid_1::text);

    -- 4. Simulate tampering on one chained row -> verify detects it
    update public.audit_logs
    set reason = 'TAMPERED_REASON'
    where document_id = v_doc_id and action = 'UPLOAD';

    select is_valid, first_bad_log_id into v_valid_2, v_bad_id
    from public.app_verify_audit_chain('ORG001');
    insert into results values
        (4, 'tamper detection flags invalid chain', 'false', v_valid_2::text),
        (5, 'tamper detection identifies bad row', 'true', (v_bad_id is not null)::text);

    -- 5. Approval workflow: set workflow to Pending Review, Admin approves it
    select workflow_id into v_wf_id
    from public.workflow_events where document_id = v_doc_id limit 1;

    update public.documents set status = 'Pending Review' where document_id = v_doc_id;
    update public.workflow_events set verification_status = 'Pending Review', verified_by = null, approved_at = null
    where workflow_id = v_wf_id;

    select auth_user_id into v_auth from public.users where user_id = 'DEMO001';
    perform set_config('request.jwt.claims',
        json_build_object('sub', v_auth, 'role', 'authenticated')::text, true);
    set local role authenticated;
    perform public.app_decide_workflow(v_wf_id, 'Approved', 'Verified by Admin');
    reset role;

    select verification_status into v_wf_status from public.workflow_events where workflow_id = v_wf_id;
    select status into v_doc_status from public.documents where document_id = v_doc_id;

    insert into results values
        (6, 'workflow_events approved', 'Approved', v_wf_status),
        (7, 'document activated on approval', 'Active', v_doc_status);
end
$$;

select *, (expected = actual) as as_expected from results order by n;

rollback;

