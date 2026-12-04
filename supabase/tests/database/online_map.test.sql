-- Online view (20261205000000): an online plan is seen and joined by students in any region, with
-- its host's country and city; in-person plans still stay in their region; blocks still hide it;
-- the demo campus's online plans stay in demo; online plans ping `online:games`.
begin;
create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;
select plan(26);

create function pg_temp.act_as(p_user uuid) returns void language sql as $$
    select set_config('request.jwt.claim.sub', coalesce(p_user::text, ''), true)
$$;

-- North (Chicagoland, United States) and Far (Monterrey, Mexico), in different regions.
insert into public.universities (id, name, short_name, email_domain, signup_enabled, center_lat, center_lng, timezone,
                                 region, country, city)
values ('23000000-0000-4000-8000-000000000001', 'North Test University', 'North', 'north.invalid', true, 41.83, -87.62,
        'America/Chicago', 'lakeside', 'us', 'chicagoland'),
       ('23000000-0000-4000-8000-000000000003', 'Far Test University', 'Far', 'far.invalid', true, 25.65, -100.29,
        'America/Monterrey', 'faraway', 'mx', 'monterrey');
insert into auth.users (id, email) values
    ('23000000-0000-4000-8000-000000000011', 'nora@north.invalid'),
    ('23000000-0000-4000-8000-000000000014', 'fede@far.invalid'),
    ('23000000-0000-4000-8000-000000000015', 'bea@far.invalid'),
    ('23000000-0000-4000-8000-000000000016', 'demi@demo.invalid');
insert into public.profiles (id, university_id, first_name, last_name, grad_year, interests, guidelines_accepted_at, chat_rules_accepted_at)
values ('23000000-0000-4000-8000-000000000011', '23000000-0000-4000-8000-000000000001', 'Nora', 'North', 2027, '{valorant}', now(), now()),
       ('23000000-0000-4000-8000-000000000014', '23000000-0000-4000-8000-000000000003', 'Fede', 'Far', 2026, '{valorant}', now(), now()),
       ('23000000-0000-4000-8000-000000000015', '23000000-0000-4000-8000-000000000003', 'Bea', 'Far', 2026, '{valorant}', now(), now()),
       ('23000000-0000-4000-8000-000000000016', (select id from public.universities where is_demo order by created_at limit 1),
        'Demi', 'Demo', 2027, '{valorant}', now(), now());
update public.app_config set value = 'true' where key = 'chat_enabled';

-- Places and campuses.
select is((select count(*)::int from public.online_map_places where id in ('us', 'mx', 'chicagoland', 'monterrey')), 4,
    'the drawing has the United States, Mexico, Chicagoland and Monterrey');
select is((select country || '/' || city from public.universities where email_domain = 'tec.mx'), 'mx/monterrey',
    'Tec is in Monterrey, Mexico');
select is((select count(*)::int from public.universities where region = 'chicagoland' and city <> 'chicagoland'), 0,
    'Chicagoland campuses are in Chicagoland');

set local role anon;
select throws_ok($$ select count(*) from public.online_map_places $$, '42501', null, 'guests can''t read the drawing');

-- Nora hosts an online Valorant plan and a basketball game.
set local role authenticated;
select pg_temp.act_as('23000000-0000-4000-8000-000000000011');
select ok((select count(*) from public.online_map_places) >= 4, 'students read the drawing');
create temp table plans (name text, id uuid) on commit drop;
grant select, insert on plans to authenticated;
insert into plans select 'online', id from public.create_game('valorant', 'Need a 5th', now() + interval '1 day', 60, 5,
    null, 'x', 'x', 0, 0, null, true, null, null, null, null, true);
insert into plans select 'courts', id from public.create_game('basketball', 'Pickup', now() + interval '1 day', 60, 10,
    null, 'North courts', 'North campus', 41.83, -87.62, null, true);
select is((select host_country || '/' || host_city from public.game_cards where id = (select id from plans where name = 'online')),
    'us/chicagoland', 'a card says the host''s country and city');
