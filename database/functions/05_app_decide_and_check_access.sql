-- Functions 05 - Phase 10 Explainable Context-Aware ABAC (app_decide + app_check_access)
-- Keeps app_is_allowed() as a thin wrapper around app_decide() so existing RLS policies
-- and tests 01, 02, 03 continue to work identically.
begin;

-- ---------------------------------------------------------------------
-- 1. Request context helpers (MFA assurance level & client IP)
-- ---------------------------------------------------------------------
create or replace function public.app_request_aal()
returns text
language plpgsql
stable
set search_path = public
as $$
declare
    v_claims text := nullif(current_setting('request.jwt.claims', true), '');
begin
    if v_claims is null then
        return 'aal1';
    end if;
    return coalesce(nullif(v_claims::jsonb->>'aal', ''), 'aal1');
exception when others then
    return 'aal1';
end;
$$;

create or replace function public.app_request_ip()
returns inet
language plpgsql
stable
set search_path = public
as $$
declare
    v_headers text := nullif(current_setting('request.headers', true), '');
    v_raw_ip  text;
begin
    if v_headers is null then
        return null;
    end if;
    v_raw_ip := coalesce(
        nullif(trim(split_part(v_headers::jsonb->>'x-forwarded-for', ',', 1)), ''),
        nullif(trim(v_headers::jsonb->>'x-real-ip'), '')
    );
    if v_raw_ip is null then
        return null;
    end if;
    return v_raw_ip::inet;
exception when others then
    return null;
end;
$$;

-- ---------------------------------------------------------------------
-- 2. Explainable decision engine: app_decide(...)
-- ---------------------------------------------------------------------
create or replace function public.app_decide(
    p_action          text,
    p_document_type   text,
    p_classification  text,
    p_organization_id text,
    p_owner_user_id   text,
    p_filing_period   text
)
returns jsonb
language plpgsql
stable
security definer
set search_path = public
as $$
declare
    v_role        text := public.app_current_role()::text;
    v_org         text := public.app_current_org_id()::text;
    v_user        text := public.app_current_user_id()::text;
    v_aal         text := public.app_request_aal();
    v_ip          inet := public.app_request_ip();
    v_dept        text;
    v_owner_dept  text;
    v_deny_id     text;
    v_allow_id    text;
    v_baseline    boolean := false;
    v_base_allow  boolean := false;
    v_base_code   text;
    v_base_layer  text;
    v_base_rule   text;
    v_ctx         record;
    v_ctx_ok      boolean;
    v_tz          text;
    v_hour        integer;
    v_start_h     integer;
    v_end_h       integer;
    v_min_aal     text;
    v_zone_id     text;
    v_ctx_meta    jsonb;
