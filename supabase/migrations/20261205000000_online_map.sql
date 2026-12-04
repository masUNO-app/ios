-- Online view (1.0): online plans leave the real map for a drawn one, grouped by country and then
-- city, so players find lobbies near them and not on a far-away server.
--
-- An online plan is now visible to, and joinable by, every signed-in student in any country, not
-- just the host's region. Blocks still hide it, and the demo campus's online plans stay in its own
-- region (a demo account still sees the real ones). The people in an online plan are seen with it:
-- a student who hosts or joins one in the last two weeks shows by first name, last initial and class
-- year to whoever can see that plan. In-person plans, interest tips and guest browsing don't change.
--
-- Each campus gets a country and a city on the drawing (`online_map_places`), so a new city needs no
-- app release. `game_cards` says which country and city a plan's host is in, so the app can group
-- lobbies and tell when one is far away. Live updates for online plans also go to `online:games`,
-- which every signed-in phone may listen on.
--
-- Compatible with 0.9: it sees an online plan from another region as a Virtual pin at that campus,
-- far off its own map. `game_cards` and `my_profile` only gain columns at the end.

-- 1. Data --------------------------------------------------------------------------------------

-- A country or a city on the Online view's drawing. The drawing is the world from 180°W to 180°E
-- and from 80°N to 60°S, flat (equirectangular): `x` runs west to east and `y` north to south, each
-- 0 to 1. A country's id is its ISO 3166 code in lower case, so the app can name it in your language.
-- `span` is how much of the drawing's width the map shows when it zooms to that country.
create table public.online_map_places (
    id text primary key check (id ~ '^[a-z0-9-]{1,32}$'),
    kind text not null check (kind in ('country', 'city')),
    parent_id text references public.online_map_places(id),
    name text not null check (char_length(name) between 1 and 60),
    x double precision not null check (x between 0 and 1),
    y double precision not null check (y between 0 and 1),
    span double precision check (span > 0 and span <= 1),
    check ((kind = 'country') = (parent_id is null)),
    check (kind = 'city' or span is not null)
);
alter table public.online_map_places enable row level security;
create policy "places are public to students" on public.online_map_places for select to authenticated using (true);
revoke all on public.online_map_places from public, anon, authenticated;
grant select on public.online_map_places to authenticated;

insert into public.online_map_places (id, kind, parent_id, name, x, y, span) values
    ('us', 'country', null, 'United States', 0.2264, 0.2893, 0.18),
    ('mx', 'country', null, 'Mexico', 0.2153, 0.4036, 0.10),
    ('chicagoland', 'city', 'us', 'Chicagoland', 0.2566, 0.2723, null),
    ('monterrey', 'city', 'mx', 'Monterrey', 0.2214, 0.3881, null);

alter table public.universities
    add column country text references public.online_map_places(id),
    add column city text references public.online_map_places(id);
-- As public as the campus's name and region.
grant select (country, city) on public.universities to anon, authenticated;

update public.universities set country = 'mx', city = 'monterrey' where region in ('monterrey', 'demo');
update public.universities set country = 'us', city = 'chicagoland' where region = 'chicagoland';

-- 2. Rules -------------------------------------------------------------------------------------

-- Campuses whose online plans every student sees: all but the demo campus.
create function private.online_campuses()
returns setof uuid language sql stable security definer set search_path = ''
as $$ select id from public.universities where not is_demo $$;

-- Whether a student at campus `p_viewer` may see a plan at campus `p_game`: the same region, or an
-- online plan anywhere but the demo campus.
create function private.sees_game(p_viewer uuid, p_game uuid, p_is_virtual boolean)
returns boolean language sql stable security definer set search_path = ''
as $$
    select private.same_region_campus(p_viewer, p_game)
        or (coalesce(p_is_virtual, false)
            and exists (select 1 from public.universities where id = p_game and not is_demo))
$$;

