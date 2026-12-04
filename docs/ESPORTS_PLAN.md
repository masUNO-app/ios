# masUNO 1.0 esports: full-stack plan

Dec 3, 2026 · checked against `path-to-1.0` at `70c401e` and the live `masuno-dev` schema

## Bottom line

The direction in the esports update plan is right, but three of its pieces are bigger than listed, and its 21 hours is closer to 40:

- **Chicagoland region.** Campus checks live in 3 policies and about 15 functions, not one policy and a channel. Two of them break cross-school plans entirely if missed: profile visibility, and the group-chat send check.
- **Join details** can't be added as a `game_cards` column. Signed-in users can read `games` columns directly, so a party code on `games` would leak to everyone.
- **Weekly esports events** need a small migration. `recurring_plans` can't post online plans or round nights today.

The plan still fits by Sun Dec 6, but only if the map stretch work is cut now rather than at the Dec 6 noon check, and join details use the shape below.

| Area | Owner | Plan said | Realistic |
| --- | --- | --- | --- |
| Backend migrations and pgTAP | Emilio | 9 h | 17 h |
| iOS app | Ethan | 10 h | 16 h |
| Release, store copy, two-phone QA | Arianna, Ricardo, Ethan | 3 h | 8 h |

## What the code actually needs

Verified on `masuno-dev` (Dec 3). Each row is something the original plan misses or gets wrong.

| # | Finding | Consequence |
| --- | --- | --- |
| 1 | Campus is compared in the policies on `games`, `rsvps` and `profiles` (`same_university`), and in `lock_visible_game` (join and leave go through it), `send_message`, `give_props`, `props_to_give`, `report`, `import_bookmarks`, `notify_on_activity`, both `claim_notifications_*`, the three `broadcast_*` triggers, `my_campus_games_topic`, `guest_games`, `enqueue_winback`, `props_leaderboard` and `post_recurring_plans` | The region migration is a rewrite of about 15 functions, each reviewed against its current body |
| 2 | `game_cards` and `game_attendees` respect the reader's permissions (`security_invoker`) and inner-join `profiles`, which only shows same-campus profiles | Without widening profile visibility, a DePaul student never sees an IIT plan at all: the row drops out of the join |
| 3 | `send_message` requires the same `university_id` | A DePaul student who joins an IIT lobby can't chat |
| 4 | The house account "masUNO" is a Tec profile | Once profiles are region-scoped, Chicago students can't see its weekly plans (finding 2) |
| 5 | `private.recurring_plans` has no `is_virtual` or round-night columns | "Friday Valorant tournament, online, as a round night" can't be entered as data |
| 6 | `authenticated` can read 26 `games` columns directly, including `meet_point` | A `join_info` column on `games` that `game_cards` can read is also readable from `games` itself |
| 7 | IIT is already in `universities` on dev (`hawk.illinoistech.edu`, migration `20261203000000_illinois_tech`) | The regions migration only sets its region; DePaul and UIC still need confirmed domains |
| 8 | `university_lookup` has no region or timezone | The app can't know a school's region without a new column (append it at the end, as with `is_virtual`) |
| 9 | Dev has `props_enabled = true`, `min_supported_version = "0.5"` | Props-on is the current default; the version bump on Dec 10 goes from 0.5 |

## Design

### 1. Region (Must)

- **Data:**
  - `universities.region text not null default 'monterrey'`; the demo campus gets `'demo'`, so it never mixes with real schools.
  - IIT, then DePaul and UIC once their domains are confirmed, get `'chicagoland'`.
  - `games.university_id` keeps meaning the host's campus: that's where the pin goes, what guests browse, and the school label.
- **Helpers:** `private.region_of(university_id)`, `private.same_region(user_a, user_b)` and `private.my_region()`. Every check in finding 1 becomes a region comparison through them, with no other change to its body.
- **Profiles:** visible across the region, with the same fields as today (first name, last initial, grad year). This is required for the host and roster to show at all (finding 2).
- **House account:** `private.is_house_account(id)` is visible to every region in the profiles policy. This is simpler than a second house account per region.
- **Realtime:**
  - New topic `region:<region>:games`.
  - `send_game_changes` sends to the region topic and still to `campus:<id>:games`, so 0.9 phones keep live updates. Remove the campus send after `min_supported_version` reaches 1.0.
  - The channel policy accepts both topics.
- **Host school on cards:** `host_school` (short name) appended at the end of `game_cards`. 0.9 ignores it.
- **Kept per campus on purpose (no change):** guest browsing (a guest picks a school), the props leaderboard, and win-back pushes.
- **Interest tips** (`notify_on_activity`): region-wide for online plans only, and campus-only for in-person ones, so a UIC student isn't pushed about an IIT pickup game across town.

### 2. Join details (Must)

- **Table:** `private.game_join_info (game_id pk references games on delete cascade, info text, updated_at)`. It isn't readable by clients directly, so nothing leaks (finding 6).
- **Functions:**
  - `join_info(p_game_id)` returns the text to the host and people going, and null to everyone else, guests and blocked users included.
  - `set_join_info(p_game_id, p_info)` is host-only. It cleans the text to 200 characters, and an edit records the existing `meet_point_updated` activity, so the chat row and push come for free.
- **No change to `create_game` or `update_game`:** the app calls `set_join_info` right after creating. 0.9 is untouched.
- **App:** the detail view fetches it on open, and again on a games ping while you're a member.

### 3. Weekly masUNO events

