-- Campus-only plans (20261209000000): everyone still sees one, only its campus can join, the host
-- turns it on and off, a 1.0 call leaves it alone, and an online one tips only its campus.
begin;
create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;
select plan(25);

create function pg_temp.act_as(p_user uuid) returns void language sql as $$
    select set_config('request.jwt.claim.sub', coalesce(p_user::text, ''), true)
$$;

-- Ivan hosts at Illinois Tech; Iris is there too; Tina is at Tec. Same (global) map.
insert into auth.users (id, email) values
    ('3c000000-0000-4000-8000-000000000001', 'ivan@hawk.illinoistech.edu'),
    ('3c000000-0000-4000-8000-000000000002', 'iris@hawk.illinoistech.edu'),
    ('3c000000-0000-4000-8000-000000000003', 'tina@tec.mx'),
    ('3c000000-0000-4000-8000-000000000004', 'ian@hawk.illinoistech.edu');
insert into public.profiles (id, university_id, first_name, last_name, grad_year, interests, guidelines_accepted_at, chat_rules_accepted_at)
select v.id, u.id, v.first_name, 'Test', 2027, '{basketball,valorant}', now(), now()
from (values ('3c000000-0000-4000-8000-000000000001'::uuid, 'hawk.illinoistech.edu', 'Ivan'),
             ('3c000000-0000-4000-8000-000000000002'::uuid, 'hawk.illinoistech.edu', 'Iris'),
             ('3c000000-0000-4000-8000-000000000003'::uuid, 'tec.mx', 'Tina'),
             ('3c000000-0000-4000-8000-000000000004'::uuid, 'hawk.illinoistech.edu', 'Ian')) as v(id, domain, first_name)
join public.universities u on u.email_domain = v.domain;

create temp table plans (name text, id uuid) on commit drop;
grant select, insert on plans to authenticated;
create function pg_temp.plan(p_name text) returns uuid language sql stable as $$
    select id from plans where name = p_name
$$;

set local role authenticated;
select pg_temp.act_as('3c000000-0000-4000-8000-000000000001');
insert into plans select 'locked', id from public.create_game('basketball', 'Keating pickup', now() + interval '1 day', 60, 10,
    null, 'Keating', 'IIT', 41.83, -87.62, null, true, p_campus_only => true);
-- A 1.0 build's call, without p_campus_only.
insert into plans select 'open', id from public.create_game('basketball', 'Open run', now() + interval '1 day', 60, 10,
    null, 'Keating', 'IIT', 41.83, -87.62, null, true);
insert into plans select 'online', id from public.create_game('valorant', 'IIT Valorant', now() + interval '1 day', 60, 10,
    null, 'x', 'x', 0, 0, null, true, p_is_virtual => true, p_campus_only => true);

select is((select campus_only from public.game_cards where id = pg_temp.plan('locked')), true, 'a host can post a campus-only plan');
select is((select campus_only from public.game_cards where id = pg_temp.plan('open')), false, 'a 1.0 call posts an open one');
select is((select host_campus_id from public.game_cards where id = pg_temp.plan('locked')),
    (select id from public.universities where email_domain = 'hawk.illinoistech.edu'), 'the card says whose campus it is');

-- Tina, at Tec, sees it but can't join.
select pg_temp.act_as('3c000000-0000-4000-8000-000000000003');
select is((select count(*)::int from public.game_cards where id = pg_temp.plan('locked')), 1, 'another campus still sees it');
select throws_ok($$ select public.join_game(pg_temp.plan('locked')) $$, 'P0001', 'not_allowed', 'but can''t join it');
select throws_ok($$ select public.join_game(pg_temp.plan('online')) $$, 'P0001', 'not_allowed', 'online ones too');
select is((select going_count from public.join_game(pg_temp.plan('open'))), 2, 'an open plan is joinable as before');

-- Iris, at Illinois Tech, joins.
select pg_temp.act_as('3c000000-0000-4000-8000-000000000002');
select is((select going_count from public.join_game(pg_temp.plan('locked'))), 2, 'its own campus joins');

-- Ivan edits: a 1.0 edit (no p_campus_only) keeps it locked; false opens it.
select pg_temp.act_as('3c000000-0000-4000-8000-000000000001');
select is((select campus_only from public.update_game(pg_temp.plan('locked'), 'basketball', 'Keating pickup, renamed',
    (select starts_at from public.games where id = pg_temp.plan('locked')), 60, 10, null, 'Keating', 'IIT', 41.83, -87.62,
    null, true)), true, 'a 1.0 edit keeps it campus-only');
select is((select campus_only from public.update_game(pg_temp.plan('locked'), 'basketball', 'Keating pickup',
    (select starts_at from public.games where id = pg_temp.plan('locked')), 60, 10, null, 'Keating', 'IIT', 41.83, -87.62,
    null, true, p_is_virtual => false, p_campus_only => false)), false, 'the host can open it');

select pg_temp.act_as('3c000000-0000-4000-8000-000000000003');
select is((select going_count from public.join_game(pg_temp.plan('locked'))), 3, 'then another campus joins');

-- Locking it again keeps Tina in, and her retry still answers with the plan.
select pg_temp.act_as('3c000000-0000-4000-8000-000000000001');
select is((select campus_only from public.update_game(pg_temp.plan('locked'), 'basketball', 'Keating pickup',
    (select starts_at from public.games where id = pg_temp.plan('locked')), 60, 10, null, 'Keating', 'IIT', 41.83, -87.62,
    null, true, p_campus_only => true)), true, 'the host can lock it again');
