-- An edit that doesn't move the start doesn't tell anyone it moved (1.0, and 0.9 builds already out).
-- Apps read `starts_at` back with millisecond precision and, through floating-point noise, sent it
-- back up to a millisecond early, so `update_game` saw a new start on most edits: it logged
-- `time_or_place_changed`, set `material_change_at` and pushed "{plan} changed" to everyone going,
-- even for a title or notes edit. 1.0 sends the exact time now; 0.9 builds can't be fixed, so a start
-- a millisecond or less from the stored one is the stored one. A real change is at least a minute.
--
-- As in 20261130000300, with `v_starts_at` in place of `p_starts_at` after the lock. Same signature
-- and grants (`create or replace` keeps them), so every build calls it as before.

create or replace function public.update_game(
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
    v_starts_at timestamptz;
    v_ends_at timestamptz;
    v_time_or_place_changed boolean;
    v_meet_point_changed boolean;
    v_rounds_changed boolean;
begin
    v_game := private.lock_visible_game(p_id, v_id);
    if v_game.host_id <> v_id then raise exception 'not_allowed'; end if;
    if v_game.cancelled_at is not null then raise exception 'cancelled'; end if;
    if v_game.ends_at <= now() then raise exception 'ended'; end if;
    -- Within a millisecond of the stored start is the stored start: an app read it back and sent it
    -- with float noise. Everything below uses v_starts_at.
    v_starts_at := case
        when p_starts_at - v_game.starts_at between interval '-1 millisecond' and interval '1 millisecond'
            then v_game.starts_at
        else p_starts_at
    end;
    perform private.valid_game_input(p_activity_slug, p_title, v_starts_at, p_duration_minutes, p_capacity, p_notes,
                                     p_place_name, p_place_address, p_lat, p_lng, p_meet_point);
    perform private.valid_rotation(p_activity_slug, p_duration_minutes, p_capacity, p_rotation_rounds,
                                   p_rotation_round_minutes, p_rotation_break_minutes, p_rotation_group_size);
    v_virtual := case
        when p_is_virtual is null then v_game.is_virtual and private.supports_virtual(p_activity_slug)
        else p_is_virtual
    end;
    if v_virtual and not private.supports_virtual(p_activity_slug) then raise exception 'invalid_input'; end if;
    if p_capacity < v_game.going_count then raise exception 'capacity_below_going'; end if;
    if v_starts_at is distinct from v_game.starts_at
       and (v_starts_at <= now() or v_starts_at > now() + interval '7 days') then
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
    v_ends_at := v_starts_at + make_interval(mins => p_duration_minutes);
    v_time_or_place_changed := v_starts_at is distinct from v_game.starts_at
        or v_ends_at is distinct from v_game.ends_at
        or v_virtual is distinct from v_game.is_virtual
        or v_place_name is distinct from v_game.place_name
        or v_place_address is distinct from v_game.place_address
        or v_lat is distinct from v_game.lat
        or v_lng is distinct from v_game.lng;
    v_meet_point_changed := v_meet_point is distinct from v_game.meet_point;
    v_rounds_changed := v_starts_at is distinct from v_game.starts_at
        or (p_rotation_rounds, p_rotation_round_minutes, p_rotation_break_minutes, p_rotation_group_size)
           is distinct from (v_game.rotation_rounds, v_game.rotation_round_minutes,
                             v_game.rotation_break_minutes, v_game.rotation_group_size);

    update public.games set
        activity_slug = p_activity_slug,
        title = private.clean_text(p_title, 40, true),
        starts_at = v_starts_at,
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
