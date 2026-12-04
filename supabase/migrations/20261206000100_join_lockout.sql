-- Join lockout (docs/FULL_PLANS_AND_JOIN_LOCKOUT.md, part 2). Someone who keeps joining plans and
-- leaving them right away ("cheesing") gets locked out of joining for a while, longer each time,
-- like a phone after too many wrong passcodes. Every join pings the host, so this also stops the
-- notification spam.
--
-- A strike is leaving a plan less than 2 hours after joining it, unless the plan was cancelled or
-- the host changed its time or place since you joined. The first 3 strikes in a rolling 24 hours
-- are free; then 5 minutes, 15 minutes, 1 hour, and 24 hours from the 7th on. 24 hours with no
-- strike resets the count. Only joining is locked: leaving, hosting, chat, bookmarks and spot
-- alerts all still work, so nobody is ever stuck in a plan.

-- 1. Strikes ------------------------------------------------------------------------------------

-- One row per person who has ever struck out. In the private schema, so the API can't reach it;
-- people see their own lock through my_profile.
create table private.join_strikes (
    user_id uuid primary key references public.profiles(id) on delete cascade,
    strikes integer not null default 0,
    last_strike_at timestamptz,
    locked_until timestamptz
);
alter table private.join_strikes enable row level security;

-- How long the nth strike in a row locks joining for. Zero for the free ones.
create function private.join_lockout(p_strikes integer)
returns interval language sql immutable set search_path = ''
as $$
    select case
        when p_strikes <= 3 then interval '0'
        when p_strikes = 4 then interval '5 minutes'
        when p_strikes = 5 then interval '15 minutes'
        when p_strikes = 6 then interval '1 hour'
        else interval '24 hours'
    end
$$;

-- Adds a strike: the count starts over after 24 hours without one. Past the free ones, joining is
-- locked from now (never shortening a lock already running).
create function private.add_join_strike(p_user uuid)
returns void language plpgsql security definer set search_path = ''
as $$
declare v_strikes integer;
begin
    insert into private.join_strikes as s (user_id, strikes, last_strike_at)
    values (p_user, 1, now())
    on conflict (user_id) do update set
        strikes = case when s.last_strike_at > now() - interval '24 hours' then s.strikes + 1 else 1 end,
        last_strike_at = now()
    returning strikes into v_strikes;

    if v_strikes > 3 then
        update private.join_strikes
        set locked_until = greatest(coalesce(locked_until, now()), now() + private.join_lockout(v_strikes))
        where user_id = p_user;
    end if;
end $$;

-- 2. Join and leave -------------------------------------------------------------------------------

-- As in 20261119000000, plus join_locked while a lockout runs. Asking again for a plan you're
-- already in still answers with it, so a retry never shows the lock by mistake.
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

-- As in 20261109000000, plus a strike for leaving within 2 hours of joining, unless the plan was
-- cancelled or the host changed its time or place since you joined.
create or replace function public.leave_game(p_id uuid)
returns setof public.game_cards language plpgsql security definer set search_path = ''
as $$
declare v_id uuid := private.require_active(); v_game public.games%rowtype; v_joined timestamptz;
begin
    v_game := private.lock_visible_game(p_id, v_id);
    if v_game.host_id = v_id then raise exception 'not_allowed'; end if;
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

-- 3. Your own lock ---------------------------------------------------------------------------------

-- As in 20261205000000, with the lockout at the end: when joining opens again (null if it isn't
-- locked) and the strikes in the last 24 hours, so the app can warn before a leave that would lock.
create or replace view public.my_profile
with (security_invoker = false) as
select p.id, p.first_name, p.last_name, p.grad_year, p.university_id, u.name as university_name,
       u.short_name as university_short_name, u.email_domain as university_email_domain,
       u.center_lat, u.center_lng, p.interests, p.guidelines_accepted_at, p.banned_at,
       p.chat_rules_accepted_at, p.is_beta_tester, u.region as university_region,
       u.country as university_country, u.city as university_city,
       case when s.locked_until > now() then s.locked_until end as join_locked_until,
       case when s.last_strike_at > now() - interval '24 hours' then s.strikes else 0 end as join_strikes
from public.profiles p
join public.universities u on u.id = p.university_id
left join private.join_strikes s on s.user_id = p.id
where p.id = auth.uid();

-- 4. Access ---------------------------------------------------------------------------------------

revoke execute on function private.join_lockout(integer), private.add_join_strike(uuid) from public, anon, authenticated;
revoke all on private.join_strikes from public, anon, authenticated;