begin
    v_ctx_meta := jsonb_build_object(
        'aal', v_aal,
        'client_ip', coalesce(v_ip::text, 'unknown'),
        'evaluated_at', now()
    );

    -- 1. Authentication check
    if v_role is null or v_org is null then
        return jsonb_build_object(
            'allowed', false,
            'reason_code', 'DENY_UNAUTHENTICATED',
            'reason_text', 'No authenticated user profile or organization in session',
            'matched_rule_id', null,
            'layer', 'tenant',
            'context', v_ctx_meta
        );
    end if;

    -- 2. Tenant isolation (hard rule)
    if p_organization_id is distinct from v_org then
        return jsonb_build_object(
            'allowed', false,
            'reason_code', 'DENY_TENANT_ISOLATION',
            'reason_text', format('Document belongs to organization %s, not %s', p_organization_id, v_org),
            'matched_rule_id', null,
            'layer', 'tenant',
            'context', v_ctx_meta
        );
    end if;

    select department into v_dept       from public.users where user_id = v_user;
    select department into v_owner_dept from public.users where user_id = p_owner_user_id;

    -- 3. Explicit ABAC Deny always wins
    select ap.policy_id into v_deny_id
    from public.access_policies ap
    where ap.role = v_role
      and ap.document_type = p_document_type
      and ap.action = p_action
      and ap.classification = p_classification
      and ap.decision = 'Deny'
      and public.app_period_matches(ap.filing_period, p_filing_period)
      and case ap.organization_scope
            when 'Department Wide'         then v_owner_dept is not distinct from v_dept
            when 'Assigned Documents Only' then p_owner_user_id is not distinct from v_user
            else true
          end
    limit 1;

    if v_deny_id is not null then
        return jsonb_build_object(
            'allowed', false,
            'reason_code', 'DENY_ABAC_RULE',
            'reason_text', format('Explicit ABAC Deny rule %s blocks %s on %s (%s)', v_deny_id, p_action, p_document_type, p_classification),
            'matched_rule_id', v_deny_id,
            'layer', 'ABAC deny',
            'context', v_ctx_meta
        );
    end if;

    -- 4a. RBAC baseline
    select rp.allowed into v_baseline
    from public.role_permissions rp
    where rp.role = v_role and rp.action = p_action;

    if coalesce(v_baseline, false) then
        v_base_allow := true;
        v_base_code  := 'ALLOW_RBAC';
        v_base_layer := 'RBAC';
        v_base_rule  := v_role || ':' || p_action;
    else
        -- 4b. ABAC explicit Allow
        select ap.policy_id into v_allow_id
        from public.access_policies ap
        where ap.role = v_role
          and ap.document_type = p_document_type
          and ap.action = p_action
          and ap.classification = p_classification
          and ap.decision = 'Allow'
          and public.app_period_matches(ap.filing_period, p_filing_period)
          and case ap.organization_scope
                when 'Department Wide'         then v_owner_dept is not distinct from v_dept
                when 'Assigned Documents Only' then p_owner_user_id is not distinct from v_user
                else true
              end
        limit 1;

        if v_allow_id is not null then
            v_base_allow := true;
            v_base_code  := 'ALLOW_ABAC';
            v_base_layer := 'ABAC allow';
            v_base_rule  := v_allow_id;
        end if;
    end if;

    if not v_base_allow then
        return jsonb_build_object(
            'allowed', false,
            'reason_code', 'DENY_NO_MATCH',
            'reason_text', format('Role %s is not permitted to %s %s (%s)', v_role, p_action, p_document_type, p_classification),
            'matched_rule_id', null,
            'layer', 'RBAC',
            'context', v_ctx_meta
        );
    end if;

    -- 5. Context-aware rules (MFA_REQUIRED, TIME_WINDOW, NETWORK_ZONE)
    for v_ctx in
        select *
        from public.access_context_rules r
        where r.is_active = true
          and r.role in ('ANY', v_role)
          and r.document_type in ('ANY', p_document_type)
          and r.classification in ('ANY', p_classification)
          and r.action in ('ANY', p_action)
        order by r.priority asc, r.rule_id asc
    loop
        v_ctx_ok := true;

        if v_ctx.condition_type = 'MFA_REQUIRED' then
            v_min_aal := coalesce(v_ctx.parameters->>'min_aal', 'aal2');
            v_ctx_ok  := (v_aal = v_min_aal);
            if not v_ctx_ok and v_ctx.decision = 'Deny' then
                return jsonb_build_object(
                    'allowed', false,
                    'reason_code', 'DENY_CONTEXT_MFA',
                    'reason_text', format('MFA (%s) is required for %s on %s documents (current: %s)', v_min_aal, p_action, p_classification, v_aal),
                    'matched_rule_id', v_ctx.rule_id,
                    'layer', 'context deny',
                    'context', v_ctx_meta
                );
            end if;

        elsif v_ctx.condition_type = 'TIME_WINDOW' then
            v_tz      := coalesce(v_ctx.parameters->>'tz', 'UTC');
            v_start_h := coalesce((v_ctx.parameters->>'start_hour')::integer, 0);
            v_end_h   := coalesce((v_ctx.parameters->>'end_hour')::integer, 24);
            v_hour    := extract(hour from (now() at time zone v_tz))::integer;
            v_ctx_ok  := (v_hour >= v_start_h and v_hour < v_end_h);
            if not v_ctx_ok and v_ctx.decision = 'Deny' then
                return jsonb_build_object(
                    'allowed', false,
                    'reason_code', 'DENY_CONTEXT_TIME',
                    'reason_text', format('Action %s is only allowed between %s:00 and %s:00 %s (current hour: %s)', p_action, v_start_h, v_end_h, v_tz, v_hour),
                    'matched_rule_id', v_ctx.rule_id,
                    'layer', 'context deny',
                    'context', v_ctx_meta
                );
            end if;

        elsif v_ctx.condition_type = 'NETWORK_ZONE' then
            v_zone_id := nullif(v_ctx.parameters->>'zone_id', '');
            v_ctx_ok  := v_ip is not null and exists (
                select 1 from public.network_zones nz
                where nz.is_trusted = true
                  and (nz.organization_id is null or nz.organization_id = v_org)
                  and (v_zone_id is null or nz.zone_id = v_zone_id)
                  and v_ip <<= nz.cidr
            );
            if not v_ctx_ok and v_ctx.decision = 'Deny' then
                return jsonb_build_object(
                    'allowed', false,
                    'reason_code', 'DENY_CONTEXT_NETWORK',
                    'reason_text', format('Client IP %s is not in an allowed trusted network zone', coalesce(v_ip::text, 'unknown')),
                    'matched_rule_id', v_ctx.rule_id,
                    'layer', 'context deny',
                    'context', v_ctx_meta
                );
            end if;
        end if;
    end loop;

    return jsonb_build_object(
        'allowed', true,
        'reason_code', v_base_code,
        'reason_text', format('Allowed by %s (%s)', v_base_layer, v_base_rule),
        'matched_rule_id', v_base_rule,
        'layer', v_base_layer,
        'context', v_ctx_meta
    );
