-- Cron 01 - Daily compliance check job via pg_cron
-- Runs daily at 02:00 UTC (07:30 IST) to create due renewals, update escalation levels,
-- and queue reminder / overdue notifications.
begin;

create extension if not exists pg_cron with schema extensions;

do $$
declare
    v_job_id bigint;
begin
    select jobid into v_job_id
    from cron.job
    where jobname = 'daily-compliance-check';

    if v_job_id is not null then
        perform cron.unschedule(v_job_id);
    end if;
end
$$;

select cron.schedule(
    'daily-compliance-check',
    '0 2 * * *',
    $$select public.run_compliance_check();$$
);

commit;

