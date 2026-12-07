-- Push delivery with Supabase's new secret keys. Since Nov 18 the platform fills send-push's
-- SUPABASE_SERVICE_ROLE_KEY with the project's secret key (`sb_secret_…`) instead of the legacy
-- service_role JWT, so the JWT this drain sent never matched and every call got 401: nothing was
-- delivered. Secret keys aren't JWTs, so they go on the `apikey` header (Supabase's migration guide)
-- and send-push checks them itself, with `verify_jwt` off.
--
-- After this deploys, Vault `service_role_key` must hold the project's secret key, not the legacy JWT
-- (README, hosted checklist step 1). Until then the drain keeps getting 401 and nothing is lost: rows
-- wait in the outbox, and those past `expires_at` are dropped as stale when claimed.

-- As in 20261116000000, sending the key on `apikey` instead of `Authorization: Bearer`.
create or replace function private.drain_if_due()
returns void language plpgsql security definer set search_path = ''
as $$
declare
    v_url text;
    v_key text;
begin
    if not exists (
        select 1 from private.notification_outbox
        where sent_at is null and dropped is null and not_before <= now()
          and (locked_at is null or locked_at < now() - interval '10 minutes')
    ) then
        return;
    end if;
    select decrypted_secret into v_url from vault.decrypted_secrets where name = 'send_push_url';
    select decrypted_secret into v_key from vault.decrypted_secrets where name = 'service_role_key';
    if v_url is null or v_key is null then
        raise warning 'notifications not drained: Vault secrets send_push_url or service_role_key are missing';
        return;
    end if;
    perform net.http_post(
        url := v_url,
        body := '{}'::jsonb,
        headers := jsonb_build_object(
            'Content-Type', 'application/json',
            'apikey', v_key
        )
    );
exception when others then
    raise warning 'notification drain failed: %', sqlerrm;
end $$;