-- As in 20261204000000, plus anyone in an online plan from the last two weeks (the app's history),
-- since every student can see that plan and who's going.
create or replace function private.same_university(p_user_id uuid, p_other_id uuid)
returns boolean language sql stable security definer set search_path = ''
as $$ select exists (
    select 1 from public.profiles a join public.profiles b on b.id = p_other_id
    where a.id = p_user_id
      and (private.same_region_campus(a.university_id, b.university_id)
           or exists (select 1 from private.house_accounts h where h.user_id = p_other_id)
           or exists (
               select 1 from public.rsvps r
               join public.games g on g.id = r.event_id
               join public.universities u on u.id = g.university_id
               where r.user_id = p_other_id and g.is_virtual and not u.is_demo
                 and g.ends_at > now() - interval '14 days'))
) $$;

drop policy "visible games at own campus" on public.games;
create policy "visible games at own campus" on public.games for select using (
    private.active_viewer()
    and (games.university_id in (select private.my_region_campuses())
         or (games.is_virtual and games.university_id in (select private.online_campuses())))
    and not private.blocked_pair(auth.uid(), host_id)
);

drop policy "game attendees visible" on public.rsvps;
create policy "game attendees visible" on public.rsvps for select using (
    private.active_viewer()
    and exists (select 1 from public.games g
                where g.id = rsvps.event_id
                  and (g.university_id in (select private.my_region_campuses())
                       or (g.is_virtual and g.university_id in (select private.online_campuses()))))
    and not private.blocked_pair(auth.uid(), rsvps.user_id)
);

-- 3. Functions that checked the region ---------------------------------------------------------
-- Each as in 20261204000000_regions, with `private.same_region_campus(…)` now
-- `private.sees_game(…, g.is_virtual)`. Nothing else in them changes.

create or replace function private.lock_visible_game(p_id uuid, p_user_id uuid)
returns public.games language plpgsql security definer set search_path = ''
as $$
declare v_game public.games%rowtype;
begin
    select g.* into v_game
    from public.games g
    join public.profiles viewer on viewer.id = p_user_id and private.sees_game(viewer.university_id, g.university_id, g.is_virtual)
    where g.id = p_id
    for update of g;
    if not found or private.blocked_pair(p_user_id, v_game.host_id) then
        raise exception 'not_found';
    end if;
    return v_game;
end $$;

create or replace function public.import_bookmarks(p_ids uuid[], p_alert_ids uuid[])
returns void language plpgsql security definer set search_path = ''
as $$
declare
    v_id uuid := private.require_active();
    v_ids uuid[] := coalesce(p_ids, '{}'::uuid[]) || coalesce(p_alert_ids, '{}'::uuid[]);
begin
    insert into public.bookmarks (event_id, user_id, notify)
    select g.id, v_id, g.id = any (coalesce(p_alert_ids, '{}'::uuid[]))
    from public.games g
    join public.profiles viewer on viewer.id = v_id and private.sees_game(viewer.university_id, g.university_id, g.is_virtual)
    where g.id = any (v_ids)
      and not private.blocked_pair(v_id, g.host_id)
    on conflict (event_id, user_id) do update
        set notify = public.bookmarks.notify or excluded.notify;
end $$;

create or replace function public.report(p_user_id uuid default null, p_game_id uuid default null, p_reason text default null, p_note text default null)
returns void language plpgsql security definer set search_path = ''
as $$
declare v_id uuid := private.require_active();
begin
    if (p_user_id is null) = (p_game_id is null)
       or p_reason is null or p_reason not in ('harassment', 'inappropriate', 'spam', 'unsafe', 'other')
       or char_length(coalesce(btrim(p_note), '')) > 500 then
        raise exception 'invalid_input';
    end if;
    if p_user_id is not null and (p_user_id = v_id or not private.same_university(v_id, p_user_id)) then
        raise exception 'invalid_input';
    end if;
    if p_game_id is not null and not exists (
        select 1 from public.games g join public.profiles viewer on viewer.id = v_id and private.sees_game(viewer.university_id, g.university_id, g.is_virtual)
        where g.id = p_game_id
    ) then
        raise exception 'invalid_input';
    end if;
    insert into public.reports (reporter_id, user_id, game_id, reason, note)
    values (v_id, p_user_id, p_game_id, p_reason, nullif(btrim(p_note), ''));
end $$;

create or replace function public.send_message(p_game_id uuid, p_body text, p_client_id uuid, p_mentions uuid[] default '{}')
returns setof public.game_messages language plpgsql security definer set search_path = ''
as $$
declare
    v_id uuid := private.require_active();
    v_game public.games%rowtype;
    v_body text;
    v_message uuid;
    v_mentions uuid[];
begin
    if p_client_id is null then raise exception 'invalid_input'; end if;
    select g.* into v_game
    from public.games g
    join public.profiles viewer on viewer.id = v_id and private.sees_game(viewer.university_id, g.university_id, g.is_virtual)
    where g.id = p_game_id;
    if not found or private.blocked_pair(v_id, v_game.host_id) then raise exception 'not_found'; end if;
    if not exists (select 1 from public.rsvps where event_id = p_game_id and user_id = v_id) then
        raise exception 'not_allowed';
    end if;

    select id into v_message from private.chat_messages where sender_id = v_id and client_id = p_client_id;
    if found then
        return query select * from public.game_messages where id = v_message;
        return;
    end if;

    if coalesce((select value from public.app_config where key = 'chat_enabled'), 'false'::jsonb) <> 'true'::jsonb then
        raise exception 'chat_disabled';
    end if;
    if v_game.cancelled_at is not null then raise exception 'cancelled'; end if;
    if v_game.ends_at <= now() - interval '24 hours' then raise exception 'ended'; end if;
    if not exists (select 1 from public.profiles where id = v_id and chat_rules_accepted_at is not null) then
        raise exception 'chat_rules_required';
    end if;
    v_body := private.clean_text(p_body, 1000, true);
    if (select count(*) from private.chat_messages
        where sender_id = v_id and created_at > now() - interval '1 minute') >= 20 then
        raise exception 'rate_limited';
    end if;

    -- Only the first 50 asked for are looked at; the first 10 that pass are kept, in the order asked.
    select coalesce(array_agg(kept.user_id order by kept.position), '{}'::uuid[]) into v_mentions
    from (
        select picked.user_id, picked.position
        from (
            select distinct on (wanted.user_id) wanted.user_id, wanted.position
            from unnest(coalesce(p_mentions, '{}'::uuid[])) with ordinality as wanted(user_id, position)
            join public.rsvps r on r.event_id = p_game_id and r.user_id = wanted.user_id
            where wanted.position <= 50
              and wanted.user_id <> v_id
              and not private.blocked_pair(v_id, wanted.user_id)
              and strpos(v_body, '@' || private.person_label(wanted.user_id)) > 0
            order by wanted.user_id, wanted.position
        ) picked
        order by picked.position
        limit 10
    ) kept;

    insert into private.chat_messages (event_id, sender_id, body, client_id, mentions)
    values (p_game_id, v_id, v_body, p_client_id, v_mentions)
    on conflict (sender_id, client_id) do nothing
    returning id into v_message;
    if v_message is null then
        select id into v_message from private.chat_messages where sender_id = v_id and client_id = p_client_id;
    end if;
    return query select * from public.game_messages where id = v_message;
end $$;

create or replace function public.give_props(p_game_id uuid, p_round integer, p_props jsonb)
returns jsonb language plpgsql security definer set search_path = ''
as $$
declare
    v_id uuid := private.require_active();
    v_game public.games%rowtype;
    v_round integer := coalesce(p_round, -1);
    v_opens timestamptz;
    v_receiver text;
    v_list jsonb;
begin
    select g.* into v_game
    from public.games g join public.profiles me on me.id = v_id and private.sees_game(me.university_id, g.university_id, g.is_virtual)
    where g.id = p_game_id;
    if not found or private.blocked_pair(v_id, v_game.host_id) then raise exception 'not_found'; end if;
    if not private.props_enabled() then raise exception 'props_disabled'; end if;
    v_opens := private.props_window_opens(v_game, v_round);
    if v_opens is null or now() < v_opens or now() >= v_opens + interval '24 hours' then
        raise exception 'props_closed';
    end if;
    if p_props is null or jsonb_typeof(p_props) <> 'object' then raise exception 'invalid_input'; end if;

    for v_receiver, v_list in select key, value from jsonb_each(p_props) loop
        if v_receiver !~ '^[0-9a-fA-F-]{36}$'
           or v_receiver::uuid not in (select private.props_peers(v_id, v_game, v_round))
           or jsonb_typeof(v_list) <> 'array'
           or exists (select 1 from jsonb_array_elements(v_list) e
                      where jsonb_typeof(e) <> 'string'
                         or e #>> '{}' not in ('good_sport', 'on_time', 'team_player', 'made_it_fun')) then
            raise exception 'invalid_input';
        end if;
        delete from private.props
        where giver_id = v_id and receiver_id = v_receiver::uuid and event_id = p_game_id and round = v_round;
        insert into private.props (giver_id, receiver_id, event_id, round, prop)
        select distinct v_id, v_receiver::uuid, p_game_id, v_round, e
        from jsonb_array_elements_text(v_list) e;
    end loop;

    return jsonb_build_object('sent', (
        select count(*) from private.props
        where giver_id = v_id and event_id = p_game_id and round = v_round));
end $$;

create or replace function public.props_to_give(p_game_id uuid, p_round integer default null)
returns jsonb language plpgsql stable security definer set search_path = ''
as $$
declare
    v_id uuid := private.require_active();
    v_game public.games%rowtype;
    v_round integer := coalesce(p_round, -1);
    v_opens timestamptz;
    v_open boolean;
begin
    select g.* into v_game
    from public.games g join public.profiles me on me.id = v_id and private.sees_game(me.university_id, g.university_id, g.is_virtual)
    where g.id = p_game_id;
    if not found or private.blocked_pair(v_id, v_game.host_id) then raise exception 'not_found'; end if;

    v_opens := private.props_window_opens(v_game, v_round);
    v_open := private.props_enabled() and v_opens is not null
              and now() >= v_opens and now() < v_opens + interval '24 hours';
    return jsonb_build_object(
        'open', v_open,
        'opens_at', v_opens,
        'closes_at', v_opens + interval '24 hours',
        'people', case when not v_open then '[]'::jsonb else coalesce((
            select jsonb_agg(jsonb_build_object(
                'id', p.id, 'first_name', p.first_name, 'last_initial', p.last_initial, 'grad_year', p.grad_year,
                'is_host', p.id = v_game.host_id,
                'played_before', (
                    select count(*) from public.games other
                    join public.rsvps a on a.event_id = other.id and a.user_id = v_id
                    join public.rsvps b on b.event_id = other.id and b.user_id = p.id
                    where other.id <> v_game.id and other.cancelled_at is null and other.ends_at <= now()),
                'sent', coalesce((
                    select jsonb_agg(s.prop order by s.prop) from private.props s
                    where s.giver_id = v_id and s.receiver_id = p.id and s.event_id = v_game.id and s.round = v_round),
                    '[]'::jsonb)
            ) order by p.id = v_game.host_id desc, p.first_name, p.id)
            from public.profiles p
            where p.id in (select private.props_peers(v_id, v_game, v_round))), '[]'::jsonb)
        end
    );
end $$;

-- 4. Live updates ------------------------------------------------------------------------------

-- `online:games` for anyone signed in with a profile who isn't banned; null otherwise. Only for the
-- Realtime policy below.
create function private.my_online_games_topic()
returns text language sql stable security definer set search_path = ''
as $$
    select 'online:games' from public.profiles where id = auth.uid() and banned_at is null
$$;

-- As in 20261204000000, and to `online:games` too when one of the games is an online plan every
-- student sees. A plan that stops being online isn't sent there; phones elsewhere drop it on their
-- next read.
create or replace function private.send_game_changes(p_university uuid, p_ids uuid[])
returns void language sql set search_path = ''
as $$
    select realtime.send(
        case when cardinality(p_ids) <= 50 then jsonb_build_object('ids', to_jsonb(p_ids)) else '{}'::jsonb end,
        'changed', 'campus:' || p_university::text || ':games', true
    );
    select realtime.send(
        case when cardinality(p_ids) <= 50 then jsonb_build_object('ids', to_jsonb(p_ids)) else '{}'::jsonb end,
        'changed', 'region:' || u.region || ':games', true
    )
    from public.universities u where u.id = p_university;
    select realtime.send(
        case when cardinality(p_ids) <= 50 then jsonb_build_object('ids', to_jsonb(p_ids)) else '{}'::jsonb end,
        'changed', 'online:games', true
    )
    where exists (
        select 1 from public.games g join public.universities u on u.id = g.university_id
        where g.id = any (p_ids) and g.is_virtual and not u.is_demo
    );
$$;

do $$
begin
    if to_regclass('realtime.messages') is null then
        raise warning 'realtime.messages is missing: games channel policy not replaced';
        return;
    end if;
    execute 'drop policy if exists "campus members receive game changes" on realtime.messages';
    execute $policy$
        create policy "campus members receive game changes" on realtime.messages
        for select to authenticated using (
            extension = 'broadcast'
            and (select realtime.topic()) in ((select private.my_campus_games_topic()),
                                              (select private.my_region_games_topic()),
                                              (select private.my_online_games_topic()))
        )
    $policy$;
end $$;

-- 5. Views -------------------------------------------------------------------------------------

-- As in 20261204000000, with the host campus's country and city at the end.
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
       campus.country as host_country, campus.city as host_city
from public.games g
join public.profiles host on host.id = g.host_id
left join public.universities campus on campus.id = g.university_id
left join public.rsvps mine on mine.event_id = g.id and mine.user_id = (select auth.uid());

-- As in 20261204000000, with the campus's country and city at the end: the Online view opens on
-- your country.
create or replace view public.my_profile
with (security_invoker = false) as
select p.id, p.first_name, p.last_name, p.grad_year, p.university_id, u.name as university_name,
       u.short_name as university_short_name, u.email_domain as university_email_domain,
       u.center_lat, u.center_lng, p.interests, p.guidelines_accepted_at, p.banned_at,
       p.chat_rules_accepted_at, p.is_beta_tester, u.region as university_region,
       u.country as university_country, u.city as university_city
from public.profiles p join public.universities u on u.id = p.university_id
where p.id = auth.uid();

-- 6. Access ------------------------------------------------------------------------------------

revoke execute on function private.online_campuses(), private.sees_game(uuid, uuid, boolean),
    private.my_online_games_topic() from public, anon;
-- The policies call these as the signed-in person, like private.my_region_campuses().
grant execute on function private.online_campuses(), private.sees_game(uuid, uuid, boolean),
    private.my_online_games_topic() to authenticated;
