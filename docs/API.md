# masUNO API contract

The boundary between the app and Supabase (SPEC §8.5), matched by the Swift protocols in
`MasUno/Data/` and the models in `MasUno/Models/`. A change to either side is one PR reviewed
by both coders. If this file and the spec disagree, this file wins.

**Status: frozen Fri Nov 6; sign-in amended the same day (SPEC N33), again Nov 11 (SPEC N36: email and
password with manual approval; school SSO kept but unused), and Nov 25 (SPEC N39: an emailed code proves the
address, and resets a password).** The backend (PR #12) and the live
repositories (B7) are built to this file and checked against `masuno-dev` by `LiveIntegrationTests`. From here
on, a change is a new migration plus the matching Swift change.

## Conventions

- All writes go through RPCs. Reads go through the views below, with RLS applied.
- RPC parameters are prefixed `p_`, so they can't clash with column names in plpgsql.
- RPCs are `security definer`, pin `search_path`, and check `auth.uid()` and `is_active()` first.
- Views use `security_invoker = true`; without it they run as their owner and skip RLS.
- Timestamps are `timestamptz`, sent as ISO 8601. IDs are `uuid`.
- The client sends `null`, not `''`, for an empty optional text. Limits apply after trimming.

## Errors

An RPC fails with `raise exception '<code>'`, so PostgREST returns the code as `message`
(`{"code":"P0001","message":"full"}`). The message is exactly the code, with nothing else in it.
`DomainError(serverCode:)` translates it; an unknown code shows a generic message.

| Code | `DomainError` | Meaning |
| --- | --- | --- |
| `not_authenticated` | `.notAuthenticated` | No valid session. Any RPC. |
| `suspended` | `.suspended` | `banned_at` is set. Any write RPC. The app shows the suspended screen. Reads return no rows except `my_profile` and your own blocks, bookmarks and preferences. |
| `pending_approval` | `.pendingApproval` | The account signed up with a password and hasn't entered its email code (N39) or hasn't been let in yet (N36, N37). Any write RPC, including `complete_profile`. The app shows the waitlist. |
| `full` | `.full` | No spots left. |
| `join_locked` | `.joinLocked` | Joining is locked for a while after too many quick leaves (`20261206000100_join_lockout`). |
| `cancelled` | `.cancelled` | The game is cancelled. |
| `ended` | `.ended` | The game has ended. |
| `blocked` | `.blocked` | Someone going is someone you blocked. Never because someone going blocked you: that would tell you where they'll be. A host in a blocked pair either way is `not_found`. |
| `not_found` | `.notFound` | No such game, or a block hides it from you. |
| `not_allowed` | `.notAllowed` | You aren't the host, the host tried to leave, or you tried to join a campus-only plan at another campus. |
| `limit_reached` | `.limitReached` | Already hosting 3 upcoming games. |
| `capacity_below_going` | `.capacityBelowGoing` | Players set below the number going. |
| `invalid_time` | `.invalidTime` | Start isn't in the future and within 7 days. |
| `invalid_text` | `.invalidText` | The text filter rejected a title, note, meet-up spot or name. |
| `invalid_input` | `.invalidInput` | Anything else out of range or malformed. |
| `chat_rules_required` | `.chatRulesRequired` | `send_message` before `accept_chat_rules`. The app shows "Before you chat". |
| `chat_disabled` | `.chatDisabled` | `send_message` while `app_config.chat_enabled` isn't `true`. |
| `gifs_disabled` | `.gifsDisabled` | `send_message` with a GIF while `app_config.gifs_enabled` isn't `true` (1.2). |
| `flair_reserved` | `.flairReserved` | `set_flair` with a word that could pass for a host or staff (1.2). |
| `rate_limited` | `.rateLimited` | More than 20 messages in a minute, or more than 5 wrong invite codes in an hour (`redeem_invite`). |
| `invalid_invite` | `.invalidInvite` | `redeem_invite`: no such code, already used, your own, or its member is banned (1.0). |

`redeem_invite` returns `invalid_invite` and `rate_limited` as its result instead of raising them, so the
wrong-try count isn't rolled back (Invites and the waitlist, below). The app maps them the same way.

Client-only: `.offline` (no connection) and `.unknown(code)`.

### Auth errors

These come from Supabase Auth and the auth hook, not from RPCs. `AuthService` (B5) maps them.

| Source | `DomainError` |
| --- | --- |
| Auth hook rejects the account, with message `email_not_allowed` | `.emailNotAllowed` |
| `ASWebAuthenticationSessionError.canceledLogin` (the person closes the web sheet) | None: back to Find your school, with no message |
| Callback says consent was denied or is required | `.schoolApprovalNeeded` (new) |
| Any other error from the web sheet or callback | `.signInFailed` (new) |
| `over_request_rate_limit`, or `over_email_send_rate_limit` (a second code within a minute) | `.tooManyAttempts` |
| `invalid_credentials` | `.invalidCredentials` |
| `user_already_exists` or `email_exists` on sign-up | `.emailTaken` (new, N36) |
| `weak_password` on sign-up | `.weakPassword` (new, N36) |
| `otp_expired` on a sign-up or reset code (wrong and expired codes both say this) | `.invalidCode` (new, N39) |
| `email_not_confirmed` on sign-in | `.emailNotVerified` (new, N39): the app sends a new code and opens Check your email instead of showing it |
| `same_password` when a reset sets the password it already had | None: treated as done |

OAuth failures come back in the callback URL's `error`, `error_code` and `error_description`, and
`auth.signInWithOAuth` throws them as `AuthError.pkceGrantCodeExchange`. B5 checks the exact text for a
hook rejection on `masuno-dev`. If admin consent is needed, Microsoft usually shows its own page in the
sheet, and closing it counts as a cancel, so `.schoolApprovalNeeded` only appears if Microsoft sends an
error back (B21 checks this).

## Reference data (readable by `anon`)

The version gate runs before sign-in, so these need a read policy for `anon`, not only `authenticated`.

| Table | Columns | Swift |
| --- | --- | --- |
| `app_config` | `key`, `value jsonb`; string keys `min_supported_version`, `support_email`, `privacy_url`; boolean key `chat_enabled` (0.6; 0.5 skips it) | `AppConfig` |
| `university_lookup` | see below | `University` |
| `activities` | `slug`, `kind`, `label_en`, `label_es`, `emoji`, `sort_order`, `postable`, `interest_selectable`, `active` | `Activity` |

`university_lookup` is a view used by Find your school: every campus that isn't `is_demo`, open or closed.
Columns: `id`, `name`, `short_name`, `email_domain`, `sso_provider`, `tenant_id`, `signup_enabled`,
`center_lat`, `center_lng`, `region` (1.0, `20261204000000_regions`; missing on an older server), `country`, `city`
(1.0, `20261206000200_guest_online`, so a guest's Online view opens on their campus's country; missing on an older
server) → `University`.
A null `sso_provider` is a campus that signs in with email codes only, like Illinois Tech; 1.0 lists it (0.9 and
earlier builds leave it out). A provider the build doesn't know is left out. This is how the launch campus stays data (SPEC §8.10). Closed
campuses stay listed so their existing accounts can sign back in; the auth hook stops new accounts there.
With exactly one row where `signup_enabled` is true, onboarding names that campus; otherwise the copy stays generic.
`tenant_id` is a record: Supabase sets the Azure tenant once per project, so the app doesn't send it.
Because views use `security_invoker`, `anon` needs a policy that hides `is_demo` rows and a column-level
grant limited to these columns, so `student_email_pattern` stays private.

`online_map_places` (1.0, `20261205000000_online_map`; readable by `anon` too since `20261206000200_guest_online`) is
the Online view's drawing:
`id` (a country's ISO 3166 code in lower case, so the app names it in the reader's language, or a city's id),
`kind` (`country`, `city`), `parent_id` (a city's country), `name`, `x`, `y` (0 to 1 across and down a flat world
from 180°W to 180°E and 80°N to 60°S), `span` (a country's: how much of the drawing's width the map shows when it
zooms there) → `OnlineMapPlace`. Seeded with `us`, `mx`, `chicagoland` and `monterrey`. `universities.country` and
`universities.city` point into it; a new city is two rows (the place, then the campus's columns) and no release.

`activities` is seeded with the slugs `basketball`, `tennis`, `soccer`, `volleyball`, `padel`,
which `Activity.builtIn` repeats as the offline fallback.

### Activity catalog (1.0)

Added by `20261126000000_activity_catalog`. The server decides which kinds of plan exist and how each
activity looks, within what the app ships. `activity_kinds` holds a kind's copy (`label_*`,
`item_label_*`, `title_placeholder_*`, `gear_*`), its `default_art` and `supports_rotation`.
`activities` gains `color`, `color_dark` ("#RRGGBB", ink must reach 4.5:1 on them), `art` (a `CourtKind`
name; null uses the kind's) and `min_app_version`; kinds have one too.

| RPC | Returns | Errors |
| --- | --- | --- |
| `activity_catalog(p_app_version text)` (also `anon`) | `jsonb`: `{"kinds": [...], "activities": [...]}`, every column of each row, by `sort_order` | — |

- **`activity_catalog`** → `ActivityCatalog` via `LiveCatalog.fetchCatalog()`, as `Catalog`. It leaves out
  any kind or activity whose `min_app_version` is above the calling build's version (versions compare
  part by part, so 1.0 > 0.9 and 0.10 > 0.9; one that can't be read counts as 0.5). Inactive rows come too, so old plans
  keep their look. The app caches the last catalog in the app group (`CatalogCache`), starts from it, and
  fetches again when the app comes back after an hour, or when a game names an unknown slug (once a minute).
- **0.9 and older** read `activities` directly. Its row policy shows them only rows whose activity and
  kind are at or under 0.9: the five sports, never esports.
- **Fallbacks:** a color the build doesn't get uses its asset colorset, then gray. An `art` it doesn't
  have uses the kind's, then the plain court. A kind it doesn't know is named after its slug.
- **Pushes:** chat pushes carry `game.emoji`, `game.color` and `game.color_dark`. The extension uses them,
  then the cached catalog, then `AvatarPalette`.
- Esports (`valorant`, `csgo`, `league`) and its kind are `min_app_version` 1.0 (`20261126000200`).

## Guests (1.0)

Added by `20261113000000_guest_games` (SPEC R7-15). Signed out, people browse the map and game details,
but names stay with verified students (SPEC §8.8): no host or attendees, no host's note, no meet-up spot,
no chat. Joining, saving, hosting and Who's going need an account. These two RPCs are the only game reads
`anon` has; `game_cards`, `games` and `rsvps` stay closed to it.

`guest_games(p_university uuid)` → `GameRepository.fetchGuestGames(campus:)`, as `Game` with `host` set to
`PersonSummary.hidden`. Callable by `anon` and `authenticated`.

| Column | Type | Swift |
| --- | --- | --- |
| `id` | `uuid` | `id` |
| `activity_slug` | `text` | `activity` |
| `title` | `text` | `title` |
| `starts_at`, `duration_minutes`, `ends_at` | `timestamptz`, `int`, `timestamptz` | `startsAt`, `durationMinutes`, `endsAt` |
| `capacity`, `going_count`, `spots_left` | `int`, `int`, `int` | `capacity`, `goingCount`; `spots_left` as in `game_cards` |
| `place_name`, `place_address`, `lat`, `lng` | `text`, `text`, `float8`, `float8` | `place` |
| `reposted_at`, `created_at` | `timestamptz?`, `timestamptz` | `repostedAt`, `createdAt` |
| `sort_at` | `timestamptz` | `coalesce(reposted_at, created_at)`; rows come newest first |

Rows are the in-person ones `fetchMapGames` reads for a student on that campus: not cancelled, not ended (full ones
included), starting within 7 days. Online plans stay out since `20261206000200_guest_online` (before it they came
back without saying they were online, so a guest saw them as pins at the campus center). A campus that `university_lookup` doesn't list (the hidden demo campus) or that has
`signup_enabled` off returns no rows, not an error. No `my_role`, `has_blocked_attendee` or `auto_repost`:
nothing comes back per viewer.

The app only ever calls `guest_games` with a campus from `university_lookup` where `signup_enabled`. With
one such campus it opens the map on it (no picker); with several it shows **Which campus?** first. Guests
do not listen on `campus:<id>:games`; they re-read `guest_games` on foreground and pull.

`guest_online_games()` (`20261206000200_guest_online`) → `GameRepository.fetchGuestOnlineGames()`: every open campus's
online plans (not the demo campus's, nor a closed one's), for a guest's Online view. Same columns, filters and order
as `guest_games`, plus `is_virtual` (always true), `host_school`, `host_country` and `host_city`, as on `game_cards`.
Callable by `anon` and `authenticated`. `GameStore` reads it with `guest_games` and puts both on the guest map; if it
fails, or the server is older and has no such function, the guest just sees no online plans. Joining one asks for an
account, as for an in-person plan, without the "Join anyway?" far-away question.

## Views

### `game_cards` → `Game`

One row per game. The view doesn't hide cancelled, ended or full games, because Event detail shows
them and game RPCs return them. RLS hides games whose host is in a blocked pair with the reader.

**Weekly open plans** (`20261125000100_recurring_plans`) are ordinary rows whose host is the house account,
"masUNO" (last initial `T`, class year 2026). The house account isn't a player:
- It has no `rsvps` row, so `going_count` starts at 0 (`games_check` allows 0) and `game_attendees` never lists it.
- No one's `my_role` is `host` on these plans, so nobody can edit or cancel them from the app.
- **Online ones get a host** (`20261222000000_open_plan_host`): the first person to join gets `my_role = 'host'` and `host_id`. For them `leave_game` works, `cancel_game` does the same as leaving, and `update_game` saves only the notes (`not_allowed` for anything else). The next person who joined takes over, or the house account. `game_cards.is_open_plan` (`20261222000100`) marks them; the app reads it as `Game.isOpenPlan` (1.2.1).
- The team skips a week with `private.cancel_recurring_game`. Members get the usual `game_cancelled`, and its actor is the house account.
- The next week is posted when the current one ends, under 7 days ahead, so it's inside `fetchMapGames`'s window. After a skipped week, the replacement can be up to 14 days out and appears on the map once it's within 7 days.

| Column | Type | Swift |
| --- | --- | --- |
| `id` | `uuid` | `id` |
| `host_id`, `host_first_name`, `host_last_initial`, `host_grad_year` | `uuid`, `text`, `char(1)`, `int` | `host` |
| `activity_slug` | `text` | `activity` |
| `title` | `text` | `title` |
| `starts_at`, `duration_minutes`, `ends_at` | `timestamptz`, `int`, `timestamptz` | `startsAt`, `durationMinutes`, `endsAt` |
| `capacity`, `going_count` | `int`, `int` | `capacity`, `goingCount` |
| `spots_left` | `int` | computed in Swift; available for filtering |
| `notes` | `text?` | `notes` |
| `place_name`, `place_address`, `lat`, `lng` | `text`, `text`, `float8`, `float8` | `place` |
| `meet_point` | `text?` | `meetPoint` |
| `material_change_at`, `cancelled_at` | `timestamptz?` | `materialChangeAt`, `cancelledAt` |
| `auto_repost`, `reposted_at` | `bool`, `timestamptz?` | `autoRepost`, `repostedAt` |
| `created_at` | `timestamptz` | `createdAt` |
| `sort_at` | `timestamptz` | `coalesce(reposted_at, created_at)`; used for ordering |
| `my_role` | `text?` (`host`, `player`) | `myRole` |
| `my_joined_at` | `timestamptz?` | `myJoinedAt` |
| `has_blocked_attendee` | `bool` | `hasBlockedAttendee`. Only someone *you* blocked; false when someone going blocked you |
| `my_chat_muted` | `bool` | `chatMuted` |
| `is_bookmarked` | `bool` | `isBookmarked` |
| `spot_alert` | `bool` | `spotAlert` |
| `host_school` | `text` (1.0; missing on an older server) | `hostSchool`: the host campus's `short_name`. Cards show it before the host line when it isn't the reader's campus ("IIT · Valorant · Hosted by Ricardo T.") |
| `host_country`, `host_city` | `text?` (1.0, `20261205000000_online_map`; missing on an older server) | `hostCountry`, `hostCity`: the host campus's place on the Online view ("us", "chicagoland"). Null for the hidden demo campus, whose row readers can't see; the app files those lobbies under the reader's own city |
| `host_campus_id` | `uuid` (1.1, `20261209000000_campus_only_plans`; missing on an older server) | `hostCampusID`: the plan's campus (`games.university_id`). Filter plans › Only my campus compares it with yours |
| `campus_only` | `bool` (1.1; missing means false) | `campusOnly`: only students at `host_campus_id` can join. Everyone still sees it; cards say "IIT only · …" and another campus gets a greyed "IIT students only" where "Count me in" would be. Its `spot_open` and `saved_soon` pushes to anyone who can't join are dropped (`dropped = 'campus_only'`), so a 1.0 phone that saved it is never sent to a plan it can't join |

**Regions (1.0, `20261204000000_regions`).** A plan is visible to, and can be joined, saved, chatted in, reported
and given props in by, every student whose campus shares the host campus's `universities.region`
(`monterrey`, `chicagoland`, `demo`). Profiles follow, so `game_cards` and `game_attendees` show names across the
region; the house account is visible everywhere. Tec is alone in `monterrey`, so nothing changes there. Guest
browsing (`guest_games`), the props leaderboard and win-back stay per campus. Interest tips go region-wide only for
virtual plans.

**Online plans everywhere (1.0, `20261205000000_online_map`).** An online plan (`is_virtual`) is visible to, and can be
joined, saved, chatted in, reported and given props in by, every signed-in student in any region, except a demo
campus's online plans, which stay in `demo` (a demo account still sees the real ones). Blocks still hide it. Anyone
who hosted or joined an online plan that ended less than 14 days ago is visible by name to every student, as that
plan's roster is. The app shows online plans on the Online view, not the real map, grouped by `host_country` and
`host_city`; a lobby whose `host_country` isn't the reader's campus's is tagged "Far away" and asks "Join anyway?"
first. In-person plans, interest tips and guest browsing don't change.

How `GameRepository` reads it:

| Method | PostgREST query |
| --- | --- |
| `fetchMapGames` | `cancelled_at=is.null&ends_at=gt.<now>&starts_at=lt.<now+7d>&order=sort_at.desc`. Full games are included since `20261206000000_full_plans_on_map`: the map shows them greyed out, to bookmark or set a spot alert on, not to join. |
| `fetchMyGames` | `my_role=not.is.null&ends_at=gt.<now-14d>` |
| `fetchGame` | `id=eq.<id>`; no row means `not_found` |
| `fetchGames` | `id=in.(<ids>)` |

### `game_attendees` → `Attendee`

`event_id`, `user_id`, `first_name`, `last_initial`, `grad_year`, `role`, `joined_at`, `is_beta_tester` (1.0;
missing on an older server, read as `false`), `flair?` (1.2). Excludes anyone in a blocked pair with the reader. `going_count` still counts hidden peers in another host’s game. A host/player block removes the player from active games and frees the spot.
`fetchAttendees` orders host first, then by `joined_at`. A weekly open plan has no host row, so it starts with the first person who joined.

### `game_activity` → `GameActivityEntry`

A view over an append-only table the RPCs write to (`private.game_activity`): `leave_game` deletes the
`rsvps` row, and one `material_change_at` can't tell a meet-up edit from a time change. Only people in the
game can read its rows. System rows for group chat: `id`, `event_id`, `kind`, `actor_id?`, `actor_first_name?`,
`actor_last_initial?`, `actor_grad_year?`, `at`. Oldest first. Actor columns are null for a deleted
account. Rows from an actor in a blocked pair are omitted entirely, including from the underlying
activity table, so anonymous rows cannot disclose their attendance. `kind` is one of `created`, `joined`, `left`, `meet_point_updated`,
`time_or_place_changed`, `cancelled`.

### `my_profile` → `Profile`

Your own row, or none until `complete_profile` has run: `id`, `first_name`, `last_name`, `grad_year`,
`university_id`, `university_name`, `university_short_name`, `university_email_domain`, `center_lat`,
`center_lng` (→ `Profile.university`; the map opens here, so review accounts land on the demo campus),
`interests text[]`, `guidelines_accepted_at?`, `banned_at?`, `chat_rules_accepted_at?` (0.6), `is_beta_tester` (1.0;
missing on an older server, read as `false`), `university_region` (1.0; missing on an older server, where the app
listens on the campus channel), `university_country`, `university_city` (1.0, `20261205000000_online_map`; missing on
an older server: the Online view opens on this country, and a lobby from another one is "Far away"). `join_locked_until?`, `join_strikes`
(1.0, `20261206000100_join_lockout`; missing on an older server, read as no lock and 0): while a join lockout runs,
"Count me in" counts down to `join_locked_until`, and the leave dialog warns when a 4th quick leave would start one. `AuthService` uses
`guidelines_accepted_at` and `banned_at` to choose between `.needsGuidelines`, `.suspended` and `.signedIn`.

## RPCs

Game writes return the updated `game_cards` row, so the app never needs a second fetch.

| RPC | Returns | Errors |
| --- | --- | --- |
| `complete_profile(p_first_name text, p_last_name text, p_grad_year int, p_interests text[], p_locale text)` | `my_profile` | `invalid_text`, `invalid_input` |
| `accept_guidelines()` | `void` | — |
| `create_game(p_activity_slug text, p_title text, p_starts_at timestamptz, p_duration_minutes int, p_capacity int, p_notes text, p_place_name text, p_place_address text, p_lat float8, p_lng float8, p_meet_point text, p_auto_repost bool, …, p_campus_only bool default null)` | `game_cards` | `invalid_time`, `invalid_text`, `limit_reached`, `invalid_input`. `p_campus_only` (1.1): true keeps joining to your campus; sent only when true, so an open plan matches an older server |
| `update_game(p_id uuid, …same as create_game)` | `game_cards` | `not_found`, `not_allowed`, `cancelled`, `ended`, `capacity_below_going`, `invalid_time`, `invalid_text`, `invalid_input`. A null `p_campus_only` (a 1.0 build) keeps it as it was; turning it on removes no one already going |
| `game_rotation(p_game_id uuid)` (1.0) | `jsonb`: `{"rounds": [{"index", "starts_at", "ends_at", "reveals_at", "groups"}]}` | `not_found` |
| `cancel_game(p_id uuid)` | `game_cards` | `not_found`, `not_allowed`, `ended` |
| `join_game(p_id uuid)` | `game_cards` | `join_locked`, `full`, `cancelled`, `ended`, `blocked`, `not_found`, `not_allowed` (a campus-only plan at another campus; a code 1.0 already explains) |
| `leave_game(p_id uuid)` | `game_cards` | `not_found`, `not_allowed`, `ended`. Leaving within 2 hours of joining is a strike for the join lockout, unless the plan was cancelled or its time or place changed since. |
| `report(p_user_id uuid, p_game_id uuid, p_reason text, p_note text)` | `void` | `invalid_input` |
| `block(p_user_id uuid)`, `unblock(p_user_id uuid)` | `void` | `invalid_input` |
| `my_blocks()` | set of `user_id`, `first_name`, `last_initial`, `grad_year`, newest first | — |

Rules the signatures don't show:

- **Round nights** (`20261126000100_round_nights`, 1.0): `create_game` and `update_game` also take
  `p_rotation_rounds` (2–5), `p_rotation_round_minutes` (30, 45, 60), `p_rotation_break_minutes`
  (10, 15, 20, 30) and `p_rotation_group_size` (2–6), all four or none, defaulting to null so 0.9 calls
  are unchanged. With rounds, the activity's kind must have `supports_rotation`, `p_duration_minutes`
  must equal rounds × length + breaks, and capacity must fit two groups; otherwise `invalid_input`.
  `game_cards` ends with the four `rotation_*` columns (null for a plain plan) → `Game.rotation`. The app
  sends them only for a round night. Changing the rounds or the start drops the groups picked so far.
- **`game_rotation`** → `GameRepository.fetchRotation(gameID:)`, as `RotationPlan`. It picks a round's
  groups when it comes out (the first at the start, the others as the break before them begins) from
  whoever is going then, and keeps them, so later joiners never reshuffle a round. `groups` is null
  until then; each person is `id`, `first_name`, `last_initial`, `grad_year`, without anyone who left or
  anyone blocked either way. `not_found` also covers a plan that isn't a round night.

- **`complete_profile`** sets the campus only when it creates the profile: from
  `auth_allowlist.university_id` if the address is listed (including a Tec test account used for App
  Review), otherwise from the domain of the email in `auth.users`. Edits never change it.
- **`update_game`** checks the time window only when `p_starts_at` changes, so a host can still fix
  the meet-up spot once a game has started. It sets `material_change_at` when the time, place or
  meet-up spot changes. If a full game gains a spot and `auto_repost` is on, it sets `reposted_at`.
  Either way, people who asked to be told get `spot_open`.
- **`join_game`** locks the row, and is idempotent: if you're already in, including as host, it
  returns the row unchanged.
- **`leave_game`** locks the row, and returns the row unchanged if you aren't in the game. If the game
  was full, isn't cancelled and has `auto_repost` on, it sets `reposted_at`. A freed seat notifies
  people who asked, including when auto-repost is off.
- **`cancel_game`** is a soft cancel. Calling it on a game that's already cancelled returns the row.
- **`report`** takes exactly one of `p_user_id` and `p_game_id`. `p_reason` is one of `harassment`,
  `inappropriate`, `spam`, `unsafe`, `other`.
- **`block`** returns `invalid_input` for yourself or an unknown user. In either block direction,
  the player is removed from upcoming/in-progress games hosted by the other person; host RSVPs
  and historical attendance remain intact. Counts, reopened spots and auto-repost reconcile in
  the same transaction. Existing block pairs are repaired by migration `20261121000000`.
  Repeating the call does not decrement counts again. **`unblock`** never rejoins removed games.
  Both operations emit a campus invalidation without actor/game IDs. Clients reload cached
  games, attendees, activity and chat pages; in-flight responses cannot restore revoked content.

## Join details (1.0)

The party code, Discord or room a host gives the people who join (`20261204000200_join_info`). They live in
`private.game_join_info`, not on `games`, because `authenticated` can read `games` columns directly.

| RPC | Returns | Errors |
| --- | --- | --- |
| `join_info(p_game_id)` | `text?`: the details, or null when there are none or you aren't the host or going | `not_authenticated`, `suspended` |
| `set_join_info(p_game_id, p_info)` | `text?`: what was saved, trimmed; null or blank clears | `not_found`, `not_allowed` (not the host), `cancelled`, `ended`, `invalid_text` (over 200 characters, a link, or the word filter) |

Changing or clearing them (not the first time they're set) bumps `material_change_at`, adds a
`meet_point_updated` row to `game_activity` and sends the people going the usual `game_changed` push, which never
carries the text. The `changed` ping makes their phones read them again. 1.0 sets them right after
`create_game` for a new online plan.

## Group chat (0.6)

Added by `20261110000000_group_chat` (B20). Nothing 0.5 reads or calls changes. System rows stay in
`game_activity`; this section is messages.

**The switch:** `app_config.chat_enabled` is `false` until someone sets it to `true` on that project. Off or
missing, the app shows the read-only chat with no composer, and `send_message` answers `chat_disabled`.

### `game_messages` → `ChatMessage`

`id`, `event_id`, `sender_id`, `sender_first_name`, `sender_last_initial`, `sender_grad_year`, `body`,
`client_id`, `created_at`, `mentions uuid[]` (1.0, `20261123000000_chat_mentions`; `ChatMessage.mentions`).
Only people in the game can read its rows, and leaving the game closes it. Messages from a sender in a
blocked pair with the reader, and messages a moderator hid, are left out. `mentions` is the people the
message mentions, in the order the sender picked them, minus anyone in a blocked pair with the reader;
`[]` when there are none. The app finds each one's "@First L." in `body` to highlight it. Older builds
ignore the column.

| Method | PostgREST query |
| --- | --- |
| `fetchMessages(before:limit:)` | `event_id=eq.<id>&order=created_at.desc,id.desc&limit=50`; older pages use strict `(created_at,id) < (oldest timestamp,oldest id)` |
| `fetchMessages(since:)` | `event_id=eq.<id>&created_at=gte.<newest − 5 s>&order=created_at.asc,id.asc`; fetch 200-row pages using a strict composite cursor until exhausted |

### `chat_unread`

`event_id`, `unread_count`: one row per game with messages from other people since you last opened its
chat. Games with none have no row.

### RPCs

| RPC | Returns | Errors |
| --- | --- | --- |
| `send_message(p_game_id uuid, p_body text, p_client_id uuid, p_mentions uuid[] default '{}')` | `game_messages` | `not_found`, `not_allowed`, `chat_disabled`, `cancelled`, `ended`, `chat_rules_required`, `invalid_text`, `rate_limited`, `invalid_input` |
| `accept_chat_rules()` | `void` | — |
| `mark_chat_read(p_game_id uuid)` | `void` | — |
| `report_message(p_message_id uuid, p_reason text, p_note text)` | `void` | `invalid_input` |

- **`send_message`** needs you to be in the game (`not_allowed` otherwise). It refuses a cancelled game and
  one that ended more than 24 hours ago (`ended`). The body is trimmed and goes through the same text filter
  as titles, which also refuses links; the limit is 1000 characters. `p_client_id` is the app's own ID for the
  send: sending it again returns the first message, so a retry never posts twice.
- **`p_mentions`** (1.0) is the people the message mentions. It replaces the three-argument function,
  and its default keeps calls from older builds working. The server looks at the first 50 IDs and
  keeps, once each and at most 10, those that are a current member (host or going), not the sender,
  not in a blocked pair with the sender, and whose "@First L." is in the trimmed body. Others are
  dropped without an error. The app sends `p_mentions` only when there are some, so a message without
  mentions still sends to a server before the migration. Each mention notifies that person even with
  chat notifications off or the game muted (`NOTIF.md` §3.5). `@everyone` and `@here` are still
  `invalid_text`.
- **`mark_chat_read`** does nothing if you aren't in the game.
- **`report_message`** files a report against the sender with the message text copied in. You can't report
  your own message or one you can't see. Reasons are the same as `report`.
- Deleting an account deletes its messages. Message text is deleted 30 days after its game ended.

### Chat in 1.2

Added by `20261212000000_chat_1_2`. Builds before 1.2 keep working: they skip the new columns and events,
show a GIF as its text ("GIF · Happy dance"), and aren't shown to others as active or as having read.

| RPC | Returns | Errors |
| --- | --- | --- |
| `react(p_message_id uuid, p_emoji text default null)` | `game_messages` | `not_found`, `invalid_input`, `chat_disabled`, `cancelled`, `ended`, `chat_rules_required` |
| `send_message(…, p_gif jsonb default null)` | `game_messages` | as above, and `gifs_disabled` |
| `chat_members(p_game_id uuid)` | set of `user_id`, `read_at?`, `last_active_at?` | — |
| `touch_presence()` | `void` | — |
| `set_activity_sharing(p_on boolean)` | `boolean` | — |
| `set_flair(p_flair text)` | `text` | `invalid_text`, `flair_reserved` |

- **Reactions.** One per person per message, from 👍 ❤️ 😂 😮 🙌 🔥; null takes yours back. `game_messages.reactions`
  is `[{emoji, user_id, first_name, last_initial, grad_year}]`, oldest first, without anyone in a blocked pair
  with the reader. Reactions don't notify.
- **GIFs.** `p_gif` is `{"id", "width", "height"}` and `p_body` is the caption. Only GIPHY's ID is stored
  (`gif_id`, `gif_width`, `gif_height`); the app builds the media link. The app needs `GIPHY_API_KEY` to
  search and hides its GIF button without one. `app_config.gifs_enabled` turns sending off.
- **Read receipts and last active** share one switch, `my_profile.shares_activity`, on by default. Off works
  both ways: `chat_members` is empty for you, and you're not in anyone else's. The app calls `touch_presence`
  about once a minute while it's open; "Active now" is the last 2.5 minutes. `mark_chat_read` records the
  receipt only while you share.
- **Chat tag.** `set_flair` sets the tag shown beside your name, up to 20 characters; null removes it. It's
  `flair` on `my_profile` and `game_attendees`, and `sender_flair` on `game_messages`.

### Realtime

1.2 adds two events to the channel below: `reaction` with `{"id": "<message id>"}`, and `read` with `{}`.

Each new message or `game_activity` row sends a Broadcast on the private channel `game:<game id>:chat`
(the ID in lowercase), with event `message` or `activity` and payload `{"id": "<row id>"}`. Only people in
the game can join the channel. The payload has no content on purpose: the app reads `game_messages` or
`game_activity` when a ping arrives, so membership and blocks are checked in one place. The app also
checks every 15 seconds while a chat is open, in case the channel is down.

### Game changes

Every statement that writes `games` or `rsvps` sends a Broadcast with event `changed` on the private channels
`region:<region>:games` (1.0) and `campus:<university_id>:games` (0.9 and earlier), once per campus it touched, with
`{"ids": [<game IDs>]}`. 1.0 listens on its region's channel when `my_profile.university_region` is set, and on its
campus's otherwise. When one of the games is an online plan every student sees, the same ping also goes to
`online:games` (1.0, `20261205000000_online_map`), which any signed-in, unbanned student may listen on; 1.0 listens
there too once `my_profile.university_country` is set. A plan switched from online to in person isn't sent there. The campus send can go once `min_supported_version` is 1.0. Over 50 games, the
payload is `{}`: re-read everything on screen. Only that campus's signed-in, unbanned people can listen. The IDs
say which games changed, not how, so the app re-reads those through the RLS views (and the map, if one it
didn't hold might belong there). Bursts are debounced, each phone waits a random extra moment so a campus's
re-reads don't arrive together, and the app also re-reads when it comes back to the foreground.

## Sign-in

Email and password, with the address proven by an emailed 6-digit code (SPEC N39), then the waitlist unless an
invite code or open sign-up lets the account in (N36, N37). School SSO is below as "kept, unused".

1. **Create account:** `auth.signUp(email, password, data: {"locale": "en" | "es"})`. The Before User Created hook
   lets through a school address at an open campus (`universities.email_domain`, `signup_enabled`, not `is_demo`,
   `student_email_pattern`) and refuses anything else with `email_not_allowed`. "Confirm email" is on, so there's
   no session: Supabase emails a code (`supabase/templates/confirmation.html`, in the `locale` language). An
   address that already has a verified account comes back as a user with no `identities` and gets no email; the
   app shows `.emailTaken`. Signing up again before entering the code sends a new one. The app checks 8
   characters before sending.
2. **Enter the code:** `auth.verifyOTP(email, token, type: .signup)` returns the session. A trigger on `auth.users`
   (`auth_users_email_verified`, when `email_confirmed_at` is first set on an `email` account we sent a code to)
   runs `private.signup_verified`: it adds the row to `private.signup_requests` (a website request keeps its
   place) with `verified_at`, and posts "New sign-up waiting for approval (email verified)" to the team Discord.
   An allowlisted address is approved instead, quietly. If an `email` account is confirmed with no code sent
   ("Confirm email" off, or made in the dashboard), the same trigger falls back to N36: an unverified request
   that waits, with an alert saying so (allowlisted addresses excepted). A password account with no profile,
   no request and no allowlist entry is always `'pending'`, so nothing gets in unrecorded. While `app_config.signup_auto_approve` is `true`, every
   verified account is approved and the team gets an FYI. **Send a new code:** `auth.resend(email, type: .signup)`,
   once a minute. Codes last 15 minutes. Accounts that never enter one are deleted after 24 hours
   (`delete-unverified-signups`, hourly), unless they hold a waitlist place.
3. **Sign in:** `auth.signInWithPassword(email, password)`, for students and for the `auth_allowlist` accounts.
   An account without its code gets `email_not_confirmed`; the app resends and opens Check your email.
4. **Next step:** `my_profile` first. No row → RPC `signup_status()` (returns `'unverified'`, `'pending'` or
   `'approved'`, raises `not_authenticated`): `'unverified'` → `.needsEmailVerification` (a saved session from an
   account that was waiting before N39; the app sends a code), `'pending'` → `.pendingApproval` (the waitlist),
   otherwise `.needsProfile`. With a row: `banned_at` set → `.suspended`; `guidelines_accepted_at` null →
   `.needsGuidelines`; otherwise `.signedIn`.
5. **While pending:** every write RPC raises `pending_approval`, so there's no profile, and without a profile RLS
   shows nothing. The app asks again (`AuthService.refreshStatus()`) on "Check again" and whenever it comes back
   to the front. Once approved it shows "You're in", then Set up profile. From 1.0 this wait is the waitlist,
   and a member's invite code ends it without the team (Invites and the waitlist, below).
6. **Approving** is the team's job while sign-up is invite-only, in the SQL editor:
   `select private.approve_signup('<email>');` or `select private.reject_signup('<email>');` (deletes the
   unapproved account). Both lines are in the Discord alert. `select private.set_signup_auto_approve(true);` opens
   sign-up (and lets in everyone verified and waiting); `false` closes it again. See `supabase/README.md`,
   "Sign-up approvals".

**Forgot your password:** `auth.resetPasswordForEmail(email)` emails a code (`supabase/templates/recovery.html`)
and answers the same for an address with no account. `auth.verifyOTP(email, token, type: .recovery)` signs in,
then `auth.update(user: {password})` sets the new password, and the app moves on as after signing in. A reset
also verifies an account that never entered its sign-up code (the trigger above runs for it too).

Allowlisted accounts (`auth_allowlist`: `email`, `note`, `university_id`, usually the demo campus) never wait
for approval, and `complete_profile` places them on their campus. They're password accounts Emilio created
with the email already confirmed, so no code is sent and no request is made.

### School SSO (kept, unused)

Tec IT hasn't approved the Entra app, so nothing in the app opens this path. The code stays for the day a
school does: `AuthService.signIn(at:)`, `OnboardingViewModel.continueWithSchool()` and `FindSchoolStep`, plus
the SSO branch of the hook.

1. Find your school reads `university_lookup`. `sso_provider` picks the provider and hint: `azure` →
   `.azure` with `domain_hint=<email_domain>`; `google` → `.google` with `hd=<email_domain>`.
2. School account, on supabase-swift v2 with its default PKCE flow:
   `auth.signInWithOAuth(provider: .azure, redirectTo: masuno://auth-callback, scopes: "openid email profile", queryParams: [(name: "domain_hint", value: <email_domain>)], configure: { $0.prefersEphemeralWebBrowserSession = true })`.
   The SDK opens `ASWebAuthenticationSession`, takes the callback scheme from `redirectTo`, finishes the exchange and
   returns the session. Don't call `start()` in `configure`; the SDK does. The school picked in the app
   isn't trusted: the auth hook checks the provider and the email on the server (SPEC §8.4). An SSO account
   needs no approval.

## Invites and the waitlist (1.0)

Added by `20261114000000_invites_and_beta` (SPEC N37). masUNO is invite-only, like early Gmail. A sign-up
without a code waits for the team exactly as in Sign-in above; the app calls that wait the waitlist. A
member's invite code lets a waiting account in at once, with no approval: typed on Create account (the app
calls `redeem_invite` straight after `signUp`) or later on the waitlist. Each code works once. Every member
has 3; the team gives more with `private.grant_invites` (`supabase/README.md`). Allowlisted accounts and SSO
never wait, so codes don't matter to them.

| RPC | Returns | Errors |
| --- | --- | --- |
| `my_invites()` | set of `code text`, `created_at timestamptz`, `redeemed_at timestamptz?`, `redeemer_first_name text?`, `redeemer_last_initial char(1)?`, oldest first | `pending_approval`, `suspended` |
| `redeem_invite(p_code text)` | `text`: `'approved'`, `'invalid_invite'` or `'rate_limited'` | `not_authenticated` |
| `waitlist_position()` | `int?` | `not_authenticated` |

- **`my_invites`** → `ProfileRepository.fetchInvites()`, as `Invite`. It creates any codes you're still owed
  up to your allowance, so it's never empty for a member with a profile. Codes are 8 characters from
  `A–Z` and `2–9` without `0`, `O`, `1` or `I`; the app shows them as `ABCD-EFGH`. The redeemer's name is
  null until they've set up a profile, or if either of you blocked the other. No emails, ever.
- **`redeem_invite`** → `AuthService.redeemInvite(_:)`. Works while pending (it's the one write that does).
  Spaces, dashes and case in `p_code` don't matter. An account that isn't waiting gets `'approved'` and nothing
  changes. More than 5 wrong codes in an hour answers `'rate_limited'` until the hour is up, even for a good
  code. On success the code is marked used, the request is approved with `invited_by` set, and the team gets
  an FYI ("joined with Ana G.'s invite"), not an approval request. The refusals are returned, not raised: a
  raise would roll back the wrong-try count with the rest of the call. The app throws them as
  `.invalidInvite` and `.rateLimited`, then `refreshStatus()` moves `.pendingApproval` on.
  From `20261125000000_master_invites` the code may also be a team **master code**, which works for many
  people until its limit, end date or `revoke_master_invite` (`supabase/README.md`, Invites). A member's
  code is checked first. A master code approves the request with `invited_by` null and records the use in
  `private.master_invite_uses`; an ended, used-up or turned-off one is `'invalid_invite'` and counts as a
  wrong try. Same signature and answers, so no build changes.
- **`waitlist_position`** → `AuthService.waitlistPosition()`: your place among requests nobody has approved,
  by sign-up time (1 is next), or null when you aren't waiting. From `20261115000000_waitlist_sync` the line
  includes school emails that joined on the website, and a website join's time is your sign-up time
  (Website waitlist sync, below). Same shape, so the app doesn't change.

Server-side columns, none readable by the app: `profiles.invite_allowance` (default 3),
`private.invites` (`code`, `inviter_id`, `created_at`, `redeemed_email`, `redeemed_at`) and, on
`private.signup_requests`, `invited_by`, `invite_attempts` and `invite_attempt_at`.

## Props (1.0)

Added by `20261127000000_props`. After a plan ends, people give each other props: `good_sport`,
`on_time`, `team_player`, `made_it_fun`. These are never ratings and say nothing about skill. Problems
still go to `report`. `app_config.props_enabled` (boolean, on by default) switches it all off.

| RPC | Returns | Errors |
| --- | --- | --- |
| `props_to_give(p_game_id uuid, p_round int = null)` | `jsonb`: `{"open", "opens_at", "closes_at", "people": [{"id", "first_name", "last_initial", "grad_year", "is_host", "played_before", "sent": [prop]}]}` | `not_found` |
| `give_props(p_game_id uuid, p_round int, p_props jsonb)` | `jsonb`: `{"sent": int}` | `props_disabled`, `props_closed`, `invalid_input`, `not_found` |
| `prop_counts(p_user_ids uuid[])` (≤ 50) | set of `user_id`, `prop`, `people` | `invalid_input` |
| `my_props_for_game(p_game_id uuid)` | `jsonb`: `{"people": int, "props": {prop: int}}` | — |
| `props_leaderboard(p_prop text, p_filter text = null)` | `jsonb`: `{"month", "resets_at", "top": [{"rank", "id", "first_name", "last_initial", "grad_year", "people", "mostly"}], "me": {"opted_in", "rank", "people"}}` | `invalid_input` |
| `props_leaderboard_opt_in()`, `set_props_leaderboard(p_on bool)` | `bool` | `invalid_input` |

- **Who:** you can give props only to people you played with. On a plan that's everyone still going. On a
  round night it's your group that round (`p_round`, from 0), and there are no whole-night props. Never
  yourself, and never anyone blocked either way.
- **When:** from the end of the plan (or the round) until 24 hours later, and never for a cancelled plan.
  Outside that window, `props_to_give` answers `"open": false` with no people, and `give_props` answers
  `props_closed`.
- **Sending:** `give_props` takes `{"<user id>": [prop, …]}`. Each person named gets exactly that
  list, replacing what you sent them before for this plan or round; `[]` takes their props back.
  `played_before` counts earlier ended plans you were both in.
- **Anonymous:** counts are always of different people and never say who. `prop_counts` (Who's going)
  shows a person only once props come from 3 or more people, only to their campus, and never across
  a block.
- **Leaderboard:** it's monthly, in the campus's time zone, and on plans at your campus. `p_filter` is
  an activity kind (`esports`) or slug (`soccer`). It lists only people with
  `profiles.props_leaderboard_opt_in` (default off), at most 50. `me` is your own standing, listed or
  not.

## Beta tester (1.0)

Also in `20261114000000_invites_and_beta`. The first time a signed-in member opens a TestFlight build, the app
calls `mark_beta_tester()` and the profile keeps a badge for good: on your Me card (`my_profile.is_beta_tester`)
and next to your name in Who's going (`game_attendees.is_beta_tester`).

| RPC | Returns | Errors |
| --- | --- | --- |
| `mark_beta_tester()` | `my_profile` | `pending_approval`, `suspended` |

It sets `profiles.beta_tester_at` once; later calls keep the first time. Others can read only the boolean
(`profiles.is_beta_tester`, a column grant), never when. The app decides it's on TestFlight by itself, so a
modified client could claim the badge: accepted, since it grants nothing.

## Website waitlist sync (1.0)

Added by `20261115000000_waitlist_sync` (SPEC N38). The website's waitlist (the "Waitlist" tab of a Google
Sheet, written by the website's Apps Script) and the app's are one queue: `private.signup_requests`, keyed by
lower-case email. The Sheet mirrors it both ways. A school email that joins on the website gets a request
straight away, so it keeps its place when the person signs up in the app; any other email stays in the
Sheet only, as launch news. The app calls none of this.

Every call carries one shared secret (at least 32 characters): Vault `waitlist_sync_secret` here, Script
Property `WAITLIST_SYNC_SECRET` in the Apps Script. Vault `waitlist_sync_url` is the Apps Script web app's
`/exec` URL. Without both, nothing is pushed and both RPCs refuse every call (`supabase/README.md`, hosted
checklist).

| RPC (`anon`) | Returns |
| --- | --- |
| `waitlist_join(p_secret text, p_email text, p_joined_at timestamptz, p_source text)` | `jsonb`: `{"ok": true, "status": "waiting" \| "approved" \| "member" \| "not_school", "position": int \| null}`, or `{"ok": false, "error": "bad_secret" \| "invalid_input"}` |
| `waitlist_export(p_secret text)` | `jsonb` array of rows (below), in line order; `[]` without the right secret |

- **`waitlist_join`**, from the Apps Script when someone joins on the website (and again for rows the hourly
  heal finds unsynced): `POST /rest/v1/rpc/waitlist_join` with the anon key. `p_source` must be `'website'`
  (or null); anything else is `invalid_input`. `not_school` stores nothing: the address isn't at an open,
  non-demo campus or fails its `student_email_pattern` (the same check as the auth hook), isn't an email, or
  is over 254 characters. Otherwise a request exists afterwards: a new one has `source = 'website'` and
  `requested_at = p_joined_at`; an existing one (from either side) moves to `p_joined_at` only if that's
  earlier. A missing join time, one in the future, or one before 2026 counts as now. No Discord alert: the
  "New sign-up waiting for approval" alert comes when the person creates their account in the app, which
  keeps the website's `requested_at` and `source`. An allowlisted address, or one that already has an account
  without a request (SSO, or from before N36), gets no request, since one would make it wait; it answers
  `approved` or `member`. Refusals are returned, never raised.
- **Status:** `member` when the address has an account with a profile ("In the app"), `approved` when approved
  without a profile yet, `waiting` otherwise. **Position:** the place among unapproved requests by
  `requested_at`, then email, 1 is next; null unless waiting. It's the same count as `waitlist_position()`.
- **Push:** after every statement that inserts, updates or deletes requests, `net.http_post` to
  `waitlist_sync_url` with `{"action": "sync", "secret": "...", "rows": [...]}`, one request per statement
  (approving everyone in one `update` sends one). A new profile pushes its request too, as `member`.
  Wrong-invite-code counts send nothing; a rejected (deleted) request goes as `"status": "removed"`. pg_net
  sends after commit, fire and forget: a failure or missing Vault entry logs a warning and never blocks the
  write. A deleted account isn't pushed; the hourly export corrects it.
- **Row** (push and export): `email`, `status` (`waiting` / `approved` / `member`, or `removed` in a push),
  `requested_at` and `approved_at` (ISO 8601 UTC to the second, `"2026-11-14T15:04:05Z"`, or null), `source`
  (`website` / `app`), `invited_by` (the inviter's first name and last initial, `"Ana G."`, or null) and
  `position` (as above). `position` is an addition to the website contract; the Sheet may ignore it.

These are the only RPCs `anon` can call that write without a session, and the only way in for the website.
They're safe because the secret is the gate: without it `waitlist_join` stores nothing and `waitlist_export`
returns nothing, and the answers say nothing about whether an address is on the list. The secret is compared
by its SHA-256 hash, so timing says nothing about it, and at 32 or more random characters it can't be
guessed. With the secret, a caller can only add school addresses to the waitlist (never approve, and never
make an existing account wait) and read the list, which is what the Sheet holds anyway. Keep it out of the
app and source control; the anon key is public by design.

## Notifications

Device tokens and the outbox stay in `private`. Preferences and bookmarks are readable for your own
rows and written only through these RPCs. `register_device` works while an account is waiting for
approval. The others need an active account. `push_enabled` and `push_kinds_off` in `app_config`
ship off, the same way chat does.

| RPC | Returns | Errors |
| --- | --- | --- |
| `register_device(p_token text, p_environment text, p_locale text, p_app_version text, p_install_id text?)` | `void` | `invalid_input`, `not_authenticated` |
| `unregister_device(p_token text)` | `void` | `not_authenticated` |
| `set_notification_prefs(p_interest_match bool, p_spot_open bool, p_reminders bool, p_hosting bool, p_chat bool, p_winback bool)` | `notification_prefs` | `invalid_input`, `pending_approval`, `not_authenticated` |
| `set_winback(p_on bool)` | `notification_prefs` | `invalid_input`, `pending_approval`, `not_authenticated` |
| `set_bookmark(p_game_id uuid, p_on bool)` | `game_cards` | `invalid_input`, `not_found`, `pending_approval` |
| `set_spot_alert(p_game_id uuid, p_on bool)` | `game_cards` | `invalid_input`, `not_found`, `pending_approval` |
| `import_bookmarks(p_ids uuid[], p_alert_ids uuid[])` | `void` | `pending_approval` |
| `set_chat_muted(p_game_id uuid, p_muted bool)` | `void` | `invalid_input`, `not_allowed` |
| `notification_opened(p_outbox_id bigint)` | `void` | `not_authenticated` |

`p_install_id` is a random secret the app keeps per install. A token moves to another account only when
the install that registered it asks; otherwise the call changes nothing for that token. For legacy
rows without a binding, only the existing account can set one when upgrading. Builds that do not
send it can still refresh their own tokens; sign-out unregisters before another account registers.

`notification_prefs` columns are the flags above, all defaulting on except `winback`. Cancellations,
changes and approval are not preferences: they always send. `bookmarks.notify` is the spot alert.

## Edge Functions

`delete-account`: `POST` with the user's JWT and no body. `204` on success, after which the app signs
out. Leaves joined games (freeing the spots), deletes the auth user along with the games they host,
and keeps reports without the reporter.

`send-push`: `POST` with the service-role key and no body. The cron job calls it. `204` when nothing
is due, otherwise it claims a batch and delivers it to APNs. `401` for any other role. `500` when
APNs isn't configured, and those rows are released so the attempt isn't burned.

### Build 2 chat and delivery amendments

`ChatMessageCursor` carries the original server timestamp text and UUID. Preserve server
microseconds in page filters; a timestamp converted through `Date` and a millisecond formatter
can overlap or skip rows. Equal timestamps advance using UUID order on both adapters. Realtime
updates additionally expose connected/disconnected state; these are transport state, not messages.

The push sender uses service-role-only `claim_notifications_v2(p_limit integer default 100)`
and `complete_notifications_v2(p_results jsonb)`. Claims retain the legacy snapshot fields and
add `claim_token uuid`. Every result includes `id`, `claim_token`, `outcome` (`sent`, `retry`,
`release`, `drop`), plus optional `error`/`drop_tokens`. Completion locks the current row and
compares the token before changing outcome or deleting tokens. Missing/stale tokens are no-ops.
Legacy RPCs remain during rollout. Deploy migration 17 before the v2 sender; retain gateway JWT
verification. No new client database permission is granted.
