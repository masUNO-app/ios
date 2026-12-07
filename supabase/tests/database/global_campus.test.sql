-- One global map (20261208000100): every campus but the demo shares the `global` region; a school
-- address whose school has no campus signs up, and its campus is made once the code is entered; the
-- team names it with update_campus; guests see the merged map; the Chicagoland schools; and the demo
-- campus (App Review) is left exactly as it was.
begin;
create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;
select plan(43);

create function pg_temp.act_as(p_user uuid) returns void language sql as $$
    select set_config('request.jwt.claim.sub', coalesce(p_user::text, ''), true)
$$;
create function pg_temp.hook(p_email text, p_provider text default 'email') returns jsonb language sql as $$
    select public.before_user_created(jsonb_build_object('user', jsonb_build_object(
        'email', p_email, 'app_metadata', jsonb_build_object('provider', p_provider))))
$$;
-- What Supabase Auth writes for a password sign-up, then when its code is entered.
create function pg_temp.sign_up(p_id uuid, p_email text) returns void language sql as $$
    insert into auth.users (id, email, raw_app_meta_data, confirmation_sent_at)
    values (p_id, p_email, '{"provider": "email", "providers": ["email"]}', now())
$$;
create function pg_temp.enter_code(p_id uuid) returns void language sql as $$
    update auth.users set email_confirmed_at = now() where id = p_id
$$;
create function pg_temp.campus(p_domain text) returns public.universities language sql as $$
    select * from public.universities where email_domain = p_domain
$$;
create function pg_temp.new_campus_alerts(p_domain text) returns bigint language sql as $$
    select count(*) from net.http_request_queue
    where url = 'https://discord.example/api/webhooks/campus'
      and convert_from(body, 'utf8')::jsonb ->> 'content' like 'New campus ' || p_domain || ' %'
$$;

select vault.create_secret('https://discord.example/api/webhooks/campus', 'signup_alert_webhook_url');
select vault.create_secret('test-waitlist-secret-0123456789abcdef', 'waitlist_sync_secret');
select vault.create_secret('https://script.google.com/macros/s/test/exec', 'waitlist_sync_url');

create temp table ids (name text primary key, id uuid) on commit drop;
grant select on ids to authenticated, anon;
insert into ids select 'tec', id from public.universities where email_domain = 'tec.mx';
insert into ids select 'iit', id from public.universities where email_domain = 'hawk.illinoistech.edu';
insert into ids select 'demo', id from public.universities where is_demo;

-- 1. One region, the demo apart ------------------------------------------------------------------

select is((select count(*) from public.universities where not is_demo and region <> 'global'), 0::bigint,
    'every campus but the demo is in global');
select is((select region || ' / ' || signup_enabled || ' / ' || email_domain || ' / ' || name from public.universities where is_demo),
    'demo / false / demo.masuno.invalid / masUNO Demo', 'the demo campus is untouched: own region, closed, same row');
select is((select count(*) from public.universities where is_demo), 1::bigint, 'and still the only demo campus');
select is((select count(*) from public.universities
           where email_domain in ('uic.edu', 'depaul.edu', 'luc.edu', 'uchicago.edu', 'u.northwestern.edu')
             and region = 'global' and not auto_created and city = 'chicagoland' and signup_enabled), 5::bigint,
    'the five Chicagoland schools are open, named and placed');

-- A Tec student, an Illinois Tech host, and a demo (App Review) account.
insert into auth.users (id, email) values
    ('33000000-0000-4000-8000-000000000001', 'tina@tec.mx'),
    ('33000000-0000-4000-8000-000000000002', 'ivan@hawk.illinoistech.edu'),
    ('33000000-0000-4000-8000-000000000003', 'dana@demo.masuno.invalid');
insert into public.profiles (id, university_id, first_name, last_name, grad_year, interests, guidelines_accepted_at, chat_rules_accepted_at)
values ('33000000-0000-4000-8000-000000000001', (select id from ids where name = 'tec'), 'Tina', 'Tec', 2027, '{basketball}', now(), now()),
       ('33000000-0000-4000-8000-000000000002', (select id from ids where name = 'iit'), 'Ivan', 'Hawk', 2027, '{basketball}', now(), now()),
       ('33000000-0000-4000-8000-000000000003', (select id from ids where name = 'demo'), 'Dana', 'Demo', 2027, '{basketball}', now(), now());

