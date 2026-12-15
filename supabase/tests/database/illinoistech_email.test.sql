-- illinoistech.edu belongs to the Illinois Tech campus (20261215000000): its addresses sign up, land on
-- the same campus as hawk.illinoistech.edu, and never open a campus of their own.
begin;
create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;
select plan(12);

create function pg_temp.hook(p_email text, p_provider text default 'email') returns jsonb language sql as $$
    select public.before_user_created(jsonb_build_object('user', jsonb_build_object(
        'email', p_email, 'app_metadata', jsonb_build_object('provider', p_provider))))
$$;
create temp table before_campuses on commit drop as select count(*) as n from public.universities;
select vault.create_secret('test-waitlist-secret-0123456789abcdef', 'waitlist_sync_secret');

select is(pg_temp.hook('Cam@IllinoisTech.edu'), '{}'::jsonb, 'an illinoistech.edu address signs up');
select is(pg_temp.hook('ivan@hawk.illinoistech.edu'), '{}'::jsonb, 'and hawk.illinoistech.edu still does');
select ok(pg_temp.hook('cam@mail.illinoistech.edu') ? 'error', 'other subdomains are refused, not opened as a new school');
select ok(pg_temp.hook('cam@notillinoistech.edu.example.com') ? 'error', 'and so is a look-alike');
select isnt(public.waitlist_join('test-waitlist-secret-0123456789abcdef', 'list@illinoistech.edu', now(), 'website') ->> 'status',
    'not_school', 'the website form counts it as a school email');

-- Through the code and the profile.
select private.set_signup_auto_approve(true);
insert into auth.users (id, email, raw_app_meta_data, confirmation_sent_at)
values ('4c000000-0000-4000-8000-000000000001', 'cam@illinoistech.edu', '{"provider": "email", "providers": ["email"]}', now());
update auth.users set email_confirmed_at = now() where id = '4c000000-0000-4000-8000-000000000001';
select is((select count(*) from public.universities), (select n from before_campuses), 'no second campus is made');
select set_config('request.jwt.claim.sub', '4c000000-0000-4000-8000-000000000001', true);
set local role authenticated;
select lives_ok($$ select public.complete_profile('Cam', 'Hawk', extract(year from now())::integer + 1, '{basketball}', 'en') $$,
    'the profile saves');
select is((select university_short_name from public.my_profile), 'Illinois Tech', 'on the Illinois Tech campus');
select throws_ok($$ select * from private.campus_email_domains $$, '42501', null, 'members can''t read the domain list');
reset role;
select is((select university_id from public.profiles where id = '4c000000-0000-4000-8000-000000000001'),
    (select id from public.universities where email_domain = 'hawk.illinoistech.edu'), 'the same one as hawk.illinoistech.edu');

-- Closing the campus closes both domains.
update public.universities set signup_enabled = false where email_domain = 'hawk.illinoistech.edu';
select ok(pg_temp.hook('zoe@illinoistech.edu') ? 'error', 'a closed campus refuses its extra domain');
select ok(pg_temp.hook('zoe@hawk.illinoistech.edu') ? 'error', 'and its own');

select * from finish();
rollback;
