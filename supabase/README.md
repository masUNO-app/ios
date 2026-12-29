# Supabase backend

Migration-first: deploy the schema before pointing a build at it. Never edit a migration that's
already applied to a shared project; add a new timestamped one. The sync workflow deploys both
projects from same-repository PRs and from `main`, as requested for this project.

| Migration | What it adds |
| --- | --- |
| `20261107000000_initial_backend` | Tables, RLS, views, RPCs, auth hook, sports and app config |
| `20261109000000_review_fixes` | PR #12 review fixes: grants, campus checks, account deletion, `game_activity` view |
| `20261109000100_text_filter` | English + Spanish word filter in `private.clean_text` |
| `20261109000200_campuses_and_demo` | Tec, the hidden demo campus and its daily refresh, allowlisted review/QA addresses |
| `20261109000300_report_alerts` | Report alerts to the team chat |
| `20261111000000_password_signup_approval` | Sign-up with a school email and a password, approved by hand (N36): `private.signup_requests`, the Discord alert, `approve_signup` / `reject_signup`, `signup_status()`, `pending_approval` |
| `20261110000000_group_chat` | Group chat messaging (0.6): messages, unread counts, chat RPCs, the Realtime channel, 30-day cleanup. Ships switched off |
| `20261112000000_games_realtime` | Live game lists (1.0 refresh): a Realtime ping on `campus:<id>:games` naming the games or spots that changed, so open phones on that campus re-read just those |
| `20261113000000_guest_games` | Guest browsing (1.0, R7-15): `guest_games(p_university)`, a campus's open games without names, notes or meet-up spots, the only game read `anon` has |
| `20261114000000_invites_and_beta` | Invite-only with a waitlist and the beta tester badge (1.0, N37): `private.invites`, 3 codes per member, `my_invites()`, `redeem_invite(p_code)`, `waitlist_position()`, `private.grant_invites`, the invite FYI alert, `mark_beta_tester()` and `is_beta_tester` on `my_profile` and `game_attendees` |
| `20261115000000_waitlist_sync` | One waitlist with the website (N38): `signup_requests.source`, `waitlist_join` and `waitlist_export` for the website's Apps Script (anon, secret-checked), the push to the Sheet on every change, website joins in `waitlist_position()`, and the approval alert when a website email creates its account |

