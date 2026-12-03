-- Regions (1.0, esports): a plan is open to every student in the host's region, not just the host's
-- campus, so IIT, DePaul and UIC students see and join each other's plans as "Chicagoland".
--
-- `games.university_id` still means the host's campus: that's where a virtual plan is pinned, what
-- guests browse (`guest_games` stays per campus) and the school a card names. What changes is who
-- may see, join, chat in, bookmark, report and give props in it: anyone whose campus is in the same
-- region. Profiles follow, since `game_cards` and `game_attendees` join them: a student sees the
-- names (first name, last initial, class year) of students in their region, and everyone sees the
-- house account "masUNO", which hosts weekly plans at every campus.
--
-- Kept per campus on purpose: guest browsing, the props leaderboard and win-back pushes. Interest
-- tips go region-wide only for virtual plans, so nobody is pushed about a pickup game across town.
--
-- Compatible with 0.9: every campus gets `monterrey` unless listed below, and Tec is alone in it, so
-- a 0.9 phone sees exactly what it did. Live updates go to both `campus:<id>:games` (0.9) and
-- `region:<region>:games` (1.0); drop the campus send once `min_supported_version` is 1.0.
-- `game_cards`, `my_profile` and `university_lookup` only gain columns at the end.

-- 1. Data --------------------------------------------------------------------------------------

alter table public.universities
    add column region text not null default 'monterrey' check (region ~ '^[a-z0-9-]{1,32}$');
create index universities_region_idx on public.universities (region);
-- Clients read campuses column by column (20261109000000); the region is as public as the name.
grant select (region) on public.universities to anon, authenticated;

update public.universities set region = 'demo' where is_demo;
update public.universities set region = 'chicagoland' where email_domain = 'hawk.illinoistech.edu';

-- As in 20261107000000, with `region` at the end, so the app can say which schools share a map.
create or replace view public.university_lookup
with (security_invoker = true) as
select id, name, short_name, email_domain, sso_provider, tenant_id, signup_enabled, center_lat, center_lng,
       region
from public.universities where not is_demo;

-- As in 20261114000000, with the campus's region at the end: the app listens on its region's games.
create or replace view public.my_profile
with (security_invoker = false) as
select p.id, p.first_name, p.last_name, p.grad_year, p.university_id, u.name as university_name,
       u.short_name as university_short_name, u.email_domain as university_email_domain,
       u.center_lat, u.center_lng, p.interests, p.guidelines_accepted_at, p.banned_at,
       p.chat_rules_accepted_at, p.is_beta_tester, u.region as university_region
from public.profiles p join public.universities u on u.id = p.university_id
where p.id = auth.uid();

-- 2. Rules -------------------------------------------------------------------------------------

-- Whether two campuses share a region. The same campus always does, so Tec never needs a lookup.
create function private.same_region_campus(p_a uuid, p_b uuid)
returns boolean language sql stable security definer set search_path = ''
as $$
    select p_a = p_b or exists (
        select 1 from public.universities a join public.universities b on b.id = p_b
        where a.id = p_a and a.region = b.region
    )
$$;

-- The campuses in the signed-in person's region, their own included. Empty without a profile.
-- For the policies below, where `in (select …)` is planned once per query, not once per row.
create function private.my_region_campuses()
returns setof uuid language sql stable security definer set search_path = ''
as $$
    select u.id
    from public.profiles p
    join public.universities mine on mine.id = p.university_id
    join public.universities u on u.region = mine.region
    where p.id = auth.uid()
$$;

-- The name stays (the profiles policy, `report` and `prop_counts` call it), but it now means
-- "may see each other": same region, or the other is the house account.
create or replace function private.same_university(p_user_id uuid, p_other_id uuid)
returns boolean language sql stable security definer set search_path = ''
as $$ select exists (
    select 1 from public.profiles a join public.profiles b on b.id = p_other_id
    where a.id = p_user_id
      and (private.same_region_campus(a.university_id, b.university_id)
           or exists (select 1 from private.house_accounts h where h.user_id = p_other_id))
) $$;

drop policy "visible games at own campus" on public.games;
create policy "visible games at own campus" on public.games for select using (
    private.active_viewer()
    and games.university_id in (select private.my_region_campuses())
    and not private.blocked_pair(auth.uid(), host_id)
);

drop policy "game attendees visible" on public.rsvps;
create policy "game attendees visible" on public.rsvps for select using (
    private.active_viewer()
    and exists (select 1 from public.games g
                where g.id = rsvps.event_id and g.university_id in (select private.my_region_campuses()))
    and not private.blocked_pair(auth.uid(), rsvps.user_id)
);

