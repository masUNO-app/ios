-- Guests browse online plans (20261206000200): signed out, `guest_online_games` lists every open
-- campus's online plans without names, the drawing is readable, and `guest_games` no longer passes
-- a campus's online plans off as in-person ones.
begin;
create extension if not exists pgtap with schema extensions;
select plan(13);

create function pg_temp.act_as(p_user uuid) returns void language sql as $$
    select set_config('request.jwt.claim.sub', coalesce(p_user::text, ''), true)
$$;

-- North (Chicagoland) is open; Shut is closed to sign-ups.
insert into public.universities (id, name, short_name, email_domain, signup_enabled, center_lat, center_lng, timezone,
                                 region, country, city)
values ('24000000-0000-4000-8000-000000000001', 'North Test University', 'North', 'north.invalid', true, 41.83, -87.62,
        'America/Chicago', 'lakeside', 'us', 'chicagoland'),
       ('24000000-0000-4000-8000-000000000002', 'Shut Test University', 'Shut', 'shut.invalid', false, 41.8, -87.6,
        'America/Chicago', 'lakeside', 'us', 'chicagoland');
insert into auth.users (id, email) values
    ('24000000-0000-4000-8000-000000000011', 'nora@north.invalid'),
    ('24000000-0000-4000-8000-000000000016', 'demi@demo.invalid');
insert into public.profiles (id, university_id, first_name, last_name, grad_year, interests, guidelines_accepted_at)
values ('24000000-0000-4000-8000-000000000011', '24000000-0000-4000-8000-000000000001', 'Nora', 'North', 2027, '{valorant}', now()),
       ('24000000-0000-4000-8000-000000000016', (select id from public.universities where is_demo order by created_at limit 1),
        'Demi', 'Demo', 2027, '{valorant}', now());

create temp table plans (name text, id uuid) on commit drop;
grant select, insert on plans to authenticated, anon;

-- Nora hosts an online plan, an in-person one, and an online one she cancels.
set local role authenticated;
select pg_temp.act_as('24000000-0000-4000-8000-000000000011');
insert into plans select 'online', id from public.create_game('valorant', 'Need a 5th', now() + interval '1 day', 60, 5,
    'Discord after', 'x', 'x', 0, 0, null, true, null, null, null, null, true);
insert into plans select 'courts', id from public.create_game('basketball', 'Pickup', now() + interval '1 day', 60, 10,
    null, 'North courts', 'North campus', 41.83, -87.62, null, true);
insert into plans select 'cancelled', id from public.create_game('valorant', 'Called off', now() + interval '1 day', 60, 5,
    null, 'x', 'x', 0, 0, null, true, null, null, null, null, true);
select public.cancel_game((select id from plans where name = 'cancelled'));
-- Demi hosts one on the demo campus.
select pg_temp.act_as('24000000-0000-4000-8000-000000000016');
insert into plans select 'demo', id from public.create_game('valorant', 'Demo lobby', now() + interval '1 day', 60, 5,
    null, 'x', 'x', 0, 0, null, true, null, null, null, null, true);

-- One on the closed campus, which no RPC can make.
reset role;
with added as (
    insert into public.games (university_id, host_id, activity_slug, title, starts_at, duration_minutes, ends_at,
                              capacity, place_name, place_address, lat, lng, is_virtual)
    values ('24000000-0000-4000-8000-000000000002', '24000000-0000-4000-8000-000000000011', 'valorant', 'Shut lobby',
            now() + interval '1 day', 60, now() + interval '1 day 1 hour', 5, 'Virtual', 'Online', 41.8, -87.6, true)
    returning id
)
insert into plans select 'shut', id from added;

-- Signed out.
set local role anon;
select pg_temp.act_as(null);

select is(
    (select title from public.guest_online_games() where id = (select id from plans where name = 'online')),
    'Need a 5th', 'a guest sees an open campus''s online plan'
);
select is(
    (select host_school || ' ' || host_country || '/' || host_city from public.guest_online_games()
     where id = (select id from plans where name = 'online')),
    'North us/chicagoland', 'with where its host''s campus is'
);
select is(
    (select array[going_count, spots_left, capacity] from public.guest_online_games()
     where id = (select id from plans where name = 'online')),
    array[1, 4, 5], 'and how many are going'
);
select ok((select bool_and(is_virtual) from public.guest_online_games()), 'every row is an online plan');
select is((select count(*)::int from public.guest_online_games() where id = (select id from plans where name = 'courts')), 0,
    'in-person plans stay out');
select is((select count(*)::int from public.guest_online_games() where id = (select id from plans where name = 'cancelled')), 0,
    'cancelled ones too');
select is((select count(*)::int from public.guest_online_games() where id = (select id from plans where name = 'demo')), 0,
    'and the demo campus''s');
select is((select count(*)::int from public.guest_online_games() where id = (select id from plans where name = 'shut')), 0,
    'and a closed campus''s');

select is(
    (select array_agg(id order by id) from public.guest_games('24000000-0000-4000-8000-000000000001')),
    array[(select id from plans where name = 'courts')],
    'the campus map has the in-person plan, not the online one'
);

select ok((select count(*) from public.online_map_places) >= 4, 'guests read the drawing');
select is((select country || '/' || city from public.university_lookup where email_domain = 'north.invalid'),
    'us/chicagoland', 'and where a campus is on it');
select throws_ok($$ select host_id from public.games limit 1 $$, '42501', null, 'still not the games table');
select throws_ok($$ insert into public.online_map_places (id, kind, name, x, y, span) values ('zz', 'country', 'Z', 0, 0, 0.1) $$,
    '42501', null, 'or write to the drawing');

select * from finish();
rollback;
