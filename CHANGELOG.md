# Changelog

All notable changes to **Island** (a Dynamic Island–style hub for the MacBook notch) and **Awareness** (the headphone call-out alert that now runs inside Island).

Dates are in Pacific Time (America/Los_Angeles). The format loosely follows [Keep a Changelog](https://keepachangelog.com/). For the story behind each change, including the bugs, debugging and decisions, see [docs/DEVLOG.md](docs/DEVLOG.md). Open issues are tracked in [docs/ISSUES.md](docs/ISSUES.md).

---

## 2026-12-15

### Added
- **To-do on Home** (in place of Active): a plain checklist. Click a task's circle (or the task) to tick it off: it gets a single line through it. Type in "Add a task" and press Return to add one; × on hover deletes. Kept between launches. Tools are still in search; the bell beside "To-do" opens the notifications.
- **Lyrics.** Click the green equalizer bars beside the notch (music playing) and the island opens on the song's lyrics: three lines on a turning drum, the line being sung in the middle and bigger, each word turning green as it's sung. It stays open until its × is clicked. On its left, the Home music card with the artwork as a spinning CD (it stops where it is when paused). Lyrics come from LRCLIB (free, no account): word-timed when LRCLIB has word timing, otherwise line-timed with the words spread over each line. `Media/Lyrics.swift`, 4 tests.
- **Timer picker.** The Timer page opens on a "Set timer" card: hours, minutes and seconds on three wheels (swipe over one, or click a number), Study / Break, Start and Reset. Any length up to 23:59:59. While it runs, the wheels count down and the bar fills; Pause, +1 min and Stop.
- **Notifications page.** Home shows the three newest under the tool card; clicking them opens every notification on its own page. Back goes straight to Home.
- **Update progress.** `scripts/island-working.sh progress 40` shows "40%" left of the line loader while an AI updates Island.

### Changed
- **Home layout.** The time and weather are two full-width cards; the weather (temperature, high/low, place, next four hours) is sized to stay inside its card. The island is never shorter than the clock column, so the weather can't slide under the time when nothing plays. "Nothing playing" is a card the size of the media column.
- **Even borders and Apple corners.** The same 14 pt inset from the island's border on the left, right and bottom, full-height dividers, and continuous (squircle) corners on the island and every card, concentric with the island's.
- **Search icon** (magnifying glass) instead of the four-tile grid; Back on any page goes to Home.

### Fixed
- **The island blinked out while swiping between desktops or full-screen apps.** It now sits in a Space of its own above all others (`Hub/AllSpaces.swift`, the window server's private Space calls), so it stays put during the slide.

## 2026-12-09

### Added
- **Search and browse under the notch, like Spotlight.** The grid button (and Back on a tool page) now drops two panels below the notch instead of opening Apps inside the island: a "Search or Ask" field with a mic (macOS Dictation), and a list of Tools ⌘1, Active ⌘2, Settings ⌘3 and Island ⌘4. Arrow keys and Return pick, Esc steps back, and a click anywhere else closes them. Open at login, Make a tool and Quit Island are under Island.
- **Ask in plain words.** Type "turn Awareness off", "open Timer", "turn off knock alerts", "alert sound ping" or "make the prompter text bigger" and press Return: Island makes the change without opening settings, then drops a confirmation with where that setting lives (Island › Awareness › Knocks & doorbells). If a command fits several settings ("turn off sound") it lists them and changes nothing. Tools list what can be changed this way in `settings` (Awareness, Behind Me, Timer, Prompter, AI Limits, Song GIFs, Audio Sync so far). It matches words for now; `IslandHub.askFallback` is where an LLM can take over what it can't place. 30 new tests (`CommandParserTests`).

### Changed
- **The island opens from further away.** It opens when the pointer comes within 72 pt of the notch, below as well as beside it (before: 70 pt to the sides but only 16 pt below). One constant, `IslandMetrics.hoverRadius`.
- **The in-island Apps page is gone**, replaced by the panels above.

### Fixed
- **Running the tests asked for the Keychain password again and again.** The test runner isn't signed like Island.app, so each test that made an `IslandHub` asked to read the GIPHY key. Under tests, keys now stay in memory and the Keychain isn't touched.

## 2026-12-08

### Added
- **syncType**: type once, and the text goes into several text fields at the same time. Hold right ⌘ + right ⇧ and double-tap left ⌘. Click the fields you want: each gets a number and a white outline, and the rest of the screen dims. Then type in the box under the notch. Esc or Return finishes, and so does the hotkey again. It works in Mac apps only (web pages aren't supported) and skips password fields. The rules have 9 tests (`swift test --filter SyncTypeCoreTests`).
- **syncType: ⌘U adds files.** Pick one or more files in the file browser, and each gets pasted into every picked field. Chat apps (ChatGPT, Claude, Messages) attach them. The clipboard is put back afterwards.
- **syncType: Shift+Return for a new line** in the typing box. Single-line fields just ignore it.

### Changed
- **syncType: Return sends.** Return in the typing box now sends the text in every picked field, one at a time (it brings each app forward and presses Return there), then closes. Esc closes without sending, and Shift+Return is still a new line.
- **Black and white tool icons.** Every tool in the Apps grid (and in the Active card's tool list) is now a white glyph on a black tile, with no per-tool colours. Tools that are off have a dimmed glyph. The IN DEV / PLANNED badges are white and grey.
- **AI Limits shows logos.** On the Limits page under the clock, each app is its logo (Claude's and ChatGPT's own menu-bar icons, read from the installed apps) beside its two bars. The heading line with the name, plan and "updated X ago" is gone; hover the logo to see it.
- **Island columns line up with the dividers.** The clock, Active and media columns are centred top to bottom on the two dividers, with the same gap on both sides of each divider, and the Apps grid is centred. There is more space between the date and the weather/limits panel under it, so the panel no longer looks like part of the clock.
- **Page dots on the divider.** The dots that show which panel is under the clock (weather, limits, reminders, calendar) now sit on the divider line, centred top to bottom, instead of inside the column where they covered text such as "AM".
- **Seconds on the clock.** The clock shows seconds, small, above AM/PM beside the hours and minutes.
- **Animated sky behind the clock**, like the iOS Weather app. It follows the time: a low warm sun after sunrise, a bright sun with slowly turning rays at midday, an orange sun in the evening, the moon and twinkling stars at night (with the odd shooting star), and only stars after midnight. It also follows the weather: clouds drift, rain and drizzle fall, snow sways down, storms flash, fog rolls. It uses today's real sunrise and sunset from Open-Meteo.
- **Fluid opening.** The island's content now grows out of the notch together with the island, starting small at the top edge and soft, and settling on the same spring as the shape, instead of appearing only once the island had fully opened. Closing has no bounce, and the content tucks back into the notch ahead of the shape.
- **Usage Checker removed from Apps; AI Limits now alerts on resets.** Usage Checker overlapped with AI Limits, so its launcher is gone (the app itself is untouched in Applications). What it added, knowing when a limit is back, is now in AI Limits: when a Claude or ChatGPT 5-hour or weekly limit you'd used at least 80% of resets, a pop-up drops from the notch ("Claude limit reset · Your 5-hour limit is back to full"). It can be turned off in AI Limits settings.
- **Audio Sync keeps streaming when the Mac's output changes.** Plugging in headphones, connecting AirPods or choosing another speaker used to make the stream go silent. The capture now rebuilds itself around the new device, and if that fails Audio Sync says so. The iPhone app (in ~/Documents/Claude/AudioSync) also no longer clicks from clock drift, and fades over Wi-Fi dropouts.
- **"Line" loader while an AI works on Island.** When Claude (or another assistant) is rebuilding or testing Island, the closed island shows a small white bar stepping round | / — \ (the "line" text loader) left of the notch and the assistant's logo on the right. Hovering then says "Island is currently being used by Claude" instead of opening it. Assistants switch this on and off with `scripts/island-working.sh on [name]` / `off`, and it turns itself off after 20 minutes without a refresh. Music keeps the artwork and playtime ring.
- **Restart and ready pop-ups.** When `build.sh` quits a running Island for a new build, Island first shows "Island is restarting · Updating now. Back in a moment". After the new build starts, and once no AI is working on it, it shows "Island is updated · Ready to use".
- **"Island is in use".** While an AI works on Island, or while syncType's typing box sits under the notch, hovering the notch no longer opens the island over it. A short pop-up says "Island is currently being used by syncType" instead (once per hover, 2.5 s, not added to the notifications).

### Fixed
- **syncType works in ChatGPT.** ChatGPT's text box sits under other boxes, so a click landed on those. syncType now also looks inside what was clicked for a text area under the pointer.
- **AI Updates looks at the right ChatGPT app.** ChatGPT's current Mac app is `com.openai.codex`, not `com.openai.chat`, so its window was never checked (alerts still came from the Dock badge).

## 2026-12-07

### Added
- **AI Limits can set up Claude for you.** A Set up button in AI Limits settings adds Island's status line to Claude Code's settings (keeping any status line you already have, with a backup), so Claude's 5-hour and weekly usage appears on the Limits page.
- **Unit tests for AI Limits** (`swift test --filter IslandLimitsTests`, 24 tests).

### Added
- **Unit tests for AI Updates.** The detection rules moved into a small `AIUpdatesCore` module with 24 tests (`swift test --filter AIUpdatesCoreTests`).

### Changed
- **Notifications open up.** Clicking the notifications under the Active card shows all of them over the whole column, two lines each. The ⌃ button or Esc closes the list.
- **Clicking the song opens its app.** Clicking the artwork, song name or artist on the front media card brings that app (Spotify, Music or the browser) to the front and folds the island away.

### Fixed
- **AI Limits never showed Claude.** It needed Claude Code's status line, which was never set up, and the page only said "Not set up". It now says what's missing and offers the one-click setup above.
- **ChatGPT limits could disappear** when a long Codex log was cut mid-character.
- **Alerts kept getting hidden.** An alert that arrives while the island is open now drops out once it closes. A pointer resting near the top of the screen no longer opens the island over a fresh alert.
- **Claude alerts work in the background.** Island reads Claude's own log (`~/Library/Logs/Claude/main.log`), where Claude records each Claude Code turn ending even while its window is hidden. It skips the entry if the window already showed the answer finishing.
- **AI Updates works with the app in the background.** ChatGPT and Claude only update their windows while you can see them, so alerts used to wait until you opened the app. Island now also watches the red badge on their Dock icons and their notification banners, which keep updating in the background. Doubles within 10 s are dropped.
- **ChatGPT alerts work again.** The broader Claude Stop-button matching from earlier today also applied to ChatGPT, where a bare "Stop" button could keep a chat "running" forever. Each app now has its own list.
- **AI Updates sees Claude on another desktop.** A Claude window in full screen or on another Space is now watched too.
- **AI Updates now catches Claude.** Island asks the Claude desktop app to expose its chat page to accessibility, spots the Stop button while Claude is answering, and shows "Claude · Done" with the chat's name when it goes away. ChatGPT alerts are unchanged.

## [Unreleased]: 2026-12-03

### In progress
- **Song "vibe" GIFs.** The AI tagger also describes the scene a song puts you in (for example *Faux Armour → night club, laser lights, strobe*), and Island searches for anime characters dancing in that kind of scene.
- **Planned GIF mix.** Each 15 s refresh follows a fixed pattern: 50% vibe, 25% meme (or the song's anime/movie source when there's no meme), 10% anime dance, 15% other. Empty groups hand their turns to vibe. New file: `Media/GifMix.swift`.

## 2026-12-02

### Added
- **More tools in the Apps grid.** AI Limits became its own tool. Audio Sync streams the Mac's sound to the iPhone app. Usage Checker and Nova are launchers that start and quit those apps.
- **"In dev" tiles** for Sprite Vault, Racing Trainer and USD/INR Watch.
- The Apps grid now scrolls.

## 2026-12-01

### Added
- **Source-aware GIFs.** The AI names the anime, movie or game a song comes from (Haruka Mirai → Black Clover, End of Line → Tron: Legacy), and Island shows GIFs from that work.
- **AI Limits page** in the glance panel. It shows ChatGPT usage from the Codex CLI's local logs and Claude usage from a Claude Code status-line script (`scripts/claude-statusline.sh`).
- **GIF rotation** every 15 s (you can pick 10, 15, 30 or 60 s). Tiles cross-fade to preloaded GIFs.
- **Scrolling (marquee) titles** for long song and artist names.
- **Spotify like heart.** It saves to Liked Songs through the Spotify Web API (PKCE sign-in, loopback redirect). Apple Music uses Favourite. The heart sits next to the song title.
- **AI song tagger** (`Media/SongTagger.swift`). It makes one call per song to Gemini Flash or Claude Haiku (you pick in settings) and gets back the meme, mood and GIF searches. Results are cached on disk, and a meme the AI made up shows nothing rather than junk. `CompareTaggers.swift` is a side-by-side test over 10 songs.
- **KLIPY** as a fallback GIF source when GIPHY hits its hourly limit. Searches are cached on disk for 7 days.
- **Notifications feed** under the Active tool card.
- **Tool card with an expandable list.** The other tools drop down from the card, and an up arrow next to ACTIVE collapses the list.
- **Glance panel under the clock.** Swipe between Weather (Open-Meteo, no key), Reminders and Calendar. It remembers the last page. Clicking the weather opens the Weather app.
- **"Open on GIPHY" button** on an enlarged GIF.
- **Fisheye drum shader** (`Shaders/Drum.metal`, Metal + SwiftUI `distortionEffect`).
- **Card deck for audio sources.** Swipe sideways to change sources. The GIF row always stays visible.
- **Behind Me** (the camera "someone behind you" alert) ported as a native Island tool, off by default.
- **Air Mouse** (Python hand-tracking mouse) added as a tool. Island starts and stops the process.
- **An on/off switch for every tool**, remembered across launches.
- **GIF favourites.** Click a GIF to enlarge it, heart it, and it shows first the next time that song plays.
- **Swipe to seek** on the artwork's progress ring, and **swipe for volume** on the knobs, replacing drag.
- **Song GIFs** (GIPHY): prefetched when the song changes, still frames shown first, disk cache, title written in Latin letters for non-Latin titles, LRCLIB lyric-hook search, anime-first ranking.
- **Mini player** beside the notch while music plays (artwork with progress ring on one side, equalizer bars on the other).
- **Knock and doorbell alerts** using Apple's SoundAnalysis classifier.
- **Casual call-outs** ("hey", "yo", "bro", "what's up", "hi") with a pause-based gate against false alarms.
- **Per-tab media rows** for every YouTube/media tab in Chrome and Safari, each with its own play/pause and volume.
- **Volume knob** (0–150%, snaps at 100%), replacing the − / + buttons.
- **Progress ring** around the album artwork.

### Changed
- Listening is much faster and more reliable. Single words are now caught 10/10 times about 0.4 s after they're spoken (before: 2/10). Each word has its own 2 s cooldown.
- GIFs show up within about a second. Mood dances appear right away, and the AI's meme results swap in when they arrive.
- GIFs are ranked by how well they match the song. The random "anime dance" fallbacks are gone.
- At most 3 GIFs per song, and the GIF row fills its full width.
- Mood GIFs are limited to anime-style dances, with a different mix for each song.
- Larger hover zone around the notch (70 pt to each side).
- Bigger type for the time and current temperature. Details are smaller and dimmer.
- The Active column went from a list, to a drum scroll, to a card stack with an expandable list.
- Only media apps (Spotify, Music, browsers, players) appear in the audio section.

### Fixed
- The clock wrapped onto two lines ("11:37 P / M").
- Controls stayed visible for about a second after the island collapsed.
- The Listening card cut its text off with "…".
- `engine_knocking` (a car sound) could trigger knock alerts.
- GIF row stuck on "Finding GIFs…" when a song had no results.
- The stacked cards behind the front card showed through it.
- Chrome kept asking for permission on every button press.
- The GIF row flipped between two songs when one player was paused and another was playing.
- ⌘V / ⌘C didn't work in Island's text fields (there was no Edit menu).
- "LIGHTS OUT!" matched unrelated TV clips (short titles now also need the artist or a dance word).
- Half of all songs got no GIFs, and some took about a minute (the search was waiting on Gemini).

### Removed
- Tenor as a GIF source (Google shut down the Tenor API for third-party apps on 2026-06-30).
- The liquid-metal reskin, which was tried and then reverted at the owner's request.

## 2026-11-30

### Added
- **Island** (first version). It expands when you hover the notch, with the date and time on the left, active tasks in the middle, now playing and per-app volume on the right, and an Apps grid. Awareness moved inside it and lost its menu bar icon.
- **Awareness notch alert.** A pill drops out of the camera notch like the iPhone's Dynamic Island ("Hey, someone's calling you · look around").
- All Awareness settings in the menu bar menu.
- **Awareness** (first version), a macOS menu bar app. It listens on-device with `SFSpeechRecognizer` for "Sean" or "excuse me" and plays a chime. It includes SRP-PHAT direction finding for multi-mic arrays and a 23-check DSP self-test (`./build.sh test`).

### Changed
- The direction overlay was replaced by the notch alert, because the built-in mic gives only one channel.

### Fixed
- Automatic mic selection could pick the headphone-jack mic instead of the built-in mic.

## 9 Dec 2026
- **Timer** (new in Apps): one-tap timers (1 to 60 min), Pomodoro (focus, short breaks, a long break every few rounds, optionally starting the next by itself), and break reminders every 20 to 90 minutes of use. A running timer shows beside the notch (a ring, and time left) and in Active; it survives Island restarting.
- **Faster while closed:** the music bars animate in Core Animation instead of redrawing the island every frame; AI Updates reads chat windows every 4 to 6 s instead of 2; app names are cached; the hover check is skipped when the pointer is far from the notch. About 11% CPU down to 8% with music playing.
- **Safer:** API keys moved into the Keychain; Audio Sync only streams to phones you allow.
- **Sturdier:** a second copy of Island quits; an empty audio buffer can't crash Audio Sync.
- The old standalone Behind Me app no longer opens at login (its menu bar icon is gone); Behind Me inside Island is unchanged.
- **Prompter** (new in Apps): paste a script and press Start. It hangs just under the notch, by the camera, listens on the Mac (nothing is sent anywhere) and scrolls to keep up as you read: said words dim, the next word is highlighted, chatter that isn't in the script is ignored, and re-reading a line takes it back. Click a line to jump to it. Awareness pauses its listening while the Prompter runs (macOS gives each app one on-device recognizer) and starts again after.
- **Make your own tools** (Apps › Make a tool): a tool is a folder in ~/Library/Application Support/Island/Tools with a `tool.json` and a small program. Island runs it while it's on and turns the JSON lines it prints into a status, pop-ups and Active rows; settings and buttons in tool.json appear on its page. "Copy the prompt" gives you a prompt for Claude Code, Codex or any AI that writes files; the format is in docs/TOOLS.md (also copied next to the tools as AGENTS.md). "Add an example" installs a battery warning tool. A new or changed tool is off until you press Allow; a tool that floods Island or keeps crashing is stopped; tools end with Island.
- **Installable:** `scripts/package.sh` makes a DMG (and signs, notarizes and staples it when given a Developer ID). Island no longer assumes it's on its maker's Mac: tools that live in the owner's project folders (Air Mouse, Nova, the planned ones) only show when those folders exist, and the Claude status line script is installed from the app when there's no source folder.
