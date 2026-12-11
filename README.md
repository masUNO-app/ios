# masUNO (iOS)

masUNO helps college students find a plan on a map (pickup sports, or esports played online), host one, and
fill the last open spots. SwiftUI, iOS 18.0+, with Liquid Glass controls on iOS 26 and later.

**Where things stand (Dec 7):**
- **1.0 is live on the App Store.** Prod's `min_supported_version` is `"1.0"` and email codes are on.
- **`main`** also has one global map, sign-up with any `.edu` / `.edu.mx` email, the blocked sign-up digest
  and the push fix (#31).
- **1.1 is in progress:** campus-only plans and the "Only my campus" filter (`campus-only-plans`).
- **1.1.1 (`release/1.1.1`):** the fix for the crash when opening the app from a notification, Discord or
  WhatsApp invites in the join details of any plan, your chat time under the last bubble of a run, and a
  steadier switch between the in-person and Online maps.

Docs: [Spec](docs/SPEC.md) · [API contract](docs/API.md) · [QA script](docs/QA.md) · [Backend](supabase/README.md) ·
[Trello](https://trello.com/b/mq7VsJY6/2026-unamas)

## The pieces

| Piece | What | Where |
| --- | --- | --- |
| iOS app | SwiftUI client, bundle ID `com.masuno.app` | `MasUno/` |
| Backend | Supabase: Postgres, RLS, RPCs, Realtime, edge functions. `masuno-dev` for Debug, `masuno-prod` for Release | `supabase/` |
| Alerts | Reports, sign-ups, new campuses and invites post to the team Discord from the database | `supabase/README.md` |
| Website | `masuno-app.github.io`: Privacy & Terms, Support, the waitlist (mirrored to a Google Sheet, N38) | SPEC §8, `docs/API.md` |
| CI | `ios.yml`: Release build, plus unit and UI tests on iOS 18.6, 26.5 and 27.2. `database.yml`: pgTAP. `backend-sync.yml`: syncs migrations to dev on PRs and to prod on merge, and keeps prod awake | `.github/workflows/` |
| Design | Figma, 1.0 frames (SPEC §7.7) | Arianna |

## Setup

```sh
brew install xcodegen                          # once
git clone https://github.com/masUNO-app/ios.git && cd ios
cp Config.xcconfig.template Config.xcconfig    # keys from the password manager, or leave placeholders for mocks
xcodegen generate                              # makes masUNO.xcodeproj from project.yml
open masUNO.xcodeproj                          # run the masUNO scheme
```

- **Generated project:** `masUNO.xcodeproj` is generated and git-ignored. Change `project.yml` instead, and re-run
  `xcodegen generate` after pulling or adding files.
- **Keys:** `Config.xcconfig` is git-ignored. Debug points at `masuno-dev`, Release at `masuno-prod`. Archives
  refuse placeholder Release values.
- **Backends:** a Debug build uses `masuno-dev` when it has real Debug keys. It runs on in-memory mocks (faked
  sign-in, nothing kept) with `-liveAuth NO`, with any `-screen`, or without keys. Unit tests use mocks.

**Design review:** `-screen <name>` opens a screen on mocks, for example `detail-open`, `detail-campus-only`, `edit`,
`filter`, `chat`, `me`, `settings`, `guest` or `onboarding-signup`. The full list is above `openDebugScreen` in
`AppViewModel.swift`.

Other launch options:
- `-mockLocation YES` pins you at Tec.
- `-esports NO` gives sports-only fixtures.
- `-mockGames 150` adds copies of the games, for profiling.
- `-appearance dark` forces dark mode.
- `-screenshots YES` gives App Store fixtures (`scripts/screenshots.sh`).

## How we work

- **PRs:** `main` is protected: open a PR, get one approval from the other coder, and squash merge. If your branch
  was stacked on a PR that just landed, rebase it with `git rebase --onto origin/main <old base>`.
- **Reviewers:** `CODEOWNERS` picks them: views, view models and `DesignSystem/` → Ethan; `supabase/` → Emilio;
  `Data/` and `docs/API.md` → both.
- **Trello and screenshots:** every PR links its Trello card, and screen changes need screenshots for Arianna.
- **Migrations:** `backend-sync` applies migrations to dev from every PR and to prod only on a merge into `main`.
  A new app build must never depend on a migration prod doesn't have yet.

## Architecture

MVVM, one folder per layer:

```
MasUno/
├── App/           # @main, ContentView (launch gate + root NavigationStack), Route
├── Models/        # Pure data: Game, Profile, Activity, Place, Chat, University, DomainError, AppConfig
├── Services/      # Location, push, language, appearance, build channel
├── Data/          # Repository protocols, Live/ and Mocks/, GameStore. The only place that imports Supabase
├── ViewModels/    # Per-screen state and intents
├── Views/         # Map/, Detail/, GameForm/, Chat/, Me/, Onboarding/, Settings/, Safety/, Launch/
├── DesignSystem/  # Theme, tokens, components; DEBUG ComponentGallery
└── Utilities/     # EventFormat, TextFilter
MasUnoTests/       # Unit tests (Cmd-U)
MasUnoUITests/     # UI, accessibility audit and large-text tests
supabase/          # Migrations, edge functions, seed, pgTAP tests
docs/              # Spec, API contract, QA script, submission notes
```

- **Data flow:** views bind to `@Observable` view models. Screens read `GameStore` from the environment, which sits
  over the repository protocols. `Data/AppServices.swift` is the one place that picks mock or live.
- **Navigation:** the launch gate and app-level sheets are in `AppViewModel`. `masuno://game/<id>` opens a plan.
- **Copy says "plan":** code names (`Game`, `Event…`) are unchanged.

## Behavior worth knowing

- **Campuses are data.** Open campuses come from the server, and your campus from `my_profile`. A school email
  with no campus yet opens one on its first verified sign-up, and the team names it with `private.update_campus`
  (`supabase/README.md`). No release needed.
- **One global map.** Every campus but the demo shares one region, so students see and join every school's plans.
  In 1.1 a host can make a plan campus-only (others see it but can't join), and the Filter sheet can hide other
  schools' plans.
- **Join details** (a party code or a group chat invite) are read only by the host and the people going, on online
  and in-person plans. The server refuses links, so a Discord or WhatsApp invite is saved without its https://
  (`discord.gg/abc123`) and the plan opens it (`JoinLink`). Any other link is still refused.
- **Notification taps:** `NotificationCenterBridge` uses the delegate's completion-handler methods and calls them on
  the main thread (`finishOnMain`). The async forms crashed opening the app from a notification.
- **Map switch:** the real map and the Online view both stay loaded once shown, and the map-mode button only
  fades between them (`MapLayer`). Rebuilding the real map on every switch made the bottom bar's glass ripple.
- **Guests** see the map and plans without names. Joining, saving, hosting and Who's going ask for an account.
- **Language:** Spanish when the device is in Spanish, English otherwise. Settings › Language overrides it. Strings
  live in `MasUno/Localizable.xcstrings`. Build copy outside `Text` with `String.app("…")` so the override applies.
- **Server switches:** chat and push follow `app_config` (`chat_enabled`, `push_enabled`). Spots are first come,
  first served: organizer approval is post-MVP.
- **Accessibility:** `AccessibilityAuditUITests` (accepted findings in `AuditKnownIssues.swift`), `LargeTextUITests`
  at AX5, and `ContrastTests` on the color tokens. The device-only checks are in [QA.md](docs/QA.md).

## TODO

- [ ] **1.1:** `20261209000000_campus_only_plans` must be on prod (merge to `main`) before the 1.1 build is uploaded.
- [ ] **Later:** organizer approval, profile photos.
