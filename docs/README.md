# SwimTracker: season-plan-and-coach branch

See [GALLERY.md](GALLERY.md) for every screen at a glance.

What changed on this branch, how to run it, what to check on your phone, and how to turn on the parts that
need your Apple developer account.

## What changed

**Plan (tab)**
- This Week first: a day strip (done, today, upcoming, missed, strength days) and each planned swim with
  its purpose, yards and minutes. Coming Up, Rebuild Built-in Plan, Season Plan and Race Readiness below.
- A built-in planner fills the week with no API key: technique, steady (varied formats: pyramid, ladder,
  descending rest, broken swim) and a long swim, placed on your swim days and never the day after heavy legs.
  Every fourth week has two test swims (longest continuous and a timed 500/1,000 yd).
- Workout view in large type, one set per row, with the 25-minute version and Log This Swim / Mark Done.

**Dashboard**
- Next swim, This Week, On Track? (your level against where the plan expects you this week, with a
  projected date), trend tiles (longest continuous, easy pace, weekly yards, swims per week, projected mile)
  with change against the previous 4 weeks, last swim against the one before, personal records, badges.

**Coach (tab)**
- Card home: verdict with a number, next swim, the week's focus, last swim in three lines, last week's
  recap, a strength-load warning when relevant, and "Life happens" adjustments (missed a swim, short on time,
  tired or sore, travelling, too easy, too hard) with a before/after preview. All of this works without a key.
- Questions go to a chat sheet. Answers stream in as a headline plus up to 3 bullets (details behind More).
- Model: Opus 5.5 by default (Settings → Coach). "What your coach knows" shows its numbers and notes.

**Statistics**
- On-track and consistency charts, planned vs swum yards, projected mile vs cut-off, continuous minutes,
  swims and strength per week, pace at the same heart rate, stop reasons, open water.
- Endurance progression: the "adaptive" line is now a live projection from your recent weeks (it used to
  follow stored coach targets and never moved). Coach targets show as separate markers.
- Technique: takeaway cards (strokes per length on same-length pool laps only, pace fade, freestyle share,
  swimming vs resting, heart-rate zones).

**Claude on your Mac**
- Settings → Claude on Your Mac: Export for Claude (one file, no API key inside) and Import Plan from File
  (preview first; only the days the plan covers are replaced). The local MCP server is in `tools/swim-mcp`
  (see its README for Claude Code and Claude desktop setup).

**Bay conditions**
- From the Build phase, and on open water workouts: water temperature (Alameda by default), tides
  (San Francisco) and Golden Gate current predictions from NOAA. Information only, never a safety
  clearance. Stations are in Settings; only the station id is sent.

**Data and safety**
- Apple Health swims import automatically on open; deleted ones don't come back; hand-logged swims merge
  with the watch version instead of doubling. Strength workouts are read for the charts and the coach.
- API key in the Keychain. Existing history upgrades in place (tested: main → TestFlight 0030 → current).

## Run it

- Xcode: open `SwimTracker/SwimTracker.xcodeproj`, run the SwimTracker scheme on an iPhone simulator.
- Sample data (Debug only): Product → Scheme → Edit Scheme → Run → Arguments → add `-seedDemoData`.
  Optional environment variables: `START_TAB` (dashboard, statistics, upcoming, coach) and `DEBUG_SCREEN`
  (workout, adjust, checkin, log, knows, chat, onboarding).
- Tests: `xcodebuild test -project SwimTracker/SwimTracker.xcodeproj -scheme SwimTracker -destination 'platform=iOS Simulator,name=iPhone 17'`

## Test checklist for your phone

1. **Setup**: finish the 4 onboarding screens; check the event date and cut-off pace (placeholders).
2. **This week**: Plan tab shows 3 swims on your swim days; open one; the sets are readable at arm's length.
3. **Health import**: swim with the Watch (pool), open the app: the swim appears, the "How did it go?" sheet
   shows, and the planned swim for that day is ticked.
4. **Open water route**: after an open water swim with the Watch, open it from Statistics → All Sessions:
   it should say Open water and show the route map.
5. **Strength**: after a strength workout on the Watch, Statistics → Swims and Strength shows it.
6. **Coach reply**: add your API key (Settings → Coach), tap Ask your coach, ask "Plan my week": you should
   get a short card and a workout proposal to review.
7. **Life happens**: Coach → "Short on time" → Apply; the next swim shrinks.
8. **Notification**: Settings → Reminders → turn on workout reminders; you get one at the set hour on a
   swim day.

## Turning on the parts that need your developer account

**iCloud sync (backup across devices)**
1. In code: remove `@Attribute(.unique)` from `EnduranceTarget.weekNumber` and de-duplicate in
   `savePendingEnduranceTargets` (CloudKit does not allow unique constraints); check every model property
   has a default or is optional.
2. Xcode → target → Signing & Capabilities → + iCloud → CloudKit → add a container
   (e.g. `iCloud.com.vikramgjava.swimtracker`); also add Background Modes → Remote notifications.
3. In `SwimTrackerApp`, create the container with `ModelConfiguration(cloudKitDatabase: .automatic)`.
4. Test on two devices with a copy of your data first.

**Apple Health background delivery (import without opening the app)**
1. Xcode → Signing & Capabilities → HealthKit → tick Background Delivery.
2. In `AutoImportService`, register an `HKObserverQuery` for workouts and call
   `enableBackgroundDelivery(for: .workoutType(), frequency: .immediate)`; run the import in the observer's
   handler and call its completion handler.

**Home screen widget (next swim, kept weeks)**
1. File → New → Target → Widget Extension (new bundle id `com.vikramgjava.swimtracker.widget`).
2. Add an App Group to both targets (e.g. `group.com.vikramgjava.swimtracker`) and move the SwiftData
   store into the group container so the widget can read it.
3. Build a small timeline provider that reads the next workout and the kept-week streak.

## Built-in plan over a season
See `docs/SEASON_SIMULATION.md`: long swims start at about 250 yd, grow ~10% a week with lighter and test
weeks, reach a mile in Base and about 3,500 yd (capped near the goal) in the open water phase, then taper.

## Known limits
- The simulator can't test Health, routes or the live coach; see the checklist above.
- The projected mile is a rough estimate from pool pace; bay currents dominate on the day.
