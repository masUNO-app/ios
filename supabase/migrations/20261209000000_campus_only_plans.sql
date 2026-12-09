-- Campus-only plans (1.1): a host can keep a plan to students at their own campus. Everyone on the
-- map still sees it, marked with the school, but only students whose campus is the plan's campus
-- (`games.university_id`, the host's) can join. Someone already going stays if the host turns it
-- on later; it only stops new joins. Interest tips for a campus-only online plan stay on campus,
-- and nobody who can't join is pushed that a spot opened or that a saved plan starts soon.
--
-- Compatible with 1.0: a 1.0 phone sees a campus-only plan as an ordinary one. Its "Count me in"
-- gets `not_allowed` ("You can't do that on this plan."), a code 1.0 already explains, rather than
-- a new one it would show as "Something went wrong". `create_game` and `update_game` gain
-- `p_campus_only` with a null default, so a 1.0 call matches the new functions; null keeps an
-- edited plan as it was. `game_cards` only gains columns at the end, which 1.0 ignores. A 1.0 phone
-- at another campus can still save one and turn on its spot alert; the alert just never fires.

-- 1. Data --------------------------------------------------------------------------------------

alter table public.games add column campus_only boolean not null default false;
alter table private.recurring_plans add column campus_only boolean not null default false;

-- Whether `p_user` may join a plan: not campus-only, or their campus is the plan's.
create function private.campus_allows(p_user uuid, p_game public.games)
returns boolean language sql stable security definer set search_path = ''
as $$
    select not p_game.campus_only
        or p_game.university_id is not distinct from (select university_id from public.profiles where id = p_user)
$$;

-- 2. Cards -------------------------------------------------------------------------------------

-- As in 20261205000000, with the host's campus and whether only it can join at the end, so the
-- app can tell before you tap that you can't join, and filter to plans from your own campus.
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
       g.is_virtual,
       campus.short_name as host_school,
       campus.country as host_country, campus.city as host_city,
       g.university_id as host_campus_id, g.campus_only
from public.games g
join public.profiles host on host.id = g.host_id
left join public.universities campus on campus.id = g.university_id
left join public.rsvps mine on mine.event_id = g.id and mine.user_id = (select auth.uid());

-- 3. Joining -----------------------------------------------------------------------------------

-- As in 20261206000100, plus not_allowed for a campus-only plan at another campus. After the
-- "already in" check, so someone who joined before the host turned it on can still retry.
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
    return query select * from public.game_cards where id = p_id;
end $$;

-- 4. Posting and editing -----------------------------------------------------------------------

-- As in 20261130000300: a new parameter means dropping the old function, or PostgREST couldn't
-- tell which one a call means.
drop function public.create_game(text, text, timestamptz, integer, integer, text, text, text,
    double precision, double precision, text, boolean, integer, integer, integer, integer, boolean);
drop function public.update_game(uuid, text, text, timestamptz, integer, integer, text, text, text,
    double precision, double precision, text, boolean, integer, integer, integer, integer, boolean);

-- As in 20261130000300, plus `p_campus_only`: true keeps joining to the host's campus.
create function public.create_game(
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

-- As in 20261201000000, plus `p_campus_only`: null (a 1.0 build) keeps what the plan was. Turning
-- it on or off tells no one, and nobody already going is removed.
create function public.update_game(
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

-- 5. Interest tips -----------------------------------------------------------------------------

-- As in 20261204000000, with a campus-only online plan tipping only its own campus, like an
-- in-person one: nobody is pushed about a plan they can't join.
create or replace function private.notify_on_activity()
returns trigger language plpgsql security definer set search_path = ''
as $$
declare
    v_game public.games%rowtype;
    v_name text;
    v_member record;
    v_payload jsonb;
begin
    select * into v_game from public.games where id = new.event_id;
    if not found then return new; end if;
    v_name := private.notification_names(new.actor_first_name, new.actor_last_initial::text);

    if new.kind = 'cancelled' then
        update private.notification_outbox set dropped = 'cancelled'
        where event_id = new.event_id and sent_at is null and dropped is null
          and kind in ('reminder', 'game_changed', 'interest_match', 'spot_open', 'saved_soon',
                       'host_update', 'game_full', 'chat_message');
        for v_member in
            select user_id from public.rsvps
            where event_id = new.event_id and role <> 'host' and user_id is distinct from new.actor_id
        loop
            perform private.enqueue_notification(
                v_member.user_id, 'game_cancelled', new.event_id,
                jsonb_build_object('actor_id', new.actor_id),
                'cancelled:' || new.event_id::text || ':' || v_member.user_id::text,
                'game:' || new.event_id::text, now(), v_game.starts_at, true, 'keep'
            );
        end loop;
    elsif new.kind in ('time_or_place_changed', 'meet_point_updated') then
        for v_member in
            select user_id from public.rsvps
            where event_id = new.event_id and user_id is distinct from new.actor_id
        loop
            perform private.enqueue_notification(
                v_member.user_id, 'game_changed', new.event_id,
                jsonb_build_object('actor_id', new.actor_id),
                'changed:' || new.event_id::text || ':' || v_member.user_id::text,
                'game:' || new.event_id::text, now() + interval '10 seconds', v_game.starts_at, false, 'keep'
            );
        end loop;
    elsif new.kind in ('joined', 'left') and new.actor_id is not null and new.actor_id <> v_game.host_id then
        -- A pending full alert becomes obsolete as soon as someone frees a spot.
        if new.kind = 'left' then
            update private.notification_outbox set dropped = 'stale'
            where event_id = new.event_id and kind = 'game_full'
              and sent_at is null and dropped is null;
        end if;
        if new.kind = 'joined' and v_game.going_count >= v_game.capacity then
            update private.notification_outbox set dropped = 'replaced'
            where merge_key = 'host:' || new.event_id::text and sent_at is null and dropped is null;
            perform private.enqueue_notification(
                v_game.host_id, 'game_full', new.event_id,
                jsonb_build_object('actor_id', new.actor_id, 'going', v_game.going_count, 'capacity', v_game.capacity),
                'full:' || new.event_id::text, 'game:' || new.event_id::text,
                now(), v_game.starts_at, false, 'keep'
            );
        else
            v_payload := jsonb_build_object(
                'actor_id', new.actor_id,
                'roster_changes', jsonb_build_object(new.actor_id::text,
                    jsonb_build_object('name', v_name, 'action', new.kind)),
                'joined', case when new.kind = 'joined' then jsonb_build_array(v_name) else '[]'::jsonb end,
                'left', case when new.kind = 'left' then jsonb_build_array(v_name) else '[]'::jsonb end,
                'spots_left', v_game.capacity - v_game.going_count,
                'capacity', v_game.capacity
            );
            perform private.enqueue_notification(
                v_game.host_id, 'host_update', new.event_id, v_payload,
                'host:' || new.event_id::text, 'game:' || new.event_id::text,
                now() + interval '10 seconds', v_game.starts_at, false, 'keep'
            );
        end if;
    elsif new.kind = 'created' then
        for v_member in
            select p.id as user_id
            from public.profiles p
            where (p.university_id = v_game.university_id
                   or (v_game.is_virtual and not v_game.campus_only
                       and private.same_region_campus(p.university_id, v_game.university_id)))
              and p.id <> v_game.host_id
              and p.banned_at is null
              and v_game.activity_slug = any (p.interests)
              and not private.blocked_pair(p.id, v_game.host_id)
        loop
            perform private.enqueue_notification(
                v_member.user_id, 'interest_match', new.event_id,
                jsonb_build_object('actor_id', v_game.host_id),
                'interest:' || new.event_id::text || ':' || v_member.user_id::text,
                'game:' || new.event_id::text, now() + interval '10 seconds', v_game.starts_at, true, 'keep'
            );
        end loop;
    end if;
    return new;
exception when others then
    raise warning 'notification enqueue failed for activity %: %', new.id, sqlerrm;
    return new;
end $$;

-- 6. Weekly plans --------------------------------------------------------------------------------

-- As in 20261204000100, copying `campus_only`, so the team can keep a weekly plan to one campus.
create or replace function private.post_recurring_plans(p_now timestamptz default now())
returns integer language plpgsql security definer set search_path = ''
as $$
declare
    v_plan record;
    v_start timestamptz;
    v_game uuid;
    v_posted integer := 0;
begin
    -- One run at a time, so a slow run and the next tick can't both post the same week.
    perform pg_advisory_xact_lock(hashtext('private.post_recurring_plans'));

    delete from public.games g
    using private.recurring_plan_games l
    where l.game_id = g.id and g.going_count = 0 and g.ends_at < p_now - interval '1 day';

    for v_plan in
        select p.*, u.timezone, u.center_lat, u.center_lng
        from private.recurring_plans p
        join public.universities u on u.id = p.university_id
        join public.activities a on a.slug = p.activity_slug and a.active
        where p.active
          and not exists (
              select 1 from private.recurring_plan_games l
              join public.games g on g.id = l.game_id
              where l.plan_id = p.id and g.cancelled_at is null and g.ends_at > p_now
          )
        order by p.created_at
    loop
        v_start := private.next_recurring_start(v_plan.weekday, v_plan.local_time, v_plan.timezone, p_now);
        -- A week that was posted and cancelled (a holiday) isn't posted again: take the one after.
        while exists (select 1 from private.recurring_plan_games where plan_id = v_plan.id and starts_at = v_start) loop
            v_start := private.next_recurring_start(v_plan.weekday, v_plan.local_time, v_plan.timezone, v_start);
        end loop;

        insert into public.games (university_id, host_id, activity_slug, title, starts_at, duration_minutes, ends_at,
                                  capacity, going_count, notes, place_name, place_address, lat, lng, meet_point,
                                  auto_repost, rotation_rounds, rotation_round_minutes, rotation_break_minutes,
                                  rotation_group_size, is_virtual, campus_only)
        values (v_plan.university_id, v_plan.host_id, v_plan.activity_slug, btrim(v_plan.title), v_start,
                v_plan.duration_minutes, v_start + make_interval(mins => v_plan.duration_minutes), v_plan.capacity, 0,
                nullif(btrim(v_plan.notes), ''),
                case when v_plan.is_virtual then 'Virtual' else btrim(v_plan.place_name) end,
                case when v_plan.is_virtual then 'Online' else btrim(v_plan.place_address) end,
                case when v_plan.is_virtual then v_plan.center_lat else v_plan.lat end,
                case when v_plan.is_virtual then v_plan.center_lng else v_plan.lng end,
                case when v_plan.is_virtual then null else nullif(btrim(v_plan.meet_point), '') end,
                true, v_plan.rotation_rounds, v_plan.rotation_round_minutes, v_plan.rotation_break_minutes,
                v_plan.rotation_group_size, v_plan.is_virtual, v_plan.campus_only)
        returning id into v_game;

        insert into private.recurring_plan_games (plan_id, starts_at, game_id) values (v_plan.id, v_start, v_game);
        -- "created" is what tells people with that sport in their interests (interest_match).
        perform private.activity_actor(v_game, 'created', v_plan.host_id);
        v_posted := v_posted + 1;
    end loop;
    return v_posted;
end $$;

-- 7. Alerts for people who can't join -------------------------------------------------------------

-- "A spot opened" and "starting soon" for a saved plan only matter if you can join it. These are
-- dropped as they're queued, so a 1.0 phone that saved a campus-only plan elsewhere is never pushed
-- to a plan that answers not_allowed. Someone already going is never affected.
create function private.drop_alert_if_campus_only()
returns trigger language plpgsql security definer set search_path = ''
as $$
declare v_game public.games%rowtype;
begin
    if new.kind in ('spot_open', 'saved_soon') and new.event_id is not null and new.dropped is null then
        select * into v_game from public.games where id = new.event_id;
        if found and not private.campus_allows(new.user_id, v_game)
           and not exists (select 1 from public.rsvps where event_id = new.event_id and user_id = new.user_id) then
            new.dropped := 'campus_only';
        end if;
    end if;
    return new;
end $$;

create trigger notification_outbox_campus_only
before insert on private.notification_outbox
for each row execute function private.drop_alert_if_campus_only();

-- The same for alerts already queued when a host makes a plan campus-only (`update_game`).
create function private.drop_campus_only_alerts(p_game uuid)
returns void language sql security definer set search_path = ''
as $$
    update private.notification_outbox o set dropped = 'campus_only'
    from public.games g
    where g.id = p_game and o.event_id = p_game
      and o.kind in ('spot_open', 'saved_soon') and o.sent_at is null and o.dropped is null
      and not private.campus_allows(o.user_id, g)
      and not exists (select 1 from public.rsvps r where r.event_id = p_game and r.user_id = o.user_id)
$$;

-- 8. Access ------------------------------------------------------------------------------------

revoke execute on function private.campus_allows(uuid, public.games), private.drop_alert_if_campus_only(),
    private.drop_campus_only_alerts(uuid) from public, anon, authenticated;

revoke execute on function
    public.create_game(text, text, timestamptz, integer, integer, text, text, text, double precision,
                       double precision, text, boolean, integer, integer, integer, integer, boolean, boolean),
    public.update_game(uuid, text, text, timestamptz, integer, integer, text, text, text, double precision,
                       double precision, text, boolean, integer, integer, integer, integer, boolean, boolean)
    from public, anon;
grant execute on function
    public.create_game(text, text, timestamptz, integer, integer, text, text, text, double precision,
                       double precision, text, boolean, integer, integer, integer, integer, boolean, boolean),
    public.update_game(uuid, text, text, timestamptz, integer, integer, text, text, text, double precision,
                       double precision, text, boolean, integer, integer, integer, integer, boolean, boolean)
    to authenticated;
