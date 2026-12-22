-- Phase 7 - Audit hash-chain, controlled read/download logging, tamper verification,
-- and approval workflow enforcing access_policies.approval_required
begin;

-- ---------------------------------------------------------------------
-- 1. Append an entry to audit_logs with per-org advisory lock + SHA-256 chain
-- ---------------------------------------------------------------------
create or replace function public.app_append_audit_log(
    p_user_id             text,
    p_organization_id     text,
    p_document_id         text,
    p_action              text,
    p_decision            text,
    p_reason              text default null,
    p_network_device_data text default null
)
returns text
language plpgsql
security definer
set search_path = public
as $$
declare
    v_log_id    text;
    v_ts        timestamptz := clock_timestamp();
    v_prev_hash text;
    v_hash      text;
begin
    perform pg_advisory_xact_lock(hashtext(p_organization_id));

    select a.hash into v_prev_hash
    from public.audit_logs a
    where a.organization_id = p_organization_id
    order by a."timestamp" desc, a.log_id desc
    limit 1;

    v_prev_hash := coalesce(v_prev_hash, 'GENESIS');

    v_hash := encode(
        sha256(
            convert_to(
                v_prev_hash || '|' || v_ts::text || '|' || coalesce(p_user_id, 'SYSTEM') || '|' ||
                p_organization_id || '|' || p_document_id || '|' || p_action || '|' ||
                p_decision || '|' || coalesce(p_reason, ''),
                'UTF8'
            )
        ),
        'hex'
    );

    v_log_id := 'LOG' || substr(replace(gen_random_uuid()::text, '-', ''), 1, 7);

    insert into public.audit_logs (
        log_id, "timestamp", user_id, organization_id, document_id,
        action, decision, reason, network_device_data, prev_hash, hash
    )
    values (
        v_log_id, v_ts, p_user_id, p_organization_id, p_document_id,
        p_action, p_decision, p_reason, p_network_device_data, v_prev_hash, v_hash
    );

    return v_log_id;
end;
$$;

revoke all on function public.app_append_audit_log(text, text, text, text, text, text, text) from public, anon, authenticated;

-- ---------------------------------------------------------------------
-- 2. Controlled logging for READ and DOWNLOAD (RLS alone cannot log reads)
-- ---------------------------------------------------------------------
create or replace function public.app_log_document_access(
    p_document_id         text,
    p_action              text default 'READ',
    p_network_device_data text default null
)
returns boolean
language plpgsql
security definer
set search_path = public
as $$
declare
    v_doc     record;
    v_user_id text := public.app_current_user_id()::text;
    v_allowed boolean;
begin
    if p_action not in ('READ', 'DOWNLOAD') then
        raise exception 'Invalid access action: % (expected READ or DOWNLOAD)', p_action;
    end if;

    select * into v_doc
    from public.documents
    where document_id = p_document_id;

    if not found then
        return false;
    end if;

    v_allowed := public.app_is_allowed(
        p_action,
        v_doc.document_type,
        v_doc.classification,
        v_doc.organization_id,
        v_doc.owner_user_id,
        v_doc.filing_period
    );

    perform public.app_append_audit_log(
        v_user_id,
        v_doc.organization_id,
        v_doc.document_id,
        p_action,
        case when v_allowed then 'ALLOWED' else 'DENIED' end,
        case when v_allowed then 'Access granted' else 'Blocked by RBAC/ABAC policy' end,
        p_network_device_data
    );

    return v_allowed;
end;
$$;

grant execute on function public.app_log_document_access(text, text, text) to authenticated;

-- ---------------------------------------------------------------------
-- 3. Hash-chain tamper verification
-- ---------------------------------------------------------------------
create or replace function public.app_verify_audit_chain(
    p_organization_id text default null
)
returns table (
    organization_id  text,
    total_rows       bigint,
    broken_links     bigint,
    hash_mismatches  bigint,
    is_valid         boolean,
    first_bad_log_id text
)
language plpgsql
stable
security definer
set search_path = public
as $$
declare
    v_org      record;
    v_row      record;
    v_prev     text;
    v_expected text;
    v_total    bigint;
    v_broken   bigint;
    v_mismatch bigint;
    v_bad_id   text;
