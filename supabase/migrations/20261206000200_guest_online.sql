-- Guests browse online plans too. Signed out, the Online view showed nothing: online plans and the
-- drawing's countries and cities were for students only. A guest now sees every open campus's
-- online plans the way they see a campus's in-person ones: no names, notes or join details, just
-- the sport, the time, the room left and where the host's campus is. Joining still needs an account.
--
-- Also fixes the signed-out campus map: `guest_games` returned the campus's online plans without
-- saying they were online, so they showed as in-person pins at the campus center. They now come
-- only from `guest_online_games`. An older app build just stops showing them on a guest's map.

-- 1. The campus map leaves online plans out ---------------------------------------------------------

-- As in 20261206000000, plus `not g.is_virtual`.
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
    where g.university_id = p_university
      and not g.is_virtual
      and not u.is_demo
      and u.signup_enabled
      and g.cancelled_at is null
      and g.ends_at > now()
      and g.starts_at < now() + interval '7 days'
    order by coalesce(g.reposted_at, g.created_at) desc
$$;

-- 2. Online plans, signed out ------------------------------------------------------------------------

-- Every open campus's online plans, open and full, with the same filters and order as
-- `guest_games`, plus the host campus's short name, country and city so the Online view can group
-- them. The demo campus's stay out, as they do for students elsewhere.
create function public.guest_online_games()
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
    sort_at timestamptz,
    is_virtual boolean,
    host_school text,
    host_country text,
    host_city text
)
language sql stable security definer set search_path = ''
as $$
    select g.id, g.activity_slug, g.title, g.starts_at, g.duration_minutes, g.ends_at,
           g.capacity, g.going_count, greatest(g.capacity - g.going_count, 0), g.place_name, g.place_address,
           g.lat, g.lng, g.reposted_at, g.created_at, coalesce(g.reposted_at, g.created_at),
           true, u.short_name, u.country, u.city
    from public.games g
    join public.universities u on u.id = g.university_id
    where g.is_virtual
      and not u.is_demo
      and u.signup_enabled
      and g.cancelled_at is null
      and g.ends_at > now()
      and g.starts_at < now() + interval '7 days'
    order by coalesce(g.reposted_at, g.created_at) desc
$$;

revoke execute on function public.guest_online_games() from public;
grant execute on function public.guest_online_games() to anon, authenticated;

-- 3. The drawing -----------------------------------------------------------------------------------

-- As in 20261204000000, with the campus's country and city at the end, so a guest's Online view
-- opens on their campus's country. Both were already readable by anon (20261205000000).
create or replace view public.university_lookup
with (security_invoker = true) as
select id, name, short_name, email_domain, sso_provider, tenant_id, signup_enabled, center_lat, center_lng,
       region, country, city
from public.universities where not is_demo;

-- Country and city names and where they sit on the drawing: nothing about anyone.
create policy "places are public to guests" on public.online_map_places for select to anon using (true);
grant select on public.online_map_places to anon;
