-- Private channels work again. Realtime authorizes a channel by reading `realtime.messages` as the
-- signed-in person, and every policy on it is checked. "campus members receive game changes"
-- (20261116000100) read `public.profiles`, which `authenticated` can't select since 20261109000000,
-- so that check raised "permission denied for table profiles" and Realtime refused every private
-- channel: each game's chat (`game:<id>:chat`) as well as the campus's live game list. The apps
-- fell back to their timers, so nothing looked broken, just slow. Seen on dev Dec 1; prod has the
-- same grants and policies.
--
-- The policy now asks a security-definer function for the viewer's campus topic, so it reads no
-- table the viewer can't. Same rule as before: a member who isn't banned gets their own campus.
-- The chat policy reads `rsvps`, which `authenticated` can select, so it stays as it is.

-- The signed-in person's campus topic, `campus:<university>:games`; null when signed out, without a
-- profile, or banned. Only for the Realtime policy below.
create function private.my_campus_games_topic()
returns text language sql stable security definer set search_path = ''
as $$
    select 'campus:' || p.university_id::text || ':games'
    from public.profiles p
    where p.id = auth.uid() and p.banned_at is null
$$;

revoke execute on function private.my_campus_games_topic() from public, anon;
-- Later migrations that run `revoke execute on all functions in schema private` must grant this
-- again alongside private.active_viewer() and the others, or private channels break the same way.
grant execute on function private.my_campus_games_topic() to authenticated;

do $$
begin
    if to_regclass('realtime.messages') is null then
        raise warning 'realtime.messages is missing: campus channel policy not replaced';
        return;
    end if;
    execute 'drop policy if exists "campus members receive game changes" on realtime.messages';
    execute $policy$
        create policy "campus members receive game changes" on realtime.messages
        for select to authenticated using (
            extension = 'broadcast'
            and (select private.my_campus_games_topic()) = (select realtime.topic())
        )
    $policy$;
end $$;
