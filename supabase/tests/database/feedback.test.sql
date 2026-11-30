-- In-app feedback (20261130000100): signed-in people can send it, nobody can read it back, bad input
-- and floods are refused, and it outlives the author's account.
begin;
create extension if not exists pgtap with schema extensions;
select plan(10);

create function pg_temp.act_as(p_user uuid) returns void language sql as $$
    select set_config('request.jwt.claim.sub', coalesce(p_user::text, ''), true)
$$;

insert into auth.users (id, email) values ('a0000000-0000-4000-8000-00000000000a', 'alice@tec.mx');

set local role authenticated;
select pg_temp.act_as('a0000000-0000-4000-8000-00000000000a');
select public.complete_profile('Alice', 'Zamora', 2027, array['soccer'], 'en');

select lives_ok($$ select public.send_feedback('idea', '  Let me filter plans by time  ', '1.0 (42)', 'iPhone17,1 iOS 27.2') $$,
    'a signed-in person can send feedback');
select throws_ok($$ select public.feedback.id from public.feedback $$, '42501', null,
    'and can''t read any back');
select throws_ok($$ select public.send_feedback('rant', 'Hi') $$, 'P0001', 'invalid_input', 'the kind is one of three');
select throws_ok($$ select public.send_feedback('bug', '   ') $$, 'P0001', 'invalid_input', 'an empty message is refused');
select throws_ok($$ select public.send_feedback('bug', repeat('a', 1001)) $$, 'P0001', 'invalid_input',
    'so is one over 1000 characters');

select public.send_feedback('bug', 'Map is blank');
select public.send_feedback('bug', 'Map is still blank');
select public.send_feedback('other', 'Love it');
select public.send_feedback('idea', 'Dark map');
select throws_ok($$ select public.send_feedback('bug', 'One more') $$, 'P0001', 'rate_limited', 'five an hour, then a wait');

reset role;
select is((select message from public.feedback where kind = 'idea' order by created_at limit 1),
    'Let me filter plans by time', 'the message is trimmed');
select is((select app_version || ' / ' || device from public.feedback where message = 'Let me filter plans by time'),
    '1.0 (42) / iPhone17,1 iOS 27.2', 'with the build and device');

set local role anon;
select pg_temp.act_as(null);
select throws_ok($$ select public.send_feedback('idea', 'Hi') $$, '42501', null, 'signed out can''t send any');

reset role;
delete from auth.users where id = 'a0000000-0000-4000-8000-00000000000a';
select is((select count(*)::int from public.feedback where author_id is null), 5, 'feedback stays when the account goes');

select * from finish();
rollback;
