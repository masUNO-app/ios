-- 1.2: reactions, read receipts, "active now" / "last active", GIFs and chat flair.
-- Compatible with 1.0 and 1.1: game_messages, game_attendees and my_profile only gain columns at the
-- end, send_message's new p_gif defaults to null, and the new Realtime events are ones they ignore.
-- A GIF's text ("GIF · Happy dance") is what they and the push show for it.

-- 1. Flair: one short tag, shown beside the person's real name everywhere ---------------------------

alter table public.profiles add column flair text check (char_length(flair) between 1 and 20);
grant select (flair) on public.profiles to authenticated;

-- Sets the caller's flair; null or blank removes it. Runs of spaces and line breaks become one space.
-- Returns what was saved. Raises invalid_text for over 20 characters, anything clean_text refuses, or
-- invisible or direction-changing characters, and flair_reserved for a word that could pass for
-- staff or a host.
create function public.set_flair(p_flair text)
returns text language plpgsql security definer set search_path = ''
as $$
declare
    v_id uuid := private.require_active();
    v_flair text := private.clean_text(regexp_replace(p_flair, '\s+', ' ', 'g'), 20);
begin
    -- U+200D stays allowed: it joins emoji.
    if v_flair ~ '[\u0001-\u001F\u007F-\u009F\u061C\u200B\u200C\u200E\u200F\u2028-\u202E\u2060-\u2069\uFEFF]' then
        raise exception 'invalid_text';
    end if;
    if lower(extensions.unaccent(v_flair)) ~
          '(masuno|\m(mas uno|admin|administrators?|administrador(es|a)?|mods?|moderators?|moderador(es|a)?|staff|hosts?|anfitrion(a|es)?|organi[sz]ers?|organizador(es|a)?|official|oficial(es)?|support|soporte)\M)' then
        raise exception 'flair_reserved';
    end if;
    update public.profiles set flair = v_flair, updated_at = now() where id = v_id;
    if not found then raise exception 'not_found'; end if;
    return v_flair;
end $$;

-- As in 20261114000000, plus the flair.
create or replace view public.game_attendees
with (security_invoker = true) as
select r.event_id, p.id as user_id, p.first_name, p.last_initial, p.grad_year, r.role, r.joined_at,
       p.is_beta_tester, p.flair
from public.rsvps r join public.profiles p on p.id = r.user_id
where not private.blocked_pair(auth.uid(), r.user_id);

-- 2. Read receipts and last active, behind one switch -----------------------------------------------

-- One row per person who has opened 1.2, which is where the switch is. No row shares nothing, so
-- nobody on an older build is seen without a way to turn it off.
-- `shares` off also hides everyone else's from them (chat_members). Clients can't read this table.
create table private.presence (
    user_id uuid primary key references public.profiles(id) on delete cascade,
    last_active_at timestamptz,
    shares boolean not null default true
);
alter table private.presence enable row level security;
revoke all on private.presence from public, anon, authenticated;

-- When each member last read a chat with sharing on. last_read_at still counts everyone's unread.
alter table private.chat_reads add column shared_read_at timestamptz;

create function private.shares_activity(p_user uuid)
returns boolean language sql stable security definer set search_path = ''
as $$
    select coalesce((select shares from private.presence where user_id = p_user), false)
$$;

-- The app calls this while it's open, about once a minute.
create function public.touch_presence()
returns void language plpgsql security definer set search_path = ''
as $$
declare v_id uuid := private.require_active();
begin
    insert into private.presence as p (user_id, last_active_at)
    select id, now() from public.profiles where id = v_id
    on conflict (user_id) do update set last_active_at = now()
        where p.shares and (p.last_active_at is null or p.last_active_at < now() - interval '30 seconds');
end $$;

-- "Read receipts and last active" in Settings. Off also clears what was already shared.
-- Returns the setting.
create function public.set_activity_sharing(p_on boolean)
returns boolean language plpgsql security definer set search_path = ''
as $$
declare v_id uuid := private.require_active();
begin
    if p_on is null then raise exception 'invalid_input'; end if;
    insert into private.presence (user_id, last_active_at, shares)
    select id, case when p_on then now() end, p_on from public.profiles where id = v_id
    on conflict (user_id) do update set shares = excluded.shares, last_active_at = excluded.last_active_at;
    if not found then raise exception 'not_found'; end if;
    if not p_on then
        update private.chat_reads set shared_read_at = null where user_id = v_id and shared_read_at is not null;
    end if;
    return p_on;