create temp table plans (name text, id uuid) on commit drop;
grant select, insert on plans to authenticated, anon;
set local role authenticated;
select pg_temp.act_as('33000000-0000-4000-8000-000000000002');
insert into plans select 'iit', id from public.create_game('basketball', 'Pickup at Keating', now() + interval '1 day', 60, 10,
    null, 'Keating', 'IIT', 41.83, -87.62, null, true);
select pg_temp.act_as('33000000-0000-4000-8000-000000000003');
insert into plans select 'demo', id from public.create_game('basketball', 'Demo pickup', now() + interval '1 day', 60, 10,
    null, 'Demo courts', 'Demo', 25.66, -100.30, null, true);

select pg_temp.act_as('33000000-0000-4000-8000-000000000001');
select is((select count(*) from public.game_cards where id = (select id from plans where name = 'iit')), 1::bigint,
    'a Tec student sees an Illinois Tech plan');
select is((select going_count from public.join_game((select id from plans where name = 'iit'))), 2, 'and joins it');
select is((select university_region from public.my_profile), 'global', 'and listens on the global topic');
select is((select count(*) from public.game_cards where id = (select id from plans where name = 'demo')), 0::bigint,
    'nobody outside the demo sees a demo plan');
select pg_temp.act_as('33000000-0000-4000-8000-000000000003');
select is((select count(*) from public.game_cards where id = (select id from plans where name = 'iit')), 0::bigint,
    'and a demo account sees no real plan');
select is((select university_region from public.my_profile), 'demo', 'the demo keeps its own topic');
reset role;

-- 2. Who may sign up ---------------------------------------------------------------------------

select is(pg_temp.hook('max@ucla.edu'), '{}'::jsonb, 'a .edu address with no campus yet signs up');
select is(pg_temp.hook('ana@udem.edu.mx'), '{}'::jsonb, 'so does an .edu.mx one');
select is(pg_temp.hook('uma@uic.edu'), '{}'::jsonb, 'and a Chicagoland school');
select ok(pg_temp.hook('max@ucla.edu', 'azure') ? 'error', 'only with a password, not another school''s SSO');
select ok(pg_temp.hook('someone@gmail.com') ? 'error', 'personal email is still refused');
select ok(pg_temp.hook('liz@ucl.ac.uk') ? 'error', 'so are schools outside the US and Mexico');
select ok(pg_temp.hook('cam@illinoistech.edu') ? 'error', 'and a domain next to an open campus''s (Illinois Tech staff)');
select ok(pg_temp.hook('nick@northwestern.edu') ? 'error', 'or next to a Chicagoland school''s');
select ok(pg_temp.hook('x@demo.masuno.invalid') ? 'error', 'nobody signs up on the demo campus');
insert into public.universities (name, short_name, email_domain, signup_enabled, center_lat, center_lng)
values ('Closed College', 'Closed', 'closed.edu', false, 40, -88);
select ok(pg_temp.hook('cleo@closed.edu') ? 'error', 'a school that''s closed stays closed');
update public.app_config set value = 'false' where key = 'auto_open_school_domains';
select ok(pg_temp.hook('max@ucla.edu') ? 'error', 'with auto-open off, a new school is refused');
select ok(pg_temp.hook('uma@uic.edu') = '{}'::jsonb, 'but existing campuses aren''t');
update public.app_config set value = 'true' where key = 'auto_open_school_domains';

-- The website's waitlist follows the same rule.
select isnt(public.waitlist_join('test-waitlist-secret-0123456789abcdef', 'pat@bu.edu', now(), 'website') ->> 'status',
    'not_school', 'the website takes a new school''s student into the line');
select is(public.waitlist_join('test-waitlist-secret-0123456789abcdef', 'liz@ucl.ac.uk', now(), 'website') ->> 'status',
    'not_school', 'but not a school outside the US and Mexico');

-- 3. The campus is made when the code is entered -------------------------------------------------

select pg_temp.sign_up('33000000-0000-4000-8000-000000000011', 'max@ucla.edu');
select is((select count(*) from public.universities where email_domain = 'ucla.edu'), 0::bigint,
    'no campus before the code: an unproven address makes nothing');
