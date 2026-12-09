# Island development log

This is a dated log of how Island and Awareness were built: what changed, what broke, how it was debugged, and why each decision went the way it did. All times are Pacific Time (America/Los_Angeles).

**Stack:** Swift 6.4 / SwiftUI + AppKit, Swift Package Manager, macOS 27 on an Apple Silicon MacBook Air. Supporting pieces: Core Audio process taps, SFSpeechRecognizer, SoundAnalysis, Metal shaders, AppleScript/JXA, plus the GIPHY, KLIPY, LRCLIB, Open-Meteo, Gemini, Claude and Spotify Web APIs.

**Workflow:** code was written in a cloud session, sent to the Mac as checksummed (sha256) tarballs or exact edits, then built and smoke-tested on the Mac through a Remote Control session. On 2026-12-01 the Mac copy (`~/Documents/Island`) became the source of truth.

Legend: 🟢 change · 🐞 issue · 🔍 debugging · 💡 decision

---

## 2026-11-30 (Mon): Awareness, then Island

### Awareness v0: "tell me when someone calls me while I'm wearing headphones"
- **22:39 Goal.** Listen through the Mac's mics. Alert when someone says my name or "excuse me", and show on screen which direction they're calling from.
- 🔍 **22:43 Direction feasibility.** A Python prototype of SRP-PHAT direction finding on a simulated 4-mic array came within 3°. Whether it works for real depends on how many mic channels macOS exposes.
- 🟢 **22:49 Swift package written.** It has three parts:
  - `AwarenessCore`: FFT, ring buffer, `DirectionEstimator` (SRP-PHAT), `DirectionDescriber`, `TriggerMatcher`.
  - The menu bar app: on-device `SFSpeechRecognizer`, chime, overlay.
  - `awareness-selftest`.
- 🟢 **22:59 First build on the Mac.** Clean compile, and **23/23 self-test checks passed**.
- 🐞 **Built-in mic = 1 channel.** `system_profiler SPAudioDataType` showed that both the built-in mic and the headphone-jack mic expose a single input channel to apps. A single channel carries no direction information.
- 🐞 **Wrong mic auto-picked.** The headphone-jack "External Microphone" also reports transport *Built-in*, so auto-pick could listen through the headset mic. The fix was to deprioritize it.
- 💡 **Hardware options.** A stereo USB mic gives left/right only. A ReSpeaker USB 4-mic v2.0 (about $70) gives full 360°, and a preset for it was added.

### Awareness v1: notch alert
- 💡 **23:10 No extra hardware.** The owner decided not to buy an external mic, so the built-in mic is the final setup and the app gives no direction.
- 🟢 **The direction overlay became a notch alert.** A black pill animates down out of the camera notch, Dynamic-Island style ("Hey, someone's calling you · look around"), then tucks back in. `--demo` mode shows the alert without using the mic.
- 🟢 **All settings went into the menu bar menu:** trigger words, mic, sound, durations, cooldown, language, open at login.
- 🔍 **23:16 Visual check.** Screenshots were taken at 1.0 s, 1.4 s, 3 s and 6.8 s of the demo. The pill sits flush with the notch, and the text isn't clipped.

### Island v0: one hub at the notch
- 💡 **23:21 Pivot.** Instead of a separate menu bar icon for every tool, all tools live in a single Dynamic Island at the notch.
- 🟢 **23:32 Island built and running.**
  - Hovering the notch expands it.
  - Left: clock and date. Center: active tasks (Awareness). Right: now playing plus per-app volume.
  - A grid icon opens the tool browser with each tool's settings.
  - Awareness moved inside Island and lost its menu bar icon.
  - Two small compile fixes were needed for the macOS 27 SDK.
- 🐞 **Platform limits found:**
  - macOS 27 doesn't let third-party apps read the system-wide "Now Playing", so song info only comes from Spotify and Music, which are queried directly.
  - Per-app volume uses Core Audio process taps, so no driver is needed, but it needs the "System Audio Recording" permission.
- 🐞 **23:38 The clock wrapped** ("11:37 P / M"). The fix shows big hours and minutes with a small AM/PM beside them, `lineLimit(1)`, and a minimum scale factor.

---

## 2026-12-01 (Tue): the long build day

### Audio section redesign (00:04–00:26)
- 🟢 **Media apps only.** The audio section lists only Spotify, Music, browsers and video players, not every app making sound.
- 🟢 **Volume knob** (0–150%, snaps at 100%, double-click resets it), replacing − / +.
- 🟢 **Card layout.** The top 2 sources get big cards. The rest get slim rows.
- 🟢 **Browser tabs show their titles,** for example the YouTube video name.
- 💡 **Listing every YouTube tab.** macOS reports one media session per app, so Chrome looks like a single source. There were two ways around that:
  - **AppleScript into Chrome:** quick to build, but it polls.
  - **A Chrome extension:** pushes updates, but needs a one-time install.
  - We chose AppleScript first. Each tab now gets its own row with play/pause and volume. This needs Chrome's *View → Developer → Allow JavaScript from Apple Events*.
- 🐞 **Controls lingered for about 1 s after the island collapsed.** Fixed by hiding the content as soon as the collapse starts.

### Awareness: knocks and casual call-outs (01:24–01:40)
- 🟢 **Knock and doorbell detection** with Apple's built-in SoundAnalysis classifier (`SNClassifySoundRequest` `.version1`), run on the same mono buffers as speech. It works offline.
- 🟢 **Casual call-outs:** "hey", "yo", "bro", "what's up", "hi".
- 💡 **Avoiding false alarms on short words.** `CallOutGate` only fires on a greeting said after a pause and as a short standalone phrase, so "I said hey to him…" doesn't trigger it.
- 🐞 **Car sounds counted as knocks.** The classifier label `engine_knocking` matched the "knock" filter, so labels containing "engine" are now excluded.
- 🔍 **30/30 self-test checks passed.**
- ❓ **Mic range (estimated, not measured):** about 3–5 m for a normal voice in a quiet room, and about 6–8 m for someone calling out. Speech recognition gives out before the mic does.

