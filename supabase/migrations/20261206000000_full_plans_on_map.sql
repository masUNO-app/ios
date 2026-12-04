-- Full plans stay on the map (docs/FULL_PLANS_AND_JOIN_LOCKOUT.md, part 1). A busy campus looked
-- empty because every popular plan dropped off the map the moment it filled. Full plans now stay,
-- greyed out, so people can see who's playing, bookmark them and ask for a spot alert, but not
-- join. The app's own map read just stops asking for spots_left > 0; this is the signed-out map.

-- As in 20261113000000, except full games are no longer left out. Still not cancelled or ended,
-- starting within 7 days, newest bump first, with no names. spots_left is 0 for a full game.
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
      and not u.is_demo
      and u.signup_enabled
      and g.cancelled_at is null
      and g.ends_at > now()
      and g.starts_at < now() + interval '7 days'
    order by coalesce(g.reposted_at, g.created_at) desc
$$;

revoke execute on function public.guest_games(uuid) from public;
grant execute on function public.guest_games(uuid) to anon, authenticated;
