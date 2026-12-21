-- Open online games get a host (1.2, no app change). A weekly open plan belongs to the house account
-- "masUNO", which nobody can sign in as, so nobody could add the party code. On an online one, the
-- first person to join is now its host: the app shows them the host's view, with "Add a party code
-- or Discord", and tells them by push (`host_assigned`).
--
-- They didn't ask for it, so they can't change or end the plan for everyone:
--   - Leaving works, and so does Cancel, which only takes them out. The next person who joined takes
--     over, or the house account when nobody can.
--   - An edit only saves the notes and the join details.
--   - It doesn't count toward the 3 plans they can host.
-- In-person open plans keep no host.
--
-- Deploy send-push with it: an older one sends `host_assigned` with no text. Compatible with 1.0+.

-- 1. The push kind -----------------------------------------------------------------------------

alter table private.notification_outbox drop constraint notification_outbox_kind_check;
alter table private.notification_outbox add constraint notification_outbox_kind_check check (kind in (
    'game_cancelled', 'game_changed', 'reminder', 'host_update', 'game_full', 'host_assigned',
    'spot_open', 'interest_match', 'chat_message', 'chat_mention', 'signup_approved', 'winback', 'saved_soon'
));

-- As in 20261123000000, with `host_assigned` under "Updates on games you host".
create or replace function private.notification_allowed(p_user uuid, p_kind text)
returns boolean language sql stable security definer set search_path = ''
as $$
    select case p_kind
        when 'game_cancelled' then true
        when 'game_changed' then true
        when 'signup_approved' then true
        when 'chat_mention' then true
        else coalesce((
            select case p_kind
                when 'interest_match' then interest_match
                when 'spot_open' then spot_open
                when 'saved_soon' then spot_open
                when 'reminder' then reminders
                when 'host_update' then hosting
                when 'game_full' then hosting
                when 'host_assigned' then hosting
                when 'chat_message' then chat
                when 'winback' then winback
                else false
            end
            from public.notification_prefs where user_id = p_user
        ), p_kind <> 'winback')
    end
$$;

-- As in 20261116000000. Mentions don't count toward the daily cap, like the rest of chat.
create or replace function private.notification_budget_used(p_user uuid, p_since timestamptz, p_kind text default null)
returns bigint language sql stable security definer set search_path = ''
as $$
    select (
        select count(*) from private.notification_outbox o
        where o.user_id = p_user
          and (p_kind is null or o.kind = p_kind)
          and o.kind not in ('chat_message', 'chat_mention') and private.notification_level(o.kind) <> 'time-sensitive'
          and (o.sent_at >= p_since or (
              o.sent_at is null and o.dropped is null and o.locked_at >= now() - interval '10 minutes'
          ))
    ) + (
        select count(*) from private.notification_resend_deliveries d
        where d.user_id = p_user and d.sent_at >= p_since
          and (p_kind is null or d.kind = p_kind)
    )
$$;

-- As in 20261122000000. A mentioned member gets a chat_mention row for that message instead of a
-- chat_message, whether or not they muted the game. It goes now, outside the ten-second throttle,
-- with its own collapse ID, so a later merged chat push can't replace its banner.
create or replace function private.notify_on_chat()
returns trigger language plpgsql security definer set search_path = ''
as $$
declare
    v_game public.games%rowtype;
    v_sender public.profiles%rowtype;
    v_member record;
    v_key text;
    v_sent timestamptz;
    v_not_before timestamptz;
    v_name text;
    v_initials text;
