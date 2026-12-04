-- Virtual plans (1.0): an esports plan can be played online instead of at a place. It still needs a
-- pin, so the map, the distance filter and "plans nearby" keep working: it's stored at the host's
-- campus center as "Virtual" / "Online", with no meet-up spot. The app shows it as Virtual and
-- leaves out directions.
--
-- Only for a kind with `activity_kinds.supports_virtual`, which today is esports.
--
-- Compatible with 0.9: the new parameter defaults to null, so its create and update calls resolve
-- to the same functions; it sees a virtual plan as a place called "Virtual". `game_cards` only
-- gains a column at the end.

-- 1. Data --------------------------------------------------------------------------------------

alter table public.activity_kinds add column supports_virtual boolean not null default false;
update public.activity_kinds set supports_virtual = true where slug = 'esports';

alter table public.games add column is_virtual boolean not null default false;

-- As in 20261126000100, with `is_virtual` at the end.
create or replace view public.game_cards
with (security_invoker = true) as
select g.id, g.host_id, host.first_name as host_first_name, host.last_initial as host_last_initial,
       host.grad_year as host_grad_year, g.activity_slug, g.title, g.starts_at, g.duration_minutes, g.ends_at,
       g.capacity, g.going_count, g.capacity - g.going_count as spots_left, g.notes, g.place_name,
       g.place_address, g.lat, g.lng, g.meet_point, g.material_change_at, g.cancelled_at, g.auto_repost,
       g.reposted_at, g.created_at, coalesce(g.reposted_at, g.created_at) as sort_at,
       mine.role as my_role, mine.joined_at as my_joined_at,
       private.blocked_someone_going(g.id) as has_blocked_attendee,
       exists (
           select 1 from public.bookmarks b
           where b.event_id = g.id and b.user_id = (select auth.uid())
       ) as is_bookmarked,
       coalesce((
           select b.notify from public.bookmarks b
           where b.event_id = g.id and b.user_id = (select auth.uid())
       ), false) as spot_alert,
       coalesce(mine.chat_muted, false) as my_chat_muted,
       g.rotation_rounds, g.rotation_round_minutes, g.rotation_break_minutes, g.rotation_group_size,
       g.is_virtual
from public.games g
join public.profiles host on host.id = g.host_id
left join public.rsvps mine on mine.event_id = g.id and mine.user_id = (select auth.uid());

-- 2. Rules -------------------------------------------------------------------------------------

-- Whether an activity's kind can be played online.
-- Returns false for an activity that doesn't exist.
create function private.supports_virtual(p_activity_slug text)
returns boolean language sql stable security definer set search_path = ''
as $$
    select coalesce((
        select k.supports_virtual
        from public.activities a join public.activity_kinds k on k.slug = a.kind
        where a.slug = p_activity_slug
    ), false)
$$;

-- The pin a virtual plan stores: the host's campus center.
create function private.campus_center(p_user uuid)
returns table (lat double precision, lng double precision)
language sql stable security definer set search_path = ''
as $$
    select u.center_lat, u.center_lng
    from public.profiles p join public.universities u on u.id = p.university_id
    where p.id = p_user
$$;

-- 3. Posting and editing -----------------------------------------------------------------------

-- The same name with more parameters would be a second function, and PostgREST couldn't tell
-- which one a call means. So the old ones go, and the new ones default `p_is_virtual` to null.
drop function public.create_game(text, text, timestamptz, integer, integer, text, text, text,
    double precision, double precision, text, boolean, integer, integer, integer, integer);
drop function public.update_game(uuid, text, text, timestamptz, integer, integer, text, text, text,
    double precision, double precision, text, boolean, integer, integer, integer, integer);

-- As in 20261126000100, plus `p_is_virtual`: true plays it online, at the host's campus center as
-- "Virtual", whatever place was sent, and without a meet-up spot. Raises invalid_input for a
-- virtual plan in a kind that can't be one.
create function public.create_game(
    p_activity_slug text, p_title text, p_starts_at timestamptz, p_duration_minutes integer, p_capacity integer,
    p_notes text, p_place_name text, p_place_address text, p_lat double precision, p_lng double precision,
    p_meet_point text, p_auto_repost boolean,
    p_rotation_rounds integer default null, p_rotation_round_minutes integer default null,
    p_rotation_break_minutes integer default null, p_rotation_group_size integer default null,
    p_is_virtual boolean default null
) returns setof public.game_cards language plpgsql security definer set search_path = ''
as $$
declare
    v_id uuid := private.require_active();
    v_university uuid;
    v_game uuid;
    v_virtual boolean := coalesce(p_is_virtual, false);
    v_place_name text;
    v_place_address text;
    v_lat double precision := p_lat;
    v_lng double precision := p_lng;
    v_meet_point text;
