-- Blocked sign-up demand: which schools people want masUNO at. When the auth hook refuses a sign-up
-- (`email_not_allowed`), the domain is recorded with a keyed hash of the address, so the team can count
-- people per school without storing anyone's email. The first attempt from a new school's domain posts
-- to the account channel, and a weekly digest sums up the week. The hook's answer to the app is
-- unchanged: the app still shows "masUNO isn't open at your school yet."

-- One row per person per domain: retries bump `attempts` and never add people.
create table private.blocked_signups (
    domain text not null check (domain ~ '^[a-z0-9.-]{1,253}$'),
    email_hash text not null,
    provider text not null,
    -- unknown_school: no campus has the domain. closed_campus: a campus has it, not open for sign-up
    -- (or the demo). near_miss: an open campus's domain, a sub- or parent domain of one (illinoistech.edu
    -- for hawk.illinoistech.edu), or its domain with the wrong sign-in method or student pattern.
    reason text not null check (reason in ('unknown_school', 'closed_campus', 'near_miss')),
    first_seen timestamptz not null default now(),
    last_seen timestamptz not null default now(),
    attempts integer not null default 1,
    primary key (domain, email_hash)
);
create index blocked_signups_first_seen on private.blocked_signups (first_seen);
create index blocked_signups_last_seen on private.blocked_signups (last_seen);
alter table private.blocked_signups enable row level security;
revoke all on private.blocked_signups from public, anon, authenticated;

-- The HMAC key, made here and kept only in Vault: the hashes count people, they don't identify them.
do $$
begin
    if not exists (select 1 from vault.secrets where name = 'blocked_signup_hash_key') then
        perform vault.create_secret(encode(extensions.gen_random_bytes(32), 'hex'), 'blocked_signup_hash_key',
            'HMAC key for private.blocked_signups (no addresses are stored)');
    end if;
end $$;

-- Free mail providers: one "personal email" line in the summaries, and no first-attempt alert.
create function private.is_personal_email_domain(p_domain text)
returns boolean language sql immutable set search_path = ''
as $$
    select p_domain in (
        'gmail.com', 'googlemail.com', 'outlook.com', 'outlook.es', 'hotmail.com', 'hotmail.es', 'live.com',
        'live.com.mx', 'msn.com', 'icloud.com', 'me.com', 'mac.com', 'yahoo.com', 'yahoo.com.mx', 'aol.com',
        'proton.me', 'protonmail.com', 'prodigy.net.mx'
    )
$$;

-- Why an address was refused, from its domain alone (the hook has already said no).
create function private.blocked_signup_reason(p_domain text)
returns text language sql stable security definer set search_path = ''
as $$
    select case
        when exists (select 1 from public.universities u
                     where u.email_domain = p_domain and u.signup_enabled and not u.is_demo)
            then 'near_miss'
        when exists (select 1 from public.universities u where u.email_domain = p_domain)
            then 'closed_campus'
        when exists (select 1 from public.universities u
                     where u.signup_enabled and not u.is_demo
                       and (p_domain like '%.' || u.email_domain or u.email_domain like '%.' || p_domain))
            then 'near_miss'
        else 'unknown_school'
    end
$$;

-- Records one refused sign-up. Never raises: a failure here must not change the hook's answer.
create function private.record_blocked_signup(p_email text, p_provider text)
returns void language plpgsql security definer set search_path = ''
as $$
declare
    v_email text := lower(btrim(coalesce(p_email, '')));
    v_domain text := split_part(lower(btrim(coalesce(p_email, ''))), '@', 2);
    v_key text;
begin
    if v_email = '' or v_domain !~ '^[a-z0-9.-]{1,253}$' then
        return;
    end if;
    select decrypted_secret into v_key from vault.decrypted_secrets where name = 'blocked_signup_hash_key';
    if v_key is null then
        raise warning 'blocked sign-up not recorded: Vault secret blocked_signup_hash_key is missing';
        return;
    end if;
    insert into private.blocked_signups (domain, email_hash, provider, reason)
    values (v_domain, encode(extensions.hmac(v_email, v_key, 'sha256'), 'hex'), coalesce(p_provider, 'email'),
            private.blocked_signup_reason(v_domain))
    on conflict (domain, email_hash) do update
        set attempts = private.blocked_signups.attempts + 1,
            last_seen = now(),
            provider = excluded.provider,
            reason = excluded.reason;
exception when others then
    raise warning 'blocked sign-up not recorded: %', sqlerrm;
end $$;

-- As in 20261128000000_email_codes, recording the refusal before saying no.
create or replace function public.before_user_created(event jsonb)
returns jsonb language plpgsql security definer set search_path = ''
as $$
declare
    v_email text := lower(btrim(coalesce(event->'user'->>'email', '')));
    v_provider text := coalesce(event->'user'->'app_metadata'->>'provider', 'email');
begin
    if v_email <> '' and exists (select 1 from public.auth_allowlist where email = v_email) then
        return '{}'::jsonb;
    end if;
    if exists (
        select 1 from public.universities u
        where u.email_domain = split_part(v_email, '@', 2)
          and u.sso_provider = v_provider
          and u.signup_enabled and not u.is_demo
          and (u.student_email_pattern is null or v_email ~ u.student_email_pattern)
    ) then
        return '{}'::jsonb;
    end if;
    if v_provider = 'email' and private.open_campus_email(v_email) then
        return '{}'::jsonb;
    end if;
    perform private.record_blocked_signup(v_email, v_provider);
    return jsonb_build_object('error', jsonb_build_object('http_code', 403, 'message', 'email_not_allowed'));
