# Issues

This file tracks known issues and limitations. Each one can become a GitHub Issue later. Dates are Pacific Time. The full story behind each one is in [DEVLOG.md](DEVLOG.md).

## Open

| # | Opened | Area | Issue | Proposed solution / status |
|---|---|---|---|---|
| 1 | 2026-12-01 | Song GIFs | Recent TikTok/IG trends get missed. Gemini's free tier can't search the web. | Add the Claude Haiku tagger with web search (about $1/month). It's built and needs a key. |
| 2 | 2026-12-01 | Song GIFs | Many phonk/house songs have nothing tagged on GIPHY or KLIPY. | Scene/vibe tagging plus the planned GIF mix (in progress 2026-12-03). |
| 3 | 2026-12-01 | Song GIFs | The meme upgrade stops when Gemini's free daily quota runs out. | Rotate through Flash models (done). Use the Claude key as a steady fallback. |
| 4 | 2026-12-01 | Song GIFs | The rotation isn't synced to the beat, because there's no free tempo source (Spotify closed audio-features). | Won't fix for now. |
| 5 | 2026-12-01 | Awareness | "hi" and "hello" are in the "call me" list, so they fire mid-sentence. | The owner decides whether to remove them. |
| 6 | 2026-12-01 | Awareness | Duplicate alerts are still possible when words come very fast. | Tune per-word dedupe. |
| 7 | 2026-12-01 | Awareness | The faster SpeechAnalyzer engine isn't enabled yet. | Needs the owner's OK for a one-time macOS model download. |
| 8 | 2026-11-30 | Awareness | No direction: the built-in mic exposes 1 channel. | A hardware limit. The owner decided against an external mic. |
| 9 | 2026-12-01 | Chrome | The permission prompt loop isn't confirmed fixed. | Run the `tccutil reset … local.island.hub` command and turn on Chrome's *Allow JavaScript from Apple Events*. |
| 10 | 2026-12-01 | UI | Recent UI changes built cleanly but haven't been seen live yet. | Check them on screen. |
| 11 | 2026-12-01 | GIF APIs | GIPHY and KLIPY test keys allow about 100 searches an hour. | The 7-day cache helps. Production keys would remove the limit. |
| 12 | 2026-12-01 | Security | Some API keys were pasted into chat during setup. | Rotate them. Keys only ever go into Island's settings and never into the repo. |
| 13 | 2026-12-07 | AI Updates | Claude's background alert comes from its log, which only covers Claude Code sessions on this Mac and arrives up to about 30 s after the answer, with no chat name. Regular claude.ai chats in the background still need Claude's notifications on (Settings → "Turn on notifications"). | Check live. Revisit if Claude changes its log lines. |
| 14 | 2026-12-07 | AI Limits | Claude's numbers need Island's status line in `~/.claude/settings.json`, and it isn't switched on yet. | Press **Set up** in AI Limits settings, then send Claude Code one message. Numbers update only while Claude Code (terminal or desktop Code tab) is in use. |
| 15 | 2026-12-08 | syncType | Built but not tried on screen yet. Unknowns: whether the right-hand ⌘/⇧ bits come through on every keyboard, and whether some apps ignore a value set through accessibility. | Try it in Notes, Mail and Messages. If the hotkey never fires, use the "Start now" button in syncType's settings. |
| 16 | 2026-12-09 | Island | The island opens when you don't mean it. Lining up a menu bar option, a tab or anything else near the notch opens the island over it, because 0.08 s within `IslandMetrics.hoverRadius` is enough. | The area itself was cut from 72 to 24 pt on 2026-12-10 ("Smaller hover area"), so the menu bar icons beside the notch are easier to reach. Telling intent apart is parked for later. Idea (Sean's): read the pointer's path. A fast, unbroken move up into the notch opens it. Slowing down or pausing on the way (aiming at something else) doesn't. A rest on the notch itself is a fallback. Tried on 2026-12-09 with a 20 pt radius, then reverted to the committed version. That attempt (a `HoverIntent` type and 11 tests) is saved as `island-hover-intent-wip.patch` in the side-session notes folder. |

## Resolved