### Layout fixes (01:57–02:14)
- 🐞 **The Listening card cut its text off with "…".** The first fix wrapped the text. The owner wanted the card wider, not taller, so the music card was made about 45 pt narrower and the gap next to the knob was removed. The card now reads just "Listening" plus the last thing it heard.
- 🟢 **Progress ring around the album artwork,** replacing the flat progress bar.

### Hover zone, mini player, song GIFs (02:18–11:10)
- 🐞 **Hovering just under the notch opened the macOS menu bar.** The hover zone was enlarged, first to 30 pt beyond each side of the notch, then to 70 pt.
- 🟢 **Mini player:** while music plays, the closed island shows the artwork with its progress ring on the left and equalizer bars on the right.
- 🟢 **Song GIF row** (GIPHY) under the music list.
- 🐞 **03:30 Install failed.** The Mac session stopped with `extra_usage_unavailable`, and the install was retried at 10:58.
- 💡 **GIPHY key type.** The plain search API is enough, so the SDK isn't needed.
- 🔐 **API keys.** API keys were pasted into chat a few times. Keys belong in Island's settings, stored in the app's preferences. They are never committed and never logged. *(The affected keys should be rotated.)*
- 🐞 **11:06 GIFs were slow to load.** The fix had four parts:
  - Prefetch when the song changes, even while the island is closed.
  - Run both searches in parallel.
  - Show a still frame first.
  - Keep a disk cache.

  The Mac-side session's version of `SongGifs.swift` was faster than the cloud version, so it was kept.

### GIF relevance, round 1 (11:12–11:45)
- 💡 **Tenor ruled out.** Google shut down the Tenor API for third-party apps on **2026-06-30**. A Tenor source was added and then reverted.
- 🔍 **Why GIFs wouldn't load:** the possibilities were no results, no title, the hourly rate limit, a bad key, or media blocked. The actual cause: GIPHY returned nothing for **"Ева" by Vintage**, because the title is in Cyrillic.
- 🟢 **Fallback chain:** title → artist dance → artist → "dance". The row now says "No GIFs for this song" instead of looking stuck.
- 🟢 **Latin spelling:** `applyingTransform(.toLatin)` plus stripping diacritics turns "Ева" into "Eva".
- 💡 **Searching by the lyric hook.** The owner noticed that meme dances are tagged by the song's hook ("lonely lonely dance"), not by its title. Island now fetches the lyrics from **LRCLIB** (free, no key), picks the most repeated short line as the hook, and searches "<hook> dance" first.
- 🟢 **Anime first.** "Anime dance" variants are searched first, and results are re-ranked by animation keywords (anime, chibi, vtuber, mmd…).
- 💡 **GIPHY only, for now.** KLIPY needs the same search terms, so we stayed with GIPHY for now.

### Swipe gestures (12:55–13:00)
- 🟢 **Swipe to seek.** A two-finger swipe up or down on the artwork ring seeks, with a time label while you swipe.
- 🟢 **Swipe for volume.** The knobs use the same swipe control instead of dragging.
- 💡 **Swipe over drag:** the owner prefers swipe gestures to drag for controls.

### Behind Me and Air Mouse join Island (13:02–13:17)
- 🔍 **Finding the projects.** Neither had been built in this project, so the Mac was searched. Both turned up in `~/Documents/Projects`: **BehindMe** (Swift, a camera "someone behind you" alert) and **AirMouse** (Python with MediaPipe, a hand-tracking mouse).
- 💡 **How each was brought in.** Behind Me was rebuilt natively as an `IslandTool`. Its yellow, orange and red alerts drop out of the notch, and the red alert keeps the screen glow. Air Mouse stays Python, and Island starts and stops its process. Both start **off**, so the camera never starts unexpectedly.
- 🟢 **Per-tool switches.** The `IslandTool` protocol gained `isOn` / `setOn`, and the state is saved.
- 🟢 **GIF preview and favourites.** Click a GIF to enlarge it. Heart it to save it for that song, and favourites show first the next time.
- 🟢 **Code signing.** Island is now signed with a developer certificate, so macOS privacy permissions stick across rebuilds.

### Active column: the drum scroll saga (13:22–14:43)
- 🟢 **Drum scroll.** Rather than letting the island grow taller, the Active column became a scroll view.
- 🐞 **Looked like movie credits.** The first try used `rotation3DEffect` with perspective, which tilted each row into a trapezoid.
- 🐞 **Still flat.** The second try offset and squashed each row with a cylinder formula, but every row stayed a rectangle.
- 💡 **A real distortion shader.** Doing it properly needed a Metal shader, which needed Apple's Metal Toolchain (a download of a few hundred MB). The owner was asked first and installed it.
- 🟢 **14:43 Fisheye drum live.** `Shaders/Drum.metal` with SwiftUI `.distortionEffect`. The top row is flat and the rows below curve away.
- 🟢 **Audio deck.** The audio sources became one stacked card deck, and the GIF row is always visible.
- 🐞 **Cards bled through.** The cards behind showed their text through the front card. The front card was made solid.
- 🐞 **Gesture conflict.** Swiping up and down to change cards fought with swiping to seek and to change volume. Changing cards became a **sideways** swipe.
- 🟢 **Small fixes.** The drum list now starts at the top, and the single-row highlight was removed.

### Glance panel and trends (14:31–14:35)
- 🟢 **Glance panel.** A panel under the clock swipes between Weather (Open-Meteo), Reminders and Calendar, and remembers the last page.
- 💡 **No TikTok or Instagram trends.** Neither has a public API for trends, and scraping breaks their terms. Instead, GIFs that GIPHY marks as trending are put first.

