---
title: Quick start
description: Make your first recording, from the Welcome page to a link you can share.
---

This takes about five minutes. You need MacRec [installed](install.md).

## 1. Go through Welcome

The first time MacRec opens, it shows the Welcome page in your browser.

<!-- check against 0.2 build --> <!-- First run still opens the SwiftUI Welcome window until AppRouter points to the web UI. -->

| Light | Dark |
| --- | --- |
| ![The Welcome page](images/welcome-light.png) | ![The Welcome page in dark mode](images/welcome-dark.png) |

1. Allow **Screen Recording** and **Microphone**. Each step gets a tick as soon as macOS allows it. If Screen Recording is already on in System Settings but the step has no tick, quit MacRec and open it again.
2. **Camera** is optional. Allow it only if you want the camera bubble.
3. Check that ffmpeg was found. If not, run `brew install ffmpeg` and click **Check again**.
4. Note your shortcut: **⌘⇧R** starts and stops a recording. Click it to choose other keys.
5. Click **Record a test**, if you like. It records 5 seconds of your screen, stops by itself and exports it. **Watch it** opens the result.

Click **Done**. MacRec keeps running in the menu bar. You can open this page again from Settings › About › First-run setup.

## 2. Record

1. Click the MacRec icon in the menu bar.

   ![The MacRec menu](images/menu.png) <!-- check against 0.2 build --> <!-- native screenshot, not taken yet -->

2. Choose **Record Display**, or press **⌘⇧R**. The menu closes and a 3-second countdown starts. Press **⌘⇧R** again during the countdown to cancel.
3. Do what you want to show. The HUD shows the time and your mic level. It is not in the recording.

   ![The HUD](images/hud.png) <!-- check against 0.2 build --> <!-- native screenshot, not taken yet -->

4. Press **⌘⇧R** again, click stop in the HUD, or choose **Stop** in the menu.

You can also start a recording with **New recording** in the library.

## 3. Wait for the export

When you stop, MacRec exports the recording: it cleans the audio, zooms in where you clicked and makes an MP4. The menu-bar icon shows a progress ring, and you get a notification when it is ready.

## 4. Find it in the library

Choose **Open MacRec** in the menu. The library opens in your browser, with the new recording first. Click it to play it, rename it or trim it.

<!-- check against 0.2 build --> <!-- Open MacRec still opens the SwiftUI library window until AppRouter points to the web UI. -->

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