-- 3. Functions that checked the campus ---------------------------------------------------------
-- Each as in its latest migration, with `viewer.university_id = g.university_id` (or `me.`) now
-- `private.same_region_campus(…)`. Nothing else in them changes.

-- As in 20261109000000_review_fixes.
create or replace function private.lock_visible_game(p_id uuid, p_user_id uuid)
returns public.games language plpgsql security definer set search_path = ''
as $$
declare v_game public.games%rowtype;
begin
    select g.* into v_game
    from public.games g
    join public.profiles viewer on viewer.id = p_user_id and private.same_region_campus(viewer.university_id, g.university_id)
    where g.id = p_id
    for update of g;
    if not found or private.blocked_pair(p_user_id, v_game.host_id) then
        raise exception 'not_found';
    end if;
    return v_game;
end $$;

-- As in 20261116000000_notifications.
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
    join public.profiles viewer on viewer.id = v_id and private.same_region_campus(viewer.university_id, g.university_id)
    where g.id = any (v_ids)
      and not private.blocked_pair(v_id, g.host_id)
    on conflict (event_id, user_id) do update
        set notify = public.bookmarks.notify or excluded.notify;
end $$;

-- As in 20261109000000_review_fixes.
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
        select 1 from public.games g join public.profiles viewer on viewer.id = v_id and private.same_region_campus(viewer.university_id, g.university_id)
        where g.id = p_game_id
    ) then
        raise exception 'invalid_input';
    end if;
    insert into public.reports (reporter_id, user_id, game_id, reason, note)
    values (v_id, p_user_id, p_game_id, p_reason, nullif(btrim(p_note), ''));
end $$;

-- As in 20261123000000_chat_mentions.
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
    join public.profiles viewer on viewer.id = v_id and private.same_region_campus(viewer.university_id, g.university_id)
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

-- As in 20261127000000_props.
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
    from public.games g join public.profiles me on me.id = v_id and private.same_region_campus(me.university_id, g.university_id)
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

-- As in 20261127000000_props.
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
    from public.games g join public.profiles me on me.id = v_id and private.same_region_campus(me.university_id, g.university_id)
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

-- As in 20261122000000_notification_order_and_latency, with interest tips for a virtual plan going
-- to the whole region. An in-person plan still tips only its own campus.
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
                   or (v_game.is_virtual and private.same_region_campus(p.university_id, v_game.university_id)))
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

-- 4. Live updates ------------------------------------------------------------------------------

-- The signed-in person's region topic, `region:<region>:games`; null when signed out, without a
-- profile, or banned. Only for the Realtime policy below, like private.my_campus_games_topic().
create function private.my_region_games_topic()
returns text language sql stable security definer set search_path = ''
as $$
    select 'region:' || u.region || ':games'
    from public.profiles p join public.universities u on u.id = p.university_id
    where p.id = auth.uid() and p.banned_at is null
$$;

-- As in 20261116000100, sent to the region as well. 0.9 listens on the campus topic, 1.0 on the region.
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
$$;

-- As in 20261121000000, sent to the region as well.
create or replace function private.broadcast_block_change(p_first uuid, p_second uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare v_campus uuid; v_region text;
begin
    for v_campus, v_region in
        select distinct p.university_id, u.region
        from public.profiles p join public.universities u on u.id = p.university_id
        where p.id in (p_first, p_second)
    loop
        perform realtime.send('{}'::jsonb,'changed','campus:' || v_campus::text || ':games',true);
        perform realtime.send('{}'::jsonb,'changed','region:' || v_region || ':games',true);
    end loop;
exception when others then
    raise warning 'block visibility broadcast failed: %', sqlerrm;
end $$;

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
                                              (select private.my_region_games_topic()))
        )
    $policy$;
end $$;

-- 5. Cards -------------------------------------------------------------------------------------

-- As in 20261130000300, with the host campus's short name at the end ("IIT · Valorant").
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
       campus.short_name as host_school
from public.games g
join public.profiles host on host.id = g.host_id
left join public.universities campus on campus.id = g.university_id
left join public.rsvps mine on mine.event_id = g.id and mine.user_id = (select auth.uid());

-- 6. Access ------------------------------------------------------------------------------------

revoke execute on function private.same_region_campus(uuid, uuid), private.my_region_campuses(),
    private.my_region_games_topic() from public, anon;
-- The policies call these as the signed-in person. Later migrations that run `revoke execute on all
-- functions in schema private` must grant them again, as with private.my_campus_games_topic().
grant execute on function private.same_region_campus(uuid, uuid), private.my_region_campuses(),
    private.my_region_games_topic() to authenticated;