begin
    perform private.valid_game_input(p_activity_slug, p_title, p_starts_at, p_duration_minutes, p_capacity, p_notes,
                                     p_place_name, p_place_address, p_lat, p_lng, p_meet_point);
    perform private.valid_rotation(p_activity_slug, p_duration_minutes, p_capacity, p_rotation_rounds,
                                   p_rotation_round_minutes, p_rotation_break_minutes, p_rotation_group_size);
    if v_virtual and not private.supports_virtual(p_activity_slug) then raise exception 'invalid_input'; end if;
    if p_starts_at <= now() or p_starts_at > now() + interval '7 days' then raise exception 'invalid_time'; end if;
    select university_id into v_university from public.profiles where id = v_id;
    if (select count(*) from public.games where host_id = v_id and cancelled_at is null and ends_at > now()) >= 3 then
        raise exception 'limit_reached';
    end if;

    if v_virtual then
        v_place_name := 'Virtual';
        v_place_address := 'Online';
        select c.lat, c.lng into v_lat, v_lng from private.campus_center(v_id) c;
        v_meet_point := null;
    else
        v_place_name := private.clean_text(p_place_name, 100, true);
        v_place_address := private.clean_text(p_place_address, 180, true);
        v_meet_point := private.clean_text(p_meet_point, 80);
    end if;

    insert into public.games (university_id, host_id, activity_slug, title, starts_at, duration_minutes, ends_at,
                              capacity, notes, place_name, place_address, lat, lng, meet_point, auto_repost,
                              rotation_rounds, rotation_round_minutes, rotation_break_minutes, rotation_group_size,
                              is_virtual)
    values (v_university, v_id, p_activity_slug, private.clean_text(p_title, 40, true), p_starts_at, p_duration_minutes,
            p_starts_at + make_interval(mins => p_duration_minutes), p_capacity, private.clean_text(p_notes, 280),
            v_place_name, v_place_address, v_lat, v_lng, v_meet_point, coalesce(p_auto_repost, true),
            p_rotation_rounds, p_rotation_round_minutes, p_rotation_break_minutes, p_rotation_group_size,
            v_virtual)
    returning id into v_game;
    insert into public.rsvps (event_id, user_id, role) values (v_game, v_id, 'host');
    perform private.activity_actor(v_game, 'created', v_id);
    return query select * from public.game_cards where id = v_game;
end $$;

-- As in 20261126000100, plus `p_is_virtual`, as in `create_game`. Null keeps what the plan is (a
-- build from before virtual plans), unless its new activity can't be virtual. Going online or back
-- to a place counts as a place change: everyone going is told.
create function public.update_game(
    p_id uuid, p_activity_slug text, p_title text, p_starts_at timestamptz, p_duration_minutes integer, p_capacity integer,
    p_notes text, p_place_name text, p_place_address text, p_lat double precision, p_lng double precision,
    p_meet_point text, p_auto_repost boolean,
    p_rotation_rounds integer default null, p_rotation_round_minutes integer default null,
    p_rotation_break_minutes integer default null, p_rotation_group_size integer default null,
    p_is_virtual boolean default null
) returns setof public.game_cards language plpgsql security definer set search_path = ''
as $$
declare
    v_id uuid := private.require_active();
    v_game public.games%rowtype;
    v_auto_repost boolean := coalesce(p_auto_repost, true);
    v_virtual boolean;
    v_place_name text;
    v_place_address text;
    v_lat double precision := p_lat;
    v_lng double precision := p_lng;
    v_meet_point text;
    v_ends_at timestamptz;
    v_time_or_place_changed boolean;
    v_meet_point_changed boolean;
    v_rounds_changed boolean;
