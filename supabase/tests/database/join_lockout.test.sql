-- Join lockout (docs/FULL_PLANS_AND_JOIN_LOCKOUT.md, part 2): leaving a plan within 2 hours of
-- joining it is a strike; past 3 in a day, joining locks for longer each time. now() is fixed
-- inside a transaction, so time passing is written straight into joined_at and locked_until.
begin;
create extension if not exists pgtap with schema extensions;
select plan(22);

create function pg_temp.act_as(p_user uuid) returns void language sql as $$
    select set_config('request.jwt.claim.sub', coalesce(p_user::text, ''), true)
$$;

insert into auth.users (id, email) values
    ('a0000000-0000-4000-8000-00000000000a', 'alice@tec.mx'),
    ('b0000000-0000-4000-8000-00000000000b', 'bruno@tec.mx'),
    ('c0000000-0000-4000-8000-00000000000c', 'carla@tec.mx');

set local role authenticated;
select pg_temp.act_as('a0000000-0000-4000-8000-00000000000a');
select public.complete_profile('Alice', 'Zamora', 2027, array['basketball'], 'en');
select pg_temp.act_as('b0000000-0000-4000-8000-00000000000b');
select public.complete_profile('Bruno', 'Ybarra', 2026, array['soccer'], 'es');
select pg_temp.act_as('c0000000-0000-4000-8000-00000000000c');
select public.complete_profile('Carla', 'Xochitl', 2025, array['tennis'], 'es');

-- Alice's plans, inserted directly: hosting is capped at 3, and this needs more.
reset role;
create temp table plan_ids on commit drop as
with added as (
    insert into public.games (university_id, host_id, activity_slug, title, starts_at, duration_minutes, ends_at,
                              capacity, place_name, place_address, lat, lng)
    select p.university_id, p.id, 'basketball', v.title, now() + interval '1 day', 60,
           now() + interval '1 day 1 hour', 6, 'Arena', 'Tec', 25.65, -100.29
    from public.profiles p,
         (values ('s1'), ('s2'), ('s3'), ('s4'), ('s5'), ('s6'), ('mine'), ('late'), ('cancelled'), ('changed'))
             as v(title)
    where p.id = 'a0000000-0000-4000-8000-00000000000a'
    returning id, title
)
select title as name, id from added;
insert into public.rsvps (event_id, user_id, role)
select id, 'a0000000-0000-4000-8000-00000000000a', 'host' from plan_ids;
grant select on plan_ids to authenticated;

create function pg_temp.plan(p_name text) returns uuid language sql stable as $$
    select id from plan_ids where name = p_name
$$;
create function pg_temp.strikes() returns integer language sql stable as $$
    select strikes from private.join_strikes where user_id = 'b0000000-0000-4000-8000-00000000000b'
$$;
create function pg_temp.locked_until() returns timestamptz language sql stable as $$
    select locked_until from private.join_strikes where user_id = 'b0000000-0000-4000-8000-00000000000b'
$$;

-- Bruno joins four plans he'll stay in for now.
set local role authenticated;
select pg_temp.act_as('b0000000-0000-4000-8000-00000000000b');
select public.join_game(pg_temp.plan('mine'));
select public.join_game(pg_temp.plan('late'));
select public.join_game(pg_temp.plan('cancelled'));
select public.join_game(pg_temp.plan('changed'));

-- Then joins and leaves three more right away: free strikes.
select public.join_game(pg_temp.plan('s1')); select public.leave_game(pg_temp.plan('s1'));
select public.join_game(pg_temp.plan('s2')); select public.leave_game(pg_temp.plan('s2'));
select public.join_game(pg_temp.plan('s3')); select public.leave_game(pg_temp.plan('s3'));
reset role;
select is(pg_temp.strikes(), 3, 'leaving within 2 hours of joining is a strike');
select is(pg_temp.locked_until(), null, 'the first 3 are free');

set local role authenticated;
select pg_temp.act_as('b0000000-0000-4000-8000-00000000000b');
select is((select join_strikes from public.my_profile), 3, 'my_profile counts the strikes');
select is((select join_locked_until from public.my_profile), null, 'with no lock yet');