select is((select university_country || '/' || university_city from public.my_profile), 'us/chicagoland',
    'my profile says my country and city');
select is(private.my_online_games_topic(), 'online:games', 'every student has the online topic');

-- Fede, in another region and country, sees the online plan with Nora's name, but not the courts.
select pg_temp.act_as('23000000-0000-4000-8000-000000000014');
select is((select host_first_name from public.game_cards where id = (select id from plans where name = 'online')), 'Nora',
    'another country sees an online plan, with the host''s name');
select is((select count(*)::int from public.game_cards where id = (select id from plans where name = 'courts')), 0,
    'but not an in-person one');
select throws_ok($$ select public.join_game((select id from plans where name = 'courts')) $$,
    'P0001', 'not_found', 'and can''t join it');
select is((select going_count from public.join_game((select id from plans where name = 'online'))), 2,
    'joins the online one');
select is((select count(*)::int from public.game_attendees where event_id = (select id from plans where name = 'online')), 2,
    'sees who''s going');
select lives_ok($$ select public.send_message((select id from plans where name = 'online'), 'Hola', gen_random_uuid()) $$,
    'chats in it');
select lives_ok($$ select public.import_bookmarks(array[(select id from plans where name = 'online')], null) $$,
    'saves it');
select lives_ok($$ select public.report(null, (select id from plans where name = 'online'), 'spam', null) $$,
    'and can report it');
select lives_ok($$ select public.report('23000000-0000-4000-8000-000000000011', null, 'spam', null) $$,
    'and its host');

-- Nora sees Fede once he's in her plan.
select pg_temp.act_as('23000000-0000-4000-8000-000000000011');
select is((select first_name from public.game_attendees
           where event_id = (select id from plans where name = 'online') and user_id = '23000000-0000-4000-8000-000000000014'),
    'Fede', 'the host sees a player from another country');

-- Bea, whom Nora blocked, sees neither the plan nor Nora.
select public.block('23000000-0000-4000-8000-000000000015');
select pg_temp.act_as('23000000-0000-4000-8000-000000000015');
select is((select count(*)::int from public.game_cards where id = (select id from plans where name = 'online')), 0,
    'a blocked student doesn''t see the online plan');
select throws_ok($$ select public.join_game((select id from plans where name = 'online')) $$,
    'P0001', 'not_found', 'or join it');
select is((select count(*)::int from public.profiles where id = '23000000-0000-4000-8000-000000000011'), 0,
    'or see its host');

-- Demi, on the demo campus, sees real online plans; hers stay in demo.
select pg_temp.act_as('23000000-0000-4000-8000-000000000016');
select is((select count(*)::int from public.game_cards where id = (select id from plans where name = 'online')), 1,
    'a demo account sees a real online plan');
insert into plans select 'demo', id from public.create_game('valorant', 'Demo lobby', now() + interval '1 day', 60, 5,
    null, 'x', 'x', 0, 0, null, true, null, null, null, null, true);
select pg_temp.act_as('23000000-0000-4000-8000-000000000014');
select is((select count(*)::int from public.game_cards where id = (select id from plans where name = 'demo')), 0,
    'a demo campus''s online plan stays in demo');
select throws_ok($$ select public.join_game((select id from plans where name = 'demo')) $$,
    'P0001', 'not_found', 'and can''t be joined from outside');

-- Live updates: online plans ping `online:games`; in-person and demo ones don't.
reset role;
select ok(
    to_regclass('realtime.messages') is null
    or exists (select 1 from realtime.messages
               where topic = 'online:games' and payload -> 'ids' ? (select id::text from plans where name = 'online')),
    'an online plan pings online:games'
);
select ok(
    to_regclass('realtime.messages') is null
    or not exists (select 1 from realtime.messages
                   where topic = 'online:games'
                     and payload -> 'ids' ?| array[(select id::text from plans where name = 'courts'),
                                                   (select id::text from plans where name = 'demo')]),
    'an in-person or demo plan doesn''t'
);

select * from finish();
rollback;