begin
    for v_org in
        select distinct a.organization_id
        from public.audit_logs a
        where p_organization_id is null or a.organization_id = p_organization_id
        order by a.organization_id
    loop
        v_prev     := null;
        v_total    := 0;
        v_broken   := 0;
        v_mismatch := 0;
        v_bad_id   := null;

        for v_row in
            select a.*
            from public.audit_logs a
            where a.organization_id = v_org.organization_id
            order by a."timestamp" asc, a.log_id asc
        loop
            v_total := v_total + 1;

            -- Only verify rows created with the hash chain (prev_hash is populated)
            if v_row.prev_hash is not null then
                if v_prev is not null and v_row.prev_hash is distinct from v_prev then
                    v_broken := v_broken + 1;
                    if v_bad_id is null then v_bad_id := v_row.log_id; end if;
                end if;

                v_expected := encode(
                    sha256(
                        convert_to(
                            v_row.prev_hash || '|' || v_row."timestamp"::text || '|' ||
                            coalesce(v_row.user_id, 'SYSTEM') || '|' ||
                            v_row.organization_id || '|' || v_row.document_id || '|' ||
                            v_row.action || '|' || v_row.decision || '|' ||
                            coalesce(v_row.reason, ''),
                            'UTF8'
                        )
                    ),
                    'hex'
                );

                if v_row.hash is distinct from v_expected then
                    v_mismatch := v_mismatch + 1;
                    if v_bad_id is null then v_bad_id := v_row.log_id; end if;
                end if;
            end if;

            v_prev := v_row.hash;
        end loop;

        organization_id  := v_org.organization_id;
        total_rows       := v_total;
        broken_links     := v_broken;
        hash_mismatches  := v_mismatch;
        is_valid         := (v_broken = 0 and v_mismatch = 0);
        first_bad_log_id := v_bad_id;
        return next;
    end loop;
end;
$$;

grant execute on function public.app_verify_audit_chain(text) to authenticated;

-- ---------------------------------------------------------------------
-- 4. Approval workflow helpers (enforces access_policies.approval_required)
-- ---------------------------------------------------------------------
create or replace function public.app_requires_approval(
    p_role            text,
    p_document_type   text,
    p_classification  text,
    p_action          text,
    p_filing_period   text
)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
    select exists (
        select 1
        from public.access_policies ap
        where ap.role = p_role
          and ap.document_type = p_document_type
          and ap.classification = p_classification
          and ap.action = p_action
          and ap.decision = 'Allow'
          and ap.approval_required = true
          and public.app_period_matches(ap.filing_period, p_filing_period)
    );
$$;

create or replace function public.app_decide_workflow(
    p_workflow_id text,
    p_decision    text,
    p_comments    text default null
)
returns boolean
language plpgsql
security definer
set search_path = public
as $$
declare
    v_wf   record;
    v_doc  record;
    v_user text := public.app_current_user_id()::text;
    v_role text := public.app_current_role()::text;
begin
    if p_decision not in ('Approved', 'Rejected', 'Resubmission Requested') then
        raise exception 'Invalid workflow decision: %', p_decision;
    end if;

    select * into v_wf from public.workflow_events where workflow_id = p_workflow_id;
    if not found then
        raise exception 'Workflow event % not found', p_workflow_id;
    end if;

    select * into v_doc from public.documents where document_id = v_wf.document_id;

    if not public.app_is_allowed(
        'APPROVE',
        v_doc.document_type,
        v_doc.classification,
        v_doc.organization_id,
        v_doc.owner_user_id,
        v_doc.filing_period
    ) then
        perform public.app_append_audit_log(
            v_user, v_doc.organization_id, v_doc.document_id,
            'APPROVE', 'DENIED', 'User lacks APPROVE permission'
        );
        raise exception 'Permission denied to approve document %', v_doc.document_id;
    end if;

    if v_wf.submitted_by = v_user and v_role <> 'Admin' then
        raise exception 'Separation of duties: submitter cannot approve own document';
    end if;

    update public.workflow_events
    set verified_by = v_user,
        verification_status = p_decision,
        approved_at = case when p_decision = 'Approved' then now() else null end,
        comments = coalesce(p_comments, comments)
    where workflow_id = p_workflow_id;

    if p_decision = 'Approved' then
        update public.documents
        set status = 'Active'
        where document_id = v_doc.document_id
          and status = 'Pending Review';
    end if;

    perform public.app_append_audit_log(
        v_user, v_doc.organization_id, v_doc.document_id,
        'APPROVE', 'ALLOWED', 'Workflow ' || p_workflow_id || ': ' || p_decision
    );

    return true;
end;
$$;

grant execute on function public.app_decide_workflow(text, text, text) to authenticated;

commit;