| Opened → Fixed | Area | Issue | Root cause → Fix |
|---|---|---|---|
| 12-07 → 12-07 | AI Limits | The Limits page never showed Claude | Claude's usage only reaches Claude Code's status line, and Island's status-line script was never set up, so its usage file didn't exist → one-click Set up in AI Limits settings, clearer "not set up" text, 24 unit tests |
| 12-07 → 12-07 | AI Limits | ChatGPT limits could go blank | The last-1 MB read of a Codex log could start mid-character, so decoding failed → decode leniently |
| 12-07 → 12-07 | AI Updates | Claude still didn't alert in the background (ChatGPT did) | Claude has no Dock badge and posted no banners (its task-complete notifications are off) → read Claude's main.log, where "code session hold released (idle" marks a finished Claude Code turn |
| 12-07 → 12-07 | AI Updates | Alerts only came once you opened ChatGPT or Claude | Both apps stop redrawing (and updating their accessibility tree) while hidden, and ChatGPT's window wasn't visible to Island at all → also watch the Dock badges and notification banners, which update in the background |
| 12-07 → 12-07 | AI Updates | ChatGPT alerts stopped after the Claude changes | The new Claude Stop labels ("stop", "interrupt") were shared with ChatGPT, where a bare "Stop" can belong to other controls → separate label lists per app, covered by a unit test |
| 12-07 → 12-07 | AI Updates | Claude chats on another Space (or in full screen) gave no alert at all | macOS leaves off-Space windows out of `AXWindows`, so Island saw 0 Claude windows → also read Claude's main and focused windows |
| 12-07 → 12-07 | Island | Claude "Done" landed in the Active list but never popped out of the notch | The alert area is 400 pt wide, and the pointer anywhere over it opened the island, which clears the alert. Alerts that came in while the island was open were dropped too → only the notch opens the island during an alert, and alerts wait for the island to close |
| 12-07 → 12-07 | AI Updates | Claude chats never showed "Done" | Claude is an Electron app that hides its page from accessibility, its window title is always "Claude", and its Send button disappears when the box is empty → turn on `AXManualAccessibility`, read the chat name from the page title, and count a chat as done once Stop has been gone for two scans |
| 11-30 → 11-30 | Awareness | Auto-pick used the headphone-jack mic | It reports transport *Built-in* → deprioritize it |
| 11-30 → 11-30 | Island | The clock wrapped "11:37 P / M" | Hours and minutes plus a small AM/PM, `lineLimit(1)` |
| 12-01 → 12-01 | Island | Controls lingered after collapse | Hide the content when the collapse starts |
| 12-01 → 12-01 | Awareness | `engine_knocking` triggered knock alerts | Exclude labels containing "engine" |
| 12-01 → 12-01 | Island | Listening card text cut off with "…" | Wider column, shorter copy |
| 12-01 → 12-01 | Island | Hover under the notch opened the menu bar | Bigger hover zone (70 pt) |
| 12-01 → 12-01 | GIFs | Slow first load | Prefetch on song change, parallel searches, still frames, disk cache |
| 12-01 → 12-01 | GIFs | Stuck on "Finding GIFs…" for "Ева" | Cyrillic title → Latin spelling, fallback chain, lyric hook |
| 12-01 → 12-01 | UI | Drum scroll looked like movie credits | 3D tilt → Metal `distortionEffect` fisheye shader |
| 12-01 → 12-01 | UI | Stacked cards bled through | Solid front card |
| 12-01 → 12-01 | UI | Swipe gestures conflicted (stack vs. seek vs. volume) | Change cards with a sideways swipe |
| 12-01 → 12-01 | Chrome | Prompt on every press | TCC grant from an older signature plus the Apple Events JS setting off → prompt once per launch, plus a reset command |
| 12-01 → 12-01 | GIFs | Irrelevant GIFs, "Lights Out with David Spade" | Relevance scoring. Short titles need the artist or a dance word |
| 12-01 → 12-01 | Awareness | Slow, missed words. Then only "Sean" worked | Shared cooldown, restart deafness, strict gate → per-word cooldown, overlapping restarts, mishearings |
| 12-01 → 12-01 | GIFs | 50% of songs got no GIFs, about 1 min waits | Blocked on Gemini retries → instant mood GIFs, then an AI upgrade |
| 12-01 → 12-01 | GIFs | Flipped between two songs | Followed a paused card → the playing source wins |
| 12-01 → 12-01 | UI | ⌘V didn't paste | No Edit menu in the accessory app → hidden Edit menu |
| 12-01 → 12-01 | UI | Glance swipe was laggy | Page rebuilt and Calendar queried mid-swipe → follow the fingers 1:1, nothing loads mid-swipe |
