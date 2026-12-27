---
title: Processing
description: What MacRec does to a recording after you stop - audio cleanup, echo cancellation, auto-zoom, loudness and export - and how to change it.
---

When a recording stops, MacRec processes it into `final.mp4` in the recording's folder. The raw recording, `raw.mov`, is never changed, so you can process it again with other settings at any time: click **Re-export** in the [library](library.md).

To skip processing after each recording, turn off **Process automatically** in [Settings › Export](settings.md#export). You can still process a recording by hand.

Processing needs ffmpeg. See [Install](install.md#ffmpeg).

## The steps

Processing runs these steps in order. Most of them can be turned off in [Settings](settings.md).

1. **Auto-zoom**, if it is on and you clicked during the recording.
2. **Echo cancellation**, if the recording has both system audio and a mic.
3. **Audio cleanup** of each track.
4. **Mix**: the system audio is turned down while you speak, then both tracks become one.
5. **Loudness** to a standard level, and **silence trim** if it is on.
6. **Export** to the chosen profile, with any trim you set.

The card in the library shows the progress. When it is done, you get a notification, and the recording's page shows notes about what was done.

## Auto-zoom

While you record, MacRec notes where the cursor is and where you click (`cursor.json`). Auto-zoom uses that to zoom in smoothly on each click, follow the cursor while zoomed, and zoom out again. Each click also shows a small ripple, if **Click highlight** is on.

| Setting | Default | What it does |
| --- | --- | --- |
| Auto-zoom | On | Zoom in on clicks |
| Zoom level | 1.8× | How far to zoom in, from 1.2× to 3× |
| Only bursts | Off | Zoom only when several clicks come close together, not on every single click |
| Click highlight | On | Show a ripple where you click |

A recording without clicks is not zoomed.

## Echo cancellation

Without headphones, your mic picks up what your speakers play, such as the other people in a call. Echo cancellation finds that sound in the mic track by comparing it with the system-audio track, and takes it out.

- It runs only when the recording has both system audio and a mic.
- If it finds no echo, for example because you wore headphones, it leaves the mic as it is. The note says "No speaker echo detected (headphones?) — mic left as is".
- If it took echo out, the note says "Echo reduced" and how long the sound took from speaker to mic.

Headphones still give the best result.

## Audio cleanup

With **Clean audio** on, MacRec cleans each track on its own:

- **Mic**: removes low rumble and clicks, reduces steady background noise such as fans, softens hiss between sentences, evens out loud and quiet speech, and adds a little presence so the voice is clearer.
- **System audio**: removes low rumble and keeps peaks from clipping.

When both tracks are there, the system audio is turned down while you speak, so your voice stays easy to follow.

## RNNoise (experimental)

RNNoise is a stronger noise filter for speech. MacRec includes a model for it, but it is **off by default**: with some recordings it makes ffmpeg fail with an error like `Input contains (near) NaN/+-Inf`.

To try it, turn on **RNNoise (experimental)** in [Settings › Audio](settings.md#audio). It needs **Clean audio** on.

- MacRec uses the model it ships with. To use another one, set **RNNoise model** to the path of an `.rnnn` file.
- If processing fails with RNNoise and the log mentions `NaN`, MacRec processes the recording again once without it, and adds the note "RNNoise skipped: it produced invalid audio".
- On a failed recording, **Retry without RNNoise** processes it once with RNNoise off, whatever the setting says.

<!-- check against 0.2 build -->

## Loudness and silence

**Normalize loudness** (on by default) brings the audio to −16 LUFS, the level most podcast and video sites use, with peaks below −1.5 dB. Recordings then sound equally loud, whatever your mic gain was.

**Trim silence** (off by default) removes pauses longer than 1.5 seconds, where the audio stays below −45 dB, from the audio. It does not cut the video, so after a pause the sound runs ahead of the picture. Leave it off for screen recordings.

<!-- check against 0.2 build --> <!-- In 0.1, silenceremove runs on the audio only (Processor.audioGraph), so the video keeps its length. -->

## Export profiles

| Profile | Video | Use it for |
| --- | --- | --- |
| **Share** (default) | Up to 1080p, H.264, small file | Links, chat, email |
| **Web** | Up to 1440p, H.264, starts playing before it is fully loaded | Web pages and video sites |
| **Archive** | Full resolution, HEVC 10-bit, high quality | Keeping an original |

Profiles never make a video larger than it was recorded. Audio is AAC at 192 kbit/s in every profile. Set the default in [Settings › Export](settings.md#export), or choose a profile for one recording on its page in the library.

## Trim

Trim a recording on its page in the [library](library.md#the-recording-page), then export it again. The trim applies to the export; `raw.mov` keeps everything.

## When processing fails

The recording shows **Failed**, with the error in plain words. See [Processing failed](troubleshooting.md#processing-failed).
