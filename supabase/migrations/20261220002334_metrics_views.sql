-- Dashboard-only metrics (B17). Demo campus excluded everywhere. Days in America/Monterrey (CT).
create or replace view public.metrics_totals with (security_invoker = true) as
with real_users as (
  select p.* from profiles p join universities u on u.id = p.university_id where not u.is_demo
), real_games as (
  select g.* from games g join universities u on u.id = g.university_id where not u.is_demo
), real_joins as (
  select r.* from rsvps r join real_games g on g.id = r.event_id where r.role = 'player'
)
select
  (select count(*) from real_users)                                              as signups,
  (select count(*) from real_users where guidelines_accepted_at is not null)     as finished_onboarding,
  (select count(*) from real_users where last_seen_at > now() - interval '7 days') as active_7d,
  (select count(*) from real_games where cancelled_at is null)                   as games_created,
  (select count(*) from real_games where cancelled_at is not null)               as games_cancelled,
  (select count(*) from real_joins)                                              as joins,
  (select count(distinct user_id) from real_joins)                               as unique_joiners,
  (select count(*) from real_games where cancelled_at is null and going_count >= capacity) as games_filled,
  (select count(*) from (select host_id from real_games where cancelled_at is null
     group by host_id having count(*) >= 2) x)                                   as repeat_hosts,
  (select count(*) from reports r where r.reporter_id is null
     or r.reporter_id in (select id from real_users))                            as reports;

create or replace view public.metrics_daily with (security_invoker = true) as
with real_users as (
  select p.* from profiles p join universities u on u.id = p.university_id where not u.is_demo
), real_games as (
  select g.* from games g join universities u on u.id = g.university_id where not u.is_demo
), real_joins as (
  select r.* from rsvps r join real_games g on g.id = r.event_id where r.role = 'player'
), days as (
  select generate_series(
    coalesce((select min(created_at at time zone 'America/Monterrey')::date from real_users),
             (now() at time zone 'America/Monterrey')::date),
    (now() at time zone 'America/Monterrey')::date, interval '1 day')::date as day
)
select d.day as day_ct,
  (select count(*) from real_users p where (p.created_at at time zone 'America/Monterrey')::date = d.day) as signups,
  (select count(*) from real_users p where (p.guidelines_accepted_at at time zone 'America/Monterrey')::date = d.day) as finished_onboarding,
  (select count(*) from real_games g where g.cancelled_at is null
     and (g.created_at at time zone 'America/Monterrey')::date = d.day) as games_created,
  (select count(*) from real_joins r where (r.joined_at at time zone 'America/Monterrey')::date = d.day) as joins,
  (select count(distinct r.user_id) from real_joins r where (r.joined_at at time zone 'America/Monterrey')::date = d.day) as unique_joiners,
  (select count(*) from reports r where (r.created_at at time zone 'America/Monterrey')::date = d.day
     and (r.reporter_id is null or r.reporter_id in (select id from real_users))) as reports
from days d
order by d.day desc;

-- Dashboard only: keep these out of the public API.
revoke all on public.metrics_totals, public.metrics_daily from anon, authenticated;