begin
    if coalesce((select value from public.app_config where key = 'chat_enabled'), 'false'::jsonb) <> 'true'::jsonb then
        return new;
    end if;
    select * into v_game from public.games where id = new.event_id;
    select * into v_sender from public.profiles where id = new.sender_id;
    if not found then return new; end if;
    v_name := private.notification_names(v_sender.first_name, v_sender.last_initial::text);
    v_initials := upper(left(v_sender.first_name, 1) || coalesce(v_sender.last_initial::text, ''));

    for v_member in
        select r.user_id, r.chat_muted, r.user_id = any (new.mentions) as mentioned
        from public.rsvps r
        where r.event_id = new.event_id
          and r.user_id <> new.sender_id
          and not private.blocked_pair(r.user_id, new.sender_id)
    loop
        if v_member.mentioned then
            perform private.enqueue_notification(
                v_member.user_id, 'chat_mention', new.event_id,
                jsonb_build_object(
                    'actor_id', new.sender_id,
                    'sender_id', new.sender_id,
                    'sender_name', v_name,
                    'sender_initials', v_initials,
                    'message_id', new.id,
                    'body', left(new.body, 1000),
                    'count', 1,
                    'message_at', new.created_at,
                    'others', private.chat_others(new.event_id, new.sender_id, v_member.user_id)
                ),
                'mention:' || new.id::text || ':' || v_member.user_id::text,
                'mention:' || new.id::text, now(), now() + interval '24 hours', true, 'keep'
            );
            continue;
        end if;
        if v_member.chat_muted then continue; end if;

        v_key := 'chat:' || new.event_id::text || ':' || v_member.user_id::text;
        -- First message is immediate; follow-ups wait at most ten seconds.
        -- Keep an existing pending deadline so steady conversation cannot starve it.
        select max(sent_at) into v_sent
        from private.notification_outbox
        where merge_key = v_key and sent_at > now() - interval '10 seconds';
        v_not_before := greatest(now(), coalesce(v_sent + interval '10 seconds', now()));
        perform private.enqueue_notification(
            v_member.user_id, 'chat_message', new.event_id,
            jsonb_build_object(
                'actor_id', new.sender_id,
                'sender_id', new.sender_id,
                'sender_name', v_name,
                'sender_initials', v_initials,
                'names', jsonb_build_array(v_name),
                'body', left(new.body, 1000),
                'count', 1,
                'message_at', new.created_at,
                'others', private.chat_others(new.event_id, new.sender_id, v_member.user_id)
            ),
            v_key, 'chat:' || new.event_id::text, v_not_before, now() + interval '24 hours', false, 'keep'
        );
    end loop;
    perform private.drain_if_due();
    return new;
exception when others then
    raise warning 'chat notification enqueue failed for %: %', new.id, sqlerrm;
    return new;
end $$;

-- 2. Who hosts ---------------------------------------------------------------------------------

-- The house account behind an online weekly open plan. Null for every other plan.
create function private.open_plan_house(p_game_id uuid)
returns uuid language sql stable security definer set search_path = ''
as $$
    select p.host_id
    from private.recurring_plan_games l
    join private.recurring_plans p on p.id = l.plan_id
    join public.games g on g.id = l.game_id
    where l.game_id = p_game_id and g.is_virtual
$$;