select pg_temp.act_as('3c000000-0000-4000-8000-000000000003');
select is((select my_role from public.join_game(pg_temp.plan('locked'))), 'player', 'someone already going stays');
select lives_ok($$ select public.leave_game(pg_temp.plan('locked')) $$, 'and can leave');
select throws_ok($$ select public.join_game(pg_temp.plan('locked')) $$, 'P0001', 'not_allowed', 'but not come back');

-- Only the host can change it.
select throws_ok($$ select public.update_game(pg_temp.plan('locked'), 'basketball', 'Mine now',
    now() + interval '1 day', 60, 10, null, 'Keating', 'IIT', 41.83, -87.62, null, true, p_campus_only => false) $$,
    'P0001', 'not_allowed', 'nobody else can unlock it');

-- Interest tips for the campus-only online plan stay on campus.
reset role;
select is((select count(*)::int from private.notification_outbox
    where event_id = pg_temp.plan('online') and kind = 'interest_match'
      and user_id = '3c000000-0000-4000-8000-000000000002'), 1, 'a campus-only online plan tips its campus');
select is((select count(*)::int from private.notification_outbox
    where event_id = pg_temp.plan('online') and kind = 'interest_match'
      and user_id = '3c000000-0000-4000-8000-000000000003'), 0, 'and nobody elsewhere');

-- Weekly plans carry it.
insert into private.recurring_plans (university_id, host_id, activity_slug, title, weekday, local_time, duration_minutes,
                                     capacity, is_virtual, campus_only)
select u.id, '5e000000-0000-4000-8000-000000000001', 'valorant', 'IIT-only Valorant night', 5, '19:00', 60, 10, true, true
from public.universities u where u.email_domain = 'hawk.illinoistech.edu';
select private.post_recurring_plans(now());
select is((select g.campus_only from public.games g
           join private.recurring_plan_games l on l.game_id = g.id
           join private.recurring_plans p on p.id = l.plan_id
           where p.title = 'IIT-only Valorant night'), true, 'a weekly plan posts campus-only');

-- What a 1.0 phone does with a plan it doesn't know is campus-only. Iris hosts a 2-spot plan, open
-- for now, and Ivan fills it. Tina (Tec) and Ian (Illinois Tech) turn on its spot alert.
set local role authenticated;
select pg_temp.act_as('3c000000-0000-4000-8000-000000000002');
insert into plans select 'small', id from public.create_game('basketball', 'Two-on-two', now() + interval '1 day', 60, 2,
    null, 'Keating', 'IIT', 41.83, -87.62, null, true);
select pg_temp.act_as('3c000000-0000-4000-8000-000000000001');
select public.join_game(pg_temp.plan('small'));
select pg_temp.act_as('3c000000-0000-4000-8000-000000000003');
select lives_ok($$ select public.set_spot_alert(pg_temp.plan('small'), true) $$, 'a 1.0 phone elsewhere can still set a spot alert');
select pg_temp.act_as('3c000000-0000-4000-8000-000000000004');
select public.set_spot_alert(pg_temp.plan('small'), true);

-- Ivan leaves: both alerts are queued. Then Iris locks it, the way a 1.1 host would.
select pg_temp.act_as('3c000000-0000-4000-8000-000000000001');
select public.leave_game(pg_temp.plan('small'));
select pg_temp.act_as('3c000000-0000-4000-8000-000000000002');
select is((select campus_only from public.update_game(pg_temp.plan('small'), 'basketball', 'Two-on-two',
    (select starts_at from public.games where id = pg_temp.plan('small')), 60, 2, null, 'Keating', 'IIT', 41.83, -87.62,
    null, true, p_campus_only => true)), true, 'the host locks it');

reset role;
select is((select dropped from private.notification_outbox
    where event_id = pg_temp.plan('small') and kind = 'spot_open' and user_id = '3c000000-0000-4000-8000-000000000003'),
    'campus_only', 'Tina''s queued spot alert is dropped when it locks');
select is((select count(*)::int from private.notification_outbox
    where event_id = pg_temp.plan('small') and kind = 'spot_open' and user_id = '3c000000-0000-4000-8000-000000000004'
      and dropped is null and sent_at is null), 1, 'Ian''s, at the same campus, still goes');

-- Alerts queued after it's locked are dropped as they're written, except for someone already going.
select private.enqueue_notification('3c000000-0000-4000-8000-000000000003', 'saved_soon', pg_temp.plan('locked'),
    '{}'::jsonb, 'soon:test:tina', 'game:test', now(), now() + interval '1 day', true, 'keep');
select is((select dropped from private.notification_outbox where merge_key = 'soon:test:tina'),
    'campus_only', 'a saved-plan reminder elsewhere is dropped');
select private.enqueue_notification('3c000000-0000-4000-8000-000000000002', 'saved_soon', pg_temp.plan('locked'),
    '{}'::jsonb, 'soon:test:iris', 'game:test', now(), now() + interval '1 day', true, 'keep');
select is((select count(*)::int from private.notification_outbox where merge_key = 'soon:test:iris' and dropped is null),
    1, 'and kept for its own campus');

select * from finish();
rollback;