| `20261116000000_notifications` | Push notifications: device tokens, preferences, synced bookmarks, the outbox, producers, claim and cron. Ships switched off |
| `20261119000000_security_fixes` | Security review fixes: RSVPs, `has_blocked_attendee` and `join_game` no longer reveal a blocker's games; banned accounts read nothing; allowlisted password sign-ups wait for approval; sign-up alerts mask emails; device tokens bound to their install; signed-out callers limited to `guest_games` and the waitlist RPCs |
| `20261122000000_notification_order_and_latency` | Ordered v2 claims and APNs sends per phone, ten-second batching, five/ten-second retries |
| `20261120000000_chat_push_blocks` | Chat pushes no longer name a member who's in a blocked pair with the recipient (`private.chat_others`) |
| `20261121000000_block_privacy` | Host/player blocks remove active RSVPs in either direction, old block pairs are reconciled, activity RLS hides blocked actors, and both notification claim protocols recheck all queued identities and current membership |
| `20261123000000_chat_mentions` | Group chat @mentions: `chat_messages.mentions`, `send_message(…, p_mentions)` (old signature replaced, defaulted), `mentions` on `game_messages`, and the `chat_mention` push, which ignores the chat switch, mute and quiet hours but not blocks, membership, `chat_enabled` or reads (NOTIF §3.5) |
| `20261124000000_delete_signup_request` | Deleting an account also deletes its `private.signup_requests` row, so the email doesn't outlive the account; the Sheet hears 'removed' |
| `20261125000000_master_invites` | Team invite codes many people can use, with an optional limit and end date: `private.create_master_invite` / `revoke_master_invite`, typed into the same field as a member's code (Invites below) |
| `20261125000100_recurring_plans` | Weekly open plans with no host: the house account "masUNO", `private.recurring_plans`, the `post-recurring-plans` job (every 15 min), `private.cancel_recurring_game`; `games.going_count` may be 0 (Weekly open plans below). Applied by hand to dev and prod on Nov 24 |
| `20261126000000_activity_catalog` | Server-driven catalog (1.0): `activity_kinds`, colors, art and `min_app_version` on `activities`, `activity_catalog(p_app_version)`; a row policy keeps 0.9 on the five sports |
| `20261126000100_round_nights` | Round nights (1.0): `rotation_*` on `games`, optional round parameters on `create_game` / `update_game`, `game_rotation` |
| `20261126000200_esports_at_1_0` | Esports (Valorant, CS:GO, League) and its kind need 1.0 |
| `20261127000000_props` | Props after every plan and the opt-in monthly leaderboard (1.0), behind `app_config.props_enabled` |
| `20261128000000_email_codes` | Email codes (1.0, N39): the request starts when the sign-up code is entered (`auth_users_email_verified` → `private.signup_verified`), `signup_requests.verified_at`, `signup_status()` answers `'unverified'`, `app_config.signup_auto_approve` and `private.set_signup_auto_approve`, the hourly `delete-unverified-signups`, and accounts waiting from before enter a code on their next sign-in |
| `20261128000100_email_codes_fail_closed` | Email codes fail closed: a password account confirmed without a code (Confirm email off, or made in the dashboard and not allowlisted) waits for approval as in N36, with an alert saying it isn't verified; a password account with no record waits; `approve_signup` approves one with no request |
| `20261130000000_gta6` | GTA 6 joins the esports titles (1.0) |
| `20261130000100_feedback` | In-app feedback (1.0): `public.feedback` (team-only), `send_feedback(p_kind, p_message, p_app_version, p_device)` with 5 an hour, and an alert with the message to the report webhook. Applied by hand to dev on Nov 30 |
| `20261130000200_more_esports` | Eleven more esports titles (1.0): Minecraft, Fortnite, Deadlock, Rocket League, Tekken, Street Fighter, Roblox, Mario Kart, Super Smash Bros., Overwatch, Marvel Rivals. Applied by hand to dev on Nov 30 |
| `20261130000300_virtual_plans` | Virtual plans (1.0): `activity_kinds.supports_virtual` (esports), `games.is_virtual` and `is_virtual` on `game_cards`, `p_is_virtual` on `create_game` / `update_game` (old signatures replaced, defaulted; null on an edit keeps it). A virtual plan is "Virtual", "Online" at the host's campus center, with no meet-up spot |
| `20261203000000_illinois_tech` | Illinois Tech as an open campus: email codes, exact domain `hawk.illinoistech.edu` only (`@illinoistech.edu` joined in `20261215000000`), `America/Chicago`. Applied by hand to dev on Dec 3 |
| `20261204000000_regions` | Regions (1.0): `universities.region` (Tec `monterrey`, Illinois Tech `chicagoland`, demo `demo`); seeing, joining, chat, saving, reports and props open to the whole region; profiles visible across the region, the house account everywhere; interest tips region-wide for virtual plans only; live updates on `region:<region>:games` as well as `campus:<id>:games` (0.9); `host_school` on `game_cards`, `region` on `university_lookup`. Guest browsing, the leaderboard and win-back stay per campus |
| `20261204000100_recurring_virtual` | Weekly plans can be online (`is_virtual`, no place) and round nights (`rotation_*`); rows are checked like an app plan when added |
| `20261204000200_join_info` | Join details (1.0): `private.game_join_info`, `join_info(p_game_id)` for the host and players going, `set_join_info(p_game_id, p_info)` for the host (200 characters, text filter; an edit is a meet-up change) |
| `20261205000000_online_map` | Online view (1.0): `online_map_places` (countries and cities on the drawing: `us`, `mx`, `chicagoland`, `monterrey`), `universities.country`/`city`; online plans visible to and joinable by every signed-in student in any region (not the demo campus's), with their people; `host_country`/`host_city` on `game_cards`, `university_country`/`university_city` on `my_profile`; online plans also ping `online:games` |
| `20261206000000_full_plans_on_map` | Full plans stay on the map (docs/FULL_PLANS_AND_JOIN_LOCKOUT.md): `guest_games` no longer leaves out full games; the app's map read stops filtering `spots_left > 0` |
| `20261206000100_join_lockout` | Join lockout (docs/FULL_PLANS_AND_JOIN_LOCKOUT.md): `private.join_strikes`; `leave_game` adds a strike for leaving within 2 hours of joining; past 3 a day `join_game` raises `join_locked` for 5 min, 15 min, 1 hr, then 24 hr; `my_profile` gains `join_locked_until` and `join_strikes` |
| `20261206000200_guest_online` | Guests browse online plans: `guest_online_games()`, every open campus's online plans without names; `guest_games` leaves online plans out (it passed them off as in-person pins); `online_map_places` readable by `anon`; `country`/`city` on `university_lookup` |
| `20261207000200_push_secret_key` | Push delivery with Supabase's new secret keys: `drain_if_due` sends Vault `service_role_key` on the `apikey` header; send-push has `verify_jwt = false` and checks the key against `SUPABASE_SECRET_KEYS` itself. Vault `service_role_key` must hold the project's `sb_secret_` key (pushes failed with 401 from Nov 18 until this) |
| `20261208000000_blocked_signup_demand` | Blocked sign-up demand (no app change): the auth hook records each refused sign-up in `private.blocked_signups` as domain + HMAC of the address (key in Vault `blocked_signup_hash_key`, made by the migration), never the address; a first-attempt alert per new school domain and the Monday `blocked-signup-digest` to the account channel; `private.blocked_signup_demand` (Blocked sign-ups below) |
| `20261208000100_global_campus` | One global map (no app change): every campus but the demo in region `global`; a `.edu`/`.edu.mx` address with no campus yet signs up, and `private.signup_verified` makes its campus (`universities.auto_created`) once the code is entered; `app_config.auto_open_school_domains`; `private.update_campus`; `guest_games` shows the whole region; `complete_profile` makes a missing campus first; UIC, DePaul, Loyola, UChicago and Northwestern added (Campuses below) |
| `20261212000000_chat_1_2` | Chat in 1.2: reactions, read receipts and last active behind one switch, GIFs (`app_config.gifs_enabled`), and a chat tag (`set_flair`). Deploy before the 1.2 build |
| `20261215000000_illinoistech_email` | `@illinoistech.edu` addresses join the Illinois Tech campus (no app change): `private.campus_email_domains` holds a campus's extra domains, used by the auth hook, the website form and `complete_profile` (Campuses below) |
| `20261220002334_metrics_views` | Dashboard-only metrics (B17): `metrics_totals` and `metrics_daily` (sign-ups, onboarding, active, plans, joins, reports; demo campus left out; days in Monterrey time), closed to `anon` and `authenticated`. Applied by hand to prod on Dec 20 and added here so prod's history matches |
| `20261221000000_four_campuses` | UIUC (`illinois.edu`, plus `uiuc.edu`), NIU (`students.niu.edu`, plus `niu.edu`), College of DuPage (`dupage.edu`, plus `cod.edu`) and Boston University (`bu.edu`) named and placed (no app change); Online-view cities Champaign, Boston and New York, Princeton's campus moved to New York (Campuses below) |
| `20261222000000_open_plan_host` | Online weekly open plans get a host (no app change): the first to join, then the next when they leave (`private.assign_open_host`), with a `host_assigned` push. Deploy `send-push` with it (Weekly open plans below) |
| `20261222000100_open_plan_flag` | `game_cards.is_open_plan` (1.2.1): the app shows an open plan's host Leave and only the fields they can change. Deploy before the 1.2.1 build |
| `20261229000000_wind_down` | Wind-down cleanup (no app change): the auth hook lets in email sign-ups only; `recurring_plans.last_date`, set to Jan 15, 2027 on the existing rows; `purge-cron-history` keeps a week of `cron.job_run_details`; dev's Online view samples deleted |

## Local setup

1. Install the Supabase CLI and Docker, then run `supabase start`.
2. `supabase db reset` applies the migrations and `seed.sql` (Tec test hosts and games).
3. To sign in locally, create `official.masuno.app+local1@gmail.com` in Studio (Authentication → Add user, auto confirm on). The hook lets it in because `seed.sql` allowlists it.
4. `supabase test db` runs the pgTAP tests in `tests/database` (auth hook, game rules, RLS and grants, blocks, bans, reports, account deletion, group chat and mentions, invites and the beta badge, the website waitlist sync). CI runs the same on every PR that touches `supabase/` (`.github/workflows/database.yml`). The two-phone last-spot race stays a manual check in `docs/QA.md`.

### Notification test tooling

Use Node 26, matching CI. Run `npm ci --ignore-scripts --prefix supabase/functions`, then
`npm --prefix supabase/functions run check` and `npm --prefix supabase/functions test`.
The scoped TypeScript project supplies Node types for the tests and shared helpers, including
their `node:` imports. Deno Edge entrypoints remain checked separately with
`deno check --no-lock supabase/functions/send-push/index.ts`.

## Automatic hosted sync

[Sync Supabase](../.github/workflows/backend-sync.yml) replaces the old keep-awake job.
Database/pgTAP/concurrency tests and Edge Function checks run first, then it applies pending
migrations and deploys all local Edge Functions:

- **masuno-dev** on every PR (opened, pushed to, reopened), daily at 15:00 UTC from `main`, and on
  manual runs. Try database changes there from any branch.
- **masuno-prod** only when a PR is **merged into `main`**, from the merged commit. Pushing to a
  branch or a PR, or merging into any other branch (`path-to-1.0` included), never touches prod.
  It runs after dev even if dev fails: dev often holds migrations still being tried on other
  branches, and the PR's pushes already tried this one there. Don't merge a PR whose "Sync
  Supabase" is red. To deploy prod by hand, run the workflow from `main` with "Also deploy
  masuno-prod" ticked.
- The daily run also reads prod's migration history, without changing it, so prod doesn't pause.

PRs from forks run validation only because GitHub does not expose deployment credentials to them.

Repository configuration (Settings → Secrets and variables → Actions):

- Secret `SUPABASE_ACCESS_TOKEN`: a Supabase deployment token with access to both projects,
  including database migration and Edge Function deployment permissions. Store it directly in
  GitHub; never commit it or put it in a workflow log.
- Variable `DEV_SUPABASE_PROJECT_REF`: `glpzvcddfezmwnkpfiml`.
- Variable `PROD_SUPABASE_PROJECT_REF`: `lfgmjurmiyhzfruegeji`.

The workflow serializes runs and deploys prod only from a merge or a manual run. It previews migration
history before applying it and never resets the databases, changes recorded migration history,
loads seed data, or overwrites hosted Auth/Vault settings. Existing APNs and webhook secrets stay
in Supabase. Since PRs deploy to the shared projects, keep applied migrations in subsequent PRs
and merge them promptly: a later checkout missing an already-applied migration fails on history
drift and requires restoring that migration file, rather than an automatic history repair.

## Hosted project checklist (masuno-dev, then masuno-prod)

Migrations don't carry dashboard settings, so do these on each project (B2, B12):

1. `supabase link --project-ref <ref>`, then `supabase migration list --remote` and
   `supabase db push --remote --dry-run`. Review the pending migrations, apply them with
   `supabase db push --remote`, then `supabase functions deploy delete-account`.
   CLI v3 defaults database commands to the local stack; `--remote` explicitly selects the linked project.
   Also `supabase functions deploy send-push`. Set secrets `APNS_KEY_P8`, `APNS_KEY_ID` and `APNS_TEAM_ID`
   (never commit them). In the SQL editor:
   `select vault.create_secret('<secret key>', 'service_role_key');` (the project's **secret key**,
   `sb_secret_…` from Settings → API Keys, not the legacy `service_role` JWT: the drain sends it on the `apikey`
   header and send-push refuses anything but one of the project's secret keys, `20261207000200_push_secret_key`;
   to change it, `select vault.update_secret(id, '<secret key>') from vault.secrets where name = 'service_role_key';`) and
   `select vault.create_secret('https://<ref>.supabase.co/functions/v1/send-push', 'send_push_url');`.
   Leave `push_enabled` false until a phone has registered and `docs/QA.md` §12 passes, then
   `update public.app_config set value = 'true' where key = 'push_enabled';`.
2. **Auth → Hooks:** register `public.before_user_created` as the **Before User Created** hook.
3. **Auth → Providers → Email:** on, with **Confirm email on** and sign-ups allowed, **Minimum password
   length 8** (the app checks the same; `config.toml` only sets it locally), **Email OTP length 6** and
   **Email OTP expiration 900** seconds (N39). "Confirm email" itself is under **Authentication → Sign In /
   Providers → User Signups**, with its own Save; reload to check it stuck. On prod it waits for **release
   day** (below): builds before 1.0 need a session straight back from `signUp`, so they can't sign up once it's
   on. Until then the email-code migrations are safe on prod: a new sign-up just joins the waitlist.
   **Auth → Emails → Templates:** paste `supabase/templates/confirmation.html` into "Confirm signup" and
   `recovery.html` into "Reset password", with the subjects from `config.toml`. They show the code
   (`{{ .Token }}`) and no link; Spanish when the app sent `locale: es`.
   **Auth → Emails → SMTP Settings:** custom SMTP is required: Supabase's own mailer only sends to the
   project's team. masUNO sends from the team Gmail: host `smtp.gmail.com`, port `465`, username the full
   Gmail address, password a Google **App Password** for that account (Google Account → Security → 2-Step
   Verification must be on → App passwords; never the account password), sender email the same Gmail
   address (Gmail replaces any other From address), sender name `masUNO`. The App Password lives only in the
   dashboard and the shared password manager. Use the same account on dev and prod, or a second Gmail for dev.
   **Auth → Rate Limits → "Rate limit for sending emails":** 60 an hour. Gmail sends to at most about 500
   recipients a day from a personal account (2,000 with Google Workspace), shared between dev, prod and
   anything else that account sends, and over that it stops sending for up to a day. Raise this only on a
   Workspace account.
   Account alerts (sign-ups waiting, invite and team-code joins) go to their own Discord channel:
   `select vault.create_secret('<account-channel-webhook-url>', 'signup_alert_webhook_url');`.
   Without it they fall back to the reports channel (step 6).
   Leave **Providers → Azure** off: the app has no school SSO (SPEC N40).
4. **Auth → URL Configuration:** add `masuno://auth-callback` to Redirect URLs.
5. **Auth → Users:** create the three allowlisted password accounts with "Auto confirm" on: `official.masuno.app+review1@gmail.com`, `+review2`, `+qa1`. Passwords go in the shared password manager.
   Accounts made here skip the sign-up hook and are sent no code, so they're in straight away. The addresses
   are public in a migration, but signing up with one from the app now needs the code from that inbox (N39).
   App Review often tests Delete account. If a review account is deleted, create it again here the same
   way before the next submission, and check it still lands on the demo campus.
6. **Report alerts (Discord) — set up on masuno-dev and masuno-prod (Nov 11).** On a new project,
   create a Discord channel webhook (Channel settings → Integrations → Webhooks → New Webhook),
   then in the SQL editor run
   `select vault.create_secret('<reports-channel-webhook-url>', 'report_alert_webhook_url');` and
   `select vault.create_secret('https://supabase.com/dashboard/project/<ref>/editor', 'report_alert_dashboard_url');`.
   File a test report and confirm the alert arrives within a minute. Without the first secret,
   reports still save and Postgres logs a warning.
7. Check **Integrations → Cron** shows `refresh-demo-campus` (daily, 00:15 Monterrey), `purge-old-chat` (daily, 00:45) and `post-recurring-plans` (every 15 minutes).
8. **Group chat (0.6).** `db push` leaves it off. Check **Realtime → Policies** lists "game members receive chat
   broadcasts" on `realtime.messages`; if the push logged "realtime.messages is missing", open Realtime once in the
   dashboard and run that `create policy` block from the migration by hand. Then turn chat on with
   `update public.app_config set value = 'true' where key = 'chat_enabled';`, run `docs/QA.md` §8 with two phones, and
   set it back to `'false'` if anything fails. The app reads the switch at launch. 0.5 ignores it and keeps the
   read-only chat, so people on 0.5 don't see messages from people on 0.6.
9. **Website waitlist sync (N38).** In the SQL editor, make one random secret of 32 or more characters
   (for example `select encode(extensions.gen_random_bytes(32), 'hex');`) and store it with the Apps
   Script's web app URL:
   `select vault.create_secret('<random 32+ chars>', 'waitlist_sync_secret');` and
   `select vault.create_secret('https://script.google.com/macros/s/<deployment id>/exec', 'waitlist_sync_url');`.
   Give the same secret to whoever deploys the website's Apps Script (Script Property `WAITLIST_SYNC_SECRET`,
   with `SUPABASE_URL` and `SUPABASE_ANON_KEY`), through the password manager, never in chat or a repo.
   Use the production project for the live website; dev needs a separate Sheet and deployment so its
   test accounts never enter the production waitlist. In the website repo's updated `apps-script/Code.gs`,
   run `checkSync()` to validate the properties without creating a signup, then `setupSync()` to add
   headers, install the hourly trigger and reconcile existing rows. Approve the Google permissions.
   Publish a new version of the existing Apps Script deployment to keep its `/exec` URL unchanged.
   Join on the website with a school email and confirm the row appears in `private.signup_requests` with
   `source = 'website'`, and that the Sheet's "App status" fills in within a minute. Without the secrets,
   `waitlist_join` and `waitlist_export` refuse every call, nothing is pushed, and Postgres logs a warning on
   each change. To change the secret, update it in Vault (`select vault.update_secret(id, '<new>') from
   vault.secrets where name = 'waitlist_sync_secret';`) and in the Apps Script together.
