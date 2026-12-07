-- Regions (20261204000000): students in the same region see, join, chat in and report each other's
-- plans and see each other's names; in-person plans don't cross regions (online ones do since
-- 20261205000000_online_map); the house account is seen everywhere;
-- interest tips cross campuses only for virtual plans; live updates have a region topic.
begin;
create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;
select plan(25);

create function pg_temp.act_as(p_user uuid) returns void language sql as $$
    select set_config('request.jwt.claim.sub', coalesce(p_user::text, ''), true)
$$;

-- Two campuses in one region, one campus in another.
insert into public.universities (id, name, short_name, email_domain, signup_enabled, center_lat, center_lng, timezone, region)
values ('22000000-0000-4000-8000-000000000001', 'North Test University', 'North', 'north.invalid', true, 41.83, -87.62, 'America/Chicago', 'lakeside'),
       ('22000000-0000-4000-8000-000000000002', 'South Test University', 'South', 'south.invalid', true, 41.87, -87.65, 'America/Chicago', 'lakeside'),
       ('22000000-0000-4000-8000-000000000003', 'Far Test University', 'Far', 'far.invalid', true, 25.65, -100.29, 'America/Monterrey', 'faraway');
insert into auth.users (id, email) values
    ('22000000-0000-4000-8000-000000000011', 'nora@north.invalid'),
    ('22000000-0000-4000-8000-000000000012', 'sam@south.invalid'),
    ('22000000-0000-4000-8000-000000000013', 'saul@south.invalid'),
    ('22000000-0000-4000-8000-000000000014', 'fede@far.invalid');
insert into public.profiles (id, university_id, first_name, last_name, grad_year, interests, guidelines_accepted_at, chat_rules_accepted_at)
values ('22000000-0000-4000-8000-000000000011', '22000000-0000-4000-8000-000000000001', 'Nora', 'North', 2027, '{valorant}', now(), now()),
       ('22000000-0000-4000-8000-000000000012', '22000000-0000-4000-8000-000000000002', 'Sam', 'South', 2027, '{valorant,basketball}', now(), now()),
       ('22000000-0000-4000-8000-000000000013', '22000000-0000-4000-8000-000000000002', 'Saul', 'South', 2028, '{}', now(), now()),
       ('22000000-0000-4000-8000-000000000014', '22000000-0000-4000-8000-000000000003', 'Fede', 'Far', 2026, '{valorant}', now(), now());
update public.app_config set value = 'true' where key = 'chat_enabled';

-- Existing campuses: since 20261208000100 every campus but the demo is in global; the demo in demo.
select is((select region from public.universities where email_domain = 'tec.mx'), 'global', 'Tec is in global');
select is((select count(*)::int from public.universities where is_demo and region <> 'demo'), 0, 'the demo campus is alone');
select is((select region from public.university_lookup where id = '22000000-0000-4000-8000-000000000001'), 'lakeside',
    'the lookup says which region a school is in');

-- Nora at North hosts an online Valorant plan and a basketball game.
set local role authenticated;
select pg_temp.act_as('22000000-0000-4000-8000-000000000011');
create temp table plans (name text, id uuid) on commit drop;
grant select, insert on plans to authenticated;
insert into plans select 'online', id from public.create_game('valorant', 'Need a 5th', now() + interval '1 day', 60, 5,
    null, 'x', 'x', 0, 0, null, true, null, null, null, null, true);
insert into plans select 'courts', id from public.create_game('basketball', 'Pickup', now() + interval '1 day', 60, 10,
    null, 'North courts', 'North campus', 41.83, -87.62, null, true);
select is((select host_school from public.game_cards where id = (select id from plans where name = 'online')), 'North',
    'a card names the host''s school');
select is(private.my_region_games_topic(), 'region:lakeside:games', 'the region topic');
select is((select university_region from public.my_profile), 'lakeside', 'my profile says my region');

-- Sam at South sees both, with Nora's name, joins, sees who's going and chats.
select pg_temp.act_as('22000000-0000-4000-8000-000000000012');
select is((select count(*)::int from public.game_cards where id in (select id from plans)), 2,
    'another school in the region sees its plans');
select is((select host_first_name from public.game_cards where id = (select id from plans where name = 'online')), 'Nora',
    'with the host''s name');
select is((select going_count from public.join_game((select id from plans where name = 'online'))), 2,
    'and joins one');
select is((select count(*)::int from public.game_attendees where event_id = (select id from plans where name = 'online')), 2,
    'and sees who''s going');
select lives_ok($$ select public.send_message((select id from plans where name = 'online'), 'Hola', gen_random_uuid()) $$,
    'and chats in it');
select lives_ok($$ select public.import_bookmarks(array[(select id from plans where name = 'courts')], null) $$,
    'and saves one');
select lives_ok($$ select public.report(null, (select id from plans where name = 'courts'), 'spam', null) $$,
    'and can report one');
select lives_ok($$ select public.report('22000000-0000-4000-8000-000000000011', null, 'spam', null) $$,
    'and its host');
select is((select count(*)::int from public.profiles where id = '22000000-0000-4000-8000-000000000011'), 1,
    'sees the host''s profile');

-- Fede, in another region, sees none of the in-person plan or its people (online plans: online_map).
select pg_temp.act_as('22000000-0000-4000-8000-000000000014');
select is((select count(*)::int from public.game_cards where id = (select id from plans where name = 'courts')), 0,
    'another region doesn''t see an in-person plan');
select throws_ok($$ select public.join_game((select id from plans where name = 'courts')) $$,
    'P0001', 'not_found', 'and can''t join');
select throws_ok($$ select public.send_message((select id from plans where name = 'courts'), 'Hola', gen_random_uuid()) $$,
    'P0001', null, 'or chat');
select throws_ok($$ select public.report('22000000-0000-4000-8000-000000000013', null, 'spam', null) $$,
    'P0001', 'invalid_input', 'or report its people');
select is((select count(*)::int from public.profiles where id = '22000000-0000-4000-8000-000000000013'), 0,
    'or see their profiles');
select is((select count(*)::int from public.game_attendees where event_id = (select id from plans where name = 'courts')), 0,
    'or who''s going');
select is((select count(*)::int from public.profiles where id = '5e000000-0000-4000-8000-000000000001'), 1,
    'everyone sees the house account');

-- Interest tips: the online plan tells Valorant players in the region, the basketball game only North.
reset role;
select is((select count(*)::int from private.notification_outbox
    where event_id = (select id from plans where name = 'online') and kind = 'interest_match'
      and user_id = '22000000-0000-4000-8000-000000000012'), 1, 'an online plan tips the region');
select is((select count(*)::int from private.notification_outbox
    where event_id = (select id from plans where name = 'courts') and kind = 'interest_match'
      and user_id = '22000000-0000-4000-8000-000000000012'), 0, 'an in-person one only its campus');
select is((select count(*)::int from private.notification_outbox
    where event_id in (select id from plans) and kind = 'interest_match'
      and user_id = '22000000-0000-4000-8000-000000000014'), 0, 'and never another region');

select * from finish();
rollback;
