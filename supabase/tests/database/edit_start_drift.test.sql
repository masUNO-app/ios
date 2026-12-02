-- Edit start drift (20261201000000): a start sent back within a millisecond of the stored one is the
-- stored one, so a title edit from an app with float noise doesn't tell everyone the plan moved.
begin;
create extension if not exists pgtap with schema extensions;
select plan(6);

create function pg_temp.act_as(p_user uuid) returns void language sql as $$
    select set_config('request.jwt.claim.sub', coalesce(p_user::text, ''), true)
$$;

insert into auth.users (id, email) values ('a0000000-0000-4000-8000-00000000000b', 'bruno@tec.mx');

set local role authenticated;
select pg_temp.act_as('a0000000-0000-4000-8000-00000000000b');
select public.complete_profile('Bruno', 'Zamora', 2027, array['soccer'], 'en');

create temp table plans on commit drop as
select id, starts_at from public.create_game('soccer', 'Pickup', date_trunc('milliseconds', now() + interval '1 day'),
    60, 10, null, 'Field', 'Tec', 25.65, -100.29, null, true);
grant select on plans to authenticated;

-- What 0.9 sends: the start a millisecond early, from a title-only edit.
select lives_ok(format($$ select public.update_game(%L, 'soccer', 'Pickup after class', %L::timestamptz - interval '1 millisecond',
    60, 10, null, 'Field', 'Tec', 25.65, -100.29, null, true) $$, (select id from plans), (select starts_at from plans)),
    'a title edit with a drifted start goes through');
select is((select starts_at from public.game_cards where id = (select id from plans)), (select starts_at from plans),
    'the start stays exactly as stored');
select is((select count(*)::int from public.game_activity where event_id = (select id from plans) and kind = 'time_or_place_changed'),
    0, 'nobody is told the time or place changed');
select is((select material_change_at from public.game_cards where id = (select id from plans)), null,
    'and it isn''t a material change');

-- A real move still is one.
select lives_ok(format($$ select public.update_game(%L, 'soccer', 'Pickup after class', %L::timestamptz + interval '30 minutes',
    60, 10, null, 'Field', 'Tec', 25.65, -100.29, null, true) $$, (select id from plans), (select starts_at from plans)),
    'moving the start goes through');
select is((select count(*)::int from public.game_activity where event_id = (select id from plans) and kind = 'time_or_place_changed'),
    1, 'and everyone is told');

select * from finish();
rollback;