select pg_temp.enter_code('33000000-0000-4000-8000-000000000011');
select is((select name || ' / ' || short_name || ' / ' || region || ' / ' || country || ' / ' || city || ' / ' || timezone
           from pg_temp.campus('ucla.edu')),
    'ucla.edu / UCLA / global / us / chicagoland / America/Chicago', 'the code makes the campus, with placeholders');
select ok((pg_temp.campus('ucla.edu')).auto_created and (pg_temp.campus('ucla.edu')).signup_enabled
          and not (pg_temp.campus('ucla.edu')).is_demo, 'open, and marked as needing a name');
select is(pg_temp.new_campus_alerts('ucla.edu'), 1::bigint, 'and the team is told to name it');
select pg_temp.sign_up('33000000-0000-4000-8000-000000000012', 'mia@ucla.edu');
select pg_temp.enter_code('33000000-0000-4000-8000-000000000012');
select is((select count(*) from public.universities where email_domain = 'ucla.edu'), 1::bigint, 'a second student adds no campus');
select is(pg_temp.new_campus_alerts('ucla.edu'), 1::bigint, 'and no second alert');

select pg_temp.sign_up('33000000-0000-4000-8000-000000000013', 'ana@udem.edu.mx');
select pg_temp.enter_code('33000000-0000-4000-8000-000000000013');
select is((select short_name || ' / ' || country || ' / ' || city || ' / ' || timezone from pg_temp.campus('udem.edu.mx')),
    'UDEM / mx / monterrey / America/Monterrey', 'an .edu.mx school opens in Mexico');
select pg_temp.sign_up('33000000-0000-4000-8000-000000000014', 'sam@cs.stanford.edu');
select pg_temp.enter_code('33000000-0000-4000-8000-000000000014');
select is((pg_temp.campus('cs.stanford.edu')).short_name, 'Stanford', 'a long name is capitalized, not shouted');

-- Approved, Max makes his profile at UCLA and lands on the global map.
select private.approve_signup('max@ucla.edu');
set local role authenticated;
select pg_temp.act_as('33000000-0000-4000-8000-000000000011');
select lives_ok($$ select public.complete_profile('Max', 'Lee', 2028, array['basketball'], 'en') $$, 'the profile saves');
select is((select university_short_name || ' / ' || university_region from public.my_profile), 'UCLA / global', 'at UCLA, on the global map');
select is((select count(*) from public.game_cards where id = (select id from plans where name = 'iit')), 1::bigint,
    'and sees the Illinois Tech plan');
reset role;

-- 4. The team names it -------------------------------------------------------------------------

select is(private.update_campus('ucla.edu', 'University of California, Los Angeles', 'UCLA', 34.0689, -118.4452, 'America/Los_Angeles'),
    'ucla.edu is now University of California, Los Angeles (UCLA) at 34.0689, -118.4452, America/Los_Angeles', 'update_campus names and places it');
select ok(not (pg_temp.campus('ucla.edu')).auto_created, 'and it no longer needs a name');
select throws_ok($$ select private.update_campus('ucla.edu', p_timezone => 'Mars/Olympus') $$, 'unknown time zone Mars/Olympus',
    'a time zone is checked');
select throws_ok($$ select private.update_campus('demo.masuno.invalid', 'Renamed') $$, 'the demo campus is not changed here',
    'the demo campus can''t be changed with it');
set local role authenticated;
select throws_ok($$ select private.update_campus('ucla.edu', 'Hacked') $$, '42501', null, 'members can''t call it');
reset role;

-- 5. Guests see the merged map; never the demo ----------------------------------------------------

set local role anon;
select ok(exists (select 1 from public.guest_games((select id from ids where name = 'tec')) where id = (select id from plans where name = 'iit')),
    'a guest browsing Tec sees the Illinois Tech plan');
select ok(not exists (select 1 from public.guest_games((select id from ids where name = 'tec')) where id = (select id from plans where name = 'demo')),
    'but never a demo plan');
select is_empty($$ select 1 from public.guest_games((select id from ids where name = 'demo')) $$, 'and the demo campus shows guests nothing');
reset role;

select * from finish();
rollback;
