-- Policies 01 - access decision function + RLS on documents
-- Rules: same organization only -> explicit Deny wins -> RBAC baseline or explicit Allow -> else no.
-- 'All Organizations' scope is treated as 'Own Organization' (tenant isolation is a hard rule).
-- approval_required is stored but not enforced here (approval workflow comes later).
begin;

create or replace function public.app_period_start(p_period text)
returns date
language plpgsql
stable
set search_path = public
as $$
begin
    if p_period is null or upper(p_period) = 'NA' then
        return null;
    end if;
    return to_date(p_period, 'FMMonth YYYY');
exception when others then
    return null;
end;
$$;

create or replace function public.app_period_matches(p_rule text, p_period text)
returns boolean
language plpgsql
stable
set search_path = public
as $$
declare
    d date := public.app_period_start(p_period);
begin
    if p_rule = 'Any' or d is null then
        return true;
    elsif p_rule = 'Current Quarter' then
        return date_trunc('quarter', d) = date_trunc('quarter', current_date);
    elsif p_rule = 'Current Year' then
        return extract(year from d) = extract(year from current_date);
    elsif p_rule = 'Last 3 Years' then
        return d >= (current_date - interval '3 years')::date;
    end if;
    return false;
end;
$$;

create or replace function public.app_is_allowed(
    p_action          text,
    p_document_type   text,
    p_classification  text,
    p_organization_id text,
    p_owner_user_id   text,
    p_filing_period   text
)
returns boolean
language plpgsql
stable
security definer
set search_path = public
as $$
declare
    v_role  text := public.app_current_role()::text;
    v_org   text := public.app_current_org_id()::text;
    v_user  text := public.app_current_user_id()::text;
    v_dept  text;
    v_owner_dept text;
    v_baseline boolean := false;
begin
    if v_role is null or v_org is null then
        return false;
    end if;

    -- 1. tenant isolation (hard rule)
    if p_organization_id is distinct from v_org then
        return false;
    end if;

    select department into v_dept       from public.users where user_id = v_user;
    select department into v_owner_dept from public.users where user_id = p_owner_user_id;

    -- 2. explicit Deny always wins
    if exists (
        select 1 from public.access_policies ap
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
    ) then
        return false;
    end if;

    -- 3a. RBAC baseline
    select rp.allowed into v_baseline
    from public.role_permissions rp
    where rp.role = v_role and rp.action = p_action;

    if coalesce(v_baseline, false) then
        return true;
    end if;

    -- 3b. ABAC exception: explicit Allow
    return exists (
        select 1 from public.access_policies ap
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
    );
end;
$$;

do $$
declare p record;
begin
    for p in select policyname from pg_policies
             where schemaname = 'public' and tablename = 'documents'
    loop
        execute format('drop policy %I on public.documents', p.policyname);
    end loop;
end
$$;

create policy documents_select on public.documents
    for select to authenticated
    using (public.app_is_allowed('READ', document_type, classification,
                                 organization_id, owner_user_id, filing_period));

create policy documents_insert on public.documents
    for insert to authenticated
    with check (public.app_is_allowed('UPLOAD', document_type, classification,
                                      organization_id, owner_user_id, filing_period));

create policy documents_update on public.documents
    for update to authenticated
    using (public.app_is_allowed('UPLOAD', document_type, classification,
                                 organization_id, owner_user_id, filing_period)
        or public.app_is_allowed('APPROVE', document_type, classification,
                                 organization_id, owner_user_id, filing_period))
    with check (public.app_is_allowed('UPLOAD', document_type, classification,
                                      organization_id, owner_user_id, filing_period)
             or public.app_is_allowed('APPROVE', document_type, classification,
                                      organization_id, owner_user_id, filing_period));

create policy documents_delete on public.documents
    for delete to authenticated
    using (public.app_is_allowed('DELETE', document_type, classification,
                                 organization_id, owner_user_id, filing_period));

commit;
