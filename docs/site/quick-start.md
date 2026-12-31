---
title: Quick start
description: Make your first recording, from the Welcome page to a link you can share.
---

This takes about five minutes. You need MacRec [installed](install.md).

## 1. Go through Welcome

The first time MacRec opens, it shows the Welcome page in your browser, already signed in. If MacRec can't start its web server, it shows an alert with the reason instead. See [Troubleshooting](troubleshooting.md#the-web-ui-doesnt-open-or-asks-you-to-sign-in).

| Light | Dark |
| --- | --- |
| ![The Welcome page](images/welcome-light.png) | ![The Welcome page in dark mode](images/welcome-dark.png) |

Welcome shows one step at a time, on a card. The dots under it show where you are: a filled dot is a step that's done. **Back** and **Skip** move between steps, and you can click a dot to jump to it. A step that becomes done while you look at it gets a tick and moves on by itself.

1. **Screen Recording** and **Microphone**: click **Allow**. As soon as macOS allows it, the step moves on. If Screen Recording is already on in System Settings but the step has no tick, quit MacRec and open it again.
2. **Camera** is optional. Allow it only if you want the camera bubble, or click **Skip**.
3. **ffmpeg**: check that it was found. If not, run `brew install ffmpeg` and click **Check again**; the step moves on once it's found.
4. **Your shortcut**: **⌥⇧⌘R** starts and stops a recording. Click it to choose other keys, then **Next**.
5. **A test recording**, if you like: **Record a test** records 5 seconds of your screen, stops by itself and exports it. When it's saved, Welcome finishes by itself. **Skip and finish** finishes without one.

When you finish, the MacRec mark draws itself and the library opens. MacRec keeps running in the menu bar. **Set up later** under the card leaves the steps for another time.

You can come back to any step: Settings › About › Setup lists them with their state, and each one opens at its own address, such as `/welcome/ffmpeg`.

## 2. Record

1. Click the MacRec icon in the menu bar.

   ![The MacRec menu](images/menu.png)

2. Click **Record display**, or press **⌥⇧⌘R**. The panel closes and a 3-second countdown starts. Press **⌥⇧⌘R** again during the countdown to cancel.
3. Do what you want to show. A small bar, the HUD, shows the time and your mic level. It is not in the recording.

4. Press **⌥⇧⌘R** again, click stop in the HUD, or click **Stop** in the panel.

You can also start a recording with **New recording** in the library.

## 3. Wait for the export

When you stop, MacRec opens the library in a new browser tab and exports the recording: it cleans the audio, zooms in where you clicked and makes an MP4. The new recording's card and the menu-bar icon show the progress, and you get a notification when it is ready.

## 4. Find it in the library

The library is already open from step 3. Later, choose **Open MacRec** in the menu to open it again. The newest recording is first. Click it to play it, rename it or trim it.

The file is `~/Movies/MacRec/<date>_<time>/final.mp4`. **Show in Finder** opens that folder.

## 5. Share it (optional)

To get a link, set up a destination first:

- [S3-compatible storage](uploads/s3.md): AWS S3, Cloudflare R2, Backblaze B2, MinIO
- [Google Drive](uploads/google-drive.md)

Then click **Upload** on the recording. When the upload finishes, MacRec copies the link to the clipboard.

## Next

- [Recording](recording.md): windows, regions, pause, the camera bubble
- [Processing](processing.md): what the export does, and how to change it
- [Settings](settings.md): every option
