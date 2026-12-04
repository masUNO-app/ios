-- Weekly masUNO events (1.0, esports): a weekly plan can be online and can be a round night, so the
-- house account can host "Friday Valorant tournament" at IIT the way a student would.
--
-- An online row needs no place: it's posted at its campus center as "Virtual" / "Online" with no
-- meet-up spot, as `create_game` does (20261130000300). A round night's length is its rounds and
-- breaks, as on games (20261126000100). A row the app couldn't have made is refused when it's
-- added, not when the job runs, so a bad row never stops the other plans from posting.
--
-- Compatible with 0.9: the games it posts are ordinary virtual plans and round nights.

-- 1. Data --------------------------------------------------------------------------------------

alter table private.recurring_plans
    add column is_virtual boolean not null default false,
    add column rotation_rounds integer,
    add column rotation_round_minutes integer,
    add column rotation_break_minutes integer,
    add column rotation_group_size integer,
    alter column place_name drop not null,
    alter column place_address drop not null,
    alter column lat drop not null,
    alter column lng drop not null,
    drop constraint recurring_plans_duration_minutes_check,
    add constraint recurring_plans_place
        check (is_virtual or num_nulls(place_name, place_address, lat, lng) = 0);

-- 2. Rules -------------------------------------------------------------------------------------

-- The same rules as a game made in the app: the length, rounds and group size (`valid_rotation`),
-- and online only for a kind that can be played online.
create function private.check_recurring_plan()
returns trigger language plpgsql security definer set search_path = ''
as $$
begin
    perform private.valid_rotation(new.activity_slug, new.duration_minutes, new.capacity, new.rotation_rounds,
                                   new.rotation_round_minutes, new.rotation_break_minutes, new.rotation_group_size);
    if new.is_virtual and not private.supports_virtual(new.activity_slug) then
        raise exception 'invalid_input';
    end if;
    return new;
end $$;

create trigger recurring_plans_check
before insert or update on private.recurring_plans
for each row execute function private.check_recurring_plan();

-- 3. The job -----------------------------------------------------------------------------------

-- As in 20261125000100, copying the rounds and posting an online row at its campus center.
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
                                  rotation_group_size, is_virtual)
        values (v_plan.university_id, v_plan.host_id, v_plan.activity_slug, btrim(v_plan.title), v_start,
                v_plan.duration_minutes, v_start + make_interval(mins => v_plan.duration_minutes), v_plan.capacity, 0,
                nullif(btrim(v_plan.notes), ''),
                case when v_plan.is_virtual then 'Virtual' else btrim(v_plan.place_name) end,
                case when v_plan.is_virtual then 'Online' else btrim(v_plan.place_address) end,
                case when v_plan.is_virtual then v_plan.center_lat else v_plan.lat end,
                case when v_plan.is_virtual then v_plan.center_lng else v_plan.lng end,
                case when v_plan.is_virtual then null else nullif(btrim(v_plan.meet_point), '') end,
                true, v_plan.rotation_rounds, v_plan.rotation_round_minutes, v_plan.rotation_break_minutes,
                v_plan.rotation_group_size, v_plan.is_virtual)
        returning id into v_game;

        insert into private.recurring_plan_games (plan_id, starts_at, game_id) values (v_plan.id, v_start, v_game);
        -- "created" is what tells people with that sport in their interests (interest_match).
        perform private.activity_actor(v_game, 'created', v_plan.host_id);
        v_posted := v_posted + 1;
    end loop;
    return v_posted;
end $$;

-- 4. Access ------------------------------------------------------------------------------------

revoke execute on function private.check_recurring_plan() from public, anon, authenticated;
