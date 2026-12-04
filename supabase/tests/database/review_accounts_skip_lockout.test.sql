-- App Review accounts skip the join lockout (20261207000100): an exempt email (matched without case) gets no
-- strikes and can still join after four quick leaves; anyone else is locked as before.
begin;
create extension if not exists pgtap with schema extensions;
select plan(7);

create function pg_temp.act_as(p_user uuid) returns void language sql as $$
    select set_config('request.jwt.claim.sub', coalesce(p_user::text, ''), true)
$$;

select is((select count(*)::int from private.join_lockout_exempt
           where email in ('official.masuno.app+review1@gmail.com', 'official.masuno.app+review2@gmail.com')),
    2, 'both App Review accounts are exempt');

-- Rita stands in for a review account; the check ignores case.
insert into private.join_lockout_exempt (email, note) values ('rita@tec.mx', 'test');
insert into auth.users (id, email) values
    ('a1000000-0000-4000-8000-00000000000a', 'alma@tec.mx'),
    ('b1000000-0000-4000-8000-00000000000b', 'beto@tec.mx'),
    ('c1000000-0000-4000-8000-00000000000c', 'Rita@tec.mx');

set local role authenticated;
select pg_temp.act_as('a1000000-0000-4000-8000-00000000000a');
select public.complete_profile('Alma', 'Zamora', 2027, array['basketball'], 'en');
select pg_temp.act_as('b1000000-0000-4000-8000-00000000000b');
select public.complete_profile('Beto', 'Ybarra', 2026, array['soccer'], 'es');
select pg_temp.act_as('c1000000-0000-4000-8000-00000000000c');
select public.complete_profile('Rita', 'Xochitl', 2025, array['tennis'], 'es');

-- Alma's plans, inserted directly: hosting is capped at 3.
reset role;
create temp table plan_ids on commit drop as
with added as (
    insert into public.games (university_id, host_id, activity_slug, title, starts_at, duration_minutes, ends_at,
                              capacity, place_name, place_address, lat, lng)
    select p.university_id, p.id, 'basketball', v.title, now() + interval '1 day', 60,
           now() + interval '1 day 1 hour', 6, 'Arena', 'Tec', 25.65, -100.29
    from public.profiles p, (values ('p1'), ('p2'), ('p3'), ('p4'), ('p5')) as v(title)
    where p.id = 'a1000000-0000-4000-8000-00000000000a'
    returning id, title
)
select title as name, id from added;
insert into public.rsvps (event_id, user_id, role)
select id, 'a1000000-0000-4000-8000-00000000000a', 'host' from plan_ids;
grant select on plan_ids to authenticated;

-- Join and leave p1 to p4 right away: four strikes for anyone not exempt.
create function pg_temp.churn() returns void language plpgsql as $$
declare v_name text;
begin
    foreach v_name in array array['p1', 'p2', 'p3', 'p4'] loop
        perform public.join_game((select id from plan_ids where name = v_name));
        perform public.leave_game((select id from plan_ids where name = v_name));
    end loop;
end $$;

set local role authenticated;
select pg_temp.act_as('b1000000-0000-4000-8000-00000000000b');
select pg_temp.churn();
select ok((select join_locked_until from public.my_profile) > now(), 'Beto is locked after four quick leaves');
select throws_ok(format('select public.join_game(%L)', (select id from plan_ids where name = 'p5')),
    'join_locked', 'and can''t join');

select pg_temp.act_as('c1000000-0000-4000-8000-00000000000c');
select pg_temp.churn();
select is((select join_locked_until from public.my_profile), null, 'Rita isn''t locked');
select is((select join_strikes from public.my_profile), 0, 'and has no strikes');
select lives_ok(format('select public.join_game(%L)', (select id from plan_ids where name = 'p5')), 'Rita can still join');
select is((select count(*)::int from public.rsvps where user_id = 'c1000000-0000-4000-8000-00000000000c'), 1,
    'and is in that plan');

reset role;
select * from finish();
rollback;
