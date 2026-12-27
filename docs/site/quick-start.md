---
title: Quick start
description: Make your first recording, from the Welcome page to a link you can share.
---

<!-- check against 0.2 build -->

This takes about five minutes. You need MacRec [installed](install.md).

## 1. Go through Welcome

The first time MacRec opens, it shows the Welcome page in your browser.

| Light | Dark |
| --- | --- |
| ![The Welcome page](images/welcome-light.png) | ![The Welcome page in dark mode](images/welcome-dark.png) |

1. Grant **Screen & System Audio Recording** and **Microphone**. Each step turns green as soon as macOS grants it. If a step stays grey after you switched it on, quit MacRec and open it again.
2. Check that ffmpeg was found. If not, run `brew install ffmpeg`.
3. Note the shortcut: **⌘⇧R** starts and stops a recording.
4. Make a short test recording, if you like.

You can close the tab when you are done. MacRec keeps running in the menu bar.

## 2. Record

1. Click the MacRec icon in the menu bar.

   ![The MacRec menu](images/menu.png)

2. Choose **Record Display**, or press **⌘⇧R**. The menu closes and a 3-second countdown starts. Press the shortcut again during the countdown to cancel.
3. Do what you want to show. The HUD shows the time and your mic level. It is not in the recording.

   ![The HUD](images/hud.png)

4. Press **⌘⇧R** again, or click stop in the HUD or the menu.

## 3. Wait for processing

When you stop, MacRec processes the recording: it cleans the audio, zooms in where you clicked and exports an MP4. The menu-bar icon shows a progress ring, and you get a notification when it is ready.

## 4. Find it in the library

Choose **Open MacRec** in the menu (**⌘O**). The library opens in your browser, with the new recording first. Click it to play it, rename it, or trim it.

The file is in `~/Movies/MacRec/<date>_<time>/final.mp4`. **Reveal in Finder** opens that folder.

## 5. Share it (optional)

To get a link, set up a destination first:

- [S3-compatible storage](uploads/s3.md): AWS S3, Cloudflare R2, Backblaze B2, MinIO
- [Google Drive](uploads/google-drive.md)

Then click **Upload** on the recording. When the upload finishes, MacRec copies the link to the clipboard.

## Next

- [Recording](recording.md): windows, regions, pause, the camera bubble
- [Processing](processing.md): what processing does, and how to change it
- [Settings](settings.md): every option
