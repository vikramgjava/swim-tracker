#!/usr/bin/env python3
"""SwimTracker MCP server: read a SwimTracker export file and write plan files back.

Local stdio MCP server, Python standard library only, no network access.

Environment:
  SWIM_EXPORT   path to swimtracker-export.json (from the app: Settings -> Export for Claude)
  SWIM_PLAN_DIR folder where write_plan saves plan files (default: the export file's folder)
"""
import datetime as dt
import json
import os
import statistics
import sys

PROTOCOL_VERSION = "2024-11-05"
SERVER_INFO = {"name": "swimtracker", "version": "1.0.0"}
PLAN_FORMAT = "swimtracker-plan"
EXPORT_FORMAT = "swimtracker-export"
SET_TYPES = ["Warm-up", "KICK", "PULL", "Main", "Anaerobic", "Open Water", "Cool Down", "Drill"]


# ---------- data ----------

def export_path():
    p = os.environ.get("SWIM_EXPORT")
    if not p:
        raise ValueError("Set SWIM_EXPORT to the path of swimtracker-export.json.")
    return os.path.expanduser(p)


def load_export():
    with open(export_path(), "r", encoding="utf-8") as f:
        data = json.load(f)
    if data.get("format") != EXPORT_FORMAT:
        raise ValueError("Not a SwimTracker export file (format != swimtracker-export).")
    if data.get("version") != 1:
        raise ValueError(f"Unsupported export version {data.get('version')}; this server reads version 1.")
    return data


def parse_date(s):
    s = s.replace("Z", "+00:00")
    try:
        return dt.datetime.fromisoformat(s)
    except ValueError:
        return dt.datetime.fromisoformat(s[:10])


def day(s):
    # Dates carry the phone's local offset, so .date() is the local calendar day.
    return parse_date(s).date()


def session_day(sess):
    return dt.date.fromisoformat(sess["day"]) if sess.get("day") else day(sess["date"])


def week_start(d):
    # Weeks start on Sunday, as in the app.
    return d - dt.timedelta(days=(d.weekday() + 1) % 7)


# ---------- tools ----------

def tool_profile_and_plan(args):
    d = load_export()
    return {"exportedAt": d["exportedAt"], "profile": d["profile"], "seasonPlan": d["seasonPlan"],
            "stats": d.get("stats", {}), "coachNotes": d.get("coachNotes", []),
            "upcomingWorkouts": [w for w in d["workouts"] if not w["completed"] and day(w["date"]) >= dt.date.today()]}


def tool_sessions(args):
    d = load_export()
    start = dt.date.fromisoformat(args["from"]) if args.get("from") else dt.date.min
    end = dt.date.fromisoformat(args["to"]) if args.get("to") else dt.date.max
    out = [s for s in d["sessions"] if start <= session_day(s) <= end]
    if not args.get("include_sets", False):
        out = [{k: v for k, v in s.items() if k != "sets"} for s in out]
    return {"count": len(out), "sessions": out}


def weekly(d, weeks):
    buckets = {}
    for s in d["sessions"]:
        buckets.setdefault(week_start(session_day(s)), []).append(s)
    rule = d["profile"].get("keptWeekRule", "2 swims of 20+ minutes").split()
    need, minutes = int(rule[0]), int(rule[3].rstrip("+"))

    def counts(s):
        # Same rule as the app: long enough, or at least 80% of the planned yards (older exports lack plannedYards).
        planned = s.get("plannedYards") or 0
        return s["minutes"] >= minutes or (planned > 0 and s["distanceYards"] + 1 >= planned * 0.8)

    this = week_start(dt.date.today())
    rows = []
    for i in range(weeks - 1, -1, -1):
        w = this - dt.timedelta(weeks=i)
        ss = buckets.get(w, [])
        planned = [x for x in d["workouts"] if week_start(day(x["date"])) == w]
        rows.append({
            "weekStart": w.isoformat(),
            "swims": len(ss),
            "yards": sum(s["distanceYards"] for s in ss),
            "longestContinuousYards": max((s["longestContinuousYards"] for s in ss), default=0),
            # One swim must be the longer one, in weeks that planned one (older exports lack didLongerSwim).
            "kept": sum(1 for s in ss if counts(s)) >= need
                    and (any(s.get("didLongerSwim") for s in ss) or not any(s.get("didLongerSwim") is False for s in ss)),
            "plannedWorkouts": len(planned),
            "completedWorkouts": sum(1 for x in planned if x["completed"]),
            "stopReasons": sorted({r for s in ss for r in s.get("stopReasons", [])}),
        })
    return rows


def tool_weekly_summaries(args):
    return {"weeks": weekly(load_export(), int(args.get("weeks", 8)))}