begin
    v_game := private.lock_visible_game(p_id, v_id);
    if v_game.host_id <> v_id then raise exception 'not_allowed'; end if;
    if v_game.cancelled_at is not null then raise exception 'cancelled'; end if;
    if v_game.ends_at <= now() then raise exception 'ended'; end if;
    perform private.valid_game_input(p_activity_slug, p_title, p_starts_at, p_duration_minutes, p_capacity, p_notes,
                                     p_place_name, p_place_address, p_lat, p_lng, p_meet_point);
    perform private.valid_rotation(p_activity_slug, p_duration_minutes, p_capacity, p_rotation_rounds,
                                   p_rotation_round_minutes, p_rotation_break_minutes, p_rotation_group_size);
    v_virtual := case
        when p_is_virtual is null then v_game.is_virtual and private.supports_virtual(p_activity_slug)
        else p_is_virtual
    end;
    if v_virtual and not private.supports_virtual(p_activity_slug) then raise exception 'invalid_input'; end if;
    if p_capacity < v_game.going_count then raise exception 'capacity_below_going'; end if;
    if p_starts_at is distinct from v_game.starts_at
       and (p_starts_at <= now() or p_starts_at > now() + interval '7 days') then
        raise exception 'invalid_time';
    end if;

    if v_virtual then
        v_place_name := 'Virtual';
        v_place_address := 'Online';
        select c.lat, c.lng into v_lat, v_lng from private.campus_center(v_game.host_id) c;
        v_meet_point := null;
    else
        v_place_name := private.clean_text(p_place_name, 100, true);
        v_place_address := private.clean_text(p_place_address, 180, true);
        v_meet_point := private.clean_text(p_meet_point, 80);
    end if;
    v_ends_at := p_starts_at + make_interval(mins => p_duration_minutes);
    v_time_or_place_changed := p_starts_at is distinct from v_game.starts_at
        or v_ends_at is distinct from v_game.ends_at
        or v_virtual is distinct from v_game.is_virtual
        or v_place_name is distinct from v_game.place_name
        or v_place_address is distinct from v_game.place_address
        or v_lat is distinct from v_game.lat
        or v_lng is distinct from v_game.lng;
    v_meet_point_changed := v_meet_point is distinct from v_game.meet_point;
    v_rounds_changed := p_starts_at is distinct from v_game.starts_at
        or (p_rotation_rounds, p_rotation_round_minutes, p_rotation_break_minutes, p_rotation_group_size)
           is distinct from (v_game.rotation_rounds, v_game.rotation_round_minutes,
                             v_game.rotation_break_minutes, v_game.rotation_group_size);

    update public.games set
        activity_slug = p_activity_slug,
        title = private.clean_text(p_title, 40, true),
        starts_at = p_starts_at,
        duration_minutes = p_duration_minutes,
        ends_at = v_ends_at,
        capacity = p_capacity,
        notes = private.clean_text(p_notes, 280),
        place_name = v_place_name,
        place_address = v_place_address,
        lat = v_lat,
        lng = v_lng,
        meet_point = v_meet_point,
        auto_repost = v_auto_repost,
        rotation_rounds = p_rotation_rounds,
        rotation_round_minutes = p_rotation_round_minutes,
        rotation_break_minutes = p_rotation_break_minutes,
        rotation_group_size = p_rotation_group_size,
        is_virtual = v_virtual,
        material_change_at = case when v_time_or_place_changed or v_meet_point_changed then now() else material_change_at end,
        reposted_at = case when v_game.going_count = v_game.capacity and p_capacity > v_game.going_count and v_auto_repost
                           then now() else reposted_at end
    where id = p_id;
    if v_rounds_changed then delete from private.rotation_rounds where event_id = p_id; end if;

    if v_meet_point_changed then perform private.activity_actor(p_id, 'meet_point_updated', v_id); end if;
    if v_time_or_place_changed then perform private.activity_actor(p_id, 'time_or_place_changed', v_id); end if;
    return query select * from public.game_cards where id = p_id;
end $$;

-- 4. Access ------------------------------------------------------------------------------------

revoke execute on function private.supports_virtual(text), private.campus_center(uuid)
    from public, anon, authenticated;
revoke execute on function
    public.create_game(text, text, timestamptz, integer, integer, text, text, text, double precision,
                       double precision, text, boolean, integer, integer, integer, integer, boolean),
    public.update_game(uuid, text, text, timestamptz, integer, integer, text, text, text, double precision,
                       double precision, text, boolean, integer, integer, integer, integer, boolean)
    from public, anon;
grant execute on function
    public.create_game(text, text, timestamptz, integer, integer, text, text, text, double precision,
                       double precision, text, boolean, integer, integer, integer, integer, boolean),
    public.update_game(uuid, text, text, timestamptz, integer, integer, text, text, text, double precision,
                       double precision, text, boolean, integer, integer, integer, integer, boolean)
    to authenticated;