end $$;

-- As in 20261110000000, plus the shared receipt. When it newly covers someone else's message, the
-- chat's channel gets a `read` ping with no details; the app then asks chat_members.
create or replace function public.mark_chat_read(p_game_id uuid)
returns void language plpgsql security definer set search_path = ''
as $$
declare
    v_id uuid := private.require_active();
    v_shares boolean := private.shares_activity(v_id);
    v_before timestamptz;
begin
    if not exists (select 1 from public.rsvps where event_id = p_game_id and user_id = v_id) then return; end if;
    select shared_read_at into v_before from private.chat_reads where event_id = p_game_id and user_id = v_id;
    insert into private.chat_reads (event_id, user_id, last_read_at, shared_read_at)
    values (p_game_id, v_id, now(), case when v_shares then now() end)
    on conflict (event_id, user_id) do update
        set last_read_at = excluded.last_read_at, shared_read_at = excluded.shared_read_at;
    if v_shares and exists (
        select 1 from private.chat_messages
        where event_id = p_game_id and sender_id <> v_id and deleted_at is null
          and (v_before is null or created_at > v_before)
    ) then
        begin
            perform realtime.send('{}'::jsonb, 'read', 'game:' || p_game_id::text || ':chat', true);
        exception when others then
            raise warning 'chat read broadcast failed for %: %', p_game_id, sqlerrm;
        end;
    end if;
end $$;

-- The other people in a chat who share their activity: when they last read it, and when they were
-- last in the app (null after a week).
-- Empty unless the caller is in the plan and shares theirs too. A person left out may have the switch
-- off, be on an older build, or be in a block with the caller; the app can't tell which.
create function public.chat_members(p_game_id uuid)
returns table (user_id uuid, read_at timestamptz, last_active_at timestamptz)
language plpgsql stable security definer set search_path = ''
as $$
declare v_id uuid := private.require_active();
begin
    if not private.shares_activity(v_id) or not exists (
        select 1 from public.rsvps r where r.event_id = p_game_id and r.user_id = v_id
    ) then
        return;
    end if;
    return query
    select r.user_id, c.shared_read_at,
           case when s.last_active_at > now() - interval '7 days' then s.last_active_at end
    from public.rsvps r
    join public.profiles p on p.id = r.user_id and p.banned_at is null
    join private.presence s on s.user_id = r.user_id and s.shares
    left join private.chat_reads c on c.event_id = r.event_id and c.user_id = r.user_id
    where r.event_id = p_game_id and r.user_id <> v_id
      and not private.blocked_pair(v_id, r.user_id);
end $$;

