-- Join details (1.0, esports): the party code, Discord handle or room a host gives the people who
-- join, and nobody else. Kept in its own private table, not on `games`: `authenticated` can read
-- `games` columns directly (the policy limits rows, not columns), so a column there would be
-- readable by every student in the region, and by a 0.9 phone through `game_cards`.
--
-- `join_info(p_game_id)` returns it to the host and the players going, and null to everyone else.
-- `set_join_info(p_game_id, p_info)` is the host's; an edit tells the people going as a meet-up
-- change does (`meet_point_updated`: the chat row and the "{plan} changed" push, which never carries
-- the text), and the games ping makes their phones read it again.
--
-- Compatible with 0.9: nothing it calls changes.

-- 1. Data --------------------------------------------------------------------------------------

create table private.game_join_info (
    game_id uuid primary key references public.games(id) on delete cascade,
    info text not null check (char_length(info) between 1 and 200),
    updated_at timestamptz not null default now()
);
alter table private.game_join_info enable row level security;
revoke all on private.game_join_info from public, anon, authenticated;

-- 2. Reading -----------------------------------------------------------------------------------

-- The host's and players' own copy. Null when there's none, or when the caller isn't going: a
-- student who left, a guest, a blocked student (a block removes their spot) or someone elsewhere.
create function public.join_info(p_game_id uuid)
returns text language sql stable security definer set search_path = ''
as $$
    select i.info
    from private.game_join_info i
    join public.rsvps r on r.event_id = i.game_id and r.user_id = private.require_active()
    where i.game_id = p_game_id
$$;

-- 3. Writing -----------------------------------------------------------------------------------

-- The host sets or clears it (null or blank clears) while the plan is on. Same text rules as notes.
create function public.set_join_info(p_game_id uuid, p_info text)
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

    -- A first code on a new plan isn't news; a change or a removal is.
    if v_old is not null then
        update public.games set material_change_at = now() where id = p_game_id;
        perform private.activity_actor(p_game_id, 'meet_point_updated', v_id);
    end if;
    return v_info;
end $$;

-- 4. Access ------------------------------------------------------------------------------------

revoke execute on function public.join_info(uuid), public.set_join_info(uuid, text) from public, anon;
grant execute on function public.join_info(uuid), public.set_join_info(uuid, text) to authenticated;
