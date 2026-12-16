# Island

A Dynamic Island for the MacBook's camera notch, and the home for every tool built for this Mac.
Tools live inside the island instead of each having its own menu bar icon. Island has no menu bar
icon and no Dock icon.

## Using it

Move the pointer onto the notch. The island grows out of it:

- **Left:** the time and date.
- **Middle:** active tasks, one row per running tool, and the three newest notifications (click them for all of them) (for example "Listening for "Sean""). Click a row to open that tool's settings.
- **Right:** what's playing in Music or Spotify, with previous, play/pause and next. Under it, a stack with one row per app that is making sound, each with − and + to turn that app alone down or up (0% to 150%).
- **Lyrics:** while music plays, click the green bars beside the closed notch. The lyrics stay open until you click ×.
- **Search and browse (magnifying glass, top right):** two panels drop below the notch, like Spotlight: a "Search or Ask"
  field and a list of Tools ⌘1, Active ⌘2, Settings ⌘3 and Island ⌘4 (Open at login, Make a tool, Quit Island). Type to
  find a tool or setting, or type a command and press Return: "open Timer", "turn Awareness off", "turn off knock
  alerts", "make the prompter text bigger". Island makes the change and drops a confirmation saying what changed and
  where that setting lives (Island › Awareness › Knocks & doorbells). If a command fits several settings, it lists them
  and changes nothing.

Move the pointer away and it tucks back into the notch. While you type in a field it stays open;
press Esc or click elsewhere to let it close.

Alerts (like Awareness's "Hey, someone's calling you") drop out of the notch on their own.

## Build

```
./build.sh install   # build, copy to /Applications, launch (needed for Open at login)
./build.sh run       # build and run in this terminal, with logs
./build.sh test      # Awareness's DSP self-test
scripts/test-all.sh  # every unit test (95) plus the Awareness self-test
swift test --scratch-path /tmp/island-test-build --filter IslandTests   # just the app's own logic
Island.app/Contents/MacOS/Island --demo   # shows one Awareness test alert, no mic
```

Needs macOS 14.2 or later.

## Permissions macOS will ask for

| Permission | Why |
|---|---|
| Microphone, Speech Recognition | Awareness listening for your name (on-device only) |
| Screen & System Audio Recording | Per-app volume. Asked the first time you press − or + |
| Automation (Music, Spotify) | Reading the current track and play/pause/skip |
| Accessibility (optional) | Play/pause/skip for anything else (a browser tab), sent as media keys |

Island is ad-hoc signed, so macOS may ask again after each rebuild.

## Honest limits

- **Now playing:** macOS has no public now-playing API, and since macOS 15.4 the private one only
  answers Apple's own apps. Island shows track details for Music and Spotify. For other sources
  (YouTube in a browser, video apps) it shows "Playing in <app>" and the buttons send media keys.
- **Per-app volume** uses Core Audio process taps (macOS 14.2+). At 100% nothing is tapped. Below or
  above 100%, the app's sound is routed through Island, which adds a few milliseconds of delay.
  Safari's sound comes from a shared WebKit process, so its row may also cover other WebKit apps.
  Volumes reset when Island quits.
- **Awareness direction:** the built-in mic is one channel, so alerts can't say where the voice came from.

## Adding a tool

Make a class that conforms to `IslandTool` (Sources/Island/Hub/IslandHub.swift): a name, icon,
`start(hub:)`, `stop()` and a SwiftUI settings view. Optionally list `settings` (Hub/Ask/ToolSetting.swift) so they can
be changed by typing in the search field, and `aliases` for other names. Add it to the list in `main.swift`. A tool can
post a row to the middle column with `hub.setActivity(...)` and drop an alert with `hub.showAlert(...)`.
Awareness (Sources/Island/Tools/Awareness) is the example.

Settings for Awareness are still in ~/Library/Application Support/Awareness/config.json, so the old
app's settings carry over.

## Custom tools

Anyone can add a tool without touching Island's code: a folder in `~/Library/Application Support/Island/Tools/`
with a `tool.json` and a program (bash, Python, Swift, anything). The format is in [docs/TOOLS.md](docs/TOOLS.md),
and `ExampleTools/battery` is a complete example. In Island, Apps › Make a tool copies a ready-made prompt for your
AI and opens the folder.

## Installing Island on another Mac

`scripts/package.sh` makes `build/Island-<version>.dmg`. On the other Mac: open the DMG, drag Island to
Applications, and open it. Island needs macOS 14.2 or later and a Mac with a notch (it also works below the menu
bar on other screens).

Until Island is signed with a Developer ID and notarized, macOS says it "could not verify" Island the first time.
Open System Settings › Privacy & Security, scroll down, and press **Open Anyway** (within about an hour of trying to
open it). With an Apple Developer Program membership, `SIGN_IDENTITY="Developer ID Application: …"
NOTARY_PROFILE=island scripts/package.sh` signs and notarizes it so it opens with no warning.

Each tool asks for its own permission the first time it's switched on (microphone, camera, Accessibility,
speech recognition, screen and system audio recording).
