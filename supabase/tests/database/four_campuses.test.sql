-- UIUC, NIU, College of DuPage and Boston University (20261221000000): open, named and placed, with
-- their other domains on the same campus, and Princeton's campus in New York on the Online view.
begin;
create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;
select plan(13);

create function pg_temp.hook(p_email text) returns jsonb language sql as $$
    select public.before_user_created(jsonb_build_object('user', jsonb_build_object(
        'email', p_email, 'app_metadata', jsonb_build_object('provider', 'email'))))
$$;
create function pg_temp.campus(p_domain text) returns uuid language sql as $$
    select id from public.universities where email_domain = p_domain
$$;

select is((select count(*) from public.universities
           where email_domain in ('illinois.edu', 'students.niu.edu', 'dupage.edu', 'bu.edu')
             and region = 'global' and country = 'us' and signup_enabled and not auto_created and not is_demo), 4::bigint,
    'the four campuses are open and named');
select is((select string_agg(short_name || ' ' || city || ' ' || timezone, ', ' order by short_name) from public.universities
           where email_domain in ('illinois.edu', 'students.niu.edu', 'dupage.edu', 'bu.edu')),
    'BU boston America/New_York, COD chicagoland America/Chicago, NIU chicagoland America/Chicago, UIUC champaign America/Chicago',
    'each in its city and time zone');
select is((select count(*)::int from public.online_map_places where id in ('champaign', 'boston', 'new-york') and kind = 'city' and parent_id = 'us'), 3,
    'Champaign, Boston and New York are on the drawing');

-- Signing up.
select is(pg_temp.hook('ana@illinois.edu'), '{}'::jsonb, 'an illinois.edu address signs up');
select is(pg_temp.hook('Z1234567@students.niu.edu'), '{}'::jsonb, 'an NIU student address signs up');
select is(pg_temp.hook('ann.lee@dupage.edu'), '{}'::jsonb, 'a COD student address signs up');
select is(pg_temp.hook('pat@bu.edu'), '{}'::jsonb, 'a BU address signs up');
select is(pg_temp.hook('prof@niu.edu'), '{}'::jsonb, 'and so does NIU staff');

-- The other domains land on the same campus and open nothing of their own.
select is(private.campus_for_domain('niu.edu'), pg_temp.campus('students.niu.edu'), 'niu.edu is NIU');
select is(private.campus_for_domain('cod.edu'), pg_temp.campus('dupage.edu'), 'cod.edu is COD');
select is(private.campus_for_domain('uiuc.edu'), pg_temp.campus('illinois.edu'), 'uiuc.edu is UIUC');
select ok(pg_temp.hook('cam@mail.niu.edu') ? 'error', 'another NIU subdomain is refused, not opened as a new school');

-- Princeton.
select is((select count(*) from public.universities where city = 'princeton'), 0::bigint,
    'no campus is left in a Princeton city');

select * from finish();
rollback;
