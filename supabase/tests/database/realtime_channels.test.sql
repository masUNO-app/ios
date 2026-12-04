-- Private channels (20261201000100): Realtime authorizes a channel by reading realtime.messages as
-- the signed-in person with `realtime.topic` set, so that read must work for every topic the app
-- joins. It failed for all of them while the campus policy read `profiles`.
begin;
create extension if not exists pgtap with schema extensions;
select plan(7);

create function pg_temp.act_as(p_user uuid) returns void language sql as $$
    select set_config('request.jwt.claim.sub', coalesce(p_user::text, ''), true)
$$;
-- What realtime.authorize sets before it reads.
create function pg_temp.join_topic(p_topic text) returns void language sql as $$
    select set_config('realtime.topic', p_topic, true)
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
select public.complete_profile('Carla', 'Xochitl', 2028, array['tennis'], 'es');

select pg_temp.act_as('a0000000-0000-4000-8000-00000000000a');
create temp table t (id uuid, chat_topic text, campus_topic text) on commit drop;
insert into t (id) select id from public.create_game('basketball', 'Pickup game', now() + interval '1 day', 60, 6, null,
    'Arena Borregos', 'Av. Junco de la Vega', 25.65, -100.29, null, true);
reset role;
update t set chat_topic = 'game:' || t.id::text || ':chat',
             campus_topic = 'campus:' || g.university_id::text || ':games'
from public.games g where g.id = t.id;
grant select on t to authenticated;
set local role authenticated;
select pg_temp.act_as('b0000000-0000-4000-8000-00000000000b');
select public.join_game((select id from t));

-- Each check is skipped where there's no Realtime schema (a bare Postgres).
create function pg_temp.visible(p_topic text) returns integer language plpgsql as $$
begin
    if to_regclass('realtime.messages') is null then return -1; end if;
    perform pg_temp.join_topic(p_topic);
    return (select count(*)::int from realtime.messages);
end $$;

-- Bruno is going: he can join the game's chat and his campus's game list.
select lives_ok($$ select pg_temp.visible((select chat_topic from t)) $$, 'joining a game''s chat doesn''t error');
select ok(pg_temp.visible((select chat_topic from t)) <> 0, 'a player can join the game''s chat channel');
select lives_ok($$ select pg_temp.visible((select campus_topic from t)) $$, 'joining the campus list doesn''t error');
select ok(pg_temp.visible((select campus_topic from t)) <> 0, 'a member can join their campus''s game list');

-- Carla isn't going: same campus list, but not the chat.
select pg_temp.act_as('c0000000-0000-4000-8000-00000000000c');
select ok(pg_temp.visible((select chat_topic from t)) in (0, -1), 'someone not going can''t join the chat');
select ok(pg_temp.visible((select campus_topic from t)) <> 0, 'but can join the campus list');

-- Signed out: nothing.
select pg_temp.act_as(null);
select ok(pg_temp.visible((select campus_topic from t)) in (0, -1), 'no profile, no campus channel');

select * from finish();
rollback;
