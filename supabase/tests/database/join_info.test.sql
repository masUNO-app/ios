-- Join details (20261204000200): only the host and the players going read them, nobody can read
-- the table, and an edit tells the players without carrying the text.
begin;
create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;
select plan(15);

create function pg_temp.act_as(p_user uuid) returns void language sql as $$
    select set_config('request.jwt.claim.sub', coalesce(p_user::text, ''), true)
$$;

insert into public.universities (id, name, short_name, email_domain, signup_enabled, center_lat, center_lng, timezone)
values ('23000000-0000-4000-8000-000000000001', 'Join Info Tests', 'JI', 'joininfo.invalid', true, 41.83, -87.62, 'America/Chicago');
insert into auth.users (id, email) values
    ('23000000-0000-4000-8000-000000000011', 'host@joininfo.invalid'),
    ('23000000-0000-4000-8000-000000000012', 'pia@joininfo.invalid'),
    ('23000000-0000-4000-8000-000000000013', 'olga@joininfo.invalid');
insert into public.profiles (id, university_id, first_name, last_name, grad_year, guidelines_accepted_at)
select id, '23000000-0000-4000-8000-000000000001', first, 'Test', 2027, now() from (values
    ('23000000-0000-4000-8000-000000000011'::uuid, 'Hana'),
    ('23000000-0000-4000-8000-000000000012'::uuid, 'Pia'),
    ('23000000-0000-4000-8000-000000000013'::uuid, 'Olga')
) f(id, first);

set local role authenticated;
select pg_temp.act_as('23000000-0000-4000-8000-000000000011');
create temp table plans on commit drop as
select id from public.create_game('valorant', 'Need a 5th', now() + interval '1 day', 60, 5,
    null, 'x', 'x', 0, 0, null, true, null, null, null, null, true);
grant select on plans to authenticated;

select is(public.set_join_info((select id from plans), '  Party code 7XK2, Discord hana#1  '), 'Party code 7XK2, Discord hana#1',
    'the host sets it');
select is(public.join_info((select id from plans)), 'Party code 7XK2, Discord hana#1', 'and reads it');
select throws_ok($$ select public.set_join_info((select id from plans), 'join at https://example.com') $$,
    'P0001', 'invalid_text', 'with the same text rules as notes');
select throws_ok($$ select public.set_join_info((select id from plans), repeat('a', 201)) $$,
    'P0001', 'invalid_text', 'up to 200 characters');
select throws_ok($$ select * from private.game_join_info $$, '42501', null, 'nobody reads the table');

-- Pia sees nothing until she joins, and nothing after she leaves. Olga never joins.
select pg_temp.act_as('23000000-0000-4000-8000-000000000012');
select is(public.join_info((select id from plans)), null, 'someone not going reads nothing');
select throws_ok($$ select public.set_join_info((select id from plans), 'mine now') $$,
    'P0001', 'not_allowed', 'and only the host sets it');
select lives_ok($$ select public.join_game((select id from plans)) $$, 'Pia joins');
select is(public.join_info((select id from plans)), 'Party code 7XK2, Discord hana#1', 'and reads it');
select pg_temp.act_as('23000000-0000-4000-8000-000000000013');
select is(public.join_info((select id from plans)), null, 'Olga, not going, still reads nothing');

-- An edit tells Pia that the plan changed, and the push doesn't carry the code.
select pg_temp.act_as('23000000-0000-4000-8000-000000000011');
select lives_ok($$ select public.set_join_info((select id from plans), 'New code 9QQ1') $$, 'the host changes it');
reset role;
select is((select count(*)::int from private.notification_outbox
    where event_id = (select id from plans) and kind = 'game_changed'
      and user_id = '23000000-0000-4000-8000-000000000012' and dropped is null), 1, 'Pia hears it changed');
select ok(not exists (select 1 from private.notification_outbox
    where event_id = (select id from plans) and payload::text like '%9QQ1%'), 'without the code');

set local role authenticated;
select pg_temp.act_as('23000000-0000-4000-8000-000000000012');
select lives_ok($$ select public.leave_game((select id from plans)) $$, 'Pia leaves');
select is(public.join_info((select id from plans)), null, 'after leaving she reads nothing');

select * from finish();
rollback;
