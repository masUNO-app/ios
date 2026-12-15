-- 1.2 chat: flair, read receipts and last active with their switch, reactions and GIFs.
begin;
create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;
select no_plan();

create function pg_temp.act_as(p_user uuid) returns void language sql as $$
    select set_config('request.jwt.claim.sub', coalesce(p_user::text, ''), true)
$$;
-- How many pings of this kind the chat has had; -1 without Realtime (a bare Postgres).
create function pg_temp.pings(p_event text) returns integer language plpgsql security definer as $$
begin
    if to_regclass('realtime.messages') is null then return -1; end if;
    return (select count(*)::int from realtime.messages where event = p_event and topic like 'game:%:chat');
end $$;

-- Alice hosts; Bruno, Carla and Elena join; Darío stays out. Elena never accepts the chat rules.
insert into auth.users (id, email) values
    ('a0000000-0000-4000-8000-00000000000a', 'alice@tec.mx'),
    ('b0000000-0000-4000-8000-00000000000b', 'bruno@tec.mx'),
    ('c0000000-0000-4000-8000-00000000000c', 'carla@tec.mx'),
    ('d0000000-0000-4000-8000-00000000000d', 'dario@tec.mx'),
    ('e0000000-0000-4000-8000-00000000000e', 'elena@tec.mx');
update public.app_config set value = 'true' where key = 'chat_enabled';
set local role authenticated;
select pg_temp.act_as('a0000000-0000-4000-8000-00000000000a');
select public.complete_profile('Alice', 'Zamora', 2027, array['basketball'], 'en');
select pg_temp.act_as('b0000000-0000-4000-8000-00000000000b');
select public.complete_profile('Bruno', 'Ybarra', 2026, array['soccer'], 'es');
select pg_temp.act_as('c0000000-0000-4000-8000-00000000000c');
select public.complete_profile('Carla', 'Xochitl', 2028, array['tennis'], 'es');
select pg_temp.act_as('d0000000-0000-4000-8000-00000000000d');
select public.complete_profile('Darío', 'Vela', 2027, array['soccer'], 'es');
select pg_temp.act_as('e0000000-0000-4000-8000-00000000000e');
select public.complete_profile('Elena', 'Ulloa', 2027, array['soccer'], 'es');
select pg_temp.act_as('a0000000-0000-4000-8000-00000000000a');
create temp table t on commit drop as
select id, null::uuid as message from public.create_game('basketball', 'Pickup game', now() + interval '1 day', 60, 6, null,
    'Arena Borregos', 'Av. Junco de la Vega', 25.65, -100.29, null, true);
grant select, update on t to authenticated;
select public.accept_chat_rules();
select pg_temp.act_as('b0000000-0000-4000-8000-00000000000b');
select public.join_game((select id from t));
select public.accept_chat_rules();
select pg_temp.act_as('c0000000-0000-4000-8000-00000000000c');
select public.join_game((select id from t));
select public.accept_chat_rules();
select pg_temp.act_as('e0000000-0000-4000-8000-00000000000e');
select public.join_game((select id from t));

-- Flair ------------------------------------------------------------------------------------------
select pg_temp.act_as('b0000000-0000-4000-8000-00000000000b');
select is((select flair from public.my_profile), null, 'nobody starts with a flair');
select is(public.set_flair(E'  Padel \n  🎾 '), 'Padel 🎾', 'flair is trimmed to one line');
select is((select flair from public.my_profile), 'Padel 🎾', 'my_profile shows it');
select is((select flair from public.game_attendees where user_id = auth.uid()), 'Padel 🎾', 'so does Who''s going');
select is(public.set_flair(repeat('x', 20)), repeat('x', 20), '20 characters fit');
select throws_ok($$ select public.set_flair(repeat('x', 21)) $$, 'P0001', 'invalid_text', '21 don''t');
select throws_ok($$ select public.set_flair('www.spam.com') $$, 'P0001', 'invalid_text', 'no links');
select throws_ok($$ select public.set_flair('pinche') $$, 'P0001', 'invalid_text', 'no blocked words');
select throws_ok($$ select public.set_flair('masUNO team') $$, 'P0001', 'flair_reserved', 'no passing for masUNO');
select throws_ok($$ select public.set_flair('Anfitrión') $$, 'P0001', 'flair_reserved', 'or for a host, accents and all');
select throws_ok($$ select public.set_flair(U&'abc\202Edef') $$, 'P0001', 'invalid_text', 'no direction-changing characters');
select throws_ok($$ select public.set_flair(U&'abc\200Bdef') $$, 'P0001', 'invalid_text', 'no invisible ones');
select lives_ok($$ select public.set_flair('Ghost 👨‍👩‍👧') $$, 'a word that only contains "host" and a joined emoji are fine');
select is(public.set_flair('   '), null, 'blank removes it');
select is(public.set_flair('Bass 🎸'), 'Bass 🎸', 'and it can be set again');
select throws_ok($$ update public.profiles set flair = 'x' $$, '42501', null, 'only set_flair writes it');