10. **Prod only:** the scheduled `keep-prod-awake` job in `.github/workflows/backend-sync.yml` keeps the free project from pausing. It needs the `SUPABASE_ACCESS_TOKEN` secret and the `PROD_SUPABASE_PROJECT_REF` variable, and no API key. Also run `supabase db dump` weekly into private storage (it contains personal data).

## Release day for 1.0 (email codes and the version gate)

Do these on **masuno-prod**, in this order, and only once 1.0 is **live on the App Store**: approved,
released, and showing in the store listing (allow a few hours). Raising the minimum version earlier shows
every current user **Update masUNO** ("This version is no longer supported"), which blocks the whole app,
with nothing to update to.

1. Check that `20261128000000_email_codes` and `20261128000100_email_codes_fail_closed` are applied (the merge
   into `main` applies them) and that Gmail SMTP, the two templates, OTP length 6 / expiry 900 and the
   60-an-hour email limit are set (hosted checklist step 3).
2. In the SQL editor, check the project name first, then:
   `update public.app_config set value = '"1.0"' where key = 'min_supported_version';`
   (the inner double quotes are needed: the value is JSON text, like `"0.5"`). Check it with
   `select value from public.app_config where key = 'min_supported_version';`, which should show `"1.0"`.
3. **Authentication → Sign In / Providers → User Signups:** turn **Confirm email** on, save, reload and check.
4. Sign up on a phone with an alias of the team Gmail that's on the allowlist (or a teammate's Tec address)
   and check the code arrives.

