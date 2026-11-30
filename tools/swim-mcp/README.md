# SwimTracker MCP server (Claude on your Mac)

Lets Claude Code or Claude desktop read your SwimTracker data and write a plan back, using your Claude plan
instead of API calls from the phone. Local only: Python standard library, no network access, no installs.

```
iPhone app  --Export for Claude-->  swimtracker-export.json  --read by-->  this server  <-- Claude
iPhone app  <--Import Plan from File--  swimtracker-plan-*.json  <--write_plan--  this server
```

## 1. Export from the phone
SwimTracker → Settings → Claude on Your Mac → **Export for Claude** → Share Export File → save to
iCloud Drive (e.g. `iCloud Drive/SwimTracker/`) or AirDrop it to the Mac. The file has no API key.

## 2. Register the server

Pick the path where the export lives on the Mac, for example
`~/Library/Mobile Documents/com~apple~CloudDocs/SwimTracker/swimtracker-export.json`.

**Claude Code** (from this repo; a project-level `.mcp.json` is included, edit `SWIM_EXPORT` in it), or:
```bash
claude mcp add swimtracker --env SWIM_EXPORT="$HOME/Library/Mobile Documents/com~apple~CloudDocs/SwimTracker/swimtracker-export.json" -- python3 "$PWD/tools/swim-mcp/server.py"
```

**Claude desktop**: Settings → Developer → Edit Config, and add inside `"mcpServers"`:
```json
"swimtracker": {
  "command": "python3",
  "args": ["/Users/vikramjava/Projects/swim-tracker/tools/swim-mcp/server.py"],
  "env": { "SWIM_EXPORT": "/Users/vikramjava/Library/Mobile Documents/com~apple~CloudDocs/SwimTracker/swimtracker-export.json" }
}
```
Restart Claude desktop. Optional `SWIM_PLAN_DIR` sets where plan files are written (default: next to the export).

## 3. Ask Claude
"Using swimtracker, review my last 8 weeks and write next week's plan." Claude calls the tools below and
finishes with `write_plan`. On the phone: Settings → **Import Plan from File** → pick the file → check the
preview → Apply.

## Tools
| Tool | What it returns |
|---|---|
| `get_profile_and_plan` | Profile, season phases, current stats and projection, coach notes, upcoming workouts |
| `list_sessions` | Swims in a date range (`from`, `to`, `include_sets` for per-set data) |
| `weekly_summaries` | Per week: swims, yards, longest, kept, planned vs done, stop reasons |
| `trends` | Longest swim and yards against the previous 4 weeks, easy pace history, kept weeks |
| `check_ins` | What made you stop, counts and recent notes |
| `strength_sessions` | Strength workouts from Apple Health and strength / heavy-leg days |
| `write_plan` | Validates and writes a plan file (dates today or later, distances in pool multiples) |

## File formats (version 1)
- Export: `{"format": "swimtracker-export", "version": 1, "profile", "seasonPlan", "workouts", "sessions",
  "strengthSessions", "coachNotes", "stats"}`. Yards, minutes, seconds; dates ISO.
- Plan: `{"format": "swimtracker-plan", "version": 1, "note", "replaceFutureWorkouts": true,
  "workouts": [{"title", "date": "YYYY-MM-DD", "focus", "effort_level", "skill_goal", "short_version", "notes",
  "sets": [{"type", "reps", "distance", "rest", "instructions"}]}], "seasonPlan": [{"phase", "start_date",
  "end_date", "focus", "milestone"}]}`. Set `type` is one of Warm-up, KICK, PULL, Main, Anaerobic,
  Open Water, Cool Down, Drill. Phase edits that would put phases out of order are rejected by the app.

## Test it
`python3 tools/swim-mcp/test_server.py path/to/swimtracker-export.json` runs every tool and writes a sample plan.
