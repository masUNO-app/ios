-- Demo campus online plans (20261207000000): the demo refresh keeps 3 upcoming online plans next to
-- its 6 in-person ones, stored like `create_game`'s; running it again adds nothing; a demo account
-- sees them (filed under its own city, Monterrey), and a real student doesn't.
begin;
create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;
select plan(9);

create function pg_temp.act_as(p_user uuid) returns void language sql as $$
    select set_config('request.jwt.claim.sub', coalesce(p_user::text, ''), true)
$$;

insert into public.universities (id, name, short_name, email_domain, signup_enabled, center_lat, center_lng, timezone,
                                 region, country, city)
values ('25000000-0000-4000-8000-000000000001', 'North Test University', 'North', 'north.invalid', true, 41.83, -87.62,
        'America/Chicago', 'lakeside', 'us', 'chicagoland');
insert into auth.users (id, email) values
    ('25000000-0000-4000-8000-000000000011', 'nora@north.invalid'),
    ('25000000-0000-4000-8000-000000000016', 'demi@demo.invalid');
insert into public.profiles (id, university_id, first_name, last_name, grad_year, interests, guidelines_accepted_at)
values ('25000000-0000-4000-8000-000000000011', '25000000-0000-4000-8000-000000000001', 'Nora', 'North', 2027, '{valorant}', now()),
       ('25000000-0000-4000-8000-000000000016', (select id from public.universities where is_demo order by created_at limit 1),
        'Demi', 'Demo', 2027, '{valorant}', now());

-- Upcoming, joinable demo-host plans on the demo campus, by kind.
create function pg_temp.demo_upcoming(p_virtual boolean) returns integer language sql as $$
    select count(*)::int from public.games g
    where g.university_id = (select id from public.universities where is_demo order by created_at limit 1)
      and g.host_id in (select user_id from private.demo_hosts) and g.is_virtual = p_virtual
      and g.cancelled_at is null and g.starts_at > now() + interval '1 hour' and g.going_count < g.capacity
$$;

select private.refresh_demo_campus();
select ok(pg_temp.demo_upcoming(false) >= 6, 'the demo campus has at least 6 upcoming in-person plans');
select is(pg_temp.demo_upcoming(true), 3, 'and 3 upcoming online plans');
select is(private.refresh_demo_campus(), 0, 'running it again adds nothing');
select is(pg_temp.demo_upcoming(true), 3, 'still 3 online plans');

create temp table demo_online on commit drop as
select g.* from public.games g
where g.university_id = (select id from public.universities where is_demo order by created_at limit 1)
  and g.host_id in (select user_id from private.demo_hosts) and g.is_virtual and g.starts_at > now();
grant select on demo_online to authenticated;

select is((select count(*)::int from demo_online
           where place_name = 'Virtual' and place_address = 'Online' and meet_point is null and going_count = 2),
    3, 'each is stored as create_game stores an online plan, with 2 going');
select ok((select bool_and(private.supports_virtual(activity_slug)) from demo_online),
    'each is a kind that can be played online');

-- A demo account sees them in Monterrey; a real student in another region doesn't.
set local role authenticated;
select pg_temp.act_as('25000000-0000-4000-8000-000000000016');
select is((select count(*)::int from public.game_cards where id in (select id from demo_online)), 3,
    'a demo account sees the 3 online plans');
-- The demo campus row is hidden ("public school lookup"), so the cards carry no host city and the
-- app files them under the viewer's own city (`OnlineLobbies.city(of:)`): Monterrey.
select is((select university_country || '/' || university_city from public.my_profile), 'mx/monterrey',
    'the demo account''s own city is Monterrey, Mexico, where the app files them');

select pg_temp.act_as('25000000-0000-4000-8000-000000000011');
select is((select count(*)::int from public.game_cards where id in (select id from demo_online)), 0,
    'a real student doesn''t see them');

reset role;
select * from finish();
rollback;