To undo the version gate, run step 2 with `'"0.9"'`. If Confirm email has to go off again (say, Gmail's daily
limit), sign-ups keep working but wait for approval with an "email NOT verified" alert. To see the gate
before release, run the app with `-screen update`.

## Sign-up approvals

Students sign up with their school email and a password and enter the 6-digit code emailed to it (N36, N39).
Nothing is recorded until the code is in. Then each new one posts "New sign-up waiting for approval (email
verified)" to the team Discord with a masked address (`a•••@tec.mx`) and two lines to paste into the SQL
editor. The lines name the request by its id and look the email up there, so no address is stored in Discord.
By email, when you have it:

- Approve: `select private.approve_signup('<email>');`
- Reject: `select private.reject_signup('<email>');` deletes the unapproved account, so the address can ask again.
- Everyone still waiting: `select email, requested_at from private.signup_requests where approved_at is null order by requested_at;`
- Approve everyone waiting: `update private.signup_requests set approved_at = now() where approved_at is null;` (one statement, so the Sheet gets one update instead of one per person). To let everyone in from now on instead, open sign-up (below).
- Approve someone who joined on the website before they have an account: `select private.approve_signup('<email>');` works the same. When they create their account in the app it goes straight in, with no alert.

The website's waitlist is the same queue (N38). A school email that joins on the website appears here with
`source = 'website'` and the time it joined, which is its place in line; there's no alert, because there's no
account to approve yet. When the person creates their account in the app, the usual alert arrives, and the
request keeps its website time and source. Rejecting a website request that has no account just removes it
(and its Sheet row says "Removed"). Non-school emails stay in the Sheet as launch news and never appear here.

