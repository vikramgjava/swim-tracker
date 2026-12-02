# Overnight build notes (Nov 29–30, 2026)

Branch: `season-plan-and-coach` (local, not pushed). `main` is untouched.
VJ's uncommitted `MARKETING_VERSION 1.0 → 3.0` edit in project.pbxproj and the xcuserstate file are left
in the working tree and kept out of every commit (commits use HEAD's pbxproj plus only the new file entries).

## Status

| Stage | Status |
|---|---|
| A. Plan and coach | Done |
| B. Consistency | Done (background delivery skipped, see below) |
| C. Native feel | Done |
| D. Open water | Done (needs a real device to verify) |
| E. iCloud | Skipped on purpose (see below) |
| Statistics charts | Done: 9 new charts |
| Onboarding (exploratory) | Done |
| TestFlight | 3.2 (202611300030) uploaded 00:32 PT from commit b4a6e1d — **install this one**. An earlier 3.2 (202611300004, 00:06 PT, dc83e2e) lacks the encryption key and the review fixes. Internal testing only. |

## Verified
- `xcodebuild build` (simulator) succeeds after every commit.
- 29 unit tests pass (`xcodebuild test`, iPhone 18 Pro simulator, iOS 27.2): plan generation, week numbering,
  kept weeks, missed-week rules, workout parsing and distance totals, choices block, old analysis decoding,
  profile decoding, Keychain migration, chart rendering with and without data, coach tools and prompt content.
- Upgrade over existing data: an old-schema store (40 swims, analyses, a chat message, an endurance target, a
  workout) created with the main-branch models opened in the new app with nothing lost; new columns and the
  season plan were added.
- Real upgrade path (00:10 PT): built the main-branch app (806fd73) from a worktree, installed it on a
  simulator, let it create its store and set its meters→yards flag, filled the store with 40 swims (8 with
  analyses), a chat message, a workout and an endurance target, and put an API key in its UserDefaults. Then
  installed the new build (dc83e2e, the TestFlight commit) over it. Result: all 40 swims (63,400 yd total,
  unchanged, so no second yards conversion), 8 analyses, the chat message, workout and endurance target were
  still there; no migration error; the yards flag stayed set; the key moved to the Keychain and left
  UserDefaults; the 5 season phases were added. Onboarding showed on first launch.
- API key migration: a key in the app's UserDefaults moved to the Keychain and was removed from UserDefaults
  (signed simulator build; unsigned builds cannot use the Keychain).
- Screens walked in the simulator in light, dark and accessibility-large text with demo data.

## Later builds (newest first; install the newest)
- **3.2 (202612011748), Dec 1 17:50 PT, tag build-1748 — recommended.** Wrong-pool-length detection and fix (Jan 24
  record), believable record paces, "This looks wrong"; training start date (moves to Dec 7, 2026); work trips
  (no swimming by default), re-entry weeks, 2 weeks/quarter travel budget; docs/TRAVEL_SIMULATION.md.
- **3.2 (202611300726), 07:31 PT, tag build-0726 — recommended.** Statistics extras: best pace by distance, threshold
  pace from tests (sets plan targets), race-pace readiness, compare with a similar swim, when you swim, analyses link.
- 3.2 (202611300709), 07:14 PT, tag build-0709. Coach answers finish while the app is suspended (background
  URLSession hand-off, tool chains across wakes, notification).
- 3.2 (202611300657), 07:00 PT, tag build-0657. Coach rebuilt as a persistent timeline (app-level service, retry,
  badge, Markdown, archived old chats, rich answers with Apply/Undo).
- 3.2 (202611300639), 06:43 PT, tag build-0639. Polish pass, heart rate, records comparison, Monthly Progress and
  swim grid back, appearance setting, restored cut items (see WHAT_CHANGED_FROM_MAIN.md), week one at 350 yd.
- **3.2 (202611300251), 02:53 PT, commit 5de0c04 (tag build-0251) — recommended.** Adds NOAA bay conditions,
  no test swims right after missed weeks, edge-case season simulations, screen gallery. If anything looks
  wrong, 202611300224 (tag stable-0224) is the fallback.
- 3.2 (202611300224), 02:26 PT, commit 7556b3a (tag stable-0224). Fourth review fixes (hostile plan files,
  streaming cut-offs, MCP server robustness), Coach "Behind pace" wording, docs and screenshots.
- 3.2 (202611300210), 02:12 PT, commit 959b308. Season-simulation caps on long swims and
  steady volume, streaming coach answers with fallback, day-one trend tiles hidden until there is data.
- 3.2 (202611300154), 01:56 PT, commit 2718af4. Adds Export for Claude / Import Plan and the
  local MCP server (tools/swim-mcp).
- 3.2 (202611300143), 01:45 PT, commit be8b71b: third review fixes, consistent numbers, model picker.
- 3.2 (202611300126), 01:28 PT, commit a9ffbc6: test swims, varied sets, recap, readiness, badges.
- 3.2 (202611300111), 01:14 PT, commit daf9b47: built-in week plan and Plan tab, new Dashboard, live
  endurance projection (the old adaptive line followed stored coach targets, so it never moved), Coach card
  home with instant adjustments and short structured answers, Opus 5.5 default, Technique takeaway cards,
  second review fixes.
- See docs/README.md for the feature list and the phone test checklist.

## Code review fixes (commit b4a6e1d)
A review of the branch found and I fixed: check-in sheet reappearing after a swipe; an extra swim marking
the next day's planned workout done; Watch import duplicating a hand-logged swim; onboarding able to clear a
migrated API key; notification taps ignored on cold launch; coach plan edits leaving overlapping phases;
stale proposed workouts in the review card; a single offered choice showing raw markers; time zone handling
for ISO dates. Info.plist now declares ITSAppUsesNonExemptEncryption = NO.

## TestFlight: what VJ may need to do
I cannot sign in to App Store Connect from this Mac (no API key; browser not signed in). If the internal
group does not auto-distribute: App Store Connect → Apps → Alcatraz Swim Plan → TestFlight → Internal
Testing → your group (or a new one with only you) → Builds → + → 3.2 (202611300030). "Build Removed" on the
old entry is most likely the 90-day expiry of the earlier 3.1 build (not confirmed).

## Not verified (needs VJ's phone)
- Apple Health: auto import, effort score, pool/open water flag, water temperature, routes, strength workouts.
- Live coach replies (no API key on this Mac; nothing was sent to the Anthropic API).
- Notifications firing at the scheduled time.

## Judgment calls
- Profile is a Codable struct in UserDefaults (`athleteProfile.v1`). Season phases and coach notes are new
  SwiftData entities (additive). New SwimSession fields are optional (stopReason, isOpenWater,
  waterTemperatureF, locationName).
- Event defaults: Alcatraz Sharkfest, Sept 25 2027, 1.5 mi, cut-off 40 min/mile — placeholders from unverified
  research, editable and labelled "confirm". Goal 3,200 yd continuous by Aug 28 2027.
- "Current longest continuous" = best swim since the season start; the Settings estimate (350 yd) is used until
  the first swim of the season. Last season's swims stay in history but don't count toward this season.
- Coach endurance targets saved before the season start are ignored (last season's).
- Season starts the week onboarding is completed; week 0 is that Sunday-starting week.
- Pool unit setting goes to the coach; the app still stores and shows yards.
- Default model id `claude-sonnet-5-5` (Settings → Coach).
- OPTIONS_START/END markers replaced by an `offer_choices` tool; choices are still stored in that format inside
  the message text so old messages render.
- Workouts: ISO dates; totals computed from sets; ~25-minute short version stored in notes under a fixed prefix.
- Accepting new workouts replaces only future undone workouts; missed past ones are kept for planned-vs-done.
- Mile projection = pace of the week's longest continuous swim × 17.6 × 1.06 (rough; currents dominate).
- TestFlight build used MARKETING_VERSION=3.2 and a timestamp build number on the command line, because earlier
  uploads were 3.1 and the working tree says 3.0. No project file was changed for this.

## Skipped and why
- XCUITest target: skipped to avoid touching signing and the shared test run; screens were walked with
  simctl screenshots, debug launch hooks (START_TAB, DEBUG_SCREEN) and render tests instead.
- Splitting the largest view files: skipped (risk without UI tests; no behaviour gain).
- HealthKit background delivery: needs a new entitlement and provisioning change; import runs on open/foreground.
- iCloud/CloudKit: `EnduranceTarget.weekNumber` is `@Attribute(.unique)`, which CloudKit does not allow, and an
  iCloud container must be created in the developer account. Doing it means a schema change plus account setup.
  Steps: remove the unique attribute (dedupe in code), make all attributes optional/defaulted, add the iCloud
  capability with a container in Xcode, then `ModelConfiguration(cloudKitDatabase: .automatic)`.
- Home screen widget: needs a new App ID / app group registered in the developer account.

## How to resume
- Build: `xcodebuild -project SwimTracker/SwimTracker.xcodeproj -scheme SwimTracker -destination 'generic/platform=iOS Simulator' build CODE_SIGNING_ALLOWED=NO`
- Tests: `xcodebuild test -project SwimTracker/SwimTracker.xcodeproj -scheme SwimTracker -destination 'platform=iOS Simulator,name=iPhone 18 Pro'`
- Demo data for screenshots (Debug only): launch with `-seedDemoData` (and env `START_TAB=statistics` etc.).
- New Swift files must be added to project.pbxproj (classic file references).