-- Read receipts and last active ------------------------------------------------------------------
select pg_temp.act_as('a0000000-0000-4000-8000-00000000000a');
update t set message = (select id from public.send_message((select id from t), 'Hola', gen_random_uuid()));
select is((select sender_flair from public.game_messages), null, 'a message from someone with no flair has none');

select pg_temp.act_as('b0000000-0000-4000-8000-00000000000b');
select public.mark_chat_read((select id from t));
reset role;
select is((select shared_read_at from private.chat_reads), null, 'reading on an older build shares nothing');
select isnt((select last_read_at from private.chat_reads), null, 'and still counts as read');
set local role authenticated;
select pg_temp.act_as('a0000000-0000-4000-8000-00000000000a');
select is((select shares_activity from public.my_profile), true, 'the switch starts on');
select is_empty($$ select 1 from public.chat_members((select id from t)) $$, 'before opening 1.2, nobody shows');
select public.touch_presence();
select is_empty($$ select 1 from public.chat_members((select id from t)) $$, 'people on older builds don''t show');

select pg_temp.act_as('b0000000-0000-4000-8000-00000000000b');
select public.touch_presence();
select pg_temp.act_as('a0000000-0000-4000-8000-00000000000a');
select results_eq($$ select user_id, read_at, last_active_at from public.chat_members((select id from t)) $$,
    $$ values ('b0000000-0000-4000-8000-00000000000b'::uuid, null::timestamptz, now()) $$,
    'Bruno shows as active, and never for something read before 1.2');
select pg_temp.act_as('b0000000-0000-4000-8000-00000000000b');
create temp table before_read on commit drop as select pg_temp.pings('read') as n;
select public.mark_chat_read((select id from t));
select ok(pg_temp.pings('read') in (-1, (select n + 1 from before_read)), 'reading a new message pings the chat');
select public.mark_chat_read((select id from t));
select ok(pg_temp.pings('read') in (-1, (select n + 1 from before_read)), 'reading it again doesn''t');
select pg_temp.act_as('a0000000-0000-4000-8000-00000000000a');
select is((select read_at from public.chat_members((select id from t))), now(), 'Alice sees that Bruno read it');

select pg_temp.act_as('d0000000-0000-4000-8000-00000000000d');
select public.touch_presence();
select is_empty($$ select 1 from public.chat_members((select id from t)) $$, 'someone not going sees nobody');
select throws_ok($$ select 1 from private.presence $$, '42501', null, 'nobody reads the table directly');

-- The switch works both ways.
select pg_temp.act_as('b0000000-0000-4000-8000-00000000000b');
select is(public.set_activity_sharing(false), false, 'Bruno turns it off');
select is((select shares_activity from public.my_profile), false, 'my_profile says so');
select public.touch_presence();
select public.mark_chat_read((select id from t));
select is_empty($$ select 1 from public.chat_members((select id from t)) $$, 'Bruno no longer sees Alice');
select pg_temp.act_as('a0000000-0000-4000-8000-00000000000a');
select is_empty($$ select 1 from public.chat_members((select id from t)) $$, 'Alice no longer sees Bruno');
reset role;
select is((select last_active_at from private.presence where user_id = 'b0000000-0000-4000-8000-00000000000b'), null,
    'opening the app with it off leaves no time');
select is((select shared_read_at from private.chat_reads where user_id = 'b0000000-0000-4000-8000-00000000000b'), null,
    'and reading leaves no receipt');
