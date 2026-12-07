-- Blocked sign-up demand (20261208000000): a refused sign-up records its domain and a keyed hash of the
-- address, never the address; the hook's answer is unchanged; the first attempt from a new school's
-- domain alerts the account channel; the weekly digest; and nobody outside the team can read any of it.
begin;
create extension if not exists pgtap with schema extensions;
select plan(38);

create function pg_temp.hook(p_email text, p_provider text default 'email') returns jsonb language sql as $$
    select public.before_user_created(jsonb_build_object('user', jsonb_build_object(
        'email', p_email, 'app_metadata', jsonb_build_object('provider', p_provider))))
$$;
create function pg_temp.alerts() returns bigint language sql as $$
    select count(*) from net.http_request_queue where url = 'https://discord.example/api/webhooks/blocked'
$$;
create function pg_temp.last_alert() returns text language sql as $$
    select convert_from(body, 'utf8')::jsonb ->> 'content' from net.http_request_queue
    where url = 'https://discord.example/api/webhooks/blocked' order by id desc limit 1
$$;
create function pg_temp.row_for(p_domain text) returns private.blocked_signups language sql as $$
    select * from private.blocked_signups where domain = p_domain order by first_seen limit 1
$$;

select vault.create_secret('https://discord.example/api/webhooks/blocked', 'signup_alert_webhook_url');
select is((select count(*) from vault.secrets where name = 'blocked_signup_hash_key'), 1::bigint,
    'the migration made the hash key in Vault');

-- Ana at UIC: refused exactly as before, and counted.
select is(pg_temp.hook('ana@uic.edu'), '{"error":{"http_code":403,"message":"email_not_allowed"}}'::jsonb,
    'the app gets the same refusal as before');
select is((select count(*) from private.blocked_signups where domain = 'uic.edu'), 1::bigint, 'one person is recorded');
select is((pg_temp.row_for('uic.edu')).reason, 'unknown_school', 'as a school masUNO doesn''t serve');
select is((pg_temp.row_for('uic.edu')).provider, 'email', 'with the sign-in method');
select ok((pg_temp.row_for('uic.edu')).email_hash ~ '^[0-9a-f]{64}$', 'the address is kept only as a hash');
select is((select count(*) from private.blocked_signups where email_hash like '%ana%' or domain like '%@%'), 0::bigint,
    'and no column holds it');
select is(pg_temp.alerts(), 1::bigint, 'the first attempt from a new school alerts the team');
select ok(pg_temp.last_alert() like 'First sign-up attempt from uic.edu (not a masUNO school).%',
    'naming the domain, not the person');

-- She tries again, and Ben from UIC tries too.
select pg_temp.hook(' ANA@uic.edu ');
select is((pg_temp.row_for('uic.edu')).attempts, 2, 'a retry bumps attempts');
select is((select count(*) from private.blocked_signups where domain = 'uic.edu'), 1::bigint, 'without adding a person');
select pg_temp.hook('ben@uic.edu');
select is((select count(*) from private.blocked_signups where domain = 'uic.edu'), 2::bigint, 'Ben is a second person');
select is(pg_temp.alerts(), 1::bigint, 'and a known domain alerts no one');

-- Allowed sign-ups record nothing.
select is(pg_temp.hook('a0123@tec.mx', 'azure'), '{}'::jsonb, 'a Tec student still signs up');
select is(pg_temp.hook('ana@hawk.illinoistech.edu'), '{}'::jsonb, 'so does an Illinois Tech student');
select is(pg_temp.hook('official.masuno.app+review1@gmail.com'), '{}'::jsonb, 'and an allowlisted account');
select is((select count(*) from private.blocked_signups), 2::bigint, 'none of them is recorded');

-- Near misses and closed campuses.
select pg_temp.hook('cam@illinoistech.edu');
select is((pg_temp.row_for('illinoistech.edu')).reason, 'near_miss', 'the parent of an open campus''s domain is a near miss');
select ok(pg_temp.last_alert() like '%(close to an open campus''s domain)%', 'and the alert says so');
select pg_temp.hook('a0123@mail.tec.mx', 'azure');
select is((pg_temp.row_for('mail.tec.mx')).reason, 'near_miss', 'so is a subdomain of one');
select is((pg_temp.row_for('mail.tec.mx')).provider, 'azure', 'through SSO too');
select pg_temp.hook('x@demo.masuno.invalid');
select is((pg_temp.row_for('demo.masuno.invalid')).reason, 'closed_campus', 'the demo campus is closed');

-- Personal email is counted as one line and alerts no one.
select set_config('test.alerts_before', pg_temp.alerts()::text, true);
select pg_temp.hook('someone@gmail.com');
select is((pg_temp.row_for('gmail.com')).reason, 'unknown_school', 'a personal address is recorded');
select is(pg_temp.alerts(), current_setting('test.alerts_before')::bigint, 'without an alert');
select is((select people from private.blocked_signup_demand where domain = 'personal email'), 1::bigint,
    'and shows as "personal email"');
select is((select count(*) from private.blocked_signup_demand where domain = 'gmail.com'), 0::bigint,
    'never by provider');
select is((select people from private.blocked_signup_demand where domain = 'uic.edu'), 2::bigint,
    'the summary counts people per school');

-- No more than 5 new-domain alerts an hour: four so far, one more gets through, the next waits for the digest.
select pg_temp.hook('a@uiuc.edu');
select ok(pg_temp.last_alert() like 'First sign-up attempt from uiuc.edu%', 'the fifth new domain this hour alerts');
select set_config('test.alerts_before', pg_temp.alerts()::text, true);
select pg_temp.hook('a@nyu.edu');
select is(pg_temp.alerts(), current_setting('test.alerts_before')::bigint, 'the sixth is held back');
select is((select count(*) from private.blocked_signups where domain = 'nyu.edu'), 1::bigint, 'but still counted');

-- Logging can't change the answer: without the key, nothing is recorded and the refusal is the same.
delete from vault.secrets where name = 'blocked_signup_hash_key';
select is(pg_temp.hook('zoe@uic.edu'), '{"error":{"http_code":403,"message":"email_not_allowed"}}'::jsonb,
    'without the hash key the hook still refuses');
select is((select count(*) from private.blocked_signups where domain = 'uic.edu'), 2::bigint, 'and records nothing');

-- The weekly digest.
select set_config('test.alerts_before', pg_temp.alerts()::text, true);
select ok(private.post_blocked_signup_digest() like 'Blocked sign-ups this week: 8 people from 7 domains.%• uic.edu: 2 people this week (2 all-time) · new%',
    'the digest lists schools by people this week');
select is(pg_temp.alerts(), current_setting('test.alerts_before')::bigint + 1, 'and posts once');
update private.blocked_signups set first_seen = now() - interval '400 days', last_seen = now() - interval '400 days'
where domain = 'nyu.edu';
update private.blocked_signups set first_seen = now() - interval '8 days', last_seen = now() - interval '8 days'
where domain <> 'nyu.edu';
select is(private.post_blocked_signup_digest(), null::text, 'a quiet week posts nothing');
select is((select count(*) from private.blocked_signups where domain = 'nyu.edu'), 0::bigint,
    'and people not seen in a year are forgotten');

-- Only the team, in the SQL editor, sees any of it.
set local role authenticated;
select throws_ok($$ select * from private.blocked_signups $$, '42501', null, 'members can''t read the table');
select throws_ok($$ select private.post_blocked_signup_digest() $$, '42501', null, 'or post the digest');
reset role;

select * from finish();
rollback;
