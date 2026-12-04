-- Map layers (20261205000000): region bubbles count plans you can still join, in every region;
-- the heat layer is my region's plans posted this week, in coarse cells, without online or
-- cancelled ones; both go quiet with the switch off; guests can't call them.
begin;
create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;
select plan(15);

create function pg_temp.act_as(p_user uuid) returns void language sql as $$
    select set_config('request.jwt.claim.sub', coalesce(p_user::text, ''), true)
$$;

insert into public.universities (id, name, short_name, email_domain, signup_enabled, center_lat, center_lng, timezone, region)
values ('24000000-0000-4000-8000-000000000001', 'North Test University', 'North', 'north.invalid', true, 41.83, -87.62, 'America/Chicago', 'lakeside'),
       ('24000000-0000-4000-8000-000000000002', 'South Test University', 'South', 'south.invalid', true, 41.87, -87.66, 'America/Chicago', 'lakeside'),
       ('24000000-0000-4000-8000-000000000003', 'Far Test University', 'Far', 'far.invalid', true, 25.65, -100.29, 'America/Monterrey', 'faraway'),
       ('24000000-0000-4000-8000-000000000004', 'Closed Test University', 'Closed', 'closed.invalid', false, 19.43, -99.13, 'America/Mexico_City', 'shut');
insert into auth.users (id, email) values
    ('24000000-0000-4000-8000-000000000011', 'nora@north.invalid'),
    ('24000000-0000-4000-8000-000000000012', 'sam@south.invalid'),
    ('24000000-0000-4000-8000-000000000013', 'saul@south.invalid'),
    ('24000000-0000-4000-8000-000000000014', 'fede@far.invalid'),
    ('24000000-0000-4000-8000-000000000015', 'cleo@closed.invalid');
insert into public.profiles (id, university_id, first_name, last_name, grad_year, guidelines_accepted_at)
values ('24000000-0000-4000-8000-000000000011', '24000000-0000-4000-8000-000000000001', 'Nora', 'North', 2027, now()),
       ('24000000-0000-4000-8000-000000000012', '24000000-0000-4000-8000-000000000002', 'Sam', 'South', 2027, now()),
       ('24000000-0000-4000-8000-000000000013', '24000000-0000-4000-8000-000000000002', 'Saul', 'South', 2028, now()),
       ('24000000-0000-4000-8000-000000000014', '24000000-0000-4000-8000-000000000003', 'Fede', 'Far', 2026, now()),
       ('24000000-0000-4000-8000-000000000015', '24000000-0000-4000-8000-000000000004', 'Cleo', 'Closed', 2026, now());
update public.app_config set value = 'true' where key = 'map_layers_enabled';

set local role authenticated;
create temp table plans (name text, id uuid) on commit drop;
grant select, insert on plans to authenticated;

-- Nora: two plans in one cell and one online. Saul: one across town. Sam: one with two spots.
select pg_temp.act_as('24000000-0000-4000-8000-000000000011');
insert into plans select 'a', id from public.create_game('basketball', 'Pickup', now() + interval '1 day', 60, 10,
    null, 'North courts', 'North campus', 41.8312, -87.6271, null, true);
insert into plans select 'b', id from public.create_game('soccer', 'Futbol', now() + interval '1 day', 60, 10,
    null, 'North field', 'North campus', 41.8314, -87.6273, null, true);
insert into plans select 'online', id from public.create_game('valorant', 'Need a 5th', now() + interval '1 day', 60, 5,
    null, 'x', 'x', 0, 0, null, true, null, null, null, null, true);
select pg_temp.act_as('24000000-0000-4000-8000-000000000013');
insert into plans select 'c', id from public.create_game('basketball', 'Pickup', now() + interval '1 day', 60, 10,
    null, 'Park', 'Across town', 41.8600, -87.6500, null, true);
select pg_temp.act_as('24000000-0000-4000-8000-000000000012');
insert into plans select 'd', id from public.create_game('tennis', 'Singles', now() + interval '1 day', 60, 2,
    null, 'South courts', 'South campus', 41.8700, -87.6600, null, true);
select pg_temp.act_as('24000000-0000-4000-8000-000000000014');
insert into plans select 'far', id from public.create_game('basketball', 'Pickup', now() + interval '1 day', 60, 10,
    null, 'Far courts', 'Far campus', 25.6500, -100.2900, null, true);
select pg_temp.act_as('24000000-0000-4000-8000-000000000015');
insert into plans select 'closed', id from public.create_game('basketball', 'Pickup', now() + interval '1 day', 60, 10,
    null, 'Closed courts', 'Closed campus', 19.4300, -99.1300, null, true);

select pg_temp.act_as('24000000-0000-4000-8000-000000000011');
select is((select open_count from public.region_counts() where region = 'lakeside'), 5, 'a region counts its open plans');
select is((select round(center_lat::numeric, 2) from public.region_counts() where region = 'lakeside'), 41.85::numeric,
    'at the middle of its campuses');
select is((select open_count from public.region_counts() where region = 'faraway'), 1, 'and other regions are counted too');
select is((select count(*)::int from public.region_counts() where region = 'shut'), 0, 'but not a closed campus''s');
select pg_temp.act_as('24000000-0000-4000-8000-000000000015');
select is((select open_count from public.region_counts() where region = 'shut'), 1, 'which its own people still see');
select pg_temp.act_as('24000000-0000-4000-8000-000000000011');

-- Full and cancelled plans aren't open.
select lives_ok($$ select public.join_game((select id from plans where name = 'd')) $$, 'Nora takes the last spot');
select pg_temp.act_as('24000000-0000-4000-8000-000000000013');
select lives_ok($$ select public.cancel_game((select id from plans where name = 'c')) $$, 'Saul cancels');
select is((select open_count from public.region_counts() where region = 'lakeside'), 3, 'neither counts any more');

-- Heat: a, b in one cell, d in another; not the online plan, the cancelled one or another region.
select is((select count(*)::int from public.plan_heat() where lat between 41 and 42), 2, 'two cells in my region');
select is((select weight from public.plan_heat() where round(lat::numeric, 4) = 41.8325 and round(lng::numeric, 4) = -87.6275), 2,
    'two plans in one cell, at its center');
select is((select sum(weight)::int from public.plan_heat() where lat between 41 and 42), 3,
    'without online or cancelled plans');
select pg_temp.act_as('24000000-0000-4000-8000-000000000014');
select is((select count(*)::int from public.plan_heat() where lat between 41 and 42), 0, 'another region sees no heat here');

-- The switch, and guests.
reset role;
update public.app_config set value = 'false' where key = 'map_layers_enabled';
set local role authenticated;
select pg_temp.act_as('24000000-0000-4000-8000-000000000011');
select is((select count(*)::int from public.region_counts()) + (select count(*)::int from public.plan_heat()), 0,
    'switched off, both are empty');
set local role anon;
select pg_temp.act_as(null);
select throws_ok($$ select * from public.region_counts() $$, '42501', null, 'guests can''t count regions');
select throws_ok($$ select * from public.plan_heat() $$, '42501', null, 'or see heat');

select * from finish();
rollback;
