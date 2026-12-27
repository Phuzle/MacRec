---
title: Settings
description: Every MacRec setting, what it does and its default.
---

<!-- check against 0.2 build -->

Open Settings from the menu with **Settings…** (**⌘,**). It opens in your browser, with the sections in a sidebar. Changes are saved as you make them. Settings you change in the menu, such as the microphone, show here at once.

## Recording

| Setting | Default | What it does |
| --- | --- | --- |
| Default mode | Display | What **Record** and the shortcut record: Display, Window or Region |
| Frame rate | 60 fps | 30 or 60 frames a second |
| Codec | HEVC | HEVC makes smaller files; H.264 plays everywhere. Both use the Mac's hardware encoder. |
| Scale | Native | Record at full Retina pixels, or at most 4K, 1440p or 1080p |
| Countdown | 3 s | Seconds before recording starts, 0 to 10 |
| Show cursor | On | Show the cursor in the video |
| Click highlight | On | Show a ripple where you click (drawn during [auto-zoom](processing.md#auto-zoom)) |
| Camera bubble | Off | Show your camera in a round bubble. See [Recording](recording.md#camera-bubble). |

## Audio

| Light | Dark |
| --- | --- |
| ![Settings › Audio](images/settings-audio-light.png) | ![Settings › Audio in dark mode](images/settings-audio-dark.png) |

| Setting | Default | What it does |
| --- | --- | --- |
| System audio | On | Record the sound your Mac plays, as its own track |
| Microphone | On | Record your mic, as its own track |
| Device | System default | Which microphone. The level meter shows if it hears you. |
| Live clean | Off | Also save a mic track cleaned while you record, as an extra track in `raw.mov` |
| Echo cancellation | On | Take speaker echo out of the mic. See [Echo cancellation](processing.md#echo-cancellation). |
| Clean audio | On | Denoise and even out each track. See [Audio cleanup](processing.md#audio-cleanup). |
| RNNoise (experimental) | Off | A stronger speech denoiser that can make processing fail. See [RNNoise](processing.md#rnnoise-experimental). |
| RNNoise model | empty | Path to an `.rnnn` model. Empty uses the model MacRec ships with. |
| Normalize loudness | On | Bring the audio to −16 LUFS |
| Trim silence | Off | Remove long pauses from the audio |

## Auto-zoom

| Setting | Default | What it does |
| --- | --- | --- |
| Auto-zoom | On | Zoom in on clicks during processing |
| Zoom level | 1.8× | 1.2× to 3× |
| Only bursts | Off | Zoom only when several clicks come close together |

See [Auto-zoom](processing.md#auto-zoom).

## Export

| Setting | Default | What it does |
| --- | --- | --- |
| Process automatically | On | Process each recording as soon as it stops |
| Export profile | Share | Share, Web or Archive. See [Export profiles](processing.md#export-profiles). |

## Uploads

| Light | Dark |
| --- | --- |
| ![Settings › Uploads](images/settings-uploads-light.png) | ![Settings › Uploads in dark mode](images/settings-uploads-dark.png) |

| Setting | Default | What it does |
| --- | --- | --- |
| Google Drive | Off | Upload to Google Drive. See [Google Drive](uploads/google-drive.md). |
| S3-compatible storage | Off | Upload to S3, R2, B2, MinIO and others. See [S3](uploads/s3.md). |
| Upload automatically | Off | Upload each recording after processing |
| After upload | Keep everything | What to do with the files on this Mac once every upload worked: keep everything; delete the raw recording and keep the export; or delete both and play from the cloud |
| Ask before deleting | On | Ask before the "after upload" choice deletes files |
| Copy link after upload | On | Put the link on the clipboard when an upload finishes |
| Copy link from | The first destination | With both destinations on, whose link to copy |

Each destination has a **Test** button that checks the connection with the details you entered.

## Shortcuts

| Setting | Default | What it does |
| --- | --- | --- |
| Record | **⌘⇧R** | Start, stop, or cancel the countdown |
| Pause | **⌘⇧P** | Pause or resume |

A shortcut is one or more of ⌘, ⇧, ⌥ and ⌃, plus one key. If another app already uses it, pick another.

## Storage

| Setting | Default | What it does |
| --- | --- | --- |
| Recordings folder | `~/Movies/MacRec` | Where new recordings go. Recordings you already made stay where they are, and the library still finds them. |

This section also shows how much space recordings use on this Mac and in the cloud.

## About

- MacRec's version
- the ffmpeg that MacRec found, with its path and version
- each permission, with **Fix** next to one that is missing
- logs, and a link to these docs

## Other settings

| Setting | Default | What it does |
| --- | --- | --- |
| Launch at login | set in Welcome | Start MacRec when you log in, so the shortcuts always work |
| Notify when done | On | Show a notification when processing or an upload finishes |