-- The 4th locks joining for 5 minutes.
select public.join_game(pg_temp.plan('s4')); select public.leave_game(pg_temp.plan('s4'));
reset role;
select is(pg_temp.locked_until(), now() + interval '5 minutes', 'the 4th strike locks joining for 5 minutes');
set local role authenticated;
select pg_temp.act_as('b0000000-0000-4000-8000-00000000000b');
select is((select join_locked_until from public.my_profile), now() + interval '5 minutes', 'my_profile shows when it opens');
select throws_ok(format('select public.join_game(%L)', pg_temp.plan('s5')), 'P0001', 'join_locked',
    'joining is locked');
select is((select count(*)::integer from public.join_game(pg_temp.plan('mine'))), 1,
    'asking again for a plan you are in still answers with it');

-- Leaving still works, and these leaves aren't strikes.
reset role;
update public.rsvps set joined_at = now() - interval '3 hours'
where event_id = pg_temp.plan('late') and user_id = 'b0000000-0000-4000-8000-00000000000b';
update public.rsvps set joined_at = now() - interval '30 minutes'
where event_id = pg_temp.plan('changed') and user_id = 'b0000000-0000-4000-8000-00000000000b';
insert into private.game_activity (event_id, kind, actor_id) values (pg_temp.plan('changed'), 'time_or_place_changed',
    'a0000000-0000-4000-8000-00000000000a');
set local role authenticated;
select pg_temp.act_as('a0000000-0000-4000-8000-00000000000a');
select public.cancel_game(pg_temp.plan('cancelled'));
select pg_temp.act_as('b0000000-0000-4000-8000-00000000000b');
select lives_ok(format('select public.leave_game(%L)', pg_temp.plan('late')), 'leaving still works while locked');
select public.leave_game(pg_temp.plan('cancelled'));
select public.leave_game(pg_temp.plan('changed'));
reset role;
select is(pg_temp.strikes(), 4, 'leaving after 2 hours, a cancelled plan, or one the host changed is not a strike');

-- Someone else isn't locked.
set local role authenticated;
select pg_temp.act_as('c0000000-0000-4000-8000-00000000000c');
select lives_ok(format('select public.join_game(%L)', pg_temp.plan('s5')), 'the lock is per person');

-- The ladder, once each lock runs out.
reset role;
update private.join_strikes set locked_until = now() - interval '1 second'
where user_id = 'b0000000-0000-4000-8000-00000000000b';
set local role authenticated;
select pg_temp.act_as('b0000000-0000-4000-8000-00000000000b');
select lives_ok(format('select public.join_game(%L)', pg_temp.plan('s6')), 'joining opens again when the lock runs out');
select public.leave_game(pg_temp.plan('s6'));
reset role;
select is(pg_temp.locked_until(), now() + interval '15 minutes', 'the 5th strike locks for 15 minutes');
select is(private.join_lockout(6), interval '1 hour', 'the 6th for an hour');
select is(private.join_lockout(7), interval '24 hours', 'the 7th for a day');
select is(private.join_lockout(12), interval '24 hours', 'and never longer');

-- A strike never shortens a lock already running.
update private.join_strikes set strikes = 3, locked_until = now() + interval '2 hours'
where user_id = 'b0000000-0000-4000-8000-00000000000b';
select private.add_join_strike('b0000000-0000-4000-8000-00000000000b');
select is(pg_temp.locked_until(), now() + interval '2 hours', 'a new strike keeps a longer lock');

-- 24 hours without a strike starts the count over.
update private.join_strikes set last_strike_at = now() - interval '25 hours', locked_until = null
where user_id = 'b0000000-0000-4000-8000-00000000000b';
select private.add_join_strike('b0000000-0000-4000-8000-00000000000b');
select is(pg_temp.strikes(), 1, 'a day without a strike starts the count over');
select is(pg_temp.locked_until(), null, 'with no lock');
update private.join_strikes set last_strike_at = now() - interval '25 hours'
where user_id = 'b0000000-0000-4000-8000-00000000000b';
set local role authenticated;
select pg_temp.act_as('b0000000-0000-4000-8000-00000000000b');
select is((select join_strikes from public.my_profile), 0, 'my_profile only counts the last 24 hours');

-- The table is private.
select throws_ok('select * from private.join_strikes', '42501', null, 'students cannot read the strikes table');
select throws_ok(format('select private.add_join_strike(%L)', 'b0000000-0000-4000-8000-00000000000b'), '42501', null,
    'or add strikes');

select * from finish();
rollback;
