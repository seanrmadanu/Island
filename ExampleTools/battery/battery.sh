#!/bin/bash
# An example Island tool. Island starts it while the tool is on, reads one JSON object per line from what it
# prints, and sends it events ({"event":"settings"|"button"|"stop", ...}) on standard input.
# Settings arrive as JSON in $ISLAND_SETTINGS at start, and as {"event":"settings"} lines when they change.

setting() { /usr/bin/python3 -c 'import json,sys; print(json.loads(sys.argv[1]).get(sys.argv[2], ""))' "$1" "$2"; }
settings="$ISLAND_SETTINGS"
warned=0
was_charging=""

check() {
  local info level charging below
  info=$(pmset -g batt)
  level=$(grep -Eo '[0-9]+%' <<<"$info" | head -1 | tr -d '%')
  [[ -z "$level" ]] && { echo '{"status":"No battery"}'; return; }
  charging=$(grep -q 'AC Power' <<<"$info" && echo yes || echo no)
  below=$(setting "$settings" below); below=${below:-20}
  echo "{\"status\":\"$level%$([[ $charging == yes ]] && echo ', charging')\"}"
  if [[ $charging == no && $level -lt $below && $warned == 0 ]]; then
    echo "{\"alert\":{\"title\":\"Battery at $level%\",\"subtitle\":\"Time to plug in\",\"symbol\":\"battery.25percent\"}}"
    warned=1
  fi
  [[ $charging == yes || $level -ge $below ]] && warned=0
  if [[ $charging == yes && $was_charging == no && $(setting "$settings" charging) == True ]]; then
    echo "{\"alert\":{\"title\":\"Charging\",\"subtitle\":\"Battery at $level%\",\"symbol\":\"bolt.fill\",\"seconds\":3}}"
  fi
  was_charging=$charging
}

check
while true; do
  # Wait up to a minute for a message from Island, then check again.
  if read -r -t 60 line; then
    case "$line" in
      *'"stop"'*) exit 0 ;;
      *'"settings"'*) settings=$(/usr/bin/python3 -c 'import json,sys; print(json.dumps(json.loads(sys.argv[1])["settings"]))' "$line"); check ;;
      *'"check"'*) check; echo '{"log":"Checked"}' ;;
    esac
  elif [[ $? -le 128 ]]; then
    exit 0   # Island closed our input: it's quitting
  else
    check
  fi
done
