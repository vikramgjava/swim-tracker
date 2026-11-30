"""Smoke test: python3 tools/swim-mcp/test_server.py EXPORT.json [PLAN_DIR]
Runs every tool against an export file and writes a sample plan.json."""
import json, subprocess, sys, os, datetime as dt
HERE = os.path.dirname(os.path.abspath(__file__))
EXPORT = sys.argv[1]
PLAN_DIR = sys.argv[2] if len(sys.argv) > 2 else os.path.dirname(os.path.abspath(EXPORT))
srv = subprocess.Popen([sys.executable, os.path.join(HERE, "server.py")], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True,
                       env={**os.environ, "SWIM_EXPORT": EXPORT, "SWIM_PLAN_DIR": PLAN_DIR})
def call(i, method, params=None):
    srv.stdin.write(json.dumps({"jsonrpc": "2.0", "id": i, "method": method, "params": params or {}}) + "\n"); srv.stdin.flush()
    return json.loads(srv.stdout.readline())
print(call(1, "initialize", {"protocolVersion": "2024-11-05", "capabilities": {}, "clientInfo": {"name": "t", "version": "1"}})["result"]["serverInfo"])
srv.stdin.write(json.dumps({"jsonrpc": "2.0", "method": "notifications/initialized"}) + "\n"); srv.stdin.flush()
tools = call(2, "tools/list")["result"]["tools"]; print("tools:", [t["name"] for t in tools])
for i, name in enumerate(["get_profile_and_plan", "weekly_summaries", "trends", "check_ins", "strength_sessions"]):
    r = call(10 + i, "tools/call", {"name": name, "arguments": {}})["result"]
    print(name, "error" if r.get("isError") else "ok", len(r["content"][0]["text"]), "chars")
r = call(20, "tools/call", {"name": "list_sessions", "arguments": {"from": "2026-11-01", "include_sets": False}})["result"]
print("list_sessions:", json.loads(r["content"][0]["text"])["count"])
bad = call(21, "tools/call", {"name": "write_plan", "arguments": {"workouts": [{"title": "x", "date": "2020-01-01", "focus": "Technique", "effort_level": "5/10", "sets": [{"type": "Main", "reps": 2, "distance": 33, "rest": 10, "instructions": ""}]}]}})["result"]
print("bad plan rejected:", json.loads(bad["content"][0]["text"])["problems"])
d1 = (dt.date.today() + dt.timedelta(days=1)).isoformat(); d2 = (dt.date.today() + dt.timedelta(days=3)).isoformat()
good = {"note": "Mac-made plan: two easy swims", "workouts": [
  {"title": "Mac: technique", "date": d1, "focus": "Technique", "effort_level": "4/10", "short_version": "4x50 easy",
   "sets": [{"type": "Warm-up", "reps": 1, "distance": 200, "rest": 0, "instructions": "easy"}, {"type": "Drill", "reps": 6, "distance": 50, "rest": 20, "instructions": "catch-up"}]},
  {"title": "Mac: long swim", "date": d2, "focus": "Long swim", "effort_level": "5/10",
   "sets": [{"type": "Main", "reps": 1, "distance": 600, "rest": 0, "instructions": "continuous"}]}],
  "file_name": "sample-plan.json"}
r = call(22, "tools/call", {"name": "write_plan", "arguments": good})["result"]
print("write_plan:", json.loads(r["content"][0]["text"]))
print("unknown tool:", call(23, "tools/call", {"name": "nope"}).get("error"))
srv.stdin.close(); srv.wait()