set local role authenticated;
select pg_temp.act_as('b0000000-0000-4000-8000-00000000000b');
select public.set_activity_sharing(true);
select pg_temp.act_as('a0000000-0000-4000-8000-00000000000a');
select results_eq($$ select user_id, read_at from public.chat_members((select id from t)) $$,
    $$ values ('b0000000-0000-4000-8000-00000000000b'::uuid, null::timestamptz) $$, 'back on starts over, with no old receipts');
select throws_ok($$ select public.set_activity_sharing(null) $$, 'P0001', 'invalid_input', 'it''s on or off');

reset role;
update private.presence set last_active_at = now() - interval '8 days' where user_id = 'b0000000-0000-4000-8000-00000000000b';
set local role authenticated;
select pg_temp.act_as('a0000000-0000-4000-8000-00000000000a');
select is((select last_active_at from public.chat_members((select id from t))), null, 'over a week ago isn''t said');
select public.block('b0000000-0000-4000-8000-00000000000b');
select is_empty($$ select 1 from public.chat_members((select id from t)) $$, 'a blocked person doesn''t show');
reset role;
delete from public.blocks;
insert into public.rsvps (event_id, user_id, role)
select id, 'b0000000-0000-4000-8000-00000000000b', 'player' from t on conflict do nothing;
update public.profiles set banned_at = now() where id = 'b0000000-0000-4000-8000-00000000000b';
set local role authenticated;
select pg_temp.act_as('a0000000-0000-4000-8000-00000000000a');
select is_empty($$ select 1 from public.chat_members((select id from t)) $$, 'nor does a banned one');
reset role;
update public.profiles set banned_at = null where id = 'b0000000-0000-4000-8000-00000000000b';
set local role authenticated;

-- Reactions --------------------------------------------------------------------------------------
select pg_temp.act_as('b0000000-0000-4000-8000-00000000000b');
create temp table before_react on commit drop as select pg_temp.pings('reaction') as n;
select is((select reactions from public.react((select message from t), '🔥')) -> 0 ->> 'emoji', '🔥', 'Bruno reacts');
select ok(pg_temp.pings('reaction') in (-1, (select n + 1 from before_react)), 'and the chat hears about it');
select is((select reactions from public.react((select message from t), '👍')),
    '[{"emoji": "👍", "user_id": "b0000000-0000-4000-8000-00000000000b", "first_name": "Bruno", "last_initial": "Y", "grad_year": 2026}]'::jsonb,
    'a second reaction replaces the first');
select lives_ok($$ select public.react((select message from t), '👍') $$, 'the same one again is fine');
select ok(pg_temp.pings('reaction') in (-1, (select n + 2 from before_react)), 'and says nothing new');
select throws_ok($$ select public.react((select message from t), '💩') $$, 'P0001', 'invalid_input', 'only the six');
select pg_temp.act_as('e0000000-0000-4000-8000-00000000000e');
select throws_ok($$ select public.react((select message from t), '👍') $$, 'P0001', 'chat_rules_required', 'chat rules come first');
select pg_temp.act_as('d0000000-0000-4000-8000-00000000000d');
select throws_ok($$ select public.react((select message from t), '👍') $$, 'P0001', 'not_found', 'not if you aren''t going');
select is_empty($$ select 1 from public.game_messages $$, 'who can''t see the message either');

-- A block hides the reaction both in the view and in what react returns.
select pg_temp.act_as('c0000000-0000-4000-8000-00000000000c');
select public.react((select message from t), '❤️');
select public.block('b0000000-0000-4000-8000-00000000000b');
select is((select jsonb_array_length(reactions) from public.game_messages), 1, 'Carla sees only her own after blocking Bruno');
select is((select jsonb_array_length(reactions) from public.react((select message from t), '😂')), 1, 'the same when she reacts');
select pg_temp.act_as('a0000000-0000-4000-8000-00000000000a');
select is((select jsonb_array_length(reactions) from public.game_messages), 2, 'Alice sees both');
select pg_temp.act_as('c0000000-0000-4000-8000-00000000000c');
select is((select reactions from public.react((select message from t))), '[]'::jsonb, 'null takes it back');
select throws_ok($$ insert into private.chat_reactions values ((select message from t), auth.uid(), '👍') $$, '42501', null,
    'only react writes them');