### Chrome permission loop (14:44–14:52)
- 🐞 **Chrome asked for permission on every press.** Pressing pause on a Chrome source showed the "Island wants to control Google Chrome" prompt every time, even after allowing it.
- 🔍 **Root cause, in two parts:**
  1. The TCC grants belonged to an older, differently signed build, so macOS listed Island as allowed but didn't honour the grant.
  2. Chrome's *Allow JavaScript from Apple Events* was off, so every press fell back to media keys, which asked for Accessibility again.
- 🟢 **Fix.** The prompt now shows at most once per launch. The owner was given a `tccutil reset … local.island.hub` command to run, because the Mac's safety check blocked running it remotely.

### The liquid-metal detour (14:52–15:02)
- 🟢 **Full reskin, then elements only.** First came a full liquid-chrome reskin. The owner wanted the texture on elements only (the ring, the clock, the edges), so it was redone that way.
- 💡 **Reverted.** In the end it was reverted completely, and the chrome files were kept in a backup.

### GIF quality, round 2 (15:03–16:02)
- 🟢 **At most 3 GIFs per song,** plus an "Open on GIPHY" button.
- 🐞 **GIFs didn't match the music.** The fix:
  - A GIF has to name the song, its lyric hook, or the artist together with a dance or edit word, or come from the artist's own channel.
  - The random fallbacks were removed.
- 🐞 **A false match.** "LIGHTS OUT!" matched *Lights Out with David Spade*. Short titles now also need the artist or a dance or edit word.
- 🐞 **Rate limit.** Testing used up GIPHY's free key limit of about 100 searches an hour.

### Active column, final shape (15:16–16:47)
- 🟢 **Tool card and notifications.** The tools became one card, with a notifications feed under it.
- 💡 **Sideways swipe to change tools, then a dropdown.** The owner plans many more tools, so swiping through them won't scale. A dropdown replaced the swipe.
- 🟢 **Full-size expand.** Clicking the card expands the full list, dropping down from the card, with a collapse arrow next to ACTIVE.
- 🐞 **The front card stayed pinned while the list scrolled.** It now scrolls with the rest of the list.
- 🟢 **Type hierarchy.** The time and current temperature are the biggest text, and the details are dimmer. The weather shows the city, and clicking it opens Weather.app.

### LLM song tagger (16:44–18:41)
- 💡 **Why an LLM.** GIPHY only finds a meme if you already know its name. An LLM can map *song → meme / mood / searches*.
- 💡 **Gemini Flash or Claude Haiku.** The owner asked for a side-by-side comparison, so both were built behind a switch, along with a 10-song comparison harness (`CompareTaggers.swift`).
- 🟢 **KLIPY fallback.** KLIPY takes over when GIPHY is rate-limited, and searches are cached for 7 days.
- 🔐 **Key-handling incident.** One key that was pasted in chat was saved into the app without asking first. That was acknowledged, and the rule since then is that keys are only ever entered by the owner in Island's settings.
- 🔍 **Gemini's free tier has no search grounding,** so it only knows trends up to its training cutoff. It correctly identified Ева → the Dante dance and Caramelldansen, and correctly said Espresso has no meme.
- 🐞 **About 50% of songs got no GIFs, and some took about a minute.** The cause wasn't the genre. Island waited on Gemini before searching, and the free tier kept returning "busy" or "quota" errors, each retried up to 3 times with long timeouts. The fix:
  - Mood dances appear instantly.
  - The AI result swaps in when it arrives, usually in 5–10 s.
  - Busy models are skipped quickly, rotating through 5 Flash models.

  Afterwards, 10 out of 10 test songs got GIFs within about a second.

### Listening speed (17:12–17:33)
- 🐞 **Listening was slow.** Rapid "Sean, hi, yo…" testing missed most words, and the ones it caught came late.
- 🔍 **Causes:**
  - One shared 3 s cooldown for every word.
  - A global dedupe of alerts.
  - Partial-result lag in `SFSpeechRecognizer`.
  - About 30 s of deafness after each recognizer restart.
  - Short words misheard ("yo" → "you", "hi" → "high").
- 🐞 **Then only "Sean" worked.** `CallOutGate` was too strict for greetings said back to back.
- 🟢 **Fix:**
  - A 2 s cooldown for each word.
  - Overlapping recognizer restarts.
  - Accepting common mishearings.

  Measured on recorded clips, single words went from 2/10 caught to **10/10, about 0.4 s** after they're spoken. Quick repeats went from 4/8 at about 2.5 s late to 7/8 at about 0.5 s late.
- 💡 **Waiting on approval.** Switching to the faster macOS SpeechAnalyzer engine needs a one-time Apple model download, which is waiting on the owner's OK.

### Variety, likes, polish (18:41–19:44)
- 🐞 **Off-style mood GIFs.** Club Penguin, Marvel and similar GIFs showed up as "dances". Mood GIFs are now limited to anime-style dances.
- 🐞 **Every song showed the same first 3.** Each song now gets its own mix of searches.
- 🐞 **The GIF row flipped between two songs.** It was following a paused Apple Music card. The source that's actually playing now wins.
- 🟢 **Spotify like heart.** It uses the Web API with PKCE and a loopback redirect `http://127.0.0.1:43821/callback`. Apple Music gets a Favourite toggle.
- 🐞 **⌘V didn't paste in Island's text fields,** because an accessory app has no Edit menu. A hidden Edit menu now carries ⌘C, ⌘V, ⌘X, ⌘A and ⌘Z.
- 🟢 **Heart and titles.** The heart moved next to the song title, and long titles now scroll as a marquee.
- 🟢 **Full-width GIF row.** The row always fills its width, and fill-in GIFs replace a lone GIF.
- 🟢 **15 s GIF rotation.** It reuses GIFs already found, so it makes no extra API calls.
- 🟢 **GIFs from a song's source work:**
  - Haruka Mirai → Black Clover
  - End of Line → Tron: Legacy
  - Unravel → Tokyo Ghoul
  - Gurenge → Demon Slayer
