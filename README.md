# MacRec

Native macOS screen recorder (SwiftUI + ScreenCaptureKit). Sideload-only for now.

## Build & run
```bash
scripts/build.sh --run     # builds build/MacRec.app (ad-hoc signed) and launches it
```
Requires macOS 15+, Xcode toolchain, and `brew install ffmpeg` (post-processing).
First recording: grant **Screen & System Audio Recording** and **Microphone** to MacRec in System Settings, then relaunch.
Ad-hoc signatures change on rebuild, so macOS may ask again; set `SIGN_ID="Apple Development: …"` for stable grants.

## Features
- Display / window / region capture at native Retina pixels, optional downscale (4K/1440p/1080p), 30/60 fps, HEVC or H.264 (hardware)
- System audio + microphone as **separate tracks** (meeting-friendly), pause/resume, countdown, floating HUD hidden from the recording
- Camera bubble (included in display/region captures), global hotkeys ⌘⇧R / ⌘⇧P
- Crash-safe fragmented recording; cursor + click sidecar (`cursor.json`)
- **Auto-zoom**: smooth click-driven zoom that follows the cursor, click ripple, constant-frame-rate render (CoreImage, GPU). Dev check: `MacRec --render-zoom raw.mov cursor.json out.mov`
- **Echo cancellation** (no headphones): GCC-PHAT delay detection + partitioned-block adaptive filter against the system-audio track; auto-skipped when no echo is found. Dev checks: `MacRec --aec-selftest <dir>`
- Post-process (ffmpeg): per-track denoise/gate/compress/EQ, voice-priority ducking of system audio, EBU R128 loudness (−16 LUFS), optional silence trim, export profiles (Share/Web/Archive)
- Upload: S3-compatible (AWS, R2, B2, MinIO — multipart, SigV4, presigned or public links) and Google Drive (OAuth PKCE, resumable)
- Library with progress, copy link, re-export, re-upload

## Chrome extension
`extension/` → chrome://extensions → Developer mode → Load unpacked. Records tab/window/screen with mic mix, browser noise suppression, optional S3 upload.

## Layout
`Capture/` engine, `Processing/` ffmpeg + job pipeline, `Upload/` S3 + Drive, `Store/` settings + library, `UI/` views.