reset role;
update public.games set starts_at = now() - interval '26 hours', ends_at = now() - interval '25 hours' where id = (select id from t);
set local role authenticated;
select pg_temp.act_as('b0000000-0000-4000-8000-00000000000b');
select throws_ok($$ select public.react((select message from t), '🔥') $$, 'P0001', 'ended', 'reactions close with the chat');
select lives_ok($$ select public.react((select message from t)) $$, 'but can still be taken back');
reset role;
update public.games set starts_at = now() + interval '1 day', ends_at = now() + interval '25 hours' where id = (select id from t);
set local role authenticated;

-- GIFs -------------------------------------------------------------------------------------------
select pg_temp.act_as('b0000000-0000-4000-8000-00000000000b');
select results_eq(
    $$ select body, gif_id, gif_width, gif_height, sender_flair, reactions
       from public.send_message((select id from t), 'GIF · Happy dance', gen_random_uuid(), '{}', '{"id":"l0MYt5jPR6QX5pnqM","width":480,"height":270}') $$,
    $$ values ('GIF · Happy dance', 'l0MYt5jPR6QX5pnqM', 480, 270, 'Bass 🎸', '[]'::jsonb) $$, 'a GIF, with its title as the text');
select is((select body from public.send_message((select id from t), 'pinche GIF', gen_random_uuid(), '{}', '{"id":"abc","width":1,"height":1}')),
    'GIF', 'a title the filter refuses is dropped');
select is((select body from public.send_message((select id from t), null, gen_random_uuid(), '{}', '{"id":"abc","width":1,"height":1}')),
    'GIF', 'so is none at all');
select throws_ok($$ select public.send_message((select id from t), 'GIF', gen_random_uuid(), '{}', '{"id":"../x","width":1,"height":1}') $$,
    'P0001', 'invalid_input', 'only a GIPHY ID');
select throws_ok($$ select public.send_message((select id from t), 'GIF', gen_random_uuid(), '{}', '{"id":"abc","width":"wide","height":1}') $$,
    'P0001', 'invalid_input', 'with a size');
select throws_ok($$ select public.send_message((select id from t), 'GIF', gen_random_uuid(), '{}', '[]') $$,
    'P0001', 'invalid_input', 'in an object');
select is((select gif_id from public.send_message((select id from t), 'Hola', gen_random_uuid())), null, 'three arguments still work, with no GIF');
select is((select gif_id from public.send_message(p_game_id => (select id from t), p_body => 'Hola', p_client_id => gen_random_uuid(), p_mentions => '{}')),
    null, 'and four, as 1.1 sends');

select pg_temp.act_as('a0000000-0000-4000-8000-00000000000a');
select public.report_message((select id from public.game_messages where gif_id = 'l0MYt5jPR6QX5pnqM'), 'inappropriate');
reset role;
select is((select message_body from public.reports where message_id is not null),
    'GIF · Happy dance [https://giphy.com/gifs/l0MYt5jPR6QX5pnqM]', 'a report says which GIF');
update public.app_config set value = 'false' where key = 'gifs_enabled';
set local role authenticated;
select throws_ok($$ select public.send_message((select id from t), 'GIF', gen_random_uuid(), '{}', '{"id":"abc","width":1,"height":1}') $$,
    'P0001', 'gifs_disabled', 'the switch stops GIFs');
select lives_ok($$ select public.send_message((select id from t), 'Hola', gen_random_uuid()) $$, 'but not messages');

-- Access -----------------------------------------------------------------------------------------
reset role;
select ok(not has_function_privilege('anon', f, 'execute'), f || ' is closed to signed-out callers')
from unnest(array['public.set_flair(text)', 'public.touch_presence()', 'public.set_activity_sharing(boolean)',
    'public.chat_members(uuid)', 'public.react(uuid,text)', 'public.send_message(uuid,text,uuid,uuid[],jsonb)']) f;
select ok(not has_function_privilege('authenticated', 'private.shares_activity(uuid)', 'execute'), 'shares_activity is private');
-- The report above was made in this same transaction, which would recheck its message mid-delete.
delete from public.reports;
delete from public.profiles where id = 'b0000000-0000-4000-8000-00000000000b';
select is_empty($$ select 1 from private.presence where user_id = 'b0000000-0000-4000-8000-00000000000b' $$, 'it all goes with the account');

select * from finish();
rollback;
