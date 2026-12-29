-- Wind-down cleanup (20261229000000): weekly plans stop after last_date, and cron history is trimmed.
-- The email-only sign-up hook is in auth_hook.test.sql.
begin;
create extension if not exists pgtap with schema extensions;
select plan(6);

select is((select count(*) from public.universities where sso_provider is not null), 0::bigint, 'no campus has an SSO provider');

-- Three tennis plans for the same weekday: one with no last day, one whose last day is its next date,
-- and one whose last day is the day before.
create temp table t_next on commit drop as
select private.next_recurring_start(1::smallint, '18:00', 'America/Monterrey', now()) as at;
insert into private.recurring_plans (university_id, host_id, activity_slug, title, weekday, local_time,
                                     duration_minutes, capacity, place_name, place_address, lat, lng, last_date)
select u.id, '5e000000-0000-4000-8000-000000000001', 'tennis', v.title, 1, '18:00', 60, 4,
       'CDB II', 'Calle Luis Elizondo 427, Monterrey', 25.6508, -100.28579, v.last_date
from public.universities u
cross join (select 'Sin fin' as title, null::date as last_date
            union all select 'Última semana', (at at time zone 'America/Monterrey')::date from t_next
            union all select 'Terminado', (at at time zone 'America/Monterrey')::date - 1 from t_next) v
where u.email_domain = 'tec.mx';
create function pg_temp.posted(p_title text) returns bigint language sql as $$
    select count(*) from private.recurring_plan_games l
    join private.recurring_plans p on p.id = l.plan_id where p.title = p_title
$$;
create function pg_temp.later(p_title text) returns bigint language sql as $$
    select count(*) from private.recurring_plan_games l
    join private.recurring_plans p on p.id = l.plan_id
    where p.title = p_title and l.starts_at > (select at from t_next)
$$;

select is(private.post_recurring_plans(), 2, 'plans still within their last day are posted');
select is(pg_temp.posted('Terminado'), 0::bigint, 'the one past it isn''t');
-- The job deletes past weeks nobody joined, so count only the weeks after the first.
select private.post_recurring_plans(now() + interval '8 days');
select is(pg_temp.later('Última semana'), 0::bigint, 'nothing is posted after the last day');
select is(pg_temp.later('Sin fin'), 1::bigint, 'a plan with no last day keeps going');

select is((select schedule from cron.job where jobname = 'purge-cron-history' and active), '10 7 * * *',
    'cron history is trimmed daily');

select * from finish();
rollback;
