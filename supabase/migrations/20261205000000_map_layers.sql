-- Map layers (1.0 stretch): a bubble per region when zoomed out ("Chicagoland · 14 open") and a
-- heat layer at city zoom from where plans were posted this week. Counts and coarse cells only: no
-- names, no plan ids, no exact places, and never anyone's location.
--
-- `app_config.map_layers_enabled` is the cut switch: false and both return no rows, so the map
-- simply draws nothing. Additive: 0.9 never calls them.

insert into public.app_config (key, value) values ('map_layers_enabled', 'true') on conflict (key) do nothing;

create function private.map_layers_enabled()
returns boolean language sql stable security definer set search_path = ''
as $$
    select coalesce((select value from public.app_config where key = 'map_layers_enabled'), 'false'::jsonb) = 'true'::jsonb
$$;

-- Every region with an open campus and at least one plan someone can still join: its campuses'
-- average center and how many such plans there are. Across regions on purpose, since it's only a
-- count. Closed and demo campuses count only for their own people, so a review account zoomed out
-- still finds its plans, and nobody else sees the demo campus.
create function public.region_counts()
returns table (region text, center_lat double precision, center_lng double precision, open_count integer)
language sql stable security definer set search_path = ''
as $$
    with regions as (
        select u.region, avg(u.center_lat) as center_lat, avg(u.center_lng) as center_lng
        from public.universities u
        where (u.signup_enabled and not u.is_demo) or u.id in (select private.my_region_campuses())
        group by u.region
    ), open_plans as (
        select u.region, count(*)::integer as open_count
        from public.games g
        join public.universities u on u.id = g.university_id
        where g.cancelled_at is null and g.ends_at > now() and g.going_count < g.capacity
        group by u.region
    )
    select r.region, r.center_lat, r.center_lng, o.open_count
    from regions r
    join open_plans o on o.region = r.region
    where private.map_layers_enabled() and private.active_viewer()
    order by r.region
$$;

-- Where plans in my region were posted in the last 7 days, in cells about 500 m across (the cell's
-- center and how many plans). Online plans are left out: they're pinned at the campus, not played
-- there. Cancelled ones too.
create function public.plan_heat()
returns table (lat double precision, lng double precision, weight integer)
language sql stable security definer set search_path = ''
as $$
    select floor(g.lat / 0.005) * 0.005 + 0.0025 as lat,
           floor(g.lng / 0.005) * 0.005 + 0.0025 as lng,
           count(*)::integer as weight
    from public.games g
    where private.map_layers_enabled() and private.active_viewer()
      and g.university_id in (select private.my_region_campuses())
      and not g.is_virtual
      and g.cancelled_at is null
      and g.created_at > now() - interval '7 days'
    group by 1, 2
    order by 1, 2
$$;

revoke execute on function private.map_layers_enabled(), public.region_counts(), public.plan_heat()
    from public, anon;
grant execute on function public.region_counts(), public.plan_heat() to authenticated;
