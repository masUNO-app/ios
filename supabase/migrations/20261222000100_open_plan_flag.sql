-- Tells the app a plan is an online weekly open plan (1.2.1), so its host sees Leave instead of
-- Cancel and only the fields they can change (20261222000000_open_plan_host).
-- Compatible with older builds: they ignore the new column.

-- As in 20261209000000, with `is_open_plan` at the end.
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
       g.university_id as host_campus_id, g.campus_only,
       g.is_virtual and private.open_plan_house(g.id) is not null as is_open_plan
from public.games g
join public.profiles host on host.id = g.host_id
left join public.universities campus on campus.id = g.university_id
left join public.rsvps mine on mine.event_id = g.id and mine.user_id = (select auth.uid());

-- The view runs as the reader. A later `revoke … on all functions in schema private` must grant this again.
grant execute on function private.open_plan_house(uuid) to authenticated;