The code proves the person owns the address, so approving is a question of how fast to let people in, not
of vouching for them. An alert that says **email NOT verified** means the account got in without a code:
"Confirm email" is off on that project (turn it back on), or someone made a non-allowlisted account in the
dashboard. Nothing gets in unrecorded either way: those accounts wait like any other. If the alert doesn't arrive, the request is still in the table and Postgres logs a
warning. Students reset a forgotten password themselves, with a code from **Forgot your password?** on Sign in.

**Opening sign-up.** `select private.set_signup_auto_approve(true);` makes the code enough to get in: every
verified account goes straight in (the channel gets "a•••@tec.mx joined" FYIs), and everyone verified and
already waiting is let in at once, each with the "You're in" push. Website joins with no account keep waiting
until they sign up. `select private.set_signup_auto_approve(false);` goes back to invite-only; nobody already
in is affected. Invite codes work either way.

- Waiting but never entered a code (website joins, and accounts from before 1.0): `select email, source from private.signup_requests where approved_at is null and verified_at is null;`
- Accounts that never entered their code are deleted after a day by the hourly `delete-unverified-signups`, unless they hold a waitlist place. They can sign up again.

### Invites (1.0)

Sign-up is invite-only from 1.0 (N37): the wait above is the waitlist, and a member's invite code skips it.
Every member has 3 codes in the app. When someone uses one, the same channel gets an FYI instead of a
request: "<email> joined with Ana G.'s invite." The account is approved already, so the "waiting for
approval" alert its sign-up posted a moment earlier needs nothing.

