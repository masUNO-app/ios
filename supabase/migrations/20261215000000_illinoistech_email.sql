-- Illinois Tech addresses at illinoistech.edu join the Illinois Tech campus (no app change).
-- 20261203000000 took only hawk.illinoistech.edu; the team now lets the other domain in too. A campus
-- can have more domains than its own: they sign up and land on the same campus, with the same
-- leaderboard and campus-only plans. `universities.email_domain` stays the one the app shows.

create table private.campus_email_domains (
    domain text primary key check (domain = lower(btrim(domain)) and domain <> ''),
    university_id uuid not null references public.universities(id) on delete cascade
);
create index campus_email_domains_university_id_idx on private.campus_email_domains (university_id);
alter table private.campus_email_domains enable row level security;
revoke all on private.campus_email_domains from public, anon, authenticated;

insert into private.campus_email_domains (domain, university_id)
select 'illinoistech.edu', id from public.universities where email_domain = 'hawk.illinoistech.edu';

-- The campus an address's domain belongs to: its own domain first, then the extra ones. Null for none.
create function private.campus_for_domain(p_domain text)
returns uuid language sql stable security definer set search_path = ''
as $$
    select coalesce(
        (select u.id from public.universities u where u.email_domain = p_domain),
        (select d.university_id from private.campus_email_domains d where d.domain = p_domain)
    )
$$;

-- As in 20261208000100, with a campus's extra domains counted too.
create or replace function private.auto_campus_country(p_domain text)
returns text language sql stable security definer set search_path = ''
as $$
    select case
        when exists (select 1 from (select u.email_domain as domain from public.universities u
                                    union all
                                    select d.domain from private.campus_email_domains d) k
                     where p_domain = k.domain or p_domain like '%.' || k.domain or k.domain like '%.' || p_domain) then null
        when p_domain ~ '^([a-z0-9-]+\.)+edu$' then 'us'
        when p_domain ~ '^([a-z0-9-]+\.)+edu\.mx$' then 'mx'
    end
$$;

-- As in 20261208000100, finding the campus by any of its domains. Closing the campus closes them all.
create or replace function private.open_campus_email(p_email text)
returns boolean language sql stable security definer set search_path = ''
as $$
    select exists (
        select 1 from public.universities u
        where u.id = private.campus_for_domain(split_part(p_email, '@', 2))
          and u.signup_enabled and not u.is_demo
          and (u.student_email_pattern is null or p_email ~ u.student_email_pattern)
    ) or (
        private.auto_open_school_domains()
        and private.campus_for_domain(split_part(p_email, '@', 2)) is null
        and private.auto_campus_country(split_part(p_email, '@', 2)) is not null
    )
$$;

-- As in 20261208000100, finding the campus by any of its domains.
create or replace function public.complete_profile(
    p_first_name text, p_last_name text, p_grad_year integer, p_interests text[], p_locale text
) returns setof public.my_profile language plpgsql security definer set search_path = ''
as $$
declare v_id uuid := private.require_active(); v_email text; v_university uuid;
begin
    perform private.clean_text(p_first_name, 30, true);
    perform private.clean_text(p_last_name, 30, true);
    if p_grad_year not between extract(year from now())::integer - 1 and extract(year from now())::integer + 10
       or coalesce(array_length(p_interests, 1), 0) = 0
       or exists (select 1 from unnest(p_interests) s left join public.activities a on a.slug = s
                  where a.slug is null or not a.interest_selectable or not a.active) then
        raise exception 'invalid_input';
    end if;
    select lower(email) into v_email from auth.users where id = v_id;
    perform private.ensure_auto_campus(v_email);
    select coalesce((select university_id from public.auth_allowlist where email = v_email),
                    private.campus_for_domain(split_part(v_email, '@', 2)))
    into v_university;
    if v_university is null then raise exception 'invalid_input'; end if;
    insert into public.profiles (id, university_id, first_name, last_name, grad_year, interests, locale)
    values (v_id, v_university, private.clean_text(p_first_name,30,true), private.clean_text(p_last_name,30,true),
            p_grad_year, p_interests, coalesce(nullif(btrim(p_locale), ''), 'en'))
    on conflict (id) do update set first_name = excluded.first_name, last_name = excluded.last_name,
        grad_year = excluded.grad_year, interests = excluded.interests, locale = excluded.locale, updated_at = now();
    return query select * from public.my_profile;
end $$;

revoke execute on function private.campus_for_domain(text) from public, anon, authenticated;
