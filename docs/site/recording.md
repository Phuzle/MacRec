---
title: Recording
description: Record a display, a window or a region, with the menu, the shortcuts, the HUD and the camera bubble.
---

<!-- check against 0.2 build -->

## The menu

Click the MacRec icon in the menu bar. The menu closes as soon as you choose an item, and you can use it from the keyboard with the arrow keys.

![The MacRec menu](images/menu.png)

| Item | What it does |
| --- | --- |
| **Record Display** | Records the display chosen below. While recording, this item is **Stop**, with the time. |
| **Record Window** | Lists the open windows. Choose one to record only that window. |
| **Record Region…** | Lets you drag out a part of the screen to record. While recording, this item is **Pause**. |
| **Display** | Which display to record. |
| **Microphone** | Which microphone to use, or **Off**. |
| **System audio** | Record the sound your Mac plays. |
| **Camera bubble** | Show your camera in a round bubble. |
| **Recent** | The last five recordings. Click one to copy its link, or to show it in Finder if it has no link. |
| **Open MacRec** | Opens the [library](library.md) in your browser. |
| **Settings…** | Opens [Settings](settings.md) in your browser. |
| **Quit MacRec** | Quits MacRec. |

The menu-bar icon shows what MacRec is doing:

- an outlined circle: ready
- a red dot and the time: recording
- a progress ring: processing

If a permission is missing, the menu says so in a grey line, with **Fix…** below it. **Fix…** opens the right page of System Settings.

## Shortcuts

| Shortcut | What it does |
| --- | --- |
| **⌘⇧R** | Start recording, or stop. During the countdown, cancel. |
| **⌘⇧P** | Pause, or resume. |
| **⌘O** | Open MacRec (while the menu is open) |
| **⌘,** | Settings (while the menu is open) |

The two global shortcuts work in any app. Change them in [Settings › Shortcuts](settings.md#shortcuts).

## What to record

**Display.** The whole screen of one display. The camera bubble is part of the video.

**Window.** One window, even when other windows cover it or you move it. The camera bubble is not part of a window recording.

**Region.** Choose **Record Region…**, then drag over the part of the screen you want. Press **Esc** to cancel.

![Picking a region](images/region.png)

Each region recording asks for the region again. The camera bubble is part of a region recording when it is inside the region.

## Countdown

After you start, a countdown of 3 seconds runs on screen, so you can get ready. Press **⌘⇧R** to cancel it. Set it from 0 to 10 seconds in [Settings › Recording](settings.md#recording).

## The HUD

While you record, a small bar floats on the screen with:

- a red dot and the time
- your mic level (dimmed when the mic is off)
- pause and stop

![The HUD](images/hud.png)

The HUD is never in the recording. Drag it where you want it; MacRec remembers the place. It keeps out of the menu bar's way.

## Pause

Press **⌘⇧P**, or click pause in the HUD or in the menu. The paused part is left out of the video, so there is no gap. Press it again to resume.

## Camera bubble

Turn on **Camera bubble** in the menu or in Settings. Your camera appears in a round bubble. Drag it where you want it. The first time, macOS asks for the Camera permission.

The bubble is part of display and region recordings. A window recording only has that window.

## Audio tracks

MacRec records the system audio and your microphone as separate tracks. That way the voice can be cleaned without changing the sound of a video you play, and echo from your speakers can be taken out. Processing mixes them into one track for the exported video. See [Processing](processing.md).

If you turn on **Live clean** in Settings › Audio, the raw recording also gets a third track: the mic, cleaned while you record.

## The recording folder

Each recording is a folder in `~/Movies/MacRec`, named for the date and time, such as `2026-12-27_121142`:

| File | What it is |
| --- | --- |
| `raw.mov` | The original recording: video, then the system-audio, mic and (with live clean) cleaned-mic tracks |
| `cursor.json` | Where the cursor was and where you clicked, for auto-zoom |
| `final.mp4` | The exported video, after processing |
| `process.log` | ffmpeg's log from the last processing run |
| `thumb.jpg` | The library thumbnail |

`raw.mov` is written in pieces as you record. If MacRec quits or your Mac restarts in the middle of a recording, the part recorded so far is kept. The next time MacRec starts, it adds the recording to the library as "Recovered" followed by the folder name.