- Give someone more codes: `select private.grant_invites('<email>', 5);` (they show up the next time the person opens their invites).
- Who invited whom: `select email, invited_by, approved_at from private.signup_requests where invited_by is not null order by approved_at desc;`
- A member's codes: `select code, redeemed_email, redeemed_at from private.invites where inviter_id = '<user id>';`

More than 5 wrong codes in an hour locks that account's redeeming until the hour is up. Banning a member
stops their unused codes working.

**Master codes** (`20261125000000_master_invites`) work for any number of people, typed in the same field
as a member's code, so every app version takes them. Each use posts "<email> joined with the team code
MASUNO (3 used)". Anyone with a school email who sees one gets in, so give it a limit or an end date when
it's going somewhere public. Letters (no accents) and digits, 4 to 32 of them; case, spaces and dashes don't matter.

- Make one: `select private.create_master_invite('MASUNO');`, or with a limit, an end date and a note:
  `select private.create_master_invite('POSTERS', 50, now() + interval '30 days', 'launch posters');`
- Turn one off (people it let in stay in): `select private.revoke_master_invite('POSTERS');`
- How they're doing: `select m.code, m.note, m.max_uses, m.expires_at, m.revoked_at, count(u.id) as uses from private.master_invites m left join private.master_invite_uses u using (code) group by m.code order by m.created_at;`
- Who used one: `select email, redeemed_at from private.master_invite_uses where code = 'POSTERS' order by redeemed_at;`

## Campuses

Since `20261208000100_global_campus`, every campus but the demo is in one region, `global`: every student
sees, joins, chats in and gives props in every plan, and guests browsing any campus see the whole map. Kept
per campus: the props leaderboard, win-back pushes, in-person interest tips and weekly open plans. No app
change was needed: the app only uses the region to name its live-update channel.

**Who can sign up.** An address at an open campus, as before, or a school address whose school has no
campus yet: `.edu` (opens in the US) or `.edu.mx` (opens in Mexico). Refused: personal email, other
countries' schools, a domain next to an existing campus's (`northwestern.edu` next to
`u.northwestern.edu`), and closed campuses. Refused
addresses are counted (Blocked sign-ups below). Sign-up stays invite-only: new schools' students join the
same waitlist.

**New campuses.** Once a new school's first student enters their emailed code, a campus is made for the
domain: the domain as its name (`ucla.edu`), a short name from it (`UCLA`, `Stanford`), and Illinois Tech's
(US) or Tec's (Mexico) place, time zone and Online-view city. The account channel says "New campus …". Name
and place it from the SQL editor (null keeps a value; the demo campus is refused):

    select private.update_campus('ucla.edu', 'University of California, Los Angeles', 'UCLA', 34.0689, -118.4452, 'America/Los_Angeles');

Campuses still waiting for a name: `select email_domain, name, short_name from public.universities where auto_created;`.

**Named campuses.** Tec, Illinois Tech, the Chicagoland five (UIC, DePaul, Loyola, UChicago, Northwestern),
and since `20261221000000` UIUC (Champaign), NIU and College of DuPage (Chicagoland) and Boston University (Boston).
Princeton (named by hand) is in New York on the Online view. A new city needs a row in `online_map_places`
(`x = (lng + 180) / 360`, `y = (80 - lat) / 140`) before a campus can name it.

**More than one domain.** A campus can take extra domains: `illinoistech.edu` signs up on the Illinois Tech
campus next to `hawk.illinoistech.edu`, staff included. The app keeps showing the campus's own domain. Closing
the campus closes them all. Remove one with `delete from private.campus_email_domains where domain = '…';`
(people already in stay in). Add one, if the domain isn't a campus already, with:

    insert into private.campus_email_domains (domain, university_id)
    select 'northwestern.edu', id from public.universities where email_domain = 'u.northwestern.edu';