-- As in 20261206000100, plus the flair and the switch (on until it's turned off).
create or replace view public.my_profile
with (security_invoker = false) as
select p.id, p.first_name, p.last_name, p.grad_year, p.university_id, u.name as university_name,
       u.short_name as university_short_name, u.email_domain as university_email_domain,
       u.center_lat, u.center_lng, p.interests, p.guidelines_accepted_at, p.banned_at,
       p.chat_rules_accepted_at, p.is_beta_tester, u.region as university_region,
       u.country as university_country, u.city as university_city,
       case when s.locked_until > now() then s.locked_until end as join_locked_until,
       case when s.last_strike_at > now() - interval '24 hours' then s.strikes else 0 end as join_strikes,
       p.flair, coalesce(a.shares, true) as shares_activity
from public.profiles p
join public.universities u on u.id = p.university_id
left join private.join_strikes s on s.user_id = p.id
left join private.presence a on a.user_id = p.id
where p.id = auth.uid();

-- 3. Reactions and GIFs -----------------------------------------------------------------------------

-- Turns GIFs off for everyone without an app update:
--   update public.app_config set value = 'false' where key = 'gifs_enabled';
insert into public.app_config (key, value) values ('gifs_enabled', 'true') on conflict (key) do nothing;

-- Only GIPHY's ID is kept, never a link, so a message can't point the app at another site.
alter table private.chat_messages
    add column gif_id text check (gif_id ~ '^[A-Za-z0-9]{1,64}$'),
    add column gif_width integer check (gif_width between 1 and 9999),
    add column gif_height integer check (gif_height between 1 and 9999),
    add constraint chat_messages_gif_whole check (num_nulls(gif_id, gif_width, gif_height) in (0, 3));

-- One reaction per person per message; a new one replaces it.
create table private.chat_reactions (
    message_id uuid not null references private.chat_messages(id) on delete cascade,
    user_id uuid not null references public.profiles(id) on delete cascade,
    emoji text not null check (emoji in ('👍', '❤️', '😂', '😮', '🙌', '🔥')),
    created_at timestamptz not null default now(),
    primary key (message_id, user_id)
);
create index chat_reactions_user_created_idx on private.chat_reactions (user_id, created_at);
alter table private.chat_reactions enable row level security;
revoke all on private.chat_reactions from public, anon, authenticated;
grant select on private.chat_reactions to authenticated;

-- Whoever can see the message (chat_messages has its own policy) sees its reactions, outside blocks.
create policy "reactions visible with their message" on private.chat_reactions for select to authenticated using (
    exists (select 1 from private.chat_messages m where m.id = chat_reactions.message_id)
    and not private.blocked_pair((select auth.uid()), user_id)
);

drop function public.send_message(uuid, text, uuid, uuid[]);

-- As in 20261123000000, plus the sender's flair, the GIF and the reactions, oldest first.
-- The functions below read this as the owner, past the policies, so blocks are checked here too.
create or replace view public.game_messages
with (security_invoker = true) as
select m.id, m.event_id, m.sender_id, p.first_name as sender_first_name, p.last_initial as sender_last_initial,
       p.grad_year as sender_grad_year, m.body, m.client_id, m.created_at,
       array(
           select mentioned.id from unnest(m.mentions) with ordinality as mentioned(id, position)
           where not private.blocked_pair((select auth.uid()), mentioned.id)
           order by mentioned.position
       ) as mentions,
       p.flair as sender_flair, m.gif_id, m.gif_width, m.gif_height,
       coalesce((
           select jsonb_agg(jsonb_build_object(
                      'emoji', x.emoji, 'user_id', x.user_id, 'first_name', who.first_name,
                      'last_initial', who.last_initial, 'grad_year', who.grad_year
                  ) order by x.created_at, x.user_id)
           from private.chat_reactions x
           join public.profiles who on who.id = x.user_id
           where x.message_id = m.id and not private.blocked_pair((select auth.uid()), x.user_id)
       ), '[]'::jsonb) as reactions
from private.chat_messages m
join public.profiles p on p.id = m.sender_id;

-- As in 20261205000000, plus p_gif: {"id", "width", "height"} of a GIPHY GIF, sent with its title as
-- the text. Also raises gifs_disabled.
create function public.send_message(
    p_game_id uuid, p_body text, p_client_id uuid, p_mentions uuid[] default '{}', p_gif jsonb default null
)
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
    if p_gif is null then
        v_body := private.clean_text(p_body, 1000, true);
    else
        if coalesce((select value from public.app_config where key = 'gifs_enabled'), 'false'::jsonb) <> 'true'::jsonb then
            raise exception 'gifs_disabled';
        end if;
        if coalesce(p_gif ->> 'id', '') !~ '^[A-Za-z0-9]{1,64}$'
           or coalesce(p_gif ->> 'width', '') !~ '^[1-9][0-9]{0,3}$'
           or coalesce(p_gif ->> 'height', '') !~ '^[1-9][0-9]{0,3}$' then
            raise exception 'invalid_input';
        end if;
        -- The text is only the GIF's title, so one the filter refuses doesn't stop the GIF.
        begin
            v_body := coalesce(private.clean_text(left(p_body, 120), 120), 'GIF');
        exception when raise_exception then
            v_body := 'GIF';
        end;
    end if;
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

    insert into private.chat_messages (event_id, sender_id, body, client_id, mentions, gif_id, gif_width, gif_height)
    values (p_game_id, v_id, v_body, p_client_id, v_mentions,
            p_gif ->> 'id', (p_gif ->> 'width')::integer, (p_gif ->> 'height')::integer)
    on conflict (sender_id, client_id) do nothing
    returning id into v_message;
    if v_message is null then
        select id into v_message from private.chat_messages where sender_id = v_id and client_id = p_client_id;
    end if;
    return query select * from public.game_messages where id = v_message;
end $$;

-- Reacts to a message in a chat you're in, replacing your earlier reaction; null takes it back.
-- Returns the game_messages row. Raises not_found (no such message for you), invalid_input (not one
-- of the six), rate_limited (60 a minute), or chat_disabled, cancelled, ended and
-- chat_rules_required as send_message does. Taking one back only needs the message to be there.
create function public.react(p_message_id uuid, p_emoji text default null)
returns setof public.game_messages language plpgsql security definer set search_path = ''
as $$
declare
    v_id uuid := private.require_active();
    v_game public.games%rowtype;
begin
    select g.* into v_game
    from private.chat_messages m
    join public.games g on g.id = m.event_id
    join public.rsvps mine on mine.event_id = m.event_id and mine.user_id = v_id
    where m.id = p_message_id and m.deleted_at is null
      and not private.blocked_pair(v_id, m.sender_id);
    if not found then raise exception 'not_found'; end if;

    if p_emoji is null then
        delete from private.chat_reactions where message_id = p_message_id and user_id = v_id;
    else
        if p_emoji not in ('👍', '❤️', '😂', '😮', '🙌', '🔥') then raise exception 'invalid_input'; end if;
        if coalesce((select value from public.app_config where key = 'chat_enabled'), 'false'::jsonb) <> 'true'::jsonb then
            raise exception 'chat_disabled';
        end if;
        if v_game.cancelled_at is not null then raise exception 'cancelled'; end if;
        if v_game.ends_at <= now() - interval '24 hours' then raise exception 'ended'; end if;
        if not exists (select 1 from public.profiles where id = v_id and chat_rules_accepted_at is not null) then
            raise exception 'chat_rules_required';
        end if;
        if (select count(*) from private.chat_reactions
            where user_id = v_id and created_at > now() - interval '1 minute') >= 60 then
            raise exception 'rate_limited';
        end if;
        insert into private.chat_reactions as x (message_id, user_id, emoji)
        values (p_message_id, v_id, p_emoji)
        on conflict (message_id, user_id) do update set emoji = excluded.emoji, created_at = now()
            where x.emoji <> excluded.emoji;
    end if;

    -- Only a change is announced. As with messages, a failed ping never blocks the reaction.
    if found then
        begin
            perform realtime.send(
                jsonb_build_object('id', p_message_id), 'reaction', 'game:' || v_game.id::text || ':chat', true
            );
        exception when others then
            raise warning 'chat reaction broadcast failed for %: %', p_message_id, sqlerrm;
        end;
    end if;
    return query select * from public.game_messages where id = p_message_id;
end $$;

-- As in 20261110000000, plus the GIF in the copied text, so the report says what was sent.
create or replace function public.report_message(p_message_id uuid, p_reason text, p_note text default null)
returns void language plpgsql security definer set search_path = ''
as $$
declare
    v_id uuid := private.require_active();
    v_message private.chat_messages%rowtype;
begin
    if p_reason is null or p_reason not in ('harassment', 'inappropriate', 'spam', 'unsafe', 'other')
       or char_length(coalesce(btrim(p_note), '')) > 500 then
        raise exception 'invalid_input';
    end if;
    select m.* into v_message
    from private.chat_messages m
    where m.id = p_message_id
      and exists (select 1 from public.rsvps r where r.event_id = m.event_id and r.user_id = v_id);
    if not found or v_message.sender_id = v_id then raise exception 'invalid_input'; end if;
    insert into public.reports (reporter_id, user_id, message_id, message_body, reason, note)
    values (v_id, v_message.sender_id, v_message.id,
            v_message.body || coalesce(' [https://giphy.com/gifs/' || v_message.gif_id || ']', ''),
            p_reason, nullif(btrim(p_note), ''));
end $$;

-- 4. Access -----------------------------------------------------------------------------------------

-- The views keep their grants. New functions get EXECUTE by default, so take it away.
revoke execute on function private.shares_activity(uuid) from public, anon, authenticated;
revoke execute on function public.set_flair(text), public.touch_presence(), public.set_activity_sharing(boolean),
    public.chat_members(uuid), public.react(uuid, text), public.send_message(uuid, text, uuid, uuid[], jsonb)
    from public, anon;
grant execute on function public.set_flair(text), public.touch_presence(), public.set_activity_sharing(boolean),
    public.chat_members(uuid), public.react(uuid, text), public.send_message(uuid, text, uuid, uuid[], jsonb)
    to authenticated;