- Migration: `recurring_plans` gains `is_virtual` and the four `rotation_*` columns, and `post_recurring_plans` copies them. Virtual rows post at the campus center as "Virtual", the same as `create_game` does.
- Then data: Friday Valorant round night at IIT, a finals study break at Tec and IIT, and launch-day lobbies on Dec 10 posted by hand.

### 4. Per-club codes

Data only. One `private.master_invites` row per club (`note` = club name, `max_uses`, `expires_at` Dec 15). Counts come from `master_invite_uses` grouped by code. No change from the original plan.

## Work breakdown

| ID | Work | Owner | Hours | Done by |
| --- | --- | --- | --- | --- |
| B1 | `20261204000000_regions`: column, helpers, 3 policies, about 15 functions, realtime topic and dual send, `host_school`, house exemption, region on `university_lookup` | Emilio | 8 | Fri Dec 4, on dev |
| B2 | pgTAP: in-region visibility, join and chat across schools, nothing across regions, realtime topics, Tec unchanged (all existing suites stay green) | Emilio | 3 | Fri Dec 4 |
| B3 | `20261204000100_join_info`: table, two functions, tests (member, non-member, guest, blocked, after leaving) | Emilio | 3 | Sat Dec 5 |
| B4 | `20261204000200_recurring_virtual`: columns, `post_recurring_plans`, test | Emilio | 2 | Fri Dec 4 |
| B5 | Data: DePaul and UIC rows, weekly esports rows, club codes | Ricardo | 1 | Fri Dec 4 (after domains) |
| A1 | Region channel name, `University.region`, subscribe by region | Ethan | 2 | Fri Dec 4 |
| A2 | Host school on popup, cards and detail ("IIT · Valorant") | Ethan | 2 | Fri Dec 4 |
| A3 | Join details: Make a plan field (Virtual), detail row with Copy, "Shows once you join", host edit sheet (from `WhereToMeetSheet`), repository, live and mock | Ethan | 5 | Sat Dec 5 |
| A4 | "Online · \<school>" label, Online toggle in `FilterSheet` | Ethan | 2 | Sat Dec 5 |
| A5 | Onboarding and guest picker with several open schools | Ethan | 1 | Sat Dec 5 |
| A6 | Chicago mock fixtures, UI tests, accessibility audit for the new screens | Ethan | 3 | Sat Dec 5 |
| A7 | Spanish strings for every new string | Ethan | 1 | Sat Dec 5 |
| R1 | Store description, esports screenshot, What's new, App Review notes | Arianna, Ricardo | 3 | Sat Dec 5 |
| R2 | Two-phone QA on dev, then prod; archive and upload | Ethan, Emilio | 5 | Sun Dec 6 |

## Schedule

- **Thu Dec 3 (tonight):** B1 starts. A1 and A2 against mocks. Cut the map stretch now; Arianna starts the pitch mockups.
- **Fri Dec 4:** B1, B2 and B4 on dev. Weekly esports rows and club codes go live on dev. A1 and A2 on dev. Chicago domains confirmed by noon.
- **Sat Dec 5:** B3 on dev, A3 to A7. Two-phone checks on dev all afternoon.
- **Sun Dec 6:**
  - 12 PM: cut decision.
  - Merge PR #20 into `main`. That is the only way migrations reach prod (the sync workflow deploys prod only from `main`), and it also carries the Dec 1 fixes already on dev.
  - Rerun the two-phone checks on prod, then archive, upload and submit with manual release.
- **Mon Dec 7 to Wed Dec 9:** App Review. Weekly events post on prod.
- **Thu Dec 10, 12 PM Chicago:** release, raise `min_supported_version` to 1.0, post the launch-day lobbies.

## Cut order

1. Region bubbles and heat layer: **cut now**, mockups for Dec 15. Replaced on Dec 3 by the Online view (online lobbies on a drawn map by country and city, `20261205000000_online_map`), which also replaced the Online toggle in the filter sheet. Its own cut order: the city level, then the "Join anyway?" question; never the map-mode button, country bubbles or the lobby list.
3. The host school on list cards (the popup and detail keep it).
4. Join details: the host posts the code in the group chat instead. This works because chat is members-only and, after B1, cross-school.
5. **Never cut:** the region change including profiles and chat, report and block, the App Review checklist.

## Two-phone checks (add to `docs/QA.md`)

- [ ] IIT posts "Need a 5th for Valorant" online. DePaul sees it pinned at IIT with "IIT · Valorant", joins, sees the roster and sends a chat message.
- [ ] Tec doesn't see the IIT plan; IIT doesn't see Tec plans.
- [ ] The party code shows on the joiner only after "Count me in", disappears after leaving, and isn't in a direct `games?select=*` call.
- [ ] An IIT account sees masUNO's weekly IIT round night, with "masUNO" as host, and it fills from two phones.
- [ ] A club code skips the waitlist and appears in `master_invite_uses`.
- [ ] A 0.9 build at Tec still sees, joins, chats and gets live updates.

## Decisions needed by Fri Dec 4, noon

- [ ] DePaul and UIC student domains. UIC students and staff share `uic.edu`, so a student-only rule may not be possible; decide whether staff can sign up.
- [ ] Interest tips: region-wide for online plans only (recommended), or for all plans?
- [ ] Props leaderboard: per campus (recommended, no work) or per region?
- [ ] Props on at launch? On in dev today.
- [ ] Who runs the Monterrey weekly night?
- [ ] Update `docs/SPEC.md` and the README from Wed Dec 16 to Thu Dec 10.
