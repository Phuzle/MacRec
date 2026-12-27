---
title: Library
description: Find, play, rename, trim, export, upload and delete your recordings in the library.
---

<!-- check against 0.2 build -->

The library is the home page of MacRec's web UI. Open it with **Open MacRec** in the menu (**⌘O**). It opens in your default browser, at `http://127.0.0.1:7341`.

| Light | Dark |
| --- | --- |
| ![The library](images/library-light.png) | ![The library in dark mode](images/library-dark.png) |

## Signing in

The web UI is only for you. When you choose **Open MacRec**, the app hands your browser a one-time key and the browser stays signed in until you quit it or quit MacRec. If a page says "Open MacRec from the menu bar to sign in", do that.

Only this Mac can reach the web UI: MacRec listens on `127.0.0.1` and nowhere else.

## Find a recording

Recordings are listed newest first, as cards with a thumbnail, title, length, date and status.

- **Filters**: All, Starred, Uploaded, Failed.
- **Search**: type part of a title.
- **Star** a recording to keep it in Starred.

The status shows where each recording is:

| Status | Meaning |
| --- | --- |
| Recorded | Saved, not processed yet |
| Processing | Being processed; the card shows progress |
| Ready | Processed: `final.mp4` is there |
| Uploading | Being uploaded; the card shows progress |
| Uploaded | In every destination you chose; the link is ready |
| Downloading | Coming back from the cloud to this Mac |
| Failed | Processing failed, or it was interrupted. Open it to see why. |

At the bottom, the library shows how much space recordings use on this Mac, and in Google Drive and S3 if you use them.

## Quick actions

Hover over a card to:

- **Copy link**: copies the link of an uploaded recording
- **Reveal in Finder**: opens the recording's folder
- **Re-export**: processes it again with the current settings
- **Upload**: uploads it to your destinations
- **Delete**: see [Delete](#delete)

## The recording page

Click a card to open its page.

| Light | Dark |
| --- | --- |
| ![A recording](images/recording-light.png) | ![A recording in dark mode](images/recording-dark.png) |

- **Player**: plays the exported video, or the raw recording if there is none yet. You can seek anywhere.
- **Title**: click it to rename the recording. Uploads made after that use the new name.
- **Trim**: drag the two handles under the player to cut the start and the end, then export again. The raw recording is not changed, so you can trim again later.
- **Export profile**: choose Share, Web or Archive for this export. See [Export profiles](processing.md#export-profiles).
- **Uploads**: each destination, with its link.
- **Notes**: what processing did, such as "Echo reduced (speaker→mic delay 42 ms)".

When processing failed, the page says what went wrong and offers:

- **Retry**: process it again.
- **Retry without RNNoise**: process it again with RNNoise off, only this time.
- **Show log**: ffmpeg's full log (`process.log`). See [Processing failed](troubleshooting.md#processing-failed).

## Recordings in the cloud only

If you chose **Delete the local copy, stream from the cloud** in [Settings › Uploads](settings.md#uploads), MacRec removes a recording from this Mac after it is uploaded. It stays in the library and plays from S3 or Google Drive. Click **Download** to bring it back to this Mac.

## Delete

Click **Delete** on a card or on the recording page. The web UI asks first. The recording's folder goes to the Trash, so you can still get it back from there.

If the recording was uploaded, you can also tick **Also delete the uploaded copies**. Then MacRec deletes it from S3 and Google Drive too, and its links stop working. For a recording that is only in the cloud, deleting it removes it for good.

Some recordings uploaded by older versions of MacRec have no stored file ID. MacRec can't delete those from the cloud and says so; delete them by hand in the bucket or in Drive.