-- Gives an online open plan a host if it has none: whoever joined first and isn't in a block with
-- someone else going (they'd lose sight of the plan), or the house account. Call it after anyone
-- joins or leaves, with the game locked. The last host's code goes with them.
create function private.assign_open_host(p_game_id uuid)
returns void language plpgsql security definer set search_path = ''
as $$
declare
    v_house uuid := private.open_plan_house(p_game_id);
    v_game public.games%rowtype;
    v_next uuid;
    v_had_info boolean;
begin
    if v_house is null then return; end if;
    select * into v_game from public.games where id = p_game_id for update;
    if exists (select 1 from public.rsvps where event_id = p_game_id and role = 'host') then return; end if;

    if v_game.cancelled_at is null and v_game.ends_at > now() then
        select r.user_id into v_next
        from public.rsvps r join public.profiles p on p.id = r.user_id
        where r.event_id = p_game_id and p.banned_at is null
          and not exists (select 1 from public.rsvps other
                          where other.event_id = p_game_id and private.blocked_pair(r.user_id, other.user_id))
        order by r.joined_at, r.user_id
        limit 1;
    end if;
    v_next := coalesce(v_next, v_house);
    if v_next = v_game.host_id then return; end if;

    update private.notification_outbox set dropped = 'replaced'
    where event_id = p_game_id and kind in ('host_update', 'game_full', 'host_assigned')
      and sent_at is null and dropped is null;
    delete from private.game_join_info where game_id = p_game_id;
    v_had_info := found;
    update public.rsvps set role = 'host' where event_id = p_game_id and user_id = v_next;
    update public.games set
        host_id = v_next,
        material_change_at = case when v_had_info then now() else material_change_at end
    where id = p_game_id;

    if v_next <> v_house then
        perform private.enqueue_notification(
            v_next, 'host_assigned', p_game_id, '{}'::jsonb,
            'host_assigned:' || p_game_id::text || ':' || v_next::text, 'game:' || p_game_id::text,
            now() + interval '10 seconds', v_game.starts_at, false, 'keep'
        );
    end if;
end $$;

-- 3. Joining, leaving and cancelling -----------------------------------------------------------

-- As in 20261209000000, then the first person in hosts an online open plan.
create or replace function public.join_game(p_id uuid)
returns setof public.game_cards language plpgsql security definer set search_path = ''
as $$
declare v_id uuid := private.require_active(); v_game public.games%rowtype;
begin
    v_game := private.lock_visible_game(p_id, v_id);
    if exists (select 1 from public.rsvps where event_id = p_id and user_id = v_id) then
        return query select * from public.game_cards where id = p_id;
        return;
    end if;
    if not private.campus_allows(v_id, v_game) then
        raise exception 'not_allowed';
    end if;
    if exists (select 1 from private.join_strikes where user_id = v_id and locked_until > now()) then
        raise exception 'join_locked';
    end if;
    if v_game.cancelled_at is not null then raise exception 'cancelled'; end if;
    if v_game.ends_at <= now() then raise exception 'ended'; end if;
    if v_game.going_count >= v_game.capacity then raise exception 'full'; end if;
    if exists (
        select 1 from public.rsvps r join public.blocks b on b.blocked_id = r.user_id
        where r.event_id = p_id and b.blocker_id = v_id
    ) then
        raise exception 'blocked';
    end if;
    insert into public.rsvps (event_id, user_id, role) values (p_id, v_id, 'player');
    update public.games set going_count = going_count + 1 where id = p_id;
    perform private.activity_actor(p_id, 'joined', v_id);
    perform private.assign_open_host(p_id);
    return query select * from public.game_cards where id = p_id;
end $$;

-- As in 20261206000100, but an online open plan's host can leave, and the next person takes over.
create or replace function public.leave_game(p_id uuid)
returns setof public.game_cards language plpgsql security definer set search_path = ''
as $$
declare v_id uuid := private.require_active(); v_game public.games%rowtype; v_joined timestamptz;
begin
    v_game := private.lock_visible_game(p_id, v_id);
    if v_game.host_id = v_id and private.open_plan_house(p_id) is null then raise exception 'not_allowed'; end if;
    if v_game.ends_at <= now() then raise exception 'ended'; end if;
    select joined_at into v_joined from public.rsvps where event_id = p_id and user_id = v_id;
    if v_joined is null then
        return query select * from public.game_cards where id = p_id;
        return;
    end if;
    delete from public.rsvps where event_id = p_id and user_id = v_id;
    update public.games set
        going_count = going_count - 1,
        reposted_at = case when v_game.going_count = v_game.capacity and cancelled_at is null and auto_repost
                           then now() else reposted_at end
    where id = p_id;
    perform private.activity_actor(p_id, 'left', v_id);
    perform private.assign_open_host(p_id);
    if v_joined > now() - interval '2 hours'
       and v_game.cancelled_at is null
       and not exists (
           select 1 from private.game_activity
           where event_id = p_id and kind = 'time_or_place_changed' and at > v_joined
       ) then
        perform private.add_join_strike(v_id);
    end if;
    return query select * from public.game_cards where id = p_id;
end $$;

-- As in 20261109000000, but on an online open plan it only takes the host out: 1.2 shows them
-- Cancel, not Leave.
create or replace function public.cancel_game(p_id uuid)
returns setof public.game_cards language plpgsql security definer set search_path = ''
as $$
declare v_id uuid := private.require_active(); v_game public.games%rowtype;
begin
    v_game := private.lock_visible_game(p_id, v_id);
    if v_game.host_id <> v_id then raise exception 'not_allowed'; end if;
    if v_game.ends_at <= now() then raise exception 'ended'; end if;
    if v_game.cancelled_at is null and private.open_plan_house(p_id) is not null then
        return query select * from public.leave_game(p_id);
        return;
    end if;
    if v_game.cancelled_at is null then
        update public.games set cancelled_at = now() where id = p_id;
        perform private.activity_actor(p_id, 'cancelled', v_id);
    end if;
    return query select * from public.game_cards where id = p_id;
end $$;

-- As in 20261125000100. The house account takes the plan back first, so its host is told too and
-- the push says masUNO cancelled it.
create or replace function private.cancel_recurring_game(p_game_id uuid)
returns text language plpgsql security definer set search_path = ''
as $$
declare v_game public.games%rowtype;
begin
    select g.* into v_game from public.games g
    join private.recurring_plan_games l on l.game_id = g.id
    where g.id = p_game_id
    for update of g;
    if not found then return 'Not cancelled: not a weekly open plan'; end if;
    if v_game.cancelled_at is not null then return 'Not cancelled: already cancelled'; end if;
    if v_game.ends_at <= now() then return 'Not cancelled: it has ended'; end if;
    if private.open_plan_house(p_game_id) is not null then
        v_game.host_id := private.open_plan_house(p_game_id);
        update public.rsvps set role = 'player' where event_id = p_game_id and role = 'host';
        update public.games set host_id = v_game.host_id where id = p_game_id;
    end if;
    update public.games set cancelled_at = now() where id = p_game_id;
    perform private.activity_actor(p_game_id, 'cancelled', v_game.host_id);
    return 'Cancelled ' || v_game.title || ' on ' || to_char(v_game.starts_at, 'YYYY-MM-DD HH24:MI TZ');
end $$;

-- 4. Posting, editing and join details ---------------------------------------------------------

-- As in 20261209000000, not counting online open plans toward the 3.
create or replace function public.create_game(
    p_activity_slug text, p_title text, p_starts_at timestamptz, p_duration_minutes integer, p_capacity integer,
    p_notes text, p_place_name text, p_place_address text, p_lat double precision, p_lng double precision,
    p_meet_point text, p_auto_repost boolean,
    p_rotation_rounds integer default null, p_rotation_round_minutes integer default null,
    p_rotation_break_minutes integer default null, p_rotation_group_size integer default null,
    p_is_virtual boolean default null, p_campus_only boolean default null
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
    if (select count(*) from public.games g
        where g.host_id = v_id and g.cancelled_at is null and g.ends_at > now()
          and private.open_plan_house(g.id) is null) >= 3 then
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
                              is_virtual, campus_only)
    values (v_university, v_id, p_activity_slug, private.clean_text(p_title, 40, true), p_starts_at, p_duration_minutes,
            p_starts_at + make_interval(mins => p_duration_minutes), p_capacity, private.clean_text(p_notes, 280),
            v_place_name, v_place_address, v_lat, v_lng, v_meet_point, coalesce(p_auto_repost, true),
            p_rotation_rounds, p_rotation_round_minutes, p_rotation_break_minutes, p_rotation_group_size,
            v_virtual, coalesce(p_campus_only, false))
    returning id into v_game;
    insert into public.rsvps (event_id, user_id, role) values (v_game, v_id, 'host');
    perform private.activity_actor(v_game, 'created', v_id);
    return query select * from public.game_cards where id = v_game;
end $$;

-- As in 20261209000000, but an online open plan's host can only change its notes.
create or replace function public.update_game(
    p_id uuid, p_activity_slug text, p_title text, p_starts_at timestamptz, p_duration_minutes integer, p_capacity integer,
    p_notes text, p_place_name text, p_place_address text, p_lat double precision, p_lng double precision,
    p_meet_point text, p_auto_repost boolean,
    p_rotation_rounds integer default null, p_rotation_round_minutes integer default null,
    p_rotation_break_minutes integer default null, p_rotation_group_size integer default null,
    p_is_virtual boolean default null, p_campus_only boolean default null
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
    if private.open_plan_house(p_id) is not null then
        if (p_activity_slug, private.clean_text(p_title, 40, true), v_starts_at, p_duration_minutes, p_capacity,
            coalesce(p_is_virtual, true), coalesce(p_campus_only, v_game.campus_only),
            p_rotation_rounds, p_rotation_round_minutes, p_rotation_break_minutes, p_rotation_group_size)
           is distinct from
           (v_game.activity_slug, v_game.title, v_game.starts_at, v_game.duration_minutes, v_game.capacity,
            true, v_game.campus_only,
            v_game.rotation_rounds, v_game.rotation_round_minutes, v_game.rotation_break_minutes,
            v_game.rotation_group_size) then
            raise exception 'not_allowed';
        end if;
        update public.games set notes = private.clean_text(p_notes, 280) where id = p_id;
        return query select * from public.game_cards where id = p_id;
        return;
    end if;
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
        campus_only = coalesce(p_campus_only, v_game.campus_only),
        material_change_at = case when v_time_or_place_changed or v_meet_point_changed then now() else material_change_at end,
        reposted_at = case when v_game.going_count = v_game.capacity and p_capacity > v_game.going_count and v_auto_repost
                           then now() else reposted_at end
    where id = p_id;
    if v_rounds_changed then delete from private.rotation_rounds where event_id = p_id; end if;

    if p_campus_only and not v_game.campus_only then perform private.drop_campus_only_alerts(p_id); end if;

    if v_meet_point_changed then perform private.activity_actor(p_id, 'meet_point_updated', v_id); end if;
    if v_time_or_place_changed then perform private.activity_actor(p_id, 'time_or_place_changed', v_id); end if;
    return query select * from public.game_cards where id = p_id;
end $$;

-- As in 20261204000200, plus telling people already going when the first details are added.
create or replace function public.set_join_info(p_game_id uuid, p_info text)
returns text language plpgsql security definer set search_path = ''
as $$
declare
    v_id uuid := private.require_active();
    v_game public.games%rowtype;
    v_info text := private.clean_text(p_info, 200);
    v_old text;
begin
    v_game := private.lock_visible_game(p_game_id, v_id);
    if v_game.host_id <> v_id then raise exception 'not_allowed'; end if;
    if v_game.cancelled_at is not null then raise exception 'cancelled'; end if;
    if v_game.ends_at <= now() then raise exception 'ended'; end if;

    select info into v_old from private.game_join_info where game_id = p_game_id;
    if v_info is not distinct from v_old then return v_info; end if;

    if v_info is null then
        delete from private.game_join_info where game_id = p_game_id;
    else
        insert into private.game_join_info (game_id, info) values (p_game_id, v_info)
        on conflict (game_id) do update set info = excluded.info, updated_at = now();
    end if;

    -- A first code isn't news on a plan nobody else is in; it is once people are waiting for it.
    if v_old is not null or v_game.going_count > 1 then
        update public.games set material_change_at = now() where id = p_game_id;
        perform private.activity_actor(p_game_id, 'meet_point_updated', v_id);
    end if;
    return v_info;
end $$;

-- 5. Deleting an account -----------------------------------------------------------------------

-- As in 20261124000000. Deleting the account deletes the plans it hosts, so an online open plan is
-- handed over first.
create or replace function public.delete_my_account_data(p_user_id uuid)
returns void language plpgsql security definer set search_path = ''
as $$
declare v_game public.games%rowtype;
begin
    if p_user_id is null then raise exception 'invalid_input'; end if;
    for v_game in
        select g.* from public.games g join public.rsvps r on r.event_id = g.id
        where r.user_id = p_user_id and g.ends_at > now()
          and (r.role = 'player' or private.open_plan_house(g.id) is not null)
        for update of g
    loop
        delete from public.rsvps where event_id = v_game.id and user_id = p_user_id;
        update public.games set
            going_count = going_count - 1,
            reposted_at = case when going_count = capacity and cancelled_at is null and auto_repost then now() else reposted_at end
        where id = v_game.id;
        insert into private.game_activity (event_id, kind) values (v_game.id, 'left');
        perform private.assign_open_host(v_game.id);
    end loop;
    update private.game_activity
    set actor_id = null, actor_first_name = null, actor_last_initial = null, actor_grad_year = null
    where actor_id = p_user_id;
    -- The address as the auth hook stored it: lower-cased and trimmed.
    delete from private.signup_requests r
    using auth.users u
    where u.id = p_user_id and r.email = lower(btrim(u.email));
end $$;

-- 6. Metrics -----------------------------------------------------------------------------------

-- As in 20261220002334. An online open plan's host joined it, so they count as a join, and not as
-- someone who posts plans.
create or replace view public.metrics_totals with (security_invoker = true) as
with real_users as (
  select p.* from profiles p join universities u on u.id = p.university_id where not u.is_demo
), real_games as (
  select g.* from games g join universities u on u.id = g.university_id where not u.is_demo
), real_joins as (
  select r.* from rsvps r join real_games g on g.id = r.event_id where r.role = 'player' or private.open_plan_house(r.event_id) is not null
)
select
  (select count(*) from real_users)                                              as signups,
  (select count(*) from real_users where guidelines_accepted_at is not null)     as finished_onboarding,
  (select count(*) from real_users where last_seen_at > now() - interval '7 days') as active_7d,
  (select count(*) from real_games where cancelled_at is null)                   as games_created,
  (select count(*) from real_games where cancelled_at is not null)               as games_cancelled,
  (select count(*) from real_joins)                                              as joins,
  (select count(distinct user_id) from real_joins)                               as unique_joiners,
  (select count(*) from real_games where cancelled_at is null and going_count >= capacity) as games_filled,
  (select count(*) from (select host_id from real_games where cancelled_at is null
     and (private.open_plan_house(id) is null or host_id = private.open_plan_house(id))
     group by host_id having count(*) >= 2) x)                                   as repeat_hosts,
  (select count(*) from reports r where r.reporter_id is null
     or r.reporter_id in (select id from real_users))                            as reports;

create or replace view public.metrics_daily with (security_invoker = true) as
with real_users as (
  select p.* from profiles p join universities u on u.id = p.university_id where not u.is_demo
), real_games as (
  select g.* from games g join universities u on u.id = g.university_id where not u.is_demo
), real_joins as (
  select r.* from rsvps r join real_games g on g.id = r.event_id where r.role = 'player' or private.open_plan_house(r.event_id) is not null
), days as (
  select generate_series(
    coalesce((select min(created_at at time zone 'America/Monterrey')::date from real_users),
             (now() at time zone 'America/Monterrey')::date),
    (now() at time zone 'America/Monterrey')::date, interval '1 day')::date as day
)
select d.day as day_ct,
  (select count(*) from real_users p where (p.created_at at time zone 'America/Monterrey')::date = d.day) as signups,
  (select count(*) from real_users p where (p.guidelines_accepted_at at time zone 'America/Monterrey')::date = d.day) as finished_onboarding,
  (select count(*) from real_games g where g.cancelled_at is null
     and (g.created_at at time zone 'America/Monterrey')::date = d.day) as games_created,
  (select count(*) from real_joins r where (r.joined_at at time zone 'America/Monterrey')::date = d.day) as joins,
  (select count(distinct r.user_id) from real_joins r where (r.joined_at at time zone 'America/Monterrey')::date = d.day) as unique_joiners,
  (select count(*) from reports r where (r.created_at at time zone 'America/Monterrey')::date = d.day
     and (r.reporter_id is null or r.reporter_id in (select id from real_users))) as reports
from days d
order by d.day desc;

-- 7. Access ------------------------------------------------------------------------------------

revoke execute on function private.open_plan_house(uuid), private.assign_open_host(uuid)
    from public, anon, authenticated;