end $$;

-- The first attempt from a school's domain tells the account channel, at most 5 new domains an hour
-- so a run of made-up domains can't flood it (the weekly digest still counts them).
create function private.alert_new_blocked_domain()
returns trigger language plpgsql security definer set search_path = ''
as $$
begin
    if private.is_personal_email_domain(new.domain)
       or exists (select 1 from private.blocked_signups b
                  where b.domain = new.domain and b.email_hash <> new.email_hash) then
        return null;
    end if;
    if (select count(*) from (
            select b.domain from private.blocked_signups b
            where b.domain <> new.domain and not private.is_personal_email_domain(b.domain)
            group by b.domain
            having min(b.first_seen) > now() - interval '1 hour'
        ) recent) >= 5 then
        return null;
    end if;
    perform private.post_account_alert(format(
        'First sign-up attempt from %s (%s). They saw "masUNO isn''t open at your school yet."',
        new.domain,
        case new.reason
            when 'near_miss' then 'close to an open campus''s domain'
            when 'closed_campus' then 'a campus that isn''t open'
            else 'not a masUNO school'
        end
    ));
    return null;
exception when others then
    raise warning 'new blocked domain not alerted: %', sqlerrm;
    return null;
end $$;

create trigger blocked_signups_alert_new_domain
after insert on private.blocked_signups
for each row execute function private.alert_new_blocked_domain();

-- Demand per school, for the SQL editor: `select * from private.blocked_signup_demand;`.
-- Free mail providers are one "personal email" line.
create view private.blocked_signup_demand with (security_invoker = true) as
select
    case when private.is_personal_email_domain(domain) then 'personal email' else domain end as domain,
    (array_agg(reason order by last_seen desc))[1] as reason,
    count(*) as people,
    sum(attempts)::bigint as attempts,
    count(*) filter (where last_seen > now() - interval '7 days') as people_7d,
    count(*) filter (where last_seen > now() - interval '30 days') as people_30d,
    min(first_seen) as first_seen,
    max(last_seen) as last_seen
from private.blocked_signups
group by 1
order by people_30d desc, people desc, domain;
revoke all on private.blocked_signup_demand from public, anon, authenticated;

-- The weekly digest: who tried in the last 7 days, by school, with all-time totals. Posts nothing on a
-- quiet week. Also forgets people not seen in a year. Returns the message (null when quiet).
create function private.post_blocked_signup_digest()
returns text language plpgsql security definer set search_path = ''
as $$
declare
    v_people bigint;
    v_domains bigint;
    v_near bigint;
    v_lines text;
    v_message text;
begin
    delete from private.blocked_signups where last_seen < now() - interval '365 days';

    select coalesce(sum(people_7d), 0), count(*) filter (where people_7d > 0),
           coalesce(sum(people_7d) filter (where reason = 'near_miss'), 0)
    into v_people, v_domains, v_near
    from private.blocked_signup_demand;

    if v_people = 0 then
        return null;
    end if;

    select string_agg(line, E'\n' order by people_7d desc, people desc, domain) into v_lines
    from (
        select d.people_7d, d.people, d.domain,
               format('• %s: %s %s this week (%s all-time)%s%s',
                      d.domain, d.people_7d, case when d.people_7d = 1 then 'person' else 'people' end, d.people,
                      case when d.first_seen > now() - interval '7 days' and d.domain <> 'personal email'
                           then ' · new' else '' end,
                      case when d.reason = 'near_miss' then ' · near miss' else '' end) as line
        from private.blocked_signup_demand d
        where d.people_7d > 0
        order by d.people_7d desc, d.people desc, d.domain
        limit 10
    ) top;

    v_message := format(E'Blocked sign-ups this week: %s %s from %s %s.\n%s',
        v_people, case when v_people = 1 then 'person' else 'people' end,
        v_domains, case when v_domains = 1 then 'domain' else 'domains' end,
        v_lines);
    if v_domains > 10 then
        v_message := v_message || format(E'\n…and %s more.', v_domains - 10);
    end if;
    if v_near > 0 then
        v_message := v_message || E'\nNear misses (close to an open campus''s domain) are students we may already serve.';
    end if;
    v_message := v_message || E'\nAll of it: select * from private.blocked_signup_demand;';

    perform private.post_account_alert(v_message);
    return v_message;
end $$;

revoke execute on function private.is_personal_email_domain(text), private.blocked_signup_reason(text),
    private.record_blocked_signup(text, text), private.alert_new_blocked_domain(),
    private.post_blocked_signup_digest() from public, anon, authenticated;
revoke execute on function public.before_user_created(jsonb) from public, anon, authenticated;
grant execute on function public.before_user_created(jsonb) to supabase_auth_admin;

-- Mondays 15:00 UTC: 9:00 in Monterrey and Chicago (10:00 during US daylight time).
select cron.schedule('blocked-signup-digest', '0 15 * * 1', 'select private.post_blocked_signup_digest()');
