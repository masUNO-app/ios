-- Demo campus online plans (1.0): the nightly demo refresh also keeps 3 upcoming online esports
-- plans, so App Review's demo accounts find lobbies in the Online view and not an empty world. The
-- demo campus row is hidden, so the cards carry no host city and the app files them under the
-- viewer's own city, Monterrey. As 20261205000000 says, the demo campus's online plans stay in its own region: only
-- demo accounts see them, never a real student.
--
-- The in-person top-up is as in 20261109000200, except it counts only in-person plans, so online
-- ones don't take its 6 slots. Online plans are stored as `create_game` stores them: "Virtual" /
-- "Online" at the campus center, with no meet-up spot.
--
-- Compatible with 0.9: only the demo accounts see anything new, and esports reaches 1.0 and later
-- only (20261126000200).

create or replace function private.refresh_demo_campus()
returns integer language plpgsql security definer set search_path = ''
as $$
declare
    v_campus public.universities%rowtype;
    v_hosts uuid[];
    v_upcoming integer;
    v_created integer := 0;
    v_template record;
    v_host uuid;
    v_player uuid;
    v_starts_at timestamptz;
    v_game uuid;
begin
    select * into v_campus from public.universities where is_demo order by created_at limit 1;
    if not found then
        raise warning 'refresh_demo_campus: no demo campus row';
        return 0;
    end if;
    select array_agg(user_id order by user_id) into v_hosts from private.demo_hosts;
    if coalesce(array_length(v_hosts, 1), 0) < 2 then
        raise warning 'refresh_demo_campus: needs at least 2 demo hosts';
        return 0;
    end if;

    delete from public.games
    where university_id = v_campus.id and host_id = any(v_hosts) and ends_at < now() - interval '1 day';

    -- 1. In person: up to 6 upcoming, joinable games.
    select count(*) into v_upcoming from public.games
    where university_id = v_campus.id and host_id = any(v_hosts) and not is_virtual
      and cancelled_at is null and starts_at > now() + interval '1 hour' and going_count < capacity;

    for v_template in
        select * from (values
            (1, 'basketball', 'Pickup 3v3, all levels', 60, 6, 19, 'Arena Borregos', 'Av. Junco de la Vega, Tecnológico, Monterrey, N.L.', 25.6531, -100.2925, 'Court 2, by the benches'),
            (2, 'soccer', 'Fútbol 7 after class', 90, 14, 18, 'Centro Deportivo Tec', 'Av. Fernando García Roel, Tecnológico, Monterrey, N.L.', 25.6475, -100.2905, 'Main gate'),
            (3, 'tennis', 'Doubles, bring a racket', 60, 4, 8, 'Tec tennis courts', 'Av. Eugenio Garza Sada 2501 Sur, Tecnológico, Monterrey, N.L.', 25.6502, -100.2918, null),
            (4, 'volleyball', 'Sunset volleyball', 60, 8, 17, 'Parque Distrito Tec', 'Calle Profr. Moisés Sáenz, Tecnológico, Monterrey, N.L.', 25.6553, -100.2889, 'Sand court'),
            (5, 'padel', 'Padel doubles', 90, 4, 20, 'Centro Deportivo Tec', 'Av. Fernando García Roel, Tecnológico, Monterrey, N.L.', 25.6475, -100.2905, null),
            (6, 'basketball', 'Shootaround before class', 30, 10, 10, 'Tec basketball courts', 'Av. Eugenio Garza Sada 2501 Sur, Tecnológico, Monterrey, N.L.', 25.6521, -100.2903, null)
        ) as t(slot, activity_slug, title, duration_minutes, capacity, local_hour, place_name, place_address, lat, lng, meet_point)
        where t.slot > v_upcoming
        order by t.slot
    loop
        v_host := v_hosts[1 + (v_template.slot % array_length(v_hosts, 1))];
        v_player := v_hosts[1 + ((v_template.slot + 1) % array_length(v_hosts, 1))];
        v_starts_at := (((now() at time zone v_campus.timezone)::date + v_template.slot)
                        + make_time(v_template.local_hour, 0, 0)) at time zone v_campus.timezone;

        insert into public.games (university_id, host_id, activity_slug, title, starts_at, duration_minutes, ends_at,
                                  capacity, going_count, place_name, place_address, lat, lng, meet_point)
        values (v_campus.id, v_host, v_template.activity_slug, v_template.title, v_starts_at, v_template.duration_minutes,
                v_starts_at + make_interval(mins => v_template.duration_minutes), v_template.capacity, 2,
                v_template.place_name, v_template.place_address, v_template.lat, v_template.lng, v_template.meet_point)
        returning id into v_game;
        insert into public.rsvps (event_id, user_id, role) values (v_game, v_host, 'host'), (v_game, v_player, 'player');
        perform private.activity_actor(v_game, 'created', v_host);
        perform private.activity_actor(v_game, 'joined', v_player);
        v_created := v_created + 1;
    end loop;

    -- 2. Online: up to 3 upcoming, joinable esports plans, in the evening.
    select count(*) into v_upcoming from public.games
    where university_id = v_campus.id and host_id = any(v_hosts) and is_virtual
      and cancelled_at is null and starts_at > now() + interval '1 hour' and going_count < capacity;

    for v_template in
        select * from (values
            (1, 'valorant', 'Need a 5th for ranked', 60, 5, 21, 'Gold and up. Comms on Discord.'),
            (2, 'rocketleague', 'Rocket League 3v3, any rank', 60, 6, 20, 'Chill games, no tryhards.'),
            (3, 'smash', 'Smash doubles, all levels', 90, 4, 19, 'Bring your own main.')
        ) as t(slot, activity_slug, title, duration_minutes, capacity, local_hour, notes)
        where t.slot > v_upcoming
        order by t.slot
    loop
        v_host := v_hosts[1 + ((v_template.slot + 1) % array_length(v_hosts, 1))];
        v_player := v_hosts[1 + (v_template.slot % array_length(v_hosts, 1))];
        v_starts_at := (((now() at time zone v_campus.timezone)::date + v_template.slot)
                        + make_time(v_template.local_hour, 0, 0)) at time zone v_campus.timezone;

        insert into public.games (university_id, host_id, activity_slug, title, starts_at, duration_minutes, ends_at,
                                  capacity, going_count, notes, place_name, place_address, lat, lng, meet_point,
                                  is_virtual)
        values (v_campus.id, v_host, v_template.activity_slug, v_template.title, v_starts_at, v_template.duration_minutes,
                v_starts_at + make_interval(mins => v_template.duration_minutes), v_template.capacity, 2,
                v_template.notes, 'Virtual', 'Online', v_campus.center_lat, v_campus.center_lng, null, true)
        returning id into v_game;
        insert into public.rsvps (event_id, user_id, role) values (v_game, v_host, 'host'), (v_game, v_player, 'player');
        perform private.activity_actor(v_game, 'created', v_host);
        perform private.activity_actor(v_game, 'joined', v_player);
        v_created := v_created + 1;
    end loop;
    return v_created;
end $$;

revoke execute on function private.refresh_demo_campus() from public, anon, authenticated;

-- The nightly job (refresh-demo-campus) calls this by name, so it needs no change. Fill now.
select private.refresh_demo_campus();