end;
$$;

grant execute on function public.app_decide(text, text, text, text, text, text) to authenticated, service_role;

-- ---------------------------------------------------------------------
-- 3. Keep app_is_allowed() as a thin wrapper around app_decide()
-- ---------------------------------------------------------------------
create or replace function public.app_is_allowed(
    p_action          text,
    p_document_type   text,
    p_classification  text,
    p_organization_id text,
    p_owner_user_id   text,
    p_filing_period   text
)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
    select coalesce(
        (public.app_decide(
            p_action, p_document_type, p_classification,
            p_organization_id, p_owner_user_id, p_filing_period
        )->>'allowed')::boolean,
        false
    );
$$;

-- ---------------------------------------------------------------------
-- 4. Frontend RPC: app_check_access(document_id, action)
--    Returns explanation JSON and logs denied & download attempts to audit_logs
-- ---------------------------------------------------------------------
create or replace function public.app_check_access(
    p_document_id         text,
    p_action              text default 'READ',
    p_network_device_data text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
    v_doc      record;
    v_decision jsonb;
    v_allowed  boolean;
    v_user     text := public.app_current_user_id()::text;
    v_reason   text;
begin
    select * into v_doc
    from public.documents
    where document_id = p_document_id;

    if not found then
        return jsonb_build_object(
            'allowed', false,
            'reason_code', 'DENY_NOT_FOUND',
            'reason_text', format('Document %s not found', p_document_id),
            'matched_rule_id', null,
            'layer', 'tenant'
        );
    end if;

    v_decision := public.app_decide(
        p_action,
        v_doc.document_type,
        v_doc.classification,
        v_doc.organization_id,
        v_doc.owner_user_id,
        v_doc.filing_period
    );

    v_allowed := coalesce((v_decision->>'allowed')::boolean, false);
    v_reason  := left(
        (v_decision->>'reason_code') || ': ' || (v_decision->>'reason_text'),
        250
    );

    if (not v_allowed) or p_action in ('DOWNLOAD', 'READ') then
        perform public.app_append_audit_log(
            v_user,
            v_doc.organization_id,
            v_doc.document_id,
            p_action,
            case when v_allowed then 'ALLOWED' else 'DENIED' end,
            v_reason,
            coalesce(p_network_device_data, v_decision->'context'->>'client_ip')
        );
    end if;

    return v_decision;
end;
$$;

revoke all on function public.app_check_access(text, text, text) from public, anon;
grant execute on function public.app_check_access(text, text, text) to authenticated, service_role;

commit;

