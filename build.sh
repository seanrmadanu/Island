#!/bin/bash
# Builds Island.app (signed with the Apple Development certificate) into ./build.
#   ./build.sh          build only
#   ./build.sh run      build, then run in this terminal (logs visible, Ctrl-C to quit)
#   ./build.sh open     build, then launch like a normal app
#   ./build.sh install  build, copy to /Applications (needed for Open at login), then launch
#   ./build.sh test     run Awareness's DSP self-test on simulated audio
set -euo pipefail
cd "$(dirname "$0")"

if [[ "${1:-}" == "test" ]]; then
  exec swift run -c release awareness-selftest
fi

swift build -c release --product Island
BIN_DIR="$(swift build -c release --show-bin-path)"
APP="build/Island.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp "$BIN_DIR/Island" "$APP/Contents/MacOS/Island"
cp Resources/Info.plist "$APP/Contents/Info.plist"
# The island's Metal shaders (Shaders/*.metal: the Active column's drum, the liquid metal surface). Needs Apple's Metal Toolchain
# (xcodebuild -downloadComponent MetalToolchain); the build stops if it can't be compiled.
mkdir -p "$APP/Contents/Resources" build/shaders
airs=()
for src in Shaders/*.metal; do
  air="build/shaders/$(basename "${src%.metal}").air"
  if ! xcrun -sdk macosx metal -c "$src" -o "$air"; then
    echo "error: couldn't compile $src (is the Metal Toolchain installed?)" >&2
    exit 1
  fi
  airs+=("$air")
done
if ! xcrun -sdk macosx metallib "${airs[@]}" -o "$APP/Contents/Resources/default.metallib"; then
  echo "error: couldn't link the shaders into default.metallib" >&2
  exit 1
fi
# The custom tool guide (copied next to people's tools as AGENTS.md) and the example tools.
cp docs/TOOLS.md "$APP/Contents/Resources/TOOLS.md"
cp scripts/claude-statusline.sh "$APP/Contents/Resources/claude-statusline.sh"
cp -R ExampleTools "$APP/Contents/Resources/ExampleTools"
# Signed with the Apple Development certificate (not ad-hoc), so macOS keeps Camera, Microphone and
# Accessibility permission across rebuilds. Falls back to ad-hoc when there is no certificate.
IDENTITY="${SIGN_IDENTITY:-Apple Development}"
signed=""
for attempt in 1 2 3; do
  xattr -cr "$APP"   # Finder metadata in ~/Documents can make codesign refuse; clean and retry.
  if codesign --force --sign "$IDENTITY" "$APP" 2>/dev/null; then signed="$IDENTITY"; break; fi
  sleep 1
done
if [[ -z "$signed" ]]; then
  echo "No usable \"$IDENTITY\" certificate; signing ad-hoc (permissions may need re-granting after each build)."
  codesign --force --sign - "$APP" >/dev/null
fi
echo "Built $APP"

# Before quitting a running Island for the new build, let it say "Island is restarting" for a moment. It picks up
# the note within a second; the new Island then says "updated, ready to use" once no AI is working on it
# (scripts/island-working.sh).
restart_notice() {
  pgrep -x Island >/dev/null || return 0
  local note="$HOME/Library/Application Support/Island/restart-notice"
  mkdir -p "$(dirname "$note")"
  touch "$note"
  for _ in $(seq 1 30); do [[ -e "$note" ]] || break; sleep 0.1; done
  if [[ -e "$note" ]]; then rm -f "$note"; else sleep 4; fi
}

# Quits Island and waits for it to be gone; opening it again too soon fails (LaunchServices error -600).
quit_island() {
  pkill -x Island || true
  for _ in $(seq 1 30); do pgrep -x Island >/dev/null || break; sleep 0.1; done
}

case "${1:-}" in
  run)  restart_notice; quit_island; exec "$APP/Contents/MacOS/Island" ;;
  open) restart_notice; quit_island; open "$APP" || { sleep 1; open "$APP"; } ;;
  install)
    restart_notice
    quit_island
    rm -rf /Applications/Island.app
    cp -R "$APP" /Applications/Island.app
    open /Applications/Island.app || { sleep 1; open /Applications/Island.app; }
    echo "Installed /Applications/Island.app" ;;
esac
