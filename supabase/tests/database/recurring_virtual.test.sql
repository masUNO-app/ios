-- Weekly online plans and round nights (20261204000100): what a row may be, and what the job posts.
begin;
create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;
select plan(10);

-- A Friday Valorant round night at Illinois Tech, online: 3 rounds of 30 with 10-minute breaks.
insert into private.recurring_plans (university_id, host_id, activity_slug, title, weekday, local_time, duration_minutes,
                                     capacity, notes, is_virtual, rotation_rounds, rotation_round_minutes,
                                     rotation_break_minutes, rotation_group_size)
select u.id, '5e000000-0000-4000-8000-000000000001', 'valorant', 'Friday Valorant tournament', 5, '19:00', 110, 10,
       'Winners get a small prize.', true, 3, 30, 10, 5
from public.universities u where u.email_domain = 'hawk.illinoistech.edu';
select is((select count(*)::int from private.recurring_plans where title = 'Friday Valorant tournament'), 1,
    'an online round night needs no place');

select throws_ok($$
    insert into private.recurring_plans (university_id, host_id, activity_slug, title, weekday, local_time,
                                         duration_minutes, capacity, is_virtual)
    select u.id, '5e000000-0000-4000-8000-000000000001', 'soccer', 'Online soccer', 1, '18:00', 60, 10, true
    from public.universities u where u.email_domain = 'tec.mx' $$,
    'P0001', 'invalid_input', 'a sport can''t be online');
select throws_ok($$
    insert into private.recurring_plans (university_id, host_id, activity_slug, title, weekday, local_time,
                                         duration_minutes, capacity)
    select u.id, '5e000000-0000-4000-8000-000000000001', 'soccer', 'Soccer nowhere', 1, '18:00', 60, 10
    from public.universities u where u.email_domain = 'tec.mx' $$,
    '23514', null, 'an in-person plan needs its place');
select throws_ok($$
    insert into private.recurring_plans (university_id, host_id, activity_slug, title, weekday, local_time,
                                         duration_minutes, capacity, is_virtual, rotation_rounds,
                                         rotation_round_minutes, rotation_break_minutes, rotation_group_size)
    select u.id, '5e000000-0000-4000-8000-000000000001', 'valorant', 'Wrong length', 5, '19:00', 120, 10, true, 3, 30, 10, 5
    from public.universities u where u.email_domain = 'hawk.illinoistech.edu' $$,
    'P0001', 'invalid_input', 'a round night''s length is its rounds and breaks');
select throws_ok($$
    insert into private.recurring_plans (university_id, host_id, activity_slug, title, weekday, local_time,
                                         duration_minutes, capacity)
    select u.id, '5e000000-0000-4000-8000-000000000001', 'valorant', 'Long study break', 3, '20:00', 45, 8
    from public.universities u where u.email_domain = 'tec.mx' $$,
    'P0001', 'invalid_input', 'a plain plan keeps the app''s lengths');

-- The job posts it as an online round night at the campus center.
select ok(private.post_recurring_plans(now()) >= 1, 'the job posts it');
create temp table posted on commit drop as
select g.* from public.games g
join private.recurring_plan_games l on l.game_id = g.id
join private.recurring_plans p on p.id = l.plan_id
where p.title = 'Friday Valorant tournament';
select is((select count(*)::int from posted), 1, 'once');
select is((select is_virtual and place_name = 'Virtual' and place_address = 'Online' and meet_point is null from posted),
    true, 'online, named Virtual, with no meet-up');
select is((select (lat, lng)::text from posted),
    (select (center_lat, center_lng)::text from public.universities where email_domain = 'hawk.illinoistech.edu'),
    'pinned at the campus center');
select is((select (rotation_rounds, rotation_round_minutes, rotation_break_minutes, rotation_group_size)::text from posted),
    '(3,30,10,5)', 'as a round night');

select * from finish();
rollback;