def tool_trends(args):
    d = load_export()
    rows = weekly(d, int(args.get("weeks", 12)))
    longest = [r["longestContinuousYards"] for r in rows if r["swims"]]
    yards = [r["yards"] for r in rows if r["swims"]]

    def delta(series):
        if len(series) < 2:
            return None
        prior = series[-5:-1]
        return series[-1] - statistics.mean(prior)

    paces = []
    for s in d["sessions"]:
        if s.get("effort", 10) <= 6 and s["distanceYards"] > 0 and s["minutes"] > 0:
            paces.append((s["date"][:10], round(s["minutes"] / (s["distanceYards"] / 100), 2)))
    return {
        "stats": d.get("stats", {}),
        "longestContinuous": {"latest": longest[-1] if longest else None, "vsPrevious4Weeks": delta(longest)},
        "weeklyYards": {"latest": yards[-1] if yards else None, "vsPrevious4Weeks": delta(yards)},
        "easyPaceMinPer100": paces[-10:],
        "keptWeeksInWindow": sum(1 for r in rows if r["kept"]),
        "windowWeeks": len(rows),
    }


def tool_check_ins(args):
    d = load_export()
    counts = {}
    for s in d["sessions"]:
        for r in s.get("stopReasons", []):
            counts[r] = counts.get(r, 0) + 1
    recent = [{"date": s["date"][:10], "stopReasons": s.get("stopReasons", []), "effort": s.get("effort"), "notes": s.get("notes", "")}
              for s in d["sessions"][-int(args.get("last", 10)):]]
    return {"stopReasonCounts": counts, "recent": recent}


def tool_strength(args):
    d = load_export()
    return {"strengthSessions": d.get("strengthSessions", []), "strengthDays": d["profile"].get("strengthDays"),
            "heavyLegDays": d["profile"].get("heavyLegDays")}


def validate_workouts(workouts, pool=25):
    problems = []
    for i, w in enumerate(workouts):
        for key in ("title", "date", "focus", "effort_level", "sets"):
            if key not in w:
                problems.append(f"workout {i}: missing {key}")
        try:
            if dt.date.fromisoformat(w.get("date", "")) < dt.date.today():
                problems.append(f"workout {i}: date is in the past")
        except ValueError:
            problems.append(f"workout {i}: date must be YYYY-MM-DD")
        for j, s in enumerate(w.get("sets", [])):
            if s.get("type") not in SET_TYPES:
                problems.append(f"workout {i} set {j}: type must be one of {SET_TYPES}")
            if not isinstance(s.get("reps"), int) or s["reps"] < 1:
                problems.append(f"workout {i} set {j}: reps must be a positive integer")
            if not isinstance(s.get("distance"), int) or s["distance"] % pool:
                problems.append(f"workout {i} set {j}: distance must be a multiple of {pool}")
    return problems


def tool_write_plan(args):
    workouts = args.get("workouts", [])
    pool = 25
    try:
        pool = int(str(load_export()["profile"].get("pool", "25")).split()[0])
    except Exception:
        pass
    problems = validate_workouts(workouts, pool)
    for k, p in enumerate(args.get("season_plan", [])):
        if p.get("phase") not in ("Rebuild", "Base", "Build", "Open water", "Taper"):
            problems.append(f"season_plan {k}: phase must be Rebuild, Base, Build, Open water or Taper")
    if problems:
        return {"written": False, "problems": problems}
    plan = {
        "format": PLAN_FORMAT, "version": 1,
        "createdAt": dt.datetime.now().isoformat(timespec="seconds"),
        "note": args.get("note", ""),
        "replaceFutureWorkouts": bool(args.get("replace_future_workouts", True)),
        "workouts": workouts,
        "seasonPlan": args.get("season_plan", []),
    }
    folder = os.path.expanduser(os.environ.get("SWIM_PLAN_DIR") or os.path.dirname(export_path()))
    os.makedirs(folder, exist_ok=True)
    name = str(args.get("file_name") or f"swimtracker-plan-{dt.date.today().isoformat()}.json")
    if (not name.endswith(".json") or "/" in name or "\\" in name or name.startswith(".")
            or name == os.path.basename(export_path())):
        return {"written": False, "problems": ["file_name must be a plain name ending in .json, not the export file"]}
    base, path, n = name[:-5], os.path.join(folder, name), 2
    while os.path.exists(path):  # never overwrite an earlier plan
        path = os.path.join(folder, f"{base}-{n}.json")
        n += 1
    with open(path, "w", encoding="utf-8") as f:
        json.dump(plan, f, indent=2)
    return {"written": True, "path": path, "workouts": len(workouts),
            "next": "Open the file on the iPhone: SwimTracker -> Settings -> Import Plan from File. The app shows a preview first."}


SET_SCHEMA = {"type": "object", "required": ["type", "reps", "distance", "rest", "instructions"], "properties": {
    "type": {"type": "string", "enum": SET_TYPES}, "reps": {"type": "integer"}, "distance": {"type": "integer"},
    "rest": {"type": "integer", "description": "seconds between reps"}, "instructions": {"type": "string"}}}

