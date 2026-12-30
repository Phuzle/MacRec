# MacRec

Native macOS screen recorder (ScreenCaptureKit). It lives in the menu bar. Its pages (Library, Recording, Settings and Welcome) are a web UI that the app serves on `127.0.0.1` and opens in your browser, already signed in.

Install it with Homebrew: `brew install --cask phuzle/tap/macrec`. The user guide is at [docs.phuzle.com/macrec](https://docs.phuzle.com/macrec).

## Build & run
```bash
scripts/build.sh --run     # builds build/MacRec.app, signs it and launches it
```
Requires:
- macOS 15 or later and the Xcode toolchain
- [bun](https://bun.sh), which builds the web UI in `web/` (`brew install oven-sh/bun/bun`)
- `brew install ffmpeg`, for post-processing

On first launch the Welcome page opens in your browser and walks you through the permissions. MacRec needs **Screen & System Audio Recording** and **Microphone**. After granting Screen Recording, relaunch MacRec.

### Development
- **The web UI on its own:** `cd web && bun install && bun run dev` runs it against a mock API. [`web/README.md`](web/README.md) has the rest.
- **Against a running build:** start the app from a terminal with `MACREC_WEB_DIR=<path to web/dist>` to serve a fresh web build without rebuilding the app. `--print-web-url` prints a sign-in link.
- **Separate settings:** `MACREC_PROFILE=<name>` keeps settings, the library and Keychain secrets apart from your real ones.

The full list is in [`docs/api.md`](docs/api.md) (Access and Development).

### Signing
macOS ties those grants to the app's signature. Sign every build with the same certificate and they survive rebuilds:

1. `SIGN_ID="Some identity" scripts/build.sh` signs with that identity. `SIGN_ID=-` forces an ad hoc signature.
2. Otherwise the build uses the identity named on the first line of `.signing-identity` in the repo root. That file is gitignored, so each Mac names its own certificate.
3. Otherwise it signs ad hoc and says so. Ad hoc signatures change on every rebuild, so macOS asks for the permissions again each time.

If the named identity isn't in the keychain, the build stops rather than quietly signing ad hoc. `codesign -dvv build/MacRec.app` shows `Authority=<your certificate>` for a stable build and `Signature=adhoc` otherwise.

**Making a certificate on a new Mac.** A self-signed one is enough: macOS pins the grants to the certificate itself, and it doesn't need to be trusted. With Homebrew's OpenSSL 3 or later (`/usr/bin/openssl` lacks `-legacy`):
```bash
openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -subj "/CN=MacRec Local Signing" \
  -addext "basicConstraints=critical,CA:false" -addext "keyUsage=critical,digitalSignature" \
  -addext "extendedKeyUsage=critical,codeSigning" -keyout key.pem -out cert.pem
openssl pkcs12 -export -legacy -inkey key.pem -in cert.pem -name "MacRec Local Signing" -out id.p12 -passout pass:temp
security import id.p12 -k ~/Library/Keychains/login.keychain-db -P temp -T /usr/bin/codesign
rm key.pem cert.pem id.p12
echo "MacRec Local Signing" > .signing-identity
```
`security find-identity -p codesigning` should then list it, marked `CSSMERR_TP_NOT_TRUSTED`, which is fine. Keychain Access → Certificate Assistant → Create a Certificate (Self-Signed Root, Code Signing) does the same. Grants made to builds signed by another certificate don't carry over, so the first build signed with a new certificate asks for permissions once more.

## Install with Homebrew
```bash
brew install --cask phuzle/tap/macrec   # once the first release is out
```
The cask pulls in ffmpeg and links the `macrec` command. Releases are built and signed on the release Mac with its stable certificate, so permission grants survive `brew upgrade`. They aren't notarized, so the cask removes the quarantine flag for Gatekeeper.

### Releasing
On the Mac that holds the release certificate (named in `.signing-identity`), `scripts/release.sh v0.1.0` builds a universal `dist/MacRec-0.1.0.zip` and its cask. It refuses an ad hoc build. Add `--publish` to tag, create the GitHub release, and push `Casks/macrec.rb` to [Phuzle/homebrew-tap](https://github.com/Phuzle/homebrew-tap):
```bash
GH_TOKEN=$(gh auth token -u shivamdevs) scripts/release.sh v0.1.0 --publish
```

## Features
- Display / window / region capture at native Retina pixels, optional downscale (4K/1440p/1080p), 30/60 fps, HEVC or H.264 (hardware)
- System audio + microphone as **separate tracks** (meeting-friendly), pause/resume, countdown, floating HUD hidden from the recording
- Camera bubble (included in display/region captures), global hotkeys (⌘⇧R / ⌘⇧P by default; change them in Settings → Shortcuts)
- Crash-safe fragmented recording; cursor + click sidecar (`cursor.json`)
- **Auto-zoom**: smooth click-driven zoom that follows the cursor, click ripple, constant-frame-rate render (CoreImage, GPU). Dev check: `MacRec --render-zoom raw.mov cursor.json out.mov`
- **Echo cancellation** (no headphones): GCC-PHAT delay detection + partitioned-block adaptive filter against the system-audio track; auto-skipped when no echo is found. Dev checks: `MacRec --aec-selftest <dir>`
- Post-process (ffmpeg): per-track denoise (RNNoise model bundled; a model path in Settings overrides it)/gate/compress/EQ, voice-priority ducking of system audio, EBU R128 loudness (−16 LUFS), optional silence trim, export profiles (Share/Web/Archive)
- Upload: S3-compatible (AWS, R2, B2, MinIO — multipart, SigV4, presigned or public links) and Google Drive (OAuth PKCE, resumable)
- Library in the browser: progress, playback, trim, copy link, re-export, re-upload, stream from the cloud

## Chrome extension
`extension/` → chrome://extensions → Developer mode → Load unpacked. Records tab/window/screen with mic mix, browser noise suppression, optional S3 upload.

## Layout
- `Sources/MacRec/`:
  - `Capture/`: recording engine, permissions, devices, hotkeys
  - `Processing/`: ffmpeg and the job pipeline
  - `Upload/`: S3 and Drive
  - `Store/`: settings, library and Keychain
  - `Server/`: the local web server and API ([`docs/api.md`](docs/api.md))
  - `UI/`: the menu bar menu, the recording HUD, and `AppRouter`, which opens pages in the browser
- `web/`: the web UI (React, Vite, bun). `scripts/build.sh` builds it into `MacRec.app/Contents/Resources/web`.

## Credits
`Resources/rnnoise/sh.rnnn` is the "somnolent-hogwash" RNNoise model (speech, recording-environment noise) from [GregorR/rnnoise-models](https://github.com/GregorR/rnnoise-models/tree/3eee541a283fd3b8f81b85b1748e3b9ccbefa04d/somnolent-hogwash-2018-09-01) (sha256 `70bb6685eb0c2a1d18e2918dca3fbfbd39317010b1802eb1b6ea73a92f3fdec0`). Its README says the models aren't creative works and so aren't subject to copyright. ffmpeg's `arnndn` filter runs it.

## License

MacRec is free software under the [GNU Affero General Public License v3.0](LICENSE).
