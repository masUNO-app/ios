-- App Review accounts skip the join lockout (20261206000100). Reviewers join and leave plans over and
-- over to test the app, and a lockout of up to 24 hours on a review account could fail the review.
-- Keyed by email, not user id, so a review account that's deleted and re-created (reviewers test
-- Delete account) is still exempt. Leaving works as before; it just never counts as a strike.
--
-- Private, like `join_strikes`: the API can't read or change the list.

create table private.join_lockout_exempt (
    email text primary key check (email = lower(email)),
    note text not null
);

insert into private.join_lockout_exempt (email, note) values
    ('official.masuno.app+review1@gmail.com', 'App Review account 1'),
    ('official.masuno.app+review2@gmail.com', 'App Review account 2')
on conflict (email) do nothing;

revoke all on private.join_lockout_exempt from public, anon, authenticated;

-- As in 20261206000100, except an exempt account gets no strike.
create or replace function private.add_join_strike(p_user uuid)
returns void language plpgsql security definer set search_path = ''
as $$
declare v_strikes integer;
begin
    if exists (
        select 1 from auth.users u join private.join_lockout_exempt e on e.email = lower(u.email)
        where u.id = p_user
    ) then
        return;
    end if;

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

revoke execute on function private.add_join_strike(uuid) from public, anon, authenticated;
