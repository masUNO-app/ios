-- One global map, and any school email opens its campus (no app change). Every campus but the demo
-- moves to one region, `global`, so every student sees, joins, chats in and gives props in every
-- plan (20261204000000's rules, unchanged). A `.edu` or `.edu.mx` address whose school has no campus
-- yet signs up anyway: once its emailed code is entered, a campus is made for its domain with
-- placeholder name and place, and the team is told to name it (`private.update_campus`).
--
-- Gating stays data: give a campus its own region to keep its plans to itself, or set
-- `signup_enabled = false` to close it. `auto_open_school_domains` in app_config turns auto-open off.
-- Kept per campus, as before: the props leaderboard, win-back pushes and in-person interest tips.
-- Interest tips for virtual plans go region-wide, which is now everyone.
--
-- The demo campus (App Review) is left alone: it keeps region `demo`, stays closed, and nothing
-- here writes to it.

-- 1. One region -------------------------------------------------------------------------------

update public.universities set region = 'global' where not is_demo;
alter table public.universities alter column region set default 'global';

-- Campuses made from a sign-up, until the team names and places them.
alter table public.universities add column auto_created boolean not null default false;

-- 2. Auto-open --------------------------------------------------------------------------------

insert into public.app_config (key, value) values ('auto_open_school_domains', 'true') on conflict (key) do nothing;

create function private.auto_open_school_domains()
returns boolean language sql stable security definer set search_path = ''
as $$
    select coalesce((select value from public.app_config where key = 'auto_open_school_domains'), 'false'::jsonb) = 'true'::jsonb
$$;

-- The country a school domain with no campus would open in: `us` for `.edu`, `mx` for `.edu.mx`,
-- null for anything else (other countries' schools have no place on the Online view yet). Also null
-- next to an existing campus's domain (`illinoistech.edu` for `hawk.illinoistech.edu`, `mail.tec.mx`):
-- those are near misses, not new schools.
create function private.auto_campus_country(p_domain text)
returns text language sql stable security definer set search_path = ''
as $$
    select case
        when exists (select 1 from public.universities u
                     where p_domain like '%.' || u.email_domain or u.email_domain like '%.' || p_domain) then null
        when p_domain ~ '^([a-z0-9-]+\.)+edu$' then 'us'
        when p_domain ~ '^([a-z0-9-]+\.)+edu\.mx$' then 'mx'
    end
$$;

-- As in 20261115000000, plus: a school domain with no campus yet, while auto-open is on. A campus
-- that exists but is closed stays closed. Used by the auth hook and the website's waitlist_join.
create or replace function private.open_campus_email(p_email text)
returns boolean language sql stable security definer set search_path = ''
as $$
    select exists (
        select 1 from public.universities u
        where u.email_domain = split_part(p_email, '@', 2)
          and u.signup_enabled and not u.is_demo
          and (u.student_email_pattern is null or p_email ~ u.student_email_pattern)
    ) or (
        private.auto_open_school_domains()
        and not exists (select 1 from public.universities u where u.email_domain = split_part(p_email, '@', 2))
        and private.auto_campus_country(split_part(p_email, '@', 2)) is not null
    )
$$;

-- Makes the campus for a verified school address whose domain has none. The switch isn't checked:
-- the hook already let this address in. Placeholders until the team runs `update_campus`: the
-- domain as the name, the label before `.edu` as the short name (`UIC`, `Northwestern`), and
-- Illinois Tech's or Tec's place and time zone.
create function private.ensure_auto_campus(p_email text)
returns void language plpgsql security definer set search_path = ''
as $$
declare
    v_domain text := split_part(lower(btrim(coalesce(p_email, ''))), '@', 2);
    v_country text;
    v_labels text[];
    v_label text;
    v_short text;
    v_id uuid;
begin
    if v_domain = '' or exists (select 1 from public.universities where email_domain = v_domain) then
        return;
    end if;
    v_country := private.auto_campus_country(v_domain);
    if v_country is null then
        return;
    end if;
    v_labels := string_to_array(v_domain, '.');
    v_label := v_labels[array_length(v_labels, 1) - case v_country when 'mx' then 2 else 1 end];
    v_short := left(case when char_length(v_label) <= 4 then upper(v_label) else initcap(v_label) end, 30);

    insert into public.universities (name, short_name, email_domain, sso_provider, signup_enabled, is_demo,
                                     center_lat, center_lng, timezone, region, country, city, auto_created)
    select v_domain, v_short, v_domain, null, true, false, d.lat, d.lng, d.tz, 'global', v_country, d.city, true
    from (values ('us', 41.8349, -87.6270, 'America/Chicago', 'chicagoland'),
                 ('mx', 25.6514, -100.2895, 'America/Monterrey', 'monterrey')) as d(country, lat, lng, tz, city)
    where d.country = v_country
    on conflict (email_domain) do nothing
    returning id into v_id;

    if v_id is not null then
        perform private.post_account_alert(format(
            E'New campus %s (%s) opened by its first verified student. It''s on the map with a placeholder name and '
            'place. Name and place it: select private.update_campus(''%s'', ''Full name'', ''Short name'', lat, lng);',
            v_domain, v_short, v_domain
        ));
    end if;
end $$;

-- As in 20261128000000, making the campus first for a school with none yet.
create or replace function private.signup_verified(p_email text)
returns void language plpgsql security definer set search_path = ''
as $$
declare
    v_email text := lower(btrim(p_email));
    v_allowlisted boolean := exists (select 1 from public.auth_allowlist where email = v_email);
    v_open boolean := private.signup_auto_approve();
    v_existing private.signup_requests%rowtype;
    v_request private.signup_requests%rowtype;
begin
    perform private.ensure_auto_campus(v_email);

    select r.* into v_existing from private.signup_requests r where r.email = v_email for update;
    if found and v_existing.verified_at is not null then return; end if;

    insert into private.signup_requests as r (email, verified_at, approved_at)
    values (v_email, now(), case when v_allowlisted or v_open then now() end)
    on conflict (email) do update set
        verified_at = excluded.verified_at,
        approved_at = coalesce(r.approved_at, excluded.approved_at)
    returning r.* into v_request;

    if v_request.approved_at is null then
        perform private.alert_signup_request(v_email);
    elsif v_open and not v_allowlisted and v_existing.approved_at is null then
        perform private.post_account_alert(format(
            E'%s joined: email verified, and sign-ups are open.', private.mask_email(v_email)
        ));
    end if;
end $$;

-- As in 20261107000000, making the campus first if verification didn't (an account confirmed some
-- other way), so a let-in student never hits `invalid_input` for want of a campus.
create or replace function public.complete_profile(
    p_first_name text, p_last_name text, p_grad_year integer, p_interests text[], p_locale text
) returns setof public.my_profile language plpgsql security definer set search_path = ''
as $$
declare v_id uuid := private.require_active(); v_email text; v_university uuid;
begin
    perform private.clean_text(p_first_name, 30, true);
    perform private.clean_text(p_last_name, 30, true);
    if p_grad_year not between extract(year from now())::integer - 1 and extract(year from now())::integer + 10
       or coalesce(array_length(p_interests, 1), 0) = 0
       or exists (select 1 from unnest(p_interests) s left join public.activities a on a.slug = s
                  where a.slug is null or not a.interest_selectable or not a.active) then
        raise exception 'invalid_input';
    end if;
    select lower(email) into v_email from auth.users where id = v_id;
    perform private.ensure_auto_campus(v_email);
    select coalesce((select university_id from public.auth_allowlist where email = v_email),
                    (select id from public.universities where email_domain = split_part(v_email, '@', 2)))
    into v_university;
    if v_university is null then raise exception 'invalid_input'; end if;
    insert into public.profiles (id, university_id, first_name, last_name, grad_year, interests, locale)
    values (v_id, v_university, private.clean_text(p_first_name,30,true), private.clean_text(p_last_name,30,true),
            p_grad_year, p_interests, coalesce(nullif(btrim(p_locale), ''), 'en'))
    on conflict (id) do update set first_name = excluded.first_name, last_name = excluded.last_name,
        grad_year = excluded.grad_year, interests = excluded.interests, locale = excluded.locale, updated_at = now();
    return query select * from public.my_profile;
end $$;

-- For the team in the SQL editor: name and place a campus. Null keeps the current value. Never the demo.
create function private.update_campus(
    p_domain text, p_name text default null, p_short_name text default null,
    p_lat double precision default null, p_lng double precision default null, p_timezone text default null,
    p_country text default null, p_city text default null
) returns text language plpgsql security definer set search_path = ''
as $$
declare v_campus public.universities%rowtype;
begin
    select * into v_campus from public.universities where email_domain = lower(btrim(p_domain)) for update;
    if not found then
        return format('No campus with the domain %s', p_domain);
    end if;
    if v_campus.is_demo then
        raise exception 'the demo campus is not changed here';
    end if;
    if p_timezone is not null and not exists (select 1 from pg_catalog.pg_timezone_names where name = p_timezone) then
        raise exception 'unknown time zone %', p_timezone;
    end if;
    update public.universities set
        name = coalesce(p_name, name),
        short_name = coalesce(p_short_name, short_name),
        center_lat = coalesce(p_lat, center_lat),
        center_lng = coalesce(p_lng, center_lng),
        timezone = coalesce(p_timezone, timezone),
        country = coalesce(p_country, country),
        city = coalesce(p_city, city),
        auto_created = false
    where id = v_campus.id
    returning * into v_campus;
    return format('%s is now %s (%s) at %s, %s, %s', v_campus.email_domain, v_campus.name, v_campus.short_name,
                  v_campus.center_lat, v_campus.center_lng, v_campus.timezone);
end $$;

-- 3. Guests see the merged map ----------------------------------------------------------------

-- As in 20261206000200, with every campus in the chosen campus's region instead of the campus
-- alone. A closed campus or the demo shows nothing, as before.
create or replace function public.guest_games(p_university uuid)
returns table (
    id uuid,
    activity_slug text,
    title text,
    starts_at timestamptz,
    duration_minutes integer,
    ends_at timestamptz,
    capacity integer,
    going_count integer,
    spots_left integer,
    place_name text,
    place_address text,
    lat double precision,
    lng double precision,
    reposted_at timestamptz,
    created_at timestamptz,
    sort_at timestamptz
)
language sql stable security definer set search_path = ''
as $$
    select g.id, g.activity_slug, g.title, g.starts_at, g.duration_minutes, g.ends_at,
           g.capacity, g.going_count, greatest(g.capacity - g.going_count, 0), g.place_name, g.place_address,
           g.lat, g.lng, g.reposted_at, g.created_at, coalesce(g.reposted_at, g.created_at)
    from public.games g
    join public.universities u on u.id = g.university_id
    where u.region = (select r.region from public.universities r
                      where r.id = p_university and r.signup_enabled and not r.is_demo)
      and not g.is_virtual
      and not u.is_demo
      and u.signup_enabled
      and g.cancelled_at is null
      and g.ends_at > now()
      and g.starts_at < now() + interval '7 days'
    order by coalesce(g.reposted_at, g.created_at) desc
$$;

-- 4. Chicagoland schools, named and placed --------------------------------------------------------

insert into public.universities (name, short_name, email_domain, sso_provider, signup_enabled, is_demo,
                                 center_lat, center_lng, timezone, region, country, city)
values
    ('University of Illinois Chicago', 'UIC', 'uic.edu', null, true, false, 41.8708, -87.6505, 'America/Chicago', 'global', 'us', 'chicagoland'),
    ('DePaul University', 'DePaul', 'depaul.edu', null, true, false, 41.9247, -87.6555, 'America/Chicago', 'global', 'us', 'chicagoland'),
    ('Loyola University Chicago', 'Loyola', 'luc.edu', null, true, false, 41.9990, -87.6578, 'America/Chicago', 'global', 'us', 'chicagoland'),
    ('University of Chicago', 'UChicago', 'uchicago.edu', null, true, false, 41.7897, -87.5997, 'America/Chicago', 'global', 'us', 'chicagoland'),
    ('Northwestern University', 'Northwestern', 'u.northwestern.edu', null, true, false, 42.0565, -87.6753, 'America/Chicago', 'global', 'us', 'chicagoland')
on conflict (email_domain) do nothing;

revoke execute on function private.auto_open_school_domains(), private.auto_campus_country(text),
    private.ensure_auto_campus(text), private.update_campus(text, text, text, double precision, double precision, text, text, text)
    from public, anon, authenticated;
