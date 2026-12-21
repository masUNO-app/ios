-- Online open plans get a host (20261222000000): the first to join, then whoever joined next.
begin;
create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;
select plan(39);

create function pg_temp.act_as(p_user uuid) returns void language sql as $$
    select set_config('request.jwt.claim.sub', coalesce(p_user::text, ''), true)
$$;
create function pg_temp.u(n int) returns uuid language sql immutable as $$
    select ('24000000-0000-4000-8000-0000000000' || (10 + n))::uuid
$$;

insert into public.universities (id, name, short_name, email_domain, signup_enabled, center_lat, center_lng, timezone)
values ('24000000-0000-4000-8000-000000000001', 'Open Host Tests', 'OH', 'openhost.invalid', true, 41.83, -87.62, 'America/Chicago');
insert into auth.users (id, email) select pg_temp.u(n), 'p' || n || '@openhost.invalid' from generate_series(1, 4) n;
insert into public.profiles (id, university_id, first_name, last_name, grad_year, guidelines_accepted_at)
select pg_temp.u(n), '24000000-0000-4000-8000-000000000001', (array['Ana','Ben','Cai','Dee'])[n], 'Test', 2027, now()
from generate_series(1, 4) n;

insert into private.recurring_plans (university_id, host_id, activity_slug, title, weekday, local_time,
                                     duration_minutes, capacity, is_virtual, place_name, place_address, lat, lng)
select '24000000-0000-4000-8000-000000000001', '5e000000-0000-4000-8000-000000000001', v.slug, v.title,
       extract(isodow from (now() + interval '3 days') at time zone 'America/Chicago')::int, '18:00', 60, 5, v.online,
       v.place, v.place, v.lat, v.lng
from (values ('valorant', 'Open Valorant', true, null::text, null::float8, null::float8),
             ('soccer', 'Open Soccer', false, 'Field', 41.83, -87.62)) v(slug, title, online, place, lat, lng);
select private.post_recurring_plans();
create temp table g on commit drop as
select p.title, l.game_id as id from private.recurring_plan_games l join private.recurring_plans p on p.id = l.plan_id
where p.title in ('Open Valorant', 'Open Soccer');
create function pg_temp.g(p text default 'Open Valorant') returns uuid language sql stable as $$ select id from pg_temp.g where title = p $$;
grant select on g to authenticated;
create function pg_temp.edit(p_title text, p_notes text, p_capacity int) returns text language sql as $$
    select u.notes from public.games x, public.update_game(x.id, x.activity_slug, p_title, x.starts_at, x.duration_minutes,
        p_capacity, p_notes, 'Virtual', 'Online', 0, 0, null, true, null, null, null, null, true, false) u
    where x.id = pg_temp.g()
$$;

set local role authenticated;
-- In person: still no host.
select pg_temp.act_as(pg_temp.u(1));
select is((select is_open_plan from public.game_cards where id = pg_temp.g()), true, 'the app is told it''s an open plan');
select is((select is_open_plan from public.game_cards where id = pg_temp.g('Open Soccer')), false, 'an in-person one isn''t flagged');
select is((select my_role::text from public.join_game(pg_temp.g('Open Soccer'))), 'player', 'an in-person open plan keeps no host');

-- The first to join hosts.
select is((select my_role::text from public.join_game(pg_temp.g())), 'host', 'the first to join is told they host');
select is((select host_id from public.game_cards where id = pg_temp.g()), pg_temp.u(1), 'and the plan shows them');
select pg_temp.act_as(pg_temp.u(2));
select is((select my_role::text from public.join_game(pg_temp.g())), 'player', 'the second is a player');
select pg_temp.act_as(pg_temp.u(3));
select lives_ok($$ select public.join_game(pg_temp.g()) $$, 'and the third');
select throws_ok($$ select public.set_join_info(pg_temp.g(), 'mine') $$, 'P0001', 'not_allowed', 'a player can''t set the code');
reset role;
select is((select count(*)::int from private.notification_outbox where event_id = pg_temp.g() and kind = 'host_assigned'
    and user_id = pg_temp.u(1) and dropped is null), 1, 'the host gets the push');
update public.rsvps set joined_at = now() - interval '3 hours' + (case user_id when pg_temp.u(1) then 0 when pg_temp.u(2) then 1 else 2 end) * interval '1 minute'
where event_id = pg_temp.g();

-- The first code reaches the people already waiting.
set local role authenticated;
select pg_temp.act_as(pg_temp.u(1));
select is(public.set_join_info(pg_temp.g(), 'Party 7XK2'), 'Party 7XK2', 'the host adds the code');
reset role;
select is((select count(*)::int from private.notification_outbox where event_id = pg_temp.g() and kind = 'game_changed'
    and dropped is null), 2, 'and both players hear about it');
set local role authenticated;
select pg_temp.act_as(pg_temp.u(2));
select is(public.join_info(pg_temp.g()), 'Party 7XK2', 'a player reads it');