TOOLS = {
    "get_profile_and_plan": (tool_profile_and_plan, "Athlete profile, season plan phases, current stats, coach notes and upcoming workouts.",
                             {"type": "object", "properties": {}}),
    "list_sessions": (tool_sessions, "Logged swims in a date range (YYYY-MM-DD). Set include_sets for per-set lap data.",
                      {"type": "object", "properties": {"from": {"type": "string"}, "to": {"type": "string"},
                                                        "include_sets": {"type": "boolean"}}}),
    "weekly_summaries": (tool_weekly_summaries, "Per-week swims, yards, longest continuous swim, kept or not, planned vs done, stop reasons.",
                         {"type": "object", "properties": {"weeks": {"type": "integer", "default": 8}}}),
    "trends": (tool_trends, "Longest swim and weekly yards against the previous 4 weeks, easy pace history, kept weeks, the app's projection.",
               {"type": "object", "properties": {"weeks": {"type": "integer", "default": 12}}}),
    "check_ins": (tool_check_ins, "What made the swimmer stop (breath, arms, legs, boredom, time) and recent notes.",
                  {"type": "object", "properties": {"last": {"type": "integer", "default": 10}}}),
    "strength_sessions": (tool_strength, "Strength workouts from Apple Health and the strength / heavy-leg days.",
                          {"type": "object", "properties": {}}),
    "write_plan": (tool_write_plan,
                   "Write a plan file the iPhone app can import (it previews before applying). Workouts use ISO dates from today on; "
                   "distances in yards, multiples of the pool length. Optional season_plan edits phase dates/milestones.",
                   {"type": "object", "required": ["workouts"], "properties": {
                       "workouts": {"type": "array", "items": {"type": "object", "required": ["title", "date", "focus", "effort_level", "sets"],
                                                               "properties": {"title": {"type": "string"}, "date": {"type": "string"},
                                                                              "focus": {"type": "string"}, "effort_level": {"type": "string"},
                                                                              "skill_goal": {"type": "string"}, "short_version": {"type": "string"},
                                                                              "notes": {"type": "string"}, "sets": {"type": "array", "items": SET_SCHEMA}}}},
                       "season_plan": {"type": "array", "items": {"type": "object", "required": ["phase"], "properties": {
                           "phase": {"type": "string"}, "start_date": {"type": "string"}, "end_date": {"type": "string"},
                           "focus": {"type": "string"}, "milestone": {"type": "string"}}}},
                       "replace_future_workouts": {"type": "boolean", "default": True},
                       "note": {"type": "string"}, "file_name": {"type": "string"}}}),
}


# ---------- JSON-RPC over stdio ----------

def respond(id_, result=None, error=None):
    msg = {"jsonrpc": "2.0", "id": id_}
    if error is not None:
        msg["error"] = error
    else:
        msg["result"] = result
    sys.stdout.write(json.dumps(msg) + "\n")
    sys.stdout.flush()


def handle(req):
    if not isinstance(req, dict):
        respond(None, error={"code": -32600, "message": "Invalid request (batches are not supported)"})
        return
    method = req.get("method")
    id_ = req.get("id")
    if method == "initialize":
        respond(id_, {"protocolVersion": PROTOCOL_VERSION, "capabilities": {"tools": {}}, "serverInfo": SERVER_INFO})
    elif method == "notifications/initialized" or id_ is None:
        return
    elif method == "ping":
        respond(id_, {})
    elif method == "tools/list":
        respond(id_, {"tools": [{"name": n, "description": d, "inputSchema": s} for n, (_, d, s) in TOOLS.items()]})
    elif method == "tools/call":
        params = req.get("params") or {}
        name = params.get("name") if isinstance(params, dict) else None
        args = (params.get("arguments") if isinstance(params, dict) else None) or {}
        if not isinstance(args, dict):
            respond(id_, error={"code": -32602, "message": "arguments must be an object"})
            return
        if name not in TOOLS:
            respond(id_, error={"code": -32602, "message": f"Unknown tool {name}"})
            return
        try:
            result = TOOLS[name][0](args)
            respond(id_, {"content": [{"type": "text", "text": json.dumps(result, indent=1, default=str)}]})
        except Exception as e:  # report as a tool error, keep the server alive
            respond(id_, {"content": [{"type": "text", "text": f"Error: {e}"}], "isError": True})
    else:
        respond(id_, error={"code": -32601, "message": f"Method not found: {method}"})


def main():
    for line in sys.stdin:
        line = line.strip()
        if not line:
            continue
        try:
            req = json.loads(line)
        except json.JSONDecodeError:
            respond(None, error={"code": -32700, "message": "Parse error"})
            continue
        try:
            handle(req)
        except Exception as e:  # never let one bad request stop the server
            respond(req.get("id") if isinstance(req, dict) else None, error={"code": -32603, "message": f"Internal error: {e}"})


if __name__ == "__main__":
    main()
