#!/bin/bash
# Island's status line for Claude Code: saves the plan usage Claude Code passes in (the `rate_limits`
# 5-hour and weekly windows) to ~/Library/Application Support/Island/claude-usage.json for the Limits page.
#
# Set up from Island (AI Limits settings > "Set up"), which adds this to ~/.claude/settings.json:
#   "statusLine": {"type": "command", "command": "/Users/sean/Documents/Island/scripts/claude-statusline.sh"}
# To keep another status line too, set ISLAND_STATUSLINE_NEXT to its command; it gets the same input and its
# output is printed as the status line. Without one, this prints a short "Claude 5h 12% · week 30%" line.
# Reads nothing but stdin; writes only that one file.
input=$(cat)
out="$HOME/Library/Application Support/Island/claude-usage.json"
mkdir -p "$(dirname "$out")"
printf '%s' "$input" | /usr/bin/python3 -c '
import json, sys, time, os
try:
    d = json.load(sys.stdin)
except Exception:
    sys.exit(0)
rl = d.get("rate_limits")
if not isinstance(rl, dict) or not rl:
    sys.exit(0)   # not on a Pro/Max plan, or no reply yet this session: keep the last saved numbers
keep = {k: rl[k] for k in ("five_hour", "seven_day") if isinstance(rl.get(k), dict)}
path = sys.argv[1]
tmp = path + ".tmp"
with open(tmp, "w") as f:
    json.dump({"rate_limits": keep, "updated_at": time.time()}, f)
os.replace(tmp, path)
' "$out" 2>/dev/null
if [ -n "$ISLAND_STATUSLINE_NEXT" ]; then
    printf '%s' "$input" | /bin/bash -c "$ISLAND_STATUSLINE_NEXT"
else
    printf '%s' "$input" | /usr/bin/python3 -c '
import json, sys
try:
    rl = json.load(sys.stdin).get("rate_limits") or {}
except Exception:
    sys.exit(0)
parts = []
for k, label in (("five_hour", "5h"), ("seven_day", "week")):
    used = (rl.get(k) or {}).get("used_percentage") if isinstance(rl.get(k), dict) else None
    if isinstance(used, (int, float)):
        parts.append("%s %d%%" % (label, round(used)))
if parts:
    print("Claude " + " \u00b7 ".join(parts))
' 2>/dev/null
fi
