# MacRec

Native macOS screen recorder (SwiftUI + ScreenCaptureKit). Sideload-only for now.

## Build & run
```bash
scripts/build.sh --run     # builds build/MacRec.app, signs it and launches it
```
Requires macOS 15+, Xcode toolchain, and `brew install ffmpeg` (post-processing).
First recording: grant **Screen & System Audio Recording** and **Microphone** to MacRec in System Settings, then relaunch.

### Signing
macOS ties those grants to the app's signature, so the build signs with a stable certificate when it can:

1. `SIGN_ID="Some identity" scripts/build.sh` signs with that identity. `SIGN_ID=-` forces an ad hoc signature.
2. Otherwise it uses the **Paired Local Signing** certificate (self-signed, from the Phuzle/paired project) if it's in your keychain. Check with `security find-identity -v -p codesigning`.
3. Otherwise it signs ad hoc and says so. Ad hoc signatures change on every rebuild, so macOS asks for the permissions again each time.

`codesign -dvv build/MacRec.app` shows `Authority=Paired Local Signing` for a stable build, `Signature=adhoc` otherwise.

## Install with Homebrew
```bash
brew install --cask phuzle/tap/macrec   # once the first release is out
```
The cask pulls in ffmpeg. Releases are signed with the same certificate but not notarized, so the cask removes the quarantine flag for Gatekeeper.

### Releasing
`scripts/release.sh v0.1.0` builds a universal `dist/MacRec-0.1.0.zip` and its cask on this Mac, and refuses an ad hoc build. Add `--publish` to tag, create the GitHub release and push `Casks/macrec.rb` to [Phuzle/homebrew-tap](https://github.com/Phuzle/homebrew-tap):
```bash
GH_TOKEN=$(gh auth token -u shivamdevs) scripts/release.sh v0.1.0 --publish
```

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
