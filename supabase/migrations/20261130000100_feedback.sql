-- In-app feedback (1.0): Settings › Send feedback. A bug, an idea or anything else, in the person's
-- own words, for the masUNO team only. Each one alerts the team chat the way reports do.
--
-- Additive: a new table and RPC only, so 0.9 builds don't change.

-- 1. Data --------------------------------------------------------------------------------------

-- One row per message. The team reads it in the dashboard; clients only write, through the RPC.
-- `app_version` and `device` come from the app ("1.0 (42)", "iPhone17,1 iOS 27.2") so a bug can
-- be traced to a build. The author is kept if they delete their account, as null.
create table public.feedback (
    id uuid primary key default gen_random_uuid(),
    author_id uuid references public.profiles(id) on delete set null,
    kind text not null check (kind in ('bug', 'idea', 'other')),
    message text not null check (char_length(message) between 1 and 1000),
    app_version text check (char_length(app_version) <= 40),
    device text check (char_length(device) <= 80),
    created_at timestamptz not null default now(),
    resolved_at timestamptz
);
create index feedback_author_created_idx on public.feedback (author_id, created_at);
alter table public.feedback enable row level security;
revoke all on public.feedback from public, anon, authenticated;

-- 2. Sending it --------------------------------------------------------------------------------

-- Saves one piece of feedback from the signed-in person.
-- Parameters: kind ('bug', 'idea' or 'other'), the message (1–1000 characters after trimming), and
-- the app's version and device, both optional.
-- Raises invalid_input, or rate_limited past 5 in an hour.
create function public.send_feedback(
    p_kind text, p_message text, p_app_version text default null, p_device text default null
)
returns void language plpgsql security definer set search_path = ''
as $$
declare
    v_id uuid := private.require_active();
    v_message text := btrim(coalesce(p_message, ''));
begin
    if p_kind is null or p_kind not in ('bug', 'idea', 'other') or char_length(v_message) not between 1 and 1000 then
        raise exception 'invalid_input';
    end if;
    if (select count(*) from public.feedback
        where author_id = v_id and created_at > now() - interval '1 hour') >= 5 then
        raise exception 'rate_limited';
    end if;
    insert into public.feedback (author_id, kind, message, app_version, device)
    values (v_id, p_kind, v_message, left(nullif(btrim(p_app_version), ''), 40), left(nullif(btrim(p_device), ''), 80));
end $$;

revoke execute on function public.send_feedback(text, text, text, text) from public, anon;
grant execute on function public.send_feedback(text, text, text, text) to authenticated;

-- 3. Telling the team --------------------------------------------------------------------------

-- Posts an alert to the same webhook as reports (20261109000300): the kind, the build, the message
-- itself and a dashboard link. No names. Unlike reports, the text is included so the team can read
-- it in the chat; Discord mentions are switched off so "@everyone" in it pings no one. A failure is
-- logged and never blocks the feedback itself.
create function private.alert_new_feedback()
returns trigger language plpgsql security definer set search_path = ''
as $$
declare
    v_webhook_url text;
    v_dashboard_url text;
    v_message text;
begin
    select decrypted_secret into v_webhook_url from vault.decrypted_secrets where name = 'report_alert_webhook_url';
    if v_webhook_url is null then
        raise warning 'feedback % not alerted: Vault secret report_alert_webhook_url is missing', new.id;
        return new;
    end if;
    select decrypted_secret into v_dashboard_url from vault.decrypted_secrets where name = 'report_alert_dashboard_url';

    -- Cut to 1,900 characters: Discord refuses over 2,000, and line breaks each add "> ".
    v_message := left(format(
        E'New feedback: %s, from %s on %s.\n> %s\nFeedback %s. %s',
        case new.kind when 'bug' then 'a bug' when 'idea' then 'an idea' else 'something else' end,
        coalesce(new.app_version, 'an unknown build'),
        coalesce(new.device, 'an unknown device'),
        replace(new.message, E'\n', E'\n> '),
        new.id,
        coalesce(v_dashboard_url, 'Open the feedback table in Supabase.')
    ), 1900);
    -- Discord reads "content" and Slack reads "text"; each ignores the other.
    perform net.http_post(
        url := v_webhook_url,
        body := jsonb_build_object('content', v_message, 'text', v_message,
                                   'allowed_mentions', jsonb_build_object('parse', '[]'::jsonb)),
        headers := '{"Content-Type": "application/json"}'::jsonb
    );
    return new;
exception when others then
    raise warning 'feedback % not alerted: %', new.id, sqlerrm;
    return new;
end $$;

revoke execute on function private.alert_new_feedback() from public, anon, authenticated;

create trigger feedback_alert_team
after insert on public.feedback
for each row execute function private.alert_new_feedback();
