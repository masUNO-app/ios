-- Wind-down cleanup (no app change): sign-up by email only, a last day for weekly open plans, a
-- week of cron history, and dev's old Online view samples.

-- 1. Sign-up by email only -------------------------------------------------------------------------

-- School SSO is gone (SPEC N40). The hook accepted any Microsoft account with a @tec.mx address without
-- checking it was Tec's own tenant, so it now lets in email sign-ups only. Turn the Azure provider off
-- in the dashboard too: this hook only runs for new accounts.
update public.universities set sso_provider = null where sso_provider is not null;

create or replace function public.before_user_created(event jsonb)
returns jsonb language plpgsql security definer set search_path = ''
as $$
declare
    v_email text := lower(btrim(coalesce(event->'user'->>'email', '')));
    v_provider text := coalesce(event->'user'->'app_metadata'->>'provider', 'email');
begin
    if v_provider = 'email' and (
        exists (select 1 from public.auth_allowlist where email = v_email)
        or private.open_campus_email(v_email)
    ) then
        return '{}'::jsonb;
    end if;
    perform private.record_blocked_signup(v_email, v_provider);
    return jsonb_build_object('error', jsonb_build_object('http_code', 403, 'message', 'email_not_allowed'));
end $$;

-- 2. Weekly open plans stop on their own -----------------------------------------------------------

-- The last day, in campus time, a plan may be posted for. Null keeps it going.
alter table private.recurring_plans add column last_date date;

-- As in 20261209000000, plus the last_date check.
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
        -- Past the plan's last day at its campus: nothing more to post.
        continue when (v_start at time zone v_plan.timezone)::date > v_plan.last_date;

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

-- The project wraps up on Jan 15, 2027.
update private.recurring_plans set last_date = '2027-01-15' where last_date is null;

-- 3. Cron history ----------------------------------------------------------------------------------

-- drain-notifications runs every 10 seconds and pg_cron never deletes its log. Keep a week.
select cron.schedule('purge-cron-history', '10 7 * * *',
    $$delete from cron.job_run_details where start_time < now() - interval '7 days'$$);

-- 4. Online view samples ---------------------------------------------------------------------------

-- Eight sample plans added to dev by hand on Dec 3. Prod has none.
delete from public.games
where notes = 'Online view demo data (dev)'
  and host_id = '5e000000-0000-4000-8000-000000000001'
  and going_count = 0;
