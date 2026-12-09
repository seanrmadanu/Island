# Making a tool for Island

Island is a Dynamic Island for the Mac: a black shape around the notch that shows what is playing, pops up
alerts, and opens into a small panel of tools. You can add your own tools. A tool is a folder in

    ~/Library/Application Support/Island/Tools/<tool-name>/

holding a `tool.json` file and a program. Island runs the program while the tool is switched on and shows what the
program prints. This file is the whole format. If you are an AI making a tool for someone, read it all, then write
the folder.

## tool.json

```json
{
  "name": "Battery",
  "symbol": "battery.75percent",
  "description": "One or two sentences shown at the top of the tool's page.",
  "run": "battery.sh",
  "settings": [
    { "key": "below", "label": "Warn below", "type": "choice", "options": ["10", "20", "30"], "default": "20" },
    { "key": "sound", "label": "Play a sound", "type": "toggle", "default": true },
    { "key": "city", "label": "City", "type": "text", "default": "" }
  ],
  "buttons": [ { "id": "check", "label": "Check now" } ]
}
```

- `name` (required): a short name for the tile.
- `symbol`: an SF Symbols name for the icon (for example `cloud.sun.fill`, `bell.fill`, `timer`).
- `run` (required): the program, relative to the folder. `.sh`, `.py`, `.js`, `.rb` and `.swift` files are run
  with bash, python3, node, ruby and swift. Anything else must be executable (`chmod +x`).
- `settings`: shown on the tool's page. `type` is `toggle` (on/off), `choice` (one of `options`) or `text`.
- `buttons`: shown on the tool's page. Pressing one sends an event to the program.

## What the program prints

One JSON object per line on standard output. Print and flush each line as it happens (Python: `print(..., flush=True)`).

| Line | What Island does |
| --- | --- |
| `{"status": "72%"}` | Shows it under the tool's name in Apps (up to 60 characters). |
| `{"alert": {"title": "Battery at 15%", "subtitle": "Plug in", "symbol": "battery.25percent", "seconds": 5}}` | Drops a pop-up out of the notch (2 to 15 seconds; at most one every 3 seconds, the rest go to the notifications list). |
| `{"activity": {"title": "Uploading", "detail": "3 of 10 files", "live": true}}` | Shows a row in the island's Active list while something is going on. `{"activity": null}` removes it. |
| `{"notify": "Backup finished"}` | Adds a line to the notifications list without a pop-up. |
| `{"log": "anything"}` | Shows in the log on the tool's page (for debugging). |

Anything else printed, and everything on standard error, goes to that log too.

## What Island sends

One JSON object per line on standard input:

- `{"event": "settings", "settings": {"below": "20", "sound": true}}` when a setting changes.
- `{"event": "button", "id": "check"}` when a button is pressed.
- `{"event": "stop"}` before Island stops the tool. The program has 2 seconds to exit. Standard input also closes when
  Island quits, so exit when reading it reaches the end.

When the program starts, the current settings are in the environment variable `ISLAND_SETTINGS` (JSON). Other
variables: `ISLAND_TOOL_DIR` (the tool's folder) and `ISLAND_DATA_DIR` (a folder for the tool to keep its own files in).

## Rules Island enforces

- A new tool is off until its owner opens it in Apps and presses Allow. If any file in the folder changes, it asks again.
- More than 50 lines a second for 3 seconds stops the tool. Lines over 16 KB are ignored.
- If the program exits on its own it is started again, up to 3 times in 2 minutes, then left stopped.

## Good tools

- Keep the program small and dependency-free: bash, python3 (standard library) or swift.
- Wait for events or `sleep` between checks. A loop that never sleeps wastes the battery.
- Never put passwords or API keys in the code. Use a `text` setting the owner fills in.
- Check that it works: run the program in Terminal yourself first (`ISLAND_SETTINGS='{}' ./battery.sh`) and check that each line is valid JSON.

A complete example is in Island's Apps, under Make a tool, then Add an example (a battery warning in 40 lines of bash).