**Turning things off.**
- Stop new schools opening: `update public.app_config set value = 'false' where key = 'auto_open_school_domains';` (`'true'` to resume). Existing campuses aren't affected.
- Close one school: `update public.universities set signup_enabled = false where email_domain = '…';`.
- Keep a school's plans to itself (for example, Illinois Tech only): `update public.universities set region = 'iit' where email_domain = 'hawk.illinoistech.edu';`. Students pick up the new live-update channel the next time they open the app.

**The demo campus** (`demo.masuno.invalid`, App Review) is left out of all of this: it keeps region `demo`,
stays closed, its plans are seen by nobody else, and `update_campus` refuses it.

## Blocked sign-ups

When the auth hook refuses an address (the app says "masUNO isn't open at your school yet."), it records
the domain, a keyed hash of the address (HMAC-SHA256, key in Vault `blocked_signup_hash_key`), the sign-in
method and why (`20261208000000_blocked_signup_demand`). The address itself is never stored, so nobody can
be contacted from this; the hash only counts people. One row per person per domain: retries bump
`attempts`. Rows not seen for a year are deleted by the digest.

- **Why:** `unknown_school` (no campus has the domain), `closed_campus` (a campus that isn't open, or the
  demo), `near_miss` (an open campus's domain with the wrong sign-in method or pattern, or a sub- or parent
  domain of one, like `northwestern.edu` for `u.northwestern.edu`): students we may already serve.
- **Alerts:** the first attempt from a new domain posts to the account channel (`signup_alert_webhook_url`,
  else the reports one), with no address. Free mail providers (gmail.com, outlook.com, …) never alert and
  are one "personal email" line in summaries. At most 5 new-domain alerts an hour.
- **Weekly:** Mondays 15:00 UTC the `blocked-signup-digest` job posts the week's top 10 domains with
  all-time totals, and nothing on a quiet week. Run it by hand: `select private.post_blocked_signup_digest();`.
  Pause it: `select cron.unschedule('blocked-signup-digest');`.
- **Anytime:** `select * from private.blocked_signup_demand;` (people, attempts, people in the last 7 and
  30 days, first and last seen, per domain).

## Weekly open plans

Weekly plans with no host (`20261125000100_recurring_plans`): suggested hangouts anyone can fill. The
`post-recurring-plans` job runs every 15 minutes. For each active row in `private.recurring_plans` it
posts that week's plan as an ordinary game, so 0.9 shows them with no app update. Only one plan per row
is upcoming at a time, and the next week appears once the current one ends. People with that sport in
their interests get the usual "New … at Tec" push.

0.9 needs a host on every game, so these games are hosted by the house account **masUNO** (shown as "masUNO T."
on cards, "masUNO" elsewhere). Nobody can sign in as it. It isn't a player: plans start with 0 going, and it
never appears in Who's going or the chat and gets no notifications. Weeks nobody joined are deleted a day
after they end. Weeks people went to stay in their Past.

The plans aren't in the migration, so test databases never post them. These are the ones on dev and prod
(Nov 24). CDB II is from the Wellness Center list and Apple Maps:

```sql
insert into private.recurring_plans (university_id, host_id, activity_slug, title, weekday, local_time,
                                     duration_minutes, capacity, notes, place_name, place_address, lat, lng)
select u.id, '5e000000-0000-4000-8000-000000000001', v.slug, v.title, v.weekday, v.local_time, v.minutes, v.spots,
       'Plan semanal abierto, sin anfitrión: únete para apartar tu lugar y nos vemos en la cancha.',
       'Centro Deportivo Borregos II (CDB II)', 'Calle Luis Elizondo 427, Narvarte, 64700 Monterrey, N.L.',
       25.65080, -100.28579
from public.universities u
cross join (values
    ('tennis',     'Tenis dobles abierto', 1, time '18:00', 60, 4),   -- Monday
    ('basketball', 'Básquet 5v5 abierto',  2, time '19:00', 60, 10),  -- Tuesday
    ('padel',      'Pádel dobles abierto', 3, time '18:00', 90, 4),   -- Wednesday
    ('soccer',     'Fútbol 7 abierto',     4, time '18:30', 90, 14)   -- Thursday
) as v(slug, title, weekday, local_time, minutes, spots)
where u.email_domain = 'tec.mx';
select private.post_recurring_plans();  -- post now instead of waiting for the next tick
```

- **See them:** `select p.title, p.weekday, p.local_time, p.active, g.id, g.starts_at, g.going_count, g.cancelled_at from private.recurring_plans p left join private.recurring_plan_games l on l.plan_id = p.id left join public.games g on g.id = l.game_id order by p.weekday, g.starts_at;`
- **Skip a week (holiday):** `select private.cancel_recurring_game('<game id>');`. Everyone going is told, and the job posts the following week.
- **Change the time, spots or text:** update the row. The change applies from the next week posted. To change the week already up, skip it, or update that game directly.
- **Last day:** `last_date` is the last campus day a plan is posted for; null keeps it going. The existing plans end on Jan 15, 2027. To carry on after that: `update private.recurring_plans set last_date = null;`.
- **Pause or stop one:** `update private.recurring_plans set active = false where title = '…';`. The week already posted stays, so skip it too if needed.
- **Online or round-night rows (1.0, `20261204000100_recurring_virtual`):** set `is_virtual = true` and leave the place columns null to post at the campus center as "Online". Set the four `rotation_*` columns for a round night, with `duration_minutes` equal to its rounds plus breaks. A row the app couldn't have made (wrong length, a kind that can't be online) is refused on insert, so a bad row never stops the job.
- **Who hosts an online one (`20261222000000_open_plan_host`):** the first person to join, so someone can add the party code. They can edit only the notes and join details, and Leave or Cancel takes only them out: the next person who joined takes over, or masUNO when nobody can. In-person plans keep no host. Don't write "no host" in an online plan's notes.
- **Later: ping pong and e-sports at the Wellness Center** (Av. Junco de la Vega 2501, Tecnológico, 25.65208, -100.28871). Add these only once an app version people have knows those sports. 0.9 doesn't, and e-sports is 1.0-only (`20261126000200_esports_at_1_0`).