- 🐞 **Off-topic Tron GIFs.** Some got in because they came from the same uploader. A GIF now has to name the work itself.

### AI usage limits (20:15–20:20)
- 💡 **No official usage API.** Neither ChatGPT nor Claude gives apps a way to read plan usage. Instead:
  - ChatGPT: read from the Codex CLI's local logs.
  - Claude: read from a Claude Code status-line script (`scripts/claude-statusline.sh`), a documented hook.
- 🟢 **Limits page** in the glance panel. Bars turn orange at 70% and red at 90%.
- 🐞 **The glance swipe was laggy.** Each swipe rebuilt the page and queried Calendar mid-animation. Now the panel follows the fingers 1:1, with rubber-band edges.

---

## 2026-12-02 (Wed): more tools

- 🟢 **17:05–17:10 New tools.** AI Limits became its own tool. Audio Sync streams the Mac's sound to the iPhone app (system-audio tap plus a local stream server). Usage Checker and Nova are launchers.
- 🟢 **"In dev" tiles** for Sprite Vault, Racing Trainer and USD/INR Watch. The Apps grid scrolls.

---

## 2026-12-03 (Thu): planning before coding

- 💡 **19:31 Planning first.** The owner asked to plan bigger ideas together before any code is written, so the build that had started was paused.
- 💡 **Scene / vibe tagging (proposed by the owner).** Ask the AI what a song makes you picture (Faux Armour → club, laser lights, strobe). The same single call returns the scene, the visuals, the vibe and the searches.
- 💡 **Planned GIF mix:** 50% vibe, 25% meme (or the song's anime/movie source), 10% anime dance, 15% other. Each 15 s swap follows a fixed pattern rather than random picks. Empty groups hand their turns to vibe. The vibe GIF always sits in the middle tile.
- 🟢 **19:42 Build approved.** "Build everything we spoke so far." `GifMix.swift` and the `SongTagger.swift` scene fields are in progress. The test set is Faux Armour, Inner Light, Pursuit, Espresso and *Murder In My Mind* (Kordhell).

---

## 2026-12-07 (Mon): AI Updates for Claude

- 🐞 **10:17 Claude chats never showed "Done".** The AI Updates tool (written with ChatGPT's help) worked for ChatGPT but stayed silent for Claude. Three causes in `ChatCompletionMonitor.swift`:
  - Claude is an Electron app. Chromium only builds the accessibility tree of the page once an assistive app asks, so Island could never see the Stop button.
  - Claude's window title is always "Claude", and the code skipped any window titled with the app's own name.
  - The "done" check also needed a visible Send button, which Claude hides while the box is empty.
- 🟢 **10:24 Fix.** Island sets Electron's `AXManualAccessibility` flag on Claude, reads the chat name from the page title (dropping " - Claude"), and counts a chat as done once the Stop control has been gone for two scans (about 4 s). The scan limit for Claude went from 700 to 8,000 elements. ChatGPT's path is unchanged.
- 💡 **Checked live:** after the change Island saw Claude's full page (about 965 elements, including the composer's Send button). A Claude answer finishing hasn't been watched live yet (issue 13).
- 🐞 **10:57 "Done" showed in Active but didn't pop up.** The owner's test put the Claude alert in the notifications list without a pop-up. Two likely causes in `IslandHub` and `IslandWindow`:
  - An alert is 400 pt wide, and the pointer anywhere over it (for example on the Claude window's toolbar near the top of the screen) opened the island within 0.08 s. Opening clears the alert.
  - An alert that arrived while the island was open faded on its 5 s timer, so it was gone by the time the island closed.
- 🟢 **10:59 Alert fix.** While an alert is showing, only the notch area opens the island. An alert that arrives while the island is open waits and drops out when it closes.
- 🟢 **10:59 Notifications open up (owner's ask).** Clicking the notification lines under the Active card fills the column with all of them, two lines each, under a "Notifications" header. The ⌃ button or Esc goes back.
- 🟢 **10:59 Clicking the song opens its app (owner's ask).** Clicking the artwork, title or artist on the front media card opens Spotify (or Music or the browser) and folds the island. The play buttons, like button and knob work as before.
- 💡 These built cleanly but haven't been seen on screen yet (issue 13).
- 🐞 **11:03 Nothing at all on the retest.** No pop-up, and nothing in Active either. Island's log showed it was trusted and Claude was running, but Claude reported **0 windows**. macOS leaves windows on another Space (or in full screen) out of `AXWindows`, while Claude's main and focused windows still came back.
- 🟢 **11:07 Fix.** The monitor now adds the app's main and focused windows to the list. Right after the change, Island saw Claude's Stop button on the off-Space window and logged "Claude running".

### AI Limits: Claude's numbers (11:28–11:35)
- 🐞 **11:28 The Limits page never showed Claude.** The owner reported that AI Limits shows nothing for Claude.
- 🔍 **Cause.** Claude only hands plan usage (`rate_limits`) to Claude Code's status-line command, and Island's `scripts/claude-statusline.sh` had never been added to `~/.claude/settings.json` (Island deliberately didn't change that file). So `~/Library/Application Support/Island/claude-usage.json` was never written and the page said "Not set up". There is no other local copy of Claude's usage: nothing under `~/.claude` or the Claude app's support folder holds it. Claude Code 2.1.284's own docs confirm the `rate_limits.five_hour` / `seven_day` fields (`used_percentage`, `resets_at` in epoch seconds), which match what the script saves.
- 🐞 **Found on the way: ChatGPT limits could vanish.** The Codex reader takes the last 1 MB of a log, and that cut can land inside a multi-byte character. `String(data:encoding:)` then returned nil and the ChatGPT row went blank. It now decodes leniently.
- 🟢 **11:30 Fix.**
  - AI Limits settings has a **Set up** button that adds Island's status line to `~/.claude/settings.json`. It keeps every other setting, keeps an existing status line running after Island's (`ISLAND_STATUSLINE_NEXT`), saves `settings.json.island-backup` first, and leaves an invalid file alone.
  - The Limits page and settings now say which case applies: not set up, set up and waiting for Claude Code's next reply, or settings.json unreadable.
  - The script prints a short "Claude 5h 12% · week 30%" status line when no other status line is chained.
  - The reading moved into a new `IslandLimits` module (pure Foundation) so it can be unit tested.
- 🟢 **11:32 Unit tests.** `Tests/IslandLimitsTests`: 24 tests covering Claude's file, Claude Code's raw status-line input, Codex logs (including the mid-character cut), reset and clamping, the settings.json setup (keeps settings, chains, idempotent, backup, refuses broken JSON) and the real script run with a temporary HOME. **24/24 passed.** Run them with `swift test --scratch-path /tmp/island-test-build --filter IslandLimitsTests` (a build folder outside ~/Documents, where Finder metadata makes codesign refuse the test bundle).
- 💡 **Not switched on yet.** Changing `~/.claude/settings.json` from the session was blocked, so the owner presses **Set up** once (issue 14).
- 💡 **11:26 Claude test log.** The owner's test logged "Claude done", then "alert Claude · Done: shown" twice (11:26:09 and 11:26:39), with the island closed both times. So detection and the pop-up both fired.
- 🐞 **11:26 ChatGPT stopped alerting.** The bare "stop" and "interrupt" labels added for Claude were also applied to ChatGPT. A "Stop" button elsewhere in ChatGPT can keep a chat "running" forever. Not seen live, since ChatGPT access wasn't granted in time.
- 🟢 **11:34 Fix, plus tests (owner's ask).** The rules moved into a new `AIUpdatesCore` module: per-app Stop labels (ChatGPT keeps its original list), the Claude title cleanup, the running→done tracker and the Codex `task_complete` parsing. `ChatCompletionMonitor` now only does the accessibility calls. There are 14 XCTest cases in `Tests/AIUpdatesCoreTests`, and all pass.
  - Tip: `swift test` inside ~/Documents fails at code signing (Finder metadata on the `.xctest`). Use `--scratch-path` outside Documents.
- 🐞 **13:52 "Won't notify until I open the app."** The log from 12:24 to 13:57 shows Claude chats stuck as "running" for 20 to 45 minutes (12:41→13:27, 13:27→13:47), finishing only when the owner came back. Chromium (Claude is Electron) stops updating a hidden window's accessibility tree. ChatGPT's window was never visible to Island at all. But the Dock badge did move in the background: ChatGPT went 11 → 12 at 12:29 and back to 11 at 12:34, when it was opened. Claude has no badge.
- 🟢 **14:00 Background signals.** `AIUpdatesCore` gained `BadgeWatcher` (a rising Dock badge means a reply arrived), `BannerMatch` (a ChatGPT or Claude banner in Notification Center) and `AlertDeduper` (10 s). A window "done" that arrives late, after a badge or banner already announced that app, is dropped. There are 22 tests, all passing.
  - Claude has no Dock badge, so for Claude this depends on its notifications being on (System Settings → Notifications → Claude). A banner hasn't been seen live yet (issue 13).
- 🐞 **19:22 "ChatGPT works perfectly fine but not Claude."** The log shows ChatGPT's badge rising (18:08, 19:21) and its banners being read. Not one Claude banner ever appeared, and Claude has no Dock badge, so Claude had no background signal.
- 💡 **Claude's own log.** `~/Library/Logs/Claude/main.log` is written by Claude's main process. It logs `[keep-awake] code session hold taken (turn…)` when a Claude Code turn starts, and `…hold released (idle…)` when it ends. On 12-07 the turn from 13:27:56 was released at 13:29:12, while the stale window only said "done" at 13:47:30. The line comes about 0 to 30 s after the answer ends.
- 🟢 **19:26 Fix.** `ClaudeDesktopLog.isTurnFinished` plus a tail of main.log that starts at the end and handles the log rolling over. It skips the alert if Claude's window already reported the finish in the last 90 s. There are 24 tests, all passing. Claude also has its own "task complete notifications" setting, which would add banners (with chat names) for the banner reader.

---

## 2026-12-08 (Tue): syncType

- 💡 **16:47 Idea (owner).** "syncType": a hotkey (right ⌘ + right ⇧ + double-tap left ⌘), then "select the text fields you want to type in". Picked fields get a count and brighten, the rest of the screen darkens, and typing goes into all of them. Scope agreed at 16:51: **Mac apps only, no web apps, no passwords.**
- 🟢 **16:54 Built.**
  - `SyncTypeCore` holds `ChordDetector` (it uses the device-dependent modifier bits, so left and right ⌘/⇧ are told apart), `FieldRules` (text roles; `AXSecureTextField` is never picked) and `FieldSelection` (numbered in click order; clicking again removes a field). There are 9 tests, all passing.
  - `Tools/SyncType`: the overlay is one click-through panel per screen. It dims the screen at 35% with even-odd cutouts, gives each picked field a teal outline and a number badge, and follows the fields every 0.5 s.
  - A global mouse monitor finds the clicked field through accessibility. Because the overlay is on top, the hit test falls back to the app in front.
  - The typing box is a non-activating panel under the notch. The app you clicked stays in front, and each keystroke sets every field's `AXValue` to its original text plus what you typed.
  - It isn't tried on screen yet (issue 15).
- 🟢 **17:04 Owner's test.** It works in Notes, Settings and Claude, but ChatGPT says "not selectable". The owner also wants Shift+Return for a new line.
  - ChatGPT's Mac app is now Electron with the bundle id `com.openai.codex`. It refuses both `AXManualAccessibility` (-25205) and `AXEnhancedUserInterface` (-25208), but its page tree is visible anyway: 456 elements, including one settable `AXTextArea`. So the click was landing on a box above the text area → syncType now walks up to 10 ancestors and searches each one's children (up to 200) for a settable text area whose frame contains the click.
  - Return still finishes, and Shift+Return adds "\n". The box grows to 4 lines.
  - AI Updates now checks both ChatGPT bundle ids.

- 🟢 **17:14 Black and white (owner's ask).** The syncType outline, number badges, icon and tile are white instead of teal.
- 🟢 **17:31 ⌘U files (owner's ask).** A local key monitor in the typing box opens an `NSOpenPanel` (multiple files, "Add"). The overlay is hidden while it's open. Then, one field at a time: bring its app forward, focus the field through accessibility, write the file URLs to the clipboard and post ⌘V. Afterwards the clipboard is restored and the typing box takes the keyboard back. There are 10 syncType tests, all passing.
  - Caveat: in Notes/Mail the files land in the text, and typing again afterwards re-sets the field's text, which can drop them. So add files last there.
- 🐞 **17:35 ⌘U file browser fought with field picking.** The open panel runs in its own process, so the click watcher took its clicks as field picks and pulled the keyboard back to the typing box. Field picking now pauses while the file browser is open.

### Monochrome icons and AI Limits logos (17:30–17:40)
- 💡 **17:30 Owner's ask.** Every tool icon in the Apps grid should be a white glyph on black, with no per-tool colours. The AI Limits page under the clock should drop its heading line and show each app by its logo, since space there is tight.
- 🟢 **17:33 Tool icons.** `ToolTile` and `PlannedTile` in `IslandViews.swift` draw a black rounded tile with a faint white border and a white glyph (dimmer for planned tools). The Active card's tool rows (`toolRow`) match: white glyph on black, dimmed while the tool is off. The IN DEV badge is white on black text, PLANNED is grey. Alerts and activity rows keep their status colours.
- 🟢 **17:35 Logos.** `LimitsRow` lost its heading line (name, plan, "updated X ago"); that text is now the logo's tooltip. A new `AILogo` reads each app's own monochrome template image at runtime: `TrayIconTemplate.png` from Claude.app (`com.anthropic.claudefordesktop`) and `chatgptTemplate.png` from ChatGPT.app (`com.openai.codex`, or `com.openai.chat`). Island ships no logo files, and an SF Symbol stands in if the app is missing. Claude's image has a wider margin, so it is drawn 1.3× to match.
- 💡 Checked with an offscreen render of the tiles and both logos. The usage bars keep their green/orange/red, which wasn't part of the ask.

### Centring on the dividers (17:40–17:50)
- 💡 **17:40 Owner's ask.** Every element in the island should be centred on the dividers, and the panel under the clock needs a little space so it doesn't read as part of the time.
- 🔍 **How it looked.** The home page's `HStack` was top-aligned. The clock column ran right up to its divider, the other gaps were 16 and 14 pt, the Active column sat at the top with empty space under it, and the glance panel started 8 pt under the date.
- 🟢 **17:47 Fix.**
  - `HomePage` is centre-aligned, with a 14 pt gap on both sides of each divider.
  - The Active column only fills the height when the tool list, the notifications list, or a notification needs it. Otherwise it's centred.
  - The glance panel is at most 84 pt tall (`GlanceView.height`), and each page sits in the middle of its slot. There is 14 pt (was 8) between the date and the panel. The shortest home island grew from 132 to 140 pt to make room.
  - The Apps grid is centred.
- 🛠 **`ISLAND_PIN_OPEN=home|apps`** keeps the island open on that page (`open --env ISLAND_PIN_OPEN=home build/Island.app`), so a layout can be checked with `screencapture` without hovering. Screenshots: `screenshots/centered-home.png`, `screenshots/centered-apps.png`.

### "Island is frozen" and the line loader (17:52–18:05)
- 🐞 **17:52 "The island is frozen."** The owner found it stuck open over the screen. The cause was the layout check above: between about 17:43 and 17:50 Island ran with `ISLAND_PIN_OPEN`, which keeps it open by design. Island was relaunched normally at 17:50. At 17:53 a `sample` showed the main thread idle in its run loop (not hung). Lesson: only use the pin for a few seconds, then relaunch normally right away.
- 💡 **The loader he asked for.** His video ("Loaders made of text", 40 unicode spinners) has "line" in the bottom-right cell: one character cycling | / - \. Frames were pulled with `ffmpeg` to check.
- 🟢 **18:00 Built.** In `CompactContent` (closed island, music playing) the left side is now the artwork (notch height − 14) with a `LineSpinner` beside it, in place of `ProgressArtwork`'s playtime ring. The spinner is a 2×12 pt white capsule turned 45° every 0.13 s, without easing. A capsule is used instead of the text glyphs, because in SF Mono "—" draws much shorter than "|". It's dimmed and still when not playing. The open island's media cards keep the ring.
- 💡 Checked with an offscreen render (`screenshots/line-spinner-frames.png`), not live: nothing was playing while it was built.
- 🟢 **18:02 "Island is in use" (owner's ask).** Hovering the island while another app holds it now shows who has it, instead of opening it. `IslandHub.heldBy` is "syncType" while a `SyncTypePanel` (the typing box under the notch) is on screen. It's found by looking at Island's windows, so syncType's own files didn't change. `showHeld(by:)` shows an alert with a lock, "Island is in use" and "Island is currently being used by syncType" for 2.5 s, without adding it to the notifications. The window controller shows it once per hover, and again only after the pointer leaves the hot zone. `ISLAND_PIN_OPEN=held` shows the pop-up, for screenshots (`screenshots/island-in-use.png`). That debug run lasted about 3 s, then Island was relaunched normally.
  - Not tried with a real syncType session yet.

### The line loader means "an AI is working on Island" (18:48–19:00)
- 💡 **18:48 Owner's clarification.** The line animation should play only while an AI (Claude or another assistant) is working on the island, for example during the debugging that froze it, not all the time.
- 🟢 **18:55 Built.**
  - `AgentWork` reads `~/Library/Application Support/Island/agent-working.json` (`{"by":"Claude","updated":<epoch s>}`). The hub checks it every 2 s and publishes `workingAgent`. An entry older than 20 minutes counts as off.
  - `scripts/island-working.sh on [name]` writes it (default name Claude), and `off` removes it.
  - While it's on, the closed island shows `.compact` even with no music. The left side has `LineSpinner` in place of the artwork, and the right side has the assistant's logo (`AgentMark`: the Claude or ChatGPT template image, else a sparkle). `heldBy` returns the assistant, so hovering shows "Island is currently being used by Claude" instead of opening.
  - Music without an assistant is back to the artwork with its playtime ring and the green bars.
  - `ISLAND_PIN_OPEN` now lets go 10 s after launch, so a test can't leave the island stuck open again.
- ✅ **18:58 Checked live.** With `on Claude`, the spinner was caught at "\" and then "/" a frame later, with the Claude logo on the right. After `off`, the island went back to the artwork, the ring and the bars within 2 s (a song was playing).

### syncType: Return sends (19:21–19:30)
- 🐞 **19:21 Owner.** Pressing Return closed syncType and left the text sitting in every field, so he had to go back to each field and press Return himself.
- 🟢 **19:27 Fix (in `SyncTypeSession`, while the syncType thread was offline).** Return calls `send()`, which works through the picked fields one at a time:
  - Field picking stops and the dimming and typing box are hidden.
  - For each field: activate its app, raise its window (`AXRaise` on `kAXWindowAttribute`), focus the field, and put the caret at the end (`kAXSelectedTextRange`).
  - Post space then delete, so web-based chat inputs (ChatGPT, Claude) register the text that syncType set through `AXValue`. Then post Return (key 36).
  - About 0.8 s per field, then the session ends.
  - Esc still closes without sending. The hint now reads "↩ send · ⇧↩ new line · ⌘U files · Esc to close".
- 💡 Not tried live: a real test would send messages in Sean's apps. The space/delete nudge is a guess for Electron apps (ChatGPT, Claude). If the text doesn't send there, the next step is to type the text in with keystrokes instead of `AXValue`.

### Restart and ready pop-ups (19:24–19:30)
- 💡 **19:24 Owner's ask.** Before Island quits and restarts, show a pop-up saying it will restart. Once it's back and the line animation has finished, show a pop-up saying it's updated and ready.
- 🟢 **Built.**
  - `build.sh run|open|install` now calls `restart_notice` first: if Island is running, it drops `~/Library/Application Support/Island/restart-notice` and waits up to 3 s for Island to take it, then 4 s so the pop-up can be read.
  - Island checks for that file every second (`AgentWork` poll, was 2 s). When it finds it, it folds the island if open, shows "Island is restarting", and leaves `updated-pending`.
  - The new Island shows "Island is updated · Ready to use" (7 s) once `updated-pending` is older than its own launch and no AI is working on it. While `island-working.sh on` is still set, the line loader shows first.
  - `quit_island` waits for the old process to exit before `open`, and retries once. An immediate re-open had failed with LaunchServices error -600 twice tonight.
- ✅ **19:26 Checked live** with a screenshot every 0.4 s: line loader → "Island is restarting" → relaunch with the line loader → `off` → "Island is updated · Ready to use" (`screenshots/restart-and-ready.png`).
- 💡 **AI Limits still shows no Claude numbers.** `~/.claude/settings.json` has no `statusLine`, so `claude-usage.json` is never written. The owner needs to press Set up in AI Limits settings (issue 14). Claude only gives its usage to the status line of Claude Code in a terminal.
- 🟢 **19:31 Longer pop-ups (owner's ask: "it disappears fast").** "Island is restarting" now stays 4 s before the old Island quits (was 1.5 s), and "Island is updated" stays 7 s (was 4 s).

### Page dots onto the divider (19:44–19:46)
- 🐞 **19:44 Owner's screenshot.** The glance page dots, at the right edge of the clock column, covered the "AM" of "Mon 8 AM" on the Limits page, and sat at the top.
- 🟢 **Fix.** The dots moved out of `GlanceView` into `GlancePageDots`, which `HomePage` overlays on the first divider. It's centred top to bottom, on a small black capsule that breaks the line behind it. The glance pages get that width back. Checked live (`screenshots/page-dots-on-divider.png`).
- 💡 The same screenshot shows Claude's limits arriving (5h 67%, week 24%), so the status line Set up from 19:30 works.
- 🟢 **19:50 Seconds (owner's ask).** `ClockColumn` puts ":ss" (13 pt, 75% white) over AM/PM, to the right of the big hours and minutes, so the line still fits in 140 pt. The clock's timeline already redraws every second. Checked live (`screenshots/clock-seconds.png`).

### Animated sky behind the clock (19:54–20:00)
- 💡 **19:54 Owner's ask.** A sky behind the time that follows the time of day (7 am sun, bright noon sun, orange evening sun, moon and stars at night, only stars at midnight) and animates the weather like the iOS Weather app.
- 🟢 **Built `Hub/Sky.swift`.**
  - `SkyBackdrop` is a `TimelineView(.animation)` at up to 30 fps. It only exists while the island is open.
  - `SkyCanvas` draws the frame with `Canvas`. `SkyCanvas.phase` turns the time into dawn, day, evening, night or deep night (after 23:30 until 2 h before sunrise), using today's sunrise and sunset (Open-Meteo `daily=sunrise,sunset`, now fetched). Without them it falls back to 6:45 and 17:00.
  - The sun follows an arc from left (sunrise) to right (sunset), and is drawn a little see-through so the digits stay readable. The moon sits low on the right, under the seconds and AM/PM.
  - `SkyWeather` comes from the WMO code (now kept on `GlanceModel.Weather.code`). Its cloud count and cover dim the sun, moon and stars. Rain and drizzle are slanted streaks, snow is swaying dots, storms flash about every 6.5 s, and fog is drifting bands.
  - Star and cloud positions come from a fixed hash, so nothing jumps between frames.
  - `ClockColumn` draws it as a rounded tile behind the time and date, at 85% opacity, fading into the island at the bottom.
- ✅ **Checked.** An offscreen render of every hour × weather (`screenshots/sky-times-and-weather.png`), and live at 19:58: clear night, stars and moon (`screenshots/sky-live-night.png`).

### Fluid opening (20:10–20:14)
- 🐞 **20:10 Owner.** The island's background grew, but the text only appeared once it had fully opened. He wants it as fluid as the iPhone's Dynamic Island. The cause was `IslandContent.transition`, which faded content in over 0.18 s after a 0.1 s delay, so it arrived as the spring was ending.
- 🟢 **Fix.** The insertion is now `IslandContent.Reveal`: scale 0.78→1 anchored at the top, blur 10→0, and opacity, on a spring (response 0.44, damping 0.82) that starts with the shape's own spring. Removal is the same modifier run in reverse, ease-in over 0.14 s. The island opens on `IslandContent.open` (0.42/0.76, a small bounce) and closes on `IslandContent.close` (0.38/0.95, no bounce). These come from the DynamicLake research, using boring.notch's values.
- ✅ **Checked** with a screen recording of the open, at 30 fps (`screenshots/fluid-open-slowmo.gif`, `screenshots/fluid-open-frames.png`). The content is visible and growing from the second frame of the open.

### Usage Checker folded into AI Limits (20:16–20:20)
- 💡 **20:16 Owner.** Remove "usage limits" from Apps, since it's the same as AI Limits, and bring over anything useful. The tile was the Usage Checker launcher (ChatResume).
- 🟢 **Removed** the `AppLauncherTool(id: "usageChecker")` entry from `main.swift`. The app in /Applications and ~/Documents/Projects/ChatResume are untouched, and it wasn't running.
- 🟢 **Brought over the reset moment.** `AILimitsTool.checkResets()` runs every 20 s from the last reading (no new data needed). A window that was ≥ 80% used and whose `resetsAt` passed in the last 30 min gets one `showAlert` ("Claude limit reset", "Your 5-hour limit is back to full"). Announced resets are kept in `aiLimits.announcedResets` (last 40), so relaunches don't repeat them. There's a toggle, "Alert when a limit resets", on by default.
- ⏭️ **Not brought over:** ChatResume's auto re-send of the last ChatGPT prompt at reset. It takes over the screen and sends messages, so it should stay its own app.
- ✅ Built and relaunched. Apps no longer lists Usage Checker. The reset alert can't be triggered until a real limit resets.

### Audio Sync rough edges (20:17–20:35)
- 💡 **20:17 Owner.** "Work on the audio sync app." Audio Sync had never been switched on in Island. I took the three known limits in ~/Documents/Claude/AudioSync/README.md as the work. Backup at the start: scratchpad `AudioSync-backup`.
- 🟢 **Mac: follow the output device.** `SystemAudioTap` listens for `kAudioHardwarePropertyDefaultSystemOutputDevice` changes. 0.3 s after they settle, it rebuilds the tap and aggregate device around the new output with the same handler. If that fails, `onFailure` tells `AudioSyncTool`, which shows "Lost the Mac's audio: …". The copy in Island is identical to the one in the AudioSync project.
- 🟢 **iPhone: drift without clicks.** `JitterBuffer` reads at a fractional position with linear interpolation, and adjusts its speed by up to ±0.5% from a smoothed fill level, so the buffer stays on target without skipping. Only a build-up past target + max(target, 50 ms) still jumps, with a 64-frame fade-in. Underruns fade out over 64 frames, and priming fades back in. The stats line shows the speed.
- ✅ **Simulated 10 minutes** of a 440 Hz tone (`scratchpad/jb/sim.swift`):

  | Run | Old | New |
  |---|---|---|
  | +100 ppm drift, 2 ms jitter | 6 jumps, worst step 0.95 (click) | 0 jumps, worst step 0.028 (clean) |
  | −100 ppm | 5 underruns | 0 underruns |
  | +300 ppm, 8 ms jitter | 17 jumps | 0 jumps |
  | 60 ms gap every minute | worst step 0.85 | worst step 0.037 |

- ✅ AudioSyncPhone and AudioSyncMac build (xcodebuild, unsigned). Island built and relaunched.
- ⏭️ **Not tested live.** Turning Audio Sync on asks macOS for System Audio Recording permission (the owner's click), and the iPhone needs reinstalling from Xcode with it plugged in. It showed as unavailable.

### Tests, breakage, security, performance (20:21–20:40)
- 🟢 Local git repo with a commit per phase. 37 new unit tests in `Tests/IslandTests` (95 in all), run them with `scripts/test-all.sh`.
- 🟢 **Breakage.** The one crash report (17:42, missing speech usage text) was already fixed. A second copy of Island now quits. An empty audio buffer during a device switch can no longer crash the Audio Sync tap.
- 🟢 **Security.**
  - API keys moved from preferences into the Keychain (`Hub/Secrets.swift`), migrated automatically.
  - Audio Sync only streams to devices the owner allows, with a test (`AudioSyncServerTests`). The phone app sends its own id.
- 🟡 **Performance.** App name lookups are cached, and app audio is polled every 4 s while closed. Closed CPU is still about 5%.
  - A sample shows the biggest remaining Island cost is `ChatCompletionMonitor` (AI Updates' accessibility polling, about 7% of the main thread).
  - Awareness's mic processing runs on audio threads.
- ⏭️ **Next:**
  - Slow down AI Updates' polling while chats are idle.
  - Hardened runtime and notarization come with packaging, which waits on the owner's $99 decision.
  - Then the custom tool kit, Timer and Prompter.