-- What the host can edit.
select pg_temp.act_as(pg_temp.u(1));
select is(pg_temp.edit('Open Valorant', 'NA servers', 5), 'NA servers', 'the host can edit notes');
select throws_ok($$ select pg_temp.edit('My game', null, 5) $$, 'P0001', 'not_allowed', 'not the title');
select throws_ok($$ select pg_temp.edit('Open Valorant', null, 4) $$, 'P0001', 'not_allowed', 'nor the spots');
select is((select (lat, lng)::text from public.games where id = pg_temp.g()), '(41.83,-87.62)', 'and the pin stays');

-- It doesn't use up one of their 3 plans.
select lives_ok($$ select public.create_game('valorant', 'Mine ' || n, now() + interval '1 day', 60, 5,
    null, 'x', 'x', 0, 0, null, true, null, null, null, null, true) from generate_series(1, 3) n $$, 'they can still post 3');
select throws_ok($$ select public.create_game('valorant', 'Mine 4', now() + interval '1 day', 60, 5,
    null, 'x', 'x', 0, 0, null, true, null, null, null, null, true) $$, 'P0001', 'limit_reached', 'but not 4');
select throws_ok($$ select public.leave_game((select id from public.games where title = 'Mine 1' and host_id = pg_temp.u(1))) $$,
    'P0001', 'not_allowed', 'and can''t leave their own');

-- Cancel takes only them out; the next person takes over without the old code.
select is((select my_role::text from public.cancel_game(pg_temp.g())), null, 'Cancel takes the host out');
select is((select cancelled_at from public.games where id = pg_temp.g()), null, 'and the plan stays on');
select is((select going_count from public.games where id = pg_temp.g()), 2, 'with one fewer going');
select is((select host_id from public.games where id = pg_temp.g()), pg_temp.u(2), 'the next to join hosts');
reset role;
select is((select count(*)::int from public.rsvps where event_id = pg_temp.g() and role = 'host' and user_id = pg_temp.u(2)), 1, 'with the role');
select is((select count(*)::int from private.game_join_info where game_id = pg_temp.g()), 0, 'the old code is gone');
select is((select count(*)::int from private.notification_outbox where event_id = pg_temp.g() and kind = 'host_assigned'
    and user_id = pg_temp.u(2) and dropped is null), 1, 'the new host gets the push');
select is((select count(*)::int from private.notification_outbox where event_id = pg_temp.g() and user_id = pg_temp.u(1)
    and kind in ('host_assigned', 'host_update', 'game_full') and sent_at is null and dropped is null), 0, 'the old host gets no more');

-- Deleting the host's account hands the plan over instead of deleting it.
select lives_ok($$ select public.delete_my_account_data(pg_temp.u(2)) $$, 'the host deletes their account');
delete from auth.users where id = pg_temp.u(2);
select is((select host_id from public.games where id = pg_temp.g()), pg_temp.u(3), 'and the next person hosts');
select is((select going_count from public.games where id = pg_temp.g()), 1, 'with the count right');

-- The last one out gives it back, and someone new can take it.
set local role authenticated;
select pg_temp.act_as(pg_temp.u(3));
select lives_ok($$ select public.leave_game(pg_temp.g()) $$, 'the last person leaves');
select is((select host_id from public.games where id = pg_temp.g()), '5e000000-0000-4000-8000-000000000001'::uuid, 'the house account has it back');
select pg_temp.act_as(pg_temp.u(4));
select is((select my_role::text from public.join_game(pg_temp.g())), 'host', 'the next to join hosts');
select pg_temp.act_as(pg_temp.u(3));
select lives_ok($$ select public.join_game(pg_temp.g()) $$, 'someone joins them');

-- Someone in a block with another player is skipped. Dee hosts; Cai and Ana are blocked.
select pg_temp.act_as(pg_temp.u(1));
select lives_ok($$ select public.join_game(pg_temp.g()) $$, 'and Ana');
reset role;
insert into public.blocks (blocker_id, blocked_id) values (pg_temp.u(3), pg_temp.u(1));
set local role authenticated;
select pg_temp.act_as(pg_temp.u(4));
select lives_ok($$ select public.leave_game(pg_temp.g()) $$, 'the host leaves');
reset role;
select is((select host_id from public.games where id = pg_temp.g()), '5e000000-0000-4000-8000-000000000001'::uuid, 'nobody in a block takes over');

-- The team skips a week: everyone hears it, from masUNO.
delete from public.blocks where blocker_id = pg_temp.u(3);
select private.assign_open_host(pg_temp.g());
select alike(private.cancel_recurring_game(pg_temp.g()), 'Cancelled%', 'the team cancels it');
select is((select count(*)::int from private.notification_outbox where event_id = pg_temp.g() and kind = 'game_cancelled'
    and dropped is null), 2, 'and the host is told too');

select * from finish();
rollback;
