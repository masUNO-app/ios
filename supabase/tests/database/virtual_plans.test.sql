-- Virtual plans (20261130000300): esports only, pinned at the host's campus as "Virtual" whatever
-- place was sent, no meet-up spot, kept by an edit that doesn't say, and the catalog's switch.
begin;
create extension if not exists pgtap with schema extensions;
select plan(12);

create function pg_temp.act_as(p_user uuid) returns void language sql as $$
    select set_config('request.jwt.claim.sub', coalesce(p_user::text, ''), true)
$$;

insert into auth.users (id, email) values ('a0000000-0000-4000-8000-00000000000a', 'alice@tec.mx');

set local role authenticated;
select pg_temp.act_as('a0000000-0000-4000-8000-00000000000a');
select public.complete_profile('Alice', 'Zamora', 2027, array['valorant'], 'en');

-- The catalog tells 1.0 which kinds can be played online.
select is((select k->>'supports_virtual' from jsonb_array_elements(public.activity_catalog('1.0')->'kinds') k
           where k->>'slug' = 'esports'), 'true', 'esports can be played online');
select is((select k->>'supports_virtual' from jsonb_array_elements(public.activity_catalog('1.0')->'kinds') k
           where k->>'slug' = 'sport'), 'false', 'sports can''t');

-- A sport can't be virtual.
select throws_ok($$ select public.create_game('soccer', 'Online soccer', now() + interval '1 day', 60, 10, null,
    'Field', 'Tec', 25.65, -100.29, null, true, null, null, null, null, true) $$,
    'P0001', 'invalid_input', 'a sport can''t be virtual');

-- An esports plan can, wherever the app said it was.
create temp table plans on commit drop as
select id from public.create_game('valorant', 'Ranked from home', now() + interval '1 day', 60, 5, null,
    'Somewhere', 'Anywhere', 10, 10, 'Lobby 3', true, null, null, null, null, true);
grant select on plans to authenticated;

select is((select is_virtual from public.game_cards where id = (select id from plans)), true, 'it''s virtual');
select is((select place_name || ' / ' || place_address from public.game_cards where id = (select id from plans)),
    'Virtual / Online', 'named Virtual, Online');
select is((select (lat, lng)::text from public.game_cards where id = (select id from plans)),
    (select (u.center_lat, u.center_lng)::text from public.universities u
     join public.profiles p on p.university_id = u.id where p.id = 'a0000000-0000-4000-8000-00000000000a'),
    'pinned at the campus center');
select is((select meet_point from public.game_cards where id = (select id from plans)), null, 'with no meet-up spot');

-- An edit from a build that doesn't know about virtual plans keeps it virtual.
select lives_ok(format($$ select public.update_game(%L, 'valorant', 'Ranked from home', starts_at, 60, 6, null,
    'Virtual', 'Online', lat, lng, null, true) from public.game_cards where id = %L $$,
    (select id from plans), (select id from plans)), 'an old edit goes through');
select is((select is_virtual from public.game_cards where id = (select id from plans)), true, 'and keeps it virtual');

-- Moving it to a place makes it an in-person plan there, and tells everyone going.
select lives_ok(format($$ select public.update_game(%L, 'valorant', 'Ranked at the game room', starts_at, 60, 6, null,
    'Game room', 'Tec', 25.65, -100.29, null, true, null, null, null, null, false) from public.game_cards where id = %L $$,
    (select id from plans), (select id from plans)), 'moving it to a place goes through');
select is((select (is_virtual, place_name)::text from public.game_cards where id = (select id from plans)),
    '(f,"Game room")', 'and it''s at the game room');
select ok((select material_change_at is not null from public.game_cards where id = (select id from plans)),
    'as a place change');

select * from finish();
rollback;
