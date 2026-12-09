#!/bin/bash
# Tells Island that an AI assistant is working on it, so the closed island shows the "line" loader beside the
# notch and hovering says "Island is currently being used by <name>".
#   scripts/island-working.sh on [name]   start (or refresh) — name defaults to Claude
#   scripts/island-working.sh off         stop
# It turns itself off if not refreshed for 20 minutes.
set -euo pipefail
dir="$HOME/Library/Application Support/Island"
file="$dir/agent-working.json"
case "${1:-}" in
  on)
    mkdir -p "$dir"
    name="${2:-Claude}"
    name="${name//\\/}"; name="${name//\"/}"
    printf '{"by":"%s","updated":%s}\n' "$name" "$(date +%s)" > "$file.tmp" && mv "$file.tmp" "$file" ;;
  off) rm -f "$file" ;;
  *) echo "usage: $0 on [name] | off" >&2; exit 2 ;;
esac
