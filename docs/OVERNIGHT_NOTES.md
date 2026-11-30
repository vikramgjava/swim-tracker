# Overnight build notes (Nov 29–30, 2026)

Branch: `season-plan-and-coach` (local only, not pushed). `main` is untouched.
VJ's uncommitted `MARKETING_VERSION 1.0 → 3.0` edit in project.pbxproj and the xcuserstate file are left
in the working tree and kept out of every commit (commits use HEAD's pbxproj plus only the new file entries).

## Status

| Stage | Status |
|---|---|
| A. Plan and coach | Done (commit 81fcaef), unit tests added (f207f40) |
| B. Consistency | In progress |
| C. Native feel | Not started |
| D. Open water | Not started |
| E. iCloud | Not started |

## How to resume
- Build: `xcodebuild -project SwimTracker/SwimTracker.xcodeproj -scheme SwimTracker -destination 'generic/platform=iOS Simulator' build CODE_SIGNING_ALLOWED=NO`
- Tests: `xcodebuild test -project SwimTracker/SwimTracker.xcodeproj -scheme SwimTracker -destination 'platform=iOS Simulator,name=iPhone 18 Pro'`
- New Swift files must be added to project.pbxproj (the project uses classic file references, not synced folders).

## Judgment calls
- Profile is a Codable struct stored as JSON in UserDefaults (`athleteProfile.v1`), not SwiftData, so services can read it without a model context. Season phases and coach notes are new SwiftData entities (additive; existing data untouched).
- "Current longest continuous" = best swim since the season start; the Settings estimate (default 350 yd) is used until the first swim of the season is logged. Last season's 3,000+ yd swims no longer count toward this season's progress ring.
- Coach endurance targets saved before the season start are treated as last season's and ignored (filter on `setDate`).
- Week 0 = the Sunday-starting week containing the training start date (default: the week the app is first opened after this update).
- Pool unit setting (yards/meters) is passed to the coach; the app itself still stores and shows yards.
- Default model id `claude-sonnet-5-5` (editable in Settings → Coach).
- OPTIONS_START/END text markers replaced by an `offer_choices` tool. The app still stores the choices in that marker format inside the message text so older messages keep rendering.
- Workouts tool: dates are ISO strings; `total_distance` is ignored and computed from sets; the short (~25 min) version is stored in the workout notes under a fixed prefix (no schema change).
