---
title: AI agents and the command line
description: Let an AI agent such as Claude Code record your screen through MacRec, or record from the terminal with the macrec command, with your approval each time.
---

MacRec can record for an AI agent: a demo of a feature it built, a bug it reproduced, or a walkthrough. The agent works on the screen with its own tools, and MacRec records, then exports the video as usual, with [auto-zoom, cut silences and captions](processing.md). The `macrec` command does the same from a terminal.

MacRec has your Screen Recording and Microphone permissions, so it never records just because a program asks. **Every recording and every upload needs your click in an overlay on the Mac.**

## Turn it on

1. In **Settings › AI agents**, turn on **Let agents ask to record**. It's off until you do.
2. Add MacRec to your agents:

   ```sh
   macrec setup
   ```

   This adds MacRec to Claude Code (for every project), Claude Desktop and Cursor, whichever are on your Mac. Name one to add only that: `macrec setup claude-code`, `claude-desktop` or `cursor`. For Claude Desktop and Cursor it adds an entry to their settings file and keeps the old file next to it as `.bak`.

   To add it by hand instead, Claude Code takes:

   ```sh
   claude mcp add --scope user macrec -- /Applications/MacRec.app/Contents/MacOS/MacRec --mcp
   ```

   Other MCP clients run the same program with the argument `--mcp`, over stdio.

If MacRec isn't running, `MacRec --mcp` opens it.

## Approving a request

When an agent asks to record, an overlay opens on your screen. It shows:

- **Who is asking.** This is the program that started MacRec's MCP server, and who signed it, as macOS sees it. For example, "signed by Anthropic PBC · in Terminal". Under that is the name the agent gave itself, which is only its claim. An unsigned program gets a warning sign.
- **What will be recorded:** a whole display, one window (with its title), or part of a display. The area is outlined on the screen while you decide.
- **Microphone, System audio and Camera**, as the agent asked. Click any of them to turn it on or off before you allow.
- **How long it may run.** The recording stops by itself after that many minutes, or when the agent disconnects. You can stop it any time from the recording controls.
- **The agent's reason, in its own words.**

Then choose:

| Button | What it allows |
| --- | --- |
| **Deny** | Nothing. After three denials (or unanswered asks), that agent can't ask again for 10 minutes. |
| **Allow once** | This recording. |
| **Allow until it disconnects** | This recording, and later ones of the same area with no more audio or camera, until the agent quits. Anything more asks again. Nothing is remembered after that. |

With no answer within 60 seconds, the request is denied. Uploads always ask, each time, and name the recording and where it goes.

### Why an agent can't approve itself

Some agents control the mouse and keyboard, or read the screen. The overlay is built so that only you can answer it:

- It ignores clicks that software sends. Only clicks from your own mouse or trackpad count.
- Accessibility tools can't press its buttons.
- It is left out of screenshots and screen recordings.
- Its buttons only work after a moment, so a click already on its way doesn't land on **Allow**.

## While an agent records

The recording controls say **For ‹agent›** in their status line. Everything else works as usual: pause, stop, mic and camera.

An agent's recording isn't uploaded by itself, even with automatic uploads on. The agent has to ask, and you allow that upload. The library marks agent recordings with a small sparkle icon.

## What an agent can do

| Tool | What it does |
| --- | --- |
| `status` | Whether MacRec is recording, and whether agents may ask. |
| `list_sources` | Displays and windows, with ids and sizes. Window titles are left out; you see them in the overlay. |
| `start_recording` | Asks you, then records a display, a window, or a region, after MacRec's countdown. |
| `pause`, `resume` | Pauses its own recording, for example while it works out the next step. |
| `stop` | Stops its recording, waits for the export, and returns the file. |
| `list_recordings`, `get_recording`, `get_transcript` | Only the recordings this agent made. It can't see yours. |
| `upload` | Asks you, then uploads one of its recordings to Google Drive or S3 and returns the link. |

Agents get no tools to change settings, delete recordings, free up space, or sign in to anything.

## The macrec command

The command line is the same app. Homebrew installs it as `macrec` with the app. If you installed MacRec another way, link it once, with the line from Settings › AI agents:

```sh
sudo ln -sf "/Applications/MacRec.app/Contents/MacOS/MacRec" /usr/local/bin/macrec
```

Then:

```sh
macrec sources                         # displays and windows, with ids
macrec record --window 1234 --mic      # asks on the Mac, then records
macrec record --region 0,0,1280,720 --max 5 --title "Bug repro"
macrec list                            # recordings made from here
macrec upload <id> --drive             # asks, then prints the link
macrec setup                           # adds MacRec to your AI agents
macrec help
```

While `macrec record` runs, type **p** and Enter to pause or resume. Press Enter or Ctrl-C to stop (or send it `kill`); it waits for the export and prints the file. Run from a script with no input, it records until it's stopped, reaches `--max`, or you press Stop at the Mac. Add `--json` to any command to print MacRec's answer as JSON.

`macrec` uses the same overlay as agents. The overlay names the program that ran it, such as Terminal, or an agent that ran it in a shell, and says it came through the macrec command.

## Settings › AI agents

Besides the switch and the setup lines, this page lists the agents connected now, with **Disconnect**, and recent activity: what each agent asked for and what you answered. MacRec keeps the last 200 entries in `agents-log.json` in its support folder.