## Moderation

- New reports post to the team Discord (step 6 above). Act within 24 h and set `resolved_at`.
- Ban: `update public.profiles set banned_at = now() where id = '<user id>';`. Every write RPC then fails with `suspended`, and reads return nothing but the account's own profile, blocks, bookmarks and preferences.
- Hide a chat message: `update private.chat_messages set deleted_at = now() where id = '<message id>';`. A message report has `message_id` and a copy of the text in `message_body`.
- Turn chat off everywhere: `update public.app_config set value = 'false' where key = 'chat_enabled';`.
- Add a filtered word: `insert into private.blocked_words (word) values ('<lowercase, no accents>');`.

## Production secrets

The Edge Function needs Supabase-managed `SUPABASE_URL`, `SUPABASE_ANON_KEY` and `SUPABASE_SERVICE_ROLE_KEY`. Never put the service-role key, the webhook URL or the waitlist sync secret in the iOS app or in source control.

Run the two-session last-spot, RLS/block, suspension and account-deletion checks in `docs/QA.md` before release.

## Build 2 delivery protocol rollout

`20261117000000_delivery_fencing_and_realtime.sql` is a forward migration. Apply it before
publishing the updated `send-push` function: that function requires `claim_notifications_v2`
and `complete_notifications_v2`. The migration keeps legacy wrappers so the existing sender
continues to operate during the transition. Do not deploy the new sender ahead of the SQL.
Keep `verify_jwt = true`; the sender also compares the bearer token directly with its configured
service-role key.

A v2 claim includes an opaque `claim_token`. Every completion/release includes that token;
expired or duplicate workers cannot complete a newer attempt or remove its device tokens.
Legacy-to-legacy claims retain their earlier limitations, so finish deploying the v2 sender.
Actual APNs sends have a global cap of 8, a 5-second request/body deadline, and a 25-second
batch budget. Each phone has a sequential lane; a retry holds its later alerts. The SQL claim
lease remains ten minutes for worker recovery, with stale attempts fenced by claim tokens. A row succeeds if at least one device succeeds, preserving the previous policy.

The user-authorized activation on 2026-11-16 deployed this protocol to both projects, in dev →
prod order. Forward migration `20261116000100_align_campus_realtime.sql` first repaired dev's
recorded-migration-12 drift (old all-campus triggers/policy), then migration 17 installed fencing,
then the matching sender was deployed. Applied migration history was not rewritten.

Both projects now have chat/push enabled and active scheduled jobs. Production uses a Production
APNs key and dev uses a separate Sandbox key for `com.masuno.app`; keys remain outside the repo
and are installed as Edge secrets. Each dispatcher uses its own project's service-role JWT in
Vault. Gateway JWT verification remains enabled. Public config/auth checks and authenticated
sender checks pass; actual phone notification delivery still needs a registered device.
Dev is intentionally not connected to the production waitlist Sheet; configuring a dev Sheet
requires a separate Apps Script deployment.
See [QA.md](../docs/QA.md) for the remaining physical-device and two-phone delivery checks.

## Security migration rollout

The security migration uses version `20261119000000` because hosted projects already record
`20261117000000` for delivery fencing and `20261118000000` for host-roster reconciliation.
Apply it from the combined release history, retaining those previously deployed migration files.
A legacy device token with no install hash can be bound only by its current account; old clients
can still refresh their own registration and must unregister before switching accounts.

## Notification latency and ordering

Migration `20261122000000_notification_order_and_latency.sql` removes the old two-to-five-minute
batching delays: the first chat notification is immediately eligible; follow-ups, roster summaries,
game edits, and new-game alerts use at most ten seconds of batching. New messages keep an existing
pending deadline instead of continually postponing it. The ten-second drain schedule remains the
fallback for due rows. Retriable APNs errors back off five then ten seconds; unattempted rows behind
an earlier retry do not consume attempts. Scheduled reminders, quiet hours, preferences, and caps
retain their existing rules.

V2 claims use recipient locks and check earlier pending rows, preventing overlapping workers from
submitting later alerts first. Delivery keeps the returned order per device and parallelizes across
phones. APNs acceptance order is controlled here; arrival timing on a disconnected or sleeping
phone remains controlled by Apple. Confirm physical-device latency and display order in QA.
