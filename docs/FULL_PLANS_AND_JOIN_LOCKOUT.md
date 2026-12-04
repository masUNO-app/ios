# Full plans on the map + join lockout

## Context

Emilio raised two ideas on Dec 3:

1. **Full plans disappear from the map.** When campus is busy, the map can look empty because every popular plan is full. Full plans should stay on the map in a different color. People can look at them and bookmark them, but can't join. A filter lets anyone who only wants joinable plans hide them.
2. **Join lockout.** Someone who keeps joining and leaving plans ("cheesing") gets locked out of joining for a while. The wait grows each time, the way a phone locks you out after too many wrong passcodes. Each join already notifies the host, so cheesing also spams hosts.

---

## Part 1: Full plans stay on the map

### What happens today
Full plans are dropped in four places:
- The map query in [LiveGameRepository.swift](../MasUno/Data/Live/LiveGameRepository.swift) (`fetchMapGames`) asks only for plans with a spot left (`.gt("spots_left", 0)`).
- `GameStore.mapGames(now:)` filters out full plans, and the realtime add path won't put a full plan back on the map ([GameStore.swift](../MasUno/Data/GameStore.swift)).
- The mock backend's `onTheMap` drops them ([MockBackend.swift](../MasUno/Data/Mocks/MockBackend.swift)).
- The signed-out map's `guest_games()` function filters them out on the server (`20261113000000_guest_games.sql`).

Most of the "look and bookmark only" experience already exists. A full plan's detail page shows the bookmark and "Alert me if a spot opens" (`EventDetailView`, `case .full`). The mock data has a full padel plan (`IDs.full`) for testing.

### Changes
1. **Data**
   - Remove the "has a spot left" filter from all four places above.
   - Add a migration that recreates `guest_games()` without `going_count < capacity`, so people who haven't signed up see a busy map too.
2. **Pins** ([MapPins.swift](../MasUno/Views/Map/MapPins.swift))
   - A full `EventPin` is grey (`Theme.muted`), keeps the sport emoji, shows a small "Full" badge where "Spot open" goes, and draws under open pins.
   - In a `GroupPin`, a full plan's sport dot is an outline.
   - When someone leaves a full plan, the pin turns back to its sport color. The existing repost already adds the "Spot open" bump.
3. **Popup** ([EventPopup.swift](../MasUno/Views/Map/EventPopup.swift))
   - On a full plan, "Count me in" becomes "Alert me if a spot opens", using the existing `store.toggleSpotAlert`. The bookmark stays.
   - VoiceOver says "Full", and the popup's VoiceOver actions are bookmark and spot alert. There's no way to join.
4. **Counts and lists**
   - The "N plans nearby" chip counts full plans too: they're still plans nearby, and the point is a map that looks alive. The Online view's "2 open" bubbles count only joinable lobbies.
   - The search list, `PinGroupSheet` and the Online view's city list (`OnlineLobbyListView`) put full plans last, marked "Full". Their buttons are "Alert me" instead of "Count me in".
5. **Filter** ([FilterSheet.swift](../MasUno/Views/Map/FilterSheet.swift), `EventMapViewModel`)
   - Add `openOnly: Bool`, shown as an "Only open plans" toggle, off by default.
   - It's applied in `matchesFilter`, so it works on both the in-person map and the Online view, and counts toward the filter badge.
   - Reset clears it.

---

## Part 2: Join lockout

### Rules (defaults; each is one constant, easy to tune)
- **Strike:** leaving a plan less than **2 hours** after you joined it. The time comes from `rsvps.joined_at`.
  - Leaving a plan that was cancelled is not a strike.
  - Leaving after the host changed the time or place since you joined (a `time_or_place_changed` row in `private.game_activity`) is not a strike.
  - Leaving more than 2 hours after joining is not a strike.
- **Free strikes:** the first **3** in a rolling 24 hours.
- **Lockout ladder:**

  | Strike | Lockout |
  |---|---|
  | 4th | 5 minutes |
  | 5th | 15 minutes |
  | 6th | 1 hour |
  | 7th and later | 24 hours |

- **Reset:** strikes drop to zero after 24 hours with no new strike.
- **What's blocked:** only joining. You can still browse, bookmark, set spot alerts, chat in plans you're in, host your own plans, and leave plans. Leaving is never blocked, so no one gets stuck in a plan.
- **Exempt:** the two App Review accounts never get strikes (`private.join_lockout_exempt`, by email, so a re-created account stays exempt; `20261207000100_review_accounts_skip_lockout`). Reviewers join and leave a lot.

### Backend (new migration, e.g. `20261206000000_join_lockout.sql`)
- **New table** `private.join_strikes`:
  - Columns: `user_id uuid primary key references public.profiles on delete cascade`, `strikes int`, `last_strike_at timestamptz`, `locked_until timestamptz`.
  - It's in the private schema, so the API can't reach it directly.
  - This follows the `invite_attempts` pattern in `20261114000000_invites_and_beta.sql`.
- **`private.add_join_strike(user)`:**
  - Resets the count if the last strike was more than 24 hours ago.
  - Adds one strike and sets `locked_until` from the ladder.
- **`leave_game`** (latest version is in `20261109000000_review_fixes.sql`):
  - Before deleting the RSVP, read its `joined_at`.
  - After leaving, call `add_join_strike` if the leave counts under the rules above.
- **`join_game`** (latest version is in `20261119000000_security_fixes.sql`):
  - Right after `lock_visible_game`, raise `join_locked` if `locked_until > now()`.
  - Rejoining a plan you're already in still returns early, so a retry never shows the lock by mistake.
- **`my_profile` view:** add `join_locked_until` and `join_strikes` (counting only strikes from the last 24 hours) at the end of the column list. The view is replaced, and replacing a view can only add columns at the end.
- **Docs:** add `join_locked` to the error codes in `docs/API.md`.

### App
- **Error and profile data**
  - Add `DomainError.joinLocked`: map `"join_locked"` in `init(serverCode:)`, with the message "You've left a lot of plans quickly. You can join again soon."
  - The profile model gets `joinLockedUntil` and `joinStrikes` from `MyProfileRow` in `LiveRows.swift`.
- **Locked "Count me in" buttons**
  - Add one shared helper, `store.joinLock(now:) -> Date?`.
  - While locked, every "Count me in" is disabled and reads "Join in 4:59", counting down inside a `TimelineView`, like "Try again in 1 minute" on a locked phone.
  - Representative places: `EventPopup`, `EventDetailView`, `OnlineLobbyListView`, `PinGroupSheet`, `SavedGamesSheet`. The plan is to use one shared button so the rule lives in one place.
- **After a leave**
  - Refresh `my_profile` so the lock and strike count are up to date.
  - If the server still answers `join_locked`, for example because two phones are signed in to the same account, refresh the profile and show the countdown.
- **Warning before a lockout**
  - The existing leave dialog adds a line when this leave would start a lockout: "Leaving now means you'll have to wait 5 min before joining another plan."
  - This shows only when the leave counts as a strike and you already have 3 strikes.
- **Join from a notification:** `PushNotificationService`'s "Count me in" action handles `.joinLocked` the way it already handles `.full`.
- **Mock backend:** copy the same rules into `MockBackend`, so `-liveAuth NO` and UI tests behave like the server. Add a `-screen join-locked` debug hook.
- **Spanish:** add every new string to `Localizable.xcstrings` (inserted in place, never re-sorted).

### Older app builds
The server enforces the lockout. An older build that hits it shows the generic error for an unknown code. To avoid that, ship this app version before pushing the migration to prod. Dev can get it right away.

---

## Order of work
1. Part 1, app only: pins, popup, lists, filter, mock backend, then the `guest_games` migration.
2. Part 2 migration and pgTAP test. Push to dev only with your approval (the push command needs it).
3. Part 2 app changes: error, profile, shared join button, leave warning, push action, mocks.
4. Spanish strings and docs (`docs/API.md`, `supabase/README.md`).

## Verification
- **Database tests:** `supabase/tests/database/join_lockout.test.sql`, run rolled back on dev through `scratchpad devrun.sh`. It checks:
  - Leaves that count as strikes and leaves that don't (late, cancelled plan, host changed the plan).
  - Each step of the ladder.
  - The 24-hour reset.
  - `join_game` raises `join_locked` while locked, and leaving still works.
  - `my_profile` shows the lock.

  Re-run `guest_games`, `regions`, `online_map` and `virtual_plans`. Add a check that `guest_games` now returns full plans.
- **Unit tests (masUNOTests):**
  - Full plans are in `mapGames` but not in the open count.
  - The open-only filter works.
  - A full plan that gets a spot back turns into an open pin.
  - The mock lockout ladder, the 24-hour reset and the "would lock" warning are correct.
  - `DomainError("join_locked")` maps to `.joinLocked`.
- **UI tests (masUNOUITests):**
  - Tapping the full padel pin shows "Alert me if a spot opens" and no "Count me in".
  - With "Only open plans" on, the full pin is hidden.
  - On `-screen join-locked`, "Count me in" shows the countdown and is disabled.
- **By hand:** on the iPhone 18 Pro (iOS 27.2) with mocks, in light, dark and Spanish:
  - Check full pins and the popup.
  - Leave plans four times to trigger the lockout and watch the countdown.
  - Then run live on dev with Quinn Tester.

## Open questions (defaults above until decided)
- Are the strike window (2 hours), free strikes (3 a day) and ladder (5 min / 15 min / 1 hour / 24 hours) right?
- Should a lockout also block hosting new plans? The default is no.
- Should a host see anything about players who cheese? The default is no: the lockout itself cuts the notification spam.
